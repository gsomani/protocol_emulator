---
title: Build flow
group: What runs
order: 4
---

{.lead}
Everything starts from a `.pio` file. This page follows it through the assembler, the SystemVerilog conversion and the FPGA tools.

{.crumb}
**Level 1 · System.** Part of [how a protocol gets from source to pins](Design.md#dataFlow). Opens into the assembler front end, the Makefiles and the make targets.

## The pipeline {#pipeline}

<div class="flow col">
<div class="lane"><div class="node sw"><b>Pico/src/PioPrograms/Name.pio</b></div><span class="arrow">→</span><div class="node sw"><b>Tools/PioToHex</b><small>pio-parser</small></div>
<span class="arrow">→</span><div class="node gen"><b>Build/Name.hex</b><small>one instruction per line</small></div>
<div class="node gen"><b>Build/Name.json</b><small>wrap, side-set, origin</small></div></div>
<div class="lane"><div class="node hw"><b>Fpga/**/*.sv</b></div><span class="arrow">→</span><div class="node sw"><b>sv2v</b></div><span class="arrow">→</span><div class="node gen"><b>Build/Sv/**/*.v</b><small>Verilog-2005</small></div>
<span class="arrow">→</span><div class="node sw"><b>yosys</b><small>synth_gowin</small></div><span class="arrow">→</span><div class="node sw"><b>nextpnr-himbaechel</b></div><span class="arrow">→</span><div class="node sw"><b>gowin_pack</b></div><span class="arrow">→</span><div class="node gen"><b>Build/Top.fs</b></div><span class="arrow">→</span><div class="node sw"><b>openFPGALoader</b></div></div>
</div>

## PioToHex: the assembler front end {#pioToHex}

`Tools/PioToHex/src/main.rs` parses a `.pio` file with the same `pio-parser` crate that embassy's `pio_file!` macro uses and writes two files for one program. The FPGA therefore runs bit-identical machine code to the Pico.

<div class="why"><b class="whyTitle">Why one assembler, and why the program carries its own settings</b>

`PioToHex` uses `pio-parser`, the crate behind embassy’s `pio_file!`, so the instruction words on the FPGA are bit-identical to what the Pico loads. Wrap points and side-set settings are read from the `.pio` file itself (`.wrap_target`, `.wrap`, `.side_set`) and written into the generated module, so the program and its settings cannot disagree. Settings that the Pico sets in Rust (the `Config`) are ports of the engine instead.

</div>

| Output | Contents | Used by |
|---|---|---|
| `.hex` | One 16-bit instruction per line | `PioFrame.loadMeta`, `$readmemh` |
| `.json` | `name, words, origin, wrapBottom, wrapTop, sideSetCount, sideSetOpt, sideSetPindirs` | `PioLoad.py` |

Program-dependent settings (`.wrap_target`, `.wrap`, `.side_set`) come from the program. Settings the Pico sets in Rust (`Config`) are ports of the engine, set by whoever instantiates it: a testbench top level, or the host over UART for `PioLoadTop`.

<snip from="^#!\[allow" src="Tools/PioToHex/src/main.rs" title="PioToHex header and usage" to="^use "></snip>

## The Makefiles {#makefiles}

<div class="cards">

<div class="card">

#### Makefile

Top-level settings, the `sv2v` rule, every simulation target and the frame files used by end-to-end tests.

<div class="why"><b class="whyTitle">Why SystemVerilog is converted to Verilog-2005</b>

The source uses interfaces, structs and enums for readability. yosys gets plain Verilog from `sv2v` while Verilator simulates the SystemVerilog directly; the engine uses no vendor primitives, so the same sources simulate and synthesise unchanged. `sv2v` cannot convert a module with an interface port on its own, so the Makefile hands it those modules together with their interfaces.

</div>

</div>

<div class="card">

#### Pio.mk

Builds PioToHex with cargo and assembles each program; Pico `picoBuild`/`picoFlash`.

</div>

<div class="card">

#### Fpga.mk

Generic flow: `synth`, `pnr`, `pack`, `prog`, `flash`, `clean`.

</div>

</div>

<details class="detail" data-level="1"><summary>Why sv2v?</summary><div class="detailBody">

All hand-written hardware is SystemVerilog (interfaces, `logic`, `always_ff`, enums). yosys only takes Verilog-2005 reliably, so `make sv2v` converts each file with `sv2v` into `Build/Sv/` (same sub-path, `.v` extension). Only that generated Verilog is synthesised, and it must not be edited. The simulations and the timing diagrams do not use it: they compile the SystemVerilog with Verilator.

Modules with an interface port (such as `FooIf.modport name`) cannot be converted alone: `sv2v` inlines the interface into the module that instantiates it. The Makefile therefore gives every conversion the interface and package files (`svSupport`: `Fpga/Interfaces/*.sv` plus the modules with interface ports) as extra inputs; their own `.v` outputs are empty. `sv2v` also prints a note when such a module produces no output; the Makefile prints one `sv2v <file>` line per conversion, filters that note out and shows any real error and deletes the failed output. It also drops `` `timescale ``, so simulations compile a generated `Build/Sv/Timescale.v` (1 ns / 1 ps) first.

</div></details>

<snip from="^svOut" src="Makefile" title="The sv2v rule in the Makefile" to="^\.PHONY: sv2v"></snip>

<snip from="^# Step 1" src="Fpga.mk" title="FPGA flow: synth, place and route, pack" to="^\$\(bitstream\)"></snip>

<snip from="^pioHex:" src="Pio.mk" title="Assembling programs (grouped target)" to="^\ttouch|^\t@touch"></snip>

## Make targets {#targets}

| Target | What it does |
|---|---|
| `make sim` | Python tool tests, UART loader simulations and the PIO engine testbench |
| `make loaderSim` | UART link testbenches from one module up to the board top level |
| `make toolsTest` | Unit tests of the Python frame builder, serial link, and the I2C, PS/2 and SWD tools and board checks |
| `make` / `prog` / `flash` | Bitstream for `PioLoadTop`; load to SRAM or flash |
| `make loadTop`, `loadTopProg`, `loadTopFlash` | The UART-programmed engine `PioLoadTop` |
| `make pioHex` | Assemble the `.pio` programs only |
| `make picoBuild` / `picoFlash` `BIN=Name` | Pico firmware |
| `make docSite` | Rebuild this website from its Markdown pages in `docs/Site/` with `Tools/BuildSite.py` (the Markdown renderer goes in `Build/DocSite/venv` on first use) |
| `make timingFigures` | Regenerate the timing diagrams from the simulation (`Tools/PioTimingFigures.py`, written to `Site/Src/Figures/`). Compiles the testbenches with Verilator (tracing on) itself and is only needed when the RTL or a program changes |
| `make timingCheck` | Fail if the committed timing diagrams or their numbers no longer match the simulation |

<details class="detail" data-level="1"><summary>Useful overrides</summary><div class="detailBody">

| Variable | Default | Meaning |
|---|---|---|
| `pioNames` | `UartTx UartRx` | Programs to assemble |
| `top` | `PioLoadTop` | Top module; also names `Build/<top>.fs` and `Fpga/<top>.cst` |
| `FREQ_MHZ` | `27` | Timing target for nextpnr |
| `OSS_CAD_SUITE` | `~/oss-cad-suite` | Tool suite whose `environment` is sourced before every tool command |

</div></details>
