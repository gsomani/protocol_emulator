//! A UART receiver (8N1) driven by our own PIO program.
//!
//! The PIO program lives in `src/PioPrograms/UartRx.pio`; read its comments
//! together with this file. Each bit lasts [`CYCLES_PER_BIT`] PIO clock cycles,
//! so the state machine clock is `sysclk / (CYCLES_PER_BIT * baud)`.
//!
//! The program shifts received bits into the ISR from the left (shift right),
//! so after 8 bits the byte sits in bits 31:24 of the word pushed to the RX FIFO.
//! A framing error raises PIO IRQ flag 4 + the state machine number and the
//! byte is dropped.

use embassy_rp::Peri;
use embassy_rp::clocks::clk_sys_freq;
use embassy_rp::gpio::Pull;
use embassy_rp::pio::program::pio_file;
use embassy_rp::pio::{
    Common, Config, Direction, FifoJoin, Instance, PioPin, ShiftDirection, StateMachine,
};

/// PIO cycles per UART bit. Must match the delays in `UartRx.pio`.
const CYCLES_PER_BIT: u32 = 10;

/// UART receiver on one PIO state machine.
pub struct CustomPioUartRx<'d, PIO: Instance, const SM: usize> {
    sm: StateMachine<'d, PIO, SM>,
}

impl<'d, PIO: Instance, const SM: usize> CustomPioUartRx<'d, PIO, SM> {
    /// Loads the program, configures the state machine and starts it.
    ///
    /// The pin is an input with a pull-up, so an unconnected line reads as idle.
    pub fn new(
        common: &mut Common<'d, PIO>,
        mut sm: StateMachine<'d, PIO, SM>,
        pin: Peri<'d, impl PioPin>,
        baudRate: u32,
    ) -> Self {
        let program = pio_file!("src/PioPrograms/UartRx.pio", select_program("uartRx"));
        let loadedProgram = common.load_program(&program.program);
        let mut rxPin = common.make_pio_pin(pin);
        rxPin.set_pull(Pull::Up);

        let mut config = Config::default();
        config.use_program(&loadedProgram, &[]); // no side-set pins
        config.set_in_pins(&[&rxPin]); // used by `in pins` and `wait ... pin`
        config.set_jmp_pin(&rxPin); // used by `jmp pin` (stop bit check)
        config.shift_in.direction = ShiftDirection::Right; // LSB first, like UART
        config.shift_in.auto_fill = false; // the program uses an explicit `push`
        config.shift_in.threshold = 32;
        config.fifo_join = FifoJoin::RxOnly; // 8-deep RX FIFO

        // The divider is a 16.8 fixed-point number, hence the * 256.
        let sysClockHz = clk_sys_freq() as u64;
        config.clock_divider_x256 = ((sysClockHz * 256) / (CYCLES_PER_BIT * baudRate) as u64) as u32;

        sm.set_config(&config);
        sm.set_pin_dirs(Direction::In, &[&rxPin]);
        sm.set_enable(true);

        Self { sm }
    }

    /// A byte that has already arrived, if there is one; never waits.
    pub fn tryRead(&mut self) -> Option<u8> {
        self.sm.rx().try_pull().map(|word| (word >> 24) as u8)
    }

    /// Waits for one received byte.
    pub async fn read(&mut self) -> u8 {
        (self.sm.rx().wait_pull().await >> 24) as u8
    }
}
