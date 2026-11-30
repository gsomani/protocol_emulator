//! The JTAG TAP of the Pico emulator (`bin/JtagTapPio.rs`): the 16-state controller,
//! a 4-bit instruction register that captures 0001, and IR 1 IDCODE (0x1BA00477, selected by reset),
//! IR 2 USER (a 32-bit scratch register that captures its value and takes the shifted-in value on
//! Update-DR), any other IR BYPASS (1 bit, captures 0). The same TAP as `Fpga/Sim/JtagTapModel.sv`.
//!
//! No timing and no pins here: the binaries call [`Tap::clock`] once per rising edge of TCK and put
//! [`Tap::tdo`] on the pin before the next falling edge.

#![allow(non_snake_case)] // org convention: camelCase for functions, variables and fields

pub const IDCODE: u32 = 0x1BA0_0477;
const INSTR_IDCODE: u8 = 0x1;
const INSTR_USER: u8 = 0x2;

#[derive(Clone, Copy, PartialEq, Eq)]
pub enum State {
    Reset,
    Idle,
    DrSelect,
    DrCapture,
    DrShift,
    DrExit1,
    DrPause,
    DrExit2,
    DrUpdate,
    IrSelect,
    IrCapture,
    IrShift,
    IrExit1,
    IrPause,
    IrExit2,
    IrUpdate,
}

#[inline(always)]
fn nextState(state: State, tms: bool) -> State {
    use State::*;
    match (state, tms) {
        (Reset, false) => Idle,
        (Reset, true) => Reset,
        (Idle, false) => Idle,
        (Idle, true) => DrSelect,
        (DrSelect, false) => DrCapture,
        (DrSelect, true) => IrSelect,
        (DrCapture, false) | (DrShift, false) | (DrExit2, false) => DrShift,
        (DrCapture, true) | (DrShift, true) => DrExit1,
        (DrExit1, false) | (DrPause, false) => DrPause,
        (DrExit1, true) | (DrExit2, true) => DrUpdate,
        (DrPause, true) => DrExit2,
        (IrSelect, false) => IrCapture,
        (IrSelect, true) => Reset,
        (IrCapture, false) | (IrShift, false) | (IrExit2, false) => IrShift,
        (IrCapture, true) | (IrShift, true) => IrExit1,
        (IrExit1, false) | (IrPause, false) => IrPause,
        (IrExit1, true) | (IrExit2, true) => IrUpdate,
        (IrPause, true) => IrExit2,
        (DrUpdate, false) | (IrUpdate, false) => Idle,
        (DrUpdate, true) | (IrUpdate, true) => DrSelect,
    }
}

/// What the report prints.
#[derive(Clone, Copy)]
pub struct Stats {
    pub clocks: u32,
    pub resets: u32,
    pub irScans: u32,
    pub drScans: u32,
    pub irBits: u32,
    pub drBits: u32,
    pub lastIr: u8,
    pub user: u32,
    pub lastUserWrite: u32,
}

impl Stats {
    pub const fn new() -> Self {
        Stats { clocks: 0, resets: 0, irScans: 0, drScans: 0, irBits: 0, drBits: 0, lastIr: INSTR_IDCODE, user: 0, lastUserWrite: 0 }
    }
}

pub struct Tap {
    state: State,
    ir: u8,
    irShift: u8,
    drShift: u32,
    bypass: bool,
    pub stats: Stats,
}

impl Tap {
    pub const fn new() -> Self {
        Tap { state: State::Reset, ir: INSTR_IDCODE, irShift: 0, drShift: 0, bypass: false, stats: Stats::new() }
    }

    #[inline(always)]
    fn drIs32(&self) -> bool {
        self.ir == INSTR_IDCODE || self.ir == INSTR_USER
    }

    /// The TDO level for the current state, or None when TDO is released.
    #[inline(always)]
    pub fn tdo(&self) -> Option<bool> {
        match self.state {
            State::DrShift => Some(if self.drIs32() { self.drShift & 1 == 1 } else { self.bypass }),
            State::IrShift => Some(self.irShift & 1 == 1),
            _ => None,
        }
    }

    /// One rising edge of TCK: the actions of the state the TAP is in, then the move.
    #[inline(always)]
    pub fn clock(&mut self, tdi: bool, tms: bool) {
        self.stats.clocks += 1;
        match self.state {
            State::DrCapture => {
                if self.ir == INSTR_IDCODE {
                    self.drShift = IDCODE;
                } else if self.ir == INSTR_USER {
                    self.drShift = self.stats.user;
                } else {
                    self.bypass = false;
                }
            }
            State::DrShift => {
                self.stats.drBits += 1;
                if self.drIs32() {
                    self.drShift = (self.drShift >> 1) | ((tdi as u32) << 31);
                } else {
                    self.bypass = tdi;
                }
            }
            State::DrUpdate => {
                self.stats.drScans += 1;
                if self.ir == INSTR_USER {
                    self.stats.user = self.drShift;
                    self.stats.lastUserWrite = self.drShift;
                }
            }
            State::IrCapture => self.irShift = 0b0001,
            State::IrShift => {
                self.stats.irBits += 1;
                self.irShift = (self.irShift >> 1) | ((tdi as u8) << 3);
            }
            State::IrUpdate => {
                self.stats.irScans += 1;
                self.ir = self.irShift;
                self.stats.lastIr = self.irShift;
            }
            _ => {}
        }
        let previous = self.state;
        self.state = nextState(self.state, tms);
        if self.state == State::Reset {
            self.ir = INSTR_IDCODE; // reset selects IDCODE
            if previous != State::Reset {
                self.stats.resets += 1;
            }
        }
    }
}

// Host-side tests of the TAP (the crate is no_std for the Pico, so run them on their own:
//   rustc --edition 2021 --test src/JtagTapCore.rs -o /tmp/JtagTapCoreTest && /tmp/JtagTapCoreTest
#[cfg(test)]
mod tests {
    use super::*;

    /// One clock as the master sees it: TDO is what the pin shows before the rising edge, then the TAP takes TDI and TMS.
    fn clockOnce(tap: &mut Tap, tdi: bool, tms: bool) -> bool {
        let tdo = tap.tdo().unwrap_or(true); // released reads 1 (the pull-up)
        tap.clock(tdi, tms);
        tdo
    }

    fn reset(tap: &mut Tap) {
        for _ in 0..5 {
            clockOnce(tap, false, true);
        }
        clockOnce(tap, false, false); // Run-Test/Idle
    }

    /// A scan from Run-Test/Idle, as PioJtag.py scanClocks builds it; returns the bits that came out.
    fn scan(tap: &mut Tap, value: u64, length: u32, instruction: bool) -> u64 {
        clockOnce(tap, false, true); // Select-DR
        if instruction {
            clockOnce(tap, false, true); // Select-IR
        }
        clockOnce(tap, false, false); // Capture
        clockOnce(tap, false, false); // Shift
        let mut out = 0u64;
        for i in 0..length {
            let tdo = clockOnce(tap, (value >> i) & 1 == 1, i == length - 1);
            out |= (tdo as u64) << i;
        }
        clockOnce(tap, false, true); // Update
        clockOnce(tap, false, false); // Run-Test/Idle
        out
    }

    #[test]
    fn resetSelectsIdcode() {
        let mut tap = Tap::new();
        reset(&mut tap);
        assert_eq!(scan(&mut tap, 0, 32, false), IDCODE as u64);
    }

    #[test]
    fn captureIrLoadsZeroZeroZeroOne() {
        let mut tap = Tap::new();
        reset(&mut tap);
        assert_eq!(scan(&mut tap, 0x2, 4, true), 0x1);
    }

    #[test]
    fn userRegisterReadsBackOneScanLater() {
        let mut tap = Tap::new();
        reset(&mut tap);
        scan(&mut tap, 0x2, 4, true);
        assert_eq!(scan(&mut tap, 0xCAFE_F00D, 32, false), 0);
        assert_eq!(scan(&mut tap, 0x1234_5678, 32, false), 0xCAFE_F00D);
        assert_eq!(tap.stats.user, 0x1234_5678);
    }

    #[test]
    fn bypassDelaysByOneBit() {
        let mut tap = Tap::new();
        reset(&mut tap);
        scan(&mut tap, 0xF, 4, true);
        assert_eq!(scan(&mut tap, 0xA5, 8, false), 0x4A);
    }

    #[test]
    fn resetAfterAnInstructionSelectsIdcodeAgain() {
        let mut tap = Tap::new();
        reset(&mut tap);
        scan(&mut tap, 0xF, 4, true);
        reset(&mut tap);
        assert_eq!(scan(&mut tap, 0, 32, false), IDCODE as u64);
    }

    #[test]
    fn tdoIsReleasedOutsideTheShiftStates() {
        let mut tap = Tap::new();
        assert!(tap.tdo().is_none());
        reset(&mut tap);
        assert!(tap.tdo().is_none());
    }

    /// The script of the testbenches (PioJtag.py scriptPhases) gives the counts the simulation and the board check expect.
    #[test]
    fn theScriptGivesTheExpectedCounts() {
        let mut tap = Tap::new();
        reset(&mut tap);
        assert_eq!(scan(&mut tap, 0, 32, false), 0x1BA0_0477);
        assert_eq!(scan(&mut tap, 0x2, 4, true), 0x1);
        assert_eq!(scan(&mut tap, 0xCAFE_F00D, 32, false), 0);
        assert_eq!(scan(&mut tap, 0x1234_5678, 32, false), 0xCAFE_F00D);
        assert_eq!(scan(&mut tap, 0xF, 4, true), 0x1);
        assert_eq!(scan(&mut tap, 0xA5, 8, false), 0x4A);
        for _ in 0..3 {
            clockOnce(&mut tap, false, false);
        }
        reset(&mut tap);
        assert_eq!(scan(&mut tap, 0, 32, false), 0x1BA0_0477);
        let s = tap.stats;
        assert_eq!((s.clocks, s.resets, s.irScans, s.irBits, s.drScans, s.drBits), (196, 1, 2, 8, 5, 136));
        assert_eq!((s.lastIr, s.user, s.lastUserWrite), (0xF, 0x1234_5678, 0x1234_5678));
    }
}
