//! JTAG TAP emulator with the pins in PIO: the Pico is a JTAG device and the FPGA's PIO JTAG master
//! (`Pico/src/PioPrograms/Jtag.pio`, `Tools/PioJtag.py`) talks to it. The same TAP and the same wires as
//! `JtagTap.rs`, which does the pins in software and needs a TCK of about 6 kHz; this one runs at hundreds of kHz.
//!
//!   GP16 (pin 21): TCK <- FPGA pin L9 (J5 pin 5, PIO pad 0)
//!   GP18 (pin 24): TDI <- FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GP19 (pin 25): TMS <- FPGA pin N9 (J5 pin 7, PIO pad 2)
//!   GP20 (pin 26): TDO -> FPGA pin N7 (J5 pin 8, PIO pad 3)
//!   GND to GND. All 3.3 V.
//!
//! How the work is split:
//!   * `PioPrograms/JtagTap.pio` (one state machine at the system clock) puts the TDO word the CPU gave it on
//!     the pin at every falling edge of TCK, and pushes the TDI and TMS it sees at every rising edge.
//!   * Core 1 runs the TAP (`JtagTapCore.rs`) in a tight loop: take a TDI/TMS pair from the RX FIFO, step the
//!     TAP, push the TDO word for the next falling edge. It has the high phase of TCK for that: about 150 ns
//!     times the master's clock divider (1.2 us at a divider of 8). The loop runs from RAM, reads the FIFO
//!     registers directly and publishes its counters only when the bus is idle; measured on a Pico 2 (150 MHz)
//!     a step takes 39 cycles on average and 46 at most (0.26 and 0.31 us), reported in the second line below.
//!     Core 0 only prints the report, so USB never delays core 1.
//!
//! Use a master divider of 4 or more (`JtagPicoCheck.py --load --pio` loads 8, TCK 0.42 MHz). Measured: the check passed
//! 30 of 30 runs at each of 8 to 2 (TCK 1.69 MHz) and failed at 1.
//!
//! Result: two lines five times a second over USB serial (`/dev/ttyACM0`), the second the same as `JtagTap.rs`:
//!   JtagTapPio: step cycles max=<n> avg=<n> over <n> clocks
//!   JtagTap: clocks=<TCK clocks> resets=<entries into Test-Logic-Reset> irScans=<n> drScans=<n>
//!            irBits=<n> drBits=<n> lastIr=<hex> user=<hex> lastUserWrite=<hex>

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::sync::atomic::{AtomicU32, Ordering};

use cortex_m::peripheral::DWT;
use embassy_executor::Spawner;
use embassy_rp::gpio::Pull;
use embassy_rp::multicore::{spawn_core1, Stack};
use embassy_rp::pac;
use embassy_rp::pio::program::pio_file;
use embassy_rp::pio::{Config, Direction, Pio, ShiftDirection};
use embassy_time::{Duration, Ticker};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::Irqs;
use PicoPio::JtagTapCore::{Stats, Tap};
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const REPORT_INTERVAL_MS: u64 = 200;
const IDLE_POLLS_BEFORE_PUBLISH: u32 = 2000; // empty polls (about 10 us) before core 1 publishes its counters

static mut CORE1_STACK: Stack<4096> = Stack::new();

/// The counters, written by core 1 and read by the report task: separate words, published when the bus has been
/// idle for a while, so the report can lag a scan that is still running by a few clocks (the check reads it after).
static CLOCKS: AtomicU32 = AtomicU32::new(0);
static RESETS: AtomicU32 = AtomicU32::new(0);
static IR_SCANS: AtomicU32 = AtomicU32::new(0);
static DR_SCANS: AtomicU32 = AtomicU32::new(0);
static IR_BITS: AtomicU32 = AtomicU32::new(0);
static DR_BITS: AtomicU32 = AtomicU32::new(0);
static LAST_IR: AtomicU32 = AtomicU32::new(1);
static USER: AtomicU32 = AtomicU32::new(0);
static LAST_USER_WRITE: AtomicU32 = AtomicU32::new(0);
/// How long core 1 takes from reading a TDI/TMS pair to having the next TDO word in the TX FIFO, in CPU cycles
/// (the DWT cycle counter): the largest, the sum and the count of all steps, for the average.
static STEP_MAX: AtomicU32 = AtomicU32::new(0);
static STEP_SUM: AtomicU32 = AtomicU32::new(0);
static STEP_COUNT: AtomicU32 = AtomicU32::new(0);

fn publish(stats: &Stats, stepMax: u32, stepSum: u32, stepCount: u32) {
    CLOCKS.store(stats.clocks, Ordering::Relaxed);
    RESETS.store(stats.resets, Ordering::Relaxed);
    IR_SCANS.store(stats.irScans, Ordering::Relaxed);
    DR_SCANS.store(stats.drScans, Ordering::Relaxed);
    IR_BITS.store(stats.irBits, Ordering::Relaxed);
    DR_BITS.store(stats.drBits, Ordering::Relaxed);
    LAST_IR.store(stats.lastIr as u32, Ordering::Relaxed);
    USER.store(stats.user, Ordering::Relaxed);
    LAST_USER_WRITE.store(stats.lastUserWrite, Ordering::Relaxed);
    STEP_MAX.store(stepMax, Ordering::Relaxed);
    STEP_SUM.store(stepSum, Ordering::Relaxed);
    STEP_COUNT.store(stepCount, Ordering::Relaxed);
}

/// The TX word for the next falling edge: bit 0 the TDO level, bit 1 drive (1) or release (0).
#[inline(always)]
fn tdoWord(tap: &Tap) -> u32 {
    match tap.tdo() {
        Some(level) => 0b10 | level as u32,
        None => 0,
    }
}

/// Core 1's loop, run from RAM (`.data` is copied there at start-up) so that no step waits for a flash fetch, and
/// with the FIFO registers read directly (state machine 0 of PIO0), so that nothing in it calls code in flash.
/// Everything it uses is `#[inline(always)]`.
#[inline(never)]
#[link_section = ".data.jtagTapLoop"]
fn jtagTapLoop(mut tap: Tap) -> ! {
    let pio = pac::PIO0;
    let mut stepMax = 0u32;
    let mut stepSum = 0u32;
    let mut stepCount = 0u32;
    let mut idlePolls = 0u32;
    let mut published = true;
    loop {
        if pio.fstat().read().rxempty() & 1 != 0 {
            idlePolls = idlePolls.wrapping_add(1);
            if idlePolls == IDLE_POLLS_BEFORE_PUBLISH && !published {
                publish(&tap.stats, stepMax, stepSum, stepCount);
                published = true;
            }
            continue;
        }
        let pair = pio.rxf(0).read() >> 30; // bit 0 TDI, bit 1 TMS
        let started = DWT::cycle_count();
        tap.clock(pair & 1 != 0, pair & 2 != 0);
        pio.txf(0).write_value(tdoWord(&tap));
        let took = DWT::cycle_count().wrapping_sub(started);
        if took > stepMax {
            stepMax = took;
        }
        stepSum = stepSum.wrapping_add(took);
        stepCount = stepCount.wrapping_add(1);
        idlePolls = 0;
        published = false;
    }
}

/// Prints the counters five times a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        let count = STEP_COUNT.load(Ordering::Relaxed);
        usbPrintln!(
            "JtagTapPio: step cycles max={} avg={} over {} clocks",
            STEP_MAX.load(Ordering::Relaxed),
            if count > 0 { STEP_SUM.load(Ordering::Relaxed) / count } else { 0 },
            count
        );
        usbPrintln!(
            "JtagTap: clocks={} resets={} irScans={} drScans={} irBits={} drBits={} lastIr={:x} user={:08x} lastUserWrite={:08x}",
            CLOCKS.load(Ordering::Relaxed),
            RESETS.load(Ordering::Relaxed),
            IR_SCANS.load(Ordering::Relaxed),
            DR_SCANS.load(Ordering::Relaxed),
            IR_BITS.load(Ordering::Relaxed),
            DR_BITS.load(Ordering::Relaxed),
            LAST_IR.load(Ordering::Relaxed),
            USER.load(Ordering::Relaxed),
            LAST_USER_WRITE.load(Ordering::Relaxed)
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let Pio { mut common, mut sm0, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut tck = common.make_pio_pin(peripherals.PIN_16);
    let mut tdi = common.make_pio_pin(peripherals.PIN_18);
    let mut tms = common.make_pio_pin(peripherals.PIN_19);
    let mut tdo = common.make_pio_pin(peripherals.PIN_20);
    tck.set_pull(Pull::Up); // idle high, like the FPGA's pad
    tdi.set_pull(Pull::Up);
    tms.set_pull(Pull::Up);
    tdo.set_pull(Pull::Up); // released outside the shift states: reads 1

    let program = pio_file!("src/PioPrograms/JtagTap.pio", select_program("jtagTap"));
    let loadedProgram = common.load_program(&program.program);
    let mut config = Config::default();
    config.use_program(&loadedProgram, &[]);
    config.set_in_pins(&[&tdi, &tms]); // TDI is bit 0, TMS bit 1 of `in pins, 2`
    config.set_out_pins(&[&tdo]);
    config.shift_in.direction = ShiftDirection::Right;
    config.shift_in.auto_fill = true;
    config.shift_in.threshold = 2;
    config.shift_out.direction = ShiftDirection::Right; // bit 0 first: level, then direction
    config.shift_out.auto_fill = false;
    config.clock_divider_x256 = 256; // divider 1: the system clock
    sm0.set_config(&config);
    sm0.set_pin_dirs(Direction::In, &[&tck, &tdi, &tms, &tdo]);

    // TCK idles high; the first falling edge needs a TDO word already waiting (released: the TAP starts in reset)
    let tap = Tap::new();
    sm0.tx().push(tdoWord(&tap));
    sm0.set_enable(true);

    usbPrintln!("JtagTapPio: TCK GP16, TDI GP18, TMS GP19, TDO GP20, TAP on core 1");
    spawner.spawn(reportTask().unwrap());

    // core 1: the TAP, one step per TCK clock; its own cycle counter measures the steps
    spawn_core1(peripherals.CORE1, unsafe { &mut *core::ptr::addr_of_mut!(CORE1_STACK) }, move || -> ! {
        let mut core = unsafe { cortex_m::Peripherals::steal() };
        core.DCB.enable_trace();
        core.DWT.enable_cycle_counter();
        jtagTapLoop(tap)
    });

    let _stateMachine = sm0; // stays configured and running; never dropped
    core::future::pending::<()>().await
}
