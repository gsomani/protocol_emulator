//! PIO UART link test: our PIO transmitter and receiver on one Pico.
//!
//!   GP2 (pin 4): CustomPioUartTx  (PIO0 / state machine 0)
//!   GP3 (pin 5): CustomPioUartRx  (PIO0 / state machine 1)
//!
//! Each round sends a 4-byte frame (see `Board::testFrame`) and checks that the
//! same bytes arrive on the receiver. The GP2->GP3 path can be:
//!
//!   * a jumper wire (Pico alone),
//!   * the FPGA: GP2 -> PMOD J5 pin 5, J5 pin 6 -> GP3, plus ground (T2),
//!   * a laptop: GP2 -> USB-serial adapter RX, adapter TX -> GP3, with
//!     `Tools/SerialTest.py serve` echoing on the laptop (T4).
//!
//! Result: a summary line once a second over USB serial (`/dev/ttyACM0`, works on
//! a Pico 2 W), plus the onboard LED on a Pico 2 (steady = all rounds pass,
//! blinking = a round failed, see `StatusLed`); defmt logs the details when a
//! probe is attached.

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use embassy_executor::Spawner;
use embassy_rp::pio::Pio;
use embassy_time::{with_timeout, Duration, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::{testFrame, Irqs, BAUD_RATE, BYTE_TIMEOUT_MS, ROUND_INTERVAL_MS};
use PicoPio::CustomPioUartRx::CustomPioUartRx;
use PicoPio::CustomPioUartTx::CustomPioUartTx;
use PicoPio::RoundStats::{RoundOutcome, RoundStats};
use PicoPio::StatusLed::StatusLed;
use PicoPio::UsbLog::startUsbLog;

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);
    let mut stats = RoundStats::new("PioUartLoopback");
    let mut led = StatusLed::new(peripherals.PIN_25);

    let Pio { mut common, sm0, sm1, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut pioTx = CustomPioUartTx::new(&mut common, sm0, peripherals.PIN_2, BAUD_RATE);
    let mut pioRx = CustomPioUartRx::new(&mut common, sm1, peripherals.PIN_3, BAUD_RATE);

    let mut round: u32 = 0;
    loop {
        let frame = testFrame(round);
        pioTx.write(&frame).await;

        let mut outcome = RoundOutcome::Ok;
        for &expected in &frame {
            match with_timeout(Duration::from_millis(BYTE_TIMEOUT_MS), pioRx.read()).await {
                Ok(received) if received == expected => {}
                Ok(received) => {
                    defmt::error!("round {}: got {:#04x}, expected {:#04x}", round, received, expected);
                    outcome = RoundOutcome::Mismatch { got: received, expected };
                }
                Err(_) => {
                    defmt::error!("round {}: timeout waiting for {:#04x} (link wired?)", round, expected);
                    outcome = RoundOutcome::Timeout { expected };
                    break;
                }
            }
        }
        let ok = matches!(outcome, RoundOutcome::Ok);
        stats.record(outcome);
        led.update(ok);
        if ok && round % 100 == 0 {
            defmt::info!("round {}: link ok", round);
        }
        round = round.wrapping_add(1);
        Timer::after_millis(ROUND_INTERVAL_MS).await;
    }
}
