---
title: Pico firmware
group: Software
order: 10
---

{.lead}
Rust firmware (embassy, bare metal) for the Raspberry Pi Pico 2. It runs the same `.pio` programs on the Pico's hardware PIO and acts as the test partner for the FPGA.

{.crumb}
**Level 1 · System.** The reference side of [the design goals](Design.md#goals). Wiring first, then each binary.

## Wiring {#wiring}

| Signal | GPIO | Pin |
|---|---|---|
| Hardware UART0 TX | GP0 | 1 |
| Hardware UART0 RX | GP1 | 2 |
| PIO UART TX | GP2 | 4 |
| PIO UART RX | GP3 | 5 |
| Shared FPGA-link wires | GP16, GP26, GP27, GP20 (GP18, GP19 before 2026-12-20) | 21, 31, 32, 26 |
| Status LED | GP25 | onboard (Pico 2, not 2 W) |

GP0/GP1 and GP2/GP3 belong to the UART comparison binaries. The four shared wires serve every FPGA test, each binary using them its own way: PIO UART TX/RX on GP16/GP26 (`PioUartPartner`), I2C1 SDA/SCL on GP26/GP27 (`I2cSlaveRegisters`), SPI0 MOSI/SCK/MISO on GP16/GP18/GP19 (`SpiSlaveCounter`, whose SPI0 pins are fixed: the one binary still on GP18/GP19), and the PS/2, JTAG, SWD and USB emulators. The UART binaries share the baud rate 115200, the payload `AU` and a 10 ms send interval (`src/Board.rs`).

<div class="callout warn">

To link the Pico to the FPGA, use [the shared wires](HardwareTests.md#hwWiring) (GP16, GP26, GP27 and GP20 to PMOD J5 pins 5 to 8, GND to J5 pin 3). J5 pins 1 and 2 are +3V3 *outputs*: never connect them.

</div>

<div class="why"><b class="whyTitle">Why the Pico is in the project at all</b>

It is the ground truth. The same `.pio` files run on its hardware PIO, so when the FPGA and the Pico disagree the FPGA is wrong. It also acts as the partner in the hardware tests: a PIO UART peer, an SPI slave and an I2C slave.

</div>

## Crate layout {#layout}

<div class="cards">

<div class="card">

#### Board.rs

Baud rate (115200), test payload, timing constants and the PIO0 interrupt binding shared by every binary.

</div>

<div class="card">

#### HwUart.rs

`newHwUart()`: blocking UART0 on GP0/GP1 at the shared baud rate.

</div>

<div class="card">

#### CustomPioUartTx.rs

Loads `UartTx.pio`, configures the state machine, `write()` queues bytes.

</div>

<div class="card">

#### CustomPioUartRx.rs

Loads `UartRx.pio`, pin pull-up, the pin as IN base and JMP pin, shift right, RX FIFO joined (8 deep); `read()` returns `word >> 24`.

</div>

<div class="card">

#### UsbLog.rs

USB CDC serial output with `usbPrintln!`. Non-blocking: dropped when no terminal is open.

</div>

<div class="card">

#### RoundStats.rs, StatusLed.rs

Pass/fail counters with a once-a-second summary, and the onboard LED on GP25 (off = idle, steady = all pass, blinking = a failure seen).

</div>

</div>

## How a PIO program is set up in Rust {#pioSetup}

The key line is `pio_file!`, which assembles the `.pio` file at compile time with the same parser as the FPGA flow. The rest mirrors exactly the settings that the FPGA receives in a load frame ([the configuration bytes](HostLink.md#configRegs): 26 engine settings, then 17 of the CRC unit).

<details class="detail" data-level="1"><summary>Mapping from embassy <code>Config</code> to FPGA settings</summary><div class="detailBody">

| Pico (embassy) | FPGA (`PioEngine` / config byte) |
|---|---|
| `clock_divider_x256` | `clkDivInt` and `clkDivFrac` (`int << 8 \| frac`) |
| `use_program`, wrap, side-set | `wrapBottom`, `wrapTop`, `sideSet*` from `.json` |
| `set_in_pins`, `set_out_pins`, `set_set_pins`, `set_jmp_pin` | `inBase`, `outBase/outCount`, `setBase/setCount`, `jmpPin` |
| `shift_in`, `shift_out` (direction, auto_fill, threshold) | `inShiftRight`, `outShiftRight`, `autoPush`, `autoPull`, thresholds |
| `fifo_join` | `RxOnly` only: `--joinRx` (byte 13 bit 4) makes the TX FIFO's memory the RX FIFO; there is no TX join |
| `set_pins`, `set_pin_dirs` | `pinsOutInit`, `pinsDirInit` |
| `set_enable` | `enable` (`run`) |

</div></details>

<snip from="^const CYCLES_PER_BIT|CYCLES_PER_BIT: u32" src="Pico/src/CustomPioUartTx.rs" title="CustomPioUartTx: constants and setup" until="    /// Queues"></snip>

<snip from="pub fn new" src="Pico/src/CustomPioUartRx.rs" title="CustomPioUartRx::new" to="^    }$"></snip>

<details class="detail" data-level="1"><summary>Why a divider of <code>sysclk * 256 / (8 * baud)</code>?</summary><div class="detailBody">

Each UART bit takes 10 PIO cycles, so the PIO clock must run at `10 × baud`. The divider is a 16.8 fixed-point number, hence the × 256. The FPGA tools compute it for the chip's 30 MHz core clock, as a whole number: 26 for 115200 baud (115385 baud, +0.16 %).

</div></details>

## The example binaries {#binaries}

| Binary | What it does |
|---|---|
| `PicoUart` | Earlier comparison binary, like `UartCompare` and `PioUartCustom` (hardware UART against PIO UART). Baseline: sends `AU` every 10 ms on hardware UART0 (GP0). |
| `UartCompare` | Sends `AU` on UART0 and on embassy's stock `PioUartTx` (GP2) for waveform comparison. |
| `PioUartCustom` | Sends `AU` on UART0 and on our own PIO program (GP2). |
| `PioUartVsHwUart` | Our PIO UART against the Pico's own UART0 with two jumpers, no adapter needed. |
| `PioUartPartner` | The Pico's side of the FPGA UART test on the loadable-engine bitstream (test [T1](HardwareTests.md#hwT1)): a PIO UART TX on GP16 and a PIO UART RX on GP26 with a frame checker (`src/UartFrames.rs`), both at once and independent. |
| `SpiSlaveCounter` | SPI0 slave, mode 1 (SCK GP18, MOSI GP16, MISO GP19, CSn GP17 held low); returns `80 81 82 ...` and reports received bytes, the partner of the FPGA's SPI master (test [T6](HardwareTests.md#hwT6)). |
| `Ps2Device` | A PS/2 keyboard emulator on two GPIOs (GP16 CLK, GP26 DATA): answers reset, LED, echo, identify and enable-reporting, asks for a resend after bad parity, and reports its counters over USB (test [T7](HardwareTests.md#hwT7)). |
| `JtagTapPio` | A JTAG TAP emulator on GP16 (TCK), GP26 (TDI), GP27 (TMS) and GP20 (TDO) for the FPGA's JTAG master (test [T9](HardwareTests.md#hwT9)): `JtagTap.pio` on the pins, the TAP (IDCODE `1BA00477`, a scratch register, BYPASS) on core 1. |
| `UsbDevicePio` | A USB low-speed device on GP26 (D+) and GP27 (D-) for the FPGA's USB host (test [T11](HardwareTests.md#hwT11)): `UsbDevice.pio` at 1.5 Mbps and a vendor-specific device with descriptors, SET_ADDRESS, SET_CONFIGURATION and an interrupt endpoint on core 1. Needs a 10 kohm resistor from D+ to ground. |
| `SwdTargetPio` | A multidrop SWD target emulator on GP16 (SWCLK) and GP26 (SWDIO) for the FPGA's SWD master (test [T10](HardwareTests.md#hwT10)): `SwdTarget.pio` on the pins, the debug port (`SwdTargetCore.rs`, a port of `SwdTargetModel.h`) on core 1. It answers WAIT to the first register request after each selection, then OK, and is selected by TARGETSEL 0x01002927. |
| `SwdCapture` | A logic analyser for SWCLK/SWDIO built on `SwdCapture.pio`; prints the samples as text for `Tools/SwdCapture.py` (used to debug test [T8](HardwareTests.md#hwT8)). |
| `I2cSlaveRegisters` | I2C1 slave at 0x50 (SDA GP26, SCL GP27) with a 256-byte register file, the partner of the FPGA's I2C master (test [T5](HardwareTests.md#hwT5)). |

<details class="detail" data-level="1"><summary>SpiSlaveCounter and the missing chip select</summary><div class="detailBody">

The FPGA's SPI programs do not drive a chip select, and the Pico's PL022 in mode 0 needs CSn to go high between words, so the test uses **mode 1** with CSn held low (its internal pull-down). Without a chip select the slave knows byte boundaries only by counting clock edges, so a stray edge would misalign everything after it. An idle gap stands in for CS: when SCK has not moved for 2 ms the peripheral is reset and the counter restarts at `0x80`. A burst therefore must not pause longer than 2 ms between clock edges.

</div></details>

<details class="detail" data-level="1"><summary>I2cSlaveRegisters</summary><div class="detailBody">

The Pico answers at address 0x50 like a small register EEPROM. `write [reg, data...]` stores data from `reg` with the pointer advancing. `write [reg], restart, read n` returns n registers. Register <i>i</i> starts as `(7 i + 3) mod 256`, the same file `I2cSlaveModel` has in simulation. Internal pull-ups are weak; for a bus faster than about 20 kHz fit 4.7 kΩ pull-ups to 3.3 V on both lines.

</div></details>

## Shared helpers {#shared}

<snip src="Pico/src/Board.rs" title="Board.rs"></snip>

<snip src="Pico/src/RoundStats.rs" title="RoundStats.rs"></snip>

<snip src="Pico/src/StatusLed.rs" title="StatusLed.rs"></snip>

## Build and flash {#build}

<pre class="plain">make picoBuild BIN=PioUartVsHwUart     # from the repository root
make picoFlash BIN=PioUartVsHwUart     # reboots a running test binary into BOOTSEL; else hold BOOTSEL while plugging in
python3 -m serial.tools.miniterm /dev/ttyACM0 115200</pre>

A summary line appears once a second, for example `PioUartVsHwUart: PASS rounds=412 pass=412 fail=0 (timeout=0 mismatch=0 uartError=0)`. Requirements: Rust with the `thumbv8m.main-none-eabihf` target and picotool.

<snip from="^BIN" src="Pico/Makefile" title="Pico/Makefile"></snip>

The crate has its own `Pico/README.md`. The UART programs are walked through cycle by cycle in [UartTx.pio](PioPrograms.md#uartTx) and [UartRx.pio](PioPrograms.md#uartRx).
