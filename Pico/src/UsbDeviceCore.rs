//! The USB low-speed device of the Pico emulator (`bin/UsbDevicePio.rs`): the line coding (SYNC, NRZI, bit stuffing, CRC5,
//! CRC16, EOP) and the device behind it, a port of `Tools/UsbDeviceModel.py` (the reference) and of
//! `Fpga/Sim/UsbDeviceModel.h`. The three have to answer the same packets the same way: the host tests below replay the
//! frames of the simulation script (`Build/Frames/Usb_*.hex`) through this code and compare the words it returns with the
//! ones the Python model predicted (`Usb_exp.txt`), which the C++ model and the simulated FPGA host agreed on bit for bit.
//!
//! The device is vendor specific, with an 8-byte control endpoint 0 and one interrupt IN endpoint 1: GET_DESCRIPTOR (device,
//! configuration), SET_ADDRESS, SET_CONFIGURATION, GET_CONFIGURATION, STALL for anything else; endpoint 1 answers every IN
//! with an 8-byte report (the counter, its complement, 55 AA, four zeros) and advances the counter and the data toggle when
//! the host acknowledges it. It does not time out between a token and the packet after it (the host is a laptop behind a
//! serial link, see `Tools/PioUsb.py`).
//!
//! No timing and no pins here: the binary feeds it the symbols the PIO program sampled and sends what it returns.

#![allow(non_snake_case)] // org convention: camelCase for functions, variables and fields

pub const J: u8 = 2; // line symbols: bit 0 is D+, bit 1 is D-
pub const K: u8 = 1;
pub const SE0: u8 = 0;

pub const PID_OUT: u8 = 0b0001;
pub const PID_IN: u8 = 0b1001;
pub const PID_SOF: u8 = 0b0101;
pub const PID_SETUP: u8 = 0b1101;
pub const PID_DATA0: u8 = 0b0011;
pub const PID_DATA1: u8 = 0b1011;
pub const PID_ACK: u8 = 0b0010;
pub const PID_NAK: u8 = 0b1010;
pub const PID_STALL: u8 = 0b1110;

pub const MAX_PAYLOAD: usize = 10; // 8 data bytes and the CRC16
pub const MAX_SYMBOLS: usize = 128; // the longest packet is 115 symbols
pub const SYMBOLS_PER_WORD: usize = 16;

pub const DEVICE_DESCRIPTOR: [u8; 18] = [18, 1, 0x10, 0x01, 0xFF, 0, 0, 8, 0x09, 0x12, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 1];
pub const CONFIG_DESCRIPTOR: [u8; 25] = [9, 2, 25, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 1, 0xFF, 0, 0, 0, 7, 5, 0x81, 3, 8, 0, 10];

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub struct Packet {
    pub pid: u8,
    pub payload: [u8; MAX_PAYLOAD],
    pub len: usize,
}

impl Packet {
    pub const fn new(pid: u8) -> Self {
        Packet { pid, payload: [0; MAX_PAYLOAD], len: 0 }
    }

    pub fn bytes(&self) -> &[u8] {
        &self.payload[..self.len]
    }
}

// ---------------------------------------------------------------------------- the line coding
/// The CRC5 of a token's address and endpoint field, complemented and in the bit order of the token's 16-bit field.
pub fn crc5(value: u16) -> u16 {
    let mut crc: u16 = 0x1F;
    for i in 0..11 {
        let feedback = ((crc >> 4) & 1) ^ ((value >> i) & 1);
        crc = (crc << 1) & 0x1F;
        if feedback != 0 {
            crc ^= 0x05;
        }
    }
    crc ^= 0x1F;
    let mut reversed = 0;
    for i in 0..5 {
        reversed |= ((crc >> i) & 1) << (4 - i);
    }
    reversed
}

pub fn crc16(data: &[u8]) -> u16 {
    let mut crc: u16 = 0xFFFF;
    for &byte in data {
        crc ^= byte as u16;
        for _ in 0..8 {
            crc = if crc & 1 != 0 { (crc >> 1) ^ 0xA001 } else { crc >> 1 };
        }
    }
    crc ^ 0xFFFF
}

pub fn handshake(pid: u8) -> Packet {
    Packet::new(pid)
}

pub fn tokenPacket(pid: u8, address: u8, endpoint: u8) -> Packet {
    let mut field = (address as u16 & 0x7F) | ((endpoint as u16 & 0xF) << 7);
    field |= crc5(field) << 11;
    let mut p = Packet::new(pid);
    p.payload[0] = field as u8;
    p.payload[1] = (field >> 8) as u8;
    p.len = 2;
    p
}

pub fn dataPacket(pid: u8, data: &[u8]) -> Packet {
    let mut p = Packet::new(pid);
    p.payload[..data.len()].copy_from_slice(data);
    let crc = crc16(data);
    p.payload[data.len()] = crc as u8;
    p.payload[data.len() + 1] = (crc >> 8) as u8;
    p.len = data.len() + 2;
    p
}

/// A packet as line symbols: SYNC, the NRZI-coded and bit-stuffed PID and payload, EOP (SE0 SE0 J). Returns how many.
pub fn encode(p: &Packet, symbols: &mut [u8; MAX_SYMBOLS]) -> usize {
    let mut n = 0;
    let mut level = J;
    let mut ones = 0;
    let mut put = |bit: u8, n: &mut usize, level: &mut u8, ones: &mut u32| {
        if bit == 0 {
            *level = if *level == J { K } else { J };
        }
        symbols[*n] = *level;
        *n += 1;
        *ones = if bit != 0 { *ones + 1 } else { 0 };
        if *ones == 6 {
            if *level == J {
                *level = K;
            } else {
                *level = J;
            }
            symbols[*n] = *level; // the stuffed 0
            *n += 1;
            *ones = 0;
        }
    };
    for bit in [0u8, 0, 0, 0, 0, 0, 0, 1] {
        put(bit, &mut n, &mut level, &mut ones);
    }
    let pidByte = p.pid | ((!p.pid & 0xF) << 4);
    for i in 0..8 {
        put((pidByte >> i) & 1, &mut n, &mut level, &mut ones);
    }
    for &byte in p.bytes() {
        for i in 0..8 {
            put((byte >> i) & 1, &mut n, &mut level, &mut ones);
        }
    }
    symbols[n] = SE0;
    symbols[n + 1] = SE0;
    symbols[n + 2] = J;
    n + 3
}

/// Finds the next packet in the symbols of a window from `from` on: the index of its first K, and where to look for the
/// one after it (past SE0 SE0 J, but never past the symbols received so far: the rest of an EOP that the next word brings
/// holds no K). None until a K and an SE0 behind it are there.
pub fn findPacket(symbols: &[u8], from: usize) -> Option<(usize, usize)> {
    let first = from + symbols[from..].iter().position(|&s| s == K)?;
    let eop = symbols[first..].iter().position(|&s| s == SE0)?;
    Some((first, (first + eop + 3).min(symbols.len())))
}

/// The packet in sampled symbols that start at the first K of SYNC and run through the first SE0 (the EOP).
pub fn decode(symbols: &[u8]) -> Option<Packet> {
    let end = symbols.iter().position(|&s| s == SE0)?;
    if end > MAX_SYMBOLS {
        return None; // longer than any packet: noise
    }
    let mut bits = [0u8; MAX_SYMBOLS];
    let mut level = J;
    for (i, &s) in symbols[..end].iter().enumerate() {
        if s != J && s != K {
            return None;
        }
        bits[i] = (s == level) as u8;
        level = s;
    }
    if end < 8 || bits[..8] != [0, 0, 0, 0, 0, 0, 0, 1] {
        return None;
    }
    // unstuff everything after SYNC, counting the run of ones from SYNC's last bit as the stuffing rule does
    let mut body = [0u8; MAX_SYMBOLS];
    let mut count = 0;
    let mut ones = 0;
    let mut i = 0;
    while i < end {
        let bit = bits[i];
        if i >= 8 {
            body[count] = bit;
            count += 1;
        }
        ones = if bit != 0 { ones + 1 } else { 0 };
        i += 1;
        if ones == 6 && i < end {
            if bits[i] != 0 {
                return None; // a stuffing error
            }
            i += 1;
            ones = 0;
        }
    }
    if count < 8 || count % 8 != 0 || count / 8 > MAX_PAYLOAD + 1 {
        return None;
    }
    let mut bytes = [0u8; MAX_PAYLOAD + 1];
    for b in 0..count / 8 {
        for j in 0..8 {
            bytes[b] |= body[b * 8 + j] << j;
        }
    }
    let pid = bytes[0] & 0xF;
    if (bytes[0] >> 4) != (!pid & 0xF) {
        return None;
    }
    let mut p = Packet::new(pid);
    p.len = count / 8 - 1;
    p.payload[..p.len].copy_from_slice(&bytes[1..count / 8]);
    Some(p)
}

fn tokenFields(p: &Packet) -> Option<(u8, u8)> {
    if p.len != 2 {
        return None;
    }
    let field = p.payload[0] as u16 | ((p.payload[1] as u16) << 8);
    if field >> 11 != crc5(field & 0x7FF) {
        return None;
    }
    Some(((field & 0x7F) as u8, ((field >> 7) & 0xF) as u8))
}

/// The data of a DATA packet, its CRC16 checked.
fn dataBytes(p: &Packet) -> Option<([u8; 8], usize)> {
    if p.len < 2 || p.len > MAX_PAYLOAD {
        return None;
    }
    let n = p.len - 2;
    let crc = p.payload[n] as u16 | ((p.payload[n + 1] as u16) << 8);
    if crc != crc16(&p.payload[..n]) {
        return None;
    }
    let mut data = [0u8; 8];
    data[..n.min(8)].copy_from_slice(&p.payload[..n.min(8)]);
    Some((data, n))
}

/// Packs symbols into 32-bit words, 16 a word, first symbol in the low bits, padded with idle J in front, so that the EOP ends
/// the last word. Returns the number of words.
pub fn symbolsToWordsFront(symbols: &[u8], out: &mut [u32; 8]) -> usize {
    let words = (symbols.len() + SYMBOLS_PER_WORD - 1) / SYMBOLS_PER_WORD;
    let pad = words * SYMBOLS_PER_WORD - symbols.len();
    for w in 0..words {
        let mut word = 0u32;
        for i in 0..SYMBOLS_PER_WORD {
            let index = w * SYMBOLS_PER_WORD + i;
            let s = if index < pad { J } else { symbols[index - pad] };
            word |= (s as u32) << (2 * i);
        }
        out[w] = word;
    }
    words
}

// ---------------------------------------------------------------------------- the device
#[derive(Clone, Copy, PartialEq, Eq)]
enum Stage {
    None,
    DataIn,
    StatusIn,
    StatusOut,
    Stall,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Await {
    None,
    Ctrl(usize),
    Status,
    Report,
}

/// What the device has done, for the report.
#[derive(Clone, Copy)]
pub struct Stats {
    pub packets: u32,
    pub resets: u32,
    pub setups: u32,
    pub reports: u32,
}

pub struct Device {
    pub address: u8,
    pub config: u8,
    pub counter: u32,
    pub stats: Stats,
    pendingPid: u8,
    pendingEndpoint: u8,
    stage: Stage,
    data: [u8; 32], // the longest descriptor is the 25-byte configuration
    dataLen: usize,
    offset: usize,
    ctrlToggle: bool,
    awaiting: Await,
    toggle: bool,
    newAddress: Option<u8>,
    newConfig: Option<u8>,
}

impl Device {
    pub const fn new() -> Self {
        Device {
            address: 0,
            config: 0,
            counter: 0,
            stats: Stats { packets: 0, resets: 0, setups: 0, reports: 0 },
            pendingPid: 0,
            pendingEndpoint: 0,
            stage: Stage::None,
            data: [0; 32],
            dataLen: 0,
            offset: 0,
            ctrlToggle: true,
            awaiting: Await::None,
            toggle: false,
            newAddress: None,
            newConfig: None,
        }
    }

    pub fn reset(&mut self) {
        self.address = 0;
        self.config = 0;
        self.pendingPid = 0;
        self.stage = Stage::None;
        self.awaiting = Await::None;
        self.toggle = false;
        self.stats.resets += 1;
    }

    /// The answer to a packet from the host, or None when the device stays silent.
    pub fn handle(&mut self, p: &Packet) -> Option<Packet> {
        self.stats.packets += 1;
        match p.pid {
            PID_SETUP | PID_OUT | PID_IN | PID_SOF => {
                let (address, endpoint) = match tokenFields(p) {
                    Some(fields) => fields,
                    None => {
                        self.pendingPid = 0;
                        return None;
                    }
                };
                if p.pid == PID_SOF {
                    return None;
                }
                if address != self.address {
                    self.pendingPid = 0;
                    return None;
                }
                if p.pid == PID_IN {
                    self.pendingPid = 0;
                    return self.onIn(endpoint);
                }
                self.pendingPid = p.pid;
                self.pendingEndpoint = endpoint;
                None
            }
            PID_DATA0 | PID_DATA1 => {
                let pid = self.pendingPid;
                self.pendingPid = 0;
                let (data, n) = dataBytes(p)?;
                if pid == 0 {
                    return None;
                }
                if pid == PID_SETUP {
                    self.onSetup(&data, n)
                } else {
                    self.onOut(self.pendingEndpoint, n)
                }
            }
            PID_ACK => {
                self.onAck();
                None
            }
            _ => None,
        }
    }

    fn onSetup(&mut self, d: &[u8; 8], n: usize) -> Option<Packet> {
        if n != 8 {
            return None;
        }
        self.stats.setups += 1;
        let value = d[2] as u16 | ((d[3] as u16) << 8);
        let length = (d[6] as usize) | ((d[7] as usize) << 8);
        self.stage = Stage::Stall;
        self.dataLen = 0;
        self.offset = 0;
        self.ctrlToggle = true;
        self.newAddress = None;
        self.newConfig = None;
        match (d[0], d[1]) {
            (0x80, 6) => {
                let (kind, index) = ((value >> 8) as u8, (value & 0xFF) as u8);
                let source: Option<&[u8]> = match (index, kind) {
                    (0, 1) => Some(&DEVICE_DESCRIPTOR),
                    (0, 2) => Some(&CONFIG_DESCRIPTOR),
                    _ => None,
                };
                if let Some(source) = source {
                    self.dataLen = length.min(source.len());
                    self.data[..self.dataLen].copy_from_slice(&source[..self.dataLen]);
                    self.stage = Stage::DataIn;
                }
            }
            (0x80, 8) => {
                self.data[0] = self.config;
                self.dataLen = length.min(1);
                self.stage = Stage::DataIn;
            }
            (0x00, 5) => {
                self.newAddress = Some((value & 0x7F) as u8);
                self.stage = Stage::StatusIn;
            }
            (0x00, 9) => {
                self.newConfig = Some((value & 0xFF) as u8);
                self.stage = Stage::StatusIn;
            }
            _ => {}
        }
        Some(handshake(PID_ACK))
    }

    fn onIn(&mut self, endpoint: u8) -> Option<Packet> {
        if endpoint == 0 {
            return Some(match self.stage {
                Stage::DataIn => {
                    let start = self.offset.min(self.dataLen);
                    let n = (self.dataLen - start).min(8);
                    self.awaiting = Await::Ctrl(n);
                    dataPacket(if self.ctrlToggle { PID_DATA1 } else { PID_DATA0 }, &self.data[start..start + n])
                }
                Stage::StatusIn => {
                    self.awaiting = Await::Status;
                    dataPacket(PID_DATA1, &[])
                }
                Stage::Stall => handshake(PID_STALL),
                _ => handshake(PID_NAK),
            });
        }
        if endpoint == 1 && self.config == 1 {
            self.awaiting = Await::Report;
            let c = self.counter;
            let report = [c as u8, !(c as u8), 0x55, 0xAA, 0, 0, 0, 0];
            return Some(dataPacket(if self.toggle { PID_DATA1 } else { PID_DATA0 }, &report));
        }
        Some(handshake(PID_STALL))
    }

    fn onOut(&mut self, endpoint: u8, n: usize) -> Option<Packet> {
        if endpoint == 0 && (self.stage == Stage::StatusOut || self.stage == Stage::DataIn) && n == 0 {
            self.stage = Stage::None;
            return Some(handshake(PID_ACK));
        }
        Some(handshake(if endpoint == 0 && self.stage == Stage::Stall { PID_STALL } else { PID_NAK }))
    }

    fn onAck(&mut self) {
        let awaited = self.awaiting;
        self.awaiting = Await::None;
        match awaited {
            Await::Ctrl(n) => {
                self.offset += n;
                self.ctrlToggle = !self.ctrlToggle;
                if n < 8 || self.offset >= self.dataLen {
                    self.stage = Stage::StatusOut;
                }
            }
            Await::Status => {
                if let Some(address) = self.newAddress.take() {
                    self.address = address;
                }
                if let Some(config) = self.newConfig.take() {
                    self.toggle = false; // the endpoint starts again at DATA0
                    self.config = config;
                }
                self.stage = Stage::None;
            }
            Await::Report => {
                self.toggle = !self.toggle;
                self.counter += 1;
                self.stats.reports += 1;
            }
            Await::None => {}
        }
    }
}

// Host-side tests (the crate is no_std for the Pico, so run them on their own, from the repository root after the frames
// exist (make Build/Frames/Usb_rx.txt):
//   rustc --edition 2021 --test Pico/src/UsbDeviceCore.rs -o Build/UsbDeviceCoreTest && Build/UsbDeviceCoreTest
#[cfg(test)]
mod tests {
    use super::*;

    fn symbolsOf(p: &Packet) -> ([u8; MAX_SYMBOLS], usize) {
        let mut s = [0u8; MAX_SYMBOLS];
        let n = encode(p, &mut s);
        (s, n)
    }

    #[test]
    fn tokensAreTheKnownBytes() {
        assert_eq!(tokenPacket(PID_SETUP, 0, 0).bytes(), &[0x00, 0x10]);
        assert_eq!(tokenPacket(PID_IN, 1, 0).bytes(), &[0x01, 0xE8]);
        assert_eq!(tokenPacket(PID_OUT, 1, 0).bytes(), &[0x01, 0xE8]);
        assert_eq!(dataPacket(PID_DATA1, &[]).bytes(), &[0, 0]);
        assert_eq!(crc16(&[0x80, 6, 0, 1, 0, 0, 0x12, 0]), 0xF4E0); // E0 F4 on the wire, low byte first
    }

    #[test]
    fn syncIsKJKJKJKK() {
        let (s, _) = symbolsOf(&handshake(PID_ACK));
        assert_eq!(&s[..8], &[K, J, K, J, K, J, K, K]);
    }

    #[test]
    fn everyPacketRoundTripsAndEndsWithEop() {
        let mut seed = 12345u32;
        for _ in 0..500 {
            seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
            let len = (seed >> 24) as usize % 9;
            let mut data = [0u8; 8];
            for b in data.iter_mut() {
                seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
                *b = (seed >> 16) as u8;
            }
            for p in [dataPacket(PID_DATA0, &data[..len]), tokenPacket(PID_OUT, (seed >> 8) as u8 & 0x7F, (seed >> 4) as u8 & 0xF), handshake(PID_NAK)] {
                let (s, n) = symbolsOf(&p);
                assert_eq!(&s[n - 3..n], &[SE0, SE0, J]);
                assert_eq!(decode(&s[..n]), Some(p));
            }
        }
    }

    #[test]
    fn allOnesDataIsStuffedAndSurvives() {
        let p = dataPacket(PID_DATA1, &[0xFF; 8]);
        let (s, n) = symbolsOf(&p);
        assert!(n > 8 + 8 + 64 + 16 + 3);
        assert!(n <= MAX_SYMBOLS);
        assert_eq!(decode(&s[..n]), Some(p));
    }

    #[test]
    fn badInputIsRejected() {
        let (s, n) = symbolsOf(&handshake(PID_ACK));
        assert_eq!(decode(&s[..n - 3]), None); // no EOP
        let mut bad = s;
        bad[10] = if bad[10] == J { K } else { J }; // a flipped PID bit
        assert_eq!(decode(&bad[..n]), None);
        let mut sync = s;
        sync[0] = J; // SYNC must start with K
        assert_eq!(decode(&sync[..n]), None);
        let mut state = s;
        state[9] = 3;
        assert_eq!(decode(&state[..n]), None);
    }

    #[test]
    fn noiseLongerThanAnyPacketIsRejected() {
        let mut noise = [J; 2 * MAX_SYMBOLS];
        noise[0] = K;
        noise[2 * MAX_SYMBOLS - 1] = SE0;
        assert_eq!(decode(&noise), None);
    }

    #[test]
    fn aPacketThatEndsAtTheEndOfTheWordsReceivedLeavesAValidPosition() {
        let (s, n) = symbolsOf(&handshake(PID_ACK));
        // the first SE0 as the last symbol but one, and as the last: the rest of the EOP has not arrived
        for received in [n - 1, n - 2] {
            let (first, next) = findPacket(&s[..received], 0).unwrap();
            assert_eq!((first, next), (0, received));
            assert_eq!(findPacket(&s[..received], next), None);
        }
        // the rest of that EOP, when it comes, is not taken for a packet
        assert_eq!(findPacket(&s[..n], n - 2), None);
    }

    fn setup(d: &mut Device, request: [u8; 8]) -> Option<Packet> {
        d.handle(&tokenPacket(PID_SETUP, d.address, 0));
        d.handle(&dataPacket(PID_DATA0, &request))
    }

    #[test]
    fn deviceDescriptorInThreeChunks() {
        let mut d = Device::new();
        assert_eq!(setup(&mut d, [0x80, 6, 0, 1, 0, 0, 18, 0]), Some(handshake(PID_ACK)));
        let mut got = [0u8; 18];
        let mut n = 0;
        let mut toggle = PID_DATA1;
        for size in [8, 8, 2] {
            let a = d.handle(&tokenPacket(PID_IN, 0, 0)).unwrap();
            assert_eq!(a.pid, toggle);
            assert_eq!(a.len, size + 2);
            got[n..n + size].copy_from_slice(&a.payload[..size]);
            n += size;
            d.handle(&handshake(PID_ACK));
            toggle = if toggle == PID_DATA1 { PID_DATA0 } else { PID_DATA1 };
        }
        assert_eq!(got, DEVICE_DESCRIPTOR);
        d.handle(&tokenPacket(PID_OUT, 0, 0));
        assert_eq!(d.handle(&dataPacket(PID_DATA1, &[])), Some(handshake(PID_ACK)));
    }

    #[test]
    fn setAddressTakesEffectAfterTheStatusStage() {
        let mut d = Device::new();
        setup(&mut d, [0, 5, 9, 0, 0, 0, 0, 0]);
        assert_eq!(d.address, 0);
        let a = d.handle(&tokenPacket(PID_IN, 0, 0)).unwrap();
        assert_eq!((a.pid, a.len), (PID_DATA1, 2));
        assert_eq!(d.address, 0);
        d.handle(&handshake(PID_ACK));
        assert_eq!(d.address, 9);
        assert_eq!(d.handle(&tokenPacket(PID_IN, 0, 0)), None);
    }

    #[test]
    fn reportsAdvanceOnlyWhenAcknowledged() {
        let mut d = Device::new();
        d.address = 5;
        d.config = 1;
        let first = d.handle(&tokenPacket(PID_IN, 5, 1)).unwrap();
        assert_eq!(d.handle(&tokenPacket(PID_IN, 5, 1)), Some(first)); // not acknowledged: the same report again
        d.handle(&handshake(PID_ACK));
        let next = d.handle(&tokenPacket(PID_IN, 5, 1)).unwrap();
        assert_eq!(next.pid, PID_DATA1);
        assert_eq!(&next.payload[..2], &[1, 0xFE]);
    }

    #[test]
    fn setConfigurationRestartsTheReportsAtData0() {
        let mut d = Device::new();
        d.address = 5;
        d.config = 1;
        d.handle(&tokenPacket(PID_IN, 5, 1)).unwrap();
        d.handle(&handshake(PID_ACK)); // the next report would be DATA1
        setup(&mut d, [0, 9, 1, 0, 0, 0, 0, 0]);
        d.handle(&tokenPacket(PID_IN, 5, 0)).unwrap();
        d.handle(&handshake(PID_ACK));
        assert_eq!(d.handle(&tokenPacket(PID_IN, 5, 1)).unwrap().pid, PID_DATA0);
    }

    #[test]
    fn unknownRequestsAreStalledAndOtherAddressesIgnored() {
        let mut d = Device::new();
        assert_eq!(setup(&mut d, [0x40, 0x77, 0, 0, 0, 0, 0, 0]), Some(handshake(PID_ACK)));
        assert_eq!(d.handle(&tokenPacket(PID_IN, 0, 0)), Some(handshake(PID_STALL)));
        d.address = 5;
        assert_eq!(d.handle(&tokenPacket(PID_IN, 6, 0)), None);
        assert_eq!(d.handle(&dataPacket(PID_DATA0, &[0; 8])), None);
    }

    // ------------------------------------------------------------------------ against the Python model
    /// The engine's UsbHost program and the wire, as far as the words go (the Python BusModel, in Rust).
    struct Bus {
        device: Device,
        command: Option<(usize, usize)>,
        tx: Vec<u32>,
    }

    impl Bus {
        fn feed(&mut self, words: &[u32]) -> Vec<u32> {
            let mut produced = Vec::new();
            for &word in words {
                match self.command {
                    None => {
                        self.command = Some(((word & 15) as usize, ((word >> 4) & 15) as usize));
                        self.tx.clear();
                        if word & 15 == 0 {
                            produced.extend(self.execute());
                        }
                    }
                    Some((nTx, _)) => {
                        self.tx.push(word);
                        if self.tx.len() == nTx {
                            produced.extend(self.execute());
                        }
                    }
                }
            }
            produced
        }

        fn execute(&mut self) -> Vec<u32> {
            let (nTx, nRx) = self.command.take().unwrap();
            let mut answer = None;
            if nTx > 0 {
                let symbols: Vec<u8> = self.tx.iter().flat_map(|w| (0..16).map(move |i| ((w >> (2 * i)) & 3) as u8)).collect();
                if symbols[..16].iter().all(|&s| s == SE0) || symbols.iter().filter(|&&s| s == SE0).count() > 16 {
                    self.device.reset();
                } else {
                    let mut position = 0;
                    while let Some(offset) = symbols[position..].iter().position(|&s| s == K) {
                        let first = position + offset;
                        let end = (first..symbols.len().saturating_sub(2))
                            .find(|&i| symbols[i] == SE0 && symbols[i + 1] == SE0 && symbols[i + 2] == J)
                            .map_or(symbols.len(), |i| i + 3);
                        answer = decode(&symbols[first..end]).and_then(|p| self.device.handle(&p));
                        position = end;
                    }
                }
            }
            if nRx == 0 {
                return Vec::new();
            }
            let answer = match answer {
                Some(a) => a,
                None => return vec![0xFFFF_FFFF],
            };
            let (s, n) = symbolsOf(&answer);
            let mut words = vec![0xAAAA_AAAAu32; nRx];
            for w in 0..nRx {
                for i in 0..16 {
                    let index = w * 16 + i;
                    if index < n {
                        words[w] = (words[w] & !(3 << (2 * i))) | ((s[index] as u32) << (2 * i));
                    }
                }
            }
            words
        }
    }

    fn readHexFrame(path: &str) -> Vec<u32> {
        let text = std::fs::read_to_string(path).unwrap_or_else(|_| panic!("{path} is missing: run `make Build/Frames/Usb_rx.txt` first"));
        let bytes: Vec<u8> = text.split_whitespace().map(|t| u8::from_str_radix(t, 16).unwrap()).collect();
        let count = bytes[3] as usize;
        (0..count).map(|i| u32::from_le_bytes([bytes[4 + 4 * i], bytes[5 + 4 * i], bytes[6 + 4 * i], bytes[7 + 4 * i]])).collect()
    }

    #[test]
    fn theWholeEnumerationAgreesWithThePythonModelWordForWord() {
        let rx: Vec<usize> = std::fs::read_to_string("Build/Frames/Usb_rx.txt")
            .expect("Build/Frames/Usb_rx.txt is missing: run `make Build/Frames/Usb_rx.txt` first")
            .split_whitespace()
            .map(|t| t.parse().unwrap())
            .collect();
        let expected: Vec<u32> = std::fs::read_to_string("Build/Frames/Usb_exp.txt").unwrap().split_whitespace().map(|t| u32::from_str_radix(t, 16).unwrap()).collect();
        let mut bus = Bus { device: Device::new(), command: None, tx: Vec::new() };
        let mut got = Vec::new();
        for (i, &count) in rx.iter().enumerate() {
            let produced = bus.feed(&readHexFrame(&format!("Build/Frames/Usb_{i}.hex")));
            assert_eq!(produced.len(), count, "frame {i}");
            got.extend(produced);
        }
        assert_eq!(got.len(), expected.len());
        for (i, (g, e)) in got.iter().zip(expected.iter()).enumerate() {
            assert_eq!(g, e, "RX word {i}");
        }
        assert_eq!((bus.device.address, bus.device.config, bus.device.counter), (5, 1, 3));
        assert_eq!(bus.device.stats.resets, 1);
    }
}
