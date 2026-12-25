---
title: Board top level
group: Hardware, top down
order: 5
---

{.lead}
The board design is `ChipFpgaTop`: the chip itself, `tt_um_pioEmulator` (two PIO engines and the 10BASE-T PHY), that a laptop controls completely over the USB serial port. This page opens the top level of the FPGA design and descends one level at a time: board, core, generic block, pads.

{.crumb}
**Level 2 · FPGA top.** Part of the [whole system](Design.md#architecture). Opens into the [UART host link](HostLink.md) and the [PIO engine](Engine.md).

## The top level in one picture {#topOverview}

<figure class="diagram">
<include src="docs/Site/Diagrams/TopLevelBlocks.svg"></include>
<figcaption><code>ChipFpgaTop</code> wraps the chip (<code>tt_um_pioEmulator</code>, which holds <code>PioLoadCore</code>) with the things that belong to the board: the PLL, reset, pads and LEDs. The diagram follows the host link to the pads; it leaves out the PLL, the <code>tt_um_pioEmulator</code> wrapper and the 10BASE-T PHY. Everything inside <code>PioLoadCore</code> works on plain signals.</figcaption>
</figure>

<div class="why"><b class="whyTitle">Why it is layered this way</b>

Each layer holds one kind of concern. `ChipFpgaTop` holds what belongs to this board: the PLL, the reset, the pad cells, the LEDs and the pin constraints. `PioLoadCore` holds everything that does not, so the testbenches (`PioLoadTb`, `PioI2cTb`) can use it with plain signals and without tri-state pads. `PioBlock` holds the engine and a program memory that can be written, and has no protocol in it. A different board would replace only the top layer.

</div>

## ChipFpgaTop: the board top level {#pioLoadTop}

`Fpga/ChipFpgaTop.sv`, with the constraints in `Fpga/ChipFpgaTop.cst` and `Fpga/ChipFpgaTop.sdc`, built by `make` (`make prog`, `make flash`). The FPGA design is the chip: `tt_um_pioEmulator` from `src/PioAsicTop.sv`, unchanged, on the Tang Primer 20K Dock. The board adds only what the chip's pads do not have: the 27 MHz oscillator's PLL (27 × 20 / 9 = 60 MHz, `EthernetPLL` with `PHY_MHZ=60`), a reset (the PLL lock and the reset key, synchronised on the 60 MHz clock), the tri-state pad cells for the five bidirectional pins (`pad[i] = uioOe[i] ? uioOut[i] : 1'bz`), the BL702 USB-serial pins as the [host link](HostLink.md#hostPins), and the status LEDs. The chip makes its own 30 MHz core clock from the 60 MHz (`ClockHalf`); with `-DFPGA_CLOCK_BUFFER` (the Makefile's default) that clock goes through a Gowin `BUFG`, because the same clock made in ordinary routing had 119 hold violations from skew. The program memories and FIFOs are flops here (`PROG_SRAM=0`, `FIFO_SRAM=0`), not the chip's SRAM macros, and `ui[7]` (the PHY strap) is tied high. Nothing in the design runs on 27 MHz: after the PLL, everything is 60 MHz or 30 MHz. **What it does for the level above:** it turns a Tang Primer 20K Dock into the chip, a programmable protocol engine whose only connection to the laptop is the USB serial cable.

<details class="detail" data-level="1"><summary>Pins and LEDs</summary><div class="detailBody">

| PIO pin | J5 pin | FPGA ball | With the SPI programs |
|---|---|---|---|
| 0 | 5 | L9 | MOSI |
| 1 | 6 | N8 | SCK |
| 2 | 7 | N9 | MISO |
| 3, 4 | 8, 9 | N7, N6 | free |

J5 pins 10–12 are in bank 7 and are not used. The pin reference does not state bank 7's VCCIO; it was measured at 3.3 V (3.4 V on a meter, 2026-12-10) on J6 pins 7 and 8 (now the 10BASE-T transmit pair). J5 pins 1–2 are +3V3 (never connect them) and 3–4 are GND. J5 is shared with the RGB LCD connector, so leave the LCD unplugged. The pads have the FPGA pull-up enabled and are 3.3 V only.

| LED (lit) | Meaning |
|---|---|
| led2 | a program is running |
| led3 | the last frame was rejected (cleared by the next good load) |
| led4 | a UART framing error was seen (until reset) |
| led5 | serial activity (about 140 ms hold) |

Key 2 resets everything.

All ports of `ChipFpgaTop` and their constraints (`Fpga/ChipFpgaTop.cst`):

| Port | Ball | Notes |
|---|---|---|
| `clk` | H11 | 27 MHz oscillator, the only use of it is the PLL |
| `keyRstN` | T3 | key 2, idle high, low = restart (LVCMOS15, pull-up) |
| `ledN[3:0]` | N16 N14 L14 L16 | LEDs 2–5, active low |
| `uartTx` | M11 | to the BL702 UART bridge |
| `uartRx` | T13 | from the BL702 UART bridge (pull-up) |
| `pad[0]` … `pad[4]` | L9 N8 N9 N7 N6 | PMOD J5 pins 5 to 9, LVCMOS33, pull-up |
| `plusRD`, `minusRD` | C12 B12 | PMOD J6 pin 6 (RD+) and pin 5 (RD−): the 10BASE-T receive pair as two ordinary inputs, combined by `PairInput`; LVCMOS33, no pull; bank 7, 3.3 V |
| `plusTD`, `minusTD` | B13 A14 | PMOD J6 pins 7 and 8: the 10BASE-T transmit pair (TD+, TD−), each through a series resistor to the magnetics; LVCMOS33, `DRIVE=24`; bank 7, 3.3 V |

**The clocks and the 10BASE-T transmitter.** `EthernetPLL` (`Fpga/Ethernet/EthernetPLL.sv`) makes 60 MHz from the 27 MHz oscillator with the GW2A's `rPLL` (27 × 20 / 9: 3 MHz phase detector, 960 MHz VCO), with a reset synchronised to that clock that waits for the lock. The chip's `EthernetTX` runs on it (3 clocks per Manchester half-bit) and drives `plusTD` and `minusTD`: link pulses every 16 ms while idle, and the frames a MAC program on engine 0 sends. The engines and the host link run on the chip's 30 MHz. `Fpga/ChipFpgaTop.sdc` constrains the chip's nets after flattening, `chip.clk` to 60 MHz and `chip.clkHalf` to 30 MHz (nextpnr does not derive a PLL's output frequency, and `--freq` covers only the 27 MHz oscillator), and `Fpga/Gowin/GowinCells.sv` declares `rPLL` and `BUFG` for yosys-slang, which needs a SystemVerilog declaration of a primitive. The 120 MHz measurement of the PLL on the board (2026-12-10, logic analyser; the clock divided by 2<sup>26</sup> toggled every 0.55929 s against 0.55924 s expected) was made on the earlier `PioLoadTop`; the 60 MHz output has not been measured with the analyser (not planned), but the PHY runs on it: the Ethernet loopback T19 and the smoke set pass on `ChipFpgaTop`.

The MAC side of the transmitter is the transmit half of MII, on engine pins above the pads (which only engine 0 drives; the pads are pins 0–4):

| Engine pin | MII signal | Direction (engine) | Notes |
|---|---|---|---|
| 8–11 | TXD[3:0] | out | bit 0 of a nibble goes on the line first |
| 12 | TX_EN | out | counts only while the engine runs and the pin's direction is set, so a program of another protocol cannot start a frame |
| 13 | TX_CLK | in | 2.5 MHz from the PHY; the engine changes TXD and TX_EN after it rises, the PHY takes them about 390 ns after the rise |

The receiver (`EthernetRX`) puts its MII outputs on the engine pins above those; both engines can read them:

| Engine pin | MII signal | Notes |
|---|---|---|
| 14–17 | RXD[3:0] | the frame after the start frame delimiter, bit 0 of a nibble first, the low nibble of a byte first |
| 18 | RX_DV | 1 at every rise of RX_CLK that brings a nibble, 0 at the one extra rise that ends the frame |
| 19 | RX_CLK | unlike MII, it only runs during a frame: one rise per nibble (at least 333 ns apart), one more at the end |
| 20 | CRS | carrier: on after 16 bits of preamble, off at the end of the frame |

TXD and TX_EN leave the 30 MHz domain from flops, and TX_CLK and the receiver's outputs leave the 60 MHz domain from flops, so no synchroniser can catch a glitch. **The receive input** is two ordinary pins, not a differential buffer: see [PairInput](#pairInput). The squelch is in the logic: [ManchesterRX](#manchesterRX) only turns the carrier on after 16 bits of clean preamble. Bias the receive centre tap (HR911105A pin 5) near the pins' threshold, about 1.4 V, and terminate RD+/RD− with 100 Ω.

The PMOD pin numbers were read from the Dock schematic (sheet 6, `RGB LCD`): J5 and J6 are 2×6 sockets with pins 1–2 = +3V3 (an output, never connect it), pins 3–4 = GND, and pins 5–12 carrying the signals listed in `TangPrimer20KDock.cst`. Those nets are shared with the 40-pin LCD connector J7, which is why the LCD must stay unplugged. The schematic does not state bank voltages: bank 3 (where L9 and N8 live) also carries other 3.3 V peripherals and the pins are constrained `LVCMOS33`, but measure or confirm the VCCIO of your board revision before connecting a 3.3 V Pico. The key pin T3 is in a 1.5 V bank, hence `LVCMOS15`.

</div></details>

<div class="why"><b class="whyTitle">Why the LEDs are what they are</b>

With no protocol in the bitstream, the board needs a way to say what the link is doing without a serial terminal. The four LEDs map to the four questions you ask first: is a program running, was my last frame rejected, is the line noisy, is anything arriving. Serial activity is only a few bit times long, so `PulseStretch` holds it for about 140 ms to make it visible.

</div>

<details class="detail" data-level="1"><summary>Size and speed</summary><div class="detailBody">

All figures are yosys and nextpnr-himbaechel builds for the GW2A-18 (20,736 LUT4, 15,552 FF, 46 BSRAM, 648 RAM16SDP4), against the 27 MHz clock. The multipliers are unused in every design. The design grew in steps; each row is the build recorded at that step.

| `PioLoadTop` build (the earlier board top, 27 MHz; not re-measured on `ChipFpgaTop`) | LUT4 | FF | Block RAM | Max freq |
|---|---|---|---|---|
| Last `PioLoadTop` (2026-12): two engines, 512-word FIFOs, 64-word program memories, relative jumps, shared IRQ flags, CRC unit ([relative jumps](Engine.md#relativeJumps), [extensions](Engine.md#extensions)) | 14,598 (70 %) | 2,059 (13 %) | 12 of 46 | 47.1 MHz after routing (44.7 at placement) |
| One generic engine (2026-11-27) | 4,078 (19 %), ALU 530 | 933 (5 %) | 0 (RAM16SDP4 40, 6 %) | about 40 MHz |
| First build, 2026-11-26 (before the generic engine) | 3,239 (15 %) | 505 | 0 | 76–82 MHz |

In the one-engine build the program RAM, both FIFOs and the data buffer sat in distributed RAM (40 RAM16SDP4 blocks), so no block RAM was used. Later `PioLoadTop`'s FIFOs became 512 words each in block RAM (see [PioFifo](Engine.md#fifo)), with the program RAMs in distributed RAM. The board now runs `ChipFpgaTop`, the chip's own top with its 64-word TX and 16-word RX FIFOs; its timing after routing (2026-12-20): `clkHalf` 42.98 MHz against the 30 needed, `clk` 111.31 MHz against 60. The first build was about 1,600 LUTs per engine, with the shifters and pin loops not yet optimised. The first generic engine missed 27 MHz until the pin logic was rewritten ([history](Design.md#history)).

An unflattened yosys run of the one-engine build gives a rough ranking only (the per-module sum exceeds the flattened total): `PioPinMerge` is the largest block, then `PioExecute`, then `PioShiftIn`, `PioShiftOut` and `PioSourceMux`. The UART link modules are small by comparison.

</div></details>

<snip from="^module" src="Fpga/ChipFpgaTop.sv" title="ChipFpgaTop source"></snip>

### PulseStretch {#pulseStretch}

<snip from="^module" src="src/Pio/PulseStretch.sv" title="Source"></snip>

## The 10BASE-T PHY {#ethernetPhy}

`src/Ethernet/` (the PHY is on the chip), on the chip's 60 MHz clock (the FPGA's `EthernetPLL` makes it from the oscillator; the unit testbenches also run it at 120 MHz, 6 clocks per half-bit). It is the physical layer of 10BASE-T Ethernet and nothing more: Manchester coding, link pulses, clock recovery and squelch. The MAC (preamble, frame check sequence, what the frames mean) is left to programs on the engines, which reach the PHY through the MII pins [above the pads](#pioLoadTop). It is checked against recordings of a real PHY's line ([below](#ethernetRecordings)); [PioLoadTopRMII](#pioLoadTopRMII) puts the Dock's own PHY in its place.

### EthernetTX: the transmitter {#ethernetTX}

`ManchesterTX` takes a nibble from TXD at the end of every TX_CLK period (48 clocks at 120 MHz, 24 at the chip's 60 MHz: 2.5 MHz) and sends it bit 0 first, 12 clocks a bit at 120 MHz (6 on the chip), a 1 low to high in the middle; after the last nibble it holds the line high for 300 ns (the start of idle) and releases it. `NLPGen` sends a 100 ns link pulse every 16 ms while no frame is on the line. `TXDriver` drives the two pads in antiphase, both low when idle. Checked by `EthernetTXTb` ([testing](Testing.md)) and on the board: link pulses 16.0014 ms apart, 2–3 samples of a 24 MS/s analyser wide (2026-12-10).

<snip from="^module" src="src/Ethernet/ManchesterTX.sv" title="ManchesterTX source"></snip>

### PairInput: the receive pair on two ordinary pins {#pairInput}

The GW2A has differential input buffers, but with the open-source toolchain they did not work on the board (2026-12-11): with RD+ held at 1.2 V and RD− switched between 0 V and 3.3 V through 1 kΩ, both the emulated buffer (`ELVDS_IBUF` on C12/B12, the only kind these left-edge pins take) and the true one (`TLVDS_IBUF` on D14/E15) gave 0 both ways, while a plain input on the same pins followed RD−. The packer (apicula) configured both as intended, so the fault is in how it sets them up for this chip or bank, which Gowin's tools would be needed to find. So each wire is an ordinary 3.3 V input, and the logic combines the two bits after a two-flop synchroniser each: RD+ high and RD− low is a 1, RD+ low and RD− high a 0, anything else keeps the last value. Checked on the board (2026-12-11), with C12 and B12 wired to +3V3 or GND and B14 on a meter: 3.3 V for RD+ high and RD− low, 0 V for the opposite, and both low or both high kept the value before. A change needs both wires to cross the threshold in opposite directions, so noise on one wire, or on both together, cannot make one; `EthernetRXTb` puts a 10 ns glitch on RD+ alone next to a mid-bit edge, which a single input would take as noise and lose the frame. The price: each wire must swing past the threshold, which a 10BASE-T transmitter's ±1.25 V per wire does after a short cable but a long one would not, and the second wire's crossing is late by up to a few ns, which comes off the jitter margin.

<snip from="^module" src="src/Ethernet/PairInput.sv" title="PairInput source"></snip>

### ManchesterRX: clock recovery and squelch {#manchesterRX}

The receive pair, as one bit from PairInput, sampled 12 times a bit. A phase counter in 32nds of a clock says where the middle of the current bit should be; an edge within 3 clocks of it is the mid-bit edge (its direction is the bit) and moves the reference 1/16 of the way to it, which follows a partner's clock 200 ppm off and averages out jitter and the 8.3 ns sampling step. Edges between the windows (boundary edges, glitches) are ignored. The input has no amplitude threshold, so the carrier only comes on after 16 bits of preamble that each had exactly one edge, within 2 clocks of where the one before said. (These steps and windows are the module at 120 MHz; on the chip, at 60 MHz, it works in half clocks.) It goes off when an expected middle passes with no edge, which ends every frame during its 300 ns start of idle. In `EthernetRXTb`, every 1518-byte frame at ±200 ppm comes through ±12 ns of jitter on every edge plus up to 3 ns of skew between the wires (IEEE 802.3 asks 13.5 ns in all at the end of 100 m of cable), and no link pulse or noise turns the carrier on.

<snip from="^module" src="src/Ethernet/ManchesterRX.sv" title="ManchesterRX source"></snip>

### MIIRXAlign: the delimiter and the nibbles {#miiRXAlign}

While the carrier is on, the bits go through an 8-bit window until it holds the start frame delimiter `D5`; every 4 bits after it are a nibble on RXD, with a rise of RX_CLK. When the carrier goes off, RX_DV goes to 0 and RX_CLK rises once more, so a MAC program that waits for RX_CLK always learns that the frame ended. Rises are at least 333 ns apart (`MIN_PERIOD`: 20 clocks at the chip's 60 MHz, 40 at 120 MHz, the module's default), long enough for the engine's two-flop synchroniser on the 30 MHz core clock (33 ns a clock).

<snip from="^module" src="src/Ethernet/MIIRXAlign.sv" title="MIIRXAlign source"></snip>

### The round trip, proved {#ethernetLoop}

`Formal/EthernetLoopFormal.sv` wires `EthernetTX`'s pads straight into `EthernetRX`'s inputs (ideal timing: no jitter, no skew, no line delay) and drives TXD and TX_EN from a MAC model with free choices: when the frame starts, how many preamble nibbles, each data nibble, when it stops, with link pulses before and after. A bounded check over 700 clocks shows that every data nibble sent comes out on RXD in order, framed by RX_DV, within 99 + 48 k clocks, then one end rise with RX_DV = 0, and nothing else: no rise from the preamble, the delimiter, the start of idle or a link pulse ([formal proofs](Formal.md#formalEthernet)). The same check runs at the chip's own settings (60 MHz, 6 clocks a bit, the receiver on both clock edges), within 70 + 24 k clocks, with a cover that shows it is not empty and a proof that the single-clock stand-in for the receiver's falling-edge flops equals the real one for wires that change on a rising edge; what that leaves out, jitter and clock offset, is left to the simulations. It also found how much preamble the receiver needs: 6 nibbles of `5` before the `D`. A frame that starts right after a link pulse loses one bit (the line reads high, so its first edge is a bit boundary), and 5 nibbles then leave too few bits for the delimiter. A real frame has 15.

### Checked against a real PHY {#ethernetRecordings}

The checks above use our own models of the line. `EthernetRecordingTb` uses the real thing: recordings made on the board with [EthRecorder](#ethRecorder) of the Dock's RTL8201F sending (64- and 1000-byte frames) and of other stations' frames reaching it through a router (146 to 1008 bytes, with link pulses), as the FPGA's input pins see them: each wire against the pin's threshold, every 8.3 ns. They are in `Fpga/Ethernet/Recordings`, with what was measured from them (the RTL8201F's clock 25 ppm from ours, the router's within a few ppm; both wires read high at every crossing; half-bits of 42 and 58 ns).

* **Receive:** each recording's pair into `EthernetRX` gives its frame byte for byte, once, and a link pulse gives no carrier: as recorded, and with every edge moved to a random point of its sample, at −200 to +200 ppm on top of the recording's own clock. At ±200 ppm it keeps every frame with ±10 ns more jitter on every transition, and with the threshold moved so that the wires' highs are 15 ns shorter to 10 ns longer each side (2026-12-12).
* **Transmit:** `EthernetTX` sends the same frames as the RTL8201F, and `EthRecorder.py compare` finds its pads the same as the recording: bytes, polarity, 56 preamble bits, every mid-bit edge within a sample over a 1000-byte frame, and a 300 ns start of idle (the RTL8201F's 292–300 ns).

So the Manchester coding and the clock recovery are checked against a real PHY, digitally. What the recordings cannot show is the analog side: the levels our pads put on the line, and what our receive circuit does to a long cable's signal. Details in [testing](Testing.md).

## PioLoadTopRMII: the Dock's PHY instead of ours {#pioLoadTopRMII}

`Fpga/PioLoadTopRMII.sv` (`make rmiiTop`, `make rmiiTopProg`): the two engines with the Dock's own Ethernet PHY, still on the board's 27 MHz clock (not converted to the chip's 60/30 MHz clocks, its testbench is not built, and the bitstream is only built in CI), the RTL8201F on the jack J9, in place of [ours](#ethernetPhy). The engines see the same MII on the same pins, so `EthMacTX.pio` and `PioEthernet.py load tx`/`send` work with `PIO_BAUD=115200` set; the current `PioEthernet.py` no longer decodes the words of `EthMacRX.pio`. It was a stepping stone: a known-good PHY to bring up the MACs on a real network, and to record a real line as reference data for ours.

* `RMIITX` and `RMIIRX` turn the MII into the RTL8201F's RMII at 10 Mb/s, on the 50 MHz REF_CLK the PHY drives (each dibit held for 10 cycles; CRS_DV toggles at the end of a frame).
* `MDIOSetup` resets the PHY, checks its ID (`001C`/`C816`), makes it advertise 10BASE-T only, turns off its link-down power saving (which stops REF_CLK) and restarts autonegotiation, then polls the link. led4: off = no PHY, blinking = set up, on = link.
* On the board (2026-12-11), linked to a router: frames received with a good FCS, and a frame sent seen by `tcpdump` on another machine ([T16](HardwareTests.md#hwT16)).

### EthRecorder: the line and the RMII at 120 MHz {#ethRecorder}

`Fpga/Ethernet/EthRecorder.sv`, in `PioLoadTopRMII`. It samples ten signals at 120 MHz: the four wires under J9 (the PHY's transmit pair, pins 1 and 2, and receive pair, pins 3 and 6, wired to PMOD J6 pins 11, 12, 6 and 5 as ordinary inputs, the pins our own receiver uses) and the RMII (TX_EN, TXD, CRS_DV, RXD). Into 32 block RAMs go runs, `{sample, clocks it held}`, 32,768 of them: about 0.3 ms of a busy line, 17 ms of a quiet one. It keeps up to 2,048 words from before a trigger (a rise of TX_EN, of CRS_DV, or either), then fills the rest.

`EthRecRead.pio` on engine 1 (in place of `EthMacRX`) arms it and reads the recording out a byte at a time over the host link: an 8-byte header and the words, 64 KB in about 6 s. Engine 1 can drive only pins 0–7 (pins 8–31 carry engine 0's outputs), so its outputs are pins 5–7. `Tools/EthRecorder.py` arms, sends a frame if asked, saves the recording and decodes it ([host tools](HostTools.md#ethRecorder)). The RAM's write is registered: the write enable's route to the farthest of the 32 blocks did not fit in one 120 MHz clock (108–123 MHz); with it, 155.9 MHz. Its baud rate is 115200, so run `EthRecorder.py` with `PIO_BAUD=115200` set (`--baud` alone does not reach its load step). `PioLoadTopRMIITb` made two recordings in simulation, one triggered by each signal, which `EthRecorder.py decode --check` read back (not built since that top was not converted).

<snip from="^module" src="Fpga/Ethernet/EthRecorder.sv" title="EthRecorder source"></snip>

## PioLoadCore: everything but the pads {#pioLoadCore}

Instantiates the whole host-link chain ([module chain](HostLink.md#dataFlow)) together with two engines and routes statuses to the outputs. Each engine is a `PioSlice`: its own `ProgramLoader`, `PioConfigRegs`, `DataPush` and `PioBlock`, acting only on the frames addressed to it ([two engines on one link](HostLink.md#twoEngines)). The `FrameParser`, the UARTs and the `HostResponder` are shared. **What it does for the level above:** it is the complete, board-independent device. One acknowledgement is requested per host frame: `frame.endBad || frameOk || dataDone || (frame.endOk && frame.frameType == TYPE_IRQ)`.

<details class="detail" data-level="1"><summary>Parameters and status outputs</summary><div class="detailBody">

| Name | Meaning |
|---|---|
| `CLK_HZ`, `BAUD` | 30 MHz, 115200 (the chip sets 30 MHz and 3 Mbaud) |
| `TIMEOUT_CLKS` | Frame abandon time, 300 000 (10 ms) |
| `FIFO_DEPTH` | Words in each engine FIFO, TX and RX: 512 (power of two, at most 512; block RAM from 64) |
| `RX_FIFO_DEPTH`, `RX_FIFO_SRAM` | The RX FIFOs' depth and memory, when they differ from the TX FIFOs' (the ASIC: 16 words of flops). An RX data frame is at most `RX_FIFO_DEPTH` words, or `FIFO_DEPTH` from an engine loaded with `joinRx` (its RX FIFO is then the TX FIFO's memory) |
| `MAX_FRAME_WORDS` | Words in a data frame, both ways: 64 (at most 64, and at most `FIFO_DEPTH`) |
| `FIFO_SRAM` | The TX FIFOs in IHP dual-port SRAM macros (the ASIC; `FIFO_DEPTH` 64), and the RX FIFOs too unless `RX_FIFO_SRAM` says otherwise: [PioFifo](Engine.md#fifo) |
| `PROG_SRAM` | Program memories in SRAM macros (ASIC) instead of flops |
| `run`, `byteValid`, `frameOk`, `frameError`, `uartFrameError` | Status pulses for LEDs |

</div></details>

### The engines share the pads {#sharedPads}

The two engines share the pads the way the state machines of a Pico share its GPIOs: both read every pad, a pad is driven by the engine that drives it, and when both drive the same pad engine 1 wins (as the higher state machine does on a Pico). A stopped engine drives nothing. So a transmitter on one engine and a receiver on the other make a full-duplex port on the same pins.

### The engines share the IRQ flags {#sharedIrq}

On a Pico the state machines of a PIO block share the eight IRQ flags: `irq set` and `irq clear` of one act on the flags the others see, and `wait irq` waits for them, so one state machine can signal another. The two engines of `PioLoadCore` do the same.

- Each `PioEngine` keeps a copy of the flags. Every clock it tells the other engine which flags it sets and clears (`irqSet`, `irqClr`) and applies what the other tells it (`irqExtSet`, `irqExtClr`), with one rule for all copies, so they are always equal.
- A flag that is set and cleared in the same clock ends up set, so a signal is not lost to a simultaneous consume.
- A stopped engine writes nothing, but its copy still follows the one that runs.
- Stopping or loading an engine does not clear the flags; only the reset does, as on silicon. A program that waits for a flag the other engine may have left set clears it first (`irq clear`).
- The host sets flags too, with an [IRQ frame](HostLink.md#protocol) (type `03`): `PioLoadCore` adds its flags to what both engines are told to set (`irqExtSet`) in the clock the frame's checksum is found good.
- A program that wants a flag of its own uses a relative index, `irq 4 rel`, which adds the engine number (0 or 1) to the low two bits, as `UartRx.pio` and `I2c.pio` do. An absolute index is the same flag in both engines.
- A single `PioEngine` ties `irqExtSet` and `irqExtClr` to 0, leaves `irqSet` and `irqClr` open, and behaves as before.

`PioEngineTb` `runShare` tests it with `TestShareA` (engine 0) and `TestShareB` (engine 1): one engine signals the other with an absolute flag and gets its answer on a relative one, a stopped engine's copy follows the running one, a set and a clear in the very same clock leave the flag set, and the two copies are compared on every clock. Cutting the sharing, letting clear win, or not following while stopped each make it fail.

<snip from="^module" src="src/Pio/PioLoadCore.sv" title="Source"></snip>

<snip from="^module" src="src/Pio/PioSlice.sv" title="PioSlice source"></snip>

## PioBlock: the generic engine {#pioBlock}

A `PioEngine` plus a writable `PioProgramRam`. **What it does for the level above:** it is a PIO state machine with no protocol in it. It is used in three steps:

1. With `enable` low, write the program (up to 64 words) through the `prog` write port.
2. Set the configuration through the four configuration interfaces: the program-dependent settings (`wrapBottom`, `wrapTop`, `sideSetCount`, `sideSetOpt`, `sideSetPindirs`, from the assembler's `.json`), plus `relativeJumps`, the CRC unit's settings, the clock divider, pin mapping, shift and threshold settings, and the initial pin levels and directions (`pinsOutInit`, `pinsDirInit`).
3. Raise `enable`, push TX words, read RX words.

Dropping `enable` resets the state machine and clears both FIFOs, after which a different program can be loaded. In the board design the [UART host link](HostLink.md) does all three steps from a laptop.

<div class="why"><b class="whyTitle">Why a RAM and not a ROM</b>

A ROM that `PioToHex` generates from one `.pio` file fixes the program, so changing it means a new bitstream. A RAM that the host can write makes the program data, not hardware. The price is that the engine no longer sees a constant program, so the synthesis tool cannot simplify the logic for it. That is why the pin logic had to be written for speed ([history](Design.md#history)).

</div>

One state machine for now; more could be added behind the same interfaces.

<snip from="^module" src="src/Pio/PioBlock.sv" title="PioBlock"></snip>

### PioProgramRam {#programRam}

`PROG_WORDS` (64) × 16-bit memory written by the host and read combinationally by the engine, which is what lets one instruction complete per tick. Unwritten words are `jmp 0` (`0x0000`). The array is written by an ordinary `always` block and initialised in an `initial` block; the `initial` block dates from the sv2v flow, where a declaration initializer flattened the array into one wide register that synthesis could not map to RAM.

<snip from="^module" src="src/Pio/PioProgramRam.sv" title="Source"></snip>

## PioPads: tri-state pads {#pioPads}

A pin whose direction bit is set drives its output level; otherwise it is released (high impedance) and the pad level is read back. Open-drain falls out naturally: keep the output at 0 and toggle the direction.

<div class="why"><b class="whyTitle">Why the output enable can be inverted</b>

`oeInvert[n]` swaps the meaning for pad `n` (the RP2040 GPIO `oeover = invert`): the pad drives when the direction bit is 0. The I2C program from the Pico SDK keeps every pin value at 0 and moves only the direction, so for the same machine code to run unchanged, the pad has to treat direction 1 as "release the line (the pull-up takes it high)" and direction 0 as "pull it low".

</div>

<div class="why"><b class="whyTitle">Why every pad is released while the engine is stopped</b>

`PioPads` is used by `PioLoadTopRMII` and the testbenches; the chip's own pads (`src/PioAsicPads.sv`, and `ChipFpgaTop` on the board) behave the same way. The `enable` input of `PioPads` is the engine's `run`. While a new program loads the engine is stopped, and a half-loaded configuration (a direction bit set, an output level of 0) could otherwise pull a bus low: a PS/2 device or I2C slave would see a clock inhibit or a start condition that nobody asked for. With `enable` low, `pad[n]` is high impedance whatever the direction bits say. The board test T7 checks it: three program reloads on an idle bus added no inhibit and no byte on the Pico.

</div>

Pins above `N_PADS` read as 0. The module has plain ports rather than a `PioPinsIf`, a choice from the sv2v flow, which turned the `inout` of a module with an interface port into a one-way connection ([details](Interfaces.md#plainPorts)), so the parent wires `pins.pinsOut`, `pins.pinsDir` and `pins.pinsIn` to it member by member.

<snip from="^module" src="Fpga/PioPads.sv" title="Source"></snip>

## PioAsicTop: the Tiny Tapeout ASIC {#asicTop}

`{{info.project.top_module}}` (`src/PioAsicTop.sv`) is the same two-engine `PioLoadCore` behind the Tiny Tapeout pin interface, scaled for {{info.project.tiles}} tiles of the IHP SG13CMOS5L process: a {{info.project.clockMHz}} MHz clock, TX FIFOs of 64 words in dual-port IHP SRAM macros (`FIFO_SRAM`) and RX FIFOs of 16 words in flops (`RX_FIFO_DEPTH`; four macros left too little room for the routing), data frames of at most 64 words to the chip and from it (16 from an engine that has not joined its FIFOs) (the two-engine USB host sends a token and its DATA packet, 18 words, without a break, so its FIFOs must hold that much), and the program memories in IHP SRAM macros (`PROG_SRAM`; how the flow places and powers them: [Asic/README.md](../../Asic/README.md)). The values on this section come from `info.yaml` and `src/config.json` when the site is built, so they are the ones the chip is made with.

<div class="pinout">
{{info.pinoutTable}}
</div>

`rst_n` resets everything. The PIO pins are the bidirectional `uio` pins: each engine sets the output enable per pin, and a pin is driven open drain through its direction bit.

<details class="detail" data-level="1"><summary>How the chip is built: <code>src/</code>, synthesis and the GDS</summary><div class="detailBody">

The ASIC is built from `src/`, the same SystemVerilog the FPGA build reads: `make asicSrc` writes the list of its files into `source_files` in `info.yaml` (`make asicSrcCheck`, in the `fpga` workflow, fails when it is out of date), and [the equivalence check](Formal.md) proves the routed netlist equivalent to `src/`. LibreLane hardens `src/` in GitHub Actions, reading the SystemVerilog with yosys-slang (`USE_SLANG`), with these settings from `src/config.json`:

| Setting | Value | Why |
|---|---|---|
| `CLOCK_PERIOD` | {{config.CLOCK_PERIOD}} ns | the {{info.project.clockMHz}} MHz clock |
| `PL_TARGET_DENSITY_PCT` | {{config.PL_TARGET_DENSITY_PCT}} % | placement density in the {{info.project.tiles}} tiles |
| `PL_RESIZER_HOLD_SLACK_MARGIN`, `GRT_RESIZER_HOLD_SLACK_MARGIN` | {{config.PL_RESIZER_HOLD_SLACK_MARGIN}} ns, {{config.GRT_RESIZER_HOLD_SLACK_MARGIN}} ns | raised after two hold violations at the fast corner; the clock leaves ample setup slack for the extra buffers |
| `EXTRA_EXCLUDED_CELLS` | `{{config.EXTRA_EXCLUDED_CELLS}}` | LibreLane hands the IO pad library to synthesis too, and ABC used pad cells as buffers, which placement could not place (GRT-0010) |

Run `make asicSrc` after adding, removing or renaming a file of the ASIC design. The checks of the ASIC, from quickest to slowest:

```sh
make Build/Frames/AsicBlink.hex Build/Verilator/PioAsicTb/VPioAsicTb && Build/Verilator/PioAsicTb/VPioAsicTb   # the local testbench (part of make loaderSim)
make asicTest       # the cocotb test of the Tiny Tapeout CI (test/test.py on Verilator; Python 3.11 and cocotb in Build/AsicTest/venv)
make asicSynth      # the gds workflow's flow up to synthesis, locally (about a minute)
make formalSynth    # equivalence: the current src/*.sv against that synthesised netlist
make gdsNetlist formalNetlist   # the same against the routed netlist of the latest successful gds run
```

- **`make asicSynth`** runs `Tools/AsicSynth.sh` the way the workflow does (Python 3.11, tt-support-tools `main`, LibreLane `3.1.0rc1`). Locally it takes yosys 0.71 from PyPI (`pyosys`, the version in LibreLane's container image) and the PDK installed in `~/.ciel`, so nothing big is downloaded; the netlist is close to CI's but not identical, and it covers synthesis only, not the buffers and resizing of place and route.
- **The `synth` workflow** runs the same script on every push with LibreLane's container image and the PDK version it pins (`LIBRELANE_DOCKERIZED=1`), and carries on through floorplan, PDN, placement, the resizer's repair, CTS, the timing repair after it and global routing (`LIBRELANE_TO=OpenROAD.GlobalRouting`), so a design that no longer fits the tiles, or whose routing is congested (GRT-0116), fails in well under an hour rather than hours into a GDS run. It uploads the netlist of the last step that completed (with the clock tree and the hold buffers) as the `synth_netlist` artifact, with that step's metrics in `tt_submission/stats/metrics.json`, and the global router's congestion table in the run's summary. The cocotb tests in `test/` then run on that netlist at gate level (`GATES=yes`, the PDK's cell models, the iverilog build the `gds` workflow's `gl_test` uses; results and waveform in the `synth_gl_test_results` artifact), so gate-level X behaviour shows up in minutes. If a step after synthesis fails (global routing, say), the netlist of the last step that completed is still uploaded and tested, and the workflow fails with LibreLane's status.
- **The `gds` workflow** builds the whole GDS on every push (about an hour and a half): CTS, routing, signoff and the GDS itself. A newer push cancels the run in progress on the same branch, but never one started by hand. Its `precheck` job (Tiny Tapeout's submission checks: the PDK's KLayout DRC deck, pin labels and positions, forbidden layers, the boundary and names; about 10 minutes on this design) runs on every push, after `gds`. [Tiny Tapeout's guide](https://www.tinytapeout.com/guides/local-hardening/) describes a local hardening run.

</div></details>

<snip from="^module" to="^\);" src="src/PioAsicTop.sv" title="PioAsicTop: parameters and ports"></snip>
