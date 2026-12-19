// Time and clock handling shared by the C++ testbenches (Verilator).
//
// A testbench derives from ClockBench<VTopModel>, drives `dut` inputs, and advances
// simulated time with delay() (nanoseconds) or clocks() (rising edges). The clock input
// of the model must be called `clk`. The model may contain `#` delays (build with
// --timing): the model's own events and the clock edges are run in time order.
//
//   * The outputs a flip-flop would sample are read in beforeRisingEdge(), which runs just
//     before every rising edge, so it sees what the design had before that edge. Inputs set in
//     afterRisingEdge() change just after the edge, as if a flip-flop on the same clock drove them.
//   * The C++ models of the devices on the pins run in settle(), which is called after every
//     evaluation of the design (clock edges, wake-up times, inputs set by the testbench). It reads
//     the outputs and sets inputs; when it changed one it returns true and the design is evaluated
//     again at the same time, so a model reacts with no delay, and sees its own changes, like the
//     continuous assignments of a SystemVerilog model. A model that waits asks for a step at a
//     later time with wakeAtNs() (it needs no clock edge then).
//   * check() counts mismatches and prints them as `FAIL <name>: got <x> want <y>`;
//     finish() prints the PASS/FAILED line and gives the exit code (0 only without errors).
//   * Built with --trace, the run writes a waveform when started with +trace=<file.vcd>
//     (the timing diagrams of the website use that, see Tools/PioTimingFigures.py). Optional
//     +dumpStartNs=<t> and +dumpLenNs=<n> record only n ns of the run, starting at t ns.
//     (A +name=value argument is found by prefix, so these names must not start with "trace".)
#pragma once

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <memory>
#include <queue>
#include <string>
#include <vector>

#include "verilated.h"
#if VM_TRACE
#include "verilated_vcd_c.h"
#endif

#ifndef UART_BAUD
#define UART_BAUD 115200                            // the chip benches are built with the chip's BAUD (-DUART_BAUD, Makefile)
#endif
constexpr double UART_BIT_NS       = 1e9 / UART_BAUD;   // the host link's bit time (8680.5556 ns at 115200 baud)
constexpr double CLK_27MHZ_HALF_NS = 18.5185;       // half the period of the board's 27 MHz clock

// The testbenches of the loader run at the FPGA's settings, or, built with -DASIC_TARGET (the <Name>AsicTb builds), at
// the ASIC's: its 30 MHz clock, and the frames that Tools/PioFrame.py's ASIC target (PIO_TARGET=asic) writes to
// Build/FramesAsic, at most 64 words each. FRAME_DIR is where a testbench reads its frames.
#ifdef ASIC_TARGET
constexpr double LOAD_CORE_HALF_NS = 50.0 / 3.0;    // 30 MHz
#define FRAME_DIR "Build/FramesAsic/"
#else
constexpr double LOAD_CORE_HALF_NS = CLK_27MHZ_HALF_NS;
#define FRAME_DIR "Build/Frames/"
#endif

template <class Model>
class ClockBench {
public:
    ClockBench(int argc, char **argv, double halfClkNs, double timeoutNs)
        : model(makeModel(argc, argv)), dut(*model), halfClkPs(toPs(halfClkNs)), timeoutPs(toPs(timeoutNs)) {
        dut.clk = 0;
        openTrace();
    }

    virtual ~ClockBench() {
#if VM_TRACE
        if (trace) trace->close();
#endif
        dut.final();
    }

    // advance simulated time by ns, toggling the clock on the way (like `#ns` in a
    // testbench with a 1 ps time precision, every delay is rounded to whole picoseconds)
    void delay(double ns) {
        sync();
        int64_t end = nowPs + toPs(ns);
        for (;;) {
            int64_t next = nextEventPs();
            if (next > end) break;
            step(next);
        }
        nowPs = end;
        dut.contextp()->time(static_cast<uint64_t>(nowPs));
        if (nowPs > timeoutPs) {
            std::puts("TIMEOUT");
            std::exit(1);
        }
    }

    // wait for n rising clock edges
    void clocks(int n) {
        sync();
        for (int risen = 0; risen < n;) {
            int64_t next = nextEventPs();
            bool rising = next == nextEdgePs && !dut.clk;
            step(next);
            if (rising) risen++;
        }
    }

    // simulated time now, in nanoseconds
    double nowNs() const { return static_cast<double>(nowPs) / 1000.0; }

    // run a step (evaluation and settle()) at time ns, which must not be in the past
    void wakeAtNs(double ns) {
        int64_t ps = toPs(ns);
        if (ps > nowPs) wakes.push(ps);
    }

    // a function that does wakeAtNs, for the models
    std::function<void(double)> waker() {
        return [this](double ns) { wakeAtNs(ns); };
    }

    void check(const char *name, uint32_t got, uint32_t want) {
        if (got != want) {
            errors++;
            std::printf("FAIL %s: got %08x want %08x\n", name, got, want);
        }
    }

    // prints the result line; returns the exit code
    int finish(const char *passMessage) {
        if (errors == 0) std::puts(passMessage);
        else std::printf("FAILED: %d error(s)\n", errors);
        return errors == 0 ? 0 : 1;
    }

    int errors = 0;     // failed checks

    std::unique_ptr<Model> model;
    Model &dut;         // the design: set its inputs, read its outputs

protected:
    // called just before every rising clock edge
    virtual void beforeRisingEdge() {}
    // called just after every rising clock edge, before settle()
    virtual void afterRisingEdge() {}
    // the models of the devices (see above); returns true when it changed an input
    virtual bool settle() { return false; }

    // set an input of the design from a model; true when that changed it (for settle(): combine with |, not ||)
    template <class Port, class Value>
    static bool drive(Port &port, Value value) {
        if (port == static_cast<Port>(value)) return false;
        port = static_cast<Port>(value);
        return true;
    }

private:
    static Model *makeModel(int argc, char **argv) {
        Verilated::commandArgs(argc, argv);
        return new Model;
    }

    // evaluate the model after the inputs were changed, let the device models react until nothing
    // changes any more, and record it in the waveform
    void sync() {
        dut.eval();
        settleAll();
        dump();
    }

    void settleAll() {
        for (int k = 0; settle(); k++) {
            if (k == 100) {
                std::puts("FAIL: the device models do not settle");
                std::exit(1);
            }
            dut.eval();
        }
    }

    static int64_t toPs(double ns) { return static_cast<int64_t>(ns * 1000.0 + 0.5); }

    // time of the next thing that happens: a clock edge, or an event inside the model
    int64_t nextEventPs() {
        int64_t next = nextEdgePs;
        if (!wakes.empty() && wakes.top() < next) next = wakes.top();
#if VM_TIMING
        if (dut.eventsPending()) {
            int64_t slot = static_cast<int64_t>(dut.nextTimeSlot());
            if (slot < next) next = slot;
        }
#endif
        return next;
    }

    // run everything that happens at time ps
    void step(int64_t ps) {
        nowPs = ps;
        dut.contextp()->time(static_cast<uint64_t>(ps));
        while (!wakes.empty() && wakes.top() <= ps) wakes.pop();
        if (ps == nextEdgePs) {
            nextEdgePs += halfClkPs;
            if (!dut.clk) {
                beforeRisingEdge();
                dut.clk = 1;
                dut.eval();
                afterRisingEdge();
            } else {
                dut.clk = 0;
            }
        }
        sync();
    }

    void openTrace() {
#if VM_TRACE
        const std::string arg = Verilated::commandArgsPlusMatch("trace");
        if (arg.empty()) return;
        Verilated::traceEverOn(true);
        trace = std::make_unique<VerilatedVcdC>();
        dut.trace(trace.get(), 99);
        trace->open(arg.c_str() + std::strlen("+trace="));      // the first dump comes with the first delay(), after the testbench set its inputs
        dumpStartPs = toPs(plusArg("dumpStartNs", 0));
        double lenNs = plusArg("dumpLenNs", -1);
        dumpEndPs = lenNs < 0 ? INT64_MAX : dumpStartPs + toPs(lenNs);
#endif
    }

    // value of a +name=value argument, or fallback (the string commandArgsPlusMatch returns is
    // reused by its next call, so it is read at once)
    static double plusArg(const char *name, double fallback) {
        const std::string arg = Verilated::commandArgsPlusMatch(name);
        const char *eq = std::strchr(arg.c_str(), '=');
        return eq ? std::atof(eq + 1) : fallback;
    }

    void dump() {
#if VM_TRACE
        if (!trace) return;
        if (nowPs < dumpStartPs || nowPs > dumpEndPs) return;
        if (dumped && nowPs <= lastPs) return;
        trace->dump(static_cast<uint64_t>(nowPs));
        dumped = true;
        lastPs = nowPs;
#endif
    }

    int64_t halfClkPs;
    int64_t timeoutPs;
    int64_t nowPs      = 0;
    int64_t nextEdgePs = halfClkPs;
    std::priority_queue<int64_t, std::vector<int64_t>, std::greater<int64_t>> wakes;     // times asked for by wakeAtNs
#if VM_TRACE
    std::unique_ptr<VerilatedVcdC> trace;
    bool    dumped = false;
    int64_t lastPs = 0;
    int64_t dumpStartPs = 0;
    int64_t dumpEndPs   = INT64_MAX;
#endif
};
