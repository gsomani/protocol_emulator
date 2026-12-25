---
title: Tests
group: Verification
order: 11
---

{.lead}
All simulation tests run with `make sim`, which needs no hardware. [Hardware tests](HardwareTests.md) T1 to T19 and the smoke set check the design on the board against real UARTs, real debug ports, a Pico, an Ethernet PHY and a laptop. [Formal proofs](Formal.md) (`make formal`) cover every input of the FIFO, the clock divider, the instruction set, the SRAM program memory and the host link.

{.crumb}
**Level 1 · System.** How [the design decisions](Design.md#decisions) are checked. From small testbenches up to the board top level; the board itself is on [Hardware tests](HardwareTests.md).

## Simulation overview {#simOverview}

<div class="flow">
<div class="node sw"><b>make sim</b></div><span class="arrow">→</span>
<div class="node sw"><b>toolsTest</b><small>Python unit tests</small></div>
<div class="node sw"><b>loaderSim</b><small>UART link testbenches</small></div>
<div class="node sw"><b>PioEngineTb</b><small>ten engine tests on 19 PioBlocks</small></div>
</div>

Every testbench is a C++ program (`Fpga/Sim/<Name>Tb.cpp`, built on the shared `ClockBench.h`) that drives a SystemVerilog top level with plain ports (`<Name>Dut.sv`: the design, and where a test needs them the behavioural device models and the open-drain buses). Verilator (`--cc --exe --build --timing`) compiles both into one executable, `Build/Verilator/<Name>Tb/V<Name>Tb`; `make -j sim` builds them in parallel. They need no hardware. Each gives `ClockBench.h` a limit of simulated time, after which it prints `TIMEOUT` and fails, so a wait for something that never happens ends. `make sim` builds and runs all of them (read the list in `tbName` of the Makefile). `loaderSim` runs all but `PioEngineTb`: the five link-module testbenches, `PioFifoTb` at four depths and on the SRAM macro, `PioAsicTb` (the chip's top), the testbenches over the UART link (`linkTbs` in the Makefile, at the chip's settings: 30 MHz core clock, its baud, FIFOs and frame size, memories as flops), `PioAsicEthernetTb` (the chip's top with the Ethernet PHY looped back), the link testbenches built a second time as `<Name>SramTb` (the chip's SRAM macros), and `EthernetTXTb`, `EthernetRXTb` (the 10BASE-T transmitter and receiver; each module is its own top level, without a `Dut.sv`) and `EthernetRecordingTb` (both against the recordings of a real line). It ends with the checks of what some of them wrote: the frames decoded by `PioEthernet.py`, our transmitter against each recording (`EthRecorder.py compare`), and the SWD waveform `PioSwdTb` recorded, decoded by `SwdCapture.py`. `engineSim` then runs `PioEngineTb`. `PioLoadTopRMIITb` (the Dock's RTL8201F top) is not built: that top is not converted to the chip's 60/30 MHz clocks yet, it still runs at 27 MHz. The C++ testbench owns the clock and time, so there are no delta-cycle races: an input it sets is seen by the design at the next rising edge, and an output read after `clocks(n)` is the state just after that edge. The protocol testbenches share one top level, `PioLoadCoreDut.sv`. Expected end of output includes `PASS: PioEngine testbench`. A failure prints `FAIL <check>: got <x> want <y>`, a `FAILED: n error(s)` summary, and the program exits with 1.

<snip src="Fpga/Sim/ClockBench.h" title="ClockBench.h: time, clock, checks and waveform shared by the C++ testbenches"></snip>

<div class="why"><b class="whyTitle">Why layers</b>

A failure in a big test says little. The link modules have their own testbenches, from a single module up to the board top level, so a fault is localised before the engine is blamed. The engine is then checked against behavioural SPI, I2C, PS/2 and SWD models, the echo runs at real timing, and only the hardware tests use real devices, with the Pico as the reference.

</div>

## PioEngineTb: the engine {#engineTests}

`PioEngineTb` runs ten tests one after the other on one top level, `PioBlockDut`: 19 `PioBlock`s (program RAM + engine) side by side, every port of every block an array the C++ testbench drives. Before the reset ends the testbench writes each block's program through its write port, from the assembled `Build/<Name>.hex` and `.json` (`PioBlockBench.h`), and sets each block's settings. What connects blocks (a UART line from one engine's pin to another's, two engines sharing their IRQ flags) and the SPI slaves are C++ too. The Makefile sets the blocks' `SM_ID`s and FIFO depths, and the `Slot` enum of the testbench says which block belongs to which test. The engines of a test stay disabled until its function starts them: `runIsa`, `runAuto`, `runUartLoop`, `runFrameErr`, `runSpi`, `runStall`, `runShare`, `runCrc`, `runRel` and `runJoin`. It prints one PASS line only if all ten finish without errors. A monitor in the testbench drains the RX FIFOs into arrays.

<snip from="^module" src="Fpga/Sim/PioBlockDut.sv" title="PioBlockDut: N_BLOCKS PioBlocks with plain array ports"></snip>

<snip from="^struct PioProgram" src="Fpga/Sim/PioBlockBench.h" title="PioBlockBench.h: programs and settings of the blocks"></snip>

<snip from="^int main" src="Fpga/Sim/PioEngineTb.cpp" title="PioEngineTb.cpp: the tests, one after the other"></snip>

| Module | Program | What it checks |
|---|---|---|
| `PioIsaTest` <small>(two blocks, `isaSet`)</small> | `TestIsaA.pio`, `TestIsaB.pio` | Every instruction family. A: `mov` (plain, invert `~`, bit-reverse `::`), `in` with right shift, `jmp x--` loop, `jmp pin`, `jmp !x`, `jmp x!=y`, `set`, `push`; expects 7 words `00000015`, `FFFFFFEA`, `A8000000`, `01230000`, `FFFFFFFF`, `A5000000`, `00000007`. B: `pull` block/ifempty/noblock, `out` to X/Y/pins, `out exec` (runs `set x, 9`), `push iffull` no-op, `irq` set/clear/wait, `wait gpio`, side-set, `set pins`, `set pindirs`; expects `0000BEEF`, `0000DEAD`, `00123456`, `00000009`, `00000011`, `pinsOut = 0000017F`, `pinsDir = 00000003`, IRQ flags `0x40`. |
| `PioAutoTest` | `TestAuto.pio` | Autopush at threshold 16 (`1A1A0000`) and autopull across two TX words (`BE`, `BA`, `44`) |
| `PioUartLoopTest` | `UartTx` + `UartRx` | Loopback of `Hello\x55` at divider 1.0 and at the real divider 29 + 76/256, no IRQ flags set; plus an *independent* TX waveform monitor (start bit low, byte `0x48` (`H`) LSB first, 8 clocks per bit, stop high) |
| `PioFrameErrTest` | `UartRx`, `SM_ID = 1` | Good byte, byte with low stop bit (dropped, RX level unchanged, IRQ flag 5 = 4 + `SM_ID`), good byte |
| `PioSpiTest` | `SpiCpha0/1` | Both modes at dividers 2 and 4 through a `PioBlock`, reloading the program between runs, against `SpiSlaveModel` ([below](#spiTest)) |
| `PioAutopushStallTest` | hand-coded `in pins,8 ; jmp 0` | Autopush at 16 bits into a 4-word RX FIFO nobody reads: after the engine has stalled on a full FIFO, the FIFO is drained slowly and all eight words (the last four pushed after the stall) are `0000A5A5`; an engine that keeps shifting while stalled pushes `A5A5A5A5` |
| `runJoin` | hand-coded: `push` of 31 down to 0 | The FIFOs joined (`joinRx`) in a block with a 16-word TX FIFO and a 4-word RX FIFO (`RX_FIFO_LOG2`), as the chip's 64 and 16: 16 words go in before the push stalls, the TX side reads full with level 0, a word written to it is not taken, and all 32 words come out in order |
| `runShare` <small>(two blocks)</small> | `TestShareA`, `TestShareB` | Two engines sharing the IRQ flags ([PioLoadCore](TopLevel.md#pioLoadCore)): a stopped engine's copy follows the other's flags, `wait 1 irq` consumes a flag, relative flag numbers, and a set and a clear in the same clock (set wins); the flags are reset only by the reset, not by stopping an engine, as on silicon |
| `runCrc` <small>(five blocks)</small> | `TestCrcA` to `D`, `TestXor` | [The CRC unit and XOR](Engine.md#extensions), expected words from `Tools/PioCrcModel.py`: CRC-16/USB of `123456789` is `B4C8`, CRC-16/XMODEM `31C3` (read left-aligned), the `CRC good` status, `in crc`, a stopped unit that does not move and one that resumes, a reload of the init value, CRC-5/USB, odd parity bits, and XOR on X, OSR and ISR |
| `runRel` | `TestRel.pio` (57 words, relative) | [Relative jumps](Engine.md#relativeJumps): every region a jump has to skip is filled with `set x, 31`, so a wrong target changes a later push; one TX word, 46, makes `out pc, 6` jump above address 31, which silicon's 5 bits cannot reach |

<details class="detail" data-level="1"><summary>How the test programs and expected values work</summary><div class="detailBody">

Each block of `PioBlockDut` is wired with `PioProgramCfgIf`, `PioClockCfgIf`, `PioPinCfgIf`, `PioShiftCfgIf`, `PioPinsIf`, `TxPortIf` and `RxPortIf` instances, the same interfaces the real designs use; the testbench sets their members (`BlockConfig`), and the wrap and side-set settings come from the assembler's `.json`.

The test programs are ordinary `.pio` files assembled by the same tool as the real ones, so the tests also exercise the assembler. Each pushes known results to the RX FIFO; a monitor drains the FIFO into an array and the test compares it with expected words. The expected values were derived from the PIO instruction set documentation, not compared with silicon.

The engine testbench was validated by **mutation**: deliberately breaking the engine (ignoring delays, bit-reverse, IN shift direction, the `jmp x--` decrement, relative IRQ numbering) made it fail every time. One gap was found and closed: a delay bug that affects TX and RX equally was invisible to the loopback, so the independent TX monitor was added.

**Not covered:** WAIT with JMPPIN source, MOV STATUS, MOV to PINDIRS and PUSH noblock on a full FIFO are implemented but not exercised. These are simulation tests only; the board results are on [Hardware tests](HardwareTests.md#hwResults).

</div></details>

<snip src="Fpga/Sim/Programs/TestIsaA.pio" title="TestIsaA.pio"></snip>

<snip from="^enum Slot" src="Fpga/Sim/PioEngineTb.cpp" title="PioEngineTb.cpp: the blocks of each test" to="^constexpr uint64_t SM_IDS"></snip>

### SPI on the generic block {#spiTest}

`runSpi` writes the SPI master programs from `Pico/src/PioPrograms/` ([SPI](PioPrograms.md#spi): `SpiCpha0.pio`, mode 0; `SpiCpha1.pio`, mode 1; 4 PIO cycles per bit, SCK on the side-set pin) into a `PioBlock` through its program write port and runs them against `SpiSlaveModel` (32-bit message, selectable CPHA). Pins: MOSI 0 (OUT), SCK 1 (side-set), MISO 2 (IN); chip select is a testbench signal. Frames are 8 bits, MSB first (shift left, autopush and autopull threshold 8).

Four runs reuse the same block, reloading the program and configuration between them: mode 0 and mode 1 at divider 4, then at divider 2, sending four bytes each time. Each run checks that the four RX words equal the bytes the slave sent, that the slave received the four bytes the master sent, and that SCK is idle low afterwards. Loading the wrong program makes the test fail.

At divider 1 the MISO bytes come back shifted by one bit (the [input synchroniser](Engine.md#inputSync) delay), so the test uses dividers 2 and 4. The SPI programs also run on the board: the [T4 loopback](HardwareTests.md#hwT4), and against the Pico's SPI slave `Pico/src/bin/SpiSlaveCounter.rs` in [T6](HardwareTests.md#hwT6).

### Slave models {#models}

The devices on the pins are C++ classes (`Fpga/Sim/*Model.h`), part of the testbench. `ClockBench.h` calls the testbench's `settle()` after every evaluation of the design; the models read the bus there and set the inputs they drive, and the design is evaluated again at the same time, so a model reacts as fast as a continuous assignment would. A model that waits (clock stretching, the keyboard's clock) asks for a step at a later time. Besides the four below: `JtagTapModel.h` (a TAP with IDCODE `1BA00477`, a 32-bit USER register and BYPASS, also the reference for the Pico's TAP emulator), `UsbDeviceModel.h` (a low-speed USB device) and `UartModel.h` (`UartTxModel`, an 8N1 sender, and `UartMonitor`, an independent receiver).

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

These build up from one module to the board top level and the ASIC top level. `make loaderSim` runs all of them, and `make sim` runs `loaderSim`.

| Test | Level | What it checks |
|---|---|---|
| `HostUartRxTb` (C++) | receiver, 30 MHz / 115200 | Back-to-back bytes; senders 3 % slow and 3 % fast; a bad stop bit gives one error and no byte, and the next byte is fine; a 20-bit break gives one error; a quarter-bit glitch is ignored |
| `HostUartTxTb` | transmitter | Start, data and stop levels at 260 clocks per bit, `ready` low while a byte is on the wire, back-to-back bytes decoded by an independent receiver |
| `ProgramLoaderTb` | `FrameParser` + `ProgramLoader` + `PioConfigRegs` + `PioProgramRam`, bytes fed directly, frames built by hand (`FrameBuild.h`) | A good load frame (all 43 configuration bytes and the words); reload while running (run drops when the load type arrives); status 1 bad checksum, 2 bad type, 3 bad length, 4 timeout; noise and a stray magic byte before a frame; a 32-word program |
| `DataPushTb` | `FrameParser` + `ProgramLoader` + `DataPush`, with a stub of a staged 8-word TX FIFO (it counts the waiting words; a word counts as pushed only when committed) | Refused with status 5 while stopped; pushed words and order; a data frame leaves the running program alone; status 6 when the FIFO is too full (and the exact-fit case); nothing committed, and the waiting words dropped, for a bad checksum, length or timeout; the largest frame (8 words in this bench, whose FIFO is 8; the board build and the ASIC take 64) |
| `PioFifoD2Tb`, `PioFifoD8Tb`, `PioFifoD64Tb`, `PioFifoD512Tb` | `PioFifo` as the top level, one `PioFifoTb.cpp` built per depth (64 and 512 are block RAM) | Random write and read phases against a reference queue, every clock: first-word-fall-through data, level, full and empty, writes into a full and reads from an empty FIFO ignored, a push and a pop on one clock, the bypass when a word is read as it is written; mutation-checked |
| `HostResponderTb` | `HostResponder` with a stub FIFO per engine | Exact acknowledgement and data frame bytes and checksums; the type bytes `91` and `92` of engine 1 and their checksums; data frames alternating between the engines when both have words, each popping its own FIFO; the cap on words per frame; acknowledgement before waiting data; a slow transmitter loses nothing |
| `PioLoadTb` | `PioLoadCore` end to end, real UART timing, nothing but the two serial lines | Frames made by `PioLoad.py` and `PioSpi.py` go in bit by bit; data before any program (status 5); `SpiCpha0` loads and a 4-byte transfer matches the slave both ways; `SpiCpha1` loads over it; a corrupted load frame (status 1, engine stopped, data refused); bad type and bad length; a slow program makes a second data frame fail with status 6; reload and transfer again |
| `PioI2cTb` | core + `PioPads` (inverted output enables) + two `I2cSlaveModel`s on a `tri1` open-drain bus, real UART timing | The I2c program and every transaction come from `PioLoad.py` and `PioI2c.py`: write 0x50 `[10 AB CD]` (every byte echoes, registers hold the data, one start and one stop); write the pointer, repeated start, read 3 (echoes and data, the master's NAK ends the read); every transaction ends with the zero end-marker word; an unanswered address (the echo arrives, then the program halts with SCL low, no stop and no end marker); reload recovers; the same against 0x51, which stretches SCL after every byte; lines released between transactions; start hold and stop setup at least 500 ns (8 PIO cycles, so an EXEC'd instruction's delay is really applied) |
| `PioPs2Tb` | core + `PioPads` + a `Ps2DeviceModel` keyboard on a `tri1` open-drain bus, real UART timing | The Ps2 program and every byte come from `PioLoad.py` and `PioPs2.py`: FF → FA AA; ED then 02 → FA, FA (the LED command takes a second byte); EE → EE; F2 → FA AB 83; F4 → FA and eight scan codes (1C F0 1C E0 75 E0 F0 75); a byte with bad parity → FE; every device frame has start 0, odd parity and stop 1 and the low 21 bits clear; the keyboard receives each byte intact; the inhibit lasts at least 100 µs, and there is exactly one clock inhibit per byte sent, so no glitch while the program loads; lines released between transactions |
| `PioSwdTb` | core + `PioPads` + a `SwdTargetModel` multidrop debug port on a pulled-up bus, real UART timing | The Swd program and the script (`PioSwd.py scriptPhases`, frames in `Build/Frames/Swd_*.hex` and `Swd_rx.txt`): line reset, JTAG-to-SWD, line reset and TARGETSEL (the model ignores everything until it sees its ID); a DPIDR read that gets WAIT first, the abort, then OK and the IDCODE `0BC12477` with its parity; a CTRL/STAT write of `50000000` and its read-back `F0000000`; a SELECT write; every word that comes back (14), the acknowledge codes, the target's counts (2 line resets, the select sequence read as one bad request, 1 TARGETSEL, 6 requests, 1 WAIT, 4 OK, no data parity errors) and its final register values; SWCLK idles high, SWDIO is released (pulled up) after the load and driven low after the last write phase; a capture of the waveform that `SwdCapture.py` decodes |
| `PioJtagTb` | core + `PioPads` + a `JtagTapModel` TAP on a pulled-up bus, real UART timing | The Jtag program and the script (`PioJtag.py scriptPhases`, frames in `Build/Frames/Jtag_*.hex`, with the RX word counts, the clocks of each primitive and the scans to check in `Jtag_rx.txt`, `Jtag_prims.txt` and `Jtag_scan.txt`): reset, IDCODE (`1BA00477`), an instruction scan that captures `0001`, USER register writes read back one scan later (`00000000`, `CAFEF00D`), BYPASS with a one-bit delay (`A5` → `4A`), a second reset that selects IDCODE again; the 196 TCK clocks, every scan result, the TAP's counts (1 entry into Test-Logic-Reset, 2 instruction scans of 8 bits, 5 data scans of 136 bits) and its register values; TCK idles high, TDO is released |
| `PioJtagTapPioTb` | the `PioJtagTb` master (divider 8) against the Pico's PIO TAP emulator: a `PioBlock` running the assembled `JtagTap.pio` with the Pico's pin map (TCK GPIO 16, TDI and TMS GPIO 18 and 19, TDO GPIO 20) and a behavioural stand-in for core 1 that steps a `JtagTapModel` 6 clocks after each RX word | The same script and every check of `PioJtagTb`, so TDO from the PIO program, and TDI and TMS sampled at the rising edge, are proved against the real master. Sweeping the stand-in's latency showed scans correct up to 52 clocks (1.9 µs, with the high phase of TCK 1.2 µs) and wrong from 58, so the default has about 9 times margin. On the board: [T9](HardwareTests.md#hwT9) variant B |
| `PioSwdTargetPioTb` | the `PioSwdTb` master (divider 4) against the Pico's PIO SWD target: a `PioBlock` running the assembled `SwdTarget.pio` with the Pico's pin map (SWCLK GPIO 16, SWDIO GPIO 18, in and out) and a stand-in for core 1 that steps a `SwdTargetModel` 3 clocks plus 6 after each RX word | The same script and every check of `PioSwdTb`, so SWDIO from the PIO program, the sample at the rising edge and the hand-over of the line between the master's pad and the target's are proved against the real master. Sweeping the stand-in's latency showed words correct up to 22 clocks (0.8 µs) and wrong from 30, about 3.5 times margin. On the board: [T10](HardwareTests.md#hwT10) |
| `PioUartTb` | `PioLoadCore` (two engines) + `PioPads`, a `UartTxModel` peer (8N1, 115200) on RX pad 0 and an independent `UartMonitor` on TX pad 1, real timing | UartRx and UartTx loaded one after the other through the loader, as on the board (30 MHz core clock, divider 26 and 10 PIO cycles a bit, the settings of `Tools/PioUart.py`; the engine's bit is 115385 baud, 0.16 % fast): the peer's 12 bytes (including 00, FF, 55, AA) come back as RX words with the byte in bits 31:24, in order; the 8 bytes sent from the host are decoded on the TX pin exactly and in order, with no framing error; both pins idle high before, between and after; then **full duplex on the two engines**: transmitter on engine 0 and receiver on engine 1 (type `11` and `92` frames), the host sending 8 bytes while the peer sends 12; and again with the roles swapped (transmitter on engine 1 with `12` data frames). With the engine mask of `PioSlice` removed the test fails (36 errors). On the board: [T1](HardwareTests.md#hwT1) |
| `PioUsbTb` | `PioLoadCore` with the UsbHost program's pins (D+ pad 1, D- pad 2) on a USB low-speed bus (the host's pull-down on D+, the device's pull-up on D-; `UsbBench.h` flags when both drive) and a C++ low-speed device (`UsbDeviceModel.h`), real timing | A whole enumeration through the loader, the 42 data frames of `Tools/PioUsb.py script`: a 12 ms bus reset by starving the sender, GET_DESCRIPTOR at address 0, SET_ADDRESS 5, the device and configuration descriptors, SET_CONFIGURATION 1 and 3 polls; **every one of the 140 RX words the engine returns equals the Python model's prediction** (SYNC, NRZI, stuffing, CRC and EOP, so the host's samples and both codecs agree bit for bit); the device ends reset once, address 5, configuration 1, 3 reports acknowledged, no undecodable packet, host and device never driving at once, the bus idle J before and after; a sampling point moved into the next bit makes it fail (107 errors). On the board: [T11](HardwareTests.md#hwT11) |
| `PioUsbNrziTb` | `PioLoadCore` running [`UsbHostNrzi.pio`](PioPrograms.md#usbNrzi) (the transmitter with NRZI, bit stuffing and the EOP in the program) on the bus of `UsbBench.h` with no device on it, real timing; the testbench records D+ and D- at every clock while the host drives | The 4 data frames of `Tools/PioUsbNrzi.py script`: a 12 ms bus reset (a command word of its own), 23 packets, and a second reset. The packets are tokens, a handshake, empty and 8-byte data packets, runs of ones, random data and 3 packets whose last bit is a stuffed 0. For every packet: the idle J before it lasts the program's fixed time (30 to 50 clocks), every later run is a whole number of 20-clock bit times, and the symbols (1500 in all) are exactly `PioUsb.encode(packet)`, SYNC to EOP. For every reset: J, then SE0 for at least the clocks asked for and at most 8 more, then one bit time of J. One episode per command, the bus idle J with the host not driving before and after, no contention, no UART error. On the board, as the transmitter of [T12](HardwareTests.md#hwT12) |
| `PioUsbCrcTb` | `PioUsbNrziTb.cpp` built again with `-DUSB_CRC`: the same bench running [`UsbHostNrziCrc.pio`](PioPrograms.md#usbCrc) (43 words, so it needs [relative jumps](Engine.md#relativeJumps)), loaded with the [CRC unit](Engine.md#extensions) set to CRC-16/USB fed by `out` | The same 23 packets from `PioUsbNrzi.py script-crc` (4 data frames, no bus reset, which this program does not have). The host leaves out the CRC16 of every data packet and the engine computes it and sends it. Each packet's symbols must still equal `PioUsb.encode(packet)`, CRC16 included, with the same timing checks as `PioUsbNrziTb`. On the board: [T14](HardwareTests.md#hwT14) |
| `PioUsbTwoTb` | `PioLoadCore` with [both engines](PioPrograms.md#usbTwoEngines): `UsbHostNrzi.pio` on engine 0 and the receiver `UsbHostRx.pio` on engine 1, which waits for IRQ flag 0 from the transmitter and then captures 8 words of raw symbols. Same bus and C++ device as `PioUsbTb`, real timing | A whole enumeration (`PioUsbNrzi.py enumerate`, 41 data frames after the two load frames): a 12 ms bus reset, GET_DESCRIPTOR at address 0, SET_ADDRESS 5, the device and configuration descriptors, SET_CONFIGURATION 1 and 3 polls. **Every one of the 200 RX words equals the Python model's prediction**: the device's answers, or the all-ones word of a time-out. So the C++ device, which checks SYNC, stuffing, PID, CRC5 and CRC16, understood every packet, and the receiver woke at the right moment every time. The end state is the same as `PioUsbTb`'s: reset once, address 5, configuration 1, 3 reports, no undecodable packet, no contention, bus idle J. On the board: [T12](HardwareTests.md#hwT12) |
| `PioUsbNrziRxTb` | `PioLoadCore` running [`UsbHostNrziRx.pio`](PioPrograms.md#usbOneEngine), transmitter and receiver in one engine (42 words, so it needs [relative jumps](Engine.md#relativeJumps)). Same bus and C++ device as `PioUsbTb`, real timing | A whole enumeration (`PioUsbNrzi.py enumerate-one`, 40 data frames) as in `PioUsbTb`, but with no bus reset: the program has none, and the device starts in its reset state. **Every one of the 140 RX words equals the Python model's prediction**. The device ends with no bus reset seen, address 5, configuration 1, 3 reports acknowledged, no undecodable packet and no contention, and the bus is idle J before and after. On the board: [T13](HardwareTests.md#hwT13) |
| `PioCrcHwTb` | `PioLoadCore` with nothing on the pins, real timing: the run that `Tools/CrcHwCheck.py run` does on the board, replayed | The script of `CrcHwCheck.py script` (`CrcHw_manifest.txt`): six scenarios, each a load frame for `CrcOffload.pio` or `XorProbe.pio` and then one data frame per message. The scenarios are CRC-16/USB, CRC-32, CRC-16/XMODEM shifted MSB first, CRC-5/USB over bytes, an odd parity bit, and XOR. In all, 6 loads and 252 messages. Every one of the 452 words that come back (the CRC and the `CRC good` status, or the XOR result) must equal the word from `Tools/PioCrcModel.py`. No unread words or acknowledgements, no UART error. Tests [the CRC unit and XOR](Engine.md#extensions); on the board: [T15](HardwareTests.md#hwT15) |
| `PioAsicTb` | [ASIC top level](TopLevel.md#asicTop) `tt_um_pioEmulator` (`PioAsicTop.sv`) through `PioAsicDut.sv`, at 30 MHz and the chip's 3 Mbaud (10 clocks a bit, exact), with the SRAM macro model built `FUNCTIONAL`. Frames come from `Tools/AsicFrames.py` | The checks of the cocotb test `test/test.py` (run by the Tiny Tapeout CI), here run locally. Pads are released and the run LED is off before a program. A blink program loads (status 0, run LED on, pin 0 driven and toggling). A data frame of `MAX_FRAME_WORDS` words is accepted and one a word longer is refused with status 3 (`Tools/PioFrame.py` reads the limit from `src/PioAsicTop.sv`). A bad checksum gives status 1, stops the engine, lights the rejected LED and releases the pads. A good load clears that LED, and with pad 1 high its `jmp pin` keeps pin 0 low. At the end nothing is stray or unread on the link and there were no UART framing errors |
| `<Name>SramTb` <small>(14 builds, 9 without USB)</small> | Each testbench of `linkTbs`, built a second time with the chip's memories (`-GPROG_SRAM`, `-GFIFO_SRAM`, `-GRX_FIFO_SRAM` from `src/PioAsicTop.sv`, `-DFUNCTIONAL`) and the IHP SRAM macro model (`Fpga/Sim/IhpSram`): the program memories are the ASIC's SRAM macros, which read one clock late, so the engine [fetches a clock early](Engine.md#engineOverview). In `PioJtagTapPioTb` and `PioSwdTargetPioTb` only the master is affected; the Pico-side `PioBlock` keeps its flops | The same checks and the same PASS line as the testbench it is built from. So every protocol program, including the 42- and 43-word programs with relative jumps, runs unchanged through the late read. Run by `make loaderSim` after the other testbenches. The [formal proof](Formal.md) of the SRAM program memory compares it with the flop memory |
| The protocol testbenches' settings <small>(`chipTbVars` in the Makefile)</small> | `PioLoadTb` (SPI), `PioI2cTb`, `PioPs2Tb`, `PioSwdTb`, `PioJtagTb`, `PioUartTb`, the five USB testbenches (`PioUsbTb`, `PioUsbNrziTb`, `PioUsbTwoTb`, `PioUsbCrcTb`, `PioUsbNrziRxTb`) and `PioCrcHwTb` are built at the chip's settings: `PioLoadCore` as `tt_um_pioEmulator` builds it. The Makefile reads `CLK_HZ`, `BAUD`, `FIFO_DEPTH`, `MAX_FRAME_WORDS`, `PROG_SRAM`, `FIFO_SRAM`, `RX_FIFO_DEPTH` and `RX_FIFO_SRAM` from the parameters' defaults in `src/PioAsicTop.sv` (`asicParam`) and passes them as `-G` options (`make asicRxFifoDepth=8` builds the RX FIFOs with 8 words, with which they pass too). The plain builds have the memories as flops (the FPGA's, `ChipFpgaTop`); the `<Name>SramTb` builds above have the chip's: the TX FIFOs and program memories on the SRAM models (64 words), the RX FIFOs 16 words of flops. The five USB testbenches are built only when the FIFOs and frames hold a USB packet (`asicUsb`: frames and TX FIFO of at least 18 words, RX FIFO of at least 8); otherwise the chip cannot run USB and they are left out. The clock is the 30 MHz core (`CORE_HALF_NS` in `ClockBench.h`); the frames are the tools' (`Build/Frames`, [the target](HostTools.md#pioFrame)). A script may be several frames; `sendSlot` sends them one at a time and sends a frame refused with status 6 (TX FIFO full) again a little later. The USB programs count 20 PIO cycles a bit at divider 1, so a bit is exactly 20 clocks: the device model counts 20 clocks a bit, and `PioUsbNrziTb` accepts only runs that are a whole number of bits. 10BASE-T is not built this way: its PHY runs on the chip's 60 MHz clock and has its own testbenches | The same checks in every build, except where the FIFO size changes the answer: `PioLoadTb` fills the FIFO with one frame of `MAX_FRAME_WORDS` words (`DataFull`) and the next 4 words are refused (status 6), and its "bad length" frame says one word more; the testbench checks at compile time that the FIFO is as deep as that frame. Run by `make loaderSim` |
| `EthernetTXTb` | `EthernetTX` (`src/Ethernet`), the transmit half of the 10BASE-T PHY, at 120 MHz; an MII MAC model in C++ that changes TXD and TX_EN 1 to 40 clocks after it sees TX_CLK rise, and an independent line decoder (`ManchesterLineCheck.h`) on the two pads | Link pulses 12 clocks (100 ns) wide, exactly 1,920,000 clocks (16 ms) apart while idle, the first 16 ms after reset and after the last frame, none inside a frame; six frames decoded nibble for nibble (60-byte frames ending in a 1 and in a 0, single nibbles, the longest frame of 1526 bytes, frames one nibble period apart), every bit 12 clocks with its transition in the middle, the start of idle a 36-clock (300 ns) high; the pads never both high; TX_CLK 48 clocks a period, high for 24. Each of these makes it fail: a start of idle of 35 clocks, the same start of idle after a final 1 and a final 0, the halves of a bit swapped, the bits of a nibble sent MSB first, a link pulse of 11 clocks, half-bits of 5 clocks, TX_CLK high for the wrong bits of the nibble period |
| `EthernetRecordingTb` | `EthernetRX` and `EthernetTX` (`EthernetRecordingDut.sv`) against recordings of a real 10BASE-T line made on the board with `EthRecorder` (`Fpga/Ethernet/Recordings`: the Dock's RTL8201F sending 64- and 1000-byte frames, frames of 146 to 1008 bytes from the network through a router). `EthRecorder.py manifest` lists each recording with its pair and its frame (from the RMII) | Receive: each recording's pair into the two input pins must give its frame once and nothing else (one carrier; a link pulse gives none), played as recorded (a sample a clock) and moved off the samples (every edge at a random point of its 8.3 ns sample, a random phase of our clock) at −200 to +200 ppm on top of the recording's own clock, 3 seeds; margins at ±200 ppm: ±8 ns of jitter on every transition, the wires' highs 10 ns longer or shorter each side. With `+sweep` it reports more: all plays up to ±10 ns of jitter, 44 of 54 at ±12, 27 at ±14; highs −15 to +10 ns (2026-12-12). Transmit: `EthernetTX` sends each recorded RTL8201F frame, and `EthRecorder.py compare` (in `loaderSim`) checks its pads against the recording: the same bytes, TX+ alone decodes the frame (polarity), every mid-bit edge exactly 12 clocks apart and within 2 samples of the line through the recording's, a start of idle of 250–350 ns (ours 300 ns, the RTL8201F's 292–300 ns), 56 preamble bits in both. Each of these makes it fail: the received bit inverted, a 1-clock mid-bit window, no averaging in the clock loop (`LOOP_DIVIDE` 1) or too much (64), reading RD+ alone; the transmitted polarity inverted, bits MSB first, a 200 ns start of idle, 7-clock half-bits |
| `EthernetRXTb` | `EthernetRX` (`src/Ethernet`), the receive half of the 10BASE-T PHY, at 120 MHz, fed by a two-wire line model that is not tied to its clock (RD+ and RD− as two input pins read them: edges at any picosecond, up to 3 ns apart on the two wires, a partner clock 200 ppm off, random jitter on every edge, an idle line reading both low, noise on each wire on its own), and an MII MAC model that reads RXD and RX_DV at every rise of RX_CLK | Nine frames byte for byte and nothing else: 64- and 1518-byte frames at 0 and ±200 ppm with ±10 ns of jitter plus the skew, a preamble cut to 24 bits (±8 ns), a 10 ns glitch near a bit boundary, a 10 ns glitch on RD+ alone next to a mid-bit edge, a frame straight after line noise; one carrier per frame and none from link pulses, fast noise (2–40 ns between edges, 50 µs) or slow noise (50–150 ns, 200 µs); RX_CLK rises at least 40 clocks apart and high for 20, RXD and RX_DV change only at a rise. With `+sweep` it reports how many of 10 frames of 1518 bytes at ±200 ppm come through more jitter (with the skew): all up to ±12 ns, 9 at ±14, 4 at ±16, none at ±18 (2026-12-11). Each of these makes it fail: reading RD+ alone, RD+ and RD− swapped, carrier after 2 preamble bits instead of 16, the bit value inverted, no clock tracking, a second edge near a bit boundary ending the carrier, the delimiter 55 instead of D5, nibbles assembled MSB first, RX_CLK rises 10 clocks apart |

<details class="detail" data-level="1"><summary>Independent frame builders</summary><div class="detailBody">

The hand-built frames (`FrameBuild.h`, used by `ProgramLoaderTb` and `DataPushTb`) and the tool-built frames (`Build/Frames/*.hex`, written by the Makefile and read by `PioLoadTb`, the protocol testbenches, `PioAsicTb`) are independent. A layout or byte-order mismatch between the Python tools and the Verilog therefore fails the end-to-end test.

</div></details>

<snip src="Fpga/Sim/FrameBuild.h" title="FrameBuild.h"></snip>

<snip from="^module" src="Fpga/Sim/PioLoadCoreDut.sv" title="PioLoadCoreDut: the top level of the protocol testbenches (pads and pulls set per testbench in the Makefile)"></snip>

<snip src="Fpga/Sim/HostLink.h" title="HostLink.h: the host side of the UART link, shared by the loader testbenches"></snip>

<snip src="Fpga/Sim/HostUartRxDut.sv" title="HostUartRxDut: the plain-port top level of the C++ testbench"></snip>

<snip src="Fpga/Sim/HostUartRxTb.cpp" title="HostUartRxTb.cpp"></snip>

## Python tests {#pythonTests}

`make toolsTest` runs the Python unit tests in `Tools/` (no hardware; the hardware check scripts run against fake serial ports and fake targets) and the Rust unit tests of the Pico's protocol cores (`UsbDeviceCore`, `UartFrames`, `JtagTapCore`, `SwdTargetCore`, built with `rustc --test`).

* `PioFrameTest.py`: exact frame bytes, checksums for 200 random frames, divider encoding, threshold 32, bad-input rejection.
* `PioLinkTest.py`: response parsing (split reads, noise, bad checksum); acknowledgement and word reading with a fake serial port (data before an acknowledgement is kept).
* `PioI2cTest.py`: the SDK's start/stop/address/data words, the end marker, echo checking, a missing marker reported as no acknowledge, retry on a full FIFO.
* `PioPs2Test.py`, `Ps2PicoCheckTest.py`: the PS/2 odd parity bit, the word that makes the program send a byte, decoding of a device frame and each framing fault, waiting for the send-done marker, and the expected replies of the keyboard emulator.
* `PioSwdTest.py`, `SwdPicoCheckTest.py`, `SwdTargetCheckTest.py`, `SwdCaptureTest.py`: the SWD request bytes (`A5` DPIDR read, `81` ABORT write, `8D`/`A9` CTRL/STAT read/write, `B1` SELECT write, `BD` RDBUFF read, `99` TARGETSEL write), primitive words, the grouping into frames, WAIT retried and FAULT and parity errors reported against a fake multidrop target, a wrong TARGETSEL leaving the target silent, the DPIDR decoding, and the JTAG-to-SWD order that the board found ([T8](HardwareTests.md#hwT8)).
* `PioJtagTest.py`, `JtagPicoCheckTest.py`, `JtagDueCheckTest.py`, `PioUartTest.py`, `UartPicoCheckTest.py`, `PioUsbTest.py`, `PioUsbNrziTest.py`, `UsbPicoCheckTest.py`, `UsbTwoPicoCheckTest.py`, `SpiPicoCheckTest.py`, `CrcHwCheckTest.py`, `PioCrcModelTest.py`, `PioToHexTest.py`, `PioToHexExtensionTest.py`: the other protocol tools, the check scripts of the [hardware tests](HardwareTests.md), the CRC model and the assembler.

## Hardware tests {#hardware}

The same programs and host tools then run on the board: T1 to T15 passed between 2026-11-26 and 2026-12-03 on the earlier 27 MHz build, T16 to T19 are Ethernet, and the smoke set re-runs the main ones on the chip's own top (`ChipFpgaTop`, 3 Mbaud). Their setup, wiring, steps and measured results are on [Hardware tests](HardwareTests.md).

| Tests | What they check | Far end |
|---|---|---|
| [T1](HardwareTests.md#hwT1) to [T3](HardwareTests.md#hwT3) | The PIO UART is a normal 8N1 UART: frames, bit times within 0.04 % | The Pico's PIO and UART0, a logic analyser |
| [T4](HardwareTests.md#hwT4), [T6](HardwareTests.md#hwT6) | SPI from a program loaded over USB, both directions | A jumper wire, the Pico's SPI0 slave |
| [T5](HardwareTests.md#hwT5), [T7](HardwareTests.md#hwT7) | Open-drain I2C and PS/2, clock stretching, the pad release | The Pico's I2C1 slave, a PS/2 keyboard emulator |
| [T8](HardwareTests.md#hwT8) to [T10](HardwareTests.md#hwT10) | SWD and JTAG | An Arduino Due, a Pico 2's debug port, the Pico's TAP and SWD emulators |
| [T11](HardwareTests.md#hwT11) to [T14](HardwareTests.md#hwT14) | A USB low-speed host in one or two engines, relative jumps, the CRC unit | The Pico as a low-speed device |
| [T15](HardwareTests.md#hwT15) | The CRC unit and XOR | The USB serial link only |
| [T16](HardwareTests.md#hwT16), [T17](HardwareTests.md#hwT17) | 10BASE-T frames through the Dock's PHY; recordings of a real line | A router and a laptop |
| [T19](HardwareTests.md#hwT19) | Our own PHY looped back, the receive engine joined (`joinRx`) and checking the FCS: 100 of 100 frames of 26 to 244 bytes, a bad FCS caught 4 of 4 | A wire from TD to RD |
| [Smoke set](HardwareTests.md#hwSmoke) S1 to S6 | T15, T4, T1, T5, T11 and T12, T19 on the chip's own top; passed on 2026-12-20 on RTL identical to the submitted build | As in those tests |

All the FPGA-to-Pico tests share [one wiring](HardwareTests.md#hwWiring); the full table of results is [on that page](HardwareTests.md#hwResults).
