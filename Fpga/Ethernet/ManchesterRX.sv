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
    parameter int WINDOW         = 3,             // a mid-bit edge within 3 clocks (25 ns) of the expected middle
    parameter int ACQUIRE_BITS   = 16,            // preamble bits before the carrier comes on
    parameter int ACQUIRE_ERROR  = 2,             // clocks a preamble edge may be off the one before it (17 ns)
    parameter int LOOP_DIVIDE    = 16             // each mid-bit edge moves the reference 1/LOOP_DIVIDE of its error
                                                  // (a power of 2)
) (
    input  logic clk,                             // 120 MHz
    input  logic rstN,
    input  logic lineRX,                          // the receive pair, asynchronous: 1 = RD+ above RD-
    output logic bitValid,                        // pulse: a bit (while carrier)
    output logic bitValue,
    output logic carrier                          // a frame is being received (CRS)
);
    localparam int FRACTION    = 32;                               // phase steps per clock (a power of 2)
    localparam int BIT_STEPS   = CLOCKS_PER_BIT * FRACTION;        // 96
    localparam int PHASE_BITS  = $clog2(BIT_STEPS);
    localparam int T_BITS      = $clog2(CLOCKS_PER_BIT);
    localparam int GOOD_BITS   = $clog2(ACQUIRE_BITS + 1);
    localparam int DIVIDE_BITS = $clog2(LOOP_DIVIDE);
    localparam int STEP_BITS   = PHASE_BITS - DIVIDE_BITS + 2;      // a signed correction, -BIT_STEPS/LOOP_DIVIDE..
    localparam int SUM_BITS    = PHASE_BITS + 2;                    // a signed phase sum before it wraps

    // two flops into this domain, and one more to see the edges
    logic [2:0] sync;
    always_ff @(posedge clk) sync <= {sync[1:0], lineRX};
    logic level, lineEdge;
    assign level    = sync[1];
    assign lineEdge = sync[2] != sync[1];

    logic [PHASE_BITS-1:0] phase;
    logic [T_BITS-1:0]     t;
    assign t = T_BITS'(phase / PHASE_BITS'(FRACTION));            // a shift: FRACTION is a power of 2

    logic                 locked;                 // phase means something: an edge was taken as a mid-bit edge
    logic                 midSeen;                // this bit's mid-bit edge has come
    logic                 boundarySeen;           // an edge since the last mid-bit edge, before the next window
    logic [GOOD_BITS-1:0] goodBits;               // preamble bits in a row that passed (while searching)

    logic inWindow, late, windowOver;
    always_comb begin
        late       = t < T_BITS'(WINDOW);                                       // at or after the expected middle
        inWindow   = late || t >= T_BITS'(CLOCKS_PER_BIT - WINDOW);             // or before it
        windowOver = t == T_BITS'(WINDOW);                                      // the first clock after the window
    end

    // Where this clock's edge is against the expected middle, in phase steps, is midError = phase (late) or
    // phase - BIT_STEPS (early). The loop moves the reference midError / LOOP_DIVIDE (rounded towards 0), worked out
    // here without the subtraction and the signed divide, which with the phase update after them did not fit in a
    // 120 MHz clock: late it is phase's top bits, early the same rounded up, less BIT_STEPS / LOOP_DIVIDE.
    logic                        fractionLeft;
    logic signed [STEP_BITS-1:0] correction;
    logic                        nearMiddle;  // within ACQUIRE_ERROR clocks
    always_comb begin
        fractionLeft = |phase[DIVIDE_BITS-1:0];
        correction   = STEP_BITS'(phase[PHASE_BITS-1:DIVIDE_BITS]);
        if (!late) correction = correction + STEP_BITS'(fractionLeft) - STEP_BITS'(BIT_STEPS / LOOP_DIVIDE);
        nearMiddle   = late ? phase <= PHASE_BITS'(ACQUIRE_ERROR * FRACTION)
                            : phase >= PHASE_BITS'(BIT_STEPS - ACQUIRE_ERROR * FRACTION);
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
            if (lineEdge) begin
                locked       <= 1'b1;
                phase        <= PHASE_BITS'(FRACTION);
                midSeen      <= 1'b1;
                boundarySeen <= 1'b0;
                goodBits     <= GOOD_BITS'(1);
            end
        end else if (lineEdge && inWindow && !midSeen) begin
            // the mid-bit edge of this bit
            midSeen      <= 1'b1;
            boundarySeen <= 1'b0;
            if (carrier) begin
                bitValid <= 1'b1;
                bitValue <= level;                                         // the level after the edge: rising = 1
                phase    <= advance(phase, correction);                    // part of the way to the edge
            end else begin
                phase <= PHASE_BITS'(FRACTION);                            // searching: the reference is this edge
                if (!boundarySeen && nearMiddle) begin
                    goodBits <= goodBits + 1'b1;
                    if (goodBits == GOOD_BITS'(ACQUIRE_BITS - 1)) carrier <= 1'b1;
                end else begin
                    goodBits <= GOOD_BITS'(1);                              // start again from this edge
                end
            end
        end else if (lineEdge && inWindow) begin
            // a second edge in the mid-bit window: noise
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
