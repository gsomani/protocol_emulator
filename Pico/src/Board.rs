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
//! | Status LED          | GP25 | (onboard)    |

use embassy_rp::bind_interrupts;
use embassy_rp::peripherals::{PIO0, USB};
use embassy_rp::pio::InterruptHandler;

/// Baud rate used by every UART in this project.
pub const BAUD_RATE: u32 = 115_200;

/// Test payload: 0x41 then 0x55. 0x55 is `01010101`, so it shows up as a clean
/// alternating waveform on a scope or logic analyser.
pub const TEST_MESSAGE: &[u8] = b"AU";

/// Bytes per test round: `A`, `U`, then a rotating byte and its complement, so
/// over 256 rounds every byte value (and its inverse) crosses the link.
pub const TEST_FRAME_LEN: usize = 4;

/// Builds the test payload for `round`.
pub fn testFrame(round: u32) -> [u8; TEST_FRAME_LEN] {
    let rotating = round as u8;
    [TEST_MESSAGE[0], TEST_MESSAGE[1], rotating, !rotating]
}

/// How long a receiver waits for one byte before the round counts as failed.
/// A byte takes about 87 us at 115200 baud; this leaves a wide margin.
pub const BYTE_TIMEOUT_MS: u64 = 5;

/// Pause between two transmissions, in milliseconds.
pub const SEND_INTERVAL_MS: u64 = 10;

/// Pause between two rounds of the link tests (`PioUartLoopback`, `HwUartFpgaLink`),
/// in milliseconds: 100 gives 10 rounds per second, so all 256 rotating byte values
/// take about 26 seconds.
pub const ROUND_INTERVAL_MS: u64 = 100;

bind_interrupts!(
    /// Interrupt bindings required by the PIO0 and USB drivers.
    pub struct Irqs {
        PIO0_IRQ_0 => InterruptHandler<PIO0>;
        USBCTRL_IRQ => embassy_rp::usb::InterruptHandler<USB>;
    }
);
