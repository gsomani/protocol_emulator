//! Pass/fail indicator on the onboard LED (GP25 on a Pico 2).
//!
//! * off: no round has finished yet
//! * steady on: every round so far passed
//! * blinking (2 Hz): at least one round failed (sticky until reset)
//!
//! A Pico 2 W has no LED on GP25 (its LED sits behind the wireless chip), so
//! on that board this indicator does nothing visible; use defmt output instead.

use embassy_rp::Peri;
use embassy_rp::gpio::{Level, Output};
use embassy_rp::peripherals::PIN_25;
use embassy_time::Instant;

/// Half period of the failure blink, in milliseconds.
const BLINK_HALF_PERIOD_MS: u64 = 250;

/// Onboard LED showing the outcome of the test rounds.
pub struct StatusLed<'d> {
    led: Output<'d>,
    failed: bool,
}

impl<'d> StatusLed<'d> {
    /// Takes GP25 and starts with the LED off.
    pub fn new(pin: Peri<'d, PIN_25>) -> Self {
        Self { led: Output::new(pin, Level::Low), failed: false }
    }

    /// Records the outcome of one round and updates the LED.
    pub fn update(&mut self, roundOk: bool) {
        if !roundOk {
            self.failed = true;
        }
        let on = if self.failed {
            (Instant::now().as_millis() / BLINK_HALF_PERIOD_MS) % 2 == 0
        } else {
            true
        };
        self.led.set_level(if on { Level::High } else { Level::Low });
    }

    /// True once any round has failed.
    pub fn hasFailed(&self) -> bool {
        self.failed
    }
}
