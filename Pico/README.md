# PicoPio

Bare-metal Rust ([embassy](https://embassy.dev)) experiments on the Raspberry Pi
Pico 2 (RP2350) that compare the **hardware UART** with a **UART transmitter
written in PIO assembly**. Both send the same bytes so you can inspect the
waveforms side by side on a logic analyser or scope.

## Wiring

| Signal            | GPIO | Physical pin |
|-------------------|------|--------------|
| Hardware UART0 TX | GP0  | 1            |
| Hardware UART0 RX | GP1  | 2 (unused)   |
| PIO UART TX       | GP2  | 4            |
| PIO UART RX       | GP3  | 5            |
| Status LED        | GP25 | onboard (Pico 2, not 2 W) |

Probe GP0 and GP2 (plus GND). Settings: 115200 baud, 8N1. The payload is `AU`
(0x41, 0x55); 0x55 = `01010101` gives an easy-to-read alternating pattern.

## Programs (`src/bin`)

| Binary           | What it does |
|------------------|--------------|
| `PicoUart`       | Baseline: sends `AU` every 10 ms on hardware UART0 (GP0). |
| `UartCompare`    | Sends `AU` on UART0 (GP0) and on embassy's stock `PioUartTx` (GP2). |
| `PioUartCustom`  | Sends `AU` on UART0 (GP0) and on our own PIO program (GP2). |
| `PioUartVsHwUart`| Our PIO UART (GP2 TX, GP3 RX) against the Pico's own UART0 (GP0 TX, GP1 RX) with two jumpers, GP2 to GP1 and GP0 to GP3: no adapter or FPGA needed. Same USB and LED reporting. |
| `PioUartPartner` | The Pico's side of the FPGA UART test on the shared wires (T1, `docs/Site/HardwareTests.md#hwWiring`): a PIO UART sending test frames on GP16 and a PIO UART on GP26 checking the frames it receives, independently. The FPGA runs the ordinary `make prog` bitstream (`ChipFpgaTop`, the chip's own top; T1 passes on it at 30 MHz, plain and duplex, 2026-12-19; the results of 2026-11 and 12-10 are from the earlier 27 MHz `PioLoadTop` build); `Tools/UartPicoCheck.py` loads its UART receiver and then its UART transmitter and checks both directions. Counters over USB serial. |
| `SpiSlaveCounter` | SPI0 slave, mode 1 (SCK GP18, MOSI GP16, MISO GP19, CSn GP17 held low) for testing the FPGA's PIO SPI master (T6 in `docs/Site/HardwareTests.md#hwT6`): it returns the counter 00 80 81 82 ... on MISO (the leading 00 is its empty shift register) and reports the bytes it received over USB serial. |
| `Ps2Device` | PS/2 keyboard emulator on GP16 (CLK) and GP26 (DATA), open drain (pads 0 and 1 of the shared wires), for testing the FPGA's PIO PS/2 host (T7 in `docs/Site/HardwareTests.md#hwT7`): it answers FF, ED, EE, F2, F4 and bad parity like a keyboard and reports what the host sent over USB serial. |
| `JtagTapPio` | JTAG TAP emulator on GP16 (TCK), GP26 (TDI), GP27 (TMS) and GP20 (TDO), for testing the FPGA's PIO JTAG master (T9 in `docs/Site/HardwareTests.md#hwT9`): the pins are a PIO program (`JtagTap.pio`) and the TAP runs on core 1 (IDCODE `1BA00477`, a 32-bit scratch register and BYPASS); measured to work with a TCK up to 1.5 MHz. Counters and its own step time are reported over USB serial. |
| `UsbDevicePio` | A USB low-speed device on GP26 (D+) and GP27 (D-), for testing the FPGA's PIO USB host (T11, `docs/Site/HardwareTests.md#hwT11`): two PIO state machines at 1.5 Mbps (the Pico's own USB controller is full speed only) and the device logic on core 1: a vendor-specific device with descriptors, SET_ADDRESS, SET_CONFIGURATION and an interrupt endpoint that returns a counter. Needs one 10 kohm resistor from D+ to ground. Counters, the pins' levels and the reply latency over USB serial. |
| `SwdTargetPio` | SWD debug-port emulator on GP16 (SWCLK) and GP26 (SWDIO), for testing the FPGA's PIO SWD master without a real target (T10 in `docs/Site/HardwareTests.md#hwT10`): the pins are a PIO program (`SwdTarget.pio`) and the SW-DP (multidrop, TARGETSEL `01002927`, DPIDR `0BC12477`, CTRL/STAT, SELECT, RDBUFF, a WAIT on the first request after each selection) runs on core 1; measured to work with an SWCLK up to 1.5 MHz. Counters and its own step time are reported over USB serial. |
| `SwdCapture` | an SWD logic analyzer on GP16 (SWCLK) and GP26 (SWDIO): one PIO sample per SWCLK cycle, sent over USB serial for `Tools/SwdCapture.py` to decode; a debugging aid for the FPGA's SWD master (T8 in `docs/Site/HardwareTests.md#hwT8`). |
| `I2cSlaveRegisters` | I2C1 slave at 0x50 (SDA GP26, SCL GP27, on the shared wires) with a 256-byte register file, for testing the FPGA's PIO I2C master (T5 in `docs/Site/HardwareTests.md#hwT5`). USB serial reports the transaction counts once a second; LED steady = served, blinking = an I2C error. |

## Layout

```
src/
  lib.rs                  crate root, declares the modules below
  Board.rs                baud rate, payload, interval, PIO0 interrupt binding
  HwUart.rs               newHwUart(): UART0 setup on GP0/GP1
  UsbLog.rs               USB serial (CDC) text output: startUsbLog() + usbPrintln!
  RoundStats.rs           pass/fail counters and the once-a-second summary line
  CustomPioUartTx.rs      CustomPioUartTx: PIO state machine setup + write()
  CustomPioUartRx.rs      CustomPioUartRx: PIO state machine setup + read()
  StatusLed.rs            pass/fail LED
  ByteWindow.rs, UartFrames.rs      helpers of the UART test binaries
  Core1.rs                starts core 1
  UsbDeviceCore.rs, JtagTapCore.rs, SwdTargetCore.rs   device logic of the emulators, run on core 1
  PioPrograms/*.pio       the PIO assembly programs (UartTx, UartRx, SPI, I2C, PS/2, SWD, Jtag, UsbHost: also run on the FPGA; JtagTap, UsbDevice, SwdTarget: Pico-side emulators; also SwdCapture, and CrcOffload, XorProbe and UsbHostNrzi* for the FPGA engine)
  bin/                    the example binaries (see above)
Makefile                  `make build` / `make flash`
memory.x                  RP2350 flash/RAM layout + boot-block sections
build.rs                  makes memory.x visible to the linker
.cargo/config.toml        target, defmt log level, `cargo run` flashing via picotool
```

Naming follows the org convention: camelCase functions and variables,
UpperCamelCase types and files, UPPER_CASE constants.

## Build and run

Requirements: Rust with the `thumbv8m.main-none-eabihf` target
(`rustup target add thumbv8m.main-none-eabihf`) and
[picotool](https://github.com/raspberrypi/picotool).

Build and flash with `make`. A Pico already running one of the binaries that print over USB is rebooted into
BOOTSEL by `make flash` itself (it sets the USB serial port to 1200 baud, see `src/UsbLog.rs`); for the first
flash, or from `PicoUart`, `PioUartCustom` or `UartCompare` (no USB port), hold BOOTSEL while plugging in the board.
`build` and `flash` are separate targets; `flash` runs `build` first, so it is never stale:

```sh
make build                    # build the default binary (PioUartCustom)
make flash                    # build if missing or stale, then flash with picotool
```

Pick another binary with `BIN`:

```sh
make build BIN=UartCompare
make flash BIN=UartCompare
```

| Target       | Action |
|--------------|--------|
| `build`      | `cargo build --release --bin $(BIN)` |
| `build-all`  | build every binary |
| `flash`      | runs `build` first (no-op if up to date), then `picotool load -u -v -x -t elf` |
| `clean`      | `cargo clean` |
| `help`       | print usage |

`BIN` defaults to `PioUartCustom`; `PICOTOOL` overrides the picotool command.
Alternatively, `cargo run --release --bin PioUartCustom` builds and flashes in one go.

The cargo runner uses the same picotool command.
`DEFMT_LOG` defaults to `debug` in `.cargo/config.toml`. To use a debug probe
instead, change the runner to `probe-rs run --chip RP235x`.

## How it works

* **Hardware UART** (`HwUart.rs`): the RP2350 UART0 peripheral, configured by
  embassy with the shared baud rate. `blocking_write` pushes bytes into its FIFO.
* **PIO UART** (`CustomPioUartTx.rs` + `UartTx.pio`): a PIO state machine
  waits for a byte in its TX FIFO, then drives the pin itself: start bit, 8 data
  bits LSB first, stop bit. The state machine clock is divided down so every
  bit lasts exactly 10 PIO cycles. `write()` only queues bytes into the FIFO;
  the state machine transmits on its own with no CPU involvement.

For the cycle-by-cycle walkthrough and the clock divider maths, see
[docs/Site/PioPrograms.md#uartTx](../docs/Site/PioPrograms.md#uartTx).

## Reading results over USB

`PioUartVsHwUart` and `PioUartPartner` print their results to a USB serial port,
which works on a Pico 2 W (whose LED is not on GP25) and needs no debug probe.
After flashing, the Pico enumerates as a serial port, normally `/dev/ttyACM0`:

```sh
python3 -m serial.tools.miniterm /dev/ttyACM0 115200
```

A summary line appears once a second, for example
`PioUartVsHwUart: PASS rounds=412 pass=412 fail=0 (timeout=0 mismatch=0 uartError=0)`.
The first 20 failures are also printed individually. Text produced while no
terminal is connected is dropped. `make flash` reboots the Pico into BOOTSEL through this port
(1200 baud), so the next binary loads without the button.
