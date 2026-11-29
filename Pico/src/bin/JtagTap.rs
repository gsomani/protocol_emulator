//! JTAG TAP emulator: the Pico is a JTAG device (bit-banged on four GPIOs) and the FPGA's PIO
//! JTAG master (`Pico/src/PioPrograms/Jtag.pio`, `Tools/PioJtag.py`) talks to it.
//!
//!   GP16 (pin 21): TCK <- FPGA pin L9 (J5 pin 5, PIO pad 0)
//!   GP18 (pin 24): TDI <- FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GP19 (pin 25): TMS <- FPGA pin N9 (J5 pin 7, PIO pad 2)
//!   GP20 (pin 26): TDO -> FPGA pin N7 (J5 pin 8, PIO pad 3)
//!   GND to GND. All 3.3 V. The first three are the wires of the SPI test (T9: MOSI, SCK, MISO)
//!   and the PS/2 test (T10), so that wiring can stay; TDO is one extra wire.
//!
//! The TAP is the one in `Fpga/Sim/JtagTapModel.sv`: the 16-state controller, a 4-bit instruction
//! register that captures 0001, and IR 1 IDCODE (0x1BA00477, selected by reset), IR 2 USER (a 32-bit
//! scratch register that captures its value and takes the shifted-in value on Update-DR), any
//! other IR BYPASS (1 bit, captures 0). TDI and TMS are sampled when TCK is seen high, TDO is set when
//! TCK is seen low and released outside the shift states (the FPGA pad's pull-up reads it as 1).
//!
//! It is bit-banged with level waits, so the FPGA's TCK has to be slow: the master samples TDO two
//! PIO cycles after the falling edge, which leaves the Pico about two cycles to answer. Load the
//! program with a clock divider of 512 or more (6.6 kHz TCK; `JtagPicoCheck.py --load` does).
//!
//! Result: a line five times a second over USB serial (`/dev/ttyACM0`):
//!   JtagTap: clocks=<TCK clocks> resets=<entries into Test-Logic-Reset> irScans=<n> drScans=<n>
//!            irBits=<n> drBits=<n> lastIr=<hex> user=<hex> lastUserWrite=<hex>

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::cell::RefCell;

use embassy_executor::Spawner;
use embassy_rp::bind_interrupts;
use embassy_rp::gpio::{self, Flex, Input, Pull};
use embassy_rp::peripherals::PIN_16;
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::blocking_mutex::Mutex;
use embassy_time::{Duration, Ticker};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

bind_interrupts!(struct Irqs {
    IO_IRQ_BANK0 => gpio::InterruptHandler<PIN_16>;
});

const IDCODE: u32 = 0x1BA0_0477;
const INSTR_IDCODE: u8 = 0x1;
const INSTR_USER: u8 = 0x2;
const REPORT_INTERVAL_MS: u64 = 200;

#[derive(Clone, Copy, PartialEq, Eq)]
enum State {
    Reset,
    Idle,
    DrSelect,
    DrCapture,
    DrShift,
    DrExit1,
    DrPause,
    DrExit2,
    DrUpdate,
    IrSelect,
    IrCapture,
    IrShift,
    IrExit1,
    IrPause,
    IrExit2,
    IrUpdate,
}

fn nextState(state: State, tms: bool) -> State {
    use State::*;
    match (state, tms) {
        (Reset, false) => Idle,
        (Reset, true) => Reset,
        (Idle, false) => Idle,
        (Idle, true) => DrSelect,
        (DrSelect, false) => DrCapture,
        (DrSelect, true) => IrSelect,
        (DrCapture, false) | (DrShift, false) | (DrExit2, false) => DrShift,
        (DrCapture, true) | (DrShift, true) => DrExit1,
        (DrExit1, false) | (DrPause, false) => DrPause,
        (DrExit1, true) | (DrExit2, true) => DrUpdate,
        (DrPause, true) => DrExit2,
        (IrSelect, false) => IrCapture,
        (IrSelect, true) => Reset,
        (IrCapture, false) | (IrShift, false) | (IrExit2, false) => IrShift,
        (IrCapture, true) | (IrShift, true) => IrExit1,
        (IrExit1, false) | (IrPause, false) => IrPause,
        (IrExit1, true) | (IrExit2, true) => IrUpdate,
        (IrPause, true) => IrExit2,
        (DrUpdate, false) | (IrUpdate, false) => Idle,
        (DrUpdate, true) | (IrUpdate, true) => DrSelect,
    }
}

/// What the report task prints.
#[derive(Clone, Copy)]
struct Stats {
    clocks: u32,
    resets: u32,
    irScans: u32,
    drScans: u32,
    irBits: u32,
    drBits: u32,
    lastIr: u8,
    user: u32,
    lastUserWrite: u32,
}

static STATS: Mutex<CriticalSectionRawMutex, RefCell<Stats>> = Mutex::new(RefCell::new(Stats {
    clocks: 0,
    resets: 0,
    irScans: 0,
    drScans: 0,
    irBits: 0,
    drBits: 0,
    lastIr: INSTR_IDCODE,
    user: 0,
    lastUserWrite: 0,
}));

struct Tap {
    state: State,
    ir: u8,
    irShift: u8,
    drShift: u32,
    bypass: bool,
}

impl Tap {
    fn new() -> Self {
        Tap { state: State::Reset, ir: INSTR_IDCODE, irShift: 0, drShift: 0, bypass: false }
    }

    fn drIs32(&self) -> bool {
        self.ir == INSTR_IDCODE || self.ir == INSTR_USER
    }

    /// The TDO level for the current state, or None when TDO is released.
    fn tdo(&self) -> Option<bool> {
        match self.state {
            State::DrShift => Some(if self.drIs32() { self.drShift & 1 == 1 } else { self.bypass }),
            State::IrShift => Some(self.irShift & 1 == 1),
            _ => None,
        }
    }

    /// One rising edge of TCK: the actions of the state the TAP is in, then the move.
    fn clock(&mut self, tdi: bool, tms: bool) {
        STATS.lock(|stats| {
            let mut stats = stats.borrow_mut();
            stats.clocks += 1;
            match self.state {
                State::DrCapture => {
                    if self.ir == INSTR_IDCODE {
                        self.drShift = IDCODE;
                    } else if self.ir == INSTR_USER {
                        self.drShift = stats.user;
                    } else {
                        self.bypass = false;
                    }
                }
                State::DrShift => {
                    stats.drBits += 1;
                    if self.drIs32() {
                        self.drShift = (self.drShift >> 1) | ((tdi as u32) << 31);
                    } else {
                        self.bypass = tdi;
                    }
                }
                State::DrUpdate => {
                    stats.drScans += 1;
                    if self.ir == INSTR_USER {
                        stats.user = self.drShift;
                        stats.lastUserWrite = self.drShift;
                    }
                }
                State::IrCapture => self.irShift = 0b0001,
                State::IrShift => {
                    stats.irBits += 1;
                    self.irShift = (self.irShift >> 1) | ((tdi as u8) << 3);
                }
                State::IrUpdate => {
                    stats.irScans += 1;
                    self.ir = self.irShift;
                    stats.lastIr = self.irShift;
                }
                _ => {}
            }
            let previous = self.state;
            self.state = nextState(self.state, tms);
            if self.state == State::Reset {
                self.ir = INSTR_IDCODE; // reset selects IDCODE
                if previous != State::Reset {
                    stats.resets += 1;
                }
            }
        });
    }
}

/// Prints the counters five times a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        let s = STATS.lock(|stats| *stats.borrow());
        usbPrintln!(
            "JtagTap: clocks={} resets={} irScans={} drScans={} irBits={} drBits={} lastIr={:x} user={:08x} lastUserWrite={:08x}",
            s.clocks,
            s.resets,
            s.irScans,
            s.drScans,
            s.irBits,
            s.drBits,
            s.lastIr,
            s.user,
            s.lastUserWrite
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let mut tck = Input::new_async(peripherals.PIN_16, Irqs, Pull::Up);
    let tdi = Input::new(peripherals.PIN_18, Pull::Up);
    let tms = Input::new(peripherals.PIN_19, Pull::Up);
    let mut tdo = Flex::new(peripherals.PIN_20);
    tdo.set_pull(Pull::Up);
    tdo.set_as_input();

    usbPrintln!("JtagTap: TCK GP16, TDI GP18, TMS GP19, TDO GP20");
    spawner.spawn(reportTask().unwrap());

    let mut tap = Tap::new();
    loop {
        // level waits, not edge waits: a slow wake-up cannot miss the edge, the level is still there
        tck.wait_for_low().await;
        match tap.tdo() {
            Some(level) => {
                tdo.set_level(level.into());
                tdo.set_as_output();
            }
            None => tdo.set_as_input(),
        }
        tck.wait_for_high().await;
        tap.clock(tdi.is_high(), tms.is_high());
    }
}
