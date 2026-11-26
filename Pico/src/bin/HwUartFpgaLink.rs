//! Hardware UART0 link test (T3): the Pico's real UART against whatever echoes
//! on the other end, normally the FPGA running PIO UART programs.
//!
//!   GP0 (pin 1): UART0 TX -> FPGA PMOD J5 pin 5 (pmodRx)
//!   GP1 (pin 2): UART0 RX <- FPGA PMOD J5 pin 6 (pmodTx)
//!   GND         <-> J5 pin 3 or 4 (J5 pins 1-2 are +3V3 outputs: leave open)
//!
//! Each round sends a 4-byte frame (see `Board::testFrame`) and expects the same
//! bytes back. Real UART silicon accepting the FPGA's frames, and the FPGA's PIO
//! receiver accepting real UART frames, is the evidence that the PIO UART is a
//! normal 8N1 UART.
//!
//! Result: onboard LED steady = all rounds pass, blinking = a round failed
//! (see `StatusLed`); defmt logs the details when a probe is attached.

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use embassy_executor::Spawner;
use embassy_time::{Duration, Instant, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::{testFrame, BYTE_TIMEOUT_MS, SEND_INTERVAL_MS};
use PicoPio::HwUart::newHwUart;
use PicoPio::StatusLed::StatusLed;

#[embassy_executor::main]
async fn main(_spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    let mut led = StatusLed::new(peripherals.PIN_25);
    let mut uart = newHwUart(peripherals.UART0, peripherals.PIN_0, peripherals.PIN_1);

    let mut round: u32 = 0;
    loop {
        // Drop anything left over from an earlier failed round.
        let mut stale = [0u8; 1];
        while uart.read_ready() {
            let _ = uart.blocking_read(&mut stale);
        }

        let frame = testFrame(round);
        uart.blocking_write(&frame).unwrap();
        uart.blocking_flush().unwrap();

        let mut ok = true;
        for &expected in &frame {
            // Poll for one byte, giving up after BYTE_TIMEOUT_MS.
            let deadline = Instant::now() + Duration::from_millis(BYTE_TIMEOUT_MS);
            while !uart.read_ready() && Instant::now() < deadline {
                Timer::after_micros(20).await;
            }
            if !uart.read_ready() {
                defmt::error!("round {}: timeout waiting for {:#04x} (link wired?)", round, expected);
                ok = false;
                break;
            }
            let mut received = [0u8; 1];
            match uart.blocking_read(&mut received) {
                Ok(()) if received[0] == expected => {}
                Ok(()) => {
                    defmt::error!("round {}: got {:#04x}, expected {:#04x}", round, received[0], expected);
                    ok = false;
                }
                Err(_) => {
                    defmt::error!("round {}: UART error (framing/overrun) reading {:#04x}", round, expected);
                    ok = false;
                }
            }
        }
        led.update(ok);
        if ok && round % 100 == 0 {
            defmt::info!("round {}: hardware UART link ok", round);
        }
        round = round.wrapping_add(1);
        Timer::after_millis(SEND_INTERVAL_MS).await;
    }
}
