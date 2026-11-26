//! PIO UART loopback test: our PIO transmitter feeds our PIO receiver.
//!
//!   GP2 (pin 4): CustomPioUartTx  (PIO0 / state machine 0)
//!   GP3 (pin 5): CustomPioUartRx  (PIO0 / state machine 1)
//!
//! Connect a jumper wire from GP2 to GP3. The program sends `AU` repeatedly and
//! logs (defmt) whether the receiver read the same bytes back.

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use embassy_executor::Spawner;
use embassy_rp::pio::Pio;
use embassy_time::{with_timeout, Duration, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::{Irqs, BAUD_RATE, SEND_INTERVAL_MS, TEST_MESSAGE};
use PicoPio::CustomPioUartRx::CustomPioUartRx;
use PicoPio::CustomPioUartTx::CustomPioUartTx;

/// A byte takes 10 bit times (about 87 us at 115200); allow far more than that.
const READ_TIMEOUT: Duration = Duration::from_millis(5);

#[embassy_executor::main]
async fn main(_spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());

    let Pio { mut common, sm0, sm1, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut pioTx = CustomPioUartTx::new(&mut common, sm0, peripherals.PIN_2, BAUD_RATE);
    let mut pioRx = CustomPioUartRx::new(&mut common, sm1, peripherals.PIN_3, BAUD_RATE);

    let mut round: u32 = 0;
    loop {
        pioTx.write(TEST_MESSAGE).await;

        let mut ok = true;
        for &expected in TEST_MESSAGE {
            match with_timeout(READ_TIMEOUT, pioRx.read()).await {
                Ok(received) if received == expected => {}
                Ok(received) => {
                    defmt::error!("round {}: got {:#04x}, expected {:#04x}", round, received, expected);
                    ok = false;
                }
                Err(_) => {
                    defmt::error!("round {}: timeout waiting for {:#04x} (GP2 wired to GP3?)", round, expected);
                    ok = false;
                    break;
                }
            }
        }
        if ok && round % 100 == 0 {
            defmt::info!("round {}: loopback ok", round);
        }
        round = round.wrapping_add(1);
        Timer::after_millis(SEND_INTERVAL_MS).await;
    }
}
