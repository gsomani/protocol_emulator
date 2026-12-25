//! What the core-1 PIO emulators (`JtagTapPio`, `SwdTargetPio`) share: starting core 1 with its cycle counter on,
//! the FIFO of state machine 0 of PIO0 read and written through its registers, the step timing, and the count of
//! empty polls after which the counters are published.
//!
//! The emulators' loops run from RAM so that no step waits for a flash fetch; everything here that they call is
//! `#[inline(always)]`, so that nothing in a loop calls code in flash.

use core::sync::atomic::{AtomicU32, Ordering};

use cortex_m::peripheral::DWT;
use embassy_rp::multicore::{spawn_core1, Stack};
use embassy_rp::pac;
use embassy_rp::peripherals::CORE1;
use embassy_rp::Peri;

/// Empty polls (about 10 us) before core 1 publishes its counters: only when the bus is idle, so that publishing
/// never delays a step.
pub const IDLE_POLLS_BEFORE_PUBLISH: u32 = 2000;

static mut CORE1_STACK: Stack<4096> = Stack::new();

/// Starts `run` on core 1, on a 4 KB stack of its own, with core 1's DWT cycle counter on (for `DWT::cycle_count`).
/// Call it once.
pub fn spawnCore1WithCycleCounter<F>(core1: Peri<'static, CORE1>, run: F)
where
    F: FnOnce() -> ! + Send + 'static,
{
    spawn_core1(core1, unsafe { &mut *core::ptr::addr_of_mut!(CORE1_STACK) }, move || -> ! {
        let mut core = unsafe { cortex_m::Peripherals::steal() };
        core.DCB.enable_trace();
        core.DWT.enable_cycle_counter();
        run()
    });
}

/// True when the RX FIFO of state machine 0 of PIO0 is empty.
#[inline(always)]
pub fn rxEmpty() -> bool {
    pac::PIO0.fstat().read().rxempty() & 1 != 0
}

/// The next word of the RX FIFO of state machine 0 of PIO0 (check `rxEmpty` first).
#[inline(always)]
pub fn rxPop() -> u32 {
    pac::PIO0.rxf(0).read()
}

/// Puts a word in the TX FIFO of state machine 0 of PIO0.
#[inline(always)]
pub fn txPush(word: u32) {
    pac::PIO0.txf(0).write_value(word);
}

/// The CPU cycles now (core 1's DWT cycle counter; see `spawnCore1WithCycleCounter`).
#[inline(always)]
pub fn cycles() -> u32 {
    DWT::cycle_count()
}

/// Counts empty polls of the RX FIFO: `idle` is true once, at the poll that makes IDLE_POLLS_BEFORE_PUBLISH in a row.
pub struct IdlePolls(u32);

impl IdlePolls {
    pub const fn new() -> Self {
        Self(0)
    }

    /// One empty poll; true when it is the one to publish at.
    #[inline(always)]
    pub fn idle(&mut self) -> bool {
        self.0 = self.0.wrapping_add(1);
        self.0 == IDLE_POLLS_BEFORE_PUBLISH
    }

    /// A word arrived: the bus is busy again.
    #[inline(always)]
    pub fn busy(&mut self) {
        self.0 = 0;
    }
}

/// The time of the steps, in CPU cycles: the largest, the sum and the count, for the average.
#[derive(Clone, Copy, Default)]
pub struct StepTimes {
    pub max: u32,
    pub sum: u32,
    pub count: u32,
    /// The steps in `sum`: the average stops moving when the sum is full.
    pub summed: u32,
}

impl StepTimes {
    #[inline(always)]
    pub fn record(&mut self, took: u32) {
        if took > self.max {
            self.max = took;
        }
        if let Some(sum) = self.sum.checked_add(took) {
            self.sum = sum;
            self.summed += 1;
        }
        self.count = self.count.wrapping_add(1);
    }
}

/// StepTimes as core 1 published them, for the report on core 0.
pub struct PublishedSteps {
    max: AtomicU32,
    sum: AtomicU32,
    count: AtomicU32,
    summed: AtomicU32,
}

impl PublishedSteps {
    pub const fn new() -> Self {
        Self { max: AtomicU32::new(0), sum: AtomicU32::new(0), count: AtomicU32::new(0), summed: AtomicU32::new(0) }
    }

    #[inline(always)]
    pub fn store(&self, steps: &StepTimes) {
        self.max.store(steps.max, Ordering::Relaxed);
        self.sum.store(steps.sum, Ordering::Relaxed);
        self.count.store(steps.count, Ordering::Relaxed);
        self.summed.store(steps.summed, Ordering::Relaxed);
    }

    /// (largest, average, count) of the steps published.
    pub fn load(&self) -> (u32, u32, u32) {
        let count = self.count.load(Ordering::Relaxed);
        let sum = self.sum.load(Ordering::Relaxed);
        let summed = self.summed.load(Ordering::Relaxed);
        (self.max.load(Ordering::Relaxed), if summed > 0 { sum / summed } else { 0 }, count)
    }
}
