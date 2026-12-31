---
title: Hardware tests
group: Verification
order: 12
---

{.lead}
The hardware tests T1 to T19 run the design on the Tang Primer 20K Dock against a Pico 2, real debug ports, an Ethernet PHY and a laptop; the smoke set re-runs the main ones on the chip's own top. They show four things: the same PIO programs run on the Pico and on the FPGA, the Pico and the FPGA talk to each other, the PIO UART behaves like a real hardware UART, and the FPGA talks to a laptop.

{.crumb}
**Level 1 · System.** After [the simulation tests](Testing.md): the same programs and host tools on the board. Setup and the one wiring the Pico tests share first, then each test with its wiring, steps and measured results.

The tests use **real UARTs as the far end** (the Dock's BL702 bridge, the RP2350's UART0, a USB-serial adapter), so a pass means the PIO UART is a normal 8N1 UART, not merely compatible with itself. Every FPGA test but T16 and T17 runs on one bitstream, the chip itself (`ChipFpgaTop`, `make prog`; the PLL makes 60 MHz from the 27 MHz oscillator and the core runs at 30 MHz, 3 Mbaud on the host link); each test loads its own program over the USB serial port.

> **Status of the results below.** All of them were measured on the earlier 27 MHz board build, `PioLoadTop` (host link 115200 baud, 8 UART cycles a bit, 18 USB cycles a bit, PS/2, I2C, SWD and JTAG dividers for 27 MHz). That build and its targets (`loadTop`, `phy60Top`, `fastUartTop`) are gone; the board now runs `ChipFpgaTop` (`make`), and its programs are retimed for 30 MHz (UART 10 cycles a bit, divider 26; USB 20 cycles a bit, divider 1; PS/2 divider 30). The simulations pass on it (`make sim`, `make loaderSim`), and T1, T4 to T7, T9 to T15 and T19 have been run on the board with `ChipFpgaTop` (2026-12-19, below, all PASS), the smoke set again on RTL identical to the submitted build (2026-12-20); T3 was run again on 2026-12-19 for all three transmitters, at 115200 and at 3 Mbaud (the FPGA and the Pico in separate captures); T2 was run again the same day on the Pico alone; T8 needs a real debug port and is not planned on `ChipFpgaTop` (decided 2026-12-20, with T9 against the Due, the error steps of T4 and the SPI and I2C clock rates). T16 and T17 use `PioLoadTopRMII`, which is not converted and still runs at 27 MHz. The dividers, baud rates and bit times in the results are those of 27 MHz.

| # | Test | Shows | Equipment | Result |
|---|---|---|---|---|
| [T1](#hwT1) | Pico PIO ↔ FPGA PIO | The same programs on both targets interoperate | 3 wires, `make prog` | PASS 2026-11-30: 16 of 16 runs, and 4 of 4 full duplex on two engines; again 2026-12-10: 4 of 4, and 4 of 4 duplex |
| [T2](#hwT2) | Pico PIO ↔ real UART | Pico PIO is a normal UART too | The Pico alone, two jumpers | PASS (adapter-free variant `PioUartVsHwUart`) |
| [T3](#hwT3) | Waveform comparison | PIO frames look like hardware UART frames | Scope or logic analyser | PASS: bit time 8.681 / 8.681 / 8.684 µs (hardware / Pico PIO / FPGA PIO). On 2026-12-19: 8.681 / 8.681 / 8.668 µs, and 333.3 / 333.4 / 333.3 ns at 3 Mbaud |
| [T4](#hwT4) | UART-programmed SPI loopback | A program loaded over USB runs on the pins and SPI data comes back | One jumper wire, `make` | PASS 2026-11-26; again 2026-12-10 (modes 0 and 1, the four error statuses) |
| [T5](#hwT5) | FPGA I2C master ↔ Pico I2C slave | Open-drain pads with inverted output enable, clock stretching by silicon | Shared wires | PASS at 20, 53 and 100 kHz (last 2026-12-10) |
| [T6](#hwT6) | FPGA SPI master ↔ Pico SPI slave | Both directions of SPI against real silicon | Shared wires | PASS both ways at dividers 2 to 20 (SCK 3.4 MHz to 340 kHz); divider 1 fails as documented (last 2026-12-10) |
| [T7](#hwT7) | FPGA PS/2 host ↔ Pico as a PS/2 keyboard | Open-drain pads, device-generated clock, parity, the pad release while a program loads | Shared wires | PASS: nine commands with every reply right, 100 random bytes answered, three reloads added no inhibit; again 2026-12-10 (3 of 3, reloads) |
| [T8](#hwT8) | FPGA SWD master ↔ a real debug port | The SWD primitives against silicon | Three wires to the debug pins | PASS: DPIDR `2ba01477` (Arduino Due, 1.5 MHz) and `4c013477` (Pico 2, 47 kHz and below on hand-held leads) |
| [T9](#hwT9) | FPGA JTAG master ↔ Arduino Due, or the Pico as a TAP | JTAG scans against a real JTAG-DP and an emulated TAP | Four wires | PASS on both: Due IDCODE `4ba00477`; Pico TAP up to TCK 1.5 MHz (Pico TAP again 2026-12-10: 6 of 6) |
| [T10](#hwT10) | FPGA SWD master ↔ the Pico as an SWD debug port | A repeatable target with WAIT answers | Shared wires | PASS up to SWCLK 1.5 MHz (100 of 100); again 2026-12-10: 7 of 7 |
| [T11](#hwT11) | FPGA USB low-speed host ↔ the Pico as a low-speed device | Enumeration over a real bus | Shared wires, one resistor | PASS 43 of 43; again 2026-12-10 |
| [T12](#hwT12) | USB host on two engines | NRZI, stuffing and EOP in the transmitter engine, the receiver woken by a shared IRQ flag | As T11 | PASS 42 of 42; again 2026-12-10: 3 of 3 |
| [T13](#hwT13) | USB host in one engine | The 64-word program memory and relative jumps | As T11 | PASS 11 of 11; again 2026-12-10: 4 of 4 |
| [T14](#hwT14) | USB CRC16 computed by the engine | The CRC unit in a protocol program | As T11 | PASS 11 of 11; again 2026-12-10: 4 of 4 |
| [T15](#hwT15) | CRC and XOR instructions | The CRC unit and the 43-byte load frame, no pins | USB serial port only | PASS 252 of 252 answers (last 2026-12-10) |

**Re-run on 2026-12-10** with the bitstream synthesised from the SystemVerilog by yosys-slang (`read_slang`, [Build flow](BuildFlow.md#makefiles)) instead of from the sv2v output, loaded into SRAM: T1, T4 to T7, T9 (the Pico as a TAP) and T10 to T15 passed, each with the results given under the test. T2 (the Pico alone), T3 (needs a scope) and T8 (needs a real debug port) were not run again. The check scripts were those after the refactoring of `Tools/PicoSupport.py` (`runCounterCheck`) and `Tools/PioLink.py` (`exchangeGroups`).

## How a hardware test is done {#hwMethod}

Every test on this page follows the same steps. Not every early test did all of them; each test says what it ran.

| Step | What is done | Why |
|---|---|---|
| 1. Simulate first | The same program and host tool run in a testbench against a model of the far end | A board failure then points at wiring, timing or electrical behaviour, not at logic |
| 2. Choose a far end we did not design | A Pico 2, a real debug port, a PHY and router, a logic analyser | A design tested against itself can agree with its own mistake |
| 3. Fix the setup | One bitstream (the chip's own top) and one shared wiring; each test loads only its program | Fewer things change between tests |
| 4. Check the idle state | Lines read as the protocol expects before the first transfer | A floating or miswired line looks like a protocol bug |
| 5. Run a script with one pass line | It sends known or random data and checks what comes back | No judging of output by eye |
| 6. Check both ends | The far end's own counters must move by exactly what was sent | Catches lost, repeated or extra traffic that the data alone hides |
| 7. Prove it can fail | Move a wire, corrupt a frame or an FCS, address an absent device | A test that cannot fail shows nothing |
| 8. Repeat and push | Repeated runs, all counted; raise the speed until it fails | Gives the margin, not just one pass |
| 9. Measure timing where it matters | Bit times and waveforms on a logic analyser | The two ends can agree and still be off the standard rate |
| 10. Record | Date, build, result, and what was not run or not explained | So a later result can be compared |

**When a test fails,** narrow it before changing the design: loop one end back on itself, hold a line at a known level,
decode a capture at the far end of the wire. Then fix the cause and, where possible, add a simulation or unit test that
pins it. In the [smoke set](#hwSmoke), a step that needs a second try is a finding, not a pass.

## Setup {#hwSetup}

* **Build everything first:** `make sim`, `make` (the bitstream `Build/ChipFpgaTop.fs`), then `make picoBuild BIN=<name>` per test.
* **Serial permission:** `sudo usermod -aG dialout $USER`, then log in again.
* **Find ports:** `ls /dev/ttyUSB* /dev/ttyACM*`. With the Dock plugged in the BL702 shows two USB serial ports; the first is normally JTAG (used by `openFPGALoader`), the second the UART (for example `/dev/ttyUSB1`).
* **Pico results over USB:** `PioUartVsHwUart` and `PioUartPartner` also print a summary line once a second on a USB serial port (`/dev/ttyACM0`): `python3 -m serial.tools.miniterm /dev/ttyACM0 115200`. This works on a Pico 2 W, whose LED is not on GP25. `PASS` means every round so far passed.
* **Pico status LED:** `PioUartVsHwUart` and `I2cSlaveRegisters` drive the onboard LED (GP25 of a Pico 2; a Pico 2 W has no such LED); the other test binaries report over USB only. **Off** = no round finished yet, **steady on** = every round so far passed, **blinking 2 Hz** = at least one round failed (sticky until reset). No debug probe is needed to read the result. With a probe, change the runner in `Pico/.cargo/config.toml` to `probe-rs run --chip RP235x` to also see the defmt log.
* **Pico test frames:** each round sends `A`, `U`, a rotating printable character and its mirror in the printable range (`Board::testFrame`: 0x20 with 0x7E, 0x21 with 0x7D, ...), so over 95 rounds every printable ASCII character crosses the link in both roles. All bytes are printable so the traffic reads cleanly in a serial terminal. Non-printable byte values (and bit patterns such as 0x00 or 0xFF) are not covered by the Pico tests.
* **Flash a Pico binary:** `make picoFlash BIN=<name>` (or `make -C Pico flash BIN=<name>`): a Pico already running one of the test binaries is rebooted into BOOTSEL over its USB serial port (the port set to 1200 baud, `Pico/src/UsbLog.rs`), so no button is needed; hold BOOTSEL while plugging in USB only for the first flash, or when the running binary has no USB port (`PioUartCustom`) or has hung.
* **Wiring conventions:** share ground between boards; power each board from its own USB port; everything is 3.3 V logic. The FPGA tests against the Pico all use [one wiring](#hwWiring).

<figure class="diagram">
<include src="docs/Site/Diagrams/HardwareWiring.svg"></include>
<figcaption>The bench: the laptop reaches the FPGA through the Dock's USB-serial bridge and the Pico through its own USB port. Four wires and ground join PMOD J5 to the Pico, the same for every Pico test (T6 alone uses GP18 and GP19). The two jumpers on J6 loop the PHY's TD into its RD for T19. Pin roles per test are in [the next section](#hwWiring).</figcaption>
</figure>

## One wiring for the Pico tests {#hwWiring}

The tests of the FPGA against the Pico use the same four wires (FPGA PMOD J5 pins 5 to 8, which are PIO pads 0 to 3, and the Pico's GP16, GP26, GP27 and GP20) plus ground, so nothing has to be rewired between them: the FPGA's programs take their pin mapping when they are loaded, and each Pico binary uses the pins it needs. J5 pins 1 and 2 are +3V3 outputs: never connect them. **Since 2026-12-20 the wires of pads 1 and 2 go to GP26 and GP27 (pins 31 and 32)**, not GP18 and GP19: the bench Pico 2's GP19 reads 0 with its pull-up on and nothing attached (found in the smoke run of `46bb5bf`), and GP26/GP27 suit every binary that used GP18/GP19 (I2C1's SDA and SCL, two adjacent pins for the PIO programs). The results before that date were on GP18 and GP19. `SpiSlaveCounter` (T6) still uses GP18 and GP19, since SPI0 has fixed pins, so T6 needs a Pico with a working GP19.

| FPGA PMOD J5 | Pad | FPGA pin | Pico | Pin |
|---|---|---|---|---|
| 5 | 0 | L9 | GP16 | 21 |
| 6 | 1 | N8 | GP26 | 31 |
| 7 | 2 | N9 | GP27 | 32 |
| 8 | 3 | N7 | GP20 | 26 |
| 3 or 4 | | GND | GND | 3, 8, 13, ... |

| Test | Pico binary (`make -C Pico flash BIN=...`) | Pico pins | FPGA bitstream, program |
|---|---|---|---|
| [T1](#hwT1) PIO UART | `PioUartPartner` | TX GP16, RX GP26 | `make prog`, `Tools/UartPicoCheck.py` (loads `UartRx.pio`, then `UartTx.pio`) |
| [T6](#hwT6) SPI | `SpiSlaveCounter` | MOSI GP16, SCK GP18, MISO GP19 | `make prog`, `SpiCpha1.pio` |
| [T7](#hwT7) PS/2 | `Ps2Device` | CLK GP16, DATA GP26 | `make prog`, `Ps2.pio` |
| [T5](#hwT5) I2C | `I2cSlaveRegisters` | SDA GP26, SCL GP27 (I2C1) | `make prog`, `Tools/PioI2c.py load --sdaPad 1` |
| [T9](#hwT9) JTAG | `JtagTapPio` | TCK GP16, TDI GP26, TMS GP27, TDO GP20 | `make prog`, `Tools/JtagPicoCheck.py --load` |
| [T10](#hwT10) SWD | `SwdTargetPio` | SWCLK GP16, SWDIO GP26 | `make prog`, `Tools/SwdTargetCheck.py --load` |
| [T11](#hwT11) USB low speed | `UsbDevicePio` | D+ GP26, D- GP27 | `make prog`, `Tools/UsbPicoCheck.py` (loads `UsbHost.pio`) |
| [T12](#hwT12) USB low speed, host on two engines | `UsbDevicePio` | D+ GP26, D- GP27 | `make prog`, `Tools/UsbTwoPicoCheck.py` (loads `UsbHostRx.pio` on engine 1, `UsbHostNrzi.pio` on engine 0) |
| [T13](#hwT13) USB low speed, host in one engine with a 64-word program and relative jumps | `UsbDevicePio` | D+ GP26, D- GP27 | `make prog`, `Tools/UsbOnePicoCheck.py` (resets the bus with `UsbHostNrzi.pio`, then loads `UsbHostNrziRx.pio` on engine 0) |
| [T14](#hwT14) USB low speed, CRC16 computed by the engine | `UsbDevicePio` | D+ GP26, D- GP27 | `make prog`, `Tools/UsbCrcPicoCheck.py` (resets the bus with `UsbHostNrzi.pio`, loads `UsbHostRx.pio` on engine 1 and `UsbHostNrziCrc.pio` on engine 0) |
| [T15](#hwT15) CRC and XOR instructions | none | none (the Dock's USB-serial port only) | `make prog`, `Tools/CrcHwCheck.py run` (loads `CrcOffload.pio` and `XorProbe.pio`) |

* **One bitstream for all of them.** The loadable engine (`make prog`) runs whatever program the laptop loads, one at a time, so each test only needs its program loaded (the check scripts and `PioI2c.py load` do that). The UART link is checked as two halves for that reason, or at once on the two engines with `--duplex` (an engine has one state machine: a receiver, then a transmitter).
* Not on this wiring: T2 (the Pico alone), T8 (the Pico's own debug port, three wires to its debug pads) and the Pico-alone baselines (GP2 to GP3).
* The FPGA drives or releases each pad as its program says (the programs are open drain or push-pull as the protocol needs), so a Pico binary that is not running leaves the lines to the weak pull-ups on both ends; flash the binary of the test you run.

## UART tests {#hwUart}

### T1: Pico PIO to FPGA PIO {#hwT1}

**On the shared wires, on the loadable-engine bitstream (2026-11-30); again on 2026-12-10** with the yosys-slang bitstream: 4 of 4 runs and 4 of 4 duplex. The link is checked as two halves on the ordinary `make prog` bitstream like every other Pico test (an engine has one state machine, so it cannot be a receiver and a transmitter at once); the two halves can also run at once on the loader's two engines. The Pico runs `PioUartPartner` (`Pico/src/bin/PioUartPartner.rs`): a PIO UART transmitter on GP16 (to J5 pin 5, the FPGA's RX, pad 0) sending a test frame every 25 ms, and a PIO UART receiver on GP26 (GP18 until 2026-12-20; from J5 pin 6, the FPGA's TX, pad 1) that checks every frame it gets (`Pico/src/UartFrames.rs`); these are [the wires of T5 to T10](#hwWiring). The frames are the Pico's `testFrame`: `'A'`, `'U'`, a printable character c that goes up by one each frame, and `0x9E - c`, so a lost, repeated or damaged byte shows.

Both ends run the same `UartTx.pio` and `UartRx.pio` ([UART TX](PioPrograms.md#uartTx), [UART RX](PioPrograms.md#uartRx)): the Pico clocks them at `sysclk / (10 * 115200)` and the FPGA at `30 MHz / (10 * 115200)` (divider 26, 115385 baud, 0.16 % fast). The programs use 10 PIO cycles a bit since 2026-12-19; the results of 2026-11-30 and 2026-12-10 below are from the 27 MHz build with 8 cycles a bit. The receiver samples mid-bit, so a small baud mismatch is tolerated.

<details class="detail" data-level="1"><summary>T1 procedure</summary><div class="detailBody">

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=PioUartPartner`.
2. `python3 Tools/UartPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0` runs both halves, each with its own program load:
   * **Pico → FPGA:** it loads `UartRx.pio` (the receiver on pad 0, divider 26 = 30 MHz / (10 × 115200), rounded; 29.296875 = 27 MHz / (8 × 115200) on the 27 MHz build); the Pico's frames arrive at the laptop as RX words (the byte in bits 31:24) and the script checks 160 bytes: every whole frame is `A U c 9E-c` and c follows the frame before.
   * **FPGA → Pico:** it loads `UartTx.pio` (the transmitter on pad 1, driven high at start), sends 100 frames (400 bytes) from the laptop, and compares the Pico's report line before and after: 400 bytes and 100 frames received, none bad, at most one sequence break (the numbering starts again).

   Expected: `PASS: 160 bytes from the Pico and 400 bytes to it, every frame intact, on one bitstream`.
3. Both directions at once: `UartPicoCheck.py --duplex` puts the transmitter on engine 0 and the receiver on engine 1 (`PioLoad.py --engine`), sends its 100 frames, paced 15 ms apart, while the Pico's arrive, and applies both checks to the one run.
4. By hand: `python3 Tools/PioUart.py load rx --port /dev/ttyUSB1` and `receive 40`, or `load tx` and `send 4155207e`. The Pico's USB serial line reads `PioUartPartner: sent=<n> rxBytes=<n> rxFrames=<n> rxBad=<n> rxSeqBreaks=<n>`.

</div></details>

**Result (2026-11-30).** `UartPicoCheck.py` passed on the first run and in 15 more runs out of 15: 160 bytes from the Pico and 400 bytes to it each time, every frame intact, 0 bad bytes. The simulation (`PioUartTb`: a UART peer on pad 0 and a monitor on pad 1, both halves loaded through the loader) passes too.

**Full duplex on two engines (2026-11-30).** The loader has [two engines](TopLevel.md#pioLoadCore). `UartPicoCheck.py --duplex` passed 4 runs out of 4 (160 bytes in while 400 bytes went out, every frame intact, the Pico counting 400 bytes and 100 frames with none bad), and the two-halves run still passes on the same bitstream. The simulation (`PioUartTb`) has the same duplex run in both role assignments. The serial link to the laptop is shared by both engines. On the 27 MHz build it was 115200 baud, which this test did not stress; `ChipFpgaTop` runs it at 3 Mbaud (see [the host link at 3 Mbaud](#hwFastUart)), and the duplex run passed there on 2026-12-19.

**At 3 Mbaud on the pads (2026-12-19, `ChipFpgaTop`).** The same test with the PIO UART at 3 Mbaud, the chip's own host-link rate: the FPGA's `UartRx.pio` and `UartTx.pio` at divider 1 (10 PIO cycles a bit at 30 MHz, exact), against `PioUartPartner` built for 3 Mbaud (`BAUD_RATE` in `Pico/src/Board.rs` set to 3,000,000 for one build, loaded with `picotool`; the file was put back to 115200 and that build is not committed; the Pico's PIO divider is then exactly 5.0). The check takes the PIO UART's baud as `UartPicoCheck.py --uartBaud 3000000` (default 115200, so the commands above are unchanged). The Pico's report line comes over USB as before. The wiring is the shared wires with only GP16 to J5 pin 5, GP18 to J5 pin 6 and a ground, the D+ resistor and the analyser probes off.

* **Plain (two halves):** 5 of 5 PASS, each 160 bytes from the Pico and 400 bytes to it, the Pico counting 100 frames with `rxBad=0`.
* **Duplex on two engines:** 10 of 11 PASS. The one failure was the first duplex run of the session, which came after several plain runs: `FAIL: FPGA -> Pico: the Pico saw 280 whole frame(s), 100 were sent`, that is 180 more frames than the FPGA sent. No frame was lost or damaged in any run; the Pico's `rxBad` stayed 0. The next 10 duplex runs passed, with the counters logged around the last eight: each added exactly 100 frames and 400 bytes. The cause is not known and the failure did not repeat; it may be state left over from the mode before it. **Soak, 2026-12-20:** 50 duplex runs in a row at 3 Mbaud, all PASS, and 8 cycles of exactly the sequence it came after (three plain runs, then a duplex run), all PASS; the Pico partner was rebuilt for 3 Mbaud. 58 clean duplex runs since the one failure, so it is not a steady fault; the cause is still not known. The failed first run after a bitstream load (T11, T15) is a different, explained effect (see the troubleshooting table: `openFPGALoader`'s access to the FT2232).
* `rxSeqBreaks` on the Pico rises by one per run: each run restarts the frame sequence at 0, so it is not a lost frame.

So the PIO UART's receiver, which samples 10 times a bit behind the two-flop input synchroniser, decodes 3 Mbaud, and so does the transmitter (its bit time was measured in [T3](#hwT3)).

An earlier T1, on the UART echo bitstream that has since been removed, ran over 1000 rounds with 0 failures.

### T2: Pico PIO to a real UART {#hwT2}

**On the Pico alone.** The Pico's PIO UART runs against its own hardware UART0 instead of a USB-serial adapter. Two jumpers on the Pico, no FPGA:

```
GP2 (pin 4)  PIO UART TX  ---->  GP1 (pin 2)  UART0 RX
GP0 (pin 1)  UART0 TX     ---->  GP3 (pin 5)  PIO UART RX
```

Flash `make picoFlash BIN=PioUartVsHwUart` and read `/dev/ttyACM0`. Each round the PIO transmitter sends a frame, UART0 checks every byte and sends it back, and the PIO receiver checks the echo. Pass: `PioUartVsHwUart: PASS ... fail=0`.

This shows the PIO UART's frames are decoded by real UART silicon and vice versa, but both ends share one chip and clock, so it does not test tolerance to a different baud clock. T2 as originally specified (a USB-serial adapter as the far end) was not run; this adapter-free variant tests the same claim.

**Result, 2026-12-19.** Run again after the PIO UART was retimed to 10 cycles a bit (`CustomPioUartTx` and `CustomPioUartRx`, 115200 baud at the Pico's 150 MHz system clock) with the jumpers above and `PioUartVsHwUart` flashed: `PASS rounds=551 pass=551 fail=0 (timeout=0 mismatch=0 uartError=0)` after a restart from zero. (A first read, taken just after the jumpers were fitted, said `FAIL` with 889 timeouts: the counters are cumulative and the jumpers were off for the first rounds; the failures stopped rising when they were fitted. A restart with the jumpers on gives a clean count.) The FPGA is not involved in this test.

### T3: waveform comparison {#hwT3}

Probe GP0 (hardware UART TX), GP2 (PIO UART TX) and the FPGA's TX pad (pad 1, J5 pin 6) with a scope or logic analyser. Flash `PioUartCustom`, which sends `AU` on GP0 and GP2 together; for the FPGA, load `UartTx.pio` ([T1](#hwT1)) and send bytes while probing the FPGA's TX pad.

Check on all three: idle high; a low start bit; 8 data bits LSB first (`A` = `0x41` = `1000 0010` as seen on the wire after the start bit, `U` = `0x55` alternating); a high stop bit; **bit time 8.68 µs** (115200 baud) and frame time 86.8 µs. On the 27 MHz build the FPGA divider gave exactly 8.6806 µs per bit; on `ChipFpgaTop` (divider 26, 10 PIO cycles at 30 MHz) it is 8.667 µs per bit (0.16 % short); measured on 2026-12-19, see the result below. A logic analyser with sigrok or PulseView can decode the UART directly: choose UART, 115200, 8N1, LSB first, and compare the decoded bytes.

**Result (2026-11-26).** Measured with a Saleae Logic (8 channel) read with sigrok, 24 MS/s capture, UART decode of `A` then `U`, 8N1, LSB first:

| Transmitter | Bit time | `A` start to `U` start |
|---|---|---|
| Pico hardware UART | 8.681 µs | 86.81 µs |
| Pico PIO UART | 8.681 µs | 86.83 µs |
| FPGA PIO UART (TX pad, J5 pin 6; the 27 MHz build) | 8.684 µs | 86.82 µs |
| Ideal at 115200 baud | 8.681 µs | 86.81 µs |

All three agree within 0.04 %, about the resolution of a 24 MS/s capture, so differences smaller than roughly 0.05 % cannot be excluded. The Pico and FPGA traces were captured separately, not in one trace, and the bytes were decoded by a script sampling mid-bit rather than by the sigrok UART decoder.

**Result on `ChipFpgaTop` (2026-12-19), the FPGA's transmitter only.** `PioUart.py load tx` (divider 26, 10 PIO cycles a bit at the 30 MHz core) and `PioUart.py send 4155415541554155`, the TX pad (J5 pin 6, with the D+ resistor taken off) on one channel of the same Saleae Logic at 24 MS/s (`sigrok-cli --driver fx2lafw`, a free-running 4 s capture; the Dock's own JTAG debugger also shows up in a plain scan and is not the analyser). The bytes decoded by sampling mid-bit were `41 55 41 55 41 55 41 55`, each with a low start and a high stop bit, the line idle high before and after. From the first falling edge to the last edge (79 bit times) the burst is 684.75 µs, so **8.6677 µs per bit** and 86.68 µs from the start of `A` to the start of `U`: +0.012 % against the computed 8.6667 µs and −0.15 % against 115200 baud (the 0.16 % of using the whole divider 26), the 24 MS/s sample step (41.7 ns) averaged over the whole burst. The nine edges of each `U` frame were 8.6667 µs apart, two of them 8.6713 µs (one sample). The Pico's UARTs were measured in a second capture, below.

**The Pico's UARTs on 2026-12-19, at 115200** (`PioUartCustom` flashed; its PIO UART is the retimed `CustomPioUartTx`, 10 cycles a bit; the analyser on GP0, the hardware UART, and GP2, the PIO UART, with the Pico's ground; one free-running 2 s capture at 24 MS/s, both lines in the same trace). Each line decoded 399 bytes, 199 `A` then `U` pairs; the mean of the `A`-start to `U`-start spacing over those pairs gives the bit time:

| Transmitter | Bit time | `A` start to `U` start | Against ideal 115200 (8.6806 µs) |
|---|---|---|---|
| Pico hardware UART (GP0) | 8.6807 µs | 86.807 µs | +0.002 % |
| Pico PIO UART (GP2) | 8.6812 µs | 86.812 µs | +0.008 % |
| FPGA PIO UART on `ChipFpgaTop` (above) | 8.6677 µs | 86.68 µs | −0.148 % |

The three are separate captures for the FPGA and the Pico, as in 2026-11-26; the Pico's two are in one trace. The FPGA's 0.15 % is the whole divider 26, well inside what a UART receiver tolerates.

**At 3 Mbaud (2026-12-19)**, the rate of the chip's host link. The Pico: `BAUD_RATE` in `Pico/src/Board.rs` set to 3,000,000 for one build of `PioUartCustom` (the PIO divider is then exactly 5.0; the file was put back to 115200 and nothing of this is committed), loaded with `picotool`; one 2 s capture of GP0 and GP2 in the same trace. The FPGA: `PioUart.py load tx --clkDiv 1` (10 PIO cycles a bit at 30 MHz, exact) and `send 4155415541554155` three times in a 3 s capture. At 24 MS/s a bit is 8 samples, so a single frame is only good to about 1 %; the figures are means over many frames (200 pairs for each Pico line, 12 pairs and 210 bit times for the FPGA):

| Transmitter | Bit time | `A` start to `U` start | Against 3 Mbaud (333.33 ns) |
|---|---|---|---|
| Pico hardware UART (GP0) | 333.3 ns | 3.3333 µs, 80 samples in every frame | +0.00 % |
| Pico PIO UART (GP2) | 333.4 ns | 3.3338 µs (one frame 3.375 µs) | +0.01 % |
| FPGA PIO UART on `ChipFpgaTop` | 333.33 ns | 3.3333 µs, every pair | 0.000 % (3,000,004 baud) |

At this resolution all three agree. The PIO UART's 0.01 % is about 0.2 of a sample on the mean and cannot be told from the analyser's own resolution.

## SPI tests {#hwSpi}

### T4: SPI loopback through a program loaded over USB {#hwT4}

**Passed again on 2026-12-10** with the yosys-slang bitstream: every step of the table below, with `loopback` of 512 bytes repeated four times in mode 0; the error frames were sent by a script (a configuration byte changed in a load frame, a data frame while stopped, type 03, a data frame of 0 words). A loose jumper first made `loopback` read `ff` for most bytes: reseat it if that happens.

Shows that a `.pio` program loaded from the laptop runs on real pins and that SPI data goes out through MOSI and comes back through MISO, using only the USB serial port and one wire. The simulation of the same flow (`PioLoadTopTb`) passes, and the test **passed on the board on 2026-11-26** (bitstream from `make prog`, UART on `/dev/ttyUSB1`, J5 pin 5 wired to J5 pin 7):

| Step | Result |
|---|---|
| Load `SpiCpha0` | Acknowledged with status 0, program started |
| `loopback --bytes 256` and `--bytes 512 --seed 7` | PASS, every byte unchanged |
| Load `SpiCpha1` (mode 1), `loopback --bytes 256` | PASS |
| `xfer` of the bytes 00..07 and `a55a0ff0ff00` | Returned unchanged |
| MOSI moved to the unwired pin 3 (`--outBase 3 --pinsDirInit 0xA`) | FAIL as expected: `sent 44, got ff` (pull-up), so the test really depends on the pins |
| Corrupted load frame | Status 1 (bad checksum), engine stopped |
| Data frame while stopped / bad type / bad length | Status 5 / 2 / 3 |
| Reload `SpiCpha0`, `loopback --bytes 512` | PASS, recovered |

Steps 6 and 7 below were done from software (moving MOSI to an unwired pin and sending bad frames) instead of removing the wire. The SPI clock was 1.7 MHz (`--clkDiv 4`); it was not measured with a logic analyser.

<details class="detail" data-level="1"><summary>T4 procedure</summary><div class="detailBody">

1. `make`, then load the bitstream: `make prog` (SRAM; use `make flash` to keep it).
2. Wire **PMOD J5 pin 5 (MOSI) to J5 pin 7 (MISO)**. Leave the LCD unplugged.
3. Find the UART port ([setup](#hwSetup)), then load the SPI program ([PioLoad.py](HostTools.md#pioLoad)):

   ```
   python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha0.pio --port /dev/ttyUSB1 \
           --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
   ```

   Expect `loaded: the FPGA accepted the program and started it`, led2 lit.
4. Send data through the loop: `python3 Tools/PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256`. Expect `PASS: 256 byte(s) came back unchanged through SPI`.
5. Mode 1: load `SpiCpha1.pio` the same way and repeat step 4.
6. Take the wire off MISO: `loopback` should now FAIL (the pad is pulled up, so the bytes read back as `ff`), which shows the test really goes through the pins.
7. Error paths: `PioSpi.py xfer 00 --port ...` before loading anything reports `engine not running`; loading a corrupted frame lights led3.

</div></details>

SCK is about 1.9 MHz at `--clkDiv 4` (30 MHz / (4 × 4) = 1.875 MHz; it was 1.7 MHz on the 27 MHz build of the first results). A divider of 1 is not used: the [input synchroniser](Engine.md#inputSync) delays MISO by two clocks, so SPI reads one bit late.

### T6: FPGA SPI master against the Pico as an SPI slave {#hwT6}

**Passed on the board on 2026-11-29, and again on 2026-12-10** with the yosys-slang bitstream (the table below, every divider, the same bytes and seeds). The Pico runs `SpiSlaveCounter` (`Pico/src/bin/SpiSlaveCounter.rs`): its hardware SPI0 in slave mode, mode 1 (CPOL 0, CPHA 1). The FPGA ran `PioLoadTop` (now `ChipFpgaTop`) with `SpiCpha1.pio` ([SPI](PioPrograms.md#spi)). It is mode 1 only: the FPGA's SPI programs do not drive a chip select ([limits](Index.md#limits)) and the Pico's PL022 in mode 0 needs CSn to rise between words, so CSn stays asserted (GP17 has its internal pull-down on) and the stream is continuous, which mode 1 allows.

Without a chip select the slave finds byte boundaries only by counting clock edges, so a single stray edge (a program load, a pin test) shifts every later byte. The first board run showed exactly that (MISO read 3 bits out of step, MOSI 5). The firmware therefore resets SPI0 whenever SCK has been idle for 2 ms, which realigns it, and restarts its counter at 0x80; a burst must not pause longer than 2 ms between clock edges. The host sends the data in chunks of 8 with a gap between them.

The Pico returns a counter on MISO (00 80 81 82 ... in every burst) and counts every byte received on MOSI, keeping the last 16. Its USB serial log prints `SpiSlaveCounter: rx=<count> last=<16 bytes oldest first> tx=<next byte> pins=<levels> resync=<n>` five times a second.

Wiring (all 3.3 V; take off the I2C wires first; pads 1 and 2 of the [shared wires](#hwWiring) move to GP18 and GP19 for this test):

| Signal | FPGA | Pico |
|---|---|---|
| MOSI | pin L9 (J5 pin 5, pad 0) | GP16 (pin 21) |
| SCK | pin N8 (J5 pin 6, pad 1) | GP18 (pin 24) |
| MISO | pin N9 (J5 pin 7, pad 2) | GP19 (pin 25) |
| GND | GND | GND |
| CSn | not connected | GP17 (pin 22), left open |

<details class="detail" data-level="1"><summary>T6 procedure</summary><div class="detailBody">

1. FPGA: `make prog` (the bitstream from `make`).
2. Pico: `make -C Pico flash BIN=SpiSlaveCounter`; `/dev/ttyACM0` prints the line above.
3. Load the SPI program (mode 1, 1.9 MHz):

   ```
   python3 Tools/PioLoad.py Pico/src/PioPrograms/SpiCpha1.pio --port /dev/ttyUSB1 \
           --clkDiv 4 --inBase 2 --outBase 0 --outCount 1 --sideBase 1 \
           --inShift left --outShift left --autoPush 8 --autoPull 8 --pinsDirInit 0x3
   ```

4. `python3 Tools/SpiPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --bytes 64` ([SpiPicoCheck.py](HostTools.md#spiPicoCheck)) sends random bytes and checks both directions. Expected: `PASS: 64 byte(s) both ways ...`. MISO: each chunk of 8 bytes read is 00 80 81 ... 86. MOSI: the Pico's count rose by exactly 64 and its last 16 bytes equal the last 16 sent. Repeat with other `--bytes` and `--seed`, and with `--clkDiv 2` (about 3.75 MHz) and `--clkDiv 20`.
5. A mode 0 program (`SpiCpha0.pio`) is not expected to work with this slave.

</div></details>

**Results (2026-11-29).** `SpiPicoCheck.py` passed, both directions, in every case below (program `SpiCpha1.pio` at the given `--clkDiv`, which is the number of system clocks per PIO cycle, so SCK = 27 MHz / (4 × clkDiv) on that build, 30 MHz / (4 × clkDiv) now):

| clkDiv | SCK | Bytes (seed) | Result |
|---|---|---|---|
| 2 | about 3.4 MHz | 64 (5), 200 (6) | pass |
| 3 | 2.25 MHz | 64 (11) | pass |
| 4 | 1.7 MHz | 1 (1), 8 (2), 64, 100 (3), 256 (4) | pass |
| 8 | 0.84 MHz | 33 (9) | pass |
| 20 | 340 kHz | 64 (7), 100 (8) | pass |
| 1 | 6.75 MHz | 64 (11) | **fails as documented**: MISO reads one bit late (`80` comes back as `40`) |

* **The Pico's first byte of every burst is 00.** A PL022 slave with CSn held low never sees a frame start, so after each idle reset it shifts out its empty shift register first and the FIFO's counter follows: every 8-byte chunk reads `00 80 81 82 83 84 85 86`. The check expects exactly that. A chip select edge would avoid it (the chip-select item in the [limits](Index.md#limits)).
* **MOSI** was exact every time: the Pico's received count rose by the bytes sent and its last 16 bytes equalled the last 16 sent.
* **Divider 1** confirms the [input synchroniser](Engine.md#inputSync) limit: the always-on synchroniser puts MISO one bit late at that speed. Use 2 or more.
* **Earlier run, before the idle resync** (2026-11-28): MISO read 3 bits out of step and MOSI 5, which is what the resync and the per-chunk restart fixed.

## I2C and PS/2 tests {#hwOpenDrain}

### T5: FPGA I2C master against the Pico as an I2C slave {#hwT5}

**Passed on 2026-11-27, again on 2026-11-30 on the shared wires, and on 2026-12-10** with the yosys-slang bitstream (every check below at `--clkDiv` 42, 16 and 8.4, a fractional divider that the 30 MHz flow no longer uses: 42, 16 and 8 on 2026-12-19; after `probe 52` the next command printed `no answer (reload the program to recover)`) (FPGA bitstream in SRAM). The Pico runs `I2cSlaveRegisters` (`Pico/src/bin/I2cSlaveRegisters.rs`): an I2C device at 0x50 with a 256-byte register file, register `i` starting at `(7 i + 3) mod 256`. The FPGA runs `PioLoadTop` (now `ChipFpgaTop`) with the `I2c.pio` program ([I2C](PioPrograms.md#i2c)) and the laptop drives it with [PioI2c.py](HostTools.md#pioI2c).

Wiring (all 3.3 V). **Moved on 2026-11-30 to the [shared wires](#hwWiring)**, so the same wiring serves T5 to T10: the Pico's I2C1, on GP18 and GP19 until 2026-12-20 and on GP26 and GP27 since (the first test used I2C0 on GP4 and GP5). SDA and SCL have to be pins of the same I2C block on the RP2350, and GP16 and GP26 are not a pair; GP26 and GP27 are. The FPGA's I2C program wants SCL one pad above SDA, which pads 1 and 2 are:

| Pico | FPGA (PMOD J5) |
|---|---|
| GP26 (pin 31) I2C1 SDA | pin N8 (J5 pin 6, PIO pad 1) |
| GP27 (pin 32) I2C1 SCL | pin N9 (J5 pin 7, PIO pad 2) |
| GND | GND |

Both sides have weak internal pull-ups (about 50 kΩ each), so start at 20 kHz. For 100 kHz fit 4.7 kΩ pull-ups from each line to 3.3 V.

<details class="detail" data-level="1"><summary>T5 procedure</summary><div class="detailBody">

1. FPGA: `make`, then `make prog`.
2. Pico: `make -C Pico flash BIN=I2cSlaveRegisters`. Open `/dev/ttyACM0`; it prints `I2cSlaveRegisters: address 0x50, SDA GP26, SCL GP27` and a counter line every second.
3. Load the I2C program at about 22 kHz (`--clkDiv 42` = 30 MHz / 42 / 32 PIO cycles per bit; 20 kHz at 27 MHz) with SDA on pad 1 and SCL on pad 2:

   ```
   python3 Tools/PioI2c.py load --sdaPad 1 --clkDiv 42 --port /dev/ttyUSB1
   ```

   `PioI2c.py load` runs `PioLoad.py` with `loadArgs()` of `Tools/PioI2c.py`: the pins (SDA is the OUT, SET, IN and JMP pin, and the JMP pin reads the acknowledge, so it has to move with SDA), the open-drain pad inversion for the two pads, and the shift settings. With `--sdaPad 0` (the default) it is the simulation's setting.
4. Checks, each from the laptop:

   | Command | Expected |
   |---|---|
   | `PioI2c.py probe 50 --port /dev/ttyUSB1` | `50: ack` |
   | `PioI2c.py writeread 50 10 4 --port /dev/ttyUSB1` | `737a8188` (registers 0x10..0x13 as initialised) |
   | `PioI2c.py write 50 20AABBCC --port /dev/ttyUSB1`, then `writeread 50 20 3` | `aabbcc` |
   | `PioI2c.py roundtrip 50 --reg 20 --bytes 32 --port /dev/ttyUSB1` | `PASS: 32 byte(s) ... read back unchanged` |
   | The Pico's USB serial log | `writes` and `reads` counters rise, `errors 0` |
   | `PioI2c.py probe 52 --port /dev/ttyUSB1` | `52: no answer (reload the program to recover)`; SCL stays low; led2 stays on; any further command says the TX FIFO stayed full |
   | Load the program again (step 3), then `probe 50` | `50: ack`: the reload recovered the bus |

5. Repeat steps 3 and 4 with `--clkDiv 16` (about 59 kHz) and `--clkDiv 8` (about 117 kHz).

</div></details>

**Result on the shared wires (2026-11-30).** The first attempt, with the FPGA's JMP pin left on pad 0, read a NAK for every address (`probe 50: no answer`) because the ACK is read through the JMP pin; with `--jmpPin` on SDA everything below passed. At `--clkDiv 42`: `probe 50` ack, `writeread 50 10 4` returned `737a8188`, `write 50 20AABBCC` then `writeread 50 20 3` returned `aabbcc`, a 32-byte round trip passed. At `--clkDiv 16` and `--clkDiv 8.4`: `probe 50` ack, `writeread 50 10 4` and a 48-byte round trip passed with only the internal pull-ups. `probe 52` reported no answer and a reload recovered; the Pico's log showed `errors 0`.

**Result on the first wiring (I2C0 on GP4 and GP5, 2026-11-27).** At `--clkDiv 42` (20 kHz): `probe 50` ack; `writeread 50 10 4` returned `737a8188`; `write 50 20AABBCC` then `writeread 50 20 3` returned `aabbcc`; round trips of 32 bytes (register 0x20) and of 40 and 60 bytes (register 0x40, seeds 2 to 4) passed; `probe 52` reported no answer and left the engine halted; loading the program again recovered it (`probe 50` ack, round trips pass); the Pico log showed `errors 0`. At `--clkDiv 16` and `--clkDiv 8.4` `probe 50`, `writeread 50 10 4` and a 48-byte round trip passed with only the internal pull-ups. SCL and SDA were not measured with a logic analyser.

**Known limit of the Pico firmware.** A plain `read` (no write before it) does not continue exactly where the previous read stopped: the slave driver cannot tell how many bytes the master took out of its TX FIFO, so after `writeread 50 20 3` a `read 50 2` returned `a8af` (registers 0xF3, 0xF4) instead of the registers after 0x22. Use `writeread`, as the tests do.

What it shows beyond simulation: the open-drain pads with the inverted output enable on real pins, and clock stretching by silicon (the RP2350's I2C slave holds SCL low while it prepares each answer, which the program's `wait 1 pin, 1` has to ride out). If `probe 50` gets no answer, check SDA/SCL are not swapped and that both boards share ground; a logic analyser on the two lines shows the start condition, the address byte `A0` (write) or `A1` (read), and the ACK.

### T7: FPGA PS/2 host against the Pico as a PS/2 keyboard {#hwT7}

**Passed on the board on 2026-11-29, and again on 2026-12-10** with the yosys-slang bitstream (3 of 3 runs; three reloads on an idle bus left the Pico's byte and inhibit counters unchanged). The Pico runs `Ps2Device` (`Pico/src/bin/Ps2Device.rs`), a keyboard emulator bit-banged on two GPIOs, and the FPGA ran `PioLoadTop` (now `ChipFpgaTop`) with `Ps2.pio` ([PS/2](PioPrograms.md#ps2)). It needs the bitstream with the [pad release](TopLevel.md#pioPads): rebuild with `make`.

The clock is 12.5 kHz (40 µs low, 40 µs high). The Pico's report line, five times a second on `/dev/ttyACM0`: `Ps2Device: rx=<bytes received> last=<16 bytes oldest first> parityErrors=<n> sent=<n> inhibits=<n>`.

Wiring (all 3.3 V). These are pads 0 and 1 of the [shared wires](#hwWiring). After T6, move pad 1 back from GP18 to GP26:

| Signal | FPGA | Pico |
|---|---|---|
| CLK | pin L9 (J5 pin 5, pad 0) | GP16 (pin 21) |
| DATA | pin N8 (J5 pin 6, pad 1) | GP26 (pin 31) |
| GND | GND | GND |

Both sides have weak internal pull-ups, enough at 12.5 kHz. The emulator bit-bangs plain GPIOs, so it could use any pins; GP16 and GP26 are only chosen to avoid rewiring.

<details class="detail" data-level="1"><summary>T7 procedure</summary><div class="detailBody">

1. FPGA: `make prog`.
2. Pico: `make -C Pico flash BIN=Ps2Device`.
3. `python3 Tools/Ps2PicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load` loads `Ps2.pio` (the same as `python3 Tools/PioLoad.py Pico/src/PioPrograms/Ps2.pio --port /dev/ttyUSB1` followed by the arguments in `LOAD_ARGS` of `Tools/PioPs2.py`) and sends FF, ED, 02, EE, F2, F4, 55 (wrong parity), 10 and A7. Expected: `PASS: 9 command(s) sent, every reply correct, and the Pico saw exactly those bytes`. Each reply is checked (FA AA / FA / FA / EE / FA AB 83 / FA and eight scan codes / FE / FA / FA), with start, parity and stop bits, and the Pico's counters must show nine bytes received, the last 16 equal to those sent, one parity error, 25 bytes sent back and nine clock inhibits.
4. By hand ([PioPs2.py](HostTools.md#pioPs2)): `python3 Tools/PioPs2.py send F2 --port /dev/ttyUSB1 --expect 3` prints `faab83`; `send F4 --expect 9` prints `fa1cf01ce075e0f075`.
5. Loading a new program while the Pico is connected must not make the Pico count an extra clock inhibit (the pad release): the `inhibits` counter changes only when a byte is sent. (One exception: a *previous* program that was driving CLK low, such as the SPI program's idle MOSI, leaves the Pico waiting out one long inhibit that ends at the load. `Ps2PicoCheck.py --load` therefore loads first and takes its starting counters afterwards.)

</div></details>

**Results (2026-11-29).** The Pico was wired as in the table (GP16 and GP18, the SPI wires).

* `Ps2PicoCheck.py --load` passed on the first full run, and again five more times without `--load`: nine commands, every reply correct (including the eight scan codes of F4 and the FE resend for the byte with wrong parity), every frame with the right start, parity and stop bits, and the Pico's counters exactly as expected (nine bytes received, one parity error, 25 bytes sent, nine inhibits).
* 100 random bytes that are not commands were each sent and answered FA: no wrong reply, the Pico received exactly 100 bytes, no parity error, one inhibit per byte, and its last 16 bytes equalled the last 16 sent.
* Three reloads of the program on an idle bus added no inhibit and no byte on the Pico: the pad release works on the board.
* By hand: `PioPs2.py send F2 --expect 3` printed `faab83`.
* The first run, straight after the SPI test, showed 10 inhibits for 9 bytes sent. That was the stale CLK-low state of the SPI program (above), not the PS/2 program; the check now avoids it.

## Debug port tests {#hwDebug}

### T8: FPGA SWD master against a real debug port {#hwT8}

**Passed on the board on 2026-11-29 on two targets**, an Arduino Due and a Pico 2. The FPGA ran `PioLoadTop` (now `ChipFpgaTop`) with `Swd.pio` ([SWD](PioPrograms.md#swd)) and talks to a real debug port: the **Pico's SWD debug port** (the RP2350 on a Pico 2, or the RP2040) needs no firmware, the debug port is always there. It needs the bitstream with the [pad release](TopLevel.md#pioPads).

Wiring (all 3.3 V): the Pico's three debug pins, labelled SWCLK, GND and SWDIO (a 3-pin JST-SH footprint or three pads at the edge of the board, usually not populated; you may have to solder to them). On the Due, TCK goes to pad 0 and TMS to pad 1.

| Signal | FPGA | Pico |
|---|---|---|
| SWCLK | pin L9 (J5 pin 5, pad 0) | SWCLK debug pin |
| SWDIO | pin N8 (J5 pin 6, pad 1) | SWDIO debug pin |
| GND | GND | GND debug pin |

SWDIO needs a pull-up; the pad has its internal one and the Pico's debug port has its own, which is enough at 1.5 MHz.

<details class="detail" data-level="1"><summary>T8 procedure</summary><div class="detailBody">

1. FPGA: `make prog`.
2. `python3 Tools/SwdPicoCheck.py --port /dev/ttyUSB1 --load` loads `Swd.pio` and tries, in order, no TARGETSEL (the RP2350 is a single debug port) and the RP2040's core 0 TARGETSEL `01002927`, then, if nothing answered, the same after the dormant wake-up. Expected: `DPIDR` printed (an RP2040 gives `0bc12477`), CTRL/STAT `f0000000` after the power-up request, `PASS: the debug port answered ...`. `--clkDiv 64` loads a slower SWCLK (about 52 kHz) for poor wiring.
3. By hand ([PioSwd.py](HostTools.md#pioSwd)): `python3 Tools/PioSwd.py dpidr --port /dev/ttyUSB1 --targetsel 0x01002927`.

</div></details>

**Arduino Due (SAM3X8E, Cortex-M3).** `python3 Tools/SwdPicoCheck.py --port /dev/ttyUSB1` (no TARGETSEL, the Due's debug port is a plain single-drop SW-DP): `DPIDR 2ba01477` (version 1, part ba, revision 2, designer 23b = ARM), then after the ABORT write that clears the sticky errors and the power-up request in CTRL/STAT, `CTRL/STAT f0000000` (CDBGPWRUPACK and CSYSPWRUPACK set), and a second DPIDR read gives the same value. Three runs in a row passed.

**Pico 2 (RP2350), its debug pins wired by hand: `DPIDR 4c013477`** (version 3, part c0, revision 4, designer 23b = ARM), `CTRL/STAT f0000000` and `TARGETID 00040927`. The plan expected `00040927` as the DPIDR; it is the TARGETID (the ID the Raspberry Pi OpenOCD configuration expects), and the DPIDR is `4c013477`. What it needed, found by trying the combinations:

* **The dormant wake-up first.** The RP2350's debug port starts in the dormant state and ignores everything until it sees the selection alert and the SWD activation code (`dormantToSwd()`); the attempt without it got no answer. After the wake-up no TARGETSEL is needed: by default the RP2350 is a single debug port (the OpenOCD configuration makes multidrop an option).
* **A slow SWCLK on these wires.** With the debug pins reached by hand-held leads the port answered at about 47 kHz and below (`--clkDiv 64`: 47 kHz, 96: 31 kHz, 128: 23 kHz, three repeats, 256: 12 kHz) and not at 94 kHz and above (clkDiv 32, 16, 8, 4, 2). The Due, on ordinary jumper wires, worked at 1.5 MHz, so the limit is the contact and wiring (a poor contact and the wire capacitance form an RC lowpass) and not the chip; soldered wires should allow the faster clock. `SwdPicoCheck.py --load --clkDiv 128` loads that slower clock.

<details class="detail" data-level="1"><summary>What was wrong at first, and how it was found</summary><div class="detailBody">

The first board runs got no answer (acknowledge `111`: SWDIO stayed high) from a Pico 2 or from the Due, at 1.5 MHz and at about 47 kHz. The checks that narrowed it down: with pad 1 tied to GND every acknowledge read `000` (the FPGA releases SWDIO and reads it); and a logic analyser (a Saleae Logic captured with `sigrok-cli -d fx2lafw --config samplerate=12m --time 4s -O vcd`, decoded by `SwdCapture.py --vcd`, which finds SWCLK and SWDIO on its own) at the target's end of the wires showed a 1.50 MHz SWCLK and SWDIO changing exactly on the falling clock edge (about 250 ns before the rising edge where the target samples) with every field right, except the order: **the first line reset was followed by 8 idle zeros before the select sequence `E79E`**.

The ones and `E79E` must follow each other directly: a Cortex-M debug port (an SWJ-DP) starts in JTAG mode and reads SWDIO as TMS, the ones put its TAP in Test-Logic-Reset and the pattern has to arrive from there; idle zeros in between move the TAP to Run-Test/Idle and the switch to SWD never happens. `jtagToSwd()` now sends ones, `E79E`, ones, idle, and a unit test pins the order.

Two other fixes came from the first successful runs: a damaged frame on the USB serial link (status 1 bad checksum, 4 timeout, 6 FIFO full) is now resent, safe because the FPGA acts on a data frame only when its checksum is good; and the check writes `0x1E` to ABORT before the power-up request, since a debug port that has seen garbage answers FAULT until its sticky errors are cleared.

</div></details>

If a target does not answer, in the order to look at things: no answer at all (check the wiring, continuity with a multimeter, and that the Pico is powered; try a lower SWCLK with a larger `--clkDiv`), an answer only after the dormant wake-up (the RP2350 may start dormant), a DPIDR whose parity or fields are wrong (a sampling timing problem; the first thing to adjust is the `[3]` delay in `Swd.pio`).

### T9: FPGA JTAG master against an Arduino Due, or the Pico as a JTAG device {#hwT9}

Two targets, same FPGA program (`Jtag.pio`, [JTAG](PioPrograms.md#jtag)): **an Arduino Due's debug port** (no firmware; a real ARM JTAG-DP) or **the Pico running a TAP emulator**. Both passed on the board on 2026-11-30; the Pico TAP again on 2026-12-10 with the yosys-slang bitstream (6 of 6, at the default TCK and at `--clkDiv 2`). Both need the bitstream with the [pad release](TopLevel.md#pioPads).

#### Variant A: Arduino Due (SAM3X8E, Cortex-M3)

The SAM3X8E's debug port is an ARM SWJ-DP, which starts in JTAG mode, so the Due's debug header carries JTAG. The wires, on the Due's 10-pin Cortex debug header (1.27 mm pitch, usually unpopulated; the pin numbers are the standard Cortex Debug connector's, so check them against your board's silkscreen or schematic before connecting):

| Signal | FPGA | Due header |
|---|---|---|
| TCK | pin L9 (J5 pin 5, pad 0) | pin 4 (SWCLK/TCK) |
| TDI | pin N8 (J5 pin 6, pad 1) | pin 8 (TDI) |
| TMS | pin N9 (J5 pin 7, pad 2) | pin 2 (SWDIO/TMS) |
| TDO | pin N7 (J5 pin 8, pad 3) | pin 6 (SWO/TDO) |
| GND | GND | pin 3 or 5 |

This moves SWDIO from pad 1 (T8's wiring) to pad 2: TDI is the new signal on pad 1. Unlike the Pico emulator the Due answers within nanoseconds, so TCK can be fast: `--load` uses a divider of 8 (0.42 MHz; on jumper wires the IDCODE read correctly from 128 down to 8 and failed at 4); `--clkDiv 64` is about 52 kHz for poor wiring.

<details class="detail" data-level="1"><summary>T9 variant A procedure</summary><div class="detailBody">

1. FPGA: `make prog`.
2. `python3 Tools/JtagDueCheck.py --port /dev/ttyUSB1 --load` loads `Jtag.pio` and runs: the SWD-to-JTAG sequence (an earlier T8 run leaves the debug port in SWD mode), the IDCODE (bit 0 set, designer ARM `23b`; the SAM3 datasheets list `4ba00477`), Capture-IR (`0001`), BYPASS (`a5` returns `4a`: one TAP in the chain), the IDCODE again without a reset, then the debug port itself: ABORT to clear errors, the power-up request written into CTRL/STAT through DPACC, CTRL/STAT read back as `f0000000` (CDBGPWRUPACK and CSYSPWRUPACK), and a SELECT write and read-back. Every DPACC acknowledge must be OK (WAIT is retried). Expected: `PASS: the debug port answered with IDCODE ...`.
3. By hand: `python3 Tools/PioJtag.py swd-to-jtag --port /dev/ttyUSB1` then `PioJtag.py idcode --port /dev/ttyUSB1`.

If it fails: all scans `ffffffff` or `00000000` (TDO not connected or wrong pin: the pad's pull-up reads 1; check the header's pin 6 and that the Due is powered), an IDCODE that is right only after a second run (the port was in SWD mode: the SWD-to-JTAG sequence is sent every run, so look at TMS and TCK on a logic analyser), IDCODE right but DPACC acknowledges `110` (a fault: the first transfer after power-up; run again) or bad bits (lower the clock with `--clkDiv`).

</div></details>

**Result (2026-11-30): variant A passed on an Arduino Due.** `python3 Tools/JtagDueCheck.py --port /dev/ttyUSB1 --load`: `IDCODE 4ba00477` (version 4, part ba00, designer 23b = ARM), Capture-IR `0001`, BYPASS `a5` → `4a`, `CTRL/STAT f0000000` after the power-up request through DPACC, SELECT `00000010` read back, and `PASS`. What the first runs showed:

* A one-jumper loopback (TDI pad 1 to TDO pad 3) returned all four test patterns exactly (`a5a5a5a5`, `12345678`, `0`, `ffffffff`): the pads, the program and the sampling are right. `PioJtag.py dr <value> 32` is the quick way to run it.
* **The first run, at divider 4 (0.84 MHz), read `ffffffff`** from the Due: too fast on these jumper wires. The IDCODE was right from divider 128 down to 8 and failed at 4, so the default is now 8 (0.375 MHz). Soldered wires may allow faster.
* In two slow-clock runs (divider 128, then the by-hand scans after it) BYPASS returned `fe` and a 32-bit zero scan `fffffffe` (a captured 0, then ones, as if TDI were not arriving), and a DPACC write got acknowledge `110`; with divider 8 the same wiring passed everything. The cause of those slow-clock results is not known.

#### Variant B: the Pico as a JTAG device (`JtagTapPio`)

The Pico emulates a TAP. There is no JTAG target on the Pico itself (the RP2040 and RP2350 debug ports are SWD only), hence the emulator. A PIO state machine (`Pico/src/PioPrograms/JtagTap.pio`) puts TDO on the pin at every falling edge of TCK and samples TDI and TMS at every rising edge, and core 1 runs the TAP (`Pico/src/JtagTapCore.rs`) in a tight loop; core 0 only prints the report. It also passes host-side unit tests of the TAP core, and the PIO program runs against the real master in simulation (`PioJtagTapPioTb`, see [the link tests](Testing.md#linkTests)).

The TAP is the one of `Fpga/Sim/JtagTapModel.h`: IR 1 IDCODE `1BA00477` (selected by reset), IR 2 a 32-bit scratch register, any other IR a 1-bit BYPASS, Capture-IR loads `0001`. The Pico's report, five times a second on `/dev/ttyACM0`, is two lines: `JtagTapPio: step cycles max=<n> avg=<n> over <n> clocks` (core 1's own measurement of its step, from the cycle counter) and `JtagTap: clocks=<n> resets=<n> irScans=<n> drScans=<n> irBits=<n> drBits=<n> lastIr=<hex> user=<hex> lastUserWrite=<hex>`.

Wiring (all 3.3 V). The first three are the [shared wires](#hwWiring) (TDI is on the same wire as T7's DATA); TDO is pad 3:

| Signal | FPGA | Pico |
|---|---|---|
| TCK | pin L9 (J5 pin 5, pad 0) | GP16 (pin 21) |
| TDI | pin N8 (J5 pin 6, pad 1) | GP26 (pin 31) |
| TMS | pin N9 (J5 pin 7, pad 2) | GP27 (pin 32) |
| TDO | pin N7 (J5 pin 8, pad 3) | GP20 (pin 26) |
| GND | GND | GND |

<details class="detail" data-level="1"><summary>T9 variant B procedure</summary><div class="detailBody">

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=JtagTapPio`.
2. `python3 Tools/JtagPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load` loads `Jtag.pio` with a divider of 8 (TCK 0.42 MHz, the setting the Due passed with; the same as `python3 Tools/PioLoad.py Pico/src/PioPrograms/Jtag.pio --port /dev/ttyUSB1` with the arguments in `LOAD_ARGS` of `Tools/PioJtag.py`) and runs the simulation script: reset and IDCODE (`1ba00477`), an instruction scan of 2 that returns `1`, USER writes of `cafef00d` and `12345678` that return the register's old value and `cafef00d`, BYPASS with `a5` returning `4a`, a second reset and IDCODE again. Expected: `PASS: 7 scan(s) returned the right bits, and the Pico counted exactly those clocks, scans and register values`, with the Pico's counters changing by 196 clocks, 2 instruction scans (8 bits), 5 data scans (136 bits) and one or two entries into Test-Logic-Reset, ending with `lastIr=f` and `user=12345678`. `--clkDiv <d>` loads another divider.
3. By hand: `python3 Tools/PioJtag.py idcode --port /dev/ttyUSB1` prints `IDCODE 1ba00477`.

If it fails, in the order to look at things: all scans read `ffffffff` (TDO not connected, or the Pico not running; the pad's pull-up reads 1), scans shifted by a bit or wrong in a few bits (TCK too fast for the step time: raise `--clkDiv`, or look at TCK and TDO on a logic analyser), counters that are too high by a few clocks (noise on TCK: check the ground wire).

</div></details>

The CPU has the high phase of TCK to answer (1.2 µs at divider 8, 0.3 µs at divider 2).

**Results (2026-11-30, a Pico 2 at 150 MHz, the FPGA at 27 MHz, jumper wires).** Each divider: `JtagPicoCheck.py --load --clkDiv <d>` and then runs without reloading, every result counted.

| Master divider | TCK | Runs passed |
|---|---|---|
| 8 | 375 kHz | 30 of 30 |
| 6 | 500 kHz | 30 of 30 |
| 4 | 750 kHz | 30 of 30 |
| 3 | 1.0 MHz | 30 of 30 |
| 2 | 1.5 MHz | 30 of 30 |
| 1 | 3.0 MHz | 0 of 20 |

* The step time is 46 cycles at most (0.31 µs), 39 on average, over 22,882 clocks. At divider 2 the high phase is 0.37 µs (5 of the 9 cycles of a clock), a little more than the step, and it still passed 30 of 30: the master samples TDO late in the low phase (4 of its cycles after the falling edge, minus 2 for its input synchroniser), which gives the Pico about twice the high phase. The simulation (`PioJtagTapPioTb`) had the same shape: scans correct up to 1.6 high phases of latency.
* **Divider 4 is the speed to use if you want margin** (high phase 0.74 µs, more than twice the step time); 2 works but with no spare. Divider 1 fails: the step is longer than the whole clock.
* **Why the loop runs from RAM.** The first version of this firmware ran the loop from flash (XIP) and published nine counters on every clock. Its steps took about 1 µs or more and it failed the same way at every divider below 8: the first shift bit wrong and one clock missing (10 of 10 at divider 8, 6 of 10 at 6, 0 of 10 at 4, 3 and 2). Running from RAM with direct FIFO register access, and publishing only when the bus is idle, fixed it. A bit-banged version that waits on the TCK pin from software was also written and never run on the board; it needed a TCK of about 6 kHz, and it was removed.
* The check script itself had two faults that the first runs showed, both fixed: it assumed the Pico's USER register started at 0 (the Pico keeps it between runs, so the second run failed), and it could compare against a stale report line (the serial buffer fills with lines while a scan runs: counters that went *down* between before and after).

### T10: FPGA SWD master against the Pico as an SWD debug port {#hwT10}

**Passed on the board on 2026-11-30**, up to SWCLK 1.5 MHz, **and again on 2026-12-10** with the yosys-slang bitstream (7 of 7, one at `--clkDiv 2`); it also passes in simulation against the real master (`PioSwdTargetPioTb`) and in host-side unit tests of the target logic. The Pico runs `SwdTargetPio` (`Pico/src/bin/SwdTargetPio.rs`), an SWD debug-port emulator, and the FPGA ran `PioLoadTop` (now `ChipFpgaTop`) with `Swd.pio`; it needs the bitstream with the [pad release](TopLevel.md#pioPads). Unlike T8 (the Pico's own debug port, which nothing can make answer WAIT or fault on demand) the emulator is a known, repeatable target: a PIO state machine (`Pico/src/PioPrograms/SwdTarget.pio`) samples SWDIO at every rising edge of SWCLK and drives or releases it with the answer the CPU gives it, and core 1 runs the debug port (`Pico/src/SwdTargetCore.rs`, a port of `Fpga/Sim/SwdTargetModel.h`) in a tight loop from RAM, so the acknowledge and the data are decided there and can depend on the request. Core 0 only prints the report.

The debug port: multidrop (a TARGETSEL write with `01002927` selects it, as for the RP2040's core 0), DPIDR `0BC12477`, ABORT, CTRL/STAT (the power-up request bits are echoed as acknowledge bits), SELECT and RDBUFF, even data parity, and a WAIT in answer to the first request after each selection, then OK, so every run exercises the master's WAIT handling. The Pico's report, five times a second on `/dev/ttyACM0`, is two lines: `SwdTargetPio: step cycles max=<n> avg=<n> over <n> clocks` and `SwdTarget: clocks=<n> resets=<n> badRequests=<n> tsels=<n> selected=<0|1> requests=<n> waits=<n> oks=<n> dataParityErrors=<n> ctrlStat=<hex> select=<hex> lastWriteData=<hex>`.

Wiring (all 3.3 V): the same two wires as the T8 wiring and as TCK and TDI of T9, so nothing has to move (GP27 and GP20 are not used):

| Signal | FPGA | Pico |
|---|---|---|
| SWCLK | pin L9 (J5 pin 5, pad 0) | GP16 (pin 21) |
| SWDIO | pin N8 (J5 pin 6, pad 1) | GP26 (pin 31) |
| GND | GND | GND |

<details class="detail" data-level="1"><summary>T10 procedure</summary><div class="detailBody">

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=SwdTargetPio`.
2. `python3 Tools/SwdTargetCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0 --load` loads `Swd.pio` with a divider of 4 (SWCLK 0.83 MHz) and runs the script of the simulation testbench: line reset, JTAG-to-SWD, line reset, TARGETSEL, a DPIDR read that gets WAIT and then OK (`0bc12477`), a CTRL/STAT write of `50000000` that reads back `f0000000`, a SELECT write. Expected: `PASS: 14 word(s) came back right, and the Pico counted exactly those clocks, requests and register values`, with the Pico's counters changing by the script's clocks, 2 line resets, 1 or 2 bad requests (the select sequence looks like one; on a second run the first 1 of the line reset does too), 1 TARGETSEL, 6 requests, 1 WAIT, 4 OK and no data parity errors, ending with `selected=1`, `ctrlStat=50000000` and `select=00000010`. `--clkDiv <d>` loads another divider.
3. `python3 Tools/SwdPicoCheck.py --port /dev/ttyUSB1 --load` (the T8 script, written for real debug ports) should also pass: it finds the target with the TARGETSEL `01002927` it tries, and checks the DPIDR fields and parity, the power-up acknowledges and a stable second read.
4. By hand: `python3 Tools/PioSwd.py dpidr --port /dev/ttyUSB1 --targetsel 0x01002927` prints `DPIDR 0bc12477`.

</div></details>

The CPU has most of a clock period, from the sample to its answer, before the master looks (the master samples at the end of the low phase). In simulation the stand-in for core 1 could take up to 0.8 µs at divider 4 before a word went wrong.

**Results (2026-11-30, a Pico 2 at 150 MHz, the FPGA at 27 MHz, the T9 jumper wires).** Each divider: `SwdTargetCheck.py --load --clkDiv <d>` and then runs without reloading, every result counted.

| Master divider | SWCLK | Runs passed |
|---|---|---|
| 8, 6, 4 | 375 to 750 kHz | 30 of 30 each (100 of 100 more at divider 4) |
| 3 | 1.0 MHz | 20 of 20 (30 of 30 earlier) |
| 2 | 1.5 MHz | 100 of 100 |
| 1 | 3.0 MHz | 0 of 10 |

* **The per-clock budget is the whole story.** The target does one step per SWCLK edge, and everything has to fit in one SWCLK period: 100 CPU cycles (0.67 µs) at divider 2. The loop was brought down to that in three steps, each measured on the board:
  1. The first version ran the loop from flash and published nine counters on every clock: steps of about 1 µs, failing from divider 6 down.
  2. Running from RAM, with direct FIFO register access and counters published only when the bus is idle, gave a fast step (41 cycles on average) and passed down to divider 3. Divider 2 failed.
  3. `step` was split from `settle`: the step only moves a counter, shifts a bit in or picks a bit out, and the answer is pushed before `settle` does the heavy work (request decode, register fetch, write finish, counters) in the gap before the next edge. A request table in RAM replaces the decode branches (decode settle 103 → 73 cycles). Measured with the cycle counter: step 36 cycles on average and 54 at most; settle at most 73 (decode), 38 (fetch), 29 (parity), 48 (finish), 35 (count).
* **The measurement itself broke it.** With the cycle counter on, every loop iteration read it three times and updated a max, a sum and a per-kind array: about 25 more cycles per clock, a quarter of the 100-cycle budget. At divider 2 the Pico then missed SWCLK edges (431 of 443 clocks counted, found by sending the script's stages one at a time: continuous clocking was counted exactly, the TARGETSEL write lost 9 of its 32 data edges) and the target was never selected. `MEASURE` in `SwdTargetPio.rs` is now off; turn it on to get the step times above.
* **The turnaround bit.** The first sweeps at divider 2 failed in two words only, the `READ(2)` tails after the data, which read `00000000` instead of `80000000`. That is the turnaround clock, read after the target has released a line a parity bit of 0 left low: the weak pull-ups raise it over microseconds, and the master samples it 0.2 µs after the release. A real host ignores that bit; the simulation's ideal pull-up hid it. The check now ignores bit 31 of those two words (the parity bit and every other word stay exact) and all of the above passes.
* `SwdPicoCheck.py --load` (the T8 script for real debug ports, default divider 2) passes against the emulator: it finds the target with the TARGETSEL `01002927` it tries, reads DPIDR `0bc12477` (version 2, designer ARM), gets `CTRL/STAT f0000000` and the same DPIDR twice. It prints `TARGETID f0000000`, which is the CTRL/STAT value again: the emulator has no DP banks, so the bank select to read TARGETID has no effect.
* The check scripts were hardened by these runs: the Pico's report is now read until two consecutive lines are identical (the Pico publishes its counters when the bus has been idle, so that means nothing is running); before that, a few runs in the sweeps compared against a stale line and reported impossible counts (304 OK answers in one run). The same reader is used by `JtagPicoCheck.py`.
* **What limits it now:** 3 MHz fails (the whole period is 50 cycles, about the length of one step). The way past that is not a faster loop but fewer events per transaction: a PIO program that frames the request and shifts the ACK and the data itself, with the CPU involved once per packet. It does not fit one PIO block with the line-reset detection (about 45 instructions against 32), so it would need a second state machine in another block; it was not built.

## USB and CRC tests {#hwUsb}

### T11: FPGA USB low-speed host against the Pico as a low-speed device {#hwT11}

**Passed on the board on 2026-11-30, and again on 2026-12-10** with the yosys-slang bitstream. The FPGA ran `PioLoadTop` (now `ChipFpgaTop`) with `UsbHost.pio` ([USB](PioPrograms.md#usb)); the Pico runs `UsbDevicePio` (`Pico/src/bin/UsbDevicePio.rs`), a vendor-specific low-speed device with an 8-byte control endpoint and an interrupt IN endpoint 1 that returns an 8-byte report (counter, its complement, `55 AA`, zeros). The Pico's USB controller is full speed only, so the device is two PIO state machines and a core-1 loop, at 1.5 Mbps. It also passes in simulation (`PioUsbTb`: the FPGA's host program against a C++ device, every RX word equal to the Python model's prediction), and the Pico's device logic agrees with the same model word for word in host-side tests. The FPGA's USB programs run 20 PIO cycles a bit at divider 1 on the 30 MHz core, exactly 1.5 Mbit/s, since 2026-12-19 (18 cycles at 27 MHz before; the results of 2026-11-30 to 2026-12-10 are from that build).

Wiring (all 3.3 V): the same two wires as the I2C test, and **one resistor**:

| Signal | FPGA | Pico | Resistor |
|---|---|---|---|
| D+ | pin N8 (J5 pin 6, pad 1) | GP26 (pin 31) | **10 kΩ from D+ to GND** (anything from 4.7 kΩ to about 22 kΩ; at either end; 5.6 kΩ, bands green, purple, red, passed on 2026-12-19) |
| D- | pin N9 (J5 pin 7, pad 2) | GP27 (pin 32) | none |
| GND | GND | GND | |

<div class="why"><b class="whyTitle">Why the resistor</b>

The idle state of a low-speed bus is J: D+ low and D- high. D- idles high from the weak pull-ups the two boards already have (the FPGA pad's, and the one the Pico enables). D+ is the problem: the FPGA pad has a weak pull-up and the Pico a weak pull-down on the same wire, and the pull-up wins, so with no resistor D+ idles high, which the Pico's receiver reads as an endless series of packet starts: **without the resistor its `bad` counter climbed by about 11,700 a second** (one false window every 85 µs) and nothing could be received. With 10 kΩ to ground the FPGA reads a clean J (40 of 40 samples D+ low, D- high) and so does the Pico (`pins dp=0 dm=1`), and `bad` stays at 0. A real USB bus has 15 kΩ pull-downs on both lines at the host and a 1.5 kΩ pull-up on D- at the device; this test does not need them (the host does not detect attach, and the D- pull-downs would fight the weak pull-ups), but a real device or host on these pins would.

</div>

<details class="detail" data-level="1"><summary>T11 procedure</summary><div class="detailBody">

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=UsbDevicePio`; `/dev/ttyACM0` prints `UsbDevicePio: packets=...`.
2. `python3 Tools/UsbPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0` loads `UsbHost.pio` and enumerates the device: a bus reset, GET_DESCRIPTOR (8 bytes at address 0), SET_ADDRESS 5, the device descriptor (18 bytes) and the configuration descriptor (25 bytes), SET_CONFIGURATION 1, and 4 polls of endpoint 1. It checks the descriptors, that the reports count up by one, and that the Pico's own counters moved by exactly what the host did: one reset, 6 SETUP requests, the 4 reports acknowledged, no packet it could not decode, and as many packets as the Python model counts for the run (plus what the host's retries sent, if any: the host repeats a transaction that gets no answer, up to 3 attempts as a USB host does, and says so). Expected: `PASS: enumerated the Pico (address 5, configuration 1), 4 reports polled, and its counters moved as the host's did`.
3. By hand: `python3 Tools/PioUsb.py load --port /dev/ttyUSB1`, then `python3 Tools/PioUsb.py enumerate --port /dev/ttyUSB1` prints the descriptors and the reports.

If the check fails, in the order to look at things: `bad` counting up fast on an idle bus (D+ has no pull-down: add the resistor), no answer at all (D+ and D- swapped, the Pico not running, the FPGA program not `UsbHost.pio`), an answer that decodes with errors (a loose or long wire: the receiver samples in the middle of a 667 ns bit).

</div></details>

**Results (2026-11-30).** `UsbPicoCheck.py` passed 43 of 43 runs after the fixes below, none needing a retry; the Pico's counters over the soak: 2290 packets, `bad=0`, 44 resets, 265 SETUP requests, 176 reports, 951 of its own replies heard on its own receiver and ignored. What the first runs showed:

* **The answer was too late for the first packet.** The Pico decodes and replies from flash, and the first run of that code misses the cache on every line: the first reply took 112 µs, past the 100 µs the host then waited, so the first SETUP got no answer and the retry succeeded. Fixes: the Pico runs the whole exchange once at start-up to warm the cache, the host waits 250 µs (a real host waits about 24 µs; this device is slower than a real one), and the host retries like a real one. A normal reply takes 42 to 57 µs from the receiver's word that holds the EOP to the answer being in the transmitter's FIFO (`reply us` in the report line); the answer starts about 9 µs later.
* **The Pico heard its own replies** as host packets (its receiver re-arms and decodes the K of its own SYNC), which showed in the packet count and could have confused the device state. Windows that start while its own answer is on the bus are now ignored (`own` in the report line).
* The check's exact packet counts are the Python model's, plus what the retries sent.

**Update (BRAM FIFOs, 2026-11-30).** At first the host sent a token and its data packet milliseconds apart, and the device's receive window held one packet, so a host that sent a token and its data back to back would have lost the second packet. The engine's FIFOs then became 512 words of block RAM and data frames up to 64 words, so the host now sends a SETUP or OUT token and its data packet back to back in one primitive (8 idle symbols apart), as a real host does. That needed a wider command word in `UsbHost.pio` (4 bits of words to send, 4 to receive, a 24-bit time-out) and a longer receive window in `UsbDevicePio` (16 words, every packet in it handled). With both loaded `UsbPicoCheck.py` passes; with the old Pico firmware the back-to-back SETUP got no answer (its window ended after the token's first packet). Other limits of the host are in [the USB program](PioPrograms.md#usb).

### T12: the USB host on the FPGA's two engines {#hwT12}

**Passed on the board on 2026-12-01, and again on 2026-12-10** with the yosys-slang bitstream (3 of 3). The same wiring, resistor, Pico binary (`UsbDevicePio`) and bitstream (`make prog`) as [T11](#hwT11); what differs is the host. `Tools/UsbTwoPicoCheck.py` loads `UsbHostRx.pio` on engine 1 and `UsbHostNrzi.pio` on engine 0 ([NRZI transmitter](PioPrograms.md#usbNrzi), [two engines](PioPrograms.md#usbTwoEngines)): the NRZI coding, the bit stuffing, the EOP and the bus reset are in the transmitter, the receiver is woken by the transmitter through IRQ flag 0, which the two engines share ([PioLoadCore](TopLevel.md#pioLoadCore)), and the laptop decodes the raw symbols the receiver returns. It then runs the same enumeration as T11 (`UsbHost.enumerate`: reset, GET_DESCRIPTOR, SET_ADDRESS 5, both descriptors, SET_CONFIGURATION 1, 4 polls) and the same checks: the descriptors, the reports counting up by one, and the Pico's own counters (one reset, six SETUP requests, the reports acknowledged, no packet it could not decode, the packet count of the Python model).

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=UsbDevicePio`; `/dev/ttyACM0` prints `UsbDevicePio: packets=...` and an idle bus reads `pins dp=0 dm=1`.
2. `python3 Tools/UsbTwoPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0`. Expected: `PASS: enumerated the Pico on two engines (address 5, configuration 1), 4 reports polled, and its counters moved as the host's did`.
3. By hand: `python3 Tools/PioUsbNrzi.py load --port /dev/ttyUSB1`, then `python3 Tools/PioUsbNrzi.py run --port /dev/ttyUSB1`.

**Results (2026-12-01).** 42 of 42 runs passed (the first two by hand, then 40 in a row), none needing a retry. The Pico's counters over the 42 runs: 2184 packets, `bad=0`, 42 resets, 252 SETUP requests (6 a run), 168 reports (4 a run), address 5, configuration 1, 240 of its own replies heard on its own receiver and ignored; its slowest reply took 112 µs from the receiver's word with the EOP to the answer in the transmitter's FIFO (`reply us max`), the last 46 µs. Each run takes about 4.5 s, most of it the bus reset and the device's recovery time that the host waits for (22 ms) and the serial link.

* **The receiver's time-out matters.** The first version of `UsbHostRx.pio` waited about 78 µs for the start of the answer. The Pico answers 51 to 66 µs after the EOP in a normal run and the slowest reply above started about 9 µs after those 112 µs, so the window was raised to about 313 µs before the first run on the board (128 rounds of 32 polls of 2 cycles, the count made from the OSR because a `set` only reaches 31). A real low-speed device answers within about 6 µs, so a window this long only costs time on a device that does not answer.
* The receiver's window of 8 words is fixed, so an ACK returns 8 words too; the host decodes the first packet and ignores the rest.
* Not tested here: a real low-speed device (the Pico's device is slower than a real one), and a time-out other than the fixed one.

### T13: the USB host in one engine (42 words, relative jumps) {#hwT13}

**Passed on the board on 2026-12-10** with the yosys-slang bitstream (4 of 4), and **on 2026-12-03** with the bitstream of the merge of `instructionWidening` into `crcXor` (64-word program memory, relative jumps, two engines with shared IRQ flags, the CRC unit; LUT4 70 %, 47.1 MHz). The same wiring, resistor and Pico binary (`UsbDevicePio`) as T11 and T12. This is the board test of the [wider program memory and relative jumps](Engine.md#relativeJumps) (config byte 2, bit 5): `UsbHostNrziRx.pio` ([one engine](PioPrograms.md#usbOneEngine)) is 42 words, so it does not load without them.

`UsbHostNrziRx.pio` has no bus reset and the Pico must start from its reset state, so `Tools/UsbOnePicoCheck.py` first resets the bus with the two-engine transmitter (`UsbHostNrzi.pio`, 12 ms of SE0), then loads `UsbHostNrziRx.pio` on engine 0 and runs the same enumeration and the same checks as T12 (descriptors, reports counting up, the Pico's own counters: one reset, six SETUP requests, the polls acknowledged, no packet it could not decode).

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=UsbDevicePio`.
2. `python3 Tools/UsbOnePicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0`. Expected: `PASS: enumerated the Pico with the host in one engine (42 words, relative jumps): address 5, configuration 1, 4 reports polled, and its counters moved as the host's did`.

**Results (2026-12-03).** 11 of 11 runs passed. On the same bitstream T11 (`UsbHost.pio`) passed 8 of 8 and T12 8 of 8 in an alternating run, and the CRC and XOR check ([T15](#hwT15), `CrcHwCheck.py`, `crcHwTest`) 252 of 252.

* **A serial-port problem, not a protocol one.** One batch of T11 runs gave `Input/output error` on `/dev/ttyUSB1`, `bad checksum` and `no acknowledgement` (1 pass in 10, then 0 in 10); after `usbreset 0403:6010` the same tests passed. Cause not found: a stuck FT2232 channel after many quick opens and closes is the guess. It happened again four times on 2026-12-10, on two cables: the kernel logged `ftdi_sio ... -71` or `-32`, `/dev/ttyUSB1` gave `Input/output error`, and `openFPGALoader` failed with `usb bulk read failed`; unplugging the Dock for about 10 s recovered it each time. Writing the flash (`make loadTopFlash`, a target since removed; the longest transfer) stopped partway both times it was tried that day (at 6 MHz and at `--freq 1M`); loads into SRAM all worked.

### T14: the CRC16 of every data packet computed by the engine {#hwT14}

**Passed on the board on 2026-12-10** with the yosys-slang bitstream (4 of 4), and **on 2026-12-03** (11 of 11 runs) with the bitstream of the merge (64-word memory, relative jumps, the CRC unit). The same wiring, resistor and Pico binary (`UsbDevicePio`) as T11 to T13. This is the first test in which a protocol program uses the CRC unit: `UsbHostNrziCrc.pio` ([USB CRC](PioPrograms.md#usbCrc)) is sent the data bytes of a packet, feeds them through the unit as they go out, and sends the two CRC bytes itself.

`Tools/UsbCrcPicoCheck.py` resets the bus with the two-engine transmitter (the new program has no reset), loads `UsbHostNrziCrc.pio` on engine 0 with the CRC-16/USB settings, keeps `UsbHostRx.pio` on engine 1, and runs the same enumeration and checks as T12: the descriptors, the reports counting up, and the Pico's own counters (one reset, six SETUP requests, the polls acknowledged, **no packet it could not decode**: the Pico checks the CRC16 of every data packet, and the SETUP data packets, 8 bytes each, are the ones the engine made).

1. FPGA: `make prog`. Pico: `make -C Pico flash BIN=UsbDevicePio`.
2. `python3 Tools/UsbCrcPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0`. Expected: `PASS: enumerated the Pico with the CRC16 of every data packet computed by the engine (UsbHostNrziCrc.pio, 43 words): address 5, configuration 1, 4 reports polled, and its counters moved as the host's did`.

In simulation `PioUsbCrcTb` checks the bus symbol by symbol against `PioUsb.encode`.

### T15: the CRC unit and the XOR instruction on the board {#hwT15}

**Passed on the board on 2026-12-10** with the yosys-slang bitstream (252 of 252, twice), and **on 2026-12-03**, twice: with the bitstream of `crcXor` before the merge and with the merged one (64-word memory, relative jumps; 252 of 252 answers both times). No wiring and no Pico: the engine is loaded over the Dock's USB-serial port and answers over the same link, so this tests the [CRC unit](Engine.md#extensions) and the 43-byte load frame with its CRC settings, and nothing on a pin.

`Tools/CrcHwCheck.py` runs six scenarios and compares every word the engine returns with `Tools/PioCrcModel.py`: CRC-16/USB, CRC-32, CRC-16/XMODEM (MSB first, a left-shifting `out`), CRC-5/USB over bytes, an odd parity bit (a 1-bit CRC), and `xor` (`XorProbe.pio`, 52 answers). The CRC programs are `CrcOffload.pio`: the message is its length and one word per byte, the answer is the CRC (`mov isr, crc`) and the CRC-good status (`mov isr, status`). 252 messages, 452 words in all.

1. FPGA: `make prog`.
2. `python3 Tools/CrcHwCheck.py run --port /dev/ttyUSB1`. Expected: `PASS: 252 of 252 answers from the board equal the model's`, after one PASS line for each scenario.

In simulation `PioCrcHwTb` replays the same script through the same link (`python3 Tools/CrcHwCheck.py script --dry-run` writes it) and compares the same words; `PioEngineTb` `runCrc` and `Tools/CrcHwCheckTest.py` cover the rest.

**Not tested here:** the test has no mutation check, so it has not been shown to fail when a tap or the polynomial is wrong (`PioUsbCrcTb` has: a wrong polynomial fails 12 of 23 packets), and the unit is only fed by `out` here (`--crcFeed out`): `in` feeding it, which is how a receiver would check a packet, is covered by `runCrc` in simulation only. The `CRC good` status is checked: every CRC is also run over a message that ends with its own CRC, which must leave the register at the residue.

## Ethernet tests {#hwEthernet}

T16 and T17 use the Dock's own Ethernet PHY (the RTL8201F on the jack J9) with the `PioLoadTopRMII` bitstream, and a router as the far end; T19 and T20 use [ours](TopLevel.md#ethernetPhy) (the chip's own top, `ChipFpgaTop`). Two things learned on the way: load the bitstream with the Dock plugged straight into the laptop (through a hub the JTAG load broke off with `usb bulk write failed`, and the Dock had to be replugged; the loads that worked used a slower JTAG clock, `openFPGALoader -b tangprimer20k --freq 2000000 Build/PioLoadTopRMII.fs`, rather than `make rmiiTopProg`'s default), and a laptop's wired port plugged straight into J9 did not link, while the router did.

### T16: 10BASE-T frames through the Dock's PHY {#hwT16}

**Passed on the board on 2026-12-11.** It checks the MACs (`EthMacTX.pio`, `EthMacRX.pio`), the MII to RMII adapters and `MDIOSetup` against a real network.

1. FPGA: `make rmiiTopProg`. led4 blinks once `MDIOSetup` has found and set up the PHY, and stays on with a link.
2. Cable from J9 to a router. J9's green LED comes on (10 Mb/s link) and flickers with traffic.
3. `python3 Tools/PioEthernet.py load --port /dev/ttyUSB1`. (The steps and the result are from the tool of that date. This top's link runs at 115200 baud and the tools now default to 3 Mbaud, so add `--baud 115200` to each command, or put `PIO_BAUD=115200` before it. `load` now loads `EthMacRXFcs.pio` for reception and `receive` no longer decodes `EthMacRX.pio`'s words: only `load tx` and the send step are expected to work.)
4. Receive: `python3 Tools/PioEthernet.py receive 3 --port /dev/ttyUSB1`. Expected: the broadcasts on the network (ARP, IPv6 multicast and the like), each `FCS good`.
5. Send: on a machine on the same network, `sudo tcpdump -i <interface> ether proto 0x88b5`, then `python3 Tools/PioEthernet.py send 48656c6c6f --port /dev/ttyUSB1`. Expected: tcpdump shows a broadcast from `02:00:00:00:00:01`, EtherType `88B5`, payload `Hello`.

**Result:** three broadcasts received with a good FCS, one of them from the laptop's Wi-Fi; the frame sent was seen by tcpdump on the laptop over Wi-Fi.

### T17: recording the line {#hwT17}

**Done on 2026-12-12**, making the reference recordings in `Fpga/Ethernet/Recordings` (see its README for each file and what was measured). [EthRecorder](TopLevel.md#ethRecorder) records the line under J9 and the RMII at 120 MHz; `EthernetRecordingTb` then checks our own PHY against them.

| Signal | J9 pin (under the board) | PMOD J6 pin | FPGA ball |
|---|---|---|---|
| TX+ | 1 (the row at the board's edge, rightmost) | 11 | D14 |
| TX− | 2 (the row behind it, rightmost) | 12 | E15 |
| RX+ | 3 (edge row, second from the right) | 6 | C12 |
| RX− | 6 (back row, second from the left) | 5 | B12 |

<figure class="diagram">
<include src="docs/Site/Diagrams/DockJackPinout.svg"></include>
<figcaption>The solder pins of J9 seen from under the Dock. The jack's outline is from the <a href="https://github.com/gsomani/protocol_emulator/blob/cmos5l/docs/Datasheets/HR911105A.pdf">HR911105A datasheet</a> (page 2); the lettering and the board edge are fitted from a photo of the underside, so they are approximate.</figcaption>
</figure>

The four J9 pins sit at about 1.6 V with the link up, within the inputs' 0–3.3 V, so no bias is needed; a series resistor of about 1 kΩ on each wire is advisable (the recordings so far were made without, with the wires held on the pins). J9 pins 4 and 5 also read about 1.6 V but carry no signal: they are the centre taps. No ground wire is needed: J9 and J6 are on the same board. A tap that is not connected reads a steady 1, which costs the recording nothing.

1. FPGA: `make rmiiTopProg`; cable to a router; `python3 Tools/PioEthernet.py load tx --port /dev/ttyUSB1`. As in T16, this top runs at 115200 baud: run `export PIO_BAUD=115200` first, for this step and the ones below.
2. Transmit pair: `python3 Tools/EthRecorder.py record --port /dev/ttyUSB1 --trigger tx --send 48656c6c6f --out Build/RecTX.txt --vcd Build/RecTX.vcd`. Expected: `line TX` and `RMII TX` the same 64-byte frame with a good FCS (and `TX+ alone`, `TX- alone` too when both wires are on).
3. Receive pair: `python3 Tools/EthRecorder.py record --port /dev/ttyUSB1 --no-load --trigger rx --out Build/RecRX.txt`. It waits for the next frame from the network; for a long one, send a UDP broadcast of about 960 bytes from a machine on the network meanwhile (port 9, the discard port), which the router passes to J9 as a 1008-byte frame.
4. Each recording takes about 8 s, mostly reading it out; the frame is in its first few hundred microseconds after the trigger. `decode --file` shows it again later.

**Result:** 64- and 1000-byte frames sent by the RTL8201F and frames of 146, 194 and 1008 bytes received, each decoding from the pair, from each wire and from the RMII with a good FCS. Not yet: frames longer than about 1060 bytes (the recorder's memory), and link pulses recorded on their own.

### T19: 10BASE-T through our own PHY, looped back {#hwT19}

**Passed on the board three times:** on 2026-12-12 with the PHY at 120 MHz (the first version of this test, on the earlier `PioLoadTop`), on 2026-12-17 with the PHY at 60 MHz (6 clocks a bit, the receiver sampling on both clock edges, the clock of the ASIC's PHY), and on 2026-12-19 on `ChipFpgaTop`, the chip itself. It checks [our PHY](TopLevel.md#ethernetPhy) (`EthernetTX`, `PairInput`, `ManchesterRX`, `MIIRXAlign`) with the MACs `EthMacTX.pio` and `EthMacRX.pio`, on real pins at 10 Mb/s: the only physical test of what goes on the chip (`Fpga/Ethernet/TODO.md`, the ASIC, step 2).

1. FPGA: `make`, then `openFPGALoader -b tangprimer20k --freq 2000000 Build/ChipFpgaTop.fs` (`make prog` loads at the default JTAG clock): the chip's top, the PHY at 60 MHz and the core at 30 MHz. It has no `probeRX` test point (the 2026-12-12 and 2026-12-17 runs had one, on pin 9, B14); use the analyser on the TD pins.
2. Transmit: logic analyser on J6 pin 7 (B13, TD+) and pin 8 (A14, TD−), ground on pin 3 or 4; `python3 Tools/PioEthernet.py load tx --port /dev/ttyUSB1`, then `python3 Tools/PioEthernet.py send 48656c6c6f --count 3 --port /dev/ttyUSB1` during a capture. Expected: link pulses on TD+ alone every 16 ms, and for each frame a burst on both pads of the frame's length (64 bytes and the preamble: 57.6 µs, plus the 300 ns start of idle), the pads in antiphase.
3. Loopback: jumpers from J6 pin 7 to pin 6 (TD+ to C12, RD+) and from pin 8 to pin 5 (TD− to B12, RD−). `python3 Tools/PioEthernet.py load --port /dev/ttyUSB1` (`EthMacTX` on engine 0, `EthMacRXFcs` on engine 1 with its FIFOs joined), then `python3 Tools/PioEthernet.py loopback 100 --port /dev/ttyUSB1`. Expected: `100 of 100 frame(s) came back unchanged`. The test frames are 26, 47, 64, 65, 101, 128, 200 and 244 bytes with their FCS (244 is the most the 64-word TX FIFO takes); each comes back as one 64-word record, and the chip's own FCS check must say good. Before the branch `fifoJoinRX` the receiver was `EthMacRX` with a 16-word FIFO and the frames were 26 to 47 bytes.

Both are outputs and inputs of the same bank, so plain jumpers will do; a series resistor of 100 Ω to 1 kΩ only guards against a jumper on the wrong pin. Keep the RGB LCD off J7, which shares these nets.

**Result, 2026-12-20, `ChipFpgaTop` with the FIFOs joined** (branch `fifoJoinRX`, uncommitted on 454fa32; nextpnr: `chip.clkHalf` 42.98 MHz, PASS at 30, `chip.clk` 111.31 MHz, PASS at 60): `EthMacRXFcs` on engine 1 with `--joinRx`, a 64-word record per frame. Loopback 8 of 8 (one of each size), then 100 of 100 frames of 26 to 244 bytes back unchanged (10 s), every one with the chip's FCS check good. A negative check (a short script with `PioEthernet.badFcs`): four frames of 26, 64, 101 and 200 bytes with the last bit of the FCS flipped, sent between eight good ones, came back with their bytes unchanged and the chip's check bad; the good ones good (12 of 12 as expected). The load was `make prog` without `--freq`; it worked first time.

**Result, 2026-12-19, `ChipFpgaTop`:** loopback 100 of 100 frames back unchanged, twice. The line was not captured (no `probeRX`). The first attempt timed out because `loopback` then sent frames of up to 300 bytes, more than the 47 the chip's receive FIFO takes (the tool is fixed).

**Result, 2026-12-17, the PHY at 60 MHz** (`PioLoadTop` with `PHY_CLOCK_MHZ=60`, the rPLL at 27 × 20 / 9, built by `make phy60Top`, a target that is gone; nextpnr: the PHY clock 112 MHz, PASS at 60, the core 44 MHz, PASS at 27): loopback 100 of 100 and, in a second run during the capture, 200 of 200 frames back unchanged. On `probeRX` four bursts of 60.8, 90.4, 120.0 and 268.0 µs (930 to 4,048 edges, the line high between them): the same lengths as at 120 MHz (60.6 µs for 68 bytes, 29.6 µs more for every 37 bytes). As at 120 MHz, both halves run on one clock and the wires are short, so a partner's clock offset and a cable's levels are not tested; the simulation covers the first (`make phy60Sim`). Two JTAG loads failed with `usb bulk write failed` and `unable to open ftdi device: -6` while the Saleae analyser was re-enumerating on the same bus; with it unplugged and the Dock replugged straight into the laptop, the load worked first time (the analyser was plugged back in after the load, which is safe).

**Result, 2026-12-12, the PHY at 120 MHz** (`PioLoadTop`, the first run of this test): transmit: three frames, each a 57.8–57.9 µs burst with 1033 edges on each pad; 124 link pulses on TD+ only, 2–3 samples (24 MS/s) wide, 16.0014 ms apart, the first 16.001 ms after each frame. Loopback: 10, 100 and 10 frames of 68 to 327 bytes came back unchanged; on B14 each frame was a burst of its length (60.6 µs for 68 bytes, 29.6 µs more for every 37 bytes), and the line held 1 between frames, as `PairInput` keeps its last value while the pair is idle. Both halves ran on the one 120 MHz clock and the wires are short, so this does not test a partner's clock offset or a cable's levels: `EthernetRecordingTb` covers the first in simulation, a link to a laptop (through a MagJack) would cover the second; it is not planned (`Fpga/Ethernet/TODO.md`).

### T20: a live link through a MagJack breakout {#hwT20}

**Not run yet.** It checks [our PHY](TopLevel.md#ethernetPhy) against a real network card: the line levels through a transformer, the link pulses and live reception, none of which [T19](#hwT19)'s loopback covers. The parts are a SmartElex RJ45 MagJack breakout (HR911105A), two 47 Ω resistors, 100 Ω, 2.7 kΩ, 2 kΩ (or two of 1 kΩ) and a 100 nF capacitor. It uses the `ChipFpgaTop` bitstream.

```
 Dock, PMOD J6                                      Breakout (HR911105A)       Cable

                      47 Ω
 pin 7 (B13) TD+ ────[████]──────────────────────── P1 ──┐
                                                         )║(  ──────────── RJ45 1
                                            (open)  P4 ──┤║
                      47 Ω                               )║(  ──────────── RJ45 2
 pin 8 (A14) TD− ────[████]──────────────────────── P2 ──┘

 pin 6 (C12) RD+ ◄─────────────────┬─────────────── P3 ──┐
                                   │                     )║(  ──────────── RJ45 3
                                [100 Ω]         ┌── P5 ──┤║
                                   │            │        )║(  ──────────── RJ45 6
 pin 5 (B12) RD− ◄─────────────────┴────────────│── P6 ──┘
                                                │
 3V3 ────[2.7 kΩ]────┬──────────────────────────┘
                     │
                     ├────[2 kΩ]────┐
                     │              │
                     └────┤├────────┤
                         100 nF     │
 pin 3 or 4 (GND) ──────────────────┴─── GND
```

* **Transmit:** the two pins drive opposite levels while a frame or a link pulse is sent, and are both low when idle. The 47 Ω resistors are a planned value: with about 25 Ω assumed in each pin, the swing at the cable is about 1.35 V, below 802.3's 2.2 to 2.8 V, so use a short cable.
* **Receive:** 100 Ω across P3 and P6 matches the cable, so the signal is not reflected. [PairInput](TopLevel.md#pairInput) reads each wire with an ordinary input, so each must cross the input threshold by itself.
* **Bias:** the transformer blocks DC, so the divider on the centre tap P5 sets where RD+ and RD− rest: 3.3 V × 2 / 4.7 = 1.40 V. The 100 nF holds it steady.
* **Chassis ground:** P8 to J6 pin 3 or 4, as the HR911105A datasheet asks (it returns the jack's cable-side 75 Ω terminations through 1000 pF). The cable's wires stay isolated from the Dock by the transformers.
* **Left open:** P4 (the transmit centre tap, not yet settled), P7, SH and the LED pins.

1. Unpowered, with a multimeter: P1 to P2 and P3 to P6 each read nearly 0 Ω, which confirms that the breakout's labels are the jack's transformer pins.
2. Wire as above, P8 to ground included, with short wires and each pair close together. Keep the RGB LCD off J7, which shares these nets.
3. FPGA: `make`, then `openFPGALoader -b tangprimer20k --freq 2000000 Build/ChipFpgaTop.fs`.
4. Cable from the breakout to the laptop's Ethernet port, and hold the port at 10 Mb/s with autonegotiation on (auto-MDIX, which swaps the pairs, usually needs it): `sudo ethtool -s <interface> advertise 0x003`. `ethtool <interface>` should report a link at 10 Mb/s.
5. `python3 Tools/PioEthernet.py load --port /dev/ttyUSB1` (the system Python, without the oss-cad-suite environment sourced).
6. Send: `sudo tcpdump -i <interface> -e -XX ether proto 0x88b5` in a second terminal, then `python3 Tools/PioEthernet.py send 48656c6c6f --count 3 --port /dev/ttyUSB1`. Expected: three broadcasts from `02:00:00:00:00:01`, payload `Hello`.
7. Receive: `python3 Tools/PioEthernet.py receive 3 --port /dev/ttyUSB1`, and meanwhile `ping -6 ff02::1%<interface>` on the laptop to make traffic. Expected: three frames, each `FCS good`. A frame longer than 252 bytes arrives cut.
8. Afterwards, let the port advertise its other speeds again (for a gigabit port, `sudo ethtool -s <interface> advertise 0x03f`).

If it fails:

* **No link:** try a router or a switch instead of the laptop (on [T16](#hwT16)'s bitstream the Dock's own PHY did not link to the laptop's port either).
* **Link, but `tcpdump` shows nothing:** check the polarity of P1 and P2; then try 10 Ω in place of the 47 Ω.
* **Sending works, receiving does not:** measure P5 (1.4 V), and check the polarity of P3 and P6.

## Regression smoke set {#hwSmoke}

T1 to T19 ran on the RTL of their dates. The FPGA and the ASIC build from the same `src/`, so a later change there can break
a board result that only the board would show: CI builds the bitstream but does not run it. Run this set **once on the final
RTL**, after the last change to `src/`, `Fpga/` or a `.pio` program, and again after any later change to the engine, the
host link or the PHY. It is one pass of the tests that cover each part, not a repeat of all nineteen: about an hour with
the wiring in place.

**Before starting.** `make sim`, then `make` (the bitstream, built from the current tree), and note the commit
(`git rev-parse --short HEAD`) in the log below. A dirty tree is not a smoke run.

| Step | Test | What it covers | Setup | Command, and the line that passes |
|---|---|---|---|---|
| S1 | [T15](#hwT15) CRC and XOR | The engine's data path and the host link, with nothing wired | Dock alone; `make prog` | `python3 Tools/CrcHwCheck.py run --port /dev/ttyUSB1`: `PASS: 252 of 252 answers from the board equal the model's` |
| S2 | [T4](#hwT4) SPI loopback | A program loaded over the link runs on real pins; the error statuses | J5 pin 5 to pin 7; same bitstream | `PioLoad.py` of `SpiCpha0.pio` (the T4 arguments), then `python3 Tools/PioSpi.py loopback --port /dev/ttyUSB1 --bytes 256`: `PASS: 256 byte(s) came back unchanged through SPI`; a corrupted load frame gives status 1 |
| S3 | [T1](#hwT1) UART, both ways and duplex | The engine against the Pico's PIO, two engines at once | The [Pico wiring](#hwWiring); `PioUartPartner` flashed | `python3 Tools/UartPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0`: `PASS: 160 bytes from the Pico and 400 bytes to it, every frame intact, on one bitstream`; then the same with `--duplex` |
| S4 | [T5](#hwT5) I2C | Open-drain pads, inverted output enable, the NAK path | Same wiring; `I2cSlaveRegisters` flashed | `PioI2c.py load --sdaPad 1 --clkDiv 42`; `probe 50` prints `50: ack`; `roundtrip 50 --reg 20 --bytes 32` prints `PASS`; `probe 52` prints `52: no answer` |
| S5 | [T11](#hwT11) and [T12](#hwT12) USB host, one engine pair and two | The longest program, the CRC unit, the engine's timing against a real device | Same wiring and T11's 10 kΩ from D+ to GND; `UsbDevicePio` flashed | `python3 Tools/UsbPicoCheck.py --port /dev/ttyUSB1 --pico /dev/ttyACM0` prints `PASS: enumerated the Pico (address 5, configuration 1), 4 reports polled, and its counters moved as the host's did`, then `UsbTwoPicoCheck.py` with the same arguments prints `PASS: enumerated the Pico on two engines (address 5, configuration 1), 4 reports polled, and its counters moved as the host's did`. Before it, the Pico's line must read `pins dp=0 dm=1` with `bad` not rising |
| S6 | [T19](#hwT19) Ethernet, our PHY at 60 MHz | The PHY, the MII crossing and the MAC programs, as on the chip | J6 jumpers 7 to 6 and 8 to 5; the same bitstream (`make prog`) | `python3 Tools/PioEthernet.py load --port /dev/ttyUSB1`, then `loopback 100`: `100 of 100 frame(s) came back unchanged` |

**Order and wiring.** S1 and S2 first, with the Pico unplugged from J5. Then wire the Pico for S3 to S5, which share one
bitstream and one wiring. S6 needs the J6 jumpers, so it goes last (it is the same bitstream now); keep the RGB LCD off J7. If the
Dock's serial port stops answering, replug the Dock (with the logic analyser unplugged) before calling a step failed; see
[troubleshooting](#hwTroubleshooting).

**What counts as a pass.** Every step prints its pass line on the first run. A step that needs a second try is a finding, not
a pass: write down what changed between the runs. A failure on the final RTL is a regression until a bisect between the
last good commit (the date in the [results](#hwResults)) and this one shows otherwise.

**Log.** One row per run; fill it in when the set is run on a frozen tree.

| Commit | Date | S1 | S2 | S3 | S4 | S5 | S6 | Notes |
|---|---|---|---|---|---|---|---|---|
| `e28b103` | 2026-12-17 to 2026-12-18 | PASS 252 of 252 | PASS 256 and 512 bytes; corrupted frame status 1 | PASS 160 in and 400 out, plain and duplex | PASS probe, read, write, 32-byte roundtrip, absent device | PASS T11 and T12 | PASS 100 of 100 | First run of the set. The tree had only uncommitted documentation changes, so the RTL and the `.pio` programs were those of the commit; the bitstreams were built from it (`make` 23:12, `make phy60Top` 00:19). T6, T7, T9 variant B and T10 also passed on it. Findings: S5 needs the 10 kΩ D+ resistor and S2 and S4 need it off; a Pico that ignored the 1200 baud reboot needed BOOTSEL by hand once (a hung binary) and a software retry once (after `probe 52` left the I2C bus stuck); S2 failed while the Pico's five wires were still on J5 |
| `371730b` | 2026-12-19 | PASS 252 of 252 (4 runs; the first after the load failed once) | PASS modes 0 and 1, 256 and 4 × 512 bytes; negative control FAIL as expected | PASS plain and duplex | PASS probe, 32-byte roundtrip at three dividers, absent device | PASS T11 9 of 9, T12 3 of 3 (T13 and T14 3 of 3 each) | PASS 100 of 100, twice | First run on `ChipFpgaTop` (30 MHz core, 3 Mbaud). Bitstream built from `4105347`'s RTL (timing: `chip.clk` 119.79 MHz at 60, `chip.clkHalf` 41.76 MHz at 30, no hold violations), loaded with `--freq 2000000`; the tools are those of `371730b`. S6 first failed because `loopback` sent frames of up to 300 bytes, more than the 47 the chip's receive FIFO takes (tool fixed). S3 and S4 ran later the same day with the Pico on J5 (the retimed UART partner passed on the first run); T6, T7, T9 and T10 on the same wires also passed. S5 ran last, with a pull-down of about 5.6 kΩ (bands green, purple, red) on D+: the first three attempts failed (`SETUP: no answer`) while the Pico read `dp=1 dm=1` and `bad` was in the thousands, the symptom of the [D+ floating high](#hwTroubleshooting) row; the line read `dp=0 dm=1` a little later, but the run after a bitstream reload failed on the load (no acknowledgement) and the next with the Pico's counters frozen, so the Pico was restarted (reflashed) and the check then passed 9 of 9, followed by T12, T13 and T14 3 of 3 each. The cause of the first reading is not known. After a bad bus the Pico may need a restart before the next run |
| `46bb5bf` | 2026-12-20 | PASS 252 of 252 | PASS modes 0 and 1, 256 and 512 bytes; corrupted load frame status 1, the good frame after it 0 | PASS plain and duplex | PASS probe, 32-byte roundtrip, absent device (Pico on GP26/GP27, see notes) | PASS T11 and T12 (same rewire, 10 kΩ on D+) | PASS 100 of 100 | First run with the FIFOs joined (`fifoJoinRX`; `ChipFpgaTop` built from the clean tree, `chip.clkHalf` 42.98 MHz, `chip.clk` 111.31 MHz, loaded with `--freq 2000000`). Every step passed on its first run once wired right; the failures were all wiring: S2 read `ff` (J5 jumper not seated), S6 got no frame back three times (J6 links wrong; they cross, 7 to 6 and 8 to 5, so wires, not shunt caps). **The Pico's GP19 is dead:** it reads 0 with its pull-up on and nothing attached, through a power cycle (a throwaway firmware with GP18 and GP19 as plain inputs: GP18 1, GP19 0), so S4 and S5 ran with `I2cSlaveRegisters` and `UsbDevicePio` moved to GP26 (SDA, D+) and GP27 (SCL, D−), Pico pins 31 and 32 (I2C1, adjacent for the PIO), J5 pins 6 and 7 to them; a bench-only edit, reverted then and made permanent for every binary but `SpiSlaveCounter` on 2026-12-20 (d2a7d36). The cause is not known (it worked on 2026-12-19). Also: a Pico that ignored the 1200 baud reboot needed BOOTSEL by hand; S5 needs the FPGA's pins released first (load any input-only program after S4: the I2C program held the lines, and the Pico read `dp=1 dm=0`) |

## The host link at 3 Mbaud {#hwFastUart}

The FPGA build with the host link at 3 Mbaud was `make fastUartTop` (`Build/FastUart/PioLoadTop.fs`, gone since), the same rate the chip's UART has. `ChipFpgaTop` is the chip and runs at 3 Mbaud always, and the tools default to it (`PIO_BAUD` overrides, for example `PIO_BAUD=115200` for a 115200 build); the commands below are those of the earlier build. Nothing is wired for the first
check; the SPI loopback needs the J5 pin 5 to pin 7 jumper.

| Check | Command | Pass line |
|---|---|---|
| CRC and XOR | `PIO_BAUD=3000000 python3 Tools/CrcHwCheck.py run --port /dev/ttyUSB1` | `PASS: 252 of 252 answers from the board equal the model's` |
| SPI loopback, modes 0 and 1 | load `SpiCpha0.pio` (`SpiCpha1.pio`) with the [T4](#hwT4) arguments, then `PioSpi.py loopback --bytes 256` and `--bytes 512` | `PASS: 512 byte(s) came back unchanged through SPI` |

Result on `26cf1b2` (2026-12-18, Dock with a USB-C to USB-C cable): the CRC check passed four times in a row (252 of 252, about 13.6 s
each); the SPI loopback passed in both modes with 256 and 512 bytes. In a sweep of 2.6 to 3.5 Mbaud with a one-word frame,
only 3.0 and 3.1 Mbaud were answered: the receiver has 9 clocks a bit and wants the rate within a few percent.

Findings:

* The Dock's FT2232H bridge dropped off USB several times before the cable was changed (`ftdi_sio: failed to set baudrate`
  in the kernel log, `usb bulk write failed` from the loader, `/dev/ttyUSB0` gone). A direct USB-C to USB-C cable fixed it.
* The first host session after a bitstream load fails with `no acknowledgement`, and the next passes. Explained on 2026-12-20: it is `openFPGALoader`'s access to the FT2232, not the bitstream. The first session after a load (12 of 12, whatever the pause, 0 to 10 s) and after `openFPGALoader --detect` alone, which does not reconfigure the FPGA (3 of 3), fails; a session that only opens and closes the port (9 of 9) makes the next one pass. Open and close `/dev/ttyUSB1` once after each load (or run the test twice).
* Not run then: the SPI loopback with the wire off MISO (step 6 of T4), the Pico tests and the 10BASE-T tests at 3 Mbaud, and
  the chip itself at 3 Mbaud (there is no chip on the table; the gate-level tests cover it). The Pico and 10BASE-T tests ran at
  3 Mbaud on `ChipFpgaTop` from 2026-12-19 (the smoke set, T19).

## Troubleshooting {#hwTroubleshooting}

| Symptom | Likely cause |
|---|---|
| `permission denied` opening the port | Not in the `dialout` group ([setup](#hwSetup)) |
| A laptop tool is silent | Opened the JTAG port (the first `/dev/ttyUSB*`), bitstream not loaded, or another program holds the port |
| T1: `UartPicoCheck.py` reports a timeout | Wiring (TX/RX swapped, no common ground), FPGA not programmed, LCD plugged into J7, pin 1 orientation of J5 wrong |
| T1 wrong bytes, not timeouts | Bank voltage or signal integrity (long wires, no ground), wrong baud |
| Only some byte values fail | Check wiring noise first; the rotating test character makes failures periodic every 95 rounds |
| Pico LED stays off (T2, T5) | Pico 2 W (no GP25 LED), wrong binary flashed, or the first round has not finished |
| `no acknowledgement` on the first run after `openFPGALoader`, the next run passes | The loader's USB access leaves the FT2232's serial channel needing one open and close (the bitstream is not at fault: `--detect` alone does it). Open and close the port once, or run again |
| `Input/output error`, `bad checksum`, `no acknowledgement` in bursts | A stuck FT2232 channel of the Dock's serial bridge: `usbreset 0403:6010`, or unplug the Dock for about 10 s; a flash write can stop the same way ([T13](#hwT13)) |
| `make -C Pico flash` prints `rebooting the Pico ... into BOOTSEL` and then `No accessible RP-series devices in BOOTSEL mode were found`; the Pico still lists as `c0de:cafe` and even `stty -F /dev/ttyACM0` never returns | The test binary on the Pico has hung, so it cannot take the 1200 baud reboot request. Unplug the Pico, hold BOOTSEL while plugging the cable back in (it lists as `2e8a:000f`), release, and run the flash again |
| `openFPGALoader` shows no progress for minutes (a load takes about a minute) and `/dev/ttyUSB0` is missing | The Dock's bridge is stuck, usually after the logic analyser re-enumerated on the same bus. Kill the load, unplug the analyser, replug the Dock, check that both `/dev/ttyUSB0` and `/dev/ttyUSB1` are back, and load again with `timeout 150 openFPGALoader -b tangprimer20k --freq 2000000 <bitstream>` |
| The Pico's USB line reads `pins dp=1 dm=1` and `bad` rises by about 1,000 a second | D+ is floating high, the FPGA pad's weak pull-up against the Pico's weak pull-down. The 10 kΩ (4.7 kΩ to 22 kΩ) resistor from D+ to GND is missing, has a leg not touching, or is too large (brown, black, green is 1 MΩ). The idle line must read `dp=0 dm=1` before any T11 to T14 run ([T11](#hwT11)) |

Each test above also has its own list of things to check when it fails: [T8](#hwT8), [T9](#hwT9), [T11](#hwT11).

## Results {#hwResults}

The first four tests ran on 2026-11-26 with a Tang Primer 20K Dock, a Pico 2 W, and a Saleae Logic (8 channel) read with sigrok; all four passed. The rest followed between 2026-11-27 and 2026-12-03, all on the loadable-engine bitstream. On 2026-12-10 T1, T4 to T7, T9 (Pico TAP) and T10 to T15 passed again on the bitstream synthesised with yosys-slang.

| # | Test | Date | Result |
|---|---|---|---|
| T1 | Pico PIO to FPGA PIO | 2026-11-30, 2026-12-10, 2026-12-19 | PASS on the loadable-engine bitstream, 16 of 16; full duplex on two engines 4 of 4. On `ChipFpgaTop` (UART at 10 cycles a bit, divider 26 at 30 MHz, 115385 baud) with the retimed `PioUartPartner`: one run plain (160 bytes in, 400 out, 100 frames, 0 bad) and one duplex (the same on two engines), both PASS on the first run. And at 3 Mbaud on the pads (PIO UART divider 1, the Pico partner built for 3 Mbaud): plain 5 of 5, duplex 10 of 11 (the one failure counted 280 frames when 100 were sent, not reproduced in the next 10 runs, cause unknown) |
| T2 | Pico PIO to real UART | 2026-11-26, 2026-12-19 | PASS, adapter-free variant: `PioUartVsHwUart` (PIO UART against the Pico's UART0). Again on 2026-12-19 with the retimed PIO UART: 551 of 551 rounds, no timeout, mismatch or UART error |
| T3 | Waveform comparison | 2026-11-26, 2026-12-19 | PASS, all three transmitters within 0.04 %. On 2026-12-19 on `ChipFpgaTop`, at 115200: Pico hardware 8.6807 µs, Pico PIO 8.6812 µs, FPGA 8.6677 µs (+0.012 % against its computed 8.6667 µs, −0.15 % against 115200); at 3 Mbaud: all three 333.3 to 333.4 ns, the FPGA 0.000 % |
| T4 | UART-programmed SPI loopback | 2026-11-26, 2026-12-10, 2026-12-19 | PASS (Dock only, one jumper wire). On `ChipFpgaTop` (30 MHz, 3 Mbaud, SCK about 1.9 MHz at divider 4): modes 0 and 1, 256 bytes each, then 4 × 512 bytes; with MOSI moved to an unwired pad it fails (`sent 44, got ff`). The error-status steps were not repeated |
| T5 | I2C against the Pico | 2026-11-27, 2026-11-30, 2026-12-10, 2026-12-19 | PASS at 20, 53 and 100 kHz. On `ChipFpgaTop`: `probe 50` ack, `probe 52` no answer, and the 32-byte roundtrip PASS at `--clkDiv` 42, 16, 8 and 42 again (SCL not measured) |
| T6 | SPI against the Pico | 2026-11-29, 2026-12-10, 2026-12-19 | PASS at dividers 2 to 20; divider 1 fails as documented. On `ChipFpgaTop`: 64 bytes both ways PASS at dividers 20, 8, 4 and 2 (SCK 375 kHz to 3.75 MHz, computed; divider 1 not run) |
| T7 | PS/2 against the Pico | 2026-11-29, 2026-12-10, 2026-12-19 | PASS. On `ChipFpgaTop` (divider 30): `Ps2PicoCheck.py --load` and three more runs, 4 of 4 PASS with 9 commands each; by hand `send F2` gave `faab83` and `send F4` gave `fa1cf01ce075e0f075` |
| T8 | SWD against real debug ports | 2026-11-29 | PASS on an Arduino Due and a Pico 2 |
| T9 | JTAG against a Due and the Pico | 2026-11-30, 2026-12-10 (Pico), 2026-12-19 (Pico) | PASS on both; Pico TAP 30 of 30 at dividers 8 to 2. On `ChipFpgaTop`, the Pico TAP only: 6 of 6 PASS (7 scans each, IDCODE `1ba00477`) at divider 8 (four runs), 4 and 2 (TCK about 1.67 MHz at divider 2, computed); the Due was not connected |
| T10 | SWD against the Pico | 2026-11-30, 2026-12-10, 2026-12-19 | PASS up to SWCLK 1.5 MHz, 100 of 100 at divider 2. On `ChipFpgaTop`: 6 of 6 PASS (14 words each, the Pico's counts matching): five runs at divider 4 (`--load`, then three without it, then `--load --clkDiv 4`) and one at divider 2 (SWCLK about 1.67 MHz, computed) |
| T11 | USB low speed against the Pico | 2026-11-30, 2026-12-10, 2026-12-19 | PASS 43 of 43. On `ChipFpgaTop` (`UsbHost.pio` at 20 cycles a bit, divider 1, 1.5 Mbit/s): 9 of 9 PASS in a row (address 5, configuration 1, 4 reports, the Pico's counters as the host's, `bad=0`), after three failed attempts that were not the program (see the [history](#hwSmoke)). D+ pull-down: about 5.6 kΩ, bands green, purple, red |
| T12 | USB host on two engines | 2026-12-01, 2026-12-10, 2026-12-19 | PASS 42 of 42. On `ChipFpgaTop`: 3 of 3 PASS (`UsbHostRx.pio` on engine 1, `UsbHostNrzi.pio` on engine 0) |
| T13 | USB host in one engine | 2026-12-03, 2026-12-10, 2026-12-19 | PASS 11 of 11. On `ChipFpgaTop`: 3 of 3 PASS (`UsbHostNrziRx.pio`, 42 words, relative jumps) |
| T14 | USB CRC16 by the engine | 2026-12-03, 2026-12-10, 2026-12-19 | PASS 11 of 11. On `ChipFpgaTop`: 3 of 3 PASS (`UsbHostNrziCrc.pio`, 43 words). After T11 to T14 together the Pico counted 108 SETUPs and 18 bus resets with `bad=0` |
| T15 | CRC and XOR | 2026-12-03, 2026-12-10, 2026-12-19 | PASS 252 of 252 answers, on two bitstreams; and on `ChipFpgaTop` at 3 Mbaud, 252 of 252 in four runs. The first run after the bitstream load failed with "no acknowledgement" (as once before at 3 Mbaud), the retry and the next three passed |
| T16 | 10BASE-T through the Dock's PHY | 2026-12-11 | PASS: frames received with a good FCS, a frame sent seen by tcpdump |
| T17 | Recording the line | 2026-12-12 | Done: 9 recordings, both pairs (the reference data in `Fpga/Ethernet/Recordings`) |
| T19 | Our own PHY at 60 MHz, looped back | 2026-12-12 (at 120 MHz), 2026-12-17, 2026-12-19, 2026-12-20 | PASS: at 120 MHz 120 of 120 frames back unchanged and the frames on the pads at the right length; at 60 MHz 100 of 100 and 200 of 200 frames back unchanged, the received line's bursts as at 120 MHz. On `ChipFpgaTop` (the chip's own top): 100 of 100, twice, with frames of 26 to 47 bytes (what the 16-word receive FIFO takes; the line was not captured, there is no `probeRX` any more); on 2026-12-20 with the FIFOs joined (`EthMacRXFcs`): 100 of 100 frames of 26 to 244 bytes, the chip's FCS check good for each and bad for 4 of 4 frames with a broken FCS |
| T20 | A live link through a MagJack breakout | | Not run |

Notes: T2 as originally specified (a USB-serial adapter) was not run; its adapter-free variant tests the same claim, that real UART silicon decodes the PIO transmitter's frames and the PIO receiver decodes real UART frames, but both ends share one chip and clock, so it does not test a different baud clock. The Pico tests send printable ASCII only. No test has used a real SPI or I2C device other than the Pico, and SCK, SCL and SDA have not been captured with a logic analyser.
