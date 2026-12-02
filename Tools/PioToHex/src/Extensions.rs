#![allow(non_snake_case)]

//! The engine's extensions to the PIO instruction set (docs/PioEngine.md 6.13), which `pio-parser` does not know. They are rewritten to the standard
//! instruction with the same shape, and the encoding is patched after the assembly:
//!
//!   xor <dst>, <src>     dst in x, y, isr, osr        -> mov <dst>, <src>    with the MOV operation field (bits 4:3) = 11
//!   mov <dst>, crc       (also `~crc`, `::crc`)       -> mov <dst>, null     with the source field (bits 2:0) = 100
//!   xor <dst>, crc                                    -> both of the above
//!   in crc, <n>                                       -> in null, <n>        with the source field (bits 7:5) = 100
//!   set crc, <n>                                      -> set pindirs, <n>    with the destination field (bits 7:5) = 101
//!
//! The text of the instruction (its delay, side-set, comment) stays as it was.

/// A change to the encoded word of the instruction at `index`: `(word & !mask) | value`.
pub struct Patch {
    pub index: usize,
    pub mask: u16,
    pub value: u16,
}

fn code(line: &str) -> &str {
    let cut = [line.find(';'), line.find("//")].into_iter().flatten().min().unwrap_or(line.len());
    line[..cut].trim()
}

/// Splits off a leading `label:` (or `public label:`); returns what follows.
fn afterLabel(text: &str) -> &str {
    let t = text.strip_prefix("public ").map(str::trim_start).unwrap_or(text);
    if let Some(colon) = t.find(':') {
        let name = t[..colon].trim();
        if !name.is_empty() && name.chars().all(|c| c.is_alphanumeric() || c == '_') {
            return t[colon + 1..].trim();
        }
    }
    t
}

fn isInstruction(rest: &str) -> bool {
    !rest.is_empty() && (!rest.starts_with('.') || rest.to_ascii_lowercase().starts_with(".word"))
}

/// Replaces the `crc` word of `operand` (with an optional `~` or `::` in front) by `null`; true when it was there.
fn crcToNull(operand: &str) -> Option<String> {
    let t = operand.trim();
    for prefix in ["", "~", "::"] {
        if let Some(name) = t.strip_prefix(prefix) {
            if name.trim().eq_ignore_ascii_case("crc") {
                return Some(format!("{prefix}null"));
            }
        }
    }
    None
}

/// Rewrites the extensions of `source` and returns the new text and the patches. Fails with a message on a form that is not allowed.
pub fn rewrite(source: &str) -> Result<(String, Vec<Patch>), String> {
    let mut out = String::new();
    let mut patches = Vec::new();
    let mut index: usize = 0;
    for (lineNo, line) in source.lines().enumerate() {
        let text = code(line);
        if text.to_ascii_lowercase().starts_with(".program") {
            index = 0;
        }
        let rest = afterLabel(text);
        let mut replaced: Option<String> = None;
        if isInstruction(rest) {
            let mnemonic = rest.split_whitespace().next().unwrap_or("").to_ascii_lowercase();
            if matches!(mnemonic.as_str(), "xor" | "mov" | "in" | "set") {
                let operands = &rest[mnemonic.len()..];
                // the operands end where the delay `[n]` or the side-set starts
                let end = [operands.find('['), operands.to_ascii_lowercase().find(" side")].into_iter().flatten().min().unwrap_or(operands.len());
                let (body, tail) = (&operands[..end], &operands[end..]);
                let (first, second) = match body.split_once(',') {
                    Some((a, b)) => (a.trim(), b.trim()),
                    None => (body.trim(), ""),
                };
                let fail = |what: &str| format!("line {}: `{}`: {what}", lineNo + 1, text);
                let mut newMnemonic = mnemonic.clone();
                let mut newFirst = first.to_string();
                let mut newSecond = second.to_string();
                let mut changed = false;
                match mnemonic.as_str() {
                    "xor" => {
                        if !matches!(first.to_ascii_lowercase().as_str(), "x" | "y" | "isr" | "osr") {
                            return Err(fail("xor takes x, y, isr or osr as its destination"));
                        }
                        if second.is_empty() {
                            return Err(fail("xor needs a source"));
                        }
                        newMnemonic = "mov".to_string();
                        patches.push(Patch { index, mask: 0x18, value: 0x18 });
                        changed = true;
                        if let Some(null) = crcToNull(second) {
                            newSecond = null;
                            patches.push(Patch { index, mask: 0x07, value: 0x04 });
                        }
                    }
                    "mov" => {
                        if let Some(null) = crcToNull(second) {
                            newSecond = null;
                            patches.push(Patch { index, mask: 0x07, value: 0x04 });
                            changed = true;
                        }
                    }
                    "in" => {
                        if first.eq_ignore_ascii_case("crc") {
                            newFirst = "null".to_string();
                            patches.push(Patch { index, mask: 0xE0, value: 0x80 });
                            changed = true;
                        }
                    }
                    "set" => {
                        if first.eq_ignore_ascii_case("crc") {
                            newFirst = "pindirs".to_string();
                            patches.push(Patch { index, mask: 0xE0, value: 0xA0 });
                            changed = true;
                        }
                    }
                    _ => {}
                }
                if changed {
                    let operandText = if second.is_empty() { format!(" {newFirst}") } else { format!(" {newFirst}, {newSecond}") };
                    replaced = Some(format!("{newMnemonic}{operandText}{tail}"));
                }
            }
        }
        match replaced {
            Some(newRest) => {
                // keep what stands before the instruction (a label) and after it (a comment)
                let at = line.find(rest).unwrap_or(0);
                out.push_str(&line[..at]);
                out.push_str(&newRest);
                out.push_str(&line[at + rest.len()..]);
            }
            None => out.push_str(line),
        }
        out.push('\n');
        if isInstruction(rest) {
            index += 1;
        }
    }
    Ok((out, patches))
}
