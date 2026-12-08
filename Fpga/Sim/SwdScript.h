// The SWD master's script and its checks, shared by PioSwdTb (a SwdTargetModel on the bus) and PioSwdTargetPioTb (the
// Pico's PIO SWD target emulator): the Swd program and the primitive frames come from Tools/PioLoad.py and
// Tools/PioSwd.py (Build/Frames/Swd*.hex, the plan with the RX word counts in Swd_rx.txt) and go in bit by bit on
// uartRx; the acknowledgements and RX words come out of uartTx. SWCLK is pad 0 and SWDIO pad 1 (PioPads, push-pull,
// with the bus pulled up).
// The script (PioSwd.py scriptPhases):
//   line reset, JTAG-to-SWD, line reset, TARGETSEL with the model's ID (nothing answers it)
//   read DPIDR       -> WAIT (the model's first answer), abort, then OK and the IDCODE 0BC12477
//   write CTRL/STAT 50000000, read it back -> F0000000 (the power-up requests are acknowledged)
//   write SELECT 00000010
// runSwdScript() checks every word that comes back, the bit timing the target saw (parity, acknowledge codes) and that
// the DP ended up with the written values.
#pragma once

#include <cstdint>
#include <cstdio>
#include <functional>
#include <string>
#include <vector>

#include "SwdTargetModel.h"

namespace swdscript {

constexpr int MAX_FRAMES = 24;

// the words the script gets back, in order (see PioSwd.py scriptPhases; Tools/SwdTargetCheck.py has the same list)
constexpr uint32_t EXPECTED[16] = {
    0xF0000000, 0x80000000,     // TARGETSEL: ack phase and one more turnaround read a floating (high) line
    0x50000000,                 // DPIDR request: turnaround 1, ACK = WAIT (010)
    0x80000000,                 // abort: the turnaround
    0x30000000,                 // DPIDR request again: ACK = OK (001)
    0x0BC12477, 0x80000000,     // the IDCODE; its parity (0) and the turnaround
    0x30000000,                 // CTRL/STAT write request: OK
    0x80000000,                 // turnaround before the data
    0x30000000,                 // CTRL/STAT read request: OK
    0xF0000000, 0x80000000,     // 50000000 plus the two acknowledge bits; parity (0) and turnaround
    0x30000000,                 // SELECT write request: OK
    0x80000000,                 // turnaround
    0xFFFFFFFE, 0xFFFFFFFE};    // not expected

// loadFrame: the master's load frame (its clock divider is in it); startTarget: run after the reset, before the
// load (the target's own setup); target: the debug port the checks read at the end
template <class Bench>
void runSwdScript(Bench &t, const std::string &loadFrame, const swdmodel::SwdTargetModel &target, const std::function<void()> &startTarget) {
    std::vector<int> rxWords(MAX_FRAMES + 1, 0);
    int frameCount = 0;
    if (std::FILE *f = std::fopen("Build/Frames/Swd_rx.txt", "r")) {
        int n;
        while (frameCount < MAX_FRAMES && std::fscanf(f, "%d", &n) == 1) rxWords[++frameCount] = n;
        std::fclose(f);
    }
    t.readFrameFile(0, loadFrame);
    for (int slot = 1; slot <= frameCount; slot++) t.readFrameFile(slot, "Build/Frames/Swd_" + std::to_string(slot - 1) + ".hex");
    t.clocks(5);
    t.delay(1);
    t.dut.rstN = 1;
    t.clocks(10);
    startTarget();
    t.check("frames read", frameCount, 13);
    t.check("load frame", t.frames[0].size() > 50, 1);
    t.check("idle SWCLK/SWDIO", t.dut.busValue, 3);

    t.sendSlot(0, "load");
    t.check("run", t.dut.run, 1);
    t.check("pad inversion off", t.dut.padOeInvertOut, 0);
    t.clocks(20);
    t.check("SWCLK idles high", t.dut.busValue & 1, 1);
    t.check("SWDIO released (pulled up)", (t.dut.busValue >> 1) & 1, 1);

    int ei = 0;
    for (int slot = 1; slot <= frameCount; slot++) {
        t.sendSlot(slot, "frame");
        for (int w = 0; w < rxWords[slot]; w++) {
            uint32_t got  = t.nextWord();
            uint32_t want = ei < 16 ? EXPECTED[ei] : 0xFFFFFFFE;
            t.check("word", got, want);
            if (got != want) std::printf("  (frame %d, word %d, expected index %d)\n", slot - 1, w, ei);
            ei++;
        }
    }
    t.check("all words checked", ei, 14);
    t.markConsumed();

    t.clocks(100);
    // what the debug port saw
    t.check("line resets seen", target.resetCount, 2);
    t.check("select sequence read as one bad request", target.badRequestCount, 1);
    t.check("TARGETSEL writes", target.tselCount, 1);
    t.check("target selected", target.selected, 1);
    t.check("requests", target.requestCount, 6);                     // TARGETSEL, DPIDR x2, CTRL/STAT x2, SELECT
    t.check("WAIT answers", target.waitCount, 1);
    t.check("OK answers", target.okCount, 4);
    t.check("data parity errors", target.dataParityErrors, 0);
    t.check("CTRL/STAT", target.ctrlStat, 0x50000000);
    t.check("SELECT", target.select, 0x00000010);
    t.check("last write data", target.lastWriteData, 0x00000010);
    t.check("SWCLK idles high at the end", t.dut.busValue & 1, 1);
    t.check("SWDIO idles low (driven by the host after a write phase)", (t.dut.busValue >> 1) & 1, 0);

    t.clocks(2000);
    t.check("no stray words and frames", t.strayBytes(), 0);
    t.check("no unread RX words", t.pendingWords(), 0);
    t.check("no unread acknowledgements", t.pendingAcks(), 0);
    t.check("uart errors", t.uartErrCount, 0);
}

}  // namespace swdscript
