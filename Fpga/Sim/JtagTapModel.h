// A JTAG TAP (IEEE 1149.1) for the testbench: the 16-state controller, a 4-bit instruction register and three data
// registers.
//  * IR 1 IDCODE (32 bits, read only, selected by reset), 2 USER (32 bits, a scratch register that captures its value
//    and takes the shifted-in value on Update-DR), F BYPASS (1 bit, captures 0); any other instruction selects BYPASS,
//    as the standard asks.
//  * Capture-IR loads 0001 (the two LSBs must be 01), Test-Logic-Reset (five TMS ones; TRST is not modelled) selects
//    IDCODE.
// Timing follows the standard: TDI and TMS are sampled on the rising edge of TCK, the registers shift and update there,
// and TDO changes on the falling edge (it is released, tdoEnable low, outside Shift-IR and Shift-DR).
// update() is called with the pins (from the testbench's settle(), ClockBench.h, or from a stand-in for a CPU that
// steps it); the model acts on the edges of TCK.
#pragma once

#include <cstdint>

namespace jtagmodel {

class JtagTapModel {
public:
    enum State {
        S_RESET, S_IDLE, S_DR_SELECT, S_DR_CAPTURE, S_DR_SHIFT, S_DR_EXIT1, S_DR_PAUSE, S_DR_EXIT2, S_DR_UPDATE,
        S_IR_SELECT, S_IR_CAPTURE, S_IR_SHIFT, S_IR_EXIT1, S_IR_PAUSE, S_IR_EXIT2, S_IR_UPDATE
    };
    static constexpr uint32_t I_IDCODE = 0x1, I_USER = 0x2, I_BYPASS = 0xF;

    explicit JtagTapModel(uint32_t idcode = 0x1BA00477) : idcode(idcode) {}

    void update(bool tck, bool tdi, bool tms) {
        if (first) prevTck = tck;                    // the level the bus starts with is not an edge
        first = false;
        if (tck && !prevTck) rise(tdi, tms);
        if (!tck && prevTck) fall();
        prevTck = tck;
    }

    bool tdoEnable = false, tdoValue = true;        // what the model drives on TDO

    // what the testbench checks
    uint32_t resetCount = 0, irScans = 0, drScans = 0, irBits = 0, drBits = 0, clockCount = 0;
    uint32_t lastIr = I_IDCODE, user = 0, lastUserWrite = 0;

private:
    static State nextState(State s, bool t) {
        switch (s) {
            case S_RESET:      return t ? S_RESET : S_IDLE;
            case S_IDLE:       return t ? S_DR_SELECT : S_IDLE;
            case S_DR_SELECT:  return t ? S_IR_SELECT : S_DR_CAPTURE;
            case S_DR_CAPTURE: return t ? S_DR_EXIT1 : S_DR_SHIFT;
            case S_DR_SHIFT:   return t ? S_DR_EXIT1 : S_DR_SHIFT;
            case S_DR_EXIT1:   return t ? S_DR_UPDATE : S_DR_PAUSE;
            case S_DR_PAUSE:   return t ? S_DR_EXIT2 : S_DR_PAUSE;
            case S_DR_EXIT2:   return t ? S_DR_UPDATE : S_DR_SHIFT;
            case S_DR_UPDATE:  return t ? S_DR_SELECT : S_IDLE;
            case S_IR_SELECT:  return t ? S_RESET : S_IR_CAPTURE;
            case S_IR_CAPTURE: return t ? S_IR_EXIT1 : S_IR_SHIFT;
            case S_IR_SHIFT:   return t ? S_IR_EXIT1 : S_IR_SHIFT;
            case S_IR_EXIT1:   return t ? S_IR_UPDATE : S_IR_PAUSE;
            case S_IR_PAUSE:   return t ? S_IR_EXIT2 : S_IR_PAUSE;
            case S_IR_EXIT2:   return t ? S_IR_UPDATE : S_IR_SHIFT;
            default:           return t ? S_DR_SELECT : S_IDLE;     // S_IR_UPDATE
        }
    }

    // the selected data register is 32 bits long (IDCODE, USER) or 1 (BYPASS)
    bool longDr() const { return ir == I_IDCODE || ir == I_USER; }

    // the register actions of the state the TAP is in now, then the state moves
    void rise(bool tdi, bool tms) {
        clockCount++;
        switch (state) {
            case S_DR_CAPTURE:
                if (ir == I_IDCODE) drShift = idcode;
                else if (ir == I_USER) drShift = user;
                else bypass = false;
                break;
            case S_DR_SHIFT:
                drBits++;
                if (longDr()) drShift = static_cast<uint32_t>(tdi) << 31 | drShift >> 1;
                else bypass = tdi;
                break;
            case S_DR_UPDATE:
                drScans++;
                if (ir == I_USER) { user = drShift;  lastUserWrite = drShift; }
                break;
            case S_IR_CAPTURE: irShift = 0x1; break;
            case S_IR_SHIFT:
                irBits++;
                irShift = static_cast<uint32_t>(tdi) << 3 | irShift >> 1;
                break;
            case S_IR_UPDATE:
                irScans++;
                ir = irShift;  lastIr = irShift;
                break;
            default: break;
        }
        State prev = state;
        state = nextState(state, tms);
        if (state == S_RESET) {
            ir = I_IDCODE;                                       // reset selects IDCODE
            if (prev != S_RESET) resetCount++;
        }
    }

    void fall() {
        if (state == S_DR_SHIFT) {
            tdoEnable = true;
            tdoValue  = longDr() ? (drShift & 1) : bypass;
        } else if (state == S_IR_SHIFT) {
            tdoEnable = true;
            tdoValue  = irShift & 1;
        } else {
            tdoEnable = false;
        }
    }

    uint32_t idcode;
    State    state   = S_RESET;
    uint32_t ir      = I_IDCODE, irShift = 0, drShift = 0;
    bool     bypass  = false;
    bool     prevTck = false;
    bool     first   = true;
};

}  // namespace jtagmodel
