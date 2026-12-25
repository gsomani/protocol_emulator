---
title: Build flow
group: What runs
order: 4
---

{.lead}
Everything starts from a `.pio` file. This page follows it through the assembler, the FPGA tools.

{.crumb}
**Level 1 · System.** Part of [how a protocol gets from source to pins](Design.md#dataFlow). Opens into the assembler front end, the Makefiles and the make targets.

## The pipeline {#pipeline}

<div class="flow col">
<div class="lane"><div class="node sw"><b>Pico/src/PioPrograms/Name.pio</b></div><span class="arrow">→</span><div class="node sw"><b>Tools/PioToHex</b><small>pio-parser</small></div>
<span class="arrow">→</span><div class="node gen"><b>Build/Name.hex</b><small>one instruction per line</small></div>
<div class="node gen"><b>Build/Name.json</b><small>wrap, side-set, origin, relativeJumps</small></div></div>
<div class="lane"><div class="node hw"><b>src/**/*.sv, Fpga/*.sv</b></div>
<span class="arrow">→</span><div class="node sw"><b>yosys</b><small>read_slang, synth_gowin</small></div><span class="arrow">→</span><div class="node sw"><b>nextpnr-himbaechel</b></div><span class="arrow">→</span><div class="node sw"><b>gowin_pack</b></div><span class="arrow">→</span><div class="node gen"><b>Build/Top.fs</b></div><span class="arrow">→</span><div class="node sw"><b>openFPGALoader</b></div></div>
</div>

## PioToHex: the assembler front end {#pioToHex}

`Tools/PioToHex/src/main.rs` parses a `.pio` file with the same `pio-parser` crate that embassy's `pio_file!` macro uses and writes two files for one program. The FPGA therefore runs bit-identical machine code to the Pico.

<div class="why"><b class="whyTitle">Why one assembler, and why the program carries its own settings</b>

`PioToHex` uses `pio-parser`, the crate behind embassy’s `pio_file!`, so the instruction words on the FPGA are bit-identical to what the Pico loads. Wrap points and side-set settings are read from the `.pio` file itself (`.wrap_target`, `.wrap`, `.side_set`) and written into the `.json`, which a load frame carries to the engine, so the program and its settings cannot disagree. Settings that the Pico sets in Rust (the `Config`) are engine settings too, given to `PioLoad.py` on its command line or set by the testbench.

</div>

| Output | Contents | Used by |
|---|---|---|
| `.hex` | One 16-bit instruction per line | `PioFrame.loadMeta`, `$readmemh`, the testbenches (`PioBlockBench.h`) |
| `.json` | `name`, `words`, `origin` (-1 if unset), `wrapBottom`, `wrapTop`, `sideSetCount` (includes the enable bit when side-set is optional), `sideSetOpt`, `sideSetPindirs`, `relativeJumps` | `PioLoad.py`, which puts them in the load frame |

<pre class="plain">PioToHex [--relative] &lt;file.pio&gt; &lt;outPrefix&gt; [programName]</pre>

`programName` may be omitted when the file holds one program. For `outPrefix = Build/UartTx` the tool writes `Build/UartTx.hex` and `Build/UartTx.json`. Errors (parse failures, an unknown program name) exit non-zero with a message.

A program of up to 32 instructions is assembled as on silicon, with absolute jumps. Up to 64 words need relative jumps: ask for them with `--relative` or with the line `; PioToHex: relative` in the source, and the `.json` then says `relativeJumps`, which `PioLoad.py` sends to the engine ([Relative jumps](Engine.md#relativeJumps)). The source may also use the engine's extensions `xor`, `crc` as a source and `set crc` (`Extensions.rs`), which are rewritten before `pio-parser` sees the source and patched into the assembled words ([Extensions](Engine.md#extensions)).

Program-dependent settings (`.wrap_target`, `.wrap`, `.side_set`) come from the program. Settings the Pico sets in Rust (`Config`) are inputs of the engine, set by whoever drives it: a testbench, or the host over UART for `ChipFpgaTop`.

<snip from="^#!\[allow" src="Tools/PioToHex/src/main.rs" title="PioToHex header and usage" to="^use "></snip>

## The Makefiles {#makefiles}

<div class="cards">

<div class="card">

#### Makefile

Top-level settings (`top`, `pioNames`, `src`, `cst`), the ASIC's `src/` (`make asicSrc`), every simulation target and the frame files used by end-to-end tests. The bitstream holds no program, so editing a `.pio` file only re-assembles it; synthesis does not run again.

<div class="why"><b class="whyTitle">Why yosys reads the SystemVerilog through yosys-slang</b>

The source uses interfaces, structs, enums and packages for readability. yosys's own `read_verilog -sv` stops at package imports, so the FPGA build reads the sources with the yosys-slang plugin (`read_slang`, part of the oss-cad-suite), as does LibreLane for the ASIC (`USE_SLANG` in `src/config.json`), and Verilator simulates the same files; the engine uses no vendor primitives, so the same sources simulate and synthesise unchanged.

</div>

</div>

<div class="card">

#### Pio.mk

Builds PioToHex with cargo (only when its sources change) and assembles each name in `pioNames` with a pattern rule. The `.hex` and `.json` of a program come from one assembler run (a grouped target, GNU make 4.3+). The same rule assembles the test programs in `Fpga/Sim/Programs` (`simPioNames`) into `Build/`. Also `picoBuild` and `picoFlash`, which call `make -C Pico`.

</div>

<div class="card">

#### Fpga.mk

Generic flow: `synth`, `pnr`, `pack`, `prog`, `flash`, `clean`, that is yosys `synth_gowin`, `nextpnr-himbaechel`, `gowin_pack` and `openFPGALoader`. If `OSS_CAD_SUITE` is set (or `~/oss-cad-suite` exists) every tool command first sources `$OSS_CAD_SUITE/environment`; otherwise the tools come from `PATH`.

</div>

</div>

<details class="detail" data-level="1"><summary>The ASIC's <code>src/</code></summary><div class="detailBody">

The Tiny Tapeout flow only reads files in `src/`, so the design both targets share lives there: `src/Interfaces/`, `src/Pio/`, `src/Ethernet/` and the ASIC top level (`src/PioAsicTop.sv`, `src/PioAsicPads.sv`, `src/PioAsicEthernet.sv`, `src/ClockHalf.sv`). `Fpga/` keeps what only the board uses (`ChipFpgaTop.sv`, which wraps the ASIC top level `tt_um_pioEmulator`, `PioPads.sv`, the constraints) and the testbenches. Tiny Tapeout synthesises the files that `source_files` in `info.yaml` lists; `make asicSrc` (`Tools/AsicSources.py`) writes that list, so run it after adding, removing or renaming a file of the ASIC design. The top level comes first, because tt-support-tools reads the design's ports from the first file alone with yosys's `read_verilog -sv`; that is also why the pin wiring of `tt_um_pioEmulator`, which reads the members of a `PioPinsIf`, is in a module of its own (`PioAsicPads`). Then come the packages, before the files that import them (LibreLane lints with Verilator, which needs that order), the interfaces and the modules. `make asicSrcCheck` fails when `info.yaml` differs from what `make asicSrc` writes; the `fpga` workflow runs it after lint. Until December 2026 the design lived in `Fpga/` and sv2v converted it to plain Verilog for `src/`.

</div></details>

<snip from="^# The Tiny Tapeout flow reads the files" src="Makefile" title="The ASIC's source list in the Makefile" to="^\t@git diff"></snip>

<snip from="^# Step 1" src="Fpga.mk" title="FPGA flow: synth, place and route, pack" to="^\$\(bitstream\)"></snip>

<snip from="^pioHex:" src="Pio.mk" title="Assembling programs (grouped target)" to="^\ttouch|^\t@touch"></snip>

To lint the SystemVerilog itself: `make lint` (Verilator), or by hand `slang --ignore-unknown-modules --timescale 1ns/1ps -I Fpga/Sim <files>` or `verilator --lint-only`.

## Source conventions {#sourceConventions}

- **One module per file**, named like the file (UpperCamelCase), about 250 lines at most; a module is split rather than let a file grow past that. The testbench wrappers (`Fpga/Sim/*Dut.sv`) are SystemVerilog too; the testbenches and device models are C++.
- **Related signals travel in interfaces** (`src/Interfaces/`, one per file, named `...If`). A module port is `FooIf.modport name`, and the modport gives the direction (`FrameIf.parser` drives, `FrameIf.sink` reads). `PioEngine`, `PioExecute`, `PioPinUpdate`, `PioBlock` and `PioConfigRegs` take interfaces, so their port lists are short; the small combinational helpers below `PioExecute` (`PioOperands`, `PioFifo`, `PioPinMerge`, ...) keep plain ports. See [Interfaces](Interfaces.md) for each one and for why `PioPads` keeps plain ports. One interface is not listed there: `PinWriteIf` carries one pin vector's update requests (the OUT/MOV, SET and side-set enables and data, and `sideCount`) from `PioExecute` to `PioPinUpdate`, one instance for the pin levels and one for the directions; `PioPinUpdate` takes the bases and counts from `PioPinCfgIf`.
- **Shared constants live in packages**, passed to every tool with the interfaces. `HostProtocolPkg` holds the frame format (magic bytes, frame types, header size, status codes) for `FrameParser`, `ProgramLoader`, `DataPush` and `HostResponder`, and `Tools/PioFrame.py` holds the same values. `PioStatePkg` holds `pioState_t`, the registers of one state machine as one struct (`PioEngine` holds `st`, `PioExecute` computes `nst`; the reset value is all zero but `osrCount` = 32).
- **Fields are named, not binary.** `PioIsaPkg` has enums for the opcode, JMP condition, WAIT source, IN/MOV source, OUT/MOV/SET destination and MOV operation, and `PioExecute`, `PioOperands` and `PioSourceMux` `case` on them. The load frame's configuration byte numbers are the `cfgReg_t` enum in `HostProtocolPkg`, and every state machine (`FrameParser`, `HostResponder`, `HostUartRx`) uses a `state_t` enum.
- **The testbenches set the interfaces from C++.** They write the program into a `PioBlock` (`PioBlockBench.h`) and set its configuration interfaces directly ([PioEngineTb](Testing.md#engineTests)).


## Make targets {#targets}

| Target | What it does |
|---|---|
| `make sim` | Python tool tests, UART loader simulations and the PIO engine testbench |
| `make loaderSim` | UART link testbenches from one module up to the board top level |
| `make toolsTest` | Unit tests of the Python frame builder, serial link, and the I2C, PS/2 and SWD tools and board checks |
| `make` / `prog` / `flash` | Bitstream for `ChipFpgaTop` (`Build/ChipFpgaTop.fs`): the chip itself, 60 MHz from the 27 MHz oscillator's PLL and a 30 MHz core; load to SRAM or flash. The `loadTop`, `phy60Top`, `fastUartTop` and `chipFpgaTop` targets are gone: this is the only FPGA build of the chip |
| `make rmiiTop`, `rmiiTopProg`, `rmiiTopFlash` | Bitstream for `PioLoadTopRMII` (the engines with the Dock's RTL8201F over RMII, 10BASE-T only); load to SRAM or flash |
| `make pioHex` | Assemble the `.pio` programs only |
| `make lint` | Verilator lint of the synthesisable SystemVerilog (not the testbenches), with the waivers in `Fpga/Lint/Lint.vlt` |
| `make formal` | The [formal proofs](Formal.md) |
| `make clean` | Delete `Build/` (everything generated) |
| `make picoBuild` / `picoFlash` `BIN=Name` | Pico firmware |
| `make docSite` | Rebuild this website from its Markdown pages in `docs/Site/` with `Tools/BuildSite.py` (the Markdown renderer goes in `Build/DocSite/venv` on first use) |
| `make timingFigures` | Regenerate the timing diagrams from the simulation (`Tools/PioTimingFigures.py`, written to `docs/Site/Figures/`). Compiles the testbenches with Verilator (tracing on) itself and is only needed when the RTL or a program changes |
| `make timingCheck` | Fail if the committed timing diagrams or their numbers no longer match the simulation |

## Useful overrides {#overrides}

All of these are make variables, set on the command line (for example `make top=PioLoadTopRMII`, the one other top, not converted to the chip's clocks yet). `FREQ_MHZ` is the board oscillator, 27 MHz; the chip's 60 MHz and 30 MHz clocks are constrained in `Fpga/ChipFpgaTop.sdc`.

| Variable | Default | Meaning |
|---|---|---|
| `pioNames` | `UartTx UartRx` | Programs to assemble; each is `Pico/src/PioPrograms/<Name>.pio` |
| `simPioNames` | the test programs and `SpiCpha0 SpiCpha1` | Programs the engine testbench and the timing diagrams read |
| `src` | the interfaces, the engine (`src/Interfaces`, `src/Pio`), the PHY and the FPGA's Ethernet parts (`src/Ethernet`, `Fpga/Ethernet`), `Fpga/Gowin/GowinCells.sv`, `Fpga/ChipFpgaTop.sv`, the ASIC top level files (`src/PioAsicTop.sv` and the files it uses) and `Fpga/PioPads.sv` | SystemVerilog files given to yosys (yosys-slang) |
| `top` | `ChipFpgaTop` | Top module; also names `Build/<top>.fs` and `Fpga/<top>.cst` |
| `cst` | `Fpga/$(top).cst` | Pin constraints |
| `FREQ_MHZ` | `27` | Timing target for nextpnr |
| `DEVICE`, `FAMILY`, `PACK_DEV`, `BOARD` | `GW2A-LV18PG256C8/I7`, `GW2A-18`, `GW2A-18`, `tangprimer20k` | The Tang Primer 20K values (`Fpga.mk`) |
| `OSS_CAD_SUITE` | `~/oss-cad-suite` | Tool suite whose `environment` is sourced before every tool command |
