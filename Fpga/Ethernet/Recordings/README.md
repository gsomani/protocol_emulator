# Recordings of a real 10BASE-T line

Reference data for testing our own PHY (`PairInput`, `ManchesterRX`, `MIIRXAlign`): what the FPGA's input pins see
on a real line, recorded by `EthRecorder` in `PioLoadTopRMII` on the Tang Primer 20K Dock and read out with
`Tools/EthRecorder.py record`.

## Format

Text, one 32-bit hex word per line, as the recorder streams it: a header (magic 0x5245, number of words, trigger word,
DEPTH_LOG2, flags), then the 16-bit words two to a line. Each word is `{sample[9:0], run[5:0]}`: a sample held for
`run` clocks of 120 MHz (8.333 ns). Sample bits, bit 0 first: RXD0, RXD1, CRS_DV, TXD0, TXD1, TX_EN, RX−, RX+, TX−,
TX+. The tap bits are the line wires against the FPGA input threshold (LVCMOS33, about 1.5 V), not voltages.

Decode, check, or view one:

```
python3 Tools/EthRecorder.py decode --file Fpga/Ethernet/Recordings/TX64Bytes2.txt --check tx --vcd Build/TX64Bytes2.vcd
gtkwave Build/TX64Bytes2.vcd
```

In the waveform, time 0 is the start of the recording; the trigger (TX_EN rising) is about 1075 µs into it.

## Setup

- The Dock's RTL8201F at 10BASE-T (link to a router), sending frames from EthMacTX through the RMII.
- Taps under the jack J9: pin 1 (TX+) to J6 pin 11 (D14), pin 2 (TX−) to J6 pin 12 (E15), pin 3 (RX+) to J6 pin 6
  (C12), pin 6 (RX−) to J6 pin 5 (B12); plain wires held by hand on the pins, no series resistors. The wires sit at
  about 1.6 V DC. The receive taps are on the PHY's side of the jack's transformer: what our own receiver would see.
- Recorder: 32768 words, 2048 of them before the trigger.

## The recordings (2026-12-12)

| File | Frame | Notes |
|---|---|---|
| `TX64Bytes1.txt`–`TX64Bytes3.txt` | 64 bytes, broadcast, EtherType 88B5, payload `Hello` | both wires; recording covers ~16 ms |
| `TX1000Bytes1.txt`, `TX1000Bytes2.txt` | 1000 bytes, payload bytes 00, 01, … FF, 00, … | both wires; 8064 bits on the line |
| `RX194Bytes1.txt` | 194 bytes from the network (IPv6 multicast to 33:33:00:00:00:16) | triggered by CRS_DV; a link pulse 4.0 ms later |
| `RX146Bytes1.txt` | 146 bytes from the network (IPv6 multicast to 33:33:00:00:00:01) | triggered by CRS_DV; a link pulse 4.7 ms later |
| `RX1008Bytes1.txt`, `RX1008Bytes2.txt` | 1008 bytes: a UDP broadcast to port 9 sent over Wi-Fi from a laptop on the same router, payload bytes `(7i + 3) & 0xFF` for i = 0…961 | triggered by CRS_DV; 8128 bits on the line |

All decode from the pair, from each wire alone, and from the RMII, with the same bytes and a good FCS
(`--check tx` or `--check rx` passes).

Measured from the transmit ones:
- RMII to line delay through the PHY: 4.75 µs (SFD to SFD, and TX_EN fall to the last data edge).
- During a frame the pair reads (0,1) 33 %, (1,0) 33 %, (1,1) 34 % and never (0,0): both wires sit just above the
  input threshold, so both read 1 at every crossing.
- Half-bits read as 58 ns and 42 ns (7 and 5 clocks) instead of 50 and 50; the TX− edges are ±1 clock from the TX+
  edges.
- The PHY's bit clock against the recorder's: −25 ppm (both 1000-byte recordings agree within 1 ppm); edges within
  ±7 ns of a straight line over the 806 µs frame.
- No link pulses in the 16 ms around any frame.

Measured from the receive ones (frames from other stations, through the cable and the jack's transformer):
- Line to RMII delay through the PHY: 4.58 µs and 4.72 µs (SFD to SFD; the RMII at 10 Mb/s moves in 200 ns dibits).
- The pair reads (1,1) only 9–15 % of the time (34 % on transmit), never (0,0); half-bits 42/58 ns in one, mostly
  50/50 in the other; RX− edges within ±1 clock of RX+.
- Clocks: −7 ppm and about 0 ppm against ours in the short frames (123–161 µs, so a few ppm either way); −2.0 and
  −4.5 ppm in the two 1008-byte ones (813 µs): the router's clock is within a few ppm of ours. Mid-bit edges within
  about −7…+2.5 ns of a straight line.
- In the 1008-byte ones: (1,1) 10 % of the time; half-bits of 5, 6 and 7 clocks all common (±1 sample of jitter,
  against a steady 5/7 split on transmit).
- A link pulse in each (two changes of the pair, 117 ns long), and one change about 460 ns after the last bit (the
  end-of-frame idle).

Not yet: frames longer than about 1060 bytes (the recorder's memory), link pulses on their own.
