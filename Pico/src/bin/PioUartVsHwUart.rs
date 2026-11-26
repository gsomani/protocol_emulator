//! PIO UART against the Pico's own hardware UART (T4 without a USB-serial adapter).
//!
//!   GP2 (pin 4): CustomPioUartTx  (PIO0 / state machine 0)  --jumper-->  GP1 (pin 2): UART0 RX
//!   GP0 (pin 1): UART0 TX  --jumper-->  GP3 (pin 5): CustomPioUartRx  (PIO0 / state machine 1)
//!
//! Each round the PIO transmitter sends a 4-byte frame (see `Board::testFrame`).
//! UART0 receives every byte, checks it, and sends it back; the PIO receiver
//! checks what comes back. So real UART silicon decodes the PIO transmitter's
//! frames, and the PIO receiver decodes the real UART's frames, in the same
//! 8N1 format. Both ends share one chip and one clock, so this shows frame-format
//! compatibility, not tolerance to a different baud clock (T3 covers that against
//! the FPGA's 27 MHz clock).
//!
//! Result: a summary line once a second over USB serial (`/dev/ttyACM0`, works on
//! a Pico 2 W), plus the onboard LED on a Pico 2 (see `StatusLed`).

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use embassy_executor::Spawner;
use embassy_rp::pio::Pio;
use embassy_time::{with_timeout, Duration, Instant, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::{testFrame, Irqs, BAUD_RATE, BYTE_TIMEOUT_MS, ROUND_INTERVAL_MS};
use PicoPio::CustomPioUartRx::CustomPioUartRx;
use PicoPio::CustomPioUartTx::CustomPioUartTx;
use PicoPio::HwUart::newHwUart;
use PicoPio::RoundStats::{RoundOutcome, RoundStats};
use PicoPio::StatusLed::StatusLed;
use PicoPio::UsbLog::startUsbLog;

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);
    let mut stats = RoundStats::new("PioUartVsHwUart");
    let mut led = StatusLed::new(peripherals.PIN_25);

    let mut uart = newHwUart(peripherals.UART0, peripherals.PIN_0, peripherals.PIN_1);
    let Pio { mut common, sm0, sm1, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut pioTx = CustomPioUartTx::new(&mut common, sm0, peripherals.PIN_2, BAUD_RATE);
    let mut pioRx = CustomPioUartRx::new(&mut common, sm1, peripherals.PIN_3, BAUD_RATE);

    let mut round: u32 = 0;
    loop {
        // Drop anything left over from an earlier failed round.
        let mut stale = [0u8; 1];
        while uart.read_ready() {
            let _ = uart.blocking_read(&mut stale);
        }

        let frame = testFrame(round);
        pioTx.write(&frame).await;

        let mut outcome = RoundOutcome::Ok;
        for &expected in &frame {
            // 1. UART0 receives the byte the PIO transmitter sent (PIO -> hardware UART).
            let deadline = Instant::now() + Duration::from_millis(BYTE_TIMEOUT_MS);
            while !uart.read_ready() && Instant::now() < deadline {
                Timer::after_micros(20).await;
            }
            if !uart.read_ready() {
                defmt::error!("round {}: UART0 timeout waiting for {:#04x} (jumper GP2-GP1?)", round, expected);
                outcome = RoundOutcome::Timeout { expected };
                break;
            }
            let mut received = [0u8; 1];
            match uart.blocking_read(&mut received) {
                Ok(()) if received[0] == expected => {}
                Ok(()) => {
                    defmt::error!("round {}: UART0 got {:#04x}, expected {:#04x}", round, received[0], expected);
                    outcome = RoundOutcome::Mismatch { got: received[0], expected };
                    break;
                }
                Err(_) => {
                    defmt::error!("round {}: UART0 framing/overrun error reading {:#04x}", round, expected);
                    outcome = RoundOutcome::UartError { expected };
                    break;
                }
            }

            // 2. UART0 sends it back; the PIO receiver must see the same byte (hardware UART -> PIO).
            uart.blocking_write(&received).unwrap();
            uart.blocking_flush().unwrap();
            match with_timeout(Duration::from_millis(BYTE_TIMEOUT_MS), pioRx.read()).await {
                Ok(got) if got == expected => {}
                Ok(got) => {
                    defmt::error!("round {}: PIO RX got {:#04x}, expected {:#04x}", round, got, expected);
                    outcome = RoundOutcome::Mismatch { got, expected };
                    break;
                }
                Err(_) => {
                    defmt::error!("round {}: PIO RX timeout waiting for {:#04x} (jumper GP0-GP3?)", round, expected);
                    outcome = RoundOutcome::Timeout { expected };
                    break;
                }
            }
        }

        let ok = matches!(outcome, RoundOutcome::Ok);
        stats.record(outcome);
        led.update(ok);
        if ok && round % 100 == 0 {
            defmt::info!("round {}: PIO UART and hardware UART agree", round);
        }
        round = round.wrapping_add(1);
        Timer::after_millis(ROUND_INTERVAL_MS).await;
    }
}
