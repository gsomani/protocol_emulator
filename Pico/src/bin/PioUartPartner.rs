//! The Pico's side of the FPGA UART test on the shared wires: a PIO UART that sends test frames and a PIO UART that
//! checks the frames it receives, at the same time and independently.
//!
//!   GP16 (pin 21): CustomPioUartTx (PIO0 / state machine 0) -> FPGA pin L9 (J5 pin 5, PIO pad 0, the FPGA's RX)
//!   GP18 (pin 24): CustomPioUartRx (PIO0 / state machine 1) <- FPGA pin N8 (J5 pin 6, PIO pad 1, the FPGA's TX)
//!   GND to GND. All 3.3 V.
//!
//! The FPGA runs the ordinary loadable-engine bitstream (`make loadTopProg`), so this test needs no bitstream of its own:
//! `Tools/UartPicoCheck.py` loads the FPGA's UART receiver and checks what this binary sends, then loads the FPGA's UART
//! transmitter, sends frames, and checks this binary's counters. The frames are those of `Board::testFrame` ('A', 'U', c, the
//! mirror of c), one every 25 ms; what arrives is checked by `UartFrames::FrameChecker`.
//!
//! Result: a line five times a second over USB serial (`/dev/ttyACM0`):
//!   PioUartPartner: sent=<rounds sent> rxBytes=<n> rxFrames=<n> rxBad=<n> rxSeqBreaks=<n>

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::sync::atomic::{AtomicU32, Ordering};

use embassy_executor::Spawner;
use embassy_rp::peripherals::PIO0;
use embassy_rp::pio::Pio;
use embassy_time::{Duration, Ticker, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::{testFrame, Irqs, BAUD_RATE};
use PicoPio::CustomPioUartRx::CustomPioUartRx;
use PicoPio::CustomPioUartTx::CustomPioUartTx;
use PicoPio::UartFrames::FrameChecker;
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const SEND_INTERVAL_MS: u64 = 25;
const REPORT_INTERVAL_MS: u64 = 200;

static SENT: AtomicU32 = AtomicU32::new(0);
static RX_BYTES: AtomicU32 = AtomicU32::new(0);
static RX_FRAMES: AtomicU32 = AtomicU32::new(0);
static RX_BAD: AtomicU32 = AtomicU32::new(0);
static RX_SEQ_BREAKS: AtomicU32 = AtomicU32::new(0);

/// Sends one test frame every `SEND_INTERVAL_MS`.
#[embassy_executor::task]
async fn senderTask(mut tx: CustomPioUartTx<'static, PIO0, 0>) -> ! {
    let mut round = 0u32;
    loop {
        tx.write(&testFrame(round)).await;
        round = round.wrapping_add(1);
        SENT.store(round, Ordering::Relaxed);
        Timer::after_millis(SEND_INTERVAL_MS).await;
    }
}

/// Checks every byte that arrives.
#[embassy_executor::task]
async fn receiverTask(mut rx: CustomPioUartRx<'static, PIO0, 1>) -> ! {
    let mut checker = FrameChecker::new();
    loop {
        checker.push(rx.read().await);
        RX_BYTES.store(checker.bytes, Ordering::Relaxed);
        RX_FRAMES.store(checker.frames, Ordering::Relaxed);
        RX_BAD.store(checker.bad, Ordering::Relaxed);
        RX_SEQ_BREAKS.store(checker.seqBreaks, Ordering::Relaxed);
    }
}

/// Prints the counters five times a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        usbPrintln!(
            "PioUartPartner: sent={} rxBytes={} rxFrames={} rxBad={} rxSeqBreaks={}",
            SENT.load(Ordering::Relaxed),
            RX_BYTES.load(Ordering::Relaxed),
            RX_FRAMES.load(Ordering::Relaxed),
            RX_BAD.load(Ordering::Relaxed),
            RX_SEQ_BREAKS.load(Ordering::Relaxed)
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let Pio { mut common, sm0, sm1, .. } = Pio::new(peripherals.PIO0, Irqs);
    let tx = CustomPioUartTx::new(&mut common, sm0, peripherals.PIN_16, BAUD_RATE);
    let rx = CustomPioUartRx::new(&mut common, sm1, peripherals.PIN_18, BAUD_RATE);

    usbPrintln!("PioUartPartner: TX GP16, RX GP18");
    spawner.spawn(senderTask(tx).unwrap());
    spawner.spawn(receiverTask(rx).unwrap());
    spawner.spawn(reportTask().unwrap());
}
