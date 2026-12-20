// Programs and settings for the PioBlocks of a testbench (PioBlockDut, or a single PioBlock with the same port names).
//   PioProgram  an assembled program: the words of Build/<Name>.hex and the wrap and side-set settings of
//               Build/<Name>.json (both written by Tools/PioToHex, see Pio.mk), or words given directly
//   BlockConfig the other settings of a block, with the defaults of a hand-wired engine (divider 1, both shifts right,
//               no autopush or autopull, no CRC)
//   setBlock()  puts a program's settings and a BlockConfig on block i of the model (its ports are arrays)
// The program words are written into the block's program RAM through its write port, one per clock (see
// PioEngineTb.cpp); an address past the program reads 0 (`jmp 0`).
#pragma once

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

constexpr int PROG_WORDS = 64;      // 2**PioIsaPkg::PROG_ADDR_BITS

struct PioProgram {
    std::vector<uint16_t> words;
    unsigned wrapBottom = 0, wrapTop = 0, sideSetCount = 0;
    bool     sideSetOpt = false, sideSetPindirs = false, relativeJumps = false;

    uint16_t word(unsigned addr) const { return addr < words.size() ? words[addr] : 0; }

    // Build/<name>.hex and Build/<name>.json; exits when they cannot be read (make builds them first)
    static PioProgram load(const std::string &name) {
        PioProgram p;
        std::string base = "Build/" + name;
        std::FILE *f = std::fopen((base + ".hex").c_str(), "r");
        if (!f) fail(base + ".hex");
        unsigned v;
        while (std::fscanf(f, "%x", &v) == 1) p.words.push_back(static_cast<uint16_t>(v));
        std::fclose(f);
        if (p.words.empty() || p.words.size() > PROG_WORDS) fail(base + ".hex (size)");

        f = std::fopen((base + ".json").c_str(), "r");
        if (!f) fail(base + ".json");
        std::string json;
        for (int c; (c = std::fgetc(f)) != EOF;) json += static_cast<char>(c);
        std::fclose(f);
        p.wrapBottom     = static_cast<unsigned>(number(json, "wrapBottom"));
        p.wrapTop        = static_cast<unsigned>(number(json, "wrapTop"));
        p.sideSetCount   = static_cast<unsigned>(number(json, "sideSetCount"));
        p.sideSetOpt     = flag(json, "sideSetOpt");
        p.sideSetPindirs = flag(json, "sideSetPindirs");
        p.relativeJumps  = flag(json, "relativeJumps");
        return p;
    }

private:
    [[noreturn]] static void fail(const std::string &what) {
        std::printf("FAIL: cannot read %s\n", what.c_str());
        std::exit(1);
    }

    // the text after "key": in the JSON PioToHex writes (one flat object)
    static std::string value(const std::string &json, const char *key) {
        size_t at = json.find("\"" + std::string(key) + "\"");
        if (at == std::string::npos) fail(std::string("the key ") + key);
        at = json.find(':', at) + 1;
        while (json[at] == ' ') at++;
        return json.substr(at, json.find_first_of(",}\n", at) - at);
    }
    static long number(const std::string &json, const char *key) { return std::strtol(value(json, key).c_str(), nullptr, 10); }
    static bool flag(const std::string &json, const char *key) { return value(json, key) == "true"; }
};

struct BlockConfig {
    unsigned clkDivInt = 1, clkDivFrac = 0;
    unsigned inBase = 0, outBase = 0, outCount = 0, setBase = 0, setCount = 0, sideBase = 0, jmpPin = 0;
    uint32_t pinsOutInit = 0, pinsDirInit = 0;
    unsigned padOeInvert = 0;
    bool     inShiftRight = true, outShiftRight = true, autoPush = false, autoPull = false;
    unsigned pushThresh = 0, pullThresh = 0, statusSel = 0, statusN = 0;
    bool     joinRx = false;              // FJOIN_RX: the TX FIFO's memory as the RX FIFO
    bool     crcReflected = false, crcFeedIn = false, crcFeedOut = false;
    uint32_t crcPoly = 0, crcInit = 0, crcXorOut = 0, crcResidue = 0;
};

// the settings of block i: wrap and side-set from the program, the rest from the BlockConfig
template <class Model>
void setBlock(Model &dut, int i, const PioProgram &p, const BlockConfig &c) {
    dut.wrapBottom[i]     = p.wrapBottom;
    dut.wrapTop[i]        = p.wrapTop;
    dut.sideSetCount[i]   = p.sideSetCount;
    dut.sideSetOpt[i]     = p.sideSetOpt;
    dut.sideSetPindirs[i] = p.sideSetPindirs;
    dut.relativeJumps[i]  = p.relativeJumps;
    dut.clkDivInt[i]      = c.clkDivInt;
    dut.clkDivFrac[i]     = c.clkDivFrac;
    dut.inBase[i]         = c.inBase;
    dut.outBase[i]        = c.outBase;
    dut.outCount[i]       = c.outCount;
    dut.setBase[i]        = c.setBase;
    dut.setCount[i]       = c.setCount;
    dut.sideBase[i]       = c.sideBase;
    dut.jmpPin[i]         = c.jmpPin;
    dut.pinsOutInit[i]    = c.pinsOutInit;
    dut.pinsDirInit[i]    = c.pinsDirInit;
    dut.padOeInvert[i]    = c.padOeInvert;
    dut.inShiftRight[i]   = c.inShiftRight;
    dut.outShiftRight[i]  = c.outShiftRight;
    dut.autoPush[i]       = c.autoPush;
    dut.autoPull[i]       = c.autoPull;
    dut.pushThresh[i]     = c.pushThresh;
    dut.pullThresh[i]     = c.pullThresh;
    dut.joinRx[i]         = c.joinRx;
    dut.statusSel[i]      = c.statusSel;
    dut.statusN[i]        = c.statusN;
    dut.crcReflected[i]   = c.crcReflected;
    dut.crcFeedIn[i]      = c.crcFeedIn;
    dut.crcFeedOut[i]     = c.crcFeedOut;
    dut.crcPoly[i]        = c.crcPoly;
    dut.crcInit[i]        = c.crcInit;
    dut.crcXorOut[i]      = c.crcXorOut;
    dut.crcResidue[i]     = c.crcResidue;
}
