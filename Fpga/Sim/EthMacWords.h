// What the Ethernet benches of the board top levels (PioLoadTopEthernetTb, PioLoadTopRMIITb) share: the frames of
// Tools/PioEthernet.py script (Build/Frames/Eth_frames.txt), and the decoding of EthMacRX's words (the format is in
// EthMacRX.pio).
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
