---
title: Tests
group: Verification
order: 11
---

{.lead}
All simulation tests run with `make sim`, which needs no hardware. Hardware tests check the design against real UARTs, a Pico and a laptop. [Formal proofs](Formal.md) (`make formal`) cover every input of the FIFO, the clock divider, the instruction set, the SRAM program memory and the host link.

{.crumb}
**Level 1 · System.** How [the design decisions](Design.md#decisions) are checked. From small testbenches up to the board against a Pico.

## Simulation overview {#simOverview}

<div class="flow">
<div class="node sw"><b>make sim</b></div><span class="arrow">→</span>
<div class="node sw"><b>toolsTest</b><small>Python unit tests</small></div>
<div class="node sw"><b>loaderSim</b><small>UART link testbenches</small></div>
<div class="node sw"><b>PioEngineTb</b><small>nine engine tests on 18 PioBlocks</small></div>
</div>

Every testbench is a C++ program (`Fpga/Sim/<Name>Tb.cpp`, built on the shared `ClockBench.h`) that drives a SystemVerilog top level with plain ports (`<Name>Dut.sv`: the design, and where a test needs them the behavioural device models and the open-drain buses). Verilator (`--cc --exe --build --timing`) compiles both into one executable, `Build/Verilator/<Name>Tb/V<Name>Tb`; `make -j sim` builds them in parallel. The C++ testbench owns the clock and time, so there are no delta-cycle races: an input it sets is seen by the design at the next rising edge. Expected end of output includes `PASS: PioEngine testbench`. A failure prints `FAIL <check>: got <x> want <y>`, a `FAILED: n error(s)` summary, and the program exits with 1.

<snip src="Fpga/Sim/ClockBench.h" title="ClockBench.h: time, clock, checks and waveform shared by the C++ testbenches"></snip>

<div class="why"><b class="whyTitle">Why layers</b>

A failure in a big test says little. The link modules have their own testbenches, from a single module up to the board top level, so a fault is localised before the engine is blamed. The engine is then checked against behavioural SPI, I2C, PS/2 and SWD models, the echo runs at real timing, and only the hardware tests use real devices, with the Pico as the reference.

</div>

## PioEngineTb: the engine {#engineTests}

`PioEngineTb` runs nine tests one after the other on one top level, `PioBlockDut`: 18 `PioBlock`s (program RAM + engine) side by side, every port of every block an array the C++ testbench drives. Before the reset ends the testbench writes each block's program through its write port, from the assembled `Build/<Name>.hex` and `.json` (`PioBlockBench.h`), and sets each block's settings. What connects blocks (a UART line from one engine's pin to another's, two engines sharing their IRQ flags) and the SPI slaves are C++ too. The engines of a test stay disabled until its function starts them. It prints one PASS line only if all finish without errors.

<snip from="^module" src="Fpga/Sim/PioBlockDut.sv" title="PioBlockDut: N_BLOCKS PioBlocks with plain array ports"></snip>

<snip from="^struct PioProgram" src="Fpga/Sim/PioBlockBench.h" title="PioBlockBench.h: programs and settings of the blocks"></snip>

<snip from="^int main" src="Fpga/Sim/PioEngineTb.cpp" title="PioEngineTb.cpp: the tests, one after the other"></snip>

| Module | Program | What it checks |
|---|---|---|
| `PioIsaTest` <small>(two blocks)</small> | `TestIsaA.pio`, `TestIsaB.pio` | Every instruction family: `mov` (plain, invert, bit-reverse), `in`, `jmp` conditions, `set`, `push`, `pull` block/ifempty/noblock, `out` to X/Y/pins, `out exec`, `irq` set/clear/wait, `wait gpio`, side-set, `set pindirs`. Expected RX words and final pin/IRQ state are written down in the test. |
| `PioAutoTest` | `TestAuto.pio` | Autopush at threshold 16 (`1A1A0000`) and autopull across two TX words |
| `PioUartLoopTest` | `UartTx` + `UartRx` | Loopback of `Hello\x55` at divider 1.0 and at the real divider 29 + 76/256, plus an *independent* TX waveform monitor (start bit low, byte LSB first, 8 clocks per bit, stop high) |
| `PioFrameErrTest` | `UartRx`, `SM_ID = 1` | Good byte, byte with low stop bit (dropped, IRQ flag 5 = 4 + `SM_ID`), good byte |
| `PioSpiTest` | `SpiCpha0/1` | Both modes at dividers 2 and 4 through a `PioBlock`, reloading the program between runs, against `SpiSlaveModel` |

<details class="detail" data-level="1"><summary>How the test programs and expected values work</summary><div class="detailBody">

Each block of `PioBlockDut` is wired with `PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf`, `PioShiftCfgIf`, `PioPinsIf`, `TxPortIf` and `RxPortIf` instances, the same interfaces the real designs use; the testbench sets their members (`BlockConfig`), and the wrap and side-set settings come from the assembler's `.json`.

The test programs are ordinary `.pio` files assembled by the same tool as the real ones, so the tests also exercise the assembler. Each pushes known results to the RX FIFO; a monitor drains the FIFO into an array and the test compares it with expected words. The expected values were derived from the PIO instruction set documentation, not compared with silicon.

The engine testbench was validated by **mutation**: deliberately breaking the engine (ignoring delays, bit-reverse, IN shift direction, the `jmp x--` decrement, relative IRQ numbering) made it fail every time. One gap was found and closed: a delay bug that affects TX and RX equally was invisible to the loopback, so the independent TX monitor was added.

**Not covered:** WAIT with JMPPIN source, MOV STATUS, MOV to PINDIRS and PUSH noblock on a full FIFO are implemented but not exercised.

</div></details>

<snip src="Fpga/Sim/Programs/TestIsaA.pio" title="TestIsaA.pio"></snip>

<snip from="^enum Slot" src="Fpga/Sim/PioEngineTb.cpp" title="PioEngineTb.cpp: the blocks of each test" to="^constexpr uint64_t SM_IDS"></snip>

### Slave models {#models}

The devices on the pins are C++ classes (`Fpga/Sim/*Model.h`), part of the testbench. `ClockBench.h` calls the testbench's `settle()` after every evaluation of the design; the models read the bus there and set the inputs they drive, and the design is evaluated again at the same time, so a model reacts as fast as a continuous assignment would. A model that waits (clock stretching, the keyboard's clock) asks for a step at a later time.

<div class="cards">

<div class="card">

#### SpiSlaveModel

Behavioural SPI slave with a 32-bit message and selectable CPHA.

</div>

<div class="card">

#### I2cSlaveModel

A 256-byte register file behind a 7-bit address on an open-drain bus. Optional clock stretching (`stretchNs`) and counters for starts, stops and the timing minima (start hold, stop setup).

</div>

</div>

<snip from="^class" src="Fpga/Sim/SpiSlaveModel.h" title="SpiSlaveModel"></snip>

<div class="card">

#### Ps2DeviceModel

A keyboard on an open-drain bus: it clocks at 12.5 kHz, answers reset, LED, echo, identify and enable-reporting commands, asks for a resend after a bad parity bit, and measures the clock inhibit it saw.

</div>

<div class="card">

#### SwdTargetModel

A multidrop debug port (SW-DP v2 behaviour) with DPIDR, ABORT, CTRL/STAT, SELECT and RDBUFF, WAIT injection and the protocol's turnaround timing.

</div>

<snip from="^class" src="Fpga/Sim/I2cSlaveModel.h" title="I2cSlaveModel"></snip>

<snip from="^class" src="Fpga/Sim/Ps2DeviceModel.h" title="Ps2DeviceModel"></snip>

<snip from="^class" src="Fpga/Sim/SwdTargetModel.h" title="SwdTargetModel"></snip>

## UART host link tests {#linkTests}

These build up from one module to the board top level (`make loaderSim`).

| Test | Level | What it checks |
|---|---|---|
| `HostUartRxTb` (C++) | receiver | Back-to-back bytes; senders 3 % slow and 3 % fast; a bad stop bit gives one error and no byte; a 20-bit break gives one error; a quarter-bit glitch is ignored |
| `HostUartTxTb` | transmitter | Levels at 234 clocks per bit, `ready` low while sending, back-to-back bytes decoded by an independent receiver |
| `ProgramLoaderTb` | parser + loader + config regs + RAM | A good load frame (all 26 settings and the words); reload while running; statuses 1–4; noise and a stray magic byte; a 32-word program |
| `DataPushTb` | parser + loader + DataPush | Status 5 while stopped; word order; status 6 (and the exact fit); nothing pushed for a bad frame; the 8-word maximum |
| `HostResponderTb` | responder with a stub FIFO | Exact acknowledgement and data frame bytes and checksums; the word cap; acknowledgement before data; a slow transmitter loses nothing |
| `PioLoadTb` | `PioLoadCore` end to end | Frames made by `PioLoad.py` and `PioSpi.py` go in bit by bit; SPI mode 0 and 1 transfers match the slave both ways; corrupted frame (status 1, engine stopped); bad type and length; status 6; reload and transfer again |
| `PioI2cTb` | core + pads + two I2C slaves on a `tri1` bus | Write, write-restart-read, end markers, an unanswered address (halt with SCL low), reload recovers, clock stretching against 0x51, lines released between transactions, start hold and stop setup at least 500 ns |
| `PioPs2Tb` | core + pads + a PS/2 keyboard model on a `tri1` bus | Reset, LED command, echo, identify, scan codes, a resend after bad parity; one clock inhibit of at least 100 µs per byte sent and none while loading; no stray words |
| `PioSwdTb` | core + pads + an SWD multidrop target model | Line reset, JTAG-to-SWD, TARGETSEL; a WAIT then OK for DPIDR; CTRL/STAT write and read back; every word, the parity and acknowledge codes seen by the target; a capture of the waveform that `SwdCapture.py` decodes in `make loaderSim` |
| `PioLoadTopTb` | board top level `PioLoadTop` | MOSI-to-MISO jumper on the pad nets: eight bytes come back (the T4 loopback); a released pad floats high; status LEDs |

<details class="detail" data-level="1"><summary>Independent frame builders</summary><div class="detailBody">

The hand-built frames (`FrameBuild.h`, used by `ProgramLoaderTb` and `DataPushTb`) and the tool-built frames (`Build/Frames/*.hex`, used by `PioLoadTb`) are independent. A layout or byte-order mismatch between the Python tools and the Verilog therefore fails the end-to-end test.

</div></details>

<snip src="Fpga/Sim/FrameBuild.h" title="FrameBuild.h"></snip>

<snip from="^module" src="Fpga/Sim/PioLoadCoreDut.sv" title="PioLoadCoreDut: the top level of the protocol testbenches (pads and pulls set per testbench in the Makefile)"></snip>

<snip src="Fpga/Sim/HostLink.h" title="HostLink.h: the host side of the UART link, shared by the loader testbenches"></snip>

<snip src="Fpga/Sim/HostUartRxDut.sv" title="HostUartRxDut: the plain-port top level of the C++ testbench"></snip>

<snip src="Fpga/Sim/HostUartRxTb.cpp" title="HostUartRxTb.cpp"></snip>

## Python tests {#pythonTests}

`make toolsTest` runs `PioFrameTest.py` (exact frame bytes, checksums for 200 random frames, divider encoding, threshold 32, bad input), `PioLinkTest.py` (response parsing with split reads, noise and bad checksums; acknowledgement and word reading with a fake serial port), `PioI2cTest.py` (the SDK's start/stop/address/data words, the end marker, echo checking, no-acknowledge detection, retry on a full FIFO) `PioPs2Test.py`, `PioSwdTest.py` and `SwdCaptureTest.py` (frame layouts, sequences, decoding, including the JTAG-to-SWD order that the board found), and the unit tests of the three Pico checks.

## Hardware tests {#hardware}

The tests use **real UARTs as the far end** (the Dock's BL702 bridge, the RP2350's UART0), so a pass means the PIO UART is a normal 8N1 UART, not merely compatible with itself.

| # | Test | Shows | Result |
|---|---|---|---|
| T1 | Pico PIO ↔ FPGA PIO | The same programs interoperate | PASS, 0 failures in over 1000 rounds |
| T2 | Pico PIO ↔ real UART | Pico PIO is a normal UART too | PASS (adapter-free variant `PioUartVsHwUart`) |
| T3 | waveform comparison | PIO frames look like hardware UART frames | PASS: bit time 8.681 / 8.681 / 8.684 µs (hw / Pico PIO / FPGA PIO) |
| T4 | UART-programmed SPI loopback | A program loaded over USB runs on the pins | PASS (one jumper wire) |
| T5 | FPGA I2C master ↔ Pico I2C slave | Open-drain pads with inverted output enable, clock stretching by silicon | PASS at 20, 53 and 100 kHz |
| T6 | FPGA SPI master ↔ Pico SPI slave | Both directions of SPI against real silicon | PASS both ways at dividers 2 to 20 (SCK 3.4 MHz to 340 kHz); divider 1 fails as documented (MISO one bit late) |
| T7 | FPGA PS/2 host ↔ Pico as a PS/2 keyboard | Open-drain pads, device-generated clock, parity, and the pad release while a program loads | PASS: nine commands with every reply right, 100 random bytes answered, three reloads added no inhibit |
| T8 | FPGA SWD master ↔ a real debug port | The SWD primitives against silicon: Arduino Due (SAM3X8E) at 1.5 MHz and a Pico 2 (RP2350, after the dormant wake-up) | PASS: DPIDR `2ba01477` (Due) and `4c013477` (Pico 2); the Pico 2 answered at 47 kHz and below on hand-held leads |

<details class="detail" data-level="1"><summary>Troubleshooting</summary><div class="detailBody">

| Symptom | Likely cause |
|---|---|
| `permission denied` opening the port | Not in the `dialout` group |
| A laptop tool is silent | Opened the JTAG port (the first `/dev/ttyUSB*`), bitstream not loaded, or another program holds the port |
| T1 LED blinks, log says timeout | TX/RX swapped, no common ground, FPGA not programmed, LCD plugged into J7 |
| Wrong bytes, not timeouts | Bank voltage or signal integrity, wrong baud |
| Pico LED stays off | Pico 2 W (no GP25 LED), wrong binary flashed, or no round finished yet |

</div></details>

<details class="detail" data-level="1"><summary>T4 procedure: SPI loopback</summary><div class="detailBody">

1. `make loadTop`, then `make loadTopProg`.
2. Wire PMOD J5 pin 5 (MOSI) to pin 7 (MISO).
3. Load `SpiCpha0.pio` with `PioLoad.py` ([example](HostTools.md#pioLoad)); expect LED2 lit.
4. `PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256` should print `PASS`.
5. Repeat with `SpiCpha1.pio`. Removing the wire makes it FAIL (bytes read back as `ff`), which proves the test goes through the pins.

</div></details>
