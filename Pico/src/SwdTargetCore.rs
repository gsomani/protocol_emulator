//! The SWD target of the Pico emulator (`bin/SwdTargetPio.rs`): a multidrop debug port (SW-DP v2 behaviour, like the
//! RP2040 and RP2350) that is a port of `Fpga/Sim/SwdTargetModel.sv`:
//!  * it listens after a line reset (at least 50 clocks of SWDIO high, then a low idle clock) and ignores everything,
//!    without driving SWDIO, until a TARGETSEL write names it (`TARGET_ID`);
//!  * a request is 8 bits (start, APnDP, RnW, A2, A3, parity, stop, park); a bad one makes it deaf until the next
//!    line reset (the 16-bit JTAG-to-SWD select sequence looks like one);
//!  * a selected DP acknowledges OK, or WAIT for the first `waitFirst` requests after each selection; reads then
//!    return 32 data bits and an even parity bit, writes take 32 data bits and a parity bit;
//!  * registers: DP 0 DPIDR (read) / ABORT (write), 4 CTRL/STAT (the power-up request bits are echoed as acknowledge
//!    bits), 8 SELECT, C RDBUFF (read; a write there is TARGETSEL). The AP space reads 0.
//!
//! No timing and no pins: the binary calls [`Target::step`] once per rising edge of SWCLK with the SWDIO sample and
//! puts the returned drive on the pin. The edge numbers count rising edges from the request's start bit: 1-8
//! request, 9 turnaround, 10-12 acknowledge (driven after edges 9 to 11), then data (read: driven after 12 to 43,
//! parity after 44; write: sampled at 14 to 45, parity at 46).

#![allow(non_snake_case)] // org convention: camelCase for functions, variables and fields

pub const TARGET_ID: u32 = 0x0100_2927;
pub const DPIDR: u32 = 0x0BC1_2477;

#[derive(Clone, Copy, PartialEq, Eq)]
enum Phase {
    Idle,
    Err,
    Req,
    Xfer,
}

/// What the report prints.
#[derive(Clone, Copy)]
pub struct Stats {
    pub clocks: u32,
    pub resets: u32,
    pub badRequests: u32,
    pub tsels: u32,
    pub selected: bool,
    pub requests: u32,
    pub waits: u32,
    pub oks: u32,
    pub dataParityErrors: u32,
    pub ctrlStat: u32,
    pub select: u32,
    pub lastWriteData: u32,
}

impl Stats {
    pub const fn new() -> Self {
        Stats {
            clocks: 0,
            resets: 0,
            badRequests: 0,
            tsels: 0,
            selected: false,
            requests: 0,
            waits: 0,
            oks: 0,
            dataParityErrors: 0,
            ctrlStat: 0,
            select: 0,
            lastWriteData: 0,
        }
    }
}

/// What SWDIO is driven to after an edge: `enable` false releases the line (the pull-up reads 1).
#[derive(Clone, Copy, PartialEq, Eq)]
pub struct Drive {
    pub enable: bool,
    pub level: bool,
}

pub struct Target {
    phase: Phase,
    n: u32,
    ones: u32,
    ready: bool,
    prevBit: bool,
    req: u8,
    ap: bool,
    rnw: bool,
    addr: u8,
    isTsel: bool,
    ack: u8,
    wdata: u32,
    rdata: u32,
    rdBuff: u32,
    waitsLeft: u32,
    waitFirst: u32,
    drive: Drive,
    pub stats: Stats,
}

impl Target {
    pub const fn new(waitFirst: u32) -> Self {
        Target {
            phase: Phase::Err,
            n: 0,
            ones: 0,
            ready: false,
            prevBit: false,
            req: 0,
            ap: false,
            rnw: false,
            addr: 0,
            isTsel: false,
            ack: 0,
            wdata: 0,
            rdata: 0,
            rdBuff: 0,
            waitsLeft: waitFirst,
            waitFirst,
            drive: Drive { enable: false, level: true },
            stats: Stats::new(),
        }
    }

    /// What SWDIO shows now: the level the target drives, or the pull-up.
    #[inline(always)]
    pub fn bus(&self) -> bool {
        !self.drive.enable || self.drive.level
    }

    #[inline(always)]
    fn readValue(&self, ap: bool, addr: u8) -> u32 {
        if ap {
            return 0;
        }
        match addr {
            0 => DPIDR,
            1 => {
                self.stats.ctrlStat
                    | if self.stats.ctrlStat & (1 << 28) != 0 { 0x2000_0000 } else { 0 } // CDBGPWRUPREQ -> ACK
                    | if self.stats.ctrlStat & (1 << 30) != 0 { 0x8000_0000 } else { 0 } // CSYSPWRUPREQ -> ACK
            }
            2 => self.stats.select,
            _ => self.rdBuff,
        }
    }

    /// One rising edge of SWCLK with the SWDIO sample `s`; returns what to drive after it.
    #[inline(always)]
    pub fn step(&mut self, s: bool) -> Drive {
        self.stats.clocks += 1;
        match self.phase {
            // waiting for a request: ones are counted for the line reset, a 1 after a 0 starts a request
            Phase::Idle | Phase::Err => {
                if s {
                    if self.phase == Phase::Idle && self.ready && !self.prevBit {
                        self.phase = Phase::Req;
                        self.n = 1;
                        self.req = 0x80; // the start bit, as the top bit: the next 7 bits shift it down to bit 0
                    } else {
                        self.ones += 1;
                    }
                } else {
                    if self.ones >= 50 {
                        self.ready = true;
                        self.stats.selected = false;
                        self.phase = Phase::Idle;
                        self.stats.resets += 1;
                    }
                    self.ones = 0;
                }
                self.prevBit = s;
            }
            Phase::Req => {
                self.n += 1;
                self.req = (self.req >> 1) | ((s as u8) << 7); // bits arrive LSB first
                if self.n == 8 {
                    let req = self.req;
                    self.ap = req & 2 != 0;
                    self.rnw = req & 4 != 0;
                    self.addr = (req >> 3) & 3;
                    let parity = ((req >> 1) ^ (req >> 2) ^ (req >> 3) ^ (req >> 4)) & 1;
                    if req & 1 == 0 || req & 0x40 != 0 || req & 0x80 == 0 || (req >> 5) & 1 != parity {
                        self.stats.badRequests += 1;
                        self.phase = Phase::Err;
                        self.ones = 0;
                    } else {
                        self.isTsel = !self.ap && !self.rnw && self.addr == 3;
                        if !self.isTsel && !self.stats.selected {
                            self.phase = Phase::Err; // not addressed: stay silent
                            self.ones = 0;
                        } else {
                            self.stats.requests += 1;
                            if !self.isTsel {
                                if self.waitsLeft > 0 {
                                    self.waitsLeft -= 1;
                                    self.ack = 0b010;
                                    self.stats.waits += 1;
                                } else {
                                    self.ack = 0b001;
                                    self.stats.oks += 1;
                                }
                            }
                            self.phase = Phase::Xfer;
                        }
                    }
                }
            }
            Phase::Xfer => {
                self.n += 1;
                let n = self.n;
                let readOk = !self.isTsel && self.ack == 0b001 && self.rnw;
                if !self.isTsel && (9..=11).contains(&n) {
                    // acknowledge, LSB first
                    self.drive = Drive { enable: true, level: (self.ack >> (n - 9)) & 1 != 0 };
                }
                if n == 12 {
                    if readOk {
                        // read: data bit 0 follows the acknowledge
                        self.rdata = self.readValue(self.ap, self.addr);
                        self.rdBuff = self.rdata;
                        self.drive = Drive { enable: true, level: self.rdata & 1 != 0 };
                    } else {
                        self.drive.enable = false; // write or WAIT: the line is released for the turnaround
                    }
                }
                if readOk {
                    if (13..=43).contains(&n) {
                        self.drive.level = (self.rdata >> (n - 12)) & 1 != 0;
                    } else if n == 44 {
                        self.drive.level = self.rdata.count_ones() & 1 != 0; // even parity
                    } else if n == 45 {
                        self.drive.enable = false;
                    }
                    if n == 46 {
                        self.phase = Phase::Idle;
                        self.prevBit = false;
                    }
                } else if (14..=45).contains(&n) && (self.isTsel || self.ack == 0b001) {
                    let bit = 1u32 << (n - 14); // write data, LSB first
                    self.wdata = if s { self.wdata | bit } else { self.wdata & !bit };
                } else if n == 46 && (self.isTsel || self.ack == 0b001) {
                    if s != (self.wdata.count_ones() & 1 != 0) {
                        self.stats.dataParityErrors += 1;
                    }
                    if self.isTsel {
                        self.stats.tsels += 1;
                        self.stats.selected = self.wdata == TARGET_ID;
                        if self.stats.selected {
                            self.waitsLeft = self.waitFirst; // each selection starts with the same WAITs
                        }
                    } else {
                        self.stats.lastWriteData = self.wdata;
                        if !self.ap {
                            match self.addr {
                                1 => self.stats.ctrlStat = self.wdata,
                                2 => self.stats.select = self.wdata,
                                _ => {}
                            }
                        }
                    }
                    self.phase = Phase::Idle;
                    self.prevBit = false;
                }
                if n == 13 && !self.isTsel && self.ack != 0b001 {
                    self.phase = Phase::Idle; // WAIT: nothing follows the acknowledge
                    self.prevBit = false;
                }
            }
        }
        self.drive
    }
}

// Host-side tests (the crate is no_std for the Pico, so run them on their own:
//   rustc --edition 2021 --test src/SwdTargetCore.rs -o /tmp/SwdTargetCoreTest && /tmp/SwdTargetCoreTest
#[cfg(test)]
mod tests {
    use super::*;

    /// The master's two primitives, as Swd.pio does them: a write clocks the bits out (the target samples them at the
    /// rising edge); a read looks at the line just before the rising edge, where the target's last drive is, and the
    /// target samples the line too.
    struct Host {
        target: Target,
    }

    impl Host {
        fn new(waitFirst: u32) -> Self {
            Host { target: Target::new(waitFirst) }
        }

        fn write(&mut self, bits: u32, value: u32) {
            for i in 0..bits {
                self.target.step((value >> i) & 1 != 0);
            }
        }

        fn read(&mut self, bits: u32) -> u32 {
            let mut value = 0;
            for i in 0..bits {
                let level = self.target.bus();
                self.target.step(level);
                value |= (level as u32) << i;
            }
            value
        }

        fn idle(&mut self) {
            self.write(8, 0);
        }

        fn lineReset(&mut self, idle: bool) {
            self.write(32, 0xFFFF_FFFF);
            self.write(32, 0xFFFF_FFFF);
            if idle {
                self.idle();
            }
        }

        fn jtagToSwd(&mut self) {
            self.lineReset(false);
            self.write(16, 0xE79E);
            self.lineReset(true);
        }

        fn targetSel(&mut self, value: u32) {
            self.write(8, packet(false, false, 0xC));
            self.read(4);
            self.read(1);
            self.write(32, value);
            self.write(1, parity(value));
            self.idle();
        }

        /// The request and the turnaround and acknowledge: returns the 3-bit acknowledge.
        fn request(&mut self, ap: bool, read: bool, address: u32) -> u32 {
            self.write(8, packet(ap, read, address));
            (self.read(4) >> 1) & 7
        }

        fn readData(&mut self) -> (u32, u32) {
            let data = self.read(32);
            let tail = self.read(2);
            self.idle();
            (data, tail & 1)
        }

        fn writeData(&mut self, value: u32) {
            self.read(1);
            self.write(32, value);
            self.write(1, parity(value));
            self.idle();
        }

        fn abort(&mut self) {
            self.read(1);
            self.idle();
        }

        fn connect(&mut self, id: u32) {
            self.jtagToSwd();
            self.targetSel(id);
        }
    }

    fn parity(value: u32) -> u32 {
        value.count_ones() & 1
    }

    fn packet(ap: bool, read: bool, address: u32) -> u32 {
        let (a2, a3) = ((address >> 2) & 1, (address >> 3) & 1);
        let p = parity(ap as u32 | (read as u32) << 1 | a2 << 2 | a3 << 3);
        1 | (ap as u32) << 1 | (read as u32) << 2 | a2 << 3 | a3 << 4 | p << 5 | 1 << 7
    }

    const OK: u32 = 0b001;
    const WAIT: u32 = 0b010;

    /// The script of the testbenches (PioSwd.py scriptPhases).
    fn script(host: &mut Host) -> [u32; 4] {
        host.connect(TARGET_ID);
        let first = host.request(false, true, 0x0); // WAIT
        host.abort();
        let second = host.request(false, true, 0x0); // OK
        let (idcode, p) = host.readData();
        assert_eq!(p, parity(idcode));
        host.request(false, false, 0x4);
        host.writeData(0x5000_0000);
        host.request(false, true, 0x4);
        let (ctrlStat, _) = host.readData();
        host.request(false, false, 0x8);
        host.writeData(0x0000_0010);
        assert_eq!(idcode, DPIDR);
        [first, second, ctrlStat, 0]
    }

    #[test]
    fn requestPacketsAreTheKnownBytes() {
        assert_eq!(packet(false, true, 0x0), 0xA5); // DPIDR read
        assert_eq!(packet(false, false, 0x0), 0x81); // ABORT write
        assert_eq!(packet(false, true, 0x4), 0x8D); // CTRL/STAT read
        assert_eq!(packet(false, false, 0x4), 0xA9); // CTRL/STAT write
        assert_eq!(packet(false, false, 0x8), 0xB1); // SELECT write
        assert_eq!(packet(false, true, 0xC), 0xBD); // RDBUFF read
        assert_eq!(packet(false, false, 0xC), 0x99); // TARGETSEL write
    }

    #[test]
    fn theScriptGivesTheCountsOfTheSimulationTestbench() {
        let mut host = Host::new(1);
        let [first, second, ctrlStat, _] = script(&mut host);
        assert_eq!((first, second), (WAIT, OK));
        assert_eq!(ctrlStat, 0xF000_0000); // the power-up requests are acknowledged
        let s = host.target.stats;
        assert_eq!((s.resets, s.badRequests, s.tsels, s.requests, s.waits, s.oks, s.dataParityErrors), (2, 1, 1, 6, 1, 4, 0));
        assert!(s.selected);
        assert_eq!((s.ctrlStat, s.select, s.lastWriteData), (0x5000_0000, 0x10, 0x10));
    }

    #[test]
    fn aSecondRunStartsWithTheSameWait() {
        let mut host = Host::new(1);
        script(&mut host);
        let before = host.target.stats;
        let [first, second, ctrlStat, _] = script(&mut host);
        assert_eq!((first, second, ctrlStat), (WAIT, OK, 0xF000_0000));
        let s = host.target.stats;
        assert_eq!((s.resets - before.resets, s.tsels - before.tsels, s.requests - before.requests, s.waits - before.waits,
                    s.oks - before.oks), (2, 1, 6, 1, 4));
        // the first line reset's first 1 looks like a start bit to a target that is idle after a transfer: one more bad request
        let bad = s.badRequests - before.badRequests;
        assert!(bad == 1 || bad == 2, "bad requests {bad}");
    }

    #[test]
    fn noWaitsWhenNoneAreConfigured() {
        let mut host = Host::new(0);
        host.connect(TARGET_ID);
        assert_eq!(host.request(false, true, 0x0), OK);
        assert_eq!(host.readData().0, DPIDR);
        assert_eq!(host.target.stats.waits, 0);
    }

    #[test]
    fn aWrongTargetIdLeavesTheTargetSilent() {
        let mut host = Host::new(0);
        host.connect(0x1100_2927); // the other core of an RP2040
        assert!(!host.target.stats.selected);
        assert_eq!(host.request(false, true, 0x0), 0b111); // nobody drives: the pull-up reads ones
        assert!(host.target.bus());
    }

    #[test]
    fn dataParityIsEvenAndTheDpidrReadsBackTwice() {
        let mut host = Host::new(0);
        host.connect(TARGET_ID);
        for _ in 0..2 {
            assert_eq!(host.request(false, true, 0x0), OK);
            let (data, p) = host.readData();
            assert_eq!((data, p), (DPIDR, parity(DPIDR)));
        }
    }

    #[test]
    fn aBadWriteParityIsCounted() {
        let mut host = Host::new(0);
        host.connect(TARGET_ID);
        assert_eq!(host.request(false, false, 0x8), OK);
        host.read(1);
        host.write(32, 0x10);
        host.write(1, parity(0x10) ^ 1); // wrong parity
        host.idle();
        assert_eq!(host.target.stats.dataParityErrors, 1);
    }

    #[test]
    fn rdbuffReturnsTheLastRead() {
        let mut host = Host::new(0);
        host.connect(TARGET_ID);
        host.request(false, false, 0x8);
        host.writeData(0xCAFE_F00D);
        host.request(false, true, 0x8);
        assert_eq!(host.readData().0, 0xCAFE_F00D);
        host.request(false, true, 0xC);
        assert_eq!(host.readData().0, 0xCAFE_F00D);
    }

    #[test]
    fn theLineIsReleasedBetweenTransfers() {
        let mut host = Host::new(0);
        host.connect(TARGET_ID);
        host.request(false, true, 0x0);
        host.readData();
        assert!(!host.target.drive.enable);
    }
}
