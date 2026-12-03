#![allow(non_snake_case)]

//! Usage: PioToHex [--relative] <file.pio> <outPrefix> [programName]
//!
//! `programName` may be omitted when the file holds exactly one program.
//!
//! Programs of up to 32 words are assembled as they are (absolute jumps, as on the RP2040/RP2350). A longer program (up to
//! MAX_PROGRAM_SIZE words) needs relative jumps: the JMP field of every `jmp` is then the signed distance (-16 .. +15) from the jump
//! itself to its label, and the engine must be told (`relativeJumps` in the .json, PioLoad.py sends it). Ask for that with `--relative`
//! or with a line `; PioToHex: relative` in the source. `pio-parser` cannot encode a jump to a label above 31, so the sources are
//! rewritten first: every `jmp` target becomes the 5-bit offset, and the parser only sees numbers.
//! Writes, with `<Name>` = file name of `<outPrefix>`:
//!   <outPrefix>.hex  one 16-bit instruction per line (for `$readmemh`)
//!   <outPrefix>.v    Verilog module `<Name>Rom`: asynchronous instruction ROM
//!                    plus the program's wrap points and side-set settings
//!   <outPrefix>.json the same settings as data (Tools/PioLoad.py reads it):
//!                    name, words, origin (-1 if unset), wrapBottom, wrapTop,
//!                    sideSetCount (includes the enable bit when optional),
//!                    sideSetOpt, sideSetPindirs
//!
//! Besides the standard instructions the source may use the engine's extensions (`xor`, `crc` as a source and `set crc`, see Extensions.rs):
//! they are rewritten before `pio-parser` sees the source and patched into the assembled words.

mod Extensions;

use pio_parser::Parser;
use std::{env, fs, path::Path, process::exit};

// The same as PROG_ADDR_BITS in Fpga/Interfaces/PioIsaPkg.sv (Tools/PioFrameTest.py checks that).
const PROG_ADDR_BITS: usize = 6;
const MAX_PROGRAM_SIZE: usize = 1 << PROG_ADDR_BITS;
const SILICON_PROGRAM_SIZE: usize = 32;

/// What the 5-bit JMP field can hold, as a signed offset.
const MIN_OFFSET: i64 = -16;
const MAX_OFFSET: i64 = 15;

/// The text of a source line without its comments (`;` and `//`), which is all that matters here.
fn code(line: &str) -> &str {
    let cut = [line.find(';'), line.find("//")].into_iter().flatten().min().unwrap_or(line.len());
    line[..cut].trim()
}

/// Splits off a leading `label:` (or `public label:`); returns the label and what follows.
fn split_label(text: &str) -> (Option<&str>, &str) {
    let t = text.strip_prefix("public ").map(str::trim_start).unwrap_or(text);
    if let Some(colon) = t.find(':') {
        let name = t[..colon].trim();
        if !name.is_empty() && name.chars().all(|c| c.is_alphanumeric() || c == '_') {
            return (Some(name), t[colon + 1..].trim());
        }
    }
    (None, t)
}

/// Rewrites every `jmp <cond> <label>` of `source` to `jmp <cond> <offset field>`, the offset being the distance from the jump to
/// the label as a 5-bit two's complement number. Fails on a jump that is out of range or does not name a label.
fn makeRelative(source: &str) -> Result<String, String> {
    use std::collections::HashMap;
    let mut labels: HashMap<String, i64> = HashMap::new();
    let mut count: i64 = 0;
    for line in source.lines() {
        let text = code(line);
        if text.to_ascii_lowercase().starts_with(".program") {
            count = 0;
            labels.clear();
            continue;
        }
        let (label, rest) = split_label(text);
        if let Some(name) = label {
            labels.insert(name.to_string(), count);
        }
        if !rest.is_empty() && (!rest.starts_with('.') || rest.to_ascii_lowercase().starts_with(".word")) {
            count += 1;
        }
    }
    let mut out = String::new();
    let mut index: i64 = 0;
    for (lineNo, line) in source.lines().enumerate() {
        let text = code(line);
        if text.to_ascii_lowercase().starts_with(".program") {
            index = 0;
        }
        let (_, rest) = split_label(text);
        let isInstr = !rest.is_empty() && (!rest.starts_with('.') || rest.to_ascii_lowercase().starts_with(".word"));
        let lower = rest.to_ascii_lowercase();
        let isJmp = isInstr && (lower == "jmp" || lower.starts_with("jmp ") || lower.starts_with("jmp\t"));
        if isJmp {
            // operands: the target is the last word before a delay `[n]` or `side n`
            let operands = &rest[3..];
            let end = [operands.find('['), operands.to_ascii_lowercase().find(" side")].into_iter().flatten().min().unwrap_or(operands.len());
            let body = operands[..end].trim_end();
            let target = body.rsplit(|c: char| c.is_whitespace() || c == ',').next().unwrap_or("");
            let Some(&dest) = labels.get(target) else {
                return Err(format!("line {}: `{}`: a jump in a relative program must name a label (found `{target}`)", lineNo + 1, text));
            };
            let offset = dest - index;
            if !(MIN_OFFSET..=MAX_OFFSET).contains(&offset) {
                return Err(format!(
                    "line {}: `{}`: the label `{target}` is {offset:+} words away, a relative jump reaches {MIN_OFFSET:+} to {MAX_OFFSET:+}",
                    lineNo + 1, text));
            }
            // replace the target token in the original line, keeping the rest (label, delay, side-set, comment) as it was
            let at = line.find(rest).unwrap_or(0) + 3 + body.len() - target.len();
            out.push_str(&line[..at]);
            out.push_str(&format!("{}", offset & 0x1f));
            out.push_str(&line[at + target.len()..]);
        } else {
            out.push_str(line);
        }
        out.push('\n');
        if isInstr {
            index += 1;
        }
    }
    Ok(out)
}

fn main() {
    let mut args: Vec<String> = env::args().collect();
    let relativeFlag = args.iter().any(|a| a == "--relative");
    args.retain(|a| a != "--relative");
    if args.len() != 3 && args.len() != 4 {
        eprintln!("usage: {} [--relative] <file.pio> <outPrefix> [programName]", args[0]);
        exit(2);
    }
    let (pioPath, outPrefix) = (&args[1], &args[2]);

    let source = fs::read_to_string(pioPath).unwrap_or_else(|e| {
        eprintln!("cannot read {pioPath}: {e}");
        exit(1);
    });
    let relative = relativeFlag || source.lines().any(|l| l.trim().to_ascii_lowercase().replace(' ', "") == ";piotohex:relative");
    let source = if relative {
        makeRelative(&source).unwrap_or_else(|e| {
            eprintln!("{pioPath}: {e}");
            exit(1);
        })
    } else {
        source
    };
    let (source, patches) = Extensions::rewrite(&source).unwrap_or_else(|e| {
        eprintln!("{pioPath}: {e}");
        exit(1);
    });
    let programs = Parser::<MAX_PROGRAM_SIZE>::parse_file(&source).unwrap_or_else(|e| {
        eprintln!("{pioPath}: parse error: {e:?}");
        exit(1);
    });
    let mut names: Vec<_> = programs.keys().cloned().collect();
    names.sort();
    let programName = match args.get(3) {
        Some(name) => name.clone(),
        None if names.len() == 1 => names[0].clone(),
        None => {
            eprintln!("{pioPath}: several programs, name one of: {}", names.join(", "));
            exit(1);
        }
    };
    let Some(entry) = programs.get(programName.as_str()) else {
        eprintln!("{pioPath}: no program '{programName}' (found: {})", names.join(", "));
        exit(1);
    };
    let program = &entry.program;
    let mut words: Vec<u16> = program.code.iter().copied().collect();
    for patch in &patches {
        let Some(word) = words.get_mut(patch.index) else {
            eprintln!("{pioPath}: an extension at instruction {} is outside the program", patch.index);
            exit(1);
        };
        *word = (*word & !patch.mask) | patch.value;
    }
    let len = words.len();
    if !relative && len > SILICON_PROGRAM_SIZE {
        eprintln!("{pioPath}: {len} words: a program longer than {SILICON_PROGRAM_SIZE} needs relative jumps (--relative, or the line `; PioToHex: relative`)");
        exit(1);
    }

    let baseName = Path::new(outPrefix)
        .file_name()
        .and_then(|n| n.to_str())
        .expect("outPrefix needs a file name");
    let moduleName = format!("{baseName}Rom");

    let hex: String = words.iter().map(|w| format!("{w:04x}\n")).collect();

    let sideSet = &program.side_set;
    let relativeNote = if relative { "// Assembled with relative jumps: set RELATIVE_JUMPS in PioRomConfig (a load frame carries relativeJumps).\n" } else { "" };
    let mut v = format!(
        "// Generated by PioToHex from {pioPath} ({programName}). Do not edit.\n\
         {relativeNote}\
         `default_nettype none\n\n\
         module {moduleName} (\n\
         \x20   input  wire [{w}:0] addr,\n\
         \x20   output reg  [15:0] instr,\n\
         \x20   output wire [{w}:0] wrapBottom,\n\
         \x20   output wire [{w}:0] wrapTop,\n\
         \x20   output wire [2:0] sideSetCount,   // includes the enable bit when optional\n\
         \x20   output wire       sideSetOpt,\n\
         \x20   output wire       sideSetPindirs\n\
         );\n\
         \x20   assign wrapBottom     = {b}'d{};\n\
         \x20   assign wrapTop        = {b}'d{};\n\
         \x20   assign sideSetCount   = 3'd{};\n\
         \x20   assign sideSetOpt     = 1'b{};\n\
         \x20   assign sideSetPindirs = 1'b{};\n\n\
         \x20   always @* begin\n\
         \x20       case (addr)\n",
        program.wrap.target,
        program.wrap.source,
        sideSet.bits(),
        sideSet.optional() as u8,
        sideSet.pindirs() as u8,
        w = PROG_ADDR_BITS - 1,
        b = PROG_ADDR_BITS,
    );
    for (i, w) in words.iter().enumerate() {
        v += &format!("            {PROG_ADDR_BITS}'d{i}: instr = 16'h{w:04x};\n");
    }
    v += "            default: instr = 16'h0000; // jmp 0\n        endcase\n    end\nendmodule\n";

    let json = format!(
        "{{\n  \"name\": \"{programName}\",\n  \"words\": {len},\n  \"origin\": {},\n  \
         \"wrapBottom\": {},\n  \"wrapTop\": {},\n  \"sideSetCount\": {},\n  \
         \"sideSetOpt\": {},\n  \"sideSetPindirs\": {},\n  \"relativeJumps\": {}\n}}\n",
        program.origin.map_or(-1, |o| o as i32),
        program.wrap.target,
        program.wrap.source,
        sideSet.bits(),
        sideSet.optional(),
        sideSet.pindirs(),
        relative,
    );

    fs::write(format!("{outPrefix}.json"), json).expect("write .json");
    fs::write(format!("{outPrefix}.hex"), hex).expect("write .hex");
    fs::write(format!("{outPrefix}.v"), v).expect("write .v");
}
