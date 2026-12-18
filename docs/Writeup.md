# A programmable protocol engine on a Tiny Tapeout tile: write-up

Entry to the Jane Street protocol emulator ASIC competition (IHP SG13CMOS5L, 8x4 tiles, deadline 2027-01-18 AoE).

> **Draft, started 2026-12-17.** Every `TODO` is a number or a result that is not in yet. Nothing here claims silicon: the
> chip is simulated, formally checked and hardened in CI, and its protocols have run on an FPGA and against a Pico 2.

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
in the hardware: a program and its 26 settings arrive in a checksummed frame, and the host link that loads them is plain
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
   USB packet fits). The RX FIFOs were tried in macros too and went back to flops (16 words, 12 December); TODO: the
   reason (the commit does not say; I believe the floorplan).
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
transmitter into receiver; our PHY on the board, looped back (T18, then at 60 MHz, T19); then the chip trial on its own
branch with an area gate (+5 %) and a clock gate (the core's longest path is about 23 ns, the PHY needs 6 clocks a bit,
so the PHY runs on the chip clock and the core on half of it). The trial merges only if gds, the gate-level test and
the precheck all pass in time; otherwise `cmos5l` ships unchanged.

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
  | SPI, modes 0 to 3 | Pico, dividers 2 to 20 (T4, T6) |
  | I2C | Pico, 20, 53 and 100 kHz (T5) |
  | PS/2 | Pico (T7) |
  | SWD | Arduino Due, Pico 2; up to 1.5 MHz (T8, T10) |
  | JTAG | Arduino Due, Pico TAP, 30 of 30 (T9) |
  | USB low speed, host | Pico, 43 of 43; two-engine and one-engine versions (T11 to T14) |
  | CRC16 and XOR by the engine | 252 of 252 answers (T15) |
  | 10BASE-T Ethernet | a real PHY and our own PHY looped back, 200 of 200 frames (T16 to T19) |

  **On the chip's own settings** (30 MHz core, 64-word FIFOs, program memory in the SRAM macros, frames of the ASIC
  target; the `<Name>AsicTb` benches of `make loaderSim`, all passing on 2026-12-17): SPI (the loader bench's two
  master programs against slave models), I2C, PS/2, SWD, JTAG, UART, the CRC and XOR unit, and USB low-speed host in
  all four variants (one engine, two engines, NRZI, CRC16). These are simulations of the loader core against models of
  the other end; the real-device checks above ran on the FPGA, not on the chip.
  **10BASE-T** runs on the chip top in simulation only on the trial branch (`PioAsicEthernetTb`, two short frames out
  and back through the PHY); it is not in the submitted `cmos5l` design. Gate level covers a load-and-run test only
  (`test/test.py`: a blink program, a bad checksum, a pad input) and, on the trial branch, a 10BASE-T frame out through
  the PHY and back with a good FCS (2026-12-18, on the routed netlist); not the other protocols. TODO: decide whether to add a
  gate-level protocol test (UART loopback is the cheapest).
- **Two engines, so a protocol can use both.** USB host and full-duplex UART use one for each direction. Ethernet uses
  one as the transmit MAC and one as the receive MAC.
- **Reprogramming is the test.** The Ethernet and USB programs were written after the loader was frozen, with no change
  to the engine. TODO: one sentence on what had to change in the hardware for each new protocol (for Ethernet: a PHY
  next to the engines, because PIO is too slow for 10 Mb/s Manchester on its own at this clock).

## 4. The architecture

TODO: one figure (the block diagram in `docs/Site/Diagrams`). Points to make:

- `PioEngine`: the state machine; FIFOs as SRAM macros (64 words); the CRC unit that offloads checksums
  (what it saves: USB CRC16 and Ethernet FCS).
- `PioLoadCore`: UART receiver, frame parser, loader, responder (acks every frame with a status). Frames can start and
  stop an engine, set its pins, push words, read words, and raise the IRQ flags the programs use to hand over.
- Clocking: TODO after the Ethernet decision (section 7). If Ethernet goes in: a 60 MHz chip clock, the PHY on it, the
  engines on half (`src/ClockHalf.sv`), and why (the core's longest path is about 23 ns; the PHY needs 6 clocks a bit).
- Pins: `ui[0]` UART RX, `uo[0]` UART TX, `uio[7:0]` PIO pins 0 to 7, `uo[1..4]` status LEDs.

## 5. What is unusual

TODO: pick the three that hold up. Candidates: (a) one source, three targets, with the Pico as an independent reference
for every protocol; (b) the engine's own CRC unit, and the host tools that check its answers against a software model;
(c) an own 10BASE-T PHY (Manchester, link pulses, clock recovery) in 8 small modules, measured against recordings of a
real PHY's line; (d) the SRAM macro flow additions (`Asic/README.md`) that the stock Tiny Tapeout flow lacks.

## 6. Verification

- **Simulation:** Verilator testbenches for the engine, the host link, each protocol and the chip top
  (`make sim`, `make loaderSim`), at the chip's own settings (`*AsicTb`).
- **Formal:** SymbiYosys proofs, 36 tasks, run on every push (`docs/Site/Formal.md`). TODO: list what is proven (FIFO,
  host protocol, Ethernet loop) and the bugs the proofs found.
- **Equivalence:** EQY of the source against the synthesised and the routed netlist (`make formalSynth`,
  `make formalNetlist`).
- **Gate level:** cocotb on the synthesised netlist, on every push. TODO: say what it caught (a flop without a reset
  that stayed X, found 2026-12-17) and what it covers (UART load and run, bad checksum, pad input).
- **Hardware:** T1 to T19 on the FPGA and a Pico 2, dated, in `docs/Site/HardwareTests.md`.

## 7. Implementation results

| | Value |
|---|---|
| Process, tiles | IHP SG13CMOS5L, 8x4 |
| Area, without the PHY | 342,687 µm² (yosys, second "Chip area" line, macros not included) |
| Area, with the PHY | 361,279 µm² (+5.4 %), trial branch `ethAsicTrial`, commit `e28b103` (the first PHY estimate was 360,219) |
| Utilisation | 52.6 % of the core |
| Clock | 30 MHz on `cmos5l`; trial: 60 MHz in, the PHY on it, the core on half (30 MHz) |
| Timing, typical corner | worst setup slack +4.86 ns at synthesis and placement (`synth`) |
| Timing, three corners, after routing | no setup and no hold violations (`gds`, corners nom_fast 1.32 V −40 °C, nom_typ 1.20 V 25 °C, nom_slow 1.08 V 125 °C) |
| Highest clock the paths allow, slow corner | `clk` 137.3 MHz (60 MHz needed); `clkHalf` 33.5 MHz (30 MHz needed: about 11 % margin, the thinnest figure here) |
| Highest clock the paths allow, fast corner | `clk` 311.0 MHz, `clkHalf` 83.2 MHz |
| DRC, LVS, antenna | KLayout DRC clear; LVS clear; antenna violations repaired to 0 in routing. Magic DRC is off because it rejects the IHP SRAM macros (`Asic/README.md`) |
| Warnings left | max slew in the slow corner (22 violations) and max capacitance in all three corners (6): reported as warnings by LibreLane, not failures; TODO: say whether they matter |
| Gate-level test | 3 of 3 pass, on the synthesised netlist (`synth`) and on the routed one (`gds`, `gl_test`) |
| Tiny Tapeout precheck | TODO: manual trigger, not run yet |

## 8. Limits, stated plainly

- No silicon yet; results are simulation, CI and FPGA.
- TODO after step 4: Ethernet frames the chip can pass (the receive FIFO holds 47 bytes today, under the 64-byte
  minimum frame).
- 60 MHz clock input and the PHY's tolerance (about ±100 ppm) on the demo board: TODO.
- Analog parts of 10BASE-T (line driver, magnetics, receive bias) are outside the chip.

## 9. How to reproduce

TODO: five commands: `make sim`, `make asicTest`, `make formal`, `make asicSynth`, and the board flow
(`make prog`, then `Tools/PioLoad.py`).
