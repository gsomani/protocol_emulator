// The 10BASE-T receiver's bit recovery: the receive pair (as one bit, from PairInput) sampled at 120 MHz, 12 samples
// a bit, into bits and a carrier.
//
// Clock recovery. Every Manchester bit has a transition in its middle (low -> high for a 1, high -> low for a 0) and
// may have one at its boundary. `phase` is the time since the expected middle of the current bit, in 32nds of a
// clock (0-383); t, its whole clocks, is 0-11. An edge within WINDOW clocks of an expected middle (t = 9..11 or 0..2)
// is that bit's mid-bit edge, an edge at t = 3..8 its boundary edge (expected at 6): the same room either side of
// both, since the loop centres the mid-bit edges on 0.
//
// In a frame each mid-bit edge gives a bit and moves the expected middle 1/LOOP_DIVIDE of the way towards it. An edge
// is seen only to the clock (it came somewhere in the clock before), and it jitters; a reference that jumped to every
// edge would carry both into where the next boundary edge is expected, and a boundary edge that comes 3 clocks late
// would look like an early mid-bit edge. Small steps average them out of the reference, and still follow the
// partner's clock (100 ppm each side: 0.0024 clocks a bit). In the testbench (EthernetRXTb +sweep) every 1518-byte
// frame at +-200 ppm comes through with up to +-12 ns of jitter on every edge and 3 ns of skew between the two wires
// (PairInput), 9 in 10 at +-14 ns, 4 at +-16 (IEEE 802.3 asks for 13.5 ns in all at the end of 100 m of cable); with
// a preamble cut to 24 bits, +-8 ns. Most of the rest is the sampling step: an edge is placed only to the clock,
// 8.3 ns.
//
// 60 MHz (HALF_SAMPLES, 6 clocks a bit). An edge is placed only to a clock, 16.7 ns, and with 6 clocks a bit the
// mid-bit window and the boundary window cannot both hold that (every long frame at 100 ppm or more was lost one way).
// So PairInput also samples the pair on the falling edge, half a clock later, and the receiver works in half clocks
// (UNIT is a half clock): the windows and ACQUIRE_ERROR are in those steps, the same 25 and 17 ns as at 120 MHz. An
// edge in the second half of a cycle is edgeLate; one in each half (a pulse under a clock) is lineDouble, which is
// noise in a window and a boundary glitch outside. Checked against the recordings (EthernetRecording60Tb).
//
// Squelch. The input has no amplitude threshold of its own: on an idle line both wires sit at the bias, near the input
// pins' threshold, and the bit may toggle at random. So the
// carrier only comes on after ACQUIRE_BITS bits of preamble (10101..., mid-bit edges only) in which every mid-bit edge
// came within ACQUIRE_ERROR clocks of where the one before it said and no other edge came; while searching, the
// reference is set to every mid-bit edge. A link pulse gives two edges; noise practically never gives 16 such bits.
//
// End of carrier: the expected middle passes with no mid-bit edge (WINDOW clocks after it), or a second edge comes
// in a bit's mid-bit window (noise). A frame ends that way at the start of idle (TP_IDL): its high has no mid-bit
// edge, and it lasts 250 ns, longer than the 125 ns it takes to notice. Extra edges between the windows (a glitch
// near a bit boundary) are ignored: the mid-bit edges alone decide the bits, so the frame survives them.
`default_nettype none

module ManchesterRX #(
    parameter int CLOCKS_PER_BIT = 12,            // 120 MHz / 10 MHz
    parameter bit HALF_SAMPLES   = 1'b0,          // 1: the line is also sampled half a clock later (lineHalf, from a falling-edge
                                                  // flop), so an edge is placed to half a clock: 60 MHz clock, 8.3 ns steps
    parameter int WINDOW         = 3,             // a mid-bit edge up to 3 steps (25 ns) after the expected middle...
    parameter int WINDOW_EARLY   = WINDOW,        // ...or this many before it. A step is a clock, or a half clock with
                                                  // HALF_SAMPLES. With whole clocks at 6 a bit the two windows differ
                                                  // (an edge is seen up to a clock after it came) and still leave little room
    parameter int ACQUIRE_BITS   = 16,            // preamble bits before the carrier comes on
    parameter int ACQUIRE_ERROR  = 2,             // steps a preamble edge may be off the one before it (17 ns)
    parameter int LOOP_DIVIDE    = 16,            // each mid-bit edge moves the reference 1/LOOP_DIVIDE of its error
                                                  // (a power of 2)
    parameter int FRACTION       = 32             // phase steps per clock (a power of 2): the loop does nothing while its
                                                  // error is under LOOP_DIVIDE steps, so a finer phase shrinks that dead zone
) (
    input  logic clk,                             // 120 MHz
    input  logic rstN,
    input  logic lineRX,                          // the receive pair as one bit, from a rising-edge flop (PairInput)
    input  logic lineHalf,                        // with HALF_SAMPLES: the same, a half clock later (a falling-edge flop)
    output logic bitValid,                        // pulse: a bit (while carrier)
    output logic bitValue,
    output logic carrier                          // a frame is being received (CRS)
);
    localparam int BIT_STEPS   = CLOCKS_PER_BIT * FRACTION;        // 384 at 12 clocks a bit
    localparam int PHASE_BITS  = $clog2(BIT_STEPS);
    localparam int UNIT        = HALF_SAMPLES ? FRACTION / 2 : FRACTION;   // phase steps in a window step
    localparam int UNITS       = BIT_STEPS / UNIT;                          // window steps in a bit
    localparam int T_BITS      = $clog2(UNITS);
    localparam int GOOD_BITS   = $clog2(ACQUIRE_BITS + 1);
    localparam int DIVIDE_BITS = $clog2(LOOP_DIVIDE);
    localparam int STEP_BITS   = PHASE_BITS - DIVIDE_BITS + 2;      // a signed correction, -BIT_STEPS/LOOP_DIVIDE..
    localparam int SUM_BITS    = PHASE_BITS + 2;                    // a signed phase sum before it wraps

    // two flops into this domain, and one more to see the edges. With HALF_SAMPLES the samples of a cycle
    // are half[2] (the last cycle's second one), sync[1] (the line at the clock) and half[1] (half a clock after):
    // an edge is in the first half of the cycle if half[2] and sync[1] differ, in the second if sync[1] and half[1] do.
    // Both (a pulse of a clock or less) is lineDouble: two edges in one cycle.
    logic [2:0] sync, half;
    always_ff @(posedge clk) begin
        sync <= {sync[1:0], lineRX};
        half <= {half[1:0], lineHalf};
    end
    logic level, lineEdge, edgeLate, lineDouble;  // edgeLate: the edge came in the second half of the cycle
    if (HALF_SAMPLES) begin : halfSamples
        assign level      = half[1];
        assign lineEdge   = half[2] != sync[1] || sync[1] != half[1];
        assign lineDouble = half[2] != sync[1] && sync[1] != half[1];
        assign edgeLate   = half[2] == sync[1];
        wire unused = &{sync[2], 1'b0};
    end else begin : wholeClocks
        assign level      = sync[1];
        assign lineEdge   = sync[2] != sync[1];
        assign lineDouble = 1'b0;
        assign edgeLate   = 1'b0;
        wire unused = &{half, 1'b0};
    end

    logic [PHASE_BITS-1:0] phase;                 // the reference at this clock
    logic [PHASE_BITS-1:0] edgePhase;             // where an edge seen now was: phase, and half a clock more if it was late
    logic [T_BITS-1:0]     t, tRef;               // edgePhase and phase in window steps (shifts: UNIT is a power of 2)
    always_comb begin
        edgePhase = phase;
        if (edgeLate) begin
            if (phase >= PHASE_BITS'(BIT_STEPS - FRACTION / 2)) edgePhase = phase - PHASE_BITS'(BIT_STEPS - FRACTION / 2);
            else                                                edgePhase = phase + PHASE_BITS'(FRACTION / 2);
        end
        t    = T_BITS'(edgePhase / PHASE_BITS'(UNIT));
        tRef = T_BITS'(phase / PHASE_BITS'(UNIT));
    end
    localparam int EDGE_OFFSET = HALF_SAMPLES ? FRACTION / 2 : 0;
    logic [PHASE_BITS-1:0] afterEdge;             // the phase a clock on that puts the expected middle at this edge
    assign afterEdge = edgeLate ? PHASE_BITS'(FRACTION - EDGE_OFFSET) : PHASE_BITS'(FRACTION);

    logic                 locked;                 // phase means something: an edge was taken as a mid-bit edge
    logic                 midSeen;                // this bit's mid-bit edge has come
    logic                 boundarySeen;           // an edge since the last mid-bit edge, before the next window
    logic [GOOD_BITS-1:0] goodBits;               // preamble bits in a row that passed (while searching)

    logic inWindow, late, windowOver;
    always_comb begin
        late       = t < T_BITS'(WINDOW);                                       // at or after the expected middle
        inWindow   = late || t >= T_BITS'(UNITS - WINDOW_EARLY);                // or before it
        // the first clock after the window: in half steps the reference moves two window steps a clock
        windowOver = HALF_SAMPLES ? (tRef == T_BITS'(WINDOW) || tRef == T_BITS'(WINDOW + 1)) : tRef == T_BITS'(WINDOW);
    end

    // Where this clock's edge is against the expected middle, in phase steps, is midError = phase (late) or
    // phase - BIT_STEPS (early). The loop moves the reference midError / LOOP_DIVIDE (rounded towards 0), worked out
    // here without the subtraction and the signed divide, which with the phase update after them did not fit in a
    // 120 MHz clock: late it is phase's top bits, early the same rounded up, less BIT_STEPS / LOOP_DIVIDE.
    logic                        fractionLeft;
    logic signed [STEP_BITS-1:0] correction;
    logic                        nearMiddle;  // within ACQUIRE_ERROR clocks
    always_comb begin
        fractionLeft = |edgePhase[DIVIDE_BITS-1:0];
        correction   = STEP_BITS'(edgePhase[PHASE_BITS-1:DIVIDE_BITS]);
        if (!late) correction = correction + STEP_BITS'(fractionLeft) - STEP_BITS'(BIT_STEPS / LOOP_DIVIDE);
        nearMiddle   = late ? edgePhase <= PHASE_BITS'(ACQUIRE_ERROR * UNIT)
                            : edgePhase >= PHASE_BITS'(BIT_STEPS - ACQUIRE_ERROR * UNIT);
    end

    // phase one clock on, less a correction (in phase steps), modulo a bit
    function automatic logic [PHASE_BITS-1:0] advance(input logic [PHASE_BITS-1:0] from,
                                                      input logic signed [STEP_BITS-1:0] less);
        logic signed [SUM_BITS-1:0] n;
        n = $signed({2'b00, from}) + SUM_BITS'(FRACTION) - SUM_BITS'(less);
        if (n >= SUM_BITS'(BIT_STEPS)) n = n - SUM_BITS'(BIT_STEPS);
        if (n < 0)                     n = n + SUM_BITS'(BIT_STEPS);
        return PHASE_BITS'(n);
    endfunction

    always_ff @(posedge clk) begin
        bitValid <= 1'b0;
        if (!rstN) begin
            phase        <= '0;
            locked       <= 1'b0;
            midSeen      <= 1'b0;
            boundarySeen <= 1'b0;
            goodBits     <= '0;
            carrier      <= 1'b0;
            bitValue     <= 1'b0;
        end else if (!locked) begin
            // searching, no reference: take the next edge as a mid-bit edge
            if (lineEdge && !lineDouble) begin
                locked       <= 1'b1;
                phase        <= afterEdge;
                midSeen      <= 1'b1;
                boundarySeen <= 1'b0;
                goodBits     <= GOOD_BITS'(1);
            end
        end else if (lineEdge && inWindow && !midSeen && !lineDouble) begin
            // the mid-bit edge of this bit
            midSeen      <= 1'b1;
            boundarySeen <= 1'b0;
            if (carrier) begin
                bitValid <= 1'b1;
                bitValue <= level;                                         // the level after the edge: rising = 1
                phase    <= advance(phase, correction);                    // part of the way to the edge
            end else begin
                phase <= afterEdge;                                        // searching: the reference is this edge
                if (!boundarySeen && nearMiddle) begin
                    goodBits <= goodBits + 1'b1;
                    if (goodBits == GOOD_BITS'(ACQUIRE_BITS - 1)) carrier <= 1'b1;
                end else begin
                    goodBits <= GOOD_BITS'(1);                              // start again from this edge
                end
            end
        end else if (lineEdge && inWindow) begin
            // a second edge in the mid-bit window (or two at once): noise
            carrier <= 1'b0;
            locked  <= 1'b0;
        end else if (windowOver && !midSeen) begin
            // the middle went by with no edge: the end of the frame (or of a link pulse, or of noise)
            carrier <= 1'b0;
            locked  <= 1'b0;
        end else begin
            if (lineEdge)   boundarySeen <= 1'b1;
            if (windowOver) midSeen <= 1'b0;
            phase <= advance(phase, '0);
        end
    end
endmodule
