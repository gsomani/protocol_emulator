---
title: Board top level
group: Hardware, top down
order: 5
---

{.lead}
The board design is `PioLoadTop`: a PIO engine that a laptop controls completely over the USB serial port. This page opens the top level of the FPGA design and descends one level at a time: board, core, generic block, pads.

{.crumb}
**Level 2 · FPGA top.** Part of the [whole system](Design.md#architecture). Opens into the [UART host link](HostLink.md) and the [PIO engine](Engine.md).

## The top level in one picture {#topOverview}

<figure class="diagram">
<include src="docs/Site/Diagrams/TopLevelBlocks.svg"></include>
<figcaption><code>PioLoadTop</code> wraps <code>PioLoadCore</code> with the things that belong to the board: reset, pads and LEDs. Everything inside <code>PioLoadCore</code> works on plain signals.</figcaption>
</figure>

<div class="why"><b class="whyTitle">Why it is layered this way</b>

Each layer holds one kind of concern. `PioLoadTop` holds what belongs to this board: the reset, the pad cells, the LEDs and the pin constraints. `PioLoadCore` holds everything that does not, so the testbenches (`PioLoadTb`, `PioI2cTb`) can use it with plain signals and without tri-state pads. `PioBlock` holds the engine and a program memory that can be written, and has no protocol in it. A different board would replace only the top layer.

</div>

## PioLoadTop: the board top level {#pioLoadTop}

Adds a power-on reset, a synchronised reset key, five tri-state pads on PMOD J5 (pins 5..9) and the status LEDs. **What it does for the level above:** it turns a Tang Primer 20K Dock into a programmable protocol engine whose only connection to the laptop is the USB serial cable.

<details class="detail" data-level="1"><summary>Pins and LEDs</summary><div class="detailBody">

| PIO pin | J5 pin | FPGA ball | With the SPI programs |
|---|---|---|---|
| 0 | 5 | L9 | MOSI |
| 1 | 6 | N8 | SCK |
| 2 | 7 | N9 | MISO |
| 3, 4 | 8, 9 | N7, N6 | free |

J5 pins 10–12 are in bank 7, whose VCCIO the pin reference does not confirm, so they are not used. J5 pins 1–2 are +3V3 (never connect them) and 3–4 are GND. J5 is shared with the RGB LCD connector, so leave the LCD unplugged. The pads have the FPGA pull-up enabled and are 3.3 V only.

| LED (lit) | Meaning |
|---|---|
| led2 | a program is running |
| led3 | the last frame was rejected (cleared by the next good load) |
| led4 | a UART framing error was seen (until reset) |
| led5 | serial activity (about 155 ms hold) |

Key 2 resets everything.

</div></details>

<div class="why"><b class="whyTitle">Why the LEDs are what they are</b>

With no protocol in the bitstream, the board needs a way to say what the link is doing without a serial terminal. The four LEDs map to the four questions you ask first: is a program running, was my last frame rejected, is the line noisy, is anything arriving. Serial activity is only a few bit times long, so `PulseStretch` holds it for about 155 ms to make it visible.

</div>

<details class="detail" data-level="1"><summary>Size and speed</summary><div class="detailBody">

From the final nextpnr builds on the GW2A-18 (20,736 LUT4, 15,552 FF, 46 BSRAM, 648 RAM16SDP4). The multipliers are unused in every design.

| Design | LUT4 | ALU | FF | BSRAM | RAM16SDP4 | Max freq (target) |
|---|---|---|---|---|---|---|
| `PioLoadTop` | 4,078 (19 %) | 530 | 933 (5 %) | 0 | 40 (6 %) | ~40 MHz (27) |

In `PioLoadTop` the program RAM, both FIFOs and the data buffer sit in distributed RAM (40 blocks), so no block RAM is used. An unflattened yosys run gives a rough ranking only: `PioPinMerge` is the largest block, then `PioExecute`, then `PioShiftIn`, `PioShiftOut` and `PioSourceMux`. The UART link modules are small by comparison.

</div></details>

<snip from="^module" src="Fpga/PioLoadTop.sv" title="PioLoadTop source"></snip>

### PulseStretch {#pulseStretch}

<snip from="^module" src="Fpga/Pio/PulseStretch.sv" title="Source"></snip>

## PioLoadCore: everything but the pads {#pioLoadCore}

Instantiates the whole host-link chain ([module chain](HostLink.md#dataFlow)) together with `PioBlock` and routes statuses to the outputs. **What it does for the level above:** it is the complete, board-independent device. One acknowledgement is requested per host frame: `frame.endBad || frameOk || dataDone`.

<details class="detail" data-level="1"><summary>Parameters and status outputs</summary><div class="detailBody">

| Name | Meaning |
|---|---|
| `CLK_HZ`, `BAUD` | 27 MHz, 115200 |
| `TIMEOUT_CLKS` | Frame abandon time, 270 000 (10 ms) |
| `FIFO_DEPTH` | Words in each engine FIFO (power of two, at most 8) |
| `run`, `byteValid`, `frameOk`, `frameError`, `uartFrameError` | Status pulses for LEDs |

</div></details>

<snip from="^module" src="Fpga/Pio/PioLoadCore.sv" title="Source"></snip>

## PioBlock: the generic engine {#pioBlock}

A `PioEngine` plus a writable `PioProgramRam`. **What it does for the level above:** it is a PIO state machine with no protocol in it. Load any program through `prog` while `enable` is low, set the configuration through the four configuration interfaces, then raise `enable`. Dropping `enable` resets the state machine and clears both FIFOs, after which a different program can be loaded.

<div class="why"><b class="whyTitle">Why a RAM and not a ROM</b>

A ROM that `PioToHex` generates from one `.pio` file fixes the program, so changing it means a new bitstream. A RAM that the host can write makes the program data, not hardware. The price is that the engine no longer sees a constant program, so the synthesis tool cannot simplify the logic for it. That is why the pin logic had to be written for speed ([history](Design.md#history)).

</div>

One state machine for now; more could be added behind the same interfaces.

<snip from="^module" src="Fpga/Pio/PioBlock.sv" title="PioBlock"></snip>

### PioProgramRam {#programRam}

32 × 16-bit memory written by the host and read combinationally by the engine, which is what lets one instruction complete per tick. Unwritten words are `jmp 0` (`0x0000`). The array is written by an ordinary `always` block and initialised in an `initial` block; a declaration initializer would make `sv2v` flatten the array into one wide register that synthesis cannot map to RAM.

<snip from="^module" src="Fpga/Pio/PioProgramRam.sv" title="Source"></snip>

## PioPads: tri-state pads {#pioPads}

A pin whose direction bit is set drives its output level; otherwise it is released (high impedance) and the pad level is read back. Open-drain falls out naturally: keep the output at 0 and toggle the direction.

<div class="why"><b class="whyTitle">Why the output enable can be inverted</b>

`oeInvert[n]` swaps the meaning for pad `n` (the RP2040 GPIO `oeover = invert`): the pad drives when the direction bit is 0. The I2C program from the Pico SDK keeps every pin value at 0 and moves only the direction, so for the same machine code to run unchanged, the pad has to treat direction 1 as "release the line (the pull-up takes it high)" and direction 0 as "pull it low".

</div>

<div class="why"><b class="whyTitle">Why every pad is released while the engine is stopped</b>

The `enable` input of `PioPads` is the engine's `run`. While a new program loads the engine is stopped, and a half-loaded configuration (a direction bit set, an output level of 0) could otherwise pull a bus low: a PS/2 device or I2C slave would see a clock inhibit or a start condition that nobody asked for. With `enable` low, `pad[n]` is high impedance whatever the direction bits say. The board test T7 checks it: three program reloads on an idle bus added no inhibit and no byte on the Pico.

</div>

Pins above `N_PADS` read as 0. The module has plain ports rather than a `PioPinsIf`: `sv2v` would otherwise turn its `inout` into a one-way connection ([details](Interfaces.md#plainPorts)), so the parent wires `pins.pinsOut`, `pins.pinsDir` and `pins.pinsIn` to it member by member.

<snip from="^module" src="Fpga/Pio/PioPads.sv" title="Source"></snip>
