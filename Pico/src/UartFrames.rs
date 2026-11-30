//! Checks the test traffic of the FPGA UART test (`Tools/PioUart.py`, `Board::testFrame`): frames of 4 bytes, 'A', 'U', a
//! printable character c that goes up by one from frame to frame (and wraps from '~' to ' '), and 0x9E - c. A byte that does
//! not fit counts as bad and the checker looks for the next 'A'; a frame whose c does not follow the one before counts as a
//! sequence break, which is expected once per run of the test (the laptop starts its numbering again) and not an error by itself.

#![allow(non_snake_case)] // org convention: camelCase for functions, variables and fields

const FRAME_START: u8 = 0x41; // 'A'
const FRAME_SECOND: u8 = 0x55; // 'U'
const PRINTABLE_FIRST: u8 = 0x20;
const PRINTABLE_LAST: u8 = 0x7E;
const MIRROR_SUM: u16 = PRINTABLE_FIRST as u16 + PRINTABLE_LAST as u16;

pub struct FrameChecker {
    index: u8, // which byte of the frame comes next
    c: u8,
    havePrevious: bool,
    previous: u8,
    pub bytes: u32,
    pub frames: u32,
    pub bad: u32,
    pub seqBreaks: u32,
}

impl FrameChecker {
    pub const fn new() -> Self {
        FrameChecker { index: 0, c: 0, havePrevious: false, previous: 0, bytes: 0, frames: 0, bad: 0, seqBreaks: 0 }
    }

    fn resync(&mut self, byte: u8) {
        self.index = if byte == FRAME_START { 1 } else { 0 };
    }

    pub fn push(&mut self, byte: u8) {
        self.bytes += 1;
        match self.index {
            0 => {
                if byte == FRAME_START {
                    self.index = 1;
                } else {
                    self.bad += 1;
                }
            }
            1 => {
                if byte == FRAME_SECOND {
                    self.index = 2;
                } else {
                    self.bad += 1;
                    self.resync(byte);
                }
            }
            2 => {
                if byte >= PRINTABLE_FIRST && byte <= PRINTABLE_LAST {
                    self.c = byte;
                    self.index = 3;
                } else {
                    self.bad += 1;
                    self.resync(byte);
                }
            }
            _ => {
                if self.c as u16 + byte as u16 == MIRROR_SUM {
                    self.frames += 1;
                    let next = if self.previous == PRINTABLE_LAST { PRINTABLE_FIRST } else { self.previous + 1 };
                    if self.havePrevious && self.c != next {
                        self.seqBreaks += 1;
                    }
                    self.previous = self.c;
                    self.havePrevious = true;
                    self.index = 0;
                } else {
                    self.bad += 1;
                    self.havePrevious = false;
                    self.resync(byte);
                }
            }
        }
    }
}

// Host-side tests (the crate is no_std for the Pico, so run them on their own:
//   rustc --edition 2021 --test src/UartFrames.rs -o /tmp/UartFramesTest && /tmp/UartFramesTest
#[cfg(test)]
mod tests {
    use super::*;

    fn frame(round: u32) -> [u8; 4] {
        let offset = (round % 95) as u8;
        [0x41, 0x55, 0x20 + offset, 0x7E - offset]
    }

    fn feed(checker: &mut FrameChecker, bytes: &[u8]) {
        for &b in bytes {
            checker.push(b);
        }
    }

    #[test]
    fn aGoodRunIsCountedFrameByFrame() {
        let mut checker = FrameChecker::new();
        for round in 0..300 {
            feed(&mut checker, &frame(round));
        }
        assert_eq!((checker.bytes, checker.frames, checker.bad, checker.seqBreaks), (1200, 300, 0, 0));
    }

    #[test]
    fn theWrapAtTheEndOfThePrintableRangeIsNotABreak() {
        let mut checker = FrameChecker::new();
        feed(&mut checker, &frame(94));
        feed(&mut checker, &frame(95));
        assert_eq!((checker.frames, checker.seqBreaks), (2, 0));
    }

    #[test]
    fn aNewRunThatStartsAgainIsOneBreakAndNoError() {
        let mut checker = FrameChecker::new();
        for round in 40..50 {
            feed(&mut checker, &frame(round));
        }
        for round in 0..10 {
            feed(&mut checker, &frame(round));
        }
        assert_eq!((checker.frames, checker.bad, checker.seqBreaks), (20, 0, 1));
    }

    #[test]
    fn aLostFrameIsABreak() {
        let mut checker = FrameChecker::new();
        for round in [0, 1, 2, 4, 5] {
            feed(&mut checker, &frame(round));
        }
        assert_eq!((checker.frames, checker.bad, checker.seqBreaks), (5, 0, 1));
    }

    #[test]
    fn aDamagedMirrorByteIsBadAndTheNextFrameIsStillFound() {
        let mut checker = FrameChecker::new();
        feed(&mut checker, &frame(0));
        let mut broken = frame(1);
        broken[3] ^= 1;
        feed(&mut checker, &broken);
        feed(&mut checker, &frame(2));
        feed(&mut checker, &frame(3));
        assert_eq!((checker.frames, checker.bad), (3, 1));
    }

    #[test]
    fn aLostByteIsResyncedOnTheNextStart() {
        let mut checker = FrameChecker::new();
        feed(&mut checker, &frame(0));
        feed(&mut checker, &frame(1)[..3]); // the mirror byte is missing
        feed(&mut checker, &frame(2)); // its 'A' arrives as the mirror byte: bad, and it starts the next frame
        feed(&mut checker, &frame(3));
        assert!(checker.bad >= 1);
        assert_eq!(checker.frames, 3);
    }

    #[test]
    fn garbageBeforeTheFirstFrameIsBadBytes() {
        let mut checker = FrameChecker::new();
        feed(&mut checker, &[0x00, 0xFF, 0x12]);
        feed(&mut checker, &frame(5));
        assert_eq!((checker.frames, checker.bad), (1, 3));
    }
}
