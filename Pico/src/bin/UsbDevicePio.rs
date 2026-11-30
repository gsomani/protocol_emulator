//! USB low-speed device emulator with the pins in PIO: the Pico is a low-speed USB device and the FPGA's PIO USB host
//! (`Pico/src/PioPrograms/UsbHost.pio`, `Tools/PioUsb.py`) talks to it.
//!
//!   GP18 (pin 24): D+ <-> FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GP19 (pin 25): D- <-> FPGA pin N9 (J5 pin 7, PIO pad 2)
//!   GND to GND. All 3.3 V. These are the wires of the I2C, JTAG and SPI tests, so that wiring stays.
//!   One resistor of about 10 kohm from D+ to ground: the idle state of a low-speed bus is J (D+ low, D- high), D- idles high
//!   from the weak pull-ups of the two boards (the FPGA pad's, and the Pico's, which is on), but on D+ the FPGA pad's pull-up
//!   beats the Pico's pull-down, and a D+ that idles high makes the receiver start a window every 85 us (measured). A real bus
//!   has 15 kohm pull-downs on both lines at the host and 1.5 kohm from D- to 3.3 V at the device; this test does not need them.
//!
//! The Pico's USB controller is full speed only, so the device is built from PIO, like the other emulators:
//!   * `PioPrograms/UsbDevice.pio` has two state machines on the pins, at 1.5 Mbps (clock divided by 4, 25 cycles a bit): a
//!     receiver that samples 128 symbols after the K that starts a packet and pushes them 16 at a time, and a transmitter that
//!     sends the words the CPU gives it.
//!   * Core 1 runs the protocol (`UsbDeviceCore.rs`, a port of `Tools/UsbDeviceModel.py`): it finds the EOP in the words,
//!     decodes the packet (SYNC, NRZI, stuffing, PID, CRC), lets the device answer it and pushes the answer to the transmitter.
//!     The answer starts 50 to 60 microseconds after the end of the host's packet (the cache is warmed at start-up; the very
//!     first one measured 112); the host waits 250 us for it.
//!     A bus reset is a long SE0, which the receiver cannot see (no K), so the loop also reads the two pins.
//!
//! Limits: a window holds 16 words (256 symbols) and the loop handles every packet in it, so a token and its data packet sent
//! back to back (one primitive of the FPGA host) are both handled; there is no check of the host's inter-packet timing.
//!
//! Result: a line five times a second over USB serial (`/dev/ttyACM0`):
//!   UsbDevicePio: packets=<n> bad=<n> resets=<n> setups=<n> reports=<n> address=<a> config=<c>

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::sync::atomic::{AtomicU32, Ordering};

use embassy_executor::Spawner;
use embassy_rp::gpio::{Level, Pull};
use embassy_rp::multicore::{spawn_core1, Stack};
use embassy_rp::pac;
use embassy_rp::pio::program::pio_file;
use embassy_rp::pio::{Config, Direction, FifoJoin, Pio, ShiftDirection};
use embassy_time::{Duration, Instant, Ticker};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::Irqs;
use PicoPio::UsbDeviceCore::{dataPacket, decode, encode, handshake, symbolsToWordsFront, tokenPacket, Device, MAX_SYMBOLS, PID_ACK, PID_DATA0, PID_IN, PID_SETUP, K, SE0};
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const REPORT_INTERVAL_MS: u64 = 200;
const WINDOW_WORDS: usize = 16; // 16 symbols each: the receiver's window
const RESET_POLLS: u32 = 400; // consecutive polls with both pins low (SE0): a bus reset (a packet's EOP is 2 bit times)
const DP_PIN: usize = 18;
const DM_PIN: usize = 19;

static mut CORE1_STACK: Stack<8192> = Stack::new();

static PACKETS: AtomicU32 = AtomicU32::new(0);
static BAD: AtomicU32 = AtomicU32::new(0);
static RESETS: AtomicU32 = AtomicU32::new(0);
static SETUPS: AtomicU32 = AtomicU32::new(0);
static REPORTS: AtomicU32 = AtomicU32::new(0);
static ADDRESS: AtomicU32 = AtomicU32::new(0);
static CONFIG: AtomicU32 = AtomicU32::new(0);
/// The time from the receiver's word that holds a packet's EOP to the answer being in the transmitter's FIFO, in microseconds:
/// the last one and the largest. The host waits 100 us for the start of an answer, which comes about 9 us after that.
static LATENCY_LAST: AtomicU32 = AtomicU32::new(0);
static LATENCY_MAX: AtomicU32 = AtomicU32::new(0);
/// The windows that were the device's own answer heard on its own receiver, and ignored.
static OWN: AtomicU32 = AtomicU32::new(0);
/// What the first symbol of each window was: J, K, SE0, SE1 (a diagnostic: with the bus idle there should be no windows at all).
static FIRST: [AtomicU32; 4] = [AtomicU32::new(0), AtomicU32::new(0), AtomicU32::new(0), AtomicU32::new(0)];

fn publish(device: &Device, bad: u32) {
    PACKETS.store(device.stats.packets, Ordering::Relaxed);
    BAD.store(bad, Ordering::Relaxed);
    RESETS.store(device.stats.resets, Ordering::Relaxed);
    SETUPS.store(device.stats.setups, Ordering::Relaxed);
    REPORTS.store(device.stats.reports, Ordering::Relaxed);
    ADDRESS.store(device.address as u32, Ordering::Relaxed);
    CONFIG.store(device.config as u32, Ordering::Relaxed);
}

/// The 16-symbol words of the window, as symbols.
fn expand(words: &[u32], symbols: &mut [u8; WINDOW_WORDS * 16]) {
    for (w, &word) in words.iter().enumerate() {
        for i in 0..16 {
            symbols[w * 16 + i] = ((word >> (2 * i)) & 3) as u8;
        }
    }
}

/// Runs every code path of an exchange once on a device of its own, so that the flash cache holds them when the first real
/// packet comes (a cold run misses the cache on every line and takes tens of microseconds, longer than the host waits).
fn warmUp() {
    let mut scratch = Device::new();
    for _ in 0..3 {
        let mut out = [0u8; MAX_SYMBOLS];
        let mut txWords = [0u32; 8];
        let mut symbols = [0u8; MAX_SYMBOLS];
        for packet in [
            tokenPacket(PID_SETUP, 0, 0),
            dataPacket(PID_DATA0, &[0x80, 6, 0, 1, 0, 0, 18, 0]),
            tokenPacket(PID_IN, 0, 0),
            handshake(PID_ACK),
            tokenPacket(PID_IN, 0, 0),
        ] {
            let n = encode(&packet, &mut symbols);
            if let Some(decoded) = decode(&symbols[..n]) {
                if let Some(answer) = scratch.handle(&decoded) {
                    let m = encode(&answer, &mut out);
                    symbolsToWordsFront(&out[..m], &mut txWords);
                }
            }
        }
    }
}

/// Core 1: reads the receiver's words, runs the device, feeds the transmitter, and watches the pins for a bus reset.
fn deviceLoop() -> ! {
    warmUp();
    let pio = pac::PIO0;
    let pins = pac::IO_BANK0;
    let mut device = Device::new();
    let mut bad = 0u32;
    let mut words = [0u32; WINDOW_WORDS];
    let mut count = 0usize;
    let mut parsedTo = 0usize; // symbols of the window that packets already took
    let mut handled = false; // a packet of this window has been handled
    let mut discard = 0usize;
    let mut se0Polls = 0u32;
    let mut ignoreUntil = 0u64; // microseconds: a window that starts before this is the device's own answer
    loop {
        if pio.fstat().read().rxempty() & 1 == 0 {
            let word = pio.rxf(0).read();
            if discard > 0 {
                discard -= 1; // the rest of the window of a packet that has been handled
                continue;
            }
            if count == 0 {
                if Instant::now().as_micros() < ignoreUntil {
                    discard = WINDOW_WORDS - 1; // the device's own answer: skip its window
                    OWN.fetch_add(1, Ordering::Relaxed);
                    continue;
                }
                FIRST[(word & 3) as usize].fetch_add(1, Ordering::Relaxed);
            }
            words[count] = word;
            count += 1;
            let mut symbols = [0u8; WINDOW_WORDS * 16];
            expand(&words[..count], &mut symbols);
            // the packets of the window, one after another (a token and its data packet come back to back)
            let mut windowOver = false;
            while let Some(offset) = symbols[parsedTo..count * 16].iter().position(|&s| s == K) {
                let first = parsedTo + offset;
                let Some(eop) = symbols[first..count * 16].iter().position(|&s| s == SE0) else { break };
                let seen = Instant::now();
                parsedTo = first + eop + 3; // SE0 SE0 J
                match decode(&symbols[first..count * 16]) {
                    Some(packet) => {
                        handled = true;
                        if let Some(answer) = device.handle(&packet) {
                            let mut out = [0u8; MAX_SYMBOLS];
                            let n = encode(&answer, &mut out);
                            let mut txWords = [0u32; 8];
                            let nWords = symbolsToWordsFront(&out[..n], &mut txWords);
                            pio.txf(1).write_value(nWords as u32 - 1);
                            for &w in &txWords[..nWords] {
                                pio.txf(1).write_value(w);
                            }
                            let pushed = Instant::now();
                            let took = (pushed - seen).as_micros() as u32;
                            LATENCY_LAST.store(took, Ordering::Relaxed);
                            if took > LATENCY_MAX.load(Ordering::Relaxed) {
                                LATENCY_MAX.store(took, Ordering::Relaxed);
                            }
                            // the answer is on the bus for its symbols (667 ns each, the padding in front included) and the receiver
                            // hears it: a window that starts before it is over is the answer, not the host
                            ignoreUntil = pushed.as_micros() + (nWords as u64 * 16 * 2 / 3) + 40;
                            windowOver = true; // the host waits for the answer: nothing follows in this window
                            break;
                        }
                    }
                    None => {
                        bad += 1;
                        windowOver = true;
                        break;
                    }
                }
            }
            if windowOver {
                discard = WINDOW_WORDS - count;
                count = 0;
                parsedTo = 0;
                handled = false;
                publish(&device, bad);
            } else if count == WINDOW_WORDS {
                if !handled {
                    bad += 1; // a whole window without a packet: noise
                }
                count = 0;
                parsedTo = 0;
                handled = false;
                publish(&device, bad);
            }
            continue;
        }
        // nothing from the receiver: is the bus in reset (SE0 for a long time)?
        let dp = pins.gpio(DP_PIN).status().read().infrompad();
        let dm = pins.gpio(DM_PIN).status().read().infrompad();
        if !dp && !dm {
            se0Polls += 1;
            if se0Polls == RESET_POLLS {
                device.reset();
                count = 0;
                parsedTo = 0;
                handled = false;
                discard = 0;
                while pio.fstat().read().rxempty() & 1 == 0 {
                    pio.rxf(0).read();
                }
                publish(&device, bad);
            }
        } else {
            se0Polls = 0;
        }
    }
}

/// Prints the counters five times a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        usbPrintln!(
            "UsbDevicePio: packets={} bad={} resets={} setups={} reports={} address={} config={} pins dp={} dm={} first J={} K={} SE0={} SE1={} own={} reply us last={} max={}",
            PACKETS.load(Ordering::Relaxed),
            BAD.load(Ordering::Relaxed),
            RESETS.load(Ordering::Relaxed),
            SETUPS.load(Ordering::Relaxed),
            REPORTS.load(Ordering::Relaxed),
            ADDRESS.load(Ordering::Relaxed),
            CONFIG.load(Ordering::Relaxed),
            pac::IO_BANK0.gpio(DP_PIN).status().read().infrompad() as u8,
            pac::IO_BANK0.gpio(DM_PIN).status().read().infrompad() as u8,
            FIRST[2].load(Ordering::Relaxed),
            FIRST[1].load(Ordering::Relaxed),
            FIRST[0].load(Ordering::Relaxed),
            FIRST[3].load(Ordering::Relaxed),
            OWN.load(Ordering::Relaxed),
            LATENCY_LAST.load(Ordering::Relaxed),
            LATENCY_MAX.load(Ordering::Relaxed)
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);

    let Pio { mut common, mut sm0, mut sm1, .. } = Pio::new(peripherals.PIO0, Irqs);
    let mut dp = common.make_pio_pin(peripherals.PIN_18);
    let mut dm = common.make_pio_pin(peripherals.PIN_19);
    dp.set_pull(Pull::Down); // the idle J: D+ low, D- high
    dm.set_pull(Pull::Up);

    let rxProgram = pio_file!("src/PioPrograms/UsbDevice.pio", select_program("usbDeviceRx"));
    let txProgram = pio_file!("src/PioPrograms/UsbDevice.pio", select_program("usbDeviceTx"));
    let rxLoaded = common.load_program(&rxProgram.program);
    let txLoaded = common.load_program(&txProgram.program);

    let mut rxConfig = Config::default();
    rxConfig.use_program(&rxLoaded, &[]);
    rxConfig.set_in_pins(&[&dp, &dm]); // D+ is bit 0 of `in pins, 2` and the pin of `wait 1 pin 0`
    rxConfig.shift_in.direction = ShiftDirection::Right;
    rxConfig.shift_in.auto_fill = true;
    rxConfig.shift_in.threshold = 32;
    rxConfig.fifo_join = FifoJoin::RxOnly; // 8 deep: the CPU reads the words as they come
    rxConfig.clock_divider_x256 = 4 * 256; // 37.5 MHz: 25 cycles a bit
    sm0.set_config(&rxConfig);

    let mut txConfig = Config::default();
    txConfig.use_program(&txLoaded, &[]);
    txConfig.set_out_pins(&[&dp, &dm]);
    txConfig.set_set_pins(&[&dp, &dm]);
    txConfig.shift_out.direction = ShiftDirection::Right;
    txConfig.shift_out.auto_fill = false;
    txConfig.fifo_join = FifoJoin::TxOnly; // 8 deep: the command and the longest packet
    txConfig.clock_divider_x256 = 4 * 256;
    sm1.set_config(&txConfig);

    // the output latches hold J (D+ low, D- high), so the transmitter starts from idle; both pins are inputs until it drives them
    sm1.set_pins(Level::Low, &[&dp]);
    sm1.set_pins(Level::High, &[&dm]);
    sm0.set_pin_dirs(Direction::In, &[&dp, &dm]);
    sm0.set_enable(true);
    sm1.set_enable(true);

    usbPrintln!("UsbDevicePio: D+ GP18, D- GP19, device on core 1");
    spawner.spawn(reportTask().unwrap());

    spawn_core1(peripherals.CORE1, unsafe { &mut *core::ptr::addr_of_mut!(CORE1_STACK) }, move || -> ! { deviceLoop() });

    let _stateMachines = (sm0, sm1); // stay configured and running; never dropped
    core::future::pending::<()>().await
}
