# A programmable protocol engine on a Tiny Tapeout tile: write-up

Entry to the Jane Street protocol emulator ASIC competition (IHP SG13CMOS5L, 8x4 tiles, deadline 2027-01-18 AoE).

> **Started 2026-12-17, updated 2026-12-21 (the design is frozen).** What is not in yet is written as *open* (section 8). Nothing here claims
> silicon: the chip is simulated, formally checked and hardened in CI, and its protocols have run on an FPGA and against a Pico 2.

## 1. The idea in one paragraph

The chip does not contain a UART, an SPI or an I2C block. It contains two small processors that run the Raspberry Pi
PIO instruction set (nine instructions, side-set, delay, wrap, fractional clock divider, FIFOs, autopush and
autopull), and a loader that fills them over a serial line. A protocol is a short `.pio` program. The same assembled
program runs on a Pico 2's hardware PIO, on an FPGA, and on this chip, so every protocol was checked against real
hardware before it was ever put in a testbench for the chip.

## 2. How it was designed

The order mattered more than any single decision: **the reference first, the chip last.**

**Choosing the architecture (October to November 2026).** The brief rewards flexibility, so the chip is a processor, not a
set of protocol blocks. The instruction set is the RP2040/RP2350 PIO, unmodified, for one reason: a Raspberry Pi Pico 2 is
a free, independent reference for every protocol. If the FPGA and the Pico disagree, the FPGA is wrong. One assembler
(`pio-parser`, the crate behind embassy's `pio_file!`) builds both, so the instruction words cannot drift. No protocol is
in the hardware: a program and its settings (43 bytes) arrive in a checksummed frame, and the host link that loads them is plain
RTL because it has to work before any program does. Each decision, its price and its reason is in
`docs/Site/Design.md`.

**Proving the idea on an FPGA and a Pico (November to early December).** UART, SPI, I2C, PS/2, SWD, JTAG, USB low-speed
and a CRC unit, each checked on the board against the Pico or a real device (T1 to T15). The board found what
simulation had not: the first generic engine reached only 25.5 MHz against 27 (a pin writer written as a 32-iteration
loop), an I2C probe that read an absent device as an acknowledgement, a stalled autopush that corrupted the word it
finally pushed, and SPI at divider 1 reading a bit late. Each is a dated entry with its fix in `Design.md`.

**Adding proofs (4 to 9 December).** Bounded and then unbounded proofs of the FIFO, the clock divider, the instruction
set, the program SRAM and the host link; equivalence checks of the source against the synthesised and the routed
netlist. The proofs found real bugs the testbenches had missed: the clock divider at 65535, and two EXEC bugs
(5 December).

**Taking it to silicon (from 3 December).** A Tiny Tapeout top level, then the flow, in this order:
1. *One source.* The FPGA and the chip build from the same SystemVerilog in `src/`; the converted copy (sv2v) was
   dropped for yosys-slang so no second version could drift.
2. *The gate-level test.* Added early (9 December), because the netlist is what is fabricated. Its first catch was a
   receiver counter without a reset.
3. *Memory.* The program memories went into IHP SRAM macros and the TX FIFOs into dual-port macros (64 words, so a
   USB packet fits). The RX FIFOs were tried in macros too and went back to flops (16 words, 12 December): with four macros
   the routing did not fit (`Asic/README.md`). An engine can join its FIFOs instead (`joinRx`, 20 December): its TX FIFO's
   macro becomes a 64-word RX FIFO, which the Ethernet receiver uses to keep a whole frame of up to 252 bytes.
4. *Clock.* 10 MHz, then 30 MHz (12 December), with the UART divider, frame timeout and LED stretch scaled to match.
5. *Routing.* The build with macros first failed global routing while a reference build passed (13 December). It
   closed through a chain of small flow changes, each recorded with its reason: area-first synthesis, a lower global
   routing adjustment, a wider macro halo so no sliver of cell rows is left between macros (it shorted VPWR to VGND),
   the macros in one row along the bottom with their pins facing up, antenna-repair passes, and KLayout's DRC in place
   of Magic's, which rejects the IHP macros. The flow additions the stock Tiny Tapeout flow lacks are in `Asic/README.md`.
   gds, the gate-level test and the precheck passed on 15 December and the work was merged to `cmos5l` (pull request 1, 16 December).

**Stretch: 10BASE-T Ethernet (from 10 December), with gates.** Not MII pins to an outside PHY: our own PHY in the chip.
It was built in steps that each had a check, and the plan in `Fpga/Ethernet/TODO.md` lists a stop condition per step.
Receiver and transmitter on the FPGA; recordings of a real PHY's line as reference data (T17); a formal round trip of
transmitter into receiver; our PHY on the board, looped back (T19, first at 120 MHz, then at 60 MHz); then the chip trial on its own
branch with an area gate (+5 %) and a clock gate (the core's longest path is about 23 ns, the PHY needs 6 clocks a bit,
so the PHY runs on the chip clock and the core on half of it). The trial was to merge only if gds, the gate-level test and
the precheck all passed in time, otherwise `cmos5l` ships unchanged. gds and the gate-level test passed and it merged into
`cmos5l` on 2026-12-18; the precheck, run on it on 2026-12-20, passed, and passed again on the final build (`33b45cb`). The tag `cmos5lFallback` marks the last
`cmos5l` without the PHY, so the submission can go back to it.

**A faster host link (18 to 19 December).** 115200 baud is slow next to an Ethernet engine: loading the two MAC programs and one
frame took 16.5 ms of the 22 ms the gate-level Ethernet test simulates. So the chip's UART went to 3 Mbaud, which is exactly
10 clocks a bit at the core's 30 MHz, and which the Dock's FT2232H makes from its own clock. It was tried on the FPGA first
(`make fastUartTop`, 9 clocks a bit at 27 MHz; that target is gone, the FPGA build is now the chip's own top at 30 MHz): the CRC check passed four times (252 of 252) and the SPI loopback in both modes
(`docs/Site/HardwareTests.md`). A sweep of 2.6 to 3.5 Mbaud was answered only at 3.0 and 3.1: the receiver has no slack to spare.
The Dock's USB connection dropped several times until a USB-C cable was used, so a faster link needs a good cable. On the chip
the change found something the slow link hid: `ClockHalf` holds the core clock still while `rst_n` is low, so the UART transmit
flop was not reset until a few clocks after release, and `uo[0]` showed a 0.5 us low pulse, invisible at 115200 and a stray
start bit at 3 Mbaud. `bootN`, from the reset delay chain `ClockHalf` already had, keeps the pin high until the core's reset has
run (one gate). Two benches had assumed the old rate and were corrected, not worked around: the PIO UART under test keeps its
own 115200, and the Ethernet bench now idles for a full link pulse period. The gate-level suite went from 2,138 s to 44 s.

**What stayed the same throughout**
- *Check against an independent reference* before trusting a model: the Pico for protocols, recordings for Ethernet.
- *Test in layers*, small benches first, so a failure localises.
- *Every claim comes from a run:* CI on every push, the results dated in `docs/Site/HardwareTests.md`.
- *Gates before work:* a trial branch has numbers to meet (area, timing, gds) before it earns a merge.
- *When a check fails, fix the cause.* The `idx` reset (17 December) was not worked around: the trace through the
  netlist showed the gate-level `X` could never clear, and a reset costs no area.

## 3. Flexibility: what it can run, and how it is reprogrammed

- **Any PIO program.** Program memory (64 words each) and every engine setting (pin bases, shift directions, clock
  divider, autopush and autopull thresholds, side-set, wrap) are loaded over the UART pin, in checksummed frames
  (`docs/Site/HostLink.md`). Nothing about a protocol is fixed in the silicon.
- **Protocols run so far** (programs in `Pico/src/PioPrograms/`, checked on the FPGA against a Pico 2 or a real device,
  `docs/Site/HardwareTests.md`):

  | Protocol | Checked against |
  |---|---|
  | UART | Pico PIO, the Pico's hardware UART, waveform within 0.04 % (T1 to T3) |
  | SPI, modes 0 and 1 | Pico, dividers 2 to 20 (T4, T6) |
  | I2C | Pico, 20, 53 and 100 kHz (T5) |
  | PS/2 | Pico (T7) |
  | SWD | Arduino Due, Pico 2; up to 1.5 MHz (T8, T10) |
  | JTAG | Arduino Due, Pico TAP, 30 of 30 (T9) |
  | USB low speed, host | Pico, 43 of 43; two-engine and one-engine versions (T11 to T14) |
  | CRC16 and XOR by the engine | 252 of 252 answers (T15) |
  | 10BASE-T Ethernet | a real PHY (T16, T17) and our own PHY looped back; on the chip's own RTL 100 of 100 frames of 26 to 244 bytes, a bad FCS caught 4 of 4 (T19) |

  **On the chip's own settings** (30 MHz core, 64-word TX and 16-word RX FIFOs, program memory in the SRAM macros, frames of
  the ASIC target; the `<Name>SramTb` benches of `make loaderSim`, at 3 Mbaud, all passing in CI on every push): SPI (the loader bench's two
  master programs against slave models), I2C, PS/2, SWD, JTAG, UART, the CRC and XOR unit, and USB low-speed host in
  all four variants (one engine, two engines, NRZI, CRC16). These are simulations of the loader core against models of
  the other end; the real-device checks above ran on the FPGA, not on the chip.
  **10BASE-T** runs on the chip top in simulation (`PioAsicEthernetTb`, five frames of 25 to 244 bytes out and back through the PHY, the FCS checked on the chip) and is in
  `cmos5l` since 2026-12-18. Gate level covers four tests (`test/test.py`): a blink program, a bad checksum, a pad input, and a
  10BASE-T frame out through the PHY and back through the receiver with a good FCS, on the synthesised and on the routed
  netlist; not the other protocols. A gate-level UART loopback would be the cheapest to add; it is not there.
- **Two engines, so a protocol can use both.** USB host and full-duplex UART use one for each direction. Ethernet uses
  one as the transmit MAC and one as the receive MAC.
- **Reprogramming is the test.** The Ethernet and USB programs were written after the loader was frozen, with no change
  to the engine. What the protocols did change in the hardware is short and recorded in `Design.md`: I2C showed that an EXEC'd
  instruction ignored its delay and side-set (fixed in `PioExecute`); USB and Ethernet use the engine's CRC unit for CRC16 and the
  FCS; and Ethernet needed a PHY next to the engines, because PIO is too slow for 10 Mb/s Manchester on its own at this clock.

## 4. The architecture

Block diagrams of the chip from outside, the top level and clocks, the core, one engine slice and the 10BASE-T path are in
`docs/Architecture.md`, with a review of the trade-offs. In short:

- `PioEngine`: the state machine; a 64-word TX FIFO in an SRAM macro and a 16-word RX FIFO in flops, or one 64-word RX FIFO
  when joined (`joinRx`); the CRC unit that offloads checksums
  (what it saves: USB CRC16 and Ethernet FCS).
- `PioLoadCore`: UART receiver, frame parser, loader, responder (acks every frame with a status). Frames can start and
  stop an engine, set its pins, push words, read words, and raise the IRQ flags the programs use to hand over.
- Clocking: a 60 MHz chip clock in. The PHY runs on it (6 clocks a bit, the receiver on both edges); the engines and the host
  link run on half of it, 30 MHz (`src/ClockHalf.sv`), because the core's longest path is about 30 ns at the slow corner. The UART baud divider is
  derived from the 30 MHz. `ClockHalf` holds the core clock still in reset; `bootN` keeps the UART output high until the core's own
  reset has run.
- Pins: `ui[0]` UART RX and `uo[0]` UART TX (3 Mbaud, 8N1), `uio[7:0]` PIO pins 0 to 7, `uo[1..4]` status LEDs (running,
  rejected, UART error, activity). Ethernet: `uo[5]` TD+, `uo[6]` TD-, `ui[1]` RD+, `ui[2]` RD-, and the strap `ui[7]`: low holds
  the PHY in reset and the chip behaves as it did before the PHY.

## 5. What is unusual

1. **One source, three targets, and a free independent reference.** The FPGA, the chip and (through the same assembled words)
   a Pico 2 run the same programs, so every protocol was checked against hardware that is not ours before the chip's testbenches
   were written.
2. **An own 10BASE-T PHY in the chip.** Manchester coding, link pulses and clock recovery in a few small modules, checked against
   recordings of a real PHY's line and by a formal round trip, and run on the board at the chip's 60 MHz. Only the analog side
   (line driver, magnetics) is outside.
3. **The SRAM macro flow additions** (`Asic/README.md`) that the stock Tiny Tapeout flow lacks: the macro placement, halo,
   antenna passes and KLayout DRC that let a design with program and FIFO memories in IHP macros close routing.

Smaller: the engine's CRC and XOR unit, whose answers the host tools check against a software model (T15).

## 6. Verification

- **Simulation:** Verilator testbenches for the engine, the host link, each protocol and the chip top
  (`make sim`, `make loaderSim`), at the chip's own settings (`*SramTb`).
- **Formal:** SymbiYosys proofs, 44 tasks (40 in `make formal`, 4 in `make formalEthernet`), run on every push
  (`docs/Site/Formal.md`). Proven: the FIFO against a reference model (12 tasks; not the SRAM version
  that is the chip's TX FIFO, which only simulation covers), the clock divider's tick timing, the
  instruction set against a model written from the datasheets (11), the program SRAM against the flop version, the host link's
  frame parser (3) and responder and UART transmitter (9), and the Ethernet transmitter into receiver round trip, at 120 MHz and at the chip's
  settings (60 MHz, 6 clocks a bit, the receiver on both edges; bounded, 700 clocks, with ideal wires). The proofs found three
  bugs that every simulation had missed: a clock divider of 65535 with a fraction (a 16-bit wrap), an `out exec` with a delay,
  and an EXEC'd instruction that was itself an EXEC.
- **Equivalence:** EQY of the source against the synthesised and the routed netlist (`make formalSynth`,
  `make formalNetlist`). The routed netlist of the submitted build (`33b45cb`) proves equivalent to its SystemVerilog: all
  3,087 partitions, one per flip-flop and output, unbounded (2026-12-21). The SRAM macros are black boxes: every signal into
  them and every use of what they return is proved, their insides are the foundry's.
- **Gate level:** cocotb on the synthesised netlist and on the routed one, on every push. It covers four tests: load and run, a bad
  checksum, a pad input, and a 10BASE-T frame through the PHY and back. It has caught two flops without a reset that the gate
  simulator could never clear (a receiver counter on 9 December, `core.responder.idx` on 17 December); a reset fixed both. It checks
  only the paths its four tests reach.
- **Hardware:** T1 to T19 on the FPGA and a Pico 2, dated, in `docs/Site/HardwareTests.md`; on the chip's own top
  (`ChipFpgaTop`, 3 Mbaud) the smoke set S1 to S6 and the Ethernet loopback T19 passed on 2026-12-20, on RTL identical to the
  submitted build.

## 7. Implementation results

| | Value |
|---|---|
| Process, tiles | IHP SG13CMOS5L, 8x4 |
| Area, without the PHY | 342,687 µm² (yosys, second "Chip area" line, macros not included) |
| Area, with the PHY | 361,561 µm², 25,485 cells, at `33b45cb`, the submitted build (yosys, standard cells, macros not included; 360,204 at `75f8fdb` before `joinRx`) |
| After placement and routing | 35,620 cell instances (standard cells, with buffers; fill cells not counted), 500,094 µm² of standard cells and 4 SRAM macros of 135,723 µm²; utilisation 52.6 % of the core |
| Clock | 60 MHz in, the PHY on it, the core and the host link on half (30 MHz) |
| Host link | 3 Mbaud 8N1, 10 core clocks a bit |
| Timing, three corners, after routing | no setup and no hold violations at `33b45cb` (`gds`, corners nom_fast 1.32 V −40 °C, nom_typ 1.20 V 25 °C, nom_slow 1.08 V 125 °C); worst setup slack 3.48 ns, worst hold slack 0.17 ns |
| Highest clock the paths allow, slow corner | `clk` 126.4 MHz (60 MHz needed); `clkHalf` 33.5 MHz (30 MHz needed: 11.7 % margin, the thinnest figure here) |
| Highest clock the paths allow, typical and fast corners | `clk` 195.6 and 287.5 MHz; `clkHalf` 53.9 and 84.0 MHz |
| DRC, LVS, antenna | at `33b45cb`: KLayout DRC clear; LVS clear; antenna violations 0. Magic DRC is off because it rejects the IHP SRAM macros (`Asic/README.md`) |
| Warnings left | max slew (35 at the slow corner, 3 each at the others) and max capacitance (9 in each corner), and max fanout (15), reported as warnings by LibreLane, not failures. The flow's gating checks (setup, hold, DRC, LVS, antenna) are clear. Which nets they are on was not looked at (decided 2026-12-20: timing and signoff pass with margin); the per-corner reports are in the `GDS_logs` artifact (330 MB) |
| Gate-level test | 4 of 4 pass, on the synthesised netlist (`synth`) and on the routed one (`gds`, `gl_test`); the four tests take about 1.5 to 2 minutes in CI |
| Tiny Tapeout precheck | part of every `gds` run since 2026-12-20; it passed on 15 December (before the PHY) and on the final build `33b45cb` (all seven workflows passed, `gds` run 50645064212) |
| Equivalence | the routed netlist of `33b45cb` equals its SystemVerilog, 3,087 of 3,087 partitions (2026-12-21) |

## 8. Limits, stated plainly

- No silicon yet; results are simulation, CI and FPGA.
- The chip's RTL has run at 3 Mbaud on the FPGA (`ChipFpgaTop`: the host link, the smoke set S1 to S6, the Ethernet loopback
  T19), and the chip is checked in simulation, at gate level and by equivalence; it has not been on silicon.
- Ethernet frame sizes: the chip sends frames of up to 244 bytes (its 64-word TX FIFO) and keeps the first 252 bytes of a
  received frame (engine 1 with its FIFOs joined), checking the FCS of the whole frame. It buffers one received frame, which
  the host link drains in about 1 ms, and it does not filter addresses, so a busy network loses frames (each one's FCS then
  reads bad). Full 1518-byte frames are not stored.
- Open: the 60 MHz clock input. The demo board can make it (1 Hz to 66.5 MHz, set in software) and `info.yaml` says 60 MHz, but
  whether whoever runs the chip sets the clock from `info.yaml` is not known. With 30 MHz in, the core runs at 15 MHz and the UART
  baud and the frame timeout are wrong by 2. The PHY's tolerance (about ±100 ppm) needs the board's 60 MHz to be that exact.
- Open: what a floating `ui[7]` reads on the board (low holds the PHY in reset).
- Not looked at: which nets carry the slew and capacitance warnings.
- Not run on the board (decided 2026-12-20, the main board tests being done): T8 (SWD against a real debug port) and T9 against the
  Due on the chip's own top, the error steps of T4, and the SPI and I2C clock rates on the analyser.
- Checked 2026-12-20: every flop of the routed netlist for a value that never becomes known in the four gate-level tests (`Tools/GateLevelXCensus.py`): 859 of 2,994 never do, all storage and data paths the tests do not reach, none a counter, pointer, state or flag. Not shown: a flop an untested scenario leaves X.
- Analog parts of 10BASE-T (line driver, magnetics, receive bias) are outside the chip.

## 9. How to reproduce

From a checkout with the OSS CAD Suite and the IHP PDK in `~/.ciel` ([ASIC top level](Site/TopLevel.md#asicTop)):

```
make sim          # the Verilator benches, the protocol ones at the chip's settings and with its SRAM macros (*SramTb)
make asicTest     # cocotb on the RTL: load and run, bad checksum, pad input, 10BASE-T through the PHY
make formal       # 40 SymbiYosys tasks (and make formalEthernet: 4 more, the PHY's round trip at the chip's 60 MHz among them)
make asicSynth    # the gds flow up to synthesis, about a minute; the gate-level tests run in CI (synth and gds workflows)
make && make prog    # the FPGA board build (the chip itself, ChipFpgaTop) and load; then
python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 --clkDiv 4 --inBase 2 --outBase 0 \
        --outCount 1 --sideBase 1 --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
python3 Tools/PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256
```

The FPGA build (`ChipFpgaTop`) is the chip's own top at 3 Mbaud, and the tools default to that rate (`PIO_BAUD` overrides it). The board tests and
their dated results are in `docs/Site/HardwareTests.md`.
