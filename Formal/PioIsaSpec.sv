// Reference model of one PIO state machine step, for the formal check of PioExecute (Formal/PioExecuteFormal.sv).
//
// Written from the instruction set (RP2040 / RP2350 datasheets, PIO chapter) and the deviations PioEngine.sv documents, NOT from the RTL:
// the encodings are the raw numbers of the datasheet (not PioIsaPkg's names), and the shifts, rotations and pin windows are bit loops
// rather than the RTL's masks and rotators, so a mistake in either is unlikely to be repeated in the other.
//
// One call: the state before a clock, the instruction word, the settings and what the engine sees (pins, FIFO status, IRQ flags) give the
// state after it, the FIFO strobes, the IRQ flags set and cleared, and the next pin levels and directions.
//
// Semantics, beyond the datasheet's (the engine's documented choices):
//  * nothing happens on a clock without a divider tick;
//  * a delay counts down one tick at a time; the instruction's own work and its side-set happen on its first tick (delayCnt == 0);
//  * side-set is applied on every tick of a stalled instruction (the same value each time), and wins over OUT/MOV/SET on the same pin;
//  * autopull is lazy: an OUT that finds the OSR at the threshold pulls first (and stalls on an empty TX FIFO), then shifts;
//  * an IN whose autopush finds the RX FIFO full stalls without shifting;
//  * IRQ / WAIT IRQ index: bit 4 = relative (SM_ID added to bits 1:0, modulo 4), bit 3 ignored;
//  * extensions: relative jumps, MOV source CRC, MOV operation XOR, SET CRC, the CRC unit, WAIT JMPPIN, MOV PINDIRS (RP2350);
//  * an OUT EXEC or MOV EXEC ignores its own delay (datasheet: "delay cycles on the initial OUT/MOV are ignored, but the executee may
//    insert delay cycles as normal"), and an EXEC'd OUT/MOV EXEC passes its instruction on to the next clock.
`default_nettype none

module PioIsaSpec #(
    parameter int SM_ID      = 0,
    parameter int ADDR_BITS  = 6      // program counter width (PioIsaPkg::PROG_ADDR_BITS)
) (
    input  logic        tick,
    input  logic [15:0] instr,

    // settings
    input  logic [ADDR_BITS-1:0] wrapBottom, wrapTop,
    input  logic [2:0]  sideSetCount,   // side-set bits, the enable bit included when optional
    input  logic        sideSetOpt, sideSetPindirs, relativeJumps,
    input  logic [4:0]  inBase, outBase, setBase, sideBase, jmpPin,
    input  logic [5:0]  outCount,
    input  logic [2:0]  setCount,
    input  logic        inShiftRight, outShiftRight, autoPush, autoPull,
    input  logic [4:0]  pushThresh, pullThresh,   // 0 = 32
    input  logic [1:0]  statusSel,
    input  logic [3:0]  statusN,
    input  logic        crcReflected, crcFeedIn, crcFeedOut,
    input  logic [31:0] crcPoly, crcInit, crcXorOut, crcResidue,

    // state before the clock
    input  PioStatePkg::pioState_t st,
    input  logic [31:0] pinsOut, pinsDir,

    // what the engine sees
    input  logic [7:0]  irqFlags,
    input  logic [31:0] pinsSync,
    input  logic        txEmpty, rxFull,
    input  logic [31:0] txRdData,       // the oldest TX word (meaningful when !txEmpty)
    input  logic [9:0]  txLevel, rxLevel,

    // the step
    output PioStatePkg::pioState_t nst,
    output logic [31:0] nPinsOut, nPinsDir,
    output logic [7:0]  irqSet, irqClr,
    output logic        txPop, rxPush,
    output logic [31:0] rxPushData
);
    // ---------------------------------------------------------------- helpers (bit loops)
    function automatic logic [31:0] reverse32(input logic [31:0] v);
        logic [31:0] r;
        for (int i = 0; i < 32; i++) r[i] = v[31 - i];
        return r;
    endfunction

    // bit i of the result is pin (base + i) mod 32
    function automatic logic [31:0] pinsFrom(input logic [31:0] pins, input logic [4:0] base);
        logic [31:0] r;
        for (int i = 0; i < 32; i++) r[i] = pins[5'(base + 5'(i))];
        return r;
    endfunction

    // pins base .. base + count - 1 (mod 32) take data bits 0 .. count - 1
    function automatic logic [31:0] writeWindow(input logic [31:0] v, input logic [4:0] base, input logic [5:0] count, input logic [31:0] data);
        for (int i = 0; i < 32; i++) if (i < count) v[5'(base + 5'(i))] = data[i];
        return v;
    endfunction

    // the CRC register after the n bits of a shift (n = 1, 2, 4 or 8; any other count leaves it alone), in the order they go on the wire:
    // bit 0 first for a right shift, bit n - 1 first for a left shift. One LFSR step per bit, feedback = bit 31 ^ the bit.
    function automatic logic [31:0] crcFeed(input logic [31:0] crc, input logic [31:0] poly, input logic [31:0] data, input logic [5:0] n,
                                            input logic right);
        logic b;
        if (n == 1 || n == 2 || n == 4 || n == 8)
            for (int k = 0; k < 8; k++)
                if (k < n) begin
                    b   = right ? data[k] : data[n - 6'd1 - 6'(k)];
                    crc = (crc << 1) ^ ((crc[31] ^ b) ? poly : 32'h0);
                end
        return crc;
    endfunction

    function automatic logic [2:0] irqIndex(input logic [4:0] idx);
        logic [1:0] low;
        low = idx[4] ? idx[1:0] + 2'(SM_ID) : idx[1:0];
        return {idx[2], low};
    endfunction

    // ---------------------------------------------------------------- the step
    logic [15:0] c;
    logic [2:0]  op;
    logic [5:0]  n, pushThr, pullThr, delayBits, sideBits;
    logic [4:0]  delay;
    logic [31:0] sideData;
    logic        sideApplies;

    always_comb begin
        logic        stall, jump, execNext, cond, b;
        logic [ADDR_BITS-1:0] target;
        logic [31:0] src, val, data, sh, outPins, outDirs;
        logic [5:0]  cnt;
        logic        outPinsEn, outDirsEn;
        logic [2:0]  flag;

        nst = st;
        nPinsOut = pinsOut;  nPinsDir = pinsDir;
        irqSet = '0;  irqClr = '0;
        txPop = 1'b0;  rxPush = 1'b0;  rxPushData = '0;

        c  = st.execValid ? st.execInstr : instr;
        op = c[15:13];
        n       = (c[4:0] == 0) ? 6'd32 : 6'(c[4:0]);
        pushThr = (pushThresh == 0) ? 6'd32 : 6'(pushThresh);
        pullThr = (pullThresh == 0) ? 6'd32 : 6'(pullThresh);

        // delay / side-set field, bits 12:8: the top sideSetCount bits are side-set (bit 12 its enable when optional), the rest the delay
        sideBits  = 6'(sideSetCount);
        delayBits = 6'd5 - sideBits;
        delay = '0;
        for (int i = 0; i < 5; i++) if (i < delayBits) delay[i] = c[8 + i];
        sideData = '0;
        for (int i = 0; i < 5; i++) if (i < sideBits) sideData[i] = c[8 + delayBits + 6'(i)];
        if (sideSetOpt) sideData[sideBits - 6'd1] = 1'b0;   // the enable bit is not a pin value
        sideApplies = (sideBits != 0) && (!sideSetOpt || c[12]);

        stall = 1'b0;  jump = 1'b0;  target = '0;  execNext = 1'b0;
        outPinsEn = 1'b0;  outDirsEn = 1'b0;  outPins = '0;  outDirs = '0;
        cond = 1'b0;  b = 1'b0;  flag = '0;  src = '0;  val = '0;  data = '0;  sh = '0;  cnt = '0;

        if (tick) begin
            if (st.delayCnt != 0) begin
                nst.delayCnt = st.delayCnt - 5'd1;
            end else begin
                case (op)
                3'd0: begin   // JMP
                    case (c[7:5])
                        3'd0: cond = 1'b1;
                        3'd1: cond = (st.x == 0);
                        3'd2: begin cond = (st.x != 0); nst.x = st.x - 1; end
                        3'd3: cond = (st.y == 0);
                        3'd4: begin cond = (st.y != 0); nst.y = st.y - 1; end
                        3'd5: cond = (st.x != st.y);
                        3'd6: cond = pinsSync[jmpPin];
                        3'd7: cond = (st.osrCount < pullThr);       // !OSRE
                    endcase
                    jump   = cond;
                    target = relativeJumps ? st.pc + ADDR_BITS'($signed(c[4:0])) : ADDR_BITS'(c[4:0]);
                end
                3'd1: begin   // WAIT polarity, source, index
                    flag = irqIndex(c[4:0]);
                    case (c[6:5])
                        2'd0: b = pinsSync[c[4:0]];
                        2'd1: b = pinsSync[5'(inBase + c[4:0])];
                        2'd2: b = irqFlags[flag];
                        2'd3: b = pinsSync[5'(jmpPin + 5'(c[1:0]))];
                    endcase
                    stall = (b != c[7]);
                    if (!stall && c[6:5] == 2'd2 && c[7]) irqClr[flag] = 1'b1;
                end
                3'd2: begin   // IN source, bit count
                    case (c[7:5])
                        3'd0: src = pinsFrom(pinsSync, inBase);
                        3'd1: src = st.x;
                        3'd2: src = st.y;
                        3'd4: src = crcReflected ? reverse32(st.crc ^ crcXorOut) : (st.crc ^ crcXorOut);
                        3'd6: src = st.isr;
                        3'd7: src = st.osr;
                        default: src = '0;                           // NULL, and STATUS (reserved for IN)
                    endcase
                    sh = st.isr;
                    for (int k = 0; k < 32; k++)
                        if (k < n) sh = inShiftRight ? {src[k], sh[31:1]} : {sh[30:0], src[n - 6'd1 - 6'(k)]};
                    cnt = (st.isrCount + n > 6'd32) ? 6'd32 : st.isrCount + n;
                    if (autoPush && cnt >= pushThr) begin
                        if (rxFull) stall = 1'b1;
                        else begin rxPush = 1'b1; rxPushData = sh; sh = '0; cnt = '0; end
                    end
                    if (!stall) begin
                        nst.isr = sh;  nst.isrCount = cnt;
                        if (st.crcOn && crcFeedIn && c[7:5] != 3'd4)
                            nst.crc = crcFeed(st.crc, crcPoly, src, n, inShiftRight);
                    end
                end
                3'd3: begin   // OUT destination, bit count
                    if (autoPull && st.osrCount >= pullThr && txEmpty) begin
                        stall = 1'b1;
                    end else begin
                        sh  = st.osr;  cnt = st.osrCount;
                        if (autoPull && st.osrCount >= pullThr) begin
                            sh = txRdData;  cnt = '0;  txPop = 1'b1;
                        end
                        data = '0;
                        for (int k = 0; k < 32; k++)
                            if (k < n) begin
                                if (outShiftRight) begin data[k] = sh[0]; sh = sh >> 1; end
                                else               begin data = {data[30:0], sh[31]}; sh = sh << 1; end
                            end
                        nst.osr = sh;
                        nst.osrCount = (cnt + n > 6'd32) ? 6'd32 : cnt + n;
                        case (c[7:5])
                            3'd0: begin outPinsEn = 1'b1; outPins = data; end
                            3'd1: nst.x = data;
                            3'd2: nst.y = data;
                            3'd4: begin outDirsEn = 1'b1; outDirs = data; end
                            3'd5: begin jump = 1'b1; target = relativeJumps ? data[ADDR_BITS-1:0] : ADDR_BITS'(data[4:0]); end
                            3'd6: begin nst.isr = data; nst.isrCount = n; end
                            3'd7: begin execNext = 1'b1; nst.execInstr = data[15:0]; end
                            default: ;                               // NULL
                        endcase
                        if (st.crcOn && crcFeedOut) nst.crc = crcFeed(st.crc, crcPoly, data, n, outShiftRight);
                    end
                end
                3'd4: begin   // PUSH (bit 7 = 0) / PULL (bit 7 = 1); bit 6 IfFull / IfEmpty, bit 5 Block
                    if (!c[7]) begin
                        if (c[6] && st.isrCount < pushThr) ;          // IfFull, below the threshold: nothing
                        else if (rxFull && c[5]) stall = 1'b1;
                        else begin
                            if (!rxFull) begin rxPush = 1'b1; rxPushData = st.isr; end   // full and noblock: the word is lost
                            nst.isr = '0;  nst.isrCount = '0;
                        end
                    end else begin
                        if (c[6] && st.osrCount < pullThr) ;          // IfEmpty, not empty: nothing
                        else if (txEmpty && c[5]) stall = 1'b1;
                        else begin
                            if (txEmpty) nst.osr = st.x;              // noblock on an empty FIFO copies X
                            else begin nst.osr = txRdData; txPop = 1'b1; end
                            nst.osrCount = '0;
                        end
                    end
                end
                3'd5: begin   // MOV destination, operation, source
                    case (c[2:0])
                        3'd0: src = pinsFrom(pinsSync, inBase);
                        3'd1: src = st.x;
                        3'd2: src = st.y;
                        3'd3: src = '0;
                        3'd4: src = crcReflected ? reverse32(st.crc ^ crcXorOut) : (st.crc ^ crcXorOut);
                        3'd5: begin                                     // STATUS: all ones when the selected level is below N
                            case (statusSel)
                                2'd0: b = (txLevel < 10'(statusN));
                                2'd1: b = (rxLevel < 10'(statusN));
                                2'd2: b = (st.crc == crcResidue);
                                default: b = 1'b0;                      // (excluded by the checker)
                            endcase
                            src = b ? 32'hFFFF_FFFF : 32'h0;
                        end
                        3'd6: src = st.isr;
                        3'd7: src = st.osr;
                    endcase
                    case (c[4:3])
                        2'd0: val = src;
                        2'd1: val = ~src;
                        2'd2: val = reverse32(src);
                        2'd3: case (c[7:5])                             // XOR: into X, Y, ISR, OSR; anything else gets the source
                                  3'd1: val = st.x ^ src;
                                  3'd2: val = st.y ^ src;
                                  3'd6: val = st.isr ^ src;
                                  3'd7: val = st.osr ^ src;
                                  default: val = src;
                              endcase
                    endcase
                    case (c[7:5])
                        3'd0: begin outPinsEn = 1'b1; outPins = val; end
                        3'd1: nst.x = val;
                        3'd2: nst.y = val;
                        3'd3: begin outDirsEn = 1'b1; outDirs = val; end
                        3'd4: begin execNext = 1'b1; nst.execInstr = val[15:0]; end
                        3'd5: begin jump = 1'b1; target = relativeJumps ? val[ADDR_BITS-1:0] : ADDR_BITS'(val[4:0]); end
                        3'd6: begin nst.isr = val; if (c[4:3] != 2'd3) nst.isrCount = '0; end
                        3'd7: begin nst.osr = val; if (c[4:3] != 2'd3) nst.osrCount = '0; end
                    endcase
                end
                3'd6: begin   // IRQ: bit 6 clear, bit 5 wait, index
                    flag = irqIndex(c[4:0]);
                    if (c[6]) irqClr[flag] = 1'b1;
                    else if (st.irqWaitActive) begin
                        if (irqFlags[flag]) stall = 1'b1;
                        else nst.irqWaitActive = 1'b0;
                    end else begin
                        irqSet[flag] = 1'b1;
                        if (c[5]) begin nst.irqWaitActive = 1'b1; stall = 1'b1; end
                    end
                end
                3'd7: begin   // SET destination, data
                    case (c[7:5])
                        3'd0: nPinsOut = writeWindow(pinsOut, setBase, 6'(setCount), 32'(c[4:0]));
                        3'd1: nst.x = 32'(c[4:0]);
                        3'd2: nst.y = 32'(c[4:0]);
                        3'd4: nPinsDir = writeWindow(pinsDir, setBase, 6'(setCount), 32'(c[4:0]));
                        3'd5: begin nst.crcOn = c[1]; if (c[0]) nst.crc = crcInit; end
                        default: ;
                    endcase
                end
                endcase

                // OUT/MOV pin writes (SET wrote its own above); side-set comes last, below
                if (outPinsEn) nPinsOut = writeWindow(pinsOut, outBase, outCount, outPins);
                if (outDirsEn) nPinsDir = writeWindow(pinsDir, outBase, outCount, outDirs);

                if (stall) begin
                    // a stalled instruction changes nothing but its IRQ wait flag (and the side-set below)
                    nst = st;
                    nst.irqWaitActive = (op == 3'd6 && !c[6] && c[5]) ? 1'b1 : st.irqWaitActive;
                    nPinsOut = pinsOut;  nPinsDir = pinsDir;
                    irqClr = '0;  txPop = 1'b0;  rxPush = 1'b0;
                end else begin
                    nst.delayCnt  = execNext ? 5'd0 : delay;
                    nst.execValid = execNext;
                    if (jump)                nst.pc = target;
                    else if (!st.execValid)  nst.pc = (st.pc == wrapTop) ? wrapBottom : st.pc + 1'b1;
                end
            end

            // side-set: on the first tick of the instruction, stalled or not, over whatever the instruction wrote
            if (st.delayCnt == 0 && sideApplies) begin
                if (sideSetPindirs) nPinsDir = writeWindow(nPinsDir, sideBase, sideBits - 6'(sideSetOpt), sideData);
                else                nPinsOut = writeWindow(nPinsOut, sideBase, sideBits - 6'(sideSetOpt), sideData);
            end
        end
    end
endmodule
