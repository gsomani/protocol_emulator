# 10BASE-T: what is left

## Open tasks (2026-12-21; the design is frozen)

What is left, in order of importance. The rest of the file is the record of what was done; the details of the entries marked
"below" are under "Open, in detail" at the end. `Asic/TODO.md` has the flow side (its "Open" section).

**Decisions and unknowns:**
1. What a floating `ui[7]` reads on the board (below).
2. The IO pad threshold, which sets the receive bias, and the demo board's clock tolerance against 802.3's ±100 ppm (below).

The plan (written for the 120 MHz PHY and 27 MHz engines of `PioLoadTop`, since retired; the chip runs 60 and 30 MHz and the FPGA top is now `ChipFpgaTop`, see the "FPGA build is the chip's top" entry below): a 10BASE-T PHY in RTL at 120 MHz (`Fpga/Ethernet/`), with the PIO engines as the MAC at 27 MHz, talking to
the PHY over MII-like signals on engine pins. Written 2026-12-11.

## Done

| Step | What | Commit |
|---|---|---|
| 0 | 120 MHz PLL (`EthernetPLL`), checked on the board | 5391813 |
| 1 | Transmitter RTL and bench (`EthernetTX`: ManchesterTX, NLPGen, TXDriver; `EthernetTXTb`) | a3c81fc |
| 2 | Transmitter in the bitstream on PMOD J6 (B13 TD+, A14 TD−); link pulses 16.0014 ms apart on the analyser | 79c1ad8 |
| 3 | Receiver RTL and bench (`EthernetRX`: ManchesterRX, MIIRXAlign; `EthernetRXTb`) | e7360ad |
| 3 | Receive pair on two ordinary inputs (`PairInput`, C12 RD+, B12 RD−); levels and hold checked on the board | c8ed15d, 9df89f8 |
| 4 | Formal round trip (`Formal/EthernetLoop.sby`, `bmc`, 700 clocks, abc `bmc3`, in `make formalEthernet`): every nibble out in order with RX_DV, 99 + 48 k clocks, one end rise, nothing else; needs ≥ 6 preamble nibbles. Again at the chip's 60 MHz in step 5 (`bmc60`, `cover60`, `PairInputEquiv`) | 563a316 |
| 5 | Transmit MAC `EthMacTX.pio` (engine 0) with its go `EthTXGo.pio` (engine 1; replaced in step 6), frame tool `Tools/PioEthernet.py` (FCS, words, data frames; `PioEthernetTest.py`), bench `PioLoadTopEthernetTb` (whole top level, PHY at 120 MHz): both frames bit for bit, TXD/TX_EN change ≤ 23 of the PHY's 47 clocks after TX_CLK rises. On the board: through the Dock's PHY (step D) and through ours (T19 at 120 MHz, 2026-12-12) | 1713d18 |
| 6 | Host go: an IRQ frame (type `03`/`13`, `PioFrame.buildIrqFrame`) sets IRQ flags in both engines (`PioLoadCore`; in `src/`, so on the ASIC too); `EthTXGo` gone, engine 1 free. EthMacTX clears flag 0 after the header (a stray go cannot start a frame early; checked in the bench). `HostLinkFormal` models type 03 | 2edb0d1 |
| 7 | Receive MAC `EthMacRX.pio` (engine 1): a 5-bit sample (RXD, RX_DV) per RX_CLK rise, six to a word, the end sample (RX_DV = 0) pushes the frame's last word; `PioEthernet.py` `RxDecoder`, `receive`, `decode`. `PioLoadTopEthernetTb` loops TD into RD: both frames back nibble for nibble (22 and 107 RX words), `decode --expect 2` in `make sim` checks their FCS. Ideal timing only (one 120 MHz clock for both halves). On the board: through the Dock's PHY (step D) and looped through ours (step 8) | 00a8a1b |
| 12 | Received frames of up to 252 bytes with the FCS checked on the chip: `joinRx` (engine 1's RX FIFO in the TX FIFO's 64-word macro) and `EthMacRXFcs.pio` (64-word records, the CRC unit fed by IN), `PioEthernet.py` `RecordDecoder`; `PioAsicEthernetTb` with 5 frames up to 244 bytes and a bad FCS, `runJoin` in `PioEngineTb`; on the board T19 100 of 100 (26 to 244 bytes) and bad FCS 4 of 4 (step 4, 2026-12-20) | fifoJoinRX |
| 11 | Docs and CI: the MACs in `PioPrograms.md` (`#ethMac`: the MII pins, both programs, tests and limits, the row in the host-or-FPGA table), the PHY in `TopLevel.md`, the tools in `HostTools.md`, T16, T17 and T19 in `HardwareTests.md` (T18 was folded into T19). CI: the Ethernet benches, the recordings, `PioEthernetTest.py` and `EthRecorderTest.py` in `make sim` (fpga workflow), the `EthernetLoop` proofs in `make formalEthernet`; no new workflow, so no new badge | (docs) |
| D | The Dock's RTL8201F instead of our PHY: `PioLoadTopRMII` (`RMIITX`, `RMIIRX`, `MDIOSetup`; `make rmiiTop`), bench `PioLoadTopRMIITb`. On the board through a router: frames received (FCS good) and sent (seen by tcpdump), T16. Straight to the laptop's port it did not link (no carrier with the laptop at 10BASE-T only); not pursued, the router link is enough | da61e7d |
| 5 | On the board through our PHY (`PioLoadTop`, T19 at 120 MHz, 2026-12-12): `EthMacTX` with `EthernetTX`, three 64-byte frames on TD+/TD− (24 MS/s analyser), each a 57.8–57.9 µs burst (the frame, its preamble and the 300 ns start of idle) with 1033 edges on each pad; link pulses on TD+ only, 2–3 samples wide, 16.0014 ms apart, the first 16.001 ms after each frame | (board) |
| 8 | Loopback on the board (T19 at 120 MHz, 2026-12-12): J6 pin 7 to 6 (TD+ to RD+), 8 to 5 (TD− to RD−), plain jumpers; `PioEthernet.py loopback`: 10, 100 and 10 frames (68 to 327 bytes) back unchanged through `PairInput`, `ManchesterRX`, `EthMacRX`. `probeRX` (B14) shows a burst of each frame's length, high between frames. The first `PairInput` test at 10 Mb/s; one clock for both halves, so no clock offset | (board) |
| R | Recorder `EthRecorder` (line taps and RMII at 120 MHz) with `EthRecRead.pio` and `Tools/EthRecorder.py`, in `PioLoadTopRMII`; two recordings in `PioLoadTopRMIITb`. On the board: the transmit pair recorded with 64- and 1000-byte frames (`Recordings/`), decoded with a good FCS | 7239faf |

MII on the engine pins: TXD 8–11, TX_EN 12, TX_CLK 13 (from the PHY); RXD 14–17, RX_DV 18, RX_CLK 19, CRS 20.
`PioLoadTop` had `probeRX` on B14 (J6 pin 9), which showed the receive line as one bit.

## Remaining steps

On the FPGA, none. The ASIC is [below](#the-asic-our-phy-on-the-chip-the-goal). Dropped, not done:

- Laptop and Wireshark through a MagJack (our PHY on a live link: line levels through a transformer, link pulses
  seen by a real NIC, live receive). Our PHY is checked against recordings of a real PHY and by loopback only.
- ARP and ping (a demonstration, logic on the host).

The notes below are for anyone who picks the MagJack test up later.

## Hardware (for the dropped MagJack test)

- **Parts:** SmartElex RJ45 MagJack breakout (HR911105A; Robocraze, ₹149). Resistors: series resistors for TD
  (47 Ω each was the plan), 100 Ω across RD+/RD−, a divider for the receive centre-tap bias, and a 100 nF bypass on it.
- **HR911105A pins:** P1 TD+, P2 TD−, P4 TX centre tap, P3 RD+, P6 RD−, P5 RX centre tap, P8 chassis GND;
  green LED 9→10, yellow 12→11. Datasheet: `docs/Datasheets/HR911105A.pdf`.
- **Receive bias:** with `PairInput`, bias the RX centre tap (P5) near the input threshold, **about 1.4 V** (not
  1.2 V as first planned for the LVDS buffer), so each wire's ±1.25 V swing crosses both input thresholds.
- **Transmit centre tap (P4):** still to decide (decouple to ground, or bias); check against the driver (two LVCMOS33
  pins in antiphase, both low when idle).
- **Lab notes:** JTAG load needs `openFPGALoader --freq 2000000`; if a load is killed half-way, unplug and replug the
  board's USB; load with the board plugged straight into the laptop (through a hub the JTAG load broke off half-way).
  Run `PioEthernet.py` with the system Python, not with the oss-cad-suite environment sourced (its Python has no
  pyserial). Bank 7 (J6) measured 3.3–3.4 V.

## The Dock's own PHY (an alternative to ours)

The Dock has a Realtek RTL8201F-VB-CG (10/100) on its own HR911105A jack (J9), wired for RMII only (TXD[3:2],
RXD[3:2], RXC and COL are not connected to the FPGA; RX_DV is tied to 3.3 V). From the Dock schematic
(`~/Downloads/Tang_Primer_20K_Dock-3713_Schematics.pdf`, Rev 1.1, 2023-09-12, sheet P005 Ethernet and the core-board
connector); the same balls are in the comments of `TangPrimer20KDock.cst`. Every signal has a 22 Ω series resistor
(RN6–RN8). None of these balls is used by `PioLoadTop`.

| Signal | FPGA ball | RTL8201F pin | Notes |
|---|---|---|---|
| TXD0 | D16 (bank 0) | 16 TXD[0] | |
| TXD1 | E14 (bank 0) | 17 TXD[1] | |
| TX_EN | E16 (bank 0) | 20 TXEN | |
| RXD0 | F15 (bank 0) | 9 RXD[0]/RXDLY | also a strap |
| RXD1 | C9 (bank 7) | 10 RXD[1]/TXDLY | also a strap |
| CRS_DV | M6 (bank 3) | 26 CRS/CRS_DV | |
| RX_ER | L8 (bank 3) | 28 RXER/FXEN | 5.1 kΩ pull-down (strap: copper) |
| REF_CLK 50 MHz | A9 (bank 7) | 15 TXC | |
| MDC | F14 (bank 0) | 22 MDC | shared, see below |
| MDIO | F16 (bank 0) | 23 MDIO | shared; its pull-up (R59) is not fitted: use the FPGA's |
| PHY reset (low) | F10 (bank 7) | 21 PHYRSTB | shared with the USB3317's `USB_RESET`; 5.1 kΩ pull-up, 1 nF |

- **Shared pins:** F14/F16 are also the I2C of the HDMI DDC, the LCD touch controller and the camera; MDIO is not I2C,
  so keep those quiet while talking to the PHY. F10 resets the USB PHY too.
- **Clock:** a 25 MHz crystal on the PHY, no 50 MHz oscillator on the board: REF_CLK comes out of the PHY on TXC into
  A9. From the RTL8201F datasheet (Rev 1.4, `RTL8201(F/FL/FN)-VB-CG`): RXD[3]/CLK_CTL (pin 12) low = REF_CLK output
  (R63 pulls it down; R64 to 3.3 V not fitted); RX_DV (pin 8) high at reset = RMII mode (tied to 3.3 V). Both are
  latched into page 7 register 16 (RMSR: bit 12 clock direction, bit 3 RMII mode). With REF_CLK out, link-down power
  saving (register 24 bit 15, on by default) must be off, or REF_CLK may stop while there is no link. Spread spectrum
  is on by default for REF_CLK out (page 7 register 24); harmless here (the data follow REF_CLK).
- **PHY address:** LED0/PHYAD[0] pulled up (R60), LED1/PHYAD[1] pulled down (R52): address 1 (the RTL8201F has only
  these two address straps). Register 2 reads 001C (Realtek), register 3 C816.
- **Other datasheet facts:** MDC up to 2.5 MHz (each half at least 160 ns), read data valid at most 300 ns after the
  rise of MDC; PHYRSTB low at least 10 ms, then 150 ms before the registers can be used. RMII at 10 Mb/s: each dibit
  for 10 REF_CLK cycles; TXD/TX_EN setup 4 ns, hold 2 ns at the rising edge. CRS_DV: asserted while the medium is
  not idle; at the end of a frame it toggles (low in a nibble's first dibit) while data is left.
- **Jack J9:** PHY TX0± to pins 1/2, RX0± to 3/6 through 22 Ω (RN9), SMF30CA TVS diodes across each pair, 1 nF from the
  centre taps (pins 4, 5) to ground. Link LED (LED1) and activity LED (LED0) driven by the PHY through 510 Ω.
- **The bitstream:** `make rmiiTop` builds `Build/PioLoadTopRMII.fs` (`Fpga/PioLoadTopRMII.sv`, `.cst`, `.sdc`): the
  engines and host link of `PioLoadTop`, the same MII on the engine pins, so EthMacTX works as before, at 115200
  baud (`PIO_BAUD=115200 python3 Tools/PioEthernet.py load tx`/`send`; the current tool no longer decodes EthMacRX's words). `RMIITX`/`RMIIRX` (REF_CLK domain) turn the MII into RMII (`RMIIRX` feeds `MIIRXAlign`, so the MAC
  sees what our PHY gives it). `MDIOSetup` resets the PHY (F10, which also resets the USB3317), checks register 2,
  advertises 10BASE-T only (register 4 = 0061 from 01E1), turns link-down power saving off, restarts
  autonegotiation, then reads the link every 50 ms. led4 is the PHY: off = not found, blinking = no link, on = link.
  Our own PHY is not in this build. Bench `PioLoadTopRMIITb` (a model of the PHY's MDIO and RMII). It gives real
  line levels, long cables, autonegotiation; our own PHY stays the goal and the only way on the ASIC. Routed (nextpnr): REF_CLK domain 248 MHz (PASS at 50),
  core 42.5 MHz (PASS at 27); 64 % of the LUTs.
- **Tap pins under J9** (for recording the RTL8201F's line, both directions, on FPGA inputs as a reference): the
  HR911105A's pins 1–8 are on the chip side of its transformer. From its footprint (`docs/Datasheets/HR911105A.pdf` page 3, mirrored for the
  underside) and a photo of the Dock's underside (`~/Pictures/Camera/ethernet_new.jpeg`), with the board edge
  ("ETHERNET" label) at the bottom: upper row (away from the edge) left to right **8 6 4 2**, lower row (next to the
  edge) **7 5 3 1**; LED pins by the edge, **12 11** bottom left, **10 9** bottom right.

  | Tap | J9 pin | Under the board (edge at the bottom) |
  |---|---|---|
  | PHY TX+ (board → laptop) | 1 | lower row, rightmost |
  | PHY TX− | 2 | upper row, rightmost |
  | PHY RX+ (laptop → board) | 3 | lower row, 2nd from right |
  | PHY RX− | 6 | upper row, 2nd from left |
  | Ground | 8 | upper row, leftmost |
  | leave alone | 4, 5 (centre taps, 1 nF to GND), 7 (not connected) | |

  Before soldering: pin 8 must beep to GND (if GND is at the other end of the row, the map is mirrored); pins 1, 2, 3
  and 6 each go through 22 Ω (RN9) to the PHY; 7 goes nowhere. Before wiring to the FPGA: check on a scope that each
  wire stays within 0–3.3 V (the PHY sets the common mode); then a series resistor of about 1 kΩ per tap, short
  wires, common ground. Measured 2026-12-11 (multimeter, DC, link up to a router, frames being sent): pins 1, 2, 3
  and 6 all about 1.6 V, so both pairs sit mid-rail and each wire's ±1.25 V swing stays at about 0.35–2.85 V: no bias
  needed, 1 kΩ in series per tap. Peaks not yet seen on a scope. Make the laptop stay at 10 Mb/s (`ethtool -s <if> advertise 0x003`), or the link comes up at
  100 Mb/s, which 120 MHz sampling cannot record.

## The recorder (reference data for our PHY)

`EthRecorder` in `PioLoadTopRMII` records at 120 MHz the four wires under J9 and the RTL8201F's RMII (TX_EN, TXD,
CRS_DV, RXD) into 32 block RAMs (32768 words of {sample, run of up to 63 clocks}: about 0.3 ms of a busy line, longer
while idle), from up to 2048 words before a trigger (a rise of TX_EN, of CRS_DV, or either). `EthRecRead.pio` on
engine 1 (in place of EthMacRX) arms it and reads the recording out over the host link (64 KB, about 6 s).
`Tools/EthRecorder.py`:
- `record --port /dev/ttyUSB1 --trigger tx --send 48656c6c6f --vcd Build/Rec.vcd`: arms, sends a frame through
  EthMacTX (engine 0, loaded with `PioEthernet.py load tx`; set `PIO_BAUD=115200` for both tools, as `--baud` alone does not reach the load step), saves the words (`--out`, default
  `Build/Recording.txt`) and decodes them: the frames on the line (pairs combined as `PairInput` does, Manchester) and
  on the RMII, each with its time from the trigger and FCS. `--trigger rx` waits for a frame from the other end.
- `decode --file F [--vcd V] [--check tx|rx]`: the same from a saved recording; the waveform opens in PulseView or
  GTKWave.

Wiring (each through about 1 kΩ, ground J9 pin 8 to J6 pin 3 or 4): J9 pin 1 (TX+) to J6 pin 11 (D14), pin 2 (TX−) to
J6 pin 12 (E15), pin 3 (RX+) to J6 pin 6 (C12), pin 6 (RX−) to J6 pin 5 (B12). The receive taps are on our own
receiver's pins, so a recording of the receive pair is what `EthernetRX` would see there.

Simulation (`PioLoadTopRMIITb`, a 2048-word recorder): a recording triggered by TX_EN and one by CRS_DV, both decoded by
`EthRecorder.py decode --check`, then part of `make sim` (the frame on the line and on the RMII, the same, FCS good). Found on the
way: engine 1's outputs reach the top level on pins 0–7 only (`PioLoadCore`), so the reader's outputs are pins 5–7.
Routed: 120 MHz domain 155.9 MHz (the RAM write is registered: without it the write enable's route to the farthest block
made it 108–123 MHz), 44 of 46 block RAMs, 65 % of the LUTs.

On the board (2026-12-12), the transmit pair with wires held on J9 pins 1 and 2 (no resistors): `Recordings/`
(see its README). The frame decodes from the pair, from each wire and from the RMII, FCS good. Measured: 4.75 µs
RMII to line; both wires read 1 at every crossing ((1,1) a third of the time, never (0,0)); half-bits 58/42 ns; the
PHY's clock −25 ppm against ours; edges within ±7 ns over an 806 µs frame; no link pulses seen around frames.
The receive pair (J9 pins 3 and 6 to C12 and B12), two frames from the network (`RX*Bytes1.txt`, c293f32): both wires,
FCS good; (1,1) only 9–15 % of the time, half-bits 50/50 to 42/58 ns, line to RMII 4.58–4.72 µs, a link pulse
(117 ns) in each recording. A 1008-byte UDP broadcast from the laptop over Wi-Fi (`RX1008Bytes*.txt`, 35285a0):
the router's clock −2 to −4.5 ppm against ours, (1,1) 10 %, half-bits 5, 6 or 7 clocks.

Our PHY against them (`EthernetRecordingTb`, in `make sim`, 82ba65f): the receiver gives every recording's frame,
as recorded and moved off the samples at −200 to +200 ppm, and keeps it with ±8 ns of jitter and the threshold 10 ns
either way (it reports up to ±10 ns of jitter, highs −15 to +10 ns, with `+sweep`); the transmitter, sending the same
frames, matches the RTL8201F's (`EthRecorder.py compare`): bytes, polarity, 56 preamble bits, mid-bit edges to a
sample, start of idle 300 ns against 292–300 ns. So the Manchester encoding and the clock recovery are verified
digitally against a real PHY. Next: a delayed trigger for the end of a 1518-byte frame (about 1060 bytes fit, at 29
words a byte); a timed trigger for link pulses.

## Open points

- **Preamble margin.** The formal round trip (step 4) shows the receiver needs 6 nibbles of `5` before the `D`, not
  5: a frame right after a link pulse (or another frame's start of idle) loses a bit, because `PairInput` holds the
  line high and the first edge is a bit boundary. A real frame has 15, so 9 to spare with ideal timing; with jitter
  each lost or rejected preamble bit comes off that (`EthernetRXTb` with a 24-bit preamble: ±8 ns). The 120 MHz `cover`
  task (about 20 minutes) is run by hand; `cover60` is in `make formalEthernet`.
- **The GW2A's differential input does not work with apicula.** On the board, both `ELVDS_IBUF` (C12/B12) and
  `TLVDS_IBUF` (D14/E15, a true pair) read 0 whatever RD− did. Worth confirming with Gowin's IDE (to tell a toolchain
  fault from a board or bank one) and reporting to apicula. If it can be made to work, it would let long cables work.
- **`PairInput` needs a large signal.** Fine for the bench and a short patch cable; a long cable's attenuation would
  stop it. Fallback if needed: an external receiver (SN65LVDS2, or a fast comparator such as TLV3501) into one pin.
- **Jitter margin.** With the 3 ns skew between the wires: every 1518-byte frame up to ±12 ns, 9 in 10 at ±14 ns
  (`EthernetRXTb +sweep`). With a preamble cut to 24 bits only ±8 ns.
- **Bench gaps.** At the fixed ±10 ns the bench no longer catches the old lopsided windows (the sweep still shows
  the difference); the exact rounding of the loop correction is checked only by a one-off script, not by the bench.
- **ASIC: no PLL, so the chip needs a 60 MHz clock in.** The SG13CMOS5L PDK has no PLL (stdcell, io, sram only), so
  the PHY runs on the chip's 60 MHz input (6 clocks a bit, sampling on both edges) and the rest of the chip on its
  generated 30 MHz half. The demo board can supply up to 66.5 MHz. Not ÷6 (10 MHz): USB low speed needs 27–30 MHz
  engines. Done and on `cmos5l`, see "The ASIC: our PHY on the chip" below.

## The ASIC: our PHY on the chip (the goal)

Not MII pins for an external PHY: the PHY itself (`EthernetTX`, `EthernetRX`, `PairInput`: Manchester coding, link
pulses, clock recovery, squelch) goes into the chip, with the line pairs on pins (TD± on `uo_out[6:5]`, RD± on
`ui_in[2:1]`, all four free) and the MII internal, on engine pins 8–20 as in `PioLoadTop`. Only the line driver
parts stay outside (series resistors, magnetics, receive bias): a digital flow has no analog cells. Written
2026-12-17; deadline 2027-01-18. The tag `cmos5lFallback` (`b8d07c3`) is the chip without the PHY.

1. **Gates** (stop here if one fails): jitter margin at 6 clocks a bit; `make asicSynth` area and timing of the PHY
   at 60 MHz (16.7 ns period); whether the Tiny Tapeout flow takes a generated-clock SDC (`PNR_SDC_FILE`,
   `SIGNOFF_SDC_FILE`).
   - **Jitter margin: passed (2026-12-17).** Plain 60 MHz sampling does not work: an edge is placed only to a clock
     (16.7 ns), and at 6 clocks a bit the mid-bit and boundary windows cannot both hold that. Every long frame was lost
     to a partner whose clock was more than 50 ppm fast (`make phy60Sim`). Sampling the pair on both edges of the clock
     (`HALF_SAMPLES`: `PairInput` keeps one pair value over the falling-edge and rising-edge samples in time order;
     `ManchesterRX` places an edge to half a clock, and a pulse under a clock is two edges in one cycle) gives 8.3 ns
     steps again. With `FRACTION` 64 (`phy60Fraction`) it matches the 120 MHz receiver on the recordings of the Dock's
     RTL8201F and the router (`EthernetRecording60Tb`, receive only): all as recorded and at ±200 ppm, 54 of 54 plays at
     ±10 ns of jitter (120 MHz: 54), 47 at ±12 (44), 25 at ±14 (27), and the highs −15 to +10 ns each side (the same);
     on the synthetic line (`EthernetRX60Tb`) all 10 long frames to ±12 ns, 9 at ±14. The transmitter at 60 MHz (3 clocks
     a half-bit) matches the RTL8201F's five transmit recordings as at 120 MHz (`make phy60Sim`, 41d0e83): bytes, 56
     preamble bits, mid-bit edges within 1.12 samples, start of idle 300 ns. Costs: falling-edge flops (the clock
     tree's both edges, a half clock path from them), and two pair-value updates in one clock.
   - **Area: passed (2026-12-17, trial branch `ethAsicTrial`, not for merging).** The PHY on the chip (`src/Ethernet`,
     `PioAsicEthernet`, enable strap on `ui[7]`) adds about 17,500 µm² to the second yosys `Chip area` line: 342,687
     (`cmos5l`) to 360,219, +5 %; the SRAM macros are not in it. The gate-level cocotb test passes on the trial's
     netlist (the `synth` job, 26a1802), with the PHY off (`ui[7]` low). **Timing and SDC: passed (2026-12-18, `gds` on
     e28b103).** The flow takes the generated-clock SDC (`src/PioAsic.sdc`); after routing there are no setup or hold
     violations in the three corners; the slow corner allows `clk` 137.3 MHz (60 needed) and `clkHalf` 33.5 MHz (30 needed,
     about 11 % margin); KLayout DRC and LVS clear; `gl_test` passes on the routed netlist. Warnings left: max slew
     (22 in the slow corner) and max capacitance (6 in each corner), see "Open, in detail" at the end.
2. **FPGA at 60 MHz: done (2026-12-17).** `PioLoadTop` and `EthernetPLL` take `PHY_MHZ` (120, or 60: the rPLL at
   27 × 20 / 9, 6 clocks a bit, the receiver on both edges); `make phy60Top` built `Build/Phy60/PioLoadTop.fs` (the
   PHY clock routes at 112 MHz, PASS at 60; the core at 44 MHz, PASS at 27), `make phy60Sim` ran the whole top level
   at 60 MHz (`PioLoadTopEthernet60Tb`: both frames out and back). On the board ([T19](../../docs/Site/HardwareTests.md#hwT19)):
   the T19 loopback at 60 MHz, 100 of 100 frames back unchanged (and 200 of 200 in a second run), the received line on the
   analyser with the same burst lengths as at 120 MHz. The one physical test of what goes on the chip.
3. **RTL: done (2026-12-17).** The PHY in `src/Ethernet` (one copy for FPGA and ASIC, 26a1802), the clocks-a-bit parameter
   (`PHY_MHZ`), and on the chip (trial branch, 1ab3ea9): the chip clock 60 MHz (`info.yaml`, `CLOCK_PERIOD` 16.667), the PHY
   on it, the engines on `clkHalf`, half of it (`src/ClockHalf.sv`: a toggle flop, the core's reset delayed 6 clocks so
   that it sees clock edges), the generated-clock SDC (`src/PioAsic.sdc`, `PNR_SDC_FILE` and `SIGNOFF_SDC_FILE`), the MII on
   engine pins 8–20 with TX_EN gating (`PioAsicEthernet`: TXD and TX_EN leave the engine domain from flops, the engines read
   the PHY's outputs through their input synchronisers, `ui[7]` synchronised into both domains). Local flow (podman, up to
   global routing): CTS builds a tree for `clkHalf` (461 buffers), no congestion (Metal2/3/4 45/49/6 %), typical corner
   setup +4.85 ns, hold met after the repair (the `clk` to `clkHalf` crossings needed about 1 ns), 34,777 instances. The
   MACs need no retiming: `EthMacTX` and `EthMacRX` (`clkDiv 1`, they follow TX_CLK and RX_CLK) work as they are at 30 MHz.
   `PioAsicEthernetTb` (`make loaderSim`; the chip top, `ui[7]` high, TD looped into RD): two short
   frames (25 and 38 bytes, `Tools/PioEthernet.py script`, the chip's frames since `PIO_TARGET` was removed) out bit for bit on the line, and back
   through the receiver (9 and 13 RX words, `decode --expect 2`: FCS good), TXD/TX_EN change at most 9 of the PHY's 24 clocks
   after TX_CLK rises (limit 22). The same on the gate-level netlist: done 2026-12-18 (see the status list).
4. **Frame sizes.** Transmit fits: 4 bytes a word, 64-word TX FIFO, frames up to about 244 bytes. Receive does not:
   `EthMacRX` stores 6 nibbles a word, so the 16-word RX FIFO holds 48 bytes, under the 64-byte minimum frame (22
   words). Either accept short received frames (a loopback with short frames), or pack 8 nibbles a word with a longer
   RX FIFO (more flops; routing is tight). Decide from the area in step 1.
   **Done 2026-12-20 (branch `fifoJoinRX`), the second way without more flops:** engine 1 joins its FIFOs (`joinRx`, the
   RP2040's FJOIN_RX; byte 13 bit 4 of the load frame), so its RX FIFO is the TX FIFO's 64-word macro, and `EthMacRXFcs.pio`
   packs 8 nibbles a word into one 64-word record per frame: the first 252 bytes and a status word (the nibbles in the last
   word, the padding, cut, FCS good). The CRC unit, fed by every `in pins, 4`, checks the FCS of the whole frame, cut or not.
   Cost: +1,357 µm² of standard cells (0.38 %), +821 cells, +2 flops, no macro. `PioAsicEthernetTb`: frames of 25, 64, 101,
   244 and 70 bytes (the last with a bad FCS) out and back, the chip's FCS check right for each; the board (T19, `ChipFpgaTop`):
   100 of 100 frames of 26 to 244 bytes, bad FCS detected 4 of 4. `EthMacRX.pio` stays for `PioLoadTopRMII`.
5. **Tests.** An ASIC testbench (`PioAsicEthernetTb`), `EthernetLoop` formal at 6 clocks, `gl_test` with the loopback
   (TD to RD, as T19).
6. **Flow.** gds on a branch; merge only if gds, `gl_test` and the precheck all pass, everything green by about
   2027-01-08, else ship the tag `cmos5lFallback`. Merged (2026-12-18 and 19); `gds` and `gl_test` pass on `cmos5l` (259cac5); the
   precheck passed on the final `cmos5l` (d1fb541) and the choice is made: ship `cmos5l` ("Open tasks" at the top).

**Status 2026-12-19, what was done** (steps 1 to 5 of the plan are done and merged; the precheck of step 6 and the choice of what to ship were open then and are done since 2026-12-20, below).
- **Gate-level Ethernet test (step 5): done (2026-12-18).** `test/test.py` `ethernetLoopback`: `ui[7]` high, TD wired to RD
  (driven a quarter clock after the falling edge), both MACs loaded over the UART pin, one 25-byte frame out through the
  PHY and back through the receiver with a good FCS, over 200 changes on the transmit pair, no X on `uo_out`. Passes on the RTL
  (`make asicTest`) and on the routed netlist of the e28b103 `gds` run (35 minutes for the four tests, this one 21 at 115200
  baud). In CI since the `fastUart` push: the `synth` run passes 4 of 4 in 44 s (this test 27.7 s) now that the chip's UART is
  at 3 Mbaud.
- **Host link at 3 Mbaud (merged as 43f11ba, 2026-12-19).** `BAUD` 3_000_000 in `PioAsicTop` (10 core clocks a bit, exact).
  On the FPGA (`make fastUartTop`): CRC check 252 of 252 four times and SPI loopback in both modes pass (HardwareTests.md,
  "The host link at 3 Mbaud"). On the chip: `make sim` (71 benches then), `make asicTest` (4 of 4) and the `synth` gate-level run
  (4 of 4) pass; on the board since, on `ChipFpgaTop`: T1, T3 and T15 at 3 Mbaud (2026-12-19). It found a stray start byte on `uo[0]` at reset (the core's flops are reset only after
  `rst_n` is released), fixed with `bootN` from `ClockHalf` (8f23400, one gate). `gds` passed on it.
- **FPGA build is the chip's top (merged into `cmos5l` as 259cac5 on 2026-12-19, from branch `chipClockTop`).** `Fpga/ChipFpgaTop.sv` replaces
  `PioLoadTop`: the 27 MHz oscillator's rPLL makes 60 MHz (`EthernetPLL`, `PHY_MHZ=60`) and `tt_um_pioEmulator` runs on it
  with its 30 MHz `clkHalf` (a `BUFG` under `-DFPGA_CLOCK_BUFFER`, the only functional edit in `src/` and inert for the ASIC; the other `src/` edits are the default `CLK_HZ` and timeouts of the host-link modules, which the chip overrides, and comments). One
  target: `PIO_TARGET`, `make loadTop`, `phy60Top` and `fastUartTop` are gone. The test programs are retimed for 30 MHz
  (UART 10 cycles a bit, divider 26; USB 20 cycles a bit, divider 1; PS/2 divider 30), so no fractional divider is needed.
  `make sim` 55 PASS, `loaderSim` 50 PASS, 330 tool tests, `make lint` and `asicSrcCheck` pass. Bitstream timing with the
  constraints attached (`ChipFpgaTop.sdc`): `chip.clk` 119.79 MHz at 60 required, `chip.clkHalf` 41.76 MHz at 30, no hold
  violations. On the board (2026-12-19, all PASS): T1 (plain and duplex), T4, T5, T6, T7, T9 (Pico TAP), T10, T11 to T14 (the
  USB programs at 20 cycles a bit, 1.5 Mbit/s, `bad=0` on the Pico), T15, T19 (T18 was folded into it), and T2 again on the Pico alone (551 of 551 rounds). T3 on the analyser, the
  three UARTs: at 115200 the Pico hardware UART 8.6807 µs, the Pico PIO UART 8.6812 µs, the FPGA 8.6677 µs a bit; at 3 Mbaud
  all three 333.3 to 333.4 ns, the FPGA exact (divider 1). T1 at 3 Mbaud on the pads (`UartPicoCheck.py --uartBaud 3000000`, the
  Pico partner built for 3 Mbaud): plain 5 of 5, duplex 10 of 11.
  CI: all seven workflows passed on 521a43d on the branch (the first push with the `ClockHalf.sv` buffer), `gds` and `formal`
  included. On 06e355f `gds` was cancelled by the next push. On the merge, 259cac5 on `cmos5l`, at 15:06 UTC: `docs`, `formal`,
  `fpga`, `site`, `synth` and `test` passed, and `gds` passed too (14:14 to 15:41 UTC, 1 h 26 min). The Tiny Tapeout precheck was a manual job
  then; it passed on d1fb541 (2026-12-20).
  The first run after a bitstream load that failed with "no acknowledgement" (seen on T15 and T11; the retry passed) is explained
  (2026-12-20): `openFPGALoader`'s USB access to the FT2232, not the bitstream or the chip; any open and close of the port first
  cures it (HardwareTests.md, troubleshooting). The one duplex run at 3 Mbaud that counted 280 frames when 100 were sent did not recur in 58 clean duplex runs since
  (2026-12-20: 50 in a row and 8 cycles of three plain runs then a duplex run, the Pico partner rebuilt for 3 Mbaud); the cause is not known. `PioLoadTopRMII` (T16, T17) is not converted and still runs at 27 MHz, kept as it is by decision and not
  re-run on the board.
- **`EthernetLoop` formal at 6 clocks a bit (step 5): done (2026-12-19).** `bmc60` (700 clocks), `cover60` and `PairInputEquiv` pass, locally
  and in CI (`make formalEthernet`, one parallel job each). Ideal wires and bounded: jitter and clock offset stay with the simulations
  ([Formal](../../docs/Site/Formal.md#formalEthernet60)).
- **Board regression (docs/Site/HardwareTests.md, the smoke set): done on the final RTL.** S1 to S6 (T15, T4, T1, T5,
  T11 and T12, T19) passed on `ChipFpgaTop`, the chip's own top, on 2026-12-19 and again on `46bb5bf` (2026-12-20, `joinRx` in; its
  `src/` is that of the final build `33b45cb`). Run it again after any change to the engine, host link or PHY.
- **Netlist equivalence (`make formalNetlist`) on the SRAM build: done 2026-12-21.** The routed netlist of `33b45cb` proves equivalent
  to its RTL, all 3,087 partitions (`Asic/TODO.md`, "Done since the 2026-12-15 sign-off").
- **Board tests on the chip's top: the rest is not planned (decided 2026-12-20).** The main board tests are done: T19 and the smoke
  set S1 to S6 on `46bb5bf`. Left unrun: T8 (SWD master against a real debug port; it passed on the old 27 MHz build), T9 against
  the Due, the error steps of T4, and the SPI and I2C clock rates on the analyser (T3 did the UARTs).
- **What is on `cmos5l`.** All of it: the ASIC trial (the PHY, the `ui[7]` strap, `ClockHalf`, the SDC, `info.yaml`, `config.json`) was
  merged on 2026-12-18 (123e60a), the 3 Mbaud link on 2026-12-19 (43f11ba) and the FPGA's own top on 2026-12-19 (259cac5).
- **Write-up.** `docs/Writeup.md` is complete (2026-12-19). Reread for numbers 2026-12-20, and its figures replaced by the final build's
  (`33b45cb`) on 2026-12-21.
- **Housekeeping, done 2026-12-19:** `chipClockTop` (merged) and the remote trial branches `baby-tx-uart` (7f5e768) and `synthArea-45`,
  `-both`, `-dens`, `-grt` (5434601, 40431b7, 298aa34, 5fc1d59) are deleted; `git branch <name> <id>` restores one.

- **Gate-level X sweep: done (2026-12-20).** `Tools/GateLevelXCensus.py` on the four gate-level tests (all PASS, 94 s) of the routed netlist
  of the 259cac5 `gds` run (2,994 flip-flops, all `dfrbpq_1`), every flop starting at X: 859 flops (28 registers) never take a known
  value in the whole run, and 891 are X at the end. None is control state (no counter, pointer, state or flag, the `idx` class that
  was fixed in e28b103). They are storage and data paths that the tests do not reach: the RX FIFO words never written (slice 0's all
  16, slice 1's words 9 to 15; the tests receive 9-word frames on engine 1), the registered read data of the RX FIFOs (`memRd`:
  slice 0's never read, slice 1's back to X when the read pointer passes the written words), engine 1's TX FIFO data path
  (`bypassData`, `wrData`), and engine 1's data-frame registers (`push.low`, `dataStatus`: `DataPush` writes `low` byte by byte before
  the word is built, and `PioSlice` reads `dataStatus` only when `dataDone` is set in the clock that writes it). Because a flop that is
  never loaded shows up in this list, it covers every flop, not only the exercised ones; what it cannot show is a flop that is known
  after reset in one scenario and left X by a scenario the tests do not run.

- **Ship decision and the precheck, done (2026-12-20).** The Tiny Tapeout precheck passed on `d1fb541`, the head of `cmos5l` (run 2026-12-20, `gds` 63 min, `precheck` 10 min, `gl_test` 2 min; the KLayout DRC with the PDK deck took 7 min 52 s)**, so it settles the KLayout-only DRC setting too (`Asic/TODO.md`). All seven workflows pass on
   that commit. The precheck runs after `gds` on every push since 2026-12-20; the tag `cmos5lFallback` is not needed.

Decided: ship `cmos5l`. `gds` passed on the head 24f0d26 (the first attempt of the run, 18:44 to 20:29 UTC on
2026-12-19, 1 h 45 min), and on the merge 259cac5 before it; the other six workflows pass too. The tag `cmos5lFallback` (`b8d07c3`,
the chip without the PHY) stays as a record and is not the submission; it was the way back if the precheck or `gds` failed; neither did.
- **Slow-corner margin.** On the final build (`33b45cb`, 2026-12-20) the slow corner allows `clk` 126.4 MHz and `clkHalf` 33.5 MHz:
  11.7 %; typical 195.6 and 53.9 MHz, fast 287.5 and 84.0 MHz; worst setup slack 3.48 ns, hold 0.17 ns. Before it, on the 259cac5 `gds` run (2026-12-19) the slow corner allows `clk` 131.2 MHz (60 needed) and `clkHalf`
  35.2 MHz (30 needed): about 17 %, up from 11 % on e28b103 (33.5 MHz); typical 203 and 56.7 MHz, fast 300 and 88.2 MHz; no setup or
  hold violations. Not looked at, and dropped from the open list (2026-12-20): which
  path is the worst, and why the worst setup slack fell from +10.2 ns on the build before the PHY to about +4 ns (it needs the per-corner
  reports in the 322 MB `GDS_logs` artifact; signoff passes with the margin above).
- **Slew and capacitance warnings.** On the final build: 35 slew warnings at the slow corner, 3 at each other, 9 capacitance in each.
  Before it: 131 slew, 744 fanout and 9 capacitance violations before the repair (`gds` on 259cac5). After
  routing the checkers still warn: slew in the slow and typical corners (about 9 and 1 by the summary table, whose columns are cut
  off in the log; 22 slow on e28b103), capacitance in all three. They are warnings, not errors. Which nets, and whether they are in the
  new logic or the macros, was not looked at and is dropped from the open list (2026-12-20); the reports are in `GDS_logs`,
  `57-openroad-stapostpnr`, if it is ever wanted.
- **The 60 MHz input: answered from the sources (2026-12-19), not tried on a board.** Read from the Tiny Tapeout demo-board firmware
  (`tt-micropython-firmware`, `demoboard.py`, `project_design.py`) and the Commander app (`ttcontrol.py`):
  - The board sets the clock from the shuttle index's `clock_hz` (our `info.yaml` value, 60000000) when a design is enabled with the
    SDK, unless a `config.ini` entry overrides it. The Commander app's `select_design` turns that off and sets the clock only if the
    app passes one, so with the app the clock may have to be set by hand (`set_clock_hz`). With 30 MHz in the core would run at 15 MHz
    (UART baud and frame time-out wrong by 2).
  - 60.000 MHz is exact: the RP2040's PWM divides its system clock by an even integer, and the search finds 120 MHz / 2. No rounding
    error at the divider; the crystal's own accuracy is what is left against the ±100 ppm of 10BASE-T.
  - Not known, and not going to be measured (decided 2026-12-20: it needs a scope, and the analyser's 24 Msps cannot show a 60 MHz
    edge): the pin's waveform at 60 MHz (the duty cycle, which the PHY's falling-edge samples depend on) and the demo board's
    clock tolerance.

### Open, in detail

The list is at the top of this file ("Open tasks"); these are the entries it points to.

- **The `ui[7]` strap.** With it low the PHY is in reset and the chip behaves as `cmos5l`. Check what a floating `ui[7]`
  reads on the board (the default level of the input).
- **Pad threshold and clock tolerance.** The pad input threshold of the IHP IO cells (sets the receive bias); the demo board's clock tolerance against
802.3's ±100 ppm for the transmitter.

