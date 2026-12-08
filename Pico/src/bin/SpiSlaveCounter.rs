//! SPI slave test: the Pico is an SPI device (its hardware SPI0 in slave mode) and the FPGA's PIO
//! SPI master (`Pico/src/PioPrograms/SpiCpha1.pio`, `Tools/PioSpi.py`) talks to it.
//!
//!   GP16 (pin 21): SPI0 RX  <- FPGA MOSI = pin L9 (J5 pin 5, PIO pad 0)
//!   GP18 (pin 24): SPI0 SCK <- FPGA SCK  = pin N8 (J5 pin 6, PIO pad 1)
//!   GP19 (pin 25): SPI0 TX  -> FPGA MISO = pin N9 (J5 pin 7, PIO pad 2)
//!   GP17 (pin 22): SPI0 CSn, held low by its internal pull-down (leave unconnected)
//!   GND to GND. Both sides are 3.3 V.
//!
//! Mode 1 (CPOL 0, CPHA 1) only. The FPGA's SPI programs do not drive a chip select, and the
//! PL022 in mode 0 needs CSn to go high between words, so chip select stays asserted and the
//! stream is continuous, which mode 1 allows.
//!
//! Without a chip select the slave only knows byte boundaries by counting clock edges, so one
//! stray edge misaligns every later byte. The idle gap stands in for the chip select: when SCK
//! has not moved for 2 ms the peripheral is reset, which realigns it, and the counter restarts
//! at 0x80. A burst therefore must not pause longer than 2 ms between clock edges.
//!
//! What it does: every byte it receives goes into a counter and a window of the last 16
//! bytes; every byte it sends is a counter that starts at 0x80 and counts up by one. The FPGA reads
//! 00 80 81 82 ... on MISO in every burst: the leading 00 is the peripheral's empty shift register
//! (without a chip select edge it never sees a frame start). A summary line goes out over USB serial
//! (`/dev/ttyACM0`) five times a second:
//!   SpiSlaveCounter: rx=<bytes received> last=<hex of the last 16, oldest first> tx=<next byte>
//!                    pins=<levels> resync=<idle resets so far>
//! pins is a nibble for GP16..GP19 (MOSI, CSn, SCK, MISO), bit 0 = GP16, for telling a wiring
//! problem from a peripheral one.

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::cell::RefCell;
use core::future::poll_fn;
use core::task::Poll;

use embassy_executor::Spawner;
use embassy_rp::pac;
use embassy_rp::spi::{Config, Spi};
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::blocking_mutex::Mutex;
use embassy_time::{Duration, Instant, Ticker};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::REPORT_INTERVAL_MS;
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const WINDOW_LEN: usize = 16;
const FIRST_TX_BYTE: u8 = 0x80;
const CS_PIN: usize = 17;
const IDLE_RESYNC_US: u64 = 2000;
const SCK_BIT: usize = 2; // GP18 within GPIO 16..23

/// Received bytes, shared with the report task.
struct Received {
    count: u32,
    window: [u8; WINDOW_LEN],
    nextTx: u8,
    resyncs: u32,
}

static RECEIVED: Mutex<CriticalSectionRawMutex, RefCell<Received>> =
    Mutex::new(RefCell::new(Received { count: 0, window: [0; WINDOW_LEN], nextTx: FIRST_TX_BYTE, resyncs: 0 }));

/// Lets other tasks run once.
async fn yieldNow() {
    let mut yielded = false;
    poll_fn(|context| {
        if yielded {
            Poll::Ready(())
        } else {
            yielded = true;
            context.waker().wake_by_ref();
            Poll::Pending
        }
    })
    .await
}

/// Puts SPI0 into slave mode: 8-bit frames, Motorola format, CPOL 0, CPHA 1.
fn makeSlave() {
    let spi = pac::SPI0;
    spi.cr1().write(|w| w.set_sse(false));
    spi.cpsr().write(|w| w.set_cpsdvsr(2));
    spi.cr0().write(|w| {
        w.set_dss(7);
        w.set_frf(0);
        w.set_spo(false);
        w.set_sph(true);
        w.set_scr(0);
    });
    // the slave bit may only change while the peripheral is disabled: set it, then enable
    spi.cr1().write(|w| w.set_ms(true));
    spi.cr1().write(|w| {
        w.set_ms(true);
        w.set_sse(true);
    });
}

/// Resets SPI0 (this also empties both FIFOs and the bit counter) and sets it up again.
fn resetSlave() {
    pac::RESETS.reset().modify(|w| w.set_spi0(true));
    pac::RESETS.reset().modify(|w| w.set_spi0(false));
    while !pac::RESETS.reset_done().read().spi0() {}
    makeSlave();
}

/// True if SCK has had an edge since the last call (the latch is cleared).
fn sckMoved() -> bool {
    let latched = pac::IO_BANK0.intr(2).read();
    pac::IO_BANK0.intr(2).write_value(latched); // write 1 to clear the edge bits
    latched.edge_high(SCK_BIT) || latched.edge_low(SCK_BIT)
}

/// Pin levels of GPIO 16..19 (MOSI, CSn, SCK, MISO), bit 0 = GP16.
fn pinLevels() -> u8 {
    (pac::SIO.gpio_in(0).read() >> 16) as u8 & 0xF
}

/// Connects GP17 to the SPI0 chip-select input, pulled low so the slave is always selected.
fn holdChipSelectLow() {
    pac::PADS_BANK0.gpio(CS_PIN).write(|w| {
        w.set_ie(true);
        w.set_pde(true);
        w.set_od(true);
        w.set_iso(false);
    });
    pac::IO_BANK0.gpio(CS_PIN).ctrl().write(|w| w.set_funcsel(1));
}

/// Keeps the TX FIFO full with the counter, records every received byte, and realigns the
/// peripheral after an idle gap.
#[embassy_executor::task]
async fn serveTask() -> ! {
    let spi = pac::SPI0;
    let mut lastActivity = Instant::now();
    let mut moved = false; // clock edges seen since the last realignment
    loop {
        while spi.sr().read().tnf() {
            let value = RECEIVED.lock(|state| {
                let mut state = state.borrow_mut();
                let value = state.nextTx;
                state.nextTx = value.wrapping_add(1);
                value
            });
            spi.dr().write(|w| w.set_data(value as u16));
        }
        while spi.sr().read().rne() {
            let byte = spi.dr().read().data() as u8;
            RECEIVED.lock(|state| {
                let mut state = state.borrow_mut();
                state.window.rotate_left(1);
                state.window[WINDOW_LEN - 1] = byte;
                state.count = state.count.wrapping_add(1);
            });
        }
        if sckMoved() {
            lastActivity = Instant::now();
            moved = true;
        } else if moved && lastActivity.elapsed() > Duration::from_micros(IDLE_RESYNC_US) {
            resetSlave();
            RECEIVED.lock(|state| {
                let mut state = state.borrow_mut();
                state.nextTx = FIRST_TX_BYTE;
                state.resyncs += 1;
            });
            moved = false;
        }
        yieldNow().await;
    }
}

/// Prints the counters five times a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        let (count, window, nextTx, resyncs) = RECEIVED.lock(|state| {
            let state = state.borrow();
            (state.count, state.window, state.nextTx, state.resyncs)
        });
        let levels = pinLevels();
        usbPrintln!(
            "SpiSlaveCounter: rx={} last={:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x}{:02x} tx={:02x} pins={:x} resync={}",
            count,
            window[0], window[1], window[2], window[3], window[4], window[5], window[6], window[7],
            window[8], window[9], window[10], window[11], window[12], window[13], window[14], window[15],
            nextTx,
            levels,
            resyncs
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    // The driver sets up the pins and the clock; the peripheral is then switched to slave mode.
    let spiDriver = Spi::new_blocking(
        peripherals.SPI0,
        peripherals.PIN_18,
        peripherals.PIN_19,
        peripherals.PIN_16,
        Config::default(),
    );
    makeSlave();
    holdChipSelectLow();

    usbPrintln!("SpiSlaveCounter: SPI0 slave, mode 1, MOSI GP16, SCK GP18, MISO GP19, CSn GP17 held low");
    spawner.spawn(serveTask().unwrap());
    spawner.spawn(reportTask().unwrap());
    let _keepSpiPinsConfigured = spiDriver;
    core::future::pending::<()>().await
}
