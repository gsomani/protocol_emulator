---
title: Overview
group: Start
order: 1
---

{.lead}
One PIO assembly source runs on a Raspberry Pi Pico 2 and on a Tang Primer 20K FPGA. This site explains every part of the code, from the one-line idea down to the source, and you choose how deep to go.

{.crumb}
**Level 0 · Why.** Start here, then read [Design and reasoning](Design.md). The site then descends: programs and build flow, the board top level, the host link and the engine, down to the source.

<div class="callout">

**How to read this site.** Each topic has a short explanation that is always visible. Blue <i>Walkthrough</i> panels explain how it works. Green <i>Source</i> panels hold the real code, pulled from the repository when the site is built. Use the **Detail** switch in the top bar to open all walkthroughs or all source at once, or click a single panel. Press `/` to search.

</div>

## The idea {#idea}

A PIO (Programmable I/O) state machine is a tiny processor with nine instructions, two shift registers, two FIFOs and direct control of pins. You write a protocol such as UART, SPI, I2C, PS/2, SWD, JTAG or USB low speed once in PIO assembly. This project runs the very same machine code in two places:

<div class="cards">

<div class="card">

#### Raspberry Pi Pico 2 (RP2350)

Executes the program on its hardware PIO block. Firmware is Rust with the embassy framework.

</div>

<div class="card">

#### Tang Primer 20K FPGA

`PioEngine.sv` re-implements the PIO state machine in SystemVerilog, so the FPGA can run the same program.

</div>

<div class="card">

#### Laptop over USB serial

Python tools assemble a program, load it into the FPGA over UART and exchange data with it, with no re-synthesis.

</div>

</div>

## Architecture at a glance {#architecture}

<figure class="diagram">
<include src="docs/Site/Diagrams/PioRoutes.svg"></include>
<figcaption>One <code>.pio</code> file takes two routes. Green boxes are software on the host, orange is a generated file, blue is hardware, dashed boxes are pins.</figcaption>
</figure>

The same `.pio` file also goes to the Pico build through embassy's `pio_file!` macro. Both builds use the same assembler crate, `pio-parser`, so the instruction words on the FPGA are bit-identical to the ones on the Pico.

For the reasons behind each choice, and a map that opens the design one level at a time, read [Design and reasoning](Design.md).

<details class="detail" data-level="1"><summary>Three layers of the design</summary><div class="detailBody">

1. **Programs** ([PIO programs](PioPrograms.md)): UART TX/RX, SPI modes 0 and 1, an I2C master, a PS/2 host, an SWD master, a JTAG master and a USB low-speed host, written in PIO assembly.
2. **Engine** ([The PIO engine](Engine.md)): `PioEngine` and its helper modules implement the instruction set, clock divider, FIFOs, shifters and pin logic.
3. **Host link** ([UART host link](HostLink.md)): a frame protocol over the USB serial port lets a laptop load a program and settings into `PioBlock`, feed its TX FIFO and read its RX FIFO. No protocol is built into the hardware.

Around these sit the [build flow](BuildFlow.md), the [Python tools](HostTools.md), the [Pico firmware](PicoFirmware.md) and the [simulation tests](Testing.md) and the [formal proofs](Formal.md).

</div></details>

## The board design: PioLoadTop {#loadTopView}

The most capable FPGA design is `PioLoadTop`: an engine that is completely controlled over UART. This is how its pieces connect:

<div class="flow col">
<div class="lane"><div class="node hw"><b>HostUartRx</b><small>bits to bytes</small></div><span class="arrow">→</span><div class="node hw"><b>FrameParser</b><small>A5 5A type len payload sum</small></div>
<span class="arrow">→</span><div class="node hw"><b>ProgramLoader</b><small>type 01: config + program RAM + run</small></div>
<span class="arrow">→</span><div class="node hw"><b>PioConfigRegs</b><small>26 settings</small></div></div>
<div class="lane"><div class="node hw" style="margin-left:140px"><b>DataPush</b><small>type 02: words into TX FIFO</small></div><span class="arrow">→</span><div class="node hw"><b>PioBlock</b><small>program RAM + PioEngine + FIFOs</small></div><span class="arrow">→</span><div class="node hw"><b>PioPads</b><small>tri-state pins</small></div></div>
<div class="lane"><div class="node hw"><b>HostUartTx</b><small>bytes to bits</small></div><span class="arrow">←</span><div class="node hw"><b>HostResponder</b><small>acknowledgements + RX FIFO words</small></div></div>
</div>

## Repository map {#repoMap}

| Path | What it holds | Page |
|---|---|---|
| `Pico/src/PioPrograms/` | The shared `.pio` programs | [PIO programs](PioPrograms.md) |
| `Fpga/Pio/` | The engine, host-link modules and generic block | [Engine](Engine.md), [Host link](HostLink.md) |
| `Fpga/Interfaces/` | SystemVerilog interfaces that carry signals between modules, plus two packages (frame constants, state-machine struct) | [Interfaces](Interfaces.md) |
| `Fpga/PioLoadTop.sv` | Board top level | [PioLoadTop](TopLevel.md#pioLoadTop) |
| `Fpga/Sim/` | Testbenches, slave models, test programs | [Tests](Testing.md) |
| `Formal/` | Formal checkers and reference models (SymbiYosys) | [Formal proofs](Formal.md) |
| `Tools/` | Python host tools and the Rust assembler front end `PioToHex` | [Host tools](HostTools.md), [Build flow](BuildFlow.md) |
| `Pico/` | Rust/embassy firmware for the Pico 2 | [Pico firmware](PicoFirmware.md) |
| `Makefile`, `Pio.mk`, `Fpga.mk` | Build, simulate, program | [Build flow](BuildFlow.md) |
| `docs/FpgaPioDesign.md` | The long-form design document this site is built alongside, with its engine chapter `docs/PioEngine.md` and hardware test plan `docs/HardwareTests.md` | — |
| `src/`, `test/`, `info.yaml` | Tiny Tapeout ASIC: `src/` is the sv2v output of `Fpga/` (`tt_um_pioEmulator`, `make asicSrc`), `test/` its cocotb test | — |

## Quick start {#quickStart}

<pre class="plain">make sim                               # simulate everything, no hardware needed
make                                   # bitstream -&gt; Build/PioLoadTop.fs
make prog                              # load it into FPGA SRAM (make flash: persistent)
make loadTop                           # bitstream for the UART-programmed engine
make picoBuild BIN=PioUartPartner      # Pico firmware
make docSite                           # rebuild this website</pre>

<div class="callout">

**Naming convention.** The project follows its organisation's rules: UpperCamelCase for files, folders, modules and interfaces; camelCase for variables, functions and ports; UPPER_CASE for constants and parameters. Each hardware file holds one module and stays under about 250 lines.

</div>

## Scope and limits {#limits}

The engine implements one state machine per `PioEngine`, without FIFO joining and without cross-state-machine IRQs ([details](Engine.md#differences)). Everything here has been verified in simulation, and the UART, SPI (loopback) and I2C paths have been exercised on a Tang Primer 20K Dock, the I2C one against a Pico (see [hardware tests](Testing.md#hardware)).
