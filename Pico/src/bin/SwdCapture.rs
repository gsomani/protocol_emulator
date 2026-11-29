//! SWD logic analyzer: records what is on SWDIO at every SWCLK cycle, for debugging the FPGA's
//! PIO SWD master (`Pico/src/PioPrograms/Swd.pio`, `Tools/PioSwd.py`) on the real wires.
//!
//!   GP16 (pin 21): SWCLK  <- FPGA pin L9 (J5 pin 5, PIO pad 0)
//!   GP18 (pin 24): SWDIO  <- FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GND to GND. Both are inputs with pull-ups; the Pico never drives them.
//!   These are the wires of the SPI and PS/2 tests. Connect the FPGA's SWCLK and SWDIO to the
//!   target's debug pins as well (the wires are in parallel): the capture then shows the target's
//!   answers on SWDIO, the acknowledge and the data, as well as the host's bits.
//!
//! A PIO state machine takes one sample per SWCLK cycle (`SwdCapture.pio`) and the CPU stores the
//! samples, 32 per word, until the bus has been quiet for a second or the buffer is full. The
//! capture is then written to the USB serial port (`/dev/ttyACM0`), a few lines of text:
//!   SwdCapture: begin words=<n>
//!   SwdCapture: data <8 words of hex, 256 samples, first sample in the top bit of the first word>
//!   ...
//!   SwdCapture: end
//! `Tools/SwdCapture.py` reads that text and decodes the SWD traffic. The last partial word (under
//! 32 samples) is not delivered: end a run with a few more clocks (`PioSwd.py clocks 64`).
//! While the capture is idle the firmware prints `SwdCapture: waiting` once a second.

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::future::poll_fn;
use core::task::Poll;

use embassy_executor::Spawner;
use embassy_rp::gpio::Pull;
use embassy_rp::pio::program::pio_file;
use embassy_rp::pio::{Config, Direction, FifoJoin, Pio, ShiftDirection};
use embassy_time::{Duration, Instant, Timer};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::Irqs;
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const BUFFER_WORDS: usize = 4096; // 131072 samples
const QUIET_BEFORE_END: Duration = Duration::from_secs(1);
const WORDS_PER_LINE: usize = 8;

/// Lets other tasks (USB) run once.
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

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let Pio { mut common, mut sm0, .. } = Pio::new(peripherals.PIO0, Irqs);
    let program = pio_file!("src/PioPrograms/SwdCapture.pio", select_program("swdCapture"));
    let loaded = common.load_program(&program.program);
    let mut swclk = common.make_pio_pin(peripherals.PIN_16);
    let mut swdio = common.make_pio_pin(peripherals.PIN_18);
    swclk.set_pull(Pull::Up);
    swdio.set_pull(Pull::Up);

    let mut config = Config::default();
    config.use_program(&loaded, &[]);
    config.set_in_pins(&[&swdio]); // `in pins` reads SWDIO; SWCLK is read with `wait ... gpio 16`
    config.shift_in.direction = ShiftDirection::Left; // the first sample ends up in the top bit
    config.shift_in.auto_fill = true;
    config.shift_in.threshold = 32;
    config.fifo_join = FifoJoin::RxOnly; // 8 words deep: 256 samples of slack
    sm0.set_config(&config);
    sm0.set_pin_dirs(Direction::In, &[&swclk, &swdio]);
    sm0.set_enable(true);

    static mut BUFFER: [u32; BUFFER_WORDS] = [0; BUFFER_WORDS];
    // single task, never re-entered
    #[allow(static_mut_refs)]
    let buffer = unsafe { &mut BUFFER };

    usbPrintln!("SwdCapture: GP16 = SWCLK, GP18 = SWDIO");
    loop {
        // wait for the first sample, saying so once a second
        sm0.restart();
        sm0.clear_fifos();
        let mut count = 0usize;
        let mut lastReport = Instant::now();
        let first = loop {
            if let Some(word) = sm0.rx().try_pull() {
                break word;
            }
            if lastReport.elapsed() > Duration::from_secs(1) {
                usbPrintln!("SwdCapture: waiting");
                lastReport = Instant::now();
            }
            yieldNow().await;
        };
        buffer[0] = first;
        count += 1;
        let mut lastWord = Instant::now();
        while count < BUFFER_WORDS {
            if let Some(word) = sm0.rx().try_pull() {
                buffer[count] = word;
                count += 1;
                lastWord = Instant::now();
            } else {
                if lastWord.elapsed() > QUIET_BEFORE_END {
                    break;
                }
                yieldNow().await;
            }
        }

        usbPrintln!("SwdCapture: begin words={}", count);
        for line in buffer[..count].chunks(WORDS_PER_LINE) {
            // one line per 8 words; a short pause lets the USB pipe drain
            let mut text = heapless_line();
            for word in line {
                text.push_word(*word);
            }
            usbPrintln!("SwdCapture: data {}", text.as_str());
            Timer::after_millis(8).await;
        }
        usbPrintln!("SwdCapture: end");
    }
}

/// A fixed-size text buffer for one line of hex words.
struct Line {
    bytes: [u8; WORDS_PER_LINE * 9],
    length: usize,
}

fn heapless_line() -> Line {
    Line { bytes: [0; WORDS_PER_LINE * 9], length: 0 }
}

impl Line {
    fn push_word(&mut self, word: u32) {
        const HEX: &[u8; 16] = b"0123456789abcdef";
        if self.length > 0 {
            self.bytes[self.length] = b' ';
            self.length += 1;
        }
        for shift in (0..8).rev() {
            self.bytes[self.length] = HEX[((word >> (shift * 4)) & 0xF) as usize];
            self.length += 1;
        }
    }

    fn as_str(&self) -> &str {
        core::str::from_utf8(&self.bytes[..self.length]).unwrap_or("")
    }
}
