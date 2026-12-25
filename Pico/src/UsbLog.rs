//! Text output to the laptop over USB (CDC ACM serial port, `/dev/ttyACM0`).
//!
//! The RP2350 has a dedicated USB controller, so this works on a Pico 2 W too and
//! needs no debug probe. Call [`startUsbLog`] once, then use [`usbPrintln!`]
//! anywhere. Output is buffered in a small pipe and never blocks the caller; text
//! that does not fit is dropped. The pipe is cleared when USB is configured, not
//! when a terminal opens the port, so a terminal opened later may first see up to
//! about 1 KB of old lines.
//!
//! Open it with `python3 -m serial.tools.miniterm /dev/ttyACM0 115200` (the baud
//! rate is ignored by USB CDC).
//!
//! Setting the port to 1200 baud (the "1200-baud touch": `stty -F /dev/ttyACM0 1200`)
//! reboots the Pico into BOOTSEL, so `make flash` can load the next binary without
//! the button; every binary that calls [`startUsbLog`] has it.

use core::fmt::{self, Write};

use embassy_executor::Spawner;
use embassy_rp::peripherals::USB;
use embassy_rp::usb::Driver;
use embassy_rp::Peri;
use embassy_sync::blocking_mutex::raw::CriticalSectionRawMutex;
use embassy_sync::pipe::Pipe;
use embassy_time::Timer;
use embassy_usb::class::cdc_acm::device::{CdcAcmClass, Config as CdcAcmConfig, ControlChanged, Sender, State};
use embassy_usb::{Builder, Config, UsbDevice};
use static_cell::StaticCell;

use crate::Board::Irqs;

/// USB full-speed bulk packet size.
const PACKET_SIZE: usize = 64;

/// The baud rate that reboots the Pico into BOOTSEL (the usual "1200-baud touch").
const BOOTSEL_BAUD: u32 = 1200;

type UsbDriver = Driver<'static, USB>;

/// Text waiting to go out over USB.
static LOG_PIPE: Pipe<CriticalSectionRawMutex, 1024> = Pipe::new();

/// `core::fmt` sink that feeds the pipe and silently drops what does not fit.
pub struct UsbWriter;

impl Write for UsbWriter {
    fn write_str(&mut self, text: &str) -> fmt::Result {
        let _ = LOG_PIPE.try_write(text.as_bytes());
        Ok(())
    }
}

/// Like `println!`, but to the USB serial port.
#[macro_export]
macro_rules! usbPrintln {
    ($($arg:tt)*) => {{
        use core::fmt::Write as _;
        let _ = writeln!($crate::UsbLog::UsbWriter, $($arg)*);
    }};
}

#[embassy_executor::task]
async fn usbDeviceTask(mut device: UsbDevice<'static, UsbDriver>) -> ! {
    device.run().await
}

#[embassy_executor::task]
async fn usbWriterTask(mut sender: Sender<'static, UsbDriver>) -> ! {
    let mut packet = [0u8; PACKET_SIZE];
    loop {
        sender.wait_connection().await;
        LOG_PIPE.clear(); // do not replay text produced before the host configured the port
        loop {
            let count = LOG_PIPE.read(&mut packet).await;
            if sender.write_packet(&packet[..count]).await.is_err() {
                break; // host closed the port; wait for the next connection
            }
        }
    }
}

/// Reboots into BOOTSEL when the host sets the port to [`BOOTSEL_BAUD`].
#[embassy_executor::task]
async fn bootselTask(control: ControlChanged<'static>) -> ! {
    loop {
        control.control_changed().await;
        if control.line_coding().data_rate() == BOOTSEL_BAUD {
            Timer::after_millis(20).await; // let the SET_LINE_CODING request complete first
            embassy_rp::rom_data::reset_to_usb_boot(0, 0); // both BOOTSEL interfaces; does not return
        }
    }
}

/// Brings up USB and starts the background tasks (output, and the reboot into BOOTSEL). Call once at start-up.
pub fn startUsbLog(spawner: &Spawner, usb: Peri<'static, USB>) {
    let driver = Driver::new(usb, Irqs);

    let mut config = Config::new(0xc0de, 0xcafe); // example IDs, not a registered vendor
    config.manufacturer = Some("PicoPio");
    config.product = Some("PicoPio test log");
    config.serial_number = Some("picopio-0001");
    config.max_power = 100;
    config.max_packet_size_0 = 64;

    static CONFIG_DESCRIPTOR: StaticCell<[u8; 256]> = StaticCell::new();
    static BOS_DESCRIPTOR: StaticCell<[u8; 256]> = StaticCell::new();
    static CONTROL_BUF: StaticCell<[u8; 64]> = StaticCell::new();
    static STATE: StaticCell<State> = StaticCell::new();

    let mut builder = Builder::new(
        driver,
        config,
        CONFIG_DESCRIPTOR.init([0; 256]),
        BOS_DESCRIPTOR.init([0; 256]),
        &mut [], // no MS OS descriptors
        CONTROL_BUF.init([0; 64]),
    );
    let class = CdcAcmClass::new(&mut builder, STATE.init(State::new()), CdcAcmConfig::new());
    let device = builder.build();
    let (sender, _receiver, control) = class.split_with_control(); // nothing is read from the host

    spawner.spawn(usbDeviceTask(device).unwrap());
    spawner.spawn(usbWriterTask(sender).unwrap());
    spawner.spawn(bootselTask(control).unwrap());
}
