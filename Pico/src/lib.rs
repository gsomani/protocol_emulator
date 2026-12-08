//! Shared building blocks for the PicoPio example binaries.
//!
//! * [`Board`]: constants, pin map and interrupt bindings shared by every binary.
//! * [`ByteWindow`]: the last bytes a receiver took, for a report line.
//! * [`Core1`]: starting core 1 and the FIFO access and step timing of the core-1 emulators.
//! * [`HwUart`]: helper to bring up the RP2350 hardware UART0.
//! * [`JtagTapCore`]: the JTAG TAP of the `JtagTapPio` emulator.
//! * [`CustomPioUartTx`]: a UART transmitter built from our own PIO program.
//! * [`CustomPioUartRx`]: a UART receiver built from our own PIO program.
//! * [`SwdTargetCore`]: the SWD target of the `SwdTargetPio` emulator.
//! * [`UsbDeviceCore`]: the USB low-speed device of the `UsbDevicePio` emulator.
//! * [`UartFrames`]: the frame checker of the FPGA UART test (`PioUartPartner`).
//! * [`StatusLed`]: pass/fail indication on the onboard LED.
//! * [`UsbLog`]: text output to the laptop over a USB serial port (works on a Pico 2 W).
//! * [`RoundStats`]: counts test rounds and prints a summary line once a second.
//!
//! See `README.md` for wiring and a walkthrough of each binary.

#![no_std]
#![allow(non_snake_case)] // org convention: camelCase for functions and variables

pub mod Board;
pub mod ByteWindow;
pub mod Core1;
pub mod CustomPioUartRx;
pub mod CustomPioUartTx;
pub mod HwUart;
pub mod JtagTapCore;
pub mod RoundStats;
pub mod StatusLed;
pub mod UartFrames;
pub mod UsbDeviceCore;
pub mod SwdTargetCore;
pub mod UsbLog;
