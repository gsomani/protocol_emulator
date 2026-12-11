# 10BASE-T: what is left

The plan: a 10BASE-T PHY in RTL at 120 MHz (`Fpga/Ethernet/`), with the PIO engines as the MAC at 27 MHz, talking to
the PHY over MII-like signals on engine pins. Written 2026-12-11.

## Done

| Step | What | Commit |
|---|---|---|
| 0 | 120 MHz PLL (`EthernetPLL`), checked on the board | 5391813 |
| 1 | Transmitter RTL and bench (`EthernetTX`: ManchesterTX, NLPGen, TXDriver; `EthernetTXTb`) | a3c81fc |
| 2 | Transmitter in the bitstream on PMOD J6 (B13 TD+, A14 TD−); link pulses 16.0014 ms apart on the analyser | 79c1ad8 |
| 3 | Receiver RTL and bench (`EthernetRX`: ManchesterRX, MIIRXAlign; `EthernetRXTb`) | e7360ad |
| 3 | Receive pair on two ordinary inputs (`PairInput`, C12 RD+, B12 RD−); levels and hold checked on the board | c8ed15d, 9df89f8 |
| 4 | Formal round trip (`Formal/EthernetLoop.sby`, `bmc`, 700 clocks, abc `bmc3`, in `make formal`): every nibble out in order with RX_DV, 99 + 48 k clocks, one end rise, nothing else; needs ≥ 6 preamble nibbles | 563a316 |
| 5 | Transmit MAC `EthMacTX.pio` (engine 0) with its go `EthTXGo.pio` (engine 1; replaced in step 6), frame tool `Tools/PioEthernet.py` (FCS, words, data frames; `PioEthernetTest.py`), bench `PioLoadTopEthernetTb` (whole top level, PHY at 120 MHz): both frames bit for bit, TXD/TX_EN change ≤ 23 of the PHY's 47 clocks after TX_CLK rises. Not yet on the board | 1713d18 |
| 6 | Host go: an IRQ frame (type `03`/`13`, `PioFrame.buildIrqFrame`) sets IRQ flags in both engines (`PioLoadCore`; in `src/`, so on the ASIC too); `EthTXGo` gone, engine 1 free. EthMacTX clears flag 0 after the header (a stray go cannot start a frame early; checked in the bench). `HostLinkFormal` models type 03 | 2edb0d1 |
| 7 | Receive MAC `EthMacRX.pio` (engine 1): a 5-bit sample (RXD, RX_DV) per RX_CLK rise, six to a word, the end sample (RX_DV = 0) pushes the frame's last word; `PioEthernet.py` `RxDecoder`, `receive`, `decode`. `PioLoadTopEthernetTb` loops TD into RD: both frames back nibble for nibble (22 and 107 RX words), `decode --expect 2` in `make sim` checks their FCS. Ideal timing only (one 120 MHz clock for both halves); not yet on the board | 00a8a1b |

MII on the engine pins: TXD 8–11, TX_EN 12, TX_CLK 13 (from the PHY); RXD 14–17, RX_DV 18, RX_CLK 19, CRS 20.
`probeRX` on B14 (J6 pin 9) shows the receive line as one bit.

## Remaining steps

5. **EthMacTX on the board.** Load it (`PioEthernet.py load`), send frames (`PioEthernet.py send <payload hex>`; the
   go is an IRQ frame, step 6, so the bitstream must have it). The analyser (24 MS/s) cannot resolve the 50 ns
   half-bits, but it shows a burst on TD+/TD− of the frame's length (72 bytes: 57.6 µs) between the link pulses;
   Wireshark (step 9) is the real check.
8. **Loopback on the board.** TD+/TD− (B13/A14) into RD+/RD− (C12/B12) through resistors, both engines running: frames
   sent by EthMacTX come back through EthMacRX byte for byte (`PioEthernet.py load`, then `PioEthernet.py loopback
   100`: sends and reads back on one link). This is the first test of `PairInput` at 10 Mb/s (the board check so far
   was DC only); watch B14 on the analyser.
9. **Laptop and Wireshark.** Through the HR911105A MagJack: frames from the board seen in Wireshark, frames from the
   laptop received and FCS-checked. The laptop's link light must come on (link pulses are already sent).
10. **ARP and ping.** Answer ARP requests and ICMP echo for a fixed IP, probably with the logic on the host (Python),
    the board acting as the network interface.
11. **Docs and CI.** Site pages for the MAC programs and the frame tool; CI runs for any new tests, each with a README
    badge (every workflow runs on push).

## Hardware

- **Parts:** SmartElex RJ45 MagJack breakout (HR911105A; Robocraze, ₹149). Resistors: series resistors for TD
  (47 Ω each was the plan), 100 Ω across RD+/RD−, a divider for the receive centre-tap bias, and a 100 nF bypass on it.
- **HR911105A pins:** P1 TD+, P2 TD−, P4 TX centre tap, P3 RD+, P6 RD−, P5 RX centre tap, P8 chassis GND;
  green LED 9→10, yellow 12→11. Datasheet: ~/Videos/Datasheet.pdf.
- **Receive bias:** with `PairInput`, bias the RX centre tap (P5) near the input threshold, **about 1.4 V** (not
  1.2 V as first planned for the LVDS buffer), so each wire's ±1.25 V swing crosses both input thresholds.
- **Transmit centre tap (P4):** still to decide (decouple to ground, or bias); check against the driver (two LVCMOS33
  pins in antiphase, both low when idle).
- **Lab notes:** JTAG load needs `openFPGALoader --freq 2000000`; if a load is killed half-way, unplug and replug the
  board's USB. Bank 7 (J6) measured 3.3–3.4 V.

## Open points

- **Preamble margin.** The formal round trip (step 4) shows the receiver needs 6 nibbles of `5` before the `D`, not
  5: a frame right after a link pulse (or another frame's start of idle) loses a bit, because `PairInput` holds the
  line high and the first edge is a bit boundary. A real frame has 15, so 9 to spare with ideal timing; with jitter
  each lost or rejected preamble bit comes off that (`EthernetRXTb` with a 24-bit preamble: ±8 ns). The `cover`
  task (about 20 minutes) is not in `make formal`.
- **The GW2A's differential input does not work with apicula.** On the board, both `ELVDS_IBUF` (C12/B12) and
  `TLVDS_IBUF` (D14/E15, a true pair) read 0 whatever RD− did. Worth confirming with Gowin's IDE (to tell a toolchain
  fault from a board or bank one) and reporting to apicula. If it can be made to work, it would let long cables work.
- **`PairInput` needs a large signal.** Fine for the bench and a short patch cable; a long cable's attenuation would
  stop it. Fallback if needed: an external receiver (SN65LVDS2, or a fast comparator such as TLV3501) into one pin.
- **Jitter margin.** With the 3 ns skew between the wires: every 1518-byte frame up to ±12 ns, 9 in 10 at ±14 ns
  (`EthernetRXTb +sweep`). With a preamble cut to 24 bits only ±8 ns.
- **Bench gaps.** At the fixed ±10 ns the bench no longer catches the old lopsided windows (the sweep still shows
  the difference); the exact rounding of the loop correction is checked only by a one-off script, not by the bench.
- **ASIC.** No PLL in the SG13CMOS5L PDK (stdcell, io, sram only). The Tiny Tapeout demo board can supply up to
  66.5 MHz, so a PHY on the ASIC could run at 60 MHz (6 clocks a bit; the RTL assumes a whole number) with the rest
  of the chip on a generated 10 MHz clock (`create_generated_clock -divide_by 6`) and the MII crossing through the
  existing synchronisers. First check: run `EthernetRXTb` with 6 clocks a bit and see the jitter margin; then synthesis
  and timing of the PHY in SG13CMOS5L, and its area in the 8×4 tiles.
