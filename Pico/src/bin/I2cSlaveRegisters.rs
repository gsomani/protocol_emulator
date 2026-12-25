//! I2C slave test: the Pico is an I2C device with a 256-byte register file, and the
//! FPGA's PIO I2C master (`Pico/src/PioPrograms/I2c.pio`, `Tools/PioI2c.py`) talks to it.
//!
//!   GP26 (pin 31): I2C1 SDA <-> FPGA pin N8 (J5 pin 6, PIO pad 1)
//!   GP27 (pin 32): I2C1 SCL <-> FPGA pin N9 (J5 pin 7, PIO pad 2)
//!   GND to GND. Both sides are 3.3 V.
//!   These are the wires of the SPI, PS/2, JTAG and SWD tests (GP26 and GP27 carry SCK and MISO, TDI and TMS), so one
//!   wiring serves them all. On the RP2350 SDA and SCL have to be pins of the same I2C block: GP16/GP26 are not a pair,
//!   GP26 and GP27 are (I2C1). The FPGA's I2C program wants SCL one pad above SDA, which pads 1 and 2 are: load it with
//!   `PioI2c.py load --sdaPad 1`.
//!
//! The device answers at address 0x50 like a small register EEPROM:
//!   write [reg, data...]            stores the data from `reg` on, the pointer advances
//!   write [reg], restart, read n    returns n registers from `reg`
//!   read n                          starts near the pointer; the driver cannot tell how many
//!                                   bytes the master took, so use write-restart-read
//! Register i starts out as (7 * i + 3) mod 256, the same file `I2cSlaveModel` has in simulation.
//!
//! The Pico's internal pull-ups are on (weak, about 50 kohm), and so are the FPGA pad's. For
//! a faster bus than about 20 kHz fit 4.7 kohm pull-ups to 3.3 V on both lines.
//!
//! Result: a summary line once a second over USB serial (`/dev/ttyACM0`) with the transaction
//! counts and the last write. The onboard LED (Pico 2) is steady once a transaction has been
//! served and blinks after an I2C error (see `StatusLed`).

#![no_std]
#![no_main]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

use core::sync::atomic::{AtomicU32, Ordering};

use embassy_executor::Spawner;
use embassy_rp::i2c_slave::{Command, Config, Error, I2cSlave, ReadStatus};
use embassy_rp::mode::Async;
use embassy_time::{Duration, Ticker};
use {defmt_rtt as _, panic_probe as _};

use PicoPio::Board::Irqs;
use PicoPio::StatusLed::StatusLed;
use PicoPio::UsbLog::startUsbLog;
use PicoPio::usbPrintln;

const SLAVE_ADDRESS: u16 = 0x50;
const REGISTER_COUNT: usize = 256;
const WRITE_BUFFER_LEN: usize = 64;
const FILL_BYTE: u8 = 0xFF; // returned when the master reads past the end of the file
const REPORT_INTERVAL_MS: u64 = 1000;

/// Transaction counters and the last write, read by the report task.
static WRITES: AtomicU32 = AtomicU32::new(0);
static READS: AtomicU32 = AtomicU32::new(0);
static ERRORS: AtomicU32 = AtomicU32::new(0);
static LAST_WRITE: AtomicU32 = AtomicU32::new(0); // register << 8 | length

/// A write is [register, data...]: the first byte sets the pointer, the rest are stored.
fn applyWrite(registers: &mut [u8; REGISTER_COUNT], pointer: &mut u8, data: &[u8]) {
    if let Some((&first, rest)) = data.split_first() {
        *pointer = first;
        for &value in rest {
            registers[*pointer as usize] = value;
            *pointer = pointer.wrapping_add(1);
        }
    }
}

/// Answers a read from the pointer; the pointer moves past the bytes the master took.
async fn answerRead(
    i2c: &mut I2cSlave<'_, Async>,
    registers: &[u8; REGISTER_COUNT],
    pointer: &mut u8,
) -> Result<(), Error> {
    let available = &registers[*pointer as usize..];
    let status = i2c.respond_and_fill(available, FILL_BYTE).await?;
    let taken = match status {
        ReadStatus::LeftoverBytes(left) => available.len().saturating_sub(left as usize),
        ReadStatus::Done | ReadStatus::NeedMoreBytes => available.len(),
    };
    *pointer = pointer.wrapping_add(taken as u8);
    Ok(())
}

/// Serves transactions forever. It is never cancelled: dropping a respond_to_read can stall the bus.
async fn serve(i2c: &mut I2cSlave<'_, Async>) -> ! {
    let mut registers = [0u8; REGISTER_COUNT];
    for (index, value) in registers.iter_mut().enumerate() {
        *value = (index as u8).wrapping_mul(7).wrapping_add(3);
    }
    let mut pointer: u8 = 0;
    let mut buffer = [0u8; WRITE_BUFFER_LEN];

    loop {
        let outcome = match i2c.listen(&mut buffer).await {
            Ok(Command::Write(length)) => {
                applyWrite(&mut registers, &mut pointer, &buffer[..length]);
                WRITES.fetch_add(1, Ordering::Relaxed);
                LAST_WRITE.store(((buffer[0] as u32) << 8) | length as u32, Ordering::Relaxed);
                Ok(())
            }
            Ok(Command::WriteRead(length)) => {
                applyWrite(&mut registers, &mut pointer, &buffer[..length]);
                READS.fetch_add(1, Ordering::Relaxed);
                answerRead(i2c, &registers, &mut pointer).await
            }
            Ok(Command::Read) => {
                READS.fetch_add(1, Ordering::Relaxed);
                answerRead(i2c, &registers, &mut pointer).await
            }
            Ok(Command::GeneralCall(_)) => Ok(()),
            Err(error) => Err(error),
        };
        if let Err(error) = &outcome {
            ERRORS.fetch_add(1, Ordering::Relaxed);
            defmt::warn!("i2c error: {}", error);
        }
    }
}

/// Shows the outcome on the LED. A task of its own, so that the failure blink goes on while the bus is quiet.
#[embassy_executor::task]
async fn ledTask(mut led: StatusLed<'static>) -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(50));
    loop {
        ticker.next().await;
        let errors = ERRORS.load(Ordering::Relaxed);
        // off until the first transaction
        if errors + WRITES.load(Ordering::Relaxed) + READS.load(Ordering::Relaxed) > 0 {
            led.update(errors == 0);
        }
    }
}

/// Prints the counters once a second.
#[embassy_executor::task]
async fn reportTask() -> ! {
    let mut ticker = Ticker::every(Duration::from_millis(REPORT_INTERVAL_MS));
    loop {
        ticker.next().await;
        let last = LAST_WRITE.load(Ordering::Relaxed);
        usbPrintln!(
            "I2cSlaveRegisters: writes {} reads {} errors {}, last write reg {:#04x} len {}",
            WRITES.load(Ordering::Relaxed),
            READS.load(Ordering::Relaxed),
            ERRORS.load(Ordering::Relaxed),
            last >> 8,
            last & 0xFF
        );
    }
}

#[embassy_executor::main]
async fn main(spawner: Spawner) {
    let peripherals = embassy_rp::init(Default::default());
    startUsbLog(&spawner, peripherals.USB);
    let led = StatusLed::new(peripherals.PIN_25);

    let mut config = Config::default();
    config.addr = SLAVE_ADDRESS;
    config.general_call = false;
    let mut i2c = I2cSlave::new(peripherals.I2C1, peripherals.PIN_27, peripherals.PIN_26, Irqs, config);

    usbPrintln!("I2cSlaveRegisters: address {:#04x}, SDA GP26, SCL GP27", SLAVE_ADDRESS);
    spawner.spawn(reportTask().unwrap());
    spawner.spawn(ledTask(led).unwrap());
    serve(&mut i2c).await
}
