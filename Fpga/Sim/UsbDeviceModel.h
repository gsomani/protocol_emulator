// A low-speed USB device for the testbench, clocked at the core's 30 MHz (20 clocks a bit, 1.5 Mbps). It is the C++ twin of
// Tools/UsbDeviceModel.py: the same descriptors and the same answers, written independently so that the testbench, which
// compares what the engine returns with the words the Python model predicts, checks both.
//
//  * it watches D+ and D-: a K after idle starts a packet; every 20 clocks from the middle of the first bit it samples a
//    symbol until it sees SE0 (EOP); a long SE0 (400 clocks, 22 bit times) is a bus reset;
//  * the packet is decoded (SYNC, NRZI, bit unstuffing, PID, CRC5 and CRC16) and answered 4.5 bit times after the EOP
//    began; the answer is driven symbol by symbol and the device then releases the line (its pull-up on D- and the host's
//    pull-downs, in the testbench's bus resolver, make the idle J).
//  * no time-out between a token and its data packet: the host is behind a serial link (Tools/PioUsb.py).
#pragma once

#include <cstdint>
#include <vector>

namespace usbmodel {

constexpr int J = 2, K = 1, SE0 = 0;                       // symbols: bit 0 is D+, bit 1 is D-
constexpr int PID_OUT = 1, PID_IN = 9, PID_SOF = 5, PID_SETUP = 13, PID_DATA0 = 3, PID_DATA1 = 11;
constexpr int PID_ACK = 2, PID_NAK = 10, PID_STALL = 14;
constexpr int BIT_CLOCKS = 20;                             // 1.5 Mbps at the core's 30 MHz

using Bytes = std::vector<uint8_t>;

struct Packet {
    int   pid = 0;
    Bytes payload;
};

inline int crc5(unsigned value, int bits = 11) {
    unsigned crc = 0x1F;
    for (int i = 0; i < bits; i++) {
        unsigned feedback = ((crc >> 4) & 1) ^ ((value >> i) & 1);
        crc = (crc << 1) & 0x1F;
        if (feedback) crc ^= 0x05;
    }
    crc ^= 0x1F;
    unsigned reversed = 0;
    for (int i = 0; i < 5; i++) reversed |= ((crc >> i) & 1) << (4 - i);
    return static_cast<int>(reversed);
}

inline int crc16(const Bytes &data) {
    unsigned crc = 0xFFFF;
    for (uint8_t byte : data) {
        crc ^= byte;
        for (int i = 0; i < 8; i++) crc = (crc & 1) ? (crc >> 1) ^ 0xA001 : crc >> 1;
    }
    return static_cast<int>(crc ^ 0xFFFF);
}

inline Packet handshake(int pid) { return Packet{pid, {}}; }

inline Packet tokenPacket(int pid, int address, int endpoint) {
    unsigned field = (address & 0x7F) | ((endpoint & 0xF) << 7);
    field |= static_cast<unsigned>(crc5(field)) << 11;
    return Packet{pid, {static_cast<uint8_t>(field & 0xFF), static_cast<uint8_t>(field >> 8)}};
}

inline Packet dataPacket(int pid, const Bytes &data) {
    Packet p{pid, data};
    int crc = crc16(data);
    p.payload.push_back(static_cast<uint8_t>(crc & 0xFF));
    p.payload.push_back(static_cast<uint8_t>(crc >> 8));
    return p;
}

inline std::vector<int> encode(const Packet &p) {
    std::vector<int> bits = {0, 0, 0, 0, 0, 0, 0, 1};                     // SYNC
    Bytes bytes;
    bytes.push_back(static_cast<uint8_t>(p.pid | ((~p.pid & 0xF) << 4)));
    bytes.insert(bytes.end(), p.payload.begin(), p.payload.end());
    for (uint8_t b : bytes)
        for (int i = 0; i < 8; i++) bits.push_back((b >> i) & 1);
    std::vector<int> symbols;
    int ones = 0, level = J;
    auto put = [&](int bit) {
        if (!bit) level = (level == J) ? K : J;
        symbols.push_back(level);
    };
    for (int bit : bits) {
        put(bit);
        ones = bit ? ones + 1 : 0;
        if (ones == 6) { put(0); ones = 0; }                                // bit stuffing
    }
    symbols.push_back(SE0);
    symbols.push_back(SE0);
    symbols.push_back(J);
    return symbols;
}

// sampled symbols starting at the first K of SYNC, up to and including the first SE0; false for anything malformed
inline bool decode(const std::vector<int> &symbols, Packet &out) {
    size_t end = 0;
    while (end < symbols.size() && symbols[end] != SE0) end++;
    if (end == symbols.size()) return false;
    std::vector<int> bits;
    int level = J;
    for (size_t i = 0; i < end; i++) {
        if (symbols[i] != J && symbols[i] != K) return false;
        bits.push_back(symbols[i] == level ? 1 : 0);
        level = symbols[i];
    }
    static const int sync[8] = {0, 0, 0, 0, 0, 0, 0, 1};
    if (bits.size() < 8) return false;
    for (int i = 0; i < 8; i++)
        if (bits[i] != sync[i]) return false;
    std::vector<int> body;
    int ones = 0;
    for (size_t i = 0; i < bits.size(); i++) {
        body.push_back(bits[i]);
        ones = bits[i] ? ones + 1 : 0;
        if (ones == 6 && i + 1 < bits.size()) {
            if (bits[i + 1] != 0) return false;                            // stuffing error
            i++;
            ones = 0;
        }
    }
    body.erase(body.begin(), body.begin() + 8);
    if (body.size() < 8 || body.size() % 8) return false;
    Bytes data;
    for (size_t b = 0; b < body.size(); b += 8) {
        int v = 0;
        for (int i = 0; i < 8; i++) v |= body[b + i] << i;
        data.push_back(static_cast<uint8_t>(v));
    }
    int pid = data[0] & 0xF;
    if ((data[0] >> 4) != (~pid & 0xF)) return false;
    out.pid = pid;
    out.payload.assign(data.begin() + 1, data.end());
    return true;
}

inline bool tokenFields(const Packet &p, int &address, int &endpoint) {
    if (p.payload.size() != 2) return false;
    unsigned field = p.payload[0] | (p.payload[1] << 8);
    if ((field >> 11) != static_cast<unsigned>(crc5(field & 0x7FF))) return false;
    address  = field & 0x7F;
    endpoint = (field >> 7) & 0xF;
    return true;
}

inline bool dataBytes(const Packet &p, Bytes &data) {
    if (p.payload.size() < 2) return false;
    data.assign(p.payload.begin(), p.payload.end() - 2);
    int crc = p.payload[p.payload.size() - 2] | (p.payload.back() << 8);
    return crc == crc16(data);
}

const Bytes DEVICE_DESCRIPTOR = {18, 1, 0x10, 0x01, 0xFF, 0, 0, 8, 0x09, 0x12, 0x01, 0x00, 0x00, 0x01, 0, 0, 0, 1};
const Bytes CONFIG_DESCRIPTOR = {9, 2, 25, 0, 1, 1, 0, 0x80, 50, 9, 4, 0, 0, 1, 0xFF, 0, 0, 0, 7, 5, 0x81, 3, 8, 0, 10};

class Device {
public:
    // what the device does to answer one packet: true and the packet, or false for silence
    bool handle(const Packet &p, Packet &answer) {
        int address, endpoint;
        if (p.pid == PID_SETUP || p.pid == PID_OUT || p.pid == PID_IN || p.pid == PID_SOF) {
            if (!tokenFields(p, address, endpoint)) { pendingKind = 0; return false; }
            if (p.pid == PID_SOF) return false;
            if (address != this->address) { pendingKind = 0; return false; }
            if (p.pid == PID_IN) { pendingKind = 0; return onIn(endpoint, answer); }
            pendingKind = p.pid;
            pendingEndpoint = endpoint;
            return false;
        }
        if (p.pid == PID_DATA0 || p.pid == PID_DATA1) {
            int kind = pendingKind;
            pendingKind = 0;
            Bytes data;
            if (!dataBytes(p, data) || kind == 0) return false;
            return kind == PID_SETUP ? onSetup(data, answer) : onOut(pendingEndpoint, data, answer);
        }
        if (p.pid == PID_ACK) onAck();
        return false;
    }

    void reset() {
        address = 0; config = 0; pendingKind = 0; ctrlStage = NONE; awaitKind = 0; toggle = 0;
        resets++;
    }

    int address = 0, config = 0, resets = 0;
    unsigned counter = 0;

private:
    enum Stage { NONE, DATA_IN, STATUS_IN, STATUS_OUT, STALL };

    bool onSetup(const Bytes &d, Packet &answer) {
        if (d.size() != 8) return false;
        int value  = d[2] | (d[3] << 8);
        size_t len = d[6] | (d[7] << 8);
        ctrlStage = STALL; ctrlData.clear(); ctrlOffset = 0; ctrlToggle = 1;
        if (d[0] == 0x80 && d[1] == 6) {
            int kind = value >> 8, index = value & 0xFF;
            const Bytes *src = nullptr;
            if (index == 0 && kind == 1) src = &DEVICE_DESCRIPTOR;
            if (index == 0 && kind == 2) src = &CONFIG_DESCRIPTOR;
            if (src) { ctrlStage = DATA_IN; ctrlData.assign(src->begin(), src->begin() + std::min(len, src->size())); }
        } else if (d[0] == 0x80 && d[1] == 8) {
            ctrlStage = DATA_IN;
            ctrlData = Bytes{static_cast<uint8_t>(config)};
            ctrlData.resize(std::min<size_t>(len, 1));
        } else if (d[0] == 0 && d[1] == 5) {
            ctrlStage = STATUS_IN; newAddress = value & 0x7F; applyAddress = true; applyConfig = false;
        } else if (d[0] == 0 && d[1] == 9) {
            ctrlStage = STATUS_IN; newConfig = value & 0xFF; applyConfig = true; applyAddress = false;
        }
        answer = handshake(PID_ACK);
        return true;
    }

    bool onIn(int endpoint, Packet &answer) {
        if (endpoint == 0) {
            if (ctrlStage == NONE) { answer = handshake(PID_NAK); return true; }
            if (ctrlStage == DATA_IN) {
                size_t n = std::min<size_t>(8, ctrlData.size() - std::min(ctrlOffset, ctrlData.size()));
                Bytes chunk(ctrlData.begin() + std::min(ctrlOffset, ctrlData.size()), ctrlData.begin() + std::min(ctrlOffset, ctrlData.size()) + n);
                awaitKind = 1; awaitLength = n;
                answer = dataPacket(ctrlToggle ? PID_DATA1 : PID_DATA0, chunk);
                return true;
            }
            if (ctrlStage == STATUS_IN) { awaitKind = 2; answer = dataPacket(PID_DATA1, {}); return true; }
            if (ctrlStage == STALL) { answer = handshake(PID_STALL); return true; }
            answer = handshake(PID_NAK);
            return true;
        }
        if (endpoint == 1 && config == 1) {
            awaitKind = 3;
            Bytes report = {static_cast<uint8_t>(counter & 0xFF), static_cast<uint8_t>(~counter & 0xFF), 0x55, 0xAA, 0, 0, 0, 0};
            answer = dataPacket(toggle ? PID_DATA1 : PID_DATA0, report);
            return true;
        }
        answer = handshake(PID_STALL);
        return true;
    }

    bool onOut(int endpoint, const Bytes &data, Packet &answer) {
        if (endpoint == 0 && (ctrlStage == STATUS_OUT || ctrlStage == DATA_IN) && data.empty()) {
            ctrlStage = NONE;
            answer = handshake(PID_ACK);
            return true;
        }
        answer = handshake(endpoint == 0 && ctrlStage == STALL ? PID_STALL : PID_NAK);
        return true;
    }

    void onAck() {
        int kind = awaitKind;
        awaitKind = 0;
        if (kind == 1) {
            ctrlOffset += awaitLength;
            ctrlToggle ^= 1;
            if (awaitLength < 8 || ctrlOffset >= ctrlData.size()) ctrlStage = STATUS_OUT;
        } else if (kind == 2) {
            if (applyAddress) address = newAddress;
            if (applyConfig) { config = newConfig; toggle = 0; }    // the endpoint starts again at DATA0
            ctrlStage = NONE;
        } else if (kind == 3) {
            toggle ^= 1;
            counter++;
        }
    }

    int    pendingKind = 0, pendingEndpoint = 0;
    Stage  ctrlStage = NONE;
    Bytes  ctrlData;
    size_t ctrlOffset = 0, awaitLength = 0;
    int    ctrlToggle = 1, awaitKind = 0, toggle = 0, newAddress = 0, newConfig = 0;
    bool   applyAddress = false, applyConfig = false;
};

// The device on the wire: clocked once per core clock with the levels it sees, it returns the levels it drives.
class Wire {
public:
    struct Out { bool oe, dp, dm; };

    Out step(bool dp, bool dm) {
        int line = (dm << 1) | dp;
        Out out{false, false, false};
        switch (phase) {
        case IDLE:
            se0Run = (line == SE0) ? se0Run + 1 : 0;
            if (se0Run == 400) device.reset();                     // a bus reset: 22 bit times of SE0
            if (line == K && previous == J) { phase = RECEIVING; clock = 0; symbols.clear(); se0Run = 0; }
            break;
        case RECEIVING:
            clock++;
            if (clock >= BIT_CLOCKS / 2 && (clock - BIT_CLOCKS / 2) % BIT_CLOCKS == 0) {
                symbols.push_back(line);
                if (line == SE0) {                                 // EOP began: decode, then answer after the turnaround
                    Packet p, answer;
                    packets++;
                    if (!decode(symbols, p)) {
                        bad++;
                        phase = RECOVER; recover = 0;
                    } else if (device.handle(p, answer)) {
                        txSymbols = encode(answer);
                        phase = TURNAROUND; clock = 0;
                    } else {
                        phase = RECOVER; recover = 0;
                    }
                }
            }
            break;
        case RECOVER:                                              // the rest of the EOP, then idle again
            if (++recover >= 3 * BIT_CLOCKS) phase = IDLE;
            break;
        case TURNAROUND:
            if (++clock >= BIT_CLOCKS * 9 / 2) { phase = SENDING; clock = 0; index = 0; }   // 4.5 bit times after the middle of the first SE0
            break;
        case SENDING: {
            int s = txSymbols[index];
            out = Out{true, s == K, s == J};
            if (++clock == BIT_CLOCKS) {
                clock = 0;
                if (++index == txSymbols.size()) { phase = IDLE; se0Run = 0; }
            }
            break;
        }
        }
        previous = line;
        return out;
    }

    Device device;
    int packets = 0, bad = 0;

private:
    enum Phase { IDLE, RECEIVING, RECOVER, TURNAROUND, SENDING };
    Phase            phase = IDLE;
    int              previous = J, clock = 0, recover = 0, se0Run = 0;
    size_t           index = 0;
    std::vector<int> symbols, txSymbols;
};

}  // namespace usbmodel
