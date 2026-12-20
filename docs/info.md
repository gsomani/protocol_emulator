<!---

This file is used to generate your project datasheet. Please fill in the information below and delete any unused
sections.

You can also include images in this folder and reference them in the markdown. Each image must be less than
512 kb in size, and the combined size of all images must be less than 1 MB.
-->

## How it works

Two PIO state machines (the programmable I/O of the Raspberry Pi RP2040/RP2350), loaded with programs over a UART,
emulate serial protocols on eight pins; next to them sits a 10BASE-T Ethernet PHY. `src/Pio/PioEngine.sv` is a
SystemVerilog implementation of the PIO state machine (all nine instructions, side-set, delay, wrap, fractional clock
divider, TX/RX FIFOs, autopush/autopull). The programs are ordinary `.pio` files that also run unmodified on a Pico.

The included programs are an 8N1 UART transmitter and receiver, plus SPI, I2C, PS/2, SWD, JTAG and USB low-speed host
programs, and a 10BASE-T MAC (transmit on one engine, receive on the other), all loaded over the UART; see
`docs/Site/PioPrograms.md` and `docs/Site/HostLink.md`.

The top level is `tt_um_pioEmulator` (`src/PioAsicTop.sv`): the two-engine loader with program memories and 64-word TX
FIFOs in SRAM macros (16-word RX FIFOs in flops), and the PHY (`src/PioAsicEthernet.sv`: Manchester coding, link
pulses, clock recovery, squelch). The PHY talks to the engines over an internal MII on engine pins 8 to 20.

Clock: **60 MHz in.** The PHY runs on it (6 clocks a bit); the engines and the host link run on half of it, 30 MHz
(`src/ClockHalf.sv`). With another input clock the core runs at half that clock, so the UART baud rate and the frame
timeout scale with it, and the PHY is off its 10 Mb/s.

The same SystemVerilog builds for a Tang Primer 20K FPGA (`ChipFpgaTop`), where it was tested on the board; `make
asicSrc` keeps `source_files` in `info.yaml` in step.

Pins:

- `ui[0]` UART RX and `uo[0]` UART TX: the host link, 3 Mbaud 8N1.
- `uo[1]` a program is running, `uo[2]` the last frame was rejected, `uo[3]` UART framing error seen, `uo[4]` serial
  activity.
- `uio[7:0]` PIO pins 0 to 7.
- Ethernet: `uo[5]` TD+, `uo[6]` TD−, `ui[1]` RD+, `ui[2]` RD−.
- `ui[7]` Ethernet enable: low holds the PHY in reset, and the chip is then the two engines alone. Drive it; do not
  leave it floating.

Frames and settings are those of `Tools/PioLoad.py` (`docs/Site/HostLink.md`); a data frame holds at most 64 words.
Ethernet: the transmit MAC sends frames of up to 244 bytes (the 64-word TX FIFO). The receive MAC runs with its FIFOs joined
(a 64-word RX FIFO) and gives one 64-word record per frame: its first 252 bytes and a status word with the length, whether
it was longer, and the chip's own check of the FCS of the whole frame.

Full design, implementation and test description: the pages in [docs/Site](Site/Index.md).

## How to test

Set the clock to 60 MHz, hold `ui[7]` low, release reset, and connect a 3.3 V USB-serial adapter at 3 Mbaud to `ui[0]`
and `uo[0]`. `Tools/PioLoad.py` loads a program and its settings and exchanges data; for example a PIO UART or SPI
program on `uio[7:0]`.

Ethernet: drive `ui[7]` high. A loopback needs no network: connect `uo[5]` to `ui[1]` and `uo[6]` to `ui[2]`, then
`python3 Tools/PioEthernet.py load --port <port>` and `python3 Tools/PioEthernet.py loopback 100 --port <port>` (each
frame, 26 to 244 bytes, must come back unchanged with the chip's FCS check good). The same test passed on the FPGA build of
this design (`docs/Site/HardwareTests.md`, T19).

Simulation (no hardware): `make sim` runs the engine, UART, host link and Ethernet testbenches; `test/` holds the
cocotb tests that also run on the gate-level netlist.

## External hardware

A 3.3 V USB-serial adapter that can run at 3 Mbaud for the host link. Devices under test on `uio[7:0]` (3.3 V logic).

For Ethernet on a real cable: the line side is not on the chip. TD+/TD− need series resistors and a transformer
(an RJ45 jack with magnetics), and RD+/RD− a receive bias network at the pads' input threshold. The loopback above needs
only two wires.
