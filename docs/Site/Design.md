---
title: Design and reasoning
group: Start
order: 2
---

{.lead}
This page is the map and the reasoning. It states what the project has to do, shows the whole system in one picture, and gives the reason behind each design decision. Every other page is a closer look at one box of that picture.

## What the design has to do {#goals}

1. **Run the same PIO program on two targets.** A protocol is written once in PIO assembly and runs on the Pico 2's hardware PIO and on an FPGA.
2. **Be checkable against the real chip.** The Pico is the reference. If the FPGA and the Pico disagree, the FPGA is wrong.
3. **Change the protocol without rebuilding the FPGA.** A laptop loads a program and its settings over the USB serial port, and exchanges data with it.
4. **Use an open tool flow.** The design simulates in Verilator and builds with yosys and nextpnr on a Tang Primer 20K (27 MHz oscillator; the design runs from its 60 MHz PLL output and a 30 MHz core clock).

Everything below follows from these four requirements. Where a decision costs something, the cost is stated too.

## The whole system, level by level {#architecture}

The picture below is the table of contents of the documentation. Level 1 is what you see on the bench. Each following level opens one box of the level above, down to the registers inside the engine.

<figure class="diagram">
<include src="docs/Site/Diagrams/DesignLevels.svg"></include>
<figcaption>Each level is a closer look at one box of the level above. Click a box to open its page. Blue boxes are FPGA hardware, green boxes are software on the host or the Pico.</figcaption>
</figure>

## How a protocol gets from source to pins {#dataFlow}

Two things travel separately, and the design keeps them apart on purpose.

- **The program** is assembled on the laptop ([Build flow](BuildFlow.md)) and written into the engine's program RAM in a *load frame*, together with 43 configuration bytes (26 engine settings such as the clock divider, pin mapping and shift configuration, and 17 of the CRC unit).
- **The data** the program works on travels in *data frames* into the TX FIFO and comes back through the RX FIFO.

The FPGA bitstream contains no protocol at all. That is why one bitstream, `ChipFpgaTop`, can run UART, SPI, I2C, PS/2, SWD, JTAG and USB in turn.

## Decisions and the reasons for them {#decisions}

{.decisions}
| Decision | Why | What it costs | Details |
|---|---|---|---|
| Implement the unmodified RP2040/RP2350 instruction set | The same machine code runs on both targets, and the Pico can be used as the reference in the [hardware tests](HardwareTests.md). | The engine must reproduce silicon details such as side-set during a stall and delay cycles. The few intended differences are listed. | [Engine](Engine.md), [differences](Engine.md#differences) |
| One assembler for both targets | `PioToHex` uses `pio-parser`, the crate behind embassy's `pio_file!`, so the FPGA's instruction words are bit-identical to the Pico's and cannot drift. Wrap points and side-set settings come from the program itself (`.wrap_target`, `.wrap`, `.side_set`) into the `.json` that a load frame carries. | A Rust tool is part of the build. | [Build flow](BuildFlow.md) |
| The engine does not contain its program memory | The engine reads `instr` from outside. The memory can then be flip-flops on the FPGA or an SRAM macro on the chip, with the same engine. | With the program in RAM nothing folds away at synthesis, so the logic had to be written for speed (see the history below). | [PioBlock](TopLevel.md#pioBlock) |
| No protocol in the bitstream | A new protocol is a new load frame, not a new synthesis and place-and-route run. | A program needs its settings sent with it, and the host tools must know them. | [Host link](HostLink.md) |
| One clock, with a 16.8 fractional `tick` | The engines and the host link share one clock (30 MHz; only the Ethernet PHY runs on 60 MHz), which keeps timing simple. The fractional divider reproduces the silicon's, so baud rates come out close: the test programs now use whole dividers at the 30 MHz core (UART: 10 cycles a bit, divider 26 for 115200 baud, +0.16 %; USB: 20 cycles a bit, divider 1, exact). | The engine only changes state on ticks, so pin inputs pass through two flops and arrive late (see SPI below). | [Clock divider](Engine.md#clockDivider) |
| Fetch and next-state logic are combinational; the state is one registered struct | One instruction completes per tick without a pipeline. All updates sit in one place, so stalls, autopush and autopull are easy to reason about. | The program memory had to read asynchronously, so it lived in distributed RAM (no block RAM), and `PioExecute` is a large block that is split into helpers. Later the fetch moved a clock early, so the chip's program memory is an SRAM macro with a registered read (`PROG_SRAM`). | [PioExecute](Engine.md#execute) |
| A stalled instruction changes nothing and is retried | This is what silicon does, and it makes a stall safe by construction. Side-set is the one exception and is applied while stalled, as on silicon. | Autopush into a full FIFO has to stall *before* shifting, which differs from silicon internally (the pushed word is the same). | [Differences](Engine.md#differences) |
| FIFOs read asynchronously | The engine can use the oldest word in the same cycle that it pops it. | At first distributed RAM and a depth limit of 4 to 8 words per direction. Later a look-ahead read with a bypass gave the same behaviour from a synchronous memory: block RAM on the FPGA, a 64-word SRAM macro for the chip's TX FIFO (its RX FIFO is 16 words of flops). | [PioFifo](Engine.md#fifo) |
| The host link is plain RTL, not a PIO program | It has to work before any program is loaded, because it is what loads the first one. | A second, separate UART implementation exists next to the PIO one. | [Host link](HostLink.md) |
| Framed messages with a checksum; the engine stops when a load frame starts and restarts only on a good checksum | A corrupt or truncated load can never leave a half-written program running. A frame that stalls is abandoned after 10 ms. | The engine is stopped for the duration of every load. | [Frame protocol](HostLink.md#protocol) |
| A data frame is accepted whole or refused whole | The host never has to guess how much of a frame was pushed. It can resend the same chunk (the I2C tool does this on status 6). | The host must keep each frame within what the TX FIFO can take. | [DataPush](HostLink.md#dataPush) |
| Every host frame is acknowledged, and acknowledgements go out before data | The host always learns the outcome of the frame it just sent. One acknowledgement can wait while another is being sent, so a host that waits for each acknowledgement never loses one. | A host that sends without waiting can lose an acknowledgement. | [HostResponder](HostLink.md#hostResponder) |
| Pads can invert their output enable | The Pico SDK's I2C program holds every pin value at 0 and only moves the direction. The RP2040 does this with an output-enable override, and `padOeInvert` is the same switch. | One more setting (number 25) in the load frame. | [PioPads](TopLevel.md#pioPads) |
| SystemVerilog source, synthesised through yosys-slang for both the FPGA and the ASIC | Interfaces, structs and enums keep the source readable; yosys (with its slang plugin, also in LibreLane) and Verilator read the SystemVerilog itself (the engine uses no vendor primitives), so no converted copy has to be kept in step. | The shared design has to live in `src/`, the only folder the Tiny Tapeout flow reads (`make asicSrc` lists its files in `info.yaml`, checked in CI); the RTL cocotb test needs Verilator, as Icarus Verilog does not read interfaces. | [Interfaces](Interfaces.md), [Makefiles](BuildFlow.md#makefiles) |
| Pads are released while the engine is stopped | A program load stops the engine, and a half-loaded configuration must not pull a bus low. | One more input on `PioPads`; a stopped engine cannot drive a pad, even on purpose. | [PioPads](TopLevel.md#pioPads) |
| SWD is two primitives (write n bits, read n bits) and the host decides | The program cannot branch on the acknowledge without growing, and the sequence differs by target (single-drop, multidrop, dormant start). | Two round trips on the serial link per register access, about 7 ms each on the earlier 115200 baud link (not re-measured at 3 Mbaud). | [Swd.pio](PioPrograms.md#swd) |
| Test in layers, then against the Pico on the board | Small testbenches localise a fault. The engine is checked against behavioural SPI and I2C slaves, and the board is checked against a real Pico. | Hardware tests need wiring and are not part of `make sim`. | [Tests](Testing.md), [Hardware tests](HardwareTests.md) |

## What went wrong, and what changed because of it {#history}

Some decisions were reached by hitting a problem. These are the ones that are recorded.

<details class="detail" data-level="1"><summary>Timing: the pin writer was too slow</summary><div class="detailBody">

The first generic engine reached only 25.5 MHz against the 27 MHz target of the time (the board's oscillator; the chip's core now runs at 30 MHz). `PioPinMerge` wrote pin bits through a 32-iteration loop with variable indices, and with the program in RAM instead of a constant ROM nothing folds away. Rewriting it as a rotate plus a mask, and the input rotate as five mux stages, gave about 40 MHz and saved about 1,000 LUTs. Every simulation finished at the same time, so the cycle behaviour did not change. See [Pin logic](Engine.md#pinLogic).

</div></details>

<details class="detail" data-level="1"><summary>Autopush: a stalled IN corrupted the pushed word</summary><div class="detailBody">

An `IN` that autopushed into a full RX FIFO shifted the ISR on every clock while it stalled, so the word finally pushed was wrong. The engine now stalls before shifting and leaves the ISR untouched, so the retry shifts exactly once. `PioAutopushStallTest` guards the case. See [Differences from silicon](Engine.md#differences).

</div></details>

<details class="detail" data-level="1"><summary>I2C: EXEC'd instructions ignored their delay and side-set</summary><div class="detailBody">

The I2C program sends start and stop conditions as 16-bit instructions through the TX FIFO (`out exec, 16`), each with a delay and a side-set value for SCL. `PioExecute` used to ignore both for an EXEC'd instruction. It now applies them like any other instruction. See [I2c.pio](PioPrograms.md#i2c).

</div></details>

<details class="detail" data-level="1"><summary>I2C: an absent device looked like an acknowledgement</summary><div class="detailBody">

The first version counted the echoed bytes to find out whether the device answered. The echo of a byte arrives before its ACK slot, so a missing device could not be seen, and `probe` reported an acknowledge. The board test found it. Every transaction now ends with an end-marker word: a NAK halts the program before the marker, so a missing marker means "no acknowledge".

</div></details>

<details class="detail" data-level="1"><summary>SPI at divider 1 reads one bit late</summary><div class="detailBody">

The input synchroniser is always on, as on silicon without bypass, so a program that samples a pin in the same cycle the slave reacts sees the data one bit late at divider 1. It is documented and the fix is to use a divider of 2 or more.

</div></details>

## How this documentation descends {#levels}

| Level | Question it answers | Pages |
|---|---|---|
| 0 · Why | What is built, and why is it built this way? | [Overview](Index.md), this page |
| 1 · System | What runs, how does it get built, and who talks to whom? | [PIO programs](PioPrograms.md), [Build flow](BuildFlow.md), [Host tools](HostTools.md), [Pico firmware](PicoFirmware.md) |
| 2 · FPGA top | What is on the board, how do the pins and LEDs map, and how do bytes become a running program? | [Board top level](TopLevel.md), [UART host link](HostLink.md) |
| 3 · Generic block | How does one PIO state machine behave? | [The PIO engine](Engine.md) (overview, states), [PioBlock](TopLevel.md#pioBlock) |
| 4 · Modules | What does each small block do, and which signals does it use? | The module sections of the [engine](Engine.md) and [host link](HostLink.md) pages, [Interfaces](Interfaces.md) |
| 5 · Source | What does the code say? | The green <i>Source</i> panels on every page |

<div class="callout">

Pages open with a line that says where they sit in these levels, and the reasoning for a module is in the green <i>Why</i> box under its heading. Use the **Detail** switch in the top bar to go from the concepts down to the source.

</div>
