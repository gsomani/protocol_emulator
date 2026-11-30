//! PIO UART link test against the FPGA, on the shared wires: our PIO transmitter and receiver on one Pico, talking to
//! the FPGA's PIO UART echo design (`make prog`, T2).
//!
//!   GP16 (pin 21): CustomPioUartTx (PIO0 / state machine 0) -> FPGA pin L9 (J5 pin 5, pmodRx)
//!   GP18 (pin 24): CustomPioUartRx (PIO0 / state machine 1) <- FPGA pin N8 (J5 pin 6, pmodTx)
//!   GND to GND. All 3.3 V.
//!
//! The same test as `PioUartLoopback` with the FPGA as the far end (T2), but on the pins that the SPI, PS/2, I2C, JTAG and
//! SWD tests use as well, so the wiring does not change between tests. (`PioUartLoopback` stays on GP2 and GP3, for the
//! Pico-alone jumper baseline and the laptop adapter test, T4. The hardware-UART test, T3, cannot use this pair: UART0 has
//! its TX on GP16 but its RX on GP17, not GP18.)
//!
//! Each round sends a 4-byte frame (see `Board::testFrame`) and checks that the same bytes come back. Result: a summary
//! line once a second over USB serial (`/dev/ttyACM0`), plus the onboard LED (steady = all rounds pass, blinking = a round
//! failed, see `StatusLed`).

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
    let mut stats = RoundStats::new("PioUartFpgaLink");
    let mut led = StatusLed::new(peripherals.PIN_25);

    let Pio { mut common, sm0, sm1, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut pioTx = CustomPioUartTx::new(&mut common, sm0, peripherals.PIN_16, BAUD_RATE);
    let mut pioRx = CustomPioUartRx::new(&mut common, sm1, peripherals.PIN_18, BAUD_RATE);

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
                    defmt::error!("round {}: timeout waiting for {:#04x} (FPGA running `make prog`, wired?)", round, expected);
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
