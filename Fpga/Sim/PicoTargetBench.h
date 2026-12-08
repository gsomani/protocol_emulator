// The Pico's PIO emulators against the FPGA's master (PioJtagTapPioTb, PioSwdTargetPioTb): the master is PioLoadCoreDut and
// the target a PioBlock that runs the Pico's program, with its FIFOs served by a C++ stand-in for core 1.
//   startTarget()  writes the target's program into its block and enables it
//   Core1Bench     a HostLinkBench that clocks the stand-in and connects it to the block's FIFOs
#pragma once

#include <string>

#include "HostLink.h"
#include "PioBlockBench.h"

// The target block has a plain program write port (progAddr, progData, progWrEn, wrapBottom, wrapTop, enable): write
// Build/<name>.hex into its first TARGET_WORDS words, one a clock, set its wrap from Build/<name>.json, check the wrap
// against the one expected, then enable the block.
constexpr int TARGET_WORDS = 32;

template <class Bench>
void startTarget(Bench &t, const std::string &name, unsigned wrapBottom, unsigned wrapTop) {
    PioProgram program = PioProgram::load(name);
    t.check((name + " fits in 32 words").c_str(), program.words.size() <= TARGET_WORDS, 1);
    for (int a = 0; a < TARGET_WORDS; a++) {        // the program is shorter: the rest reads 0
        t.delay(1);
        t.dut.progAddr = a;
        t.dut.progData = program.word(a);
        t.dut.progWrEn = 1;
        t.clocks(1);
    }
    t.dut.progWrEn   = 0;
    t.dut.wrapBottom = program.wrapBottom;
    t.dut.wrapTop    = program.wrapTop;
    t.check((name + " wraps " + std::to_string(wrapBottom) + " to " + std::to_string(wrapTop)).c_str(),
            (t.dut.wrapBottom << 8) | t.dut.wrapTop, (wrapBottom << 8) | wrapTop);
    t.dut.enable = 1;
    t.clocks(20);
}

// A HostLinkBench whose target block's FIFOs are served by Core (a stand-in for core 1 of the Pico, clocked like a register:
// it sees the FIFOs before every rising edge and its FIFO controls go to the design after it). Core has
// clock(rstN, enable, rxEmpty, rxData) and the members txWrEn, txWrData and rxRdEn. The design starts in reset (rstN = 0).
template <class Model, class Core>
class Core1Bench : public HostLinkBench<Model> {
public:
    Core1Bench(int argc, char **argv, double halfClkNs, double timeoutNs, double bitNs, int waitClocks)
        : HostLinkBench<Model>(argc, argv, halfClkNs, timeoutNs, bitNs, waitClocks) { this->dut.rstN = 0; }

    Core core1;

protected:
    void beforeRisingEdge() override {
        HostLinkBench<Model>::beforeRisingEdge();
        core1.clock(this->dut.rstN, this->dut.enable, this->dut.rxEmpty, this->dut.rxData);
    }

    void afterRisingEdge() override {
        this->dut.txWrEn   = core1.txWrEn;
        this->dut.txWrData = core1.txWrData;
        this->dut.rxRdEn   = core1.rxRdEn;
    }
};
