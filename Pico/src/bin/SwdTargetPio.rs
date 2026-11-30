//! SWD target emulator with the pins in PIO: the Pico is a multidrop SWD debug port and the FPGA's PIO SWD master
//! (`Pico/src/PioPrograms/Swd.pio`, `Tools/PioSwd.py`) talks to it.
//!
//!   GP16 (pin 21): SWCLK <- FPGA pin L9 (J5 pin 5, PIO pad 0)
//!   GP18 (pin 24): SWDIO <-> FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GND to GND. All 3.3 V; both ends have a pull-up on SWDIO. These are the wires of the JTAG emulator
//!   (`JtagTapPio`: TCK and TDI) and of the SPI and PS/2 tests, so that wiring can stay; GP19 and GP20 are not used.
//!
//! How the work is split (the same as `JtagTapPio`):
//!   * `PioPrograms/SwdTarget.pio` (one state machine at the system clock) samples SWDIO at every rising edge of
//!     SWCLK, pushes the sample, waits for the CPU's answer and drives or releases SWDIO with it.
//!   * Core 1 runs the target (`SwdTargetCore.rs`, a port of `Fpga/Sim/SwdTargetModel.sv`) in a tight loop from RAM:
//!     take a sample from the RX FIFO, step the target, push what to drive after that edge. The acknowledge and the
//!     data are chosen there, so they can depend on the request. Core 0 only prints the report.
//!
//! The target answers WAIT to the first register request after each selection, then OK (the simulation model does
//! the same), so every run of the check exercises the master's WAIT handling. It is selected by TARGETSEL 0x01002927
//! (the RP2040's core 0 ID); `SwdPicoCheck.py` finds it with that ID and `SwdTargetCheck.py` is the exact script of
//! the simulation testbench with the Pico's own counters compared afterwards.
//!
//! Measured on a Pico 2 (150 MHz): a step takes 41 cycles on average and 100 at most (0.27 and 0.67 us); the check passed
//! 30 of 30 runs at each master divider from 8 to 3 (SWCLK 1.0 MHz) and failed at 2 (1.5 MHz) and 1.
//!
//! Result: two lines five times a second over USB serial (`/dev/ttyACM0`):
//!   SwdTargetPio: step cycles max=<n> avg=<n> over <n> clocks
//!   SwdTarget: clocks=<n> resets=<n> badRequests=<n> tsels=<n> selected=<0|1> requests=<n> waits=<n> oks=<n>
//!              dataParityErrors=<n> ctrlStat=<hex> select=<hex> lastWriteData=<hex>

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
use PicoPio::SwdTargetCore::{Stats, Target};
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const REPORT_INTERVAL_MS: u64 = 200;
const IDLE_POLLS_BEFORE_PUBLISH: u32 = 2000; // empty polls (about 10 us) before core 1 publishes its counters
const WAIT_FIRST: u32 = 1; // WAITs after each selection

static mut CORE1_STACK: Stack<4096> = Stack::new();

/// The counters, written by core 1 and read by the report task: separate words, published when the bus has been
/// idle for a while, so the report can lag a transfer that is still running (the check reads it after).
static CLOCKS: AtomicU32 = AtomicU32::new(0);
static RESETS: AtomicU32 = AtomicU32::new(0);
static BAD_REQUESTS: AtomicU32 = AtomicU32::new(0);
static TSELS: AtomicU32 = AtomicU32::new(0);
static SELECTED: AtomicU32 = AtomicU32::new(0);
static REQUESTS: AtomicU32 = AtomicU32::new(0);
static WAITS: AtomicU32 = AtomicU32::new(0);
static OKS: AtomicU32 = AtomicU32::new(0);
static DATA_PARITY_ERRORS: AtomicU32 = AtomicU32::new(0);
static CTRL_STAT: AtomicU32 = AtomicU32::new(0);
static SELECT: AtomicU32 = AtomicU32::new(0);
static LAST_WRITE_DATA: AtomicU32 = AtomicU32::new(0);
/// How long core 1 takes from reading a sample to having the answer in the TX FIFO, in CPU cycles (the DWT cycle
/// counter): the largest, the sum and the count of all steps, for the average.
static STEP_MAX: AtomicU32 = AtomicU32::new(0);
static STEP_SUM: AtomicU32 = AtomicU32::new(0);
static STEP_COUNT: AtomicU32 = AtomicU32::new(0);

fn publish(stats: &Stats, stepMax: u32, stepSum: u32, stepCount: u32) {
    CLOCKS.store(stats.clocks, Ordering::Relaxed);
    RESETS.store(stats.resets, Ordering::Relaxed);
    BAD_REQUESTS.store(stats.badRequests, Ordering::Relaxed);
    TSELS.store(stats.tsels, Ordering::Relaxed);
    SELECTED.store(stats.selected as u32, Ordering::Relaxed);
    REQUESTS.store(stats.requests, Ordering::Relaxed);
    WAITS.store(stats.waits, Ordering::Relaxed);
    OKS.store(stats.oks, Ordering::Relaxed);
    DATA_PARITY_ERRORS.store(stats.dataParityErrors, Ordering::Relaxed);
    CTRL_STAT.store(stats.ctrlStat, Ordering::Relaxed);
    SELECT.store(stats.select, Ordering::Relaxed);
    LAST_WRITE_DATA.store(stats.lastWriteData, Ordering::Relaxed);
    STEP_MAX.store(stepMax, Ordering::Relaxed);
    STEP_SUM.store(stepSum, Ordering::Relaxed);
    STEP_COUNT.store(stepCount, Ordering::Relaxed);
}

/// Core 1's loop, run from RAM (`.data` is copied there at start-up) so that no step waits for a flash fetch, and
/// with the FIFO registers read directly (state machine 0 of PIO0), so that nothing in it calls code in flash.
/// Everything it uses is `#[inline(always)]`.
#[inline(never)]
#[link_section = ".data.swdTargetLoop"]
fn swdTargetLoop(mut target: Target) -> ! {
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
                publish(&target.stats, stepMax, stepSum, stepCount);
                published = true;
            }
            continue;
        }
        let sample = pio.rxf(0).read() >> 31 != 0;
        let started = DWT::cycle_count();
        let drive = target.step(sample);
        pio.txf(0).write_value(drive.enable as u32 * 2 + drive.level as u32); // bit 1 drive, bit 0 level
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
            "SwdTargetPio: step cycles max={} avg={} over {} clocks",
            STEP_MAX.load(Ordering::Relaxed),
            if count > 0 { STEP_SUM.load(Ordering::Relaxed) / count } else { 0 },
            count
        );
        usbPrintln!(
            "SwdTarget: clocks={} resets={} badRequests={} tsels={} selected={} requests={} waits={} oks={} dataParityErrors={} ctrlStat={:08x} select={:08x} lastWriteData={:08x}",
            CLOCKS.load(Ordering::Relaxed),
            RESETS.load(Ordering::Relaxed),
            BAD_REQUESTS.load(Ordering::Relaxed),
            TSELS.load(Ordering::Relaxed),
            SELECTED.load(Ordering::Relaxed),
            REQUESTS.load(Ordering::Relaxed),
            WAITS.load(Ordering::Relaxed),
            OKS.load(Ordering::Relaxed),
            DATA_PARITY_ERRORS.load(Ordering::Relaxed),
            CTRL_STAT.load(Ordering::Relaxed),
            SELECT.load(Ordering::Relaxed),
            LAST_WRITE_DATA.load(Ordering::Relaxed)
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let Pio { mut common, mut sm0, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut swclk = common.make_pio_pin(peripherals.PIN_16);
    let mut swdio = common.make_pio_pin(peripherals.PIN_18);
    swclk.set_pull(Pull::Up); // idle high, like the FPGA's pad
    swdio.set_pull(Pull::Up); // released outside the target's turns: reads 1

    let program = pio_file!("src/PioPrograms/SwdTarget.pio", select_program("swdTarget"));
    let loadedProgram = common.load_program(&program.program);
    let mut config = Config::default();
    config.use_program(&loadedProgram, &[]);
    config.set_in_pins(&[&swdio]);
    config.set_out_pins(&[&swdio]);
    config.shift_in.direction = ShiftDirection::Right; // the sample ends up in bit 31
    config.shift_in.auto_fill = true;
    config.shift_in.threshold = 1;
    config.shift_out.direction = ShiftDirection::Right; // bit 0 first: level, then direction
    config.shift_out.auto_fill = false;
    config.clock_divider_x256 = 256; // divider 1: the system clock
    sm0.set_config(&config);
    sm0.set_pin_dirs(Direction::In, &[&swclk, &swdio]);
    sm0.set_enable(true);

    usbPrintln!("SwdTargetPio: SWCLK GP16, SWDIO GP18, target on core 1");
    spawner.spawn(reportTask().unwrap());

    // core 1: the target, one step per SWCLK clock; its own cycle counter measures the steps
    spawn_core1(peripherals.CORE1, unsafe { &mut *core::ptr::addr_of_mut!(CORE1_STACK) }, move || -> ! {
        let mut core = unsafe { cortex_m::Peripherals::steal() };
        core.DCB.enable_trace();
        core.DWT.enable_cycle_counter();
        swdTargetLoop(Target::new(WAIT_FIRST))
    });

    let _stateMachine = sm0; // stays configured and running; never dropped
    core::future::pending::<()>().await
}
