// What the Ethernet benches share: the frames of Tools/PioEthernet.py script (Eth_frames.txt), the decoding of EthMacRX's
// words (PioLoadTopRMIITb; the format is in EthMacRX.pio) and of EthMacRXFcs's records (PioAsicEthernetTb; EthMacRXFcs.pio).
#pragma once

#include <cstdint>
#include <fstream>
#include <string>
#include <vector>

constexpr size_t ETH_START_NIBBLES = 16;       // preamble and SFD: what the receiver does not pass on

struct LineFrame {
    int                  dataFrames;           // data frames (Eth_<k>.hex) of its words
    std::vector<uint8_t> nibbles;              // on the line, preamble and SFD included
};

// Eth_frames.txt: one line per frame, the number of its data frames and its nibbles in hex
inline std::vector<LineFrame> readExpected(const std::string &path) {
    std::vector<LineFrame> out;
    std::ifstream in(path);
    int chunks;
    std::string digits;
    while (in >> chunks >> digits) {
        LineFrame f{chunks, {}};
        for (char c : digits) f.nibbles.push_back(static_cast<uint8_t>(std::stoi(std::string(1, c), nullptr, 16)));
        out.push_back(f);
    }
    return out;
}

// one RX word of EthMacRX: its nibbles, and whether it ends a frame (bit 31 clear: the end sample at the top, then the
// frame's last nibbles going down while their RX_DV bit is set)
inline bool wordNibbles(uint32_t word, std::vector<uint8_t> &out, bool &bad) {
    if (word >> 31) {
        for (int j = 0; j < 6; j++) {
            const uint32_t sample = (word >> (2 + 5 * j)) & 0x1F;
            if (!(sample & 0x10)) bad = true;
            out.push_back(sample & 0xF);
        }
        return false;
    }
    std::vector<uint8_t> last;
    int m = 2;
    for (; m <= 6; m++) {
        const uint32_t sample = (word >> (32 - 5 * m)) & 0x1F;
        if (!(sample & 0x10)) break;
        last.push_back(sample & 0xF);
    }
    const int used = 5 * m - 5;                    // the end sample and the nibbles above
    if (used < 32 && (word & ((1u << (32 - used)) - 1)) != 0) bad = true;
    out.insert(out.end(), last.rbegin(), last.rend());
    return true;
}

// EthMacRXFcs: one record per frame, RECORD_WORDS words (the format is in EthMacRXFcs.pio)
constexpr int RECORD_WORDS = 64;
constexpr int RECORD_DATA_WORDS = RECORD_WORDS - 1;

struct RecordFrame {
    std::vector<uint8_t> nibbles;              // the stored nibbles, in line order
    bool                 cut = false;          // the frame was longer than the record holds
    bool                 fcsGood = false;      // the engine's CRC check of the whole frame
    bool                 bad = false;          // the record is not well formed
};

inline RecordFrame decodeRecord(const std::vector<uint32_t> &words) {
    RecordFrame f;
    if (words.size() != RECORD_WORDS) {
        f.bad = true;
        return f;
    }
    const uint32_t status = words[RECORD_DATA_WORDS];
    const int lastField = status & 0xF, padding = (status >> 4) & 0x3F;
    f.fcsGood = (status >> 10) & 1;
    f.cut = lastField == 15;
    if (status >> 11) f.bad = true;
    if (f.cut) {
        if (padding) f.bad = true;
        for (int w = 0; w < RECORD_DATA_WORDS; w++)
            for (int j = 0; j < 8; j++) f.nibbles.push_back((words[w] >> (4 * j)) & 0xF);
        return f;
    }
    if (lastField >= 8) {
        f.bad = true;
        return f;
    }
    const int stored = RECORD_DATA_WORDS - padding, rest = 7 - lastField;
    for (int w = stored; w < RECORD_DATA_WORDS; w++)
        if (words[w]) f.bad = true;
    if (rest && !stored) {
        f.bad = true;
        return f;
    }
    const int whole = stored - (rest ? 1 : 0);
    for (int w = 0; w < whole; w++)
        for (int j = 0; j < 8; j++) f.nibbles.push_back((words[w] >> (4 * j)) & 0xF);
    if (rest) {
        const uint32_t last = words[whole];
        if (last & ((1u << (32 - 4 * rest)) - 1)) f.bad = true;
        for (int j = 0; j < rest; j++) f.nibbles.push_back((last >> (32 - 4 * rest + 4 * j)) & 0xF);
    }
    return f;
}

// whether nibbles (low bit of each first, as on the line) end with their good FCS: the CRC-32 register at the residue
inline bool crcResidueOk(const std::vector<uint8_t> &nibbles, size_t from = 0) {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = from; i < nibbles.size(); i++)
        for (int b = 0; b < 4; b++) {
            const uint32_t feedback = (crc ^ (nibbles[i] >> b)) & 1;
            crc = (crc >> 1) ^ (feedback ? 0xEDB88320u : 0);
        }
    return crc == 0xDEBB20E3u;
}
