//! PS/2 keyboard emulator: the Pico is a PS/2 device (bit-banged on two GPIOs) and the FPGA's
//! PIO PS/2 host (`Pico/src/PioPrograms/Ps2.pio`, `Tools/PioPs2.py`) talks to it.
//!
//!   GP16 (pin 21): PS/2 CLK  <-> FPGA pin L9 (J5 pin 5, PIO pad 0)
//!   GP18 (pin 24): PS/2 DATA <-> FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GND to GND. Both sides are 3.3 V (the lines are open drain with pull-ups; the Pico's and
//!   the FPGA pad's weak internal pull-ups are on, which is enough at 12.5 kHz).
//!   These are the same two wires as the SPI test (T6: MOSI and SCK), so that wiring can stay;
//!   the MISO wire (GP19) is not used, and nothing drives GP19 or GP17 here.
//!
//! It behaves like a keyboard that has been reset (a real one sends AA first; this one waits for
//! the host). The clock is 12.5 kHz (40 us low, 40 us high). Commands from the host, each
//! answered about a millisecond later:
//!   FF reset            -> FA AA
//!   ED set LEDs         -> FA, then the next byte (the LED mask) -> FA
//!   EE echo             -> EE
//!   F2 identify         -> FA AB 83
//!   F4 enable reporting -> FA, then the scan codes 1C F0 1C E0 75 E0 F0 75 (A, then Up)
//!   a byte with bad parity -> FE (resend)
//!   anything else       -> FA
//! `Ps2DeviceModel` in `Fpga/Sim` does the same in simulation.
//!
//! The host starts a send by holding CLK low for at least 100 us, pulling DATA low and releasing
//! CLK; the device then clocks in 8 data bits, the parity bit and the stop bit and acknowledges
//! with DATA low and one more clock pulse. The device does not give way if the host starts a send
//! while the device is sending a byte (the FPGA's test tool never does that).
//!
//! Result: a line five times a second over USB serial (`/dev/ttyACM0`):
//!   Ps2Device: rx=<bytes received from the host> last=<hex of the last 16, oldest first>
//!              parityErrors=<n> sent=<bytes sent to the host> inhibits=<clock inhibits seen>

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::cell::RefCell;

use embassy_executor::Spawner;
use embassy_rp::gpio::{Flex, Pull};
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::blocking_mutex::Mutex;
use embassy_time::{Duration, Instant, Ticker, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::REPORT_INTERVAL_MS;
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const WINDOW_LEN: usize = 16;
const QUEUE_LEN: usize = 32;
const HALF_US: u64 = 40; // clock low time and high time: 12.5 kHz
const POLL_US: u64 = 5;
const INHIBIT_MIN_US: u64 = 80; // the host holds the clock low for 100 us or more; 80 allows for polling
const REPLY_DELAY_US: u64 = 1000;
const BYTE_GAP_US: u64 = 300;

const SCAN_CODES: [u8; 8] = [0x1C, 0xF0, 0x1C, 0xE0, 0x75, 0xE0, 0xF0, 0x75];

/// What the report task prints.
struct Stats {
    received: u32,
    window: [u8; WINDOW_LEN],
    parityErrors: u32,
    sent: u32,
    inhibits: u32,
}

static STATS: Mutex<CriticalSectionRawMutex, RefCell<Stats>> =
    Mutex::new(RefCell::new(Stats { received: 0, window: [0; WINDOW_LEN], parityErrors: 0, sent: 0, inhibits: 0 }));

/// One open-drain line: pulled low or released (the pull-up does the rest).
struct Line<'d> {
    pin: Flex<'d>,
}

impl<'d> Line<'d> {
    fn new(pin: Flex<'d>) -> Self {
        let mut line = Line { pin };
        line.pin.set_pull(Pull::Up);
        line.release();
        line
    }

    fn pullLow(&mut self) {
        self.pin.set_low();
        self.pin.set_as_output();
    }

    fn release(&mut self) {
        self.pin.set_as_input();
    }

    fn set(&mut self, high: bool) {
        if high {
            self.release();
        } else {
            self.pullLow();
        }
    }

    fn isLow(&mut self) -> bool {
        self.pin.is_low()
    }
}

/// Odd parity bit: the number of ones in the byte plus this bit is odd.
fn oddParityBit(byte: u8) -> bool {
    byte.count_ones() % 2 == 0
}

struct Keyboard<'d> {
    clk: Line<'d>,
    data: Line<'d>,
    queue: [u8; QUEUE_LEN],
    head: usize,
    tail: usize,
    ledNext: bool,
    firstOfReply: bool,
}

impl<'d> Keyboard<'d> {
    fn new(clk: Line<'d>, data: Line<'d>) -> Self {
        Keyboard { clk, data, queue: [0; QUEUE_LEN], head: 0, tail: 0, ledNext: false, firstOfReply: false }
    }

    fn push(&mut self, byte: u8) {
        self.queue[self.tail % QUEUE_LEN] = byte;
        self.tail += 1;
    }

    fn queueEmpty(&self) -> bool {
        self.head == self.tail
    }

    /// One frame to the host: start, 8 data bits LSB first, odd parity, stop.
    async fn sendFrame(&mut self, byte: u8) {
        let bits: u16 = ((byte as u16) << 1) | ((oddParityBit(byte) as u16) << 9) | (1 << 10);
        for index in 0..11 {
            self.data.set(bits >> index & 1 == 1);
            Timer::after_micros(HALF_US / 2).await;
            self.clk.pullLow();
            Timer::after_micros(HALF_US).await;
            self.clk.release();
            Timer::after_micros(HALF_US / 2).await;
        }
        self.data.release();
        STATS.lock(|stats| stats.borrow_mut().sent += 1);
    }

    /// A byte from the host: the host has released CLK with DATA low. Returns after the acknowledge.
    async fn receiveFromHost(&mut self) {
        let mut byte = 0u8;
        let mut parity = false;
        let mut stop = false;
        for index in 0..10 {
            self.clk.pullLow();
            Timer::after_micros(HALF_US).await;
            let bit = !self.data.isLow(); // sampled at the end of the low phase, as the device reads on the rising edge
            match index {
                0..=7 => byte |= (bit as u8) << index,
                8 => parity = bit,
                _ => stop = bit,
            }
            self.clk.release();
            Timer::after_micros(HALF_US).await;
        }
        self.data.pullLow(); // acknowledge
        Timer::after_micros(POLL_US).await;
        self.clk.pullLow();
        Timer::after_micros(HALF_US).await;
        self.clk.release();
        self.data.release();

        let bad = (byte.count_ones() % 2 == 1) == parity || !stop; // odd parity: ones in data + parity bit must be odd
        STATS.lock(|stats| {
            let mut stats = stats.borrow_mut();
            // keep the last WINDOW_LEN bytes in order: shift left and append
            stats.window.copy_within(1.., 0);
            stats.window[WINDOW_LEN - 1] = byte;
            stats.received += 1;
            if bad {
                stats.parityErrors += 1;
            }
        });
        self.reply(byte, bad);
    }

    fn reply(&mut self, byte: u8, bad: bool) {
        self.firstOfReply = true;
        if bad {
            self.push(0xFE);
        } else if self.ledNext {
            self.ledNext = false;
            self.push(0xFA);
        } else {
            match byte {
                0xFF => {
                    self.push(0xFA);
                    self.push(0xAA);
                }
                0xED => {
                    self.push(0xFA);
                    self.ledNext = true;
                }
                0xEE => self.push(0xEE),
                0xF2 => {
                    self.push(0xFA);
                    self.push(0xAB);
                    self.push(0x83);
                }
                0xF4 => {
                    self.push(0xFA);
                    for code in SCAN_CODES {
                        self.push(code);
                    }
                }
                _ => self.push(0xFA),
            }
        }
    }

    /// Serves forever: a host send request wins, otherwise queued reply bytes go out when the bus is idle.
    async fn run(&mut self) -> ! {
        loop {
            if self.clk.isLow() {
                let start = Instant::now();
                while self.clk.isLow() {
                    Timer::after_micros(POLL_US).await;
                }
                let held = Instant::now() - start;
                if held.as_micros() >= INHIBIT_MIN_US {
                    STATS.lock(|stats| stats.borrow_mut().inhibits += 1);
                    if self.data.isLow() {
                        self.receiveFromHost().await;
                    }
                }
            } else if !self.queueEmpty() {
                Timer::after_micros(if self.firstOfReply { REPLY_DELAY_US } else { BYTE_GAP_US }).await;
                if !self.clk.isLow() && !self.data.isLow() {
                    self.firstOfReply = false;
                    let byte = self.queue[self.head % QUEUE_LEN];
                    self.head += 1;
                    self.sendFrame(byte).await;
                }
            } else {
                Timer::after_micros(POLL_US).await;
            }
        }
    }
}

/// Prints the counters five times a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        let (received, window, parityErrors, sent, inhibits) = STATS.lock(|stats| {
            let stats = stats.borrow();
            (stats.received, stats.window, stats.parityErrors, stats.sent, stats.inhibits)
        });
        usbPrintln!(
            "Ps2Device: rx={} last={:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x} parityErrors={} sent={} inhibits={}",
            received,
            window[0], window[1], window[2], window[3], window[4], window[5], window[6], window[7],
            window[8], window[9], window[10], window[11], window[12], window[13], window[14], window[15],
            parityErrors,
            sent,
            inhibits
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let clk = Line::new(Flex::new(peripherals.PIN_16));
    let data = Line::new(Flex::new(peripherals.PIN_18));
    let mut keyboard = Keyboard::new(clk, data);

    usbPrintln!("Ps2Device: CLK GP16, DATA GP18");
    spawner.spawn(reportTask().unwrap());
    keyboard.run().await
}
