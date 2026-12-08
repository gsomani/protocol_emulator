//! Constants and interrupt bindings shared by all binaries.
//!
//! Pin map (Pico 2):
//!
//! | Signal              | GPIO | Physical pin |
//! |---------------------|------|--------------|
//! | Hardware UART0 TX   | GP0  | 1            |
//! | Hardware UART0 RX   | GP1  | 2            |
//! | PIO UART / clock TX | GP2  | 4            |
//! | PIO UART RX         | GP3  | 5            |
//!
//! The FPGA-link tests share one set of wires (FPGA PMOD J5 pins 5 to 8 = PIO pads 0 to 3, plus ground), so the Pico
//! side of each one is on the same pins: GP16, GP18, GP19 and GP20.
//!
//! | Signal                | GPIO | Physical pin | FPGA pad |
//! |-----------------------|------|--------------|----------|
//! | PIO UART TX (PioUartPartner)  | GP16 | 21   | 0 (FPGA RX, L9) |
//! | PIO UART RX (PioUartPartner)  | GP18 | 24   | 1 (FPGA TX, N8) |
//! | I2C1 SDA (I2cSlaveRegisters)  | GP18 | 24   | 1 (N8)   |
//! | I2C1 SCL (I2cSlaveRegisters)  | GP19 | 25   | 2 (N9)   |
//! | SPI MOSI / SCK / MISO (SpiSlaveCounter) | GP16 / GP18 / GP19 | 21 / 24 / 25 | 0 / 1 / 2 |
//! | USB low-speed D+ / D- (UsbDevicePio) | GP18 / GP19 | 24 / 25 | 1 / 2 |
//!
//! | PS/2 CLK (Ps2Device)  | GP16 | 21           |
//! | PS/2 DATA (Ps2Device) | GP18 | 24           |
//! | JTAG TCK (JtagTapPio) | GP16 | 21           |
//! | JTAG TDI (JtagTapPio) | GP18 | 24           |
//! | JTAG TMS (JtagTapPio) | GP19 | 25           |
//! | JTAG TDO (JtagTapPio) | GP20 | 26           |
//! | SWD SWCLK (SwdTargetPio) | GP16 | 21        |
//! | SWD SWDIO (SwdTargetPio) | GP18 | 24        |
//! | Status LED          | GP25 | (onboard)    |

use embassy_rp::bind_interrupts;
use embassy_rp::i2c::InterruptHandler as I2cInterruptHandler;
use embassy_rp::peripherals::{I2C0, I2C1, PIO0, USB};
use embassy_rp::pio::InterruptHandler;

/// How often the emulators print their report line over USB serial, in milliseconds (five times a second).
pub const REPORT_INTERVAL_MS: u64 = 200;

/// Baud rate used by every UART in this project.
pub const BAUD_RATE: u32 = 115_200;

/// Test payload: 0x41 then 0x55. 0x55 is `01010101`, so it shows up as a clean
/// alternating waveform on a scope or logic analyser.
pub const TEST_MESSAGE: &[u8] = b"AU";

/// Bytes per test round: `A`, `U`, then a rotating printable character and its
/// mirror image in the printable range (0x20 is paired with 0x7E, and so on).
pub const TEST_FRAME_LEN: usize = 4;

/// First and last printable ASCII characters (space and `~`).
const PRINTABLE_FIRST: u8 = 0x20;
const PRINTABLE_LAST: u8 = 0x7E;
const PRINTABLE_COUNT: u32 = (PRINTABLE_LAST - PRINTABLE_FIRST) as u32 + 1;

/// Builds the test payload for `round`. Every byte is printable ASCII, so the
/// traffic reads cleanly in a serial terminal; over 95 rounds every
/// printable character crosses the link as both the rotating and the mirrored byte.
pub fn testFrame(round: u32) -> [u8; TEST_FRAME_LEN] {
    let offset = (round % PRINTABLE_COUNT) as u8;
    [
        TEST_MESSAGE[0],
        TEST_MESSAGE[1],
        PRINTABLE_FIRST + offset,
        PRINTABLE_LAST - offset,
    ]
}

/// How long a receiver waits for one byte before the round counts as failed.
/// A byte takes about 87 us at 115200 baud; this leaves a wide margin.
pub const BYTE_TIMEOUT_MS: u64 = 5;

/// Pause between two transmissions, in milliseconds.
pub const SEND_INTERVAL_MS: u64 = 10;

/// Pause between two rounds of the link tests (`PioUartVsHwUart`),
/// in milliseconds: 100 gives 10 rounds per second, so all 95 rotating characters
/// take about 10 seconds.
pub const ROUND_INTERVAL_MS: u64 = 100;

bind_interrupts!(
    /// Interrupt bindings required by the PIO0, I2C0, I2C1 and USB drivers.
    pub struct Irqs {
        PIO0_IRQ_0 => InterruptHandler<PIO0>;
        I2C0_IRQ => I2cInterruptHandler<I2C0>;
        I2C1_IRQ => I2cInterruptHandler<I2C1>;
        USBCTRL_IRQ => embassy_rp::usb::InterruptHandler<USB>;
    }
);
