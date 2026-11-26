//! Counts the outcome of test rounds, prints failures as they happen and a
//! one-line summary once a second over the USB serial port (see `UsbLog`).

use embassy_time::{Duration, Instant};

use crate::usbPrintln;

/// How often the summary line is printed.
const REPORT_INTERVAL: Duration = Duration::from_secs(1);

/// Failure details are printed individually for the first few failures only.
const MAX_DETAILED_FAILURES: u32 = 20;

/// Outcome of one round.
#[derive(Clone, Copy)]
pub enum RoundOutcome {
    Ok,
    /// A byte did not arrive in time (link not wired, or the far end is silent).
    Timeout { expected: u8 },
    /// A byte arrived with the wrong value.
    Mismatch { got: u8, expected: u8 },
    /// The UART reported a framing or overrun error.
    UartError { expected: u8 },
}

/// Running totals for one test binary.
pub struct RoundStats {
    name: &'static str,
    rounds: u32,
    passed: u32,
    timeouts: u32,
    mismatches: u32,
    uartErrors: u32,
    nextReport: Instant,
}

impl RoundStats {
    pub fn new(name: &'static str) -> Self {
        Self {
            name,
            rounds: 0,
            passed: 0,
            timeouts: 0,
            mismatches: 0,
            uartErrors: 0,
            nextReport: Instant::now() + REPORT_INTERVAL,
        }
    }

    /// True while every round so far has passed.
    pub fn allPassed(&self) -> bool {
        self.rounds == self.passed
    }

    /// Records one round and prints the summary when it is due.
    pub fn record(&mut self, outcome: RoundOutcome) {
        let round = self.rounds;
        self.rounds += 1;
        let failures = self.rounds - self.passed - 1; // failures before this round
        let detailed = failures < MAX_DETAILED_FAILURES;
        match outcome {
            RoundOutcome::Ok => self.passed += 1,
            RoundOutcome::Timeout { expected } => {
                self.timeouts += 1;
                if detailed {
                    usbPrintln!("round {}: timeout waiting for {:#04x} (check wiring and the far end)", round, expected);
                }
            }
            RoundOutcome::Mismatch { got, expected } => {
                self.mismatches += 1;
                if detailed {
                    usbPrintln!("round {}: got {:#04x}, expected {:#04x}", round, got, expected);
                }
            }
            RoundOutcome::UartError { expected } => {
                self.uartErrors += 1;
                if detailed {
                    usbPrintln!("round {}: UART framing/overrun error reading {:#04x}", round, expected);
                }
            }
        }
        if Instant::now() >= self.nextReport {
            self.nextReport = Instant::now() + REPORT_INTERVAL;
            self.report();
        }
    }

    fn report(&self) {
        let verdict = if self.rounds == 0 {
            "NO ROUNDS"
        } else if self.allPassed() {
            "PASS"
        } else {
            "FAIL"
        };
        usbPrintln!(
            "{}: {} rounds={} pass={} fail={} (timeout={} mismatch={} uartError={})",
            self.name,
            verdict,
            self.rounds,
            self.passed,
            self.rounds - self.passed,
            self.timeouts,
            self.mismatches,
            self.uartErrors
        );
    }
}
