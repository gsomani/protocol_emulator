// Frame helpers for the byte-level loader testbenches (ProgramLoaderTb, DataPushTb).
// Frames are built by hand here, independent of Tools/PioFrame.py.
//   buildFrame(type, lenField, nWords)  load-frame layout (43 config bytes + words)
//   good(nWords)                        a correct load frame with nWords instruction words
//   buildData(lenField, nWords)         data frame, word i = dataWord(i)
// The result is in `frame`, with the checksum set (it can be damaged afterwards).
#pragma once

#include <cstdint>
#include <vector>

struct FrameBuild {
    std::vector<uint8_t> frame;

    static constexpr int HEADER = 43;     // configuration bytes of a load frame

    // byte i of the 43 configuration bytes of a load frame
    static uint8_t hdrByte(int i) {
        static const uint8_t HDR[HEADER] = {
            0x03, 0x09, 0x1B,                       // wrap 3..9, side-set 3 bits opt pindirs
            0x34, 0x12, 0x56,                       // divider 0x1234 + 0x56/256
            0x07, 0x08, 0x1F,                       // inBase outBase outCount
            0x0A, 0x05, 0x0C, 0x0D,
            0x0A, 0x11, 0x12,                       // shift flags, thresholds
            0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88,
            0x15,                                   // status: sel 1, n 10
            0x13,                                   // padOeInvert
            0xE0,                                   // CRC: reflected, feedIn, feedOut
            0x01, 0xA0, 0x00, 0x00,                 // crcPoly 0xA001
            0xFF, 0xFF, 0x00, 0x00,                 // crcInit 0xFFFF
            0x78, 0x56, 0x34, 0x12,                 // crcXorOut 0x12345678
            0x9A, 0xBC, 0xDE, 0xF0,                 // crcResidue 0xF0DEBC9A
        };
        return HDR[i];
    }

    static uint16_t wordOf(int i) {
        return static_cast<uint16_t>((static_cast<uint8_t>(0xA0 + i) << 8) | static_cast<uint8_t>(0x10 + i));
    }

    static uint32_t dataWord(int i) {
        return static_cast<uint32_t>(static_cast<uint8_t>(0xD0 + i)) << 24 | static_cast<uint32_t>(static_cast<uint8_t>(0xC0 + i)) << 16 |
               static_cast<uint32_t>(static_cast<uint8_t>(0xB0 + i)) << 8 | static_cast<uint8_t>(0xA0 + i);
    }

    // number of bytes in the frame
    int frameBytes() const { return static_cast<int>(frame.size()); }

    // set the checksum byte so that type..checksum sums to 0
    void sealFrame() {
        uint8_t s = 0;
        for (size_t i = 2; i + 1 < frame.size(); i++) s = static_cast<uint8_t>(s + frame[i]);
        frame.back() = static_cast<uint8_t>(0 - s);
    }

    void buildFrame(uint8_t frameType, int lenField, int nWords) {
        frame.assign(4 + HEADER + 2 * nWords + 1, 0);
        frame[0] = 0xA5;  frame[1] = 0x5A;  frame[2] = frameType;  frame[3] = static_cast<uint8_t>(lenField);
        for (int i = 0; i < HEADER; i++) frame[4 + i] = hdrByte(i);
        for (int k = 0; k < nWords; k++) {
            frame[4 + HEADER + 2 * k]     = wordOf(k) & 0xFF;
            frame[4 + HEADER + 2 * k + 1] = wordOf(k) >> 8;
        }
        sealFrame();
    }

    void good(int nWords) { buildFrame(0x01, nWords, nWords); }

    void buildData(int lenField, int nWords) {
        frame.assign(4 + 4 * nWords + 1, 0);
        frame[0] = 0xA5;  frame[1] = 0x5A;  frame[2] = 0x02;  frame[3] = static_cast<uint8_t>(lenField);
        for (int k = 0; k < nWords; k++) {
            uint32_t w = dataWord(k);
            for (int b = 0; b < 4; b++) frame[4 + 4 * k + b] = static_cast<uint8_t>(w >> (8 * b));
        }
        sealFrame();
    }
};
