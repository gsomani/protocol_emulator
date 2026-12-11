// Resets the Dock's RTL8201F and sets it up over MDIO for 10BASE-T, then watches its link.
//
//   1. PHYRSTB low for RESET_CLOCKS (the datasheet asks for 10 ms), then high and START_CLOCKS before the first access
//      (150 ms).
//   2. Reads register 2 (PHY identifier 1) until it is 001C, Realtek's (every POLL_CLOCKS): foundPHY.
//   3. Read-modify-write of three registers:
//        4  (ANAR): advertise 10BASE-T only, half and full duplex (bits 8:5 = 0011)
//        24 (PSMR): bit 15 (link-down power saving) off, as the datasheet asks when the PHY gives REF_CLK: with it on,
//           REF_CLK may stop while there is no link
//        0  (BMCR): autonegotiation on and restarted (bits 12, 9), loopback, power down and isolate off (14, 11, 10)
//      then setupDone. RMII mode and REF_CLK out of the PHY are its straps on the Dock (RX_DV high, RXD[3] low).
//   4. Reads register 1 (BMSR) every POLL_CLOCKS: bit 2 is linkUp.
//
// An MDIO frame (IEEE 802.3 clause 22) is 64 bits, MSB first: 32 ones of preamble, start 01, opcode (01 write, 10 read),
// PHY address, register, turnaround (10 for a write; for a read the MAC lets go and the PHY drives the second bit 0),
// 16 bits of data. MDC is HALF_BIT clocks low then HALF_BIT high (the RTL8201F: at least 160 ns each, 400 ns period).
// MDIO changes when MDC falls and is read when it rises (the PHY's data is valid at most 300 ns after a rise, so a
// whole bit before). Between frames MDC stays low and MDIO is let go (no pull-up on the Dock: the FPGA pad's).
`default_nettype none

module MDIOSetup #(
    parameter int         HALF_BIT     = 8,            // 27 MHz clocks: MDC 1.69 MHz
    parameter logic [4:0] PHY_ADDRESS  = 5'd1,         // the Dock's straps: PHYAD[0] (LED0) high, PHYAD[1] (LED1) low
    parameter int         RESET_CLOCKS = 540_000,      // 20 ms
    parameter int         START_CLOCKS = 5_400_000,    // 200 ms
    parameter int         POLL_CLOCKS  = 1_350_000     // 50 ms
) (
    input  logic clk,                                  // 27 MHz
    input  logic rstN,
    output logic rstPHYN,                              // PHYRSTB
    output logic clockMDIO,                            // MDC
    output logic outMDIO,                              // MDIO, driven while driveMDIO
    output logic driveMDIO,
    input  logic inMDIO,
    output logic foundPHY,                             // register 2 read 001C
    output logic setupDone,                            // the three registers written
    output logic linkUp                                // register 1 bit 2, read every POLL_CLOCKS
);
    localparam logic [15:0] PHY_ID       = 16'h001C;
    localparam int          FRAME_BITS   = 64;
    localparam int          DRIVEN_READ  = 46;          // the bits of a read frame the MAC drives (up to the turnaround)
    localparam int          LONGEST_WAIT = RESET_CLOCKS > START_CLOCKS ? (RESET_CLOCKS > POLL_CLOCKS ? RESET_CLOCKS : POLL_CLOCKS)
                                                                       : (START_CLOCKS > POLL_CLOCKS ? START_CLOCKS : POLL_CLOCKS);
    localparam int          WAIT_BITS    = $clog2(LONGEST_WAIT + 1);

    // the steps: read the identifier, the three read-modify-writes, then the link (read only, over and over)
    typedef enum logic [2:0] {STEP_ID, STEP_ANAR, STEP_PSMR, STEP_BMCR, STEP_LINK} step_e;
    function automatic logic [4:0] stepRegister(step_e s);
        case (s)
            STEP_ID:   return 5'd2;
            STEP_ANAR: return 5'd4;
            STEP_PSMR: return 5'd24;
            STEP_BMCR: return 5'd0;
            default:   return 5'd1;
        endcase
    endfunction
    function automatic logic [15:0] stepKeep(step_e s);    // bits of the value read that are written back
        case (s)
            STEP_ANAR: return 16'hFE1F;                     // not 8:5 (100 full, 100 half, 10 full, 10 half)
            STEP_PSMR: return 16'h7FFF;                     // not 15
            STEP_BMCR: return 16'hB1FF;                     // not 14, 11, 10, 9
            default:   return 16'hFFFF;
        endcase
    endfunction
    function automatic logic [15:0] stepSet(step_e s);
        case (s)
            STEP_ANAR: return 16'h0060;                     // 10 full, 10 half
            STEP_BMCR: return 16'h1200;                     // autonegotiation on, restart
            default:   return 16'h0000;
        endcase
    endfunction

    typedef enum logic [2:0] {ST_RESET, ST_START, ST_FRAME, ST_DONE, ST_WAIT} state_e;
    state_e                 state;
    step_e                  step;
    logic                   writing;                        // the frame is the write of a read-modify-write
    logic [WAIT_BITS-1:0]   waitCount;
    logic [$clog2(2*HALF_BIT)-1:0] tick;                    // within a bit: MDC low, then high from HALF_BIT
    logic [6:0]             bitIndex;                       // of the frame
    logic [FRAME_BITS-1:0]  shift;                          // what is left to send, MSB first
    logic [15:0]            readData;
    logic [1:0]             inSync;
    always_ff @(posedge clk) inSync <= {inSync[0], inMDIO};

    function automatic logic [FRAME_BITS-1:0] frame(logic write, logic [4:0] register, logic [15:0] data);
        return {32'hFFFF_FFFF, 2'b01, write ? 2'b01 : 2'b10, PHY_ADDRESS, register, 2'b10, write ? data : 16'hFFFF};
    endfunction

    always_ff @(posedge clk) begin
        if (!rstN) begin
            state     <= ST_RESET;
            step      <= STEP_ID;
            writing   <= 1'b0;
            waitCount <= '0;
            tick      <= '0;
            bitIndex  <= '0;
            shift     <= '0;
            readData  <= '0;
            rstPHYN   <= 1'b0;
            clockMDIO <= 1'b0;
            outMDIO   <= 1'b1;
            driveMDIO <= 1'b0;
            foundPHY  <= 1'b0;
            setupDone <= 1'b0;
            linkUp    <= 1'b0;
        end else begin
            case (state)
                ST_RESET: begin
                    waitCount <= waitCount + 1'b1;
                    if (waitCount == WAIT_BITS'(RESET_CLOCKS - 1)) begin
                        rstPHYN   <= 1'b1;
                        waitCount <= '0;
                        state     <= ST_START;
                    end
                end
                ST_START, ST_WAIT: begin
                    waitCount <= waitCount + 1'b1;
                    if (waitCount == WAIT_BITS'((state == ST_START ? START_CLOCKS : POLL_CLOCKS) - 1)) begin
                        shift    <= frame(1'b0, stepRegister(step), 16'h0);
                        writing  <= 1'b0;
                        tick     <= '0;
                        bitIndex <= '0;
                        state    <= ST_FRAME;
                    end
                end
                ST_FRAME: begin
                    tick <= tick + 1'b1;
                    if (tick == '0) begin                   // MDC falls: the next bit
                        clockMDIO <= 1'b0;
                        if (bitIndex == 7'(FRAME_BITS)) begin
                            driveMDIO <= 1'b0;
                            state     <= ST_DONE;
                        end else begin
                            outMDIO   <= shift[FRAME_BITS-1];
                            driveMDIO <= writing || bitIndex < 7'(DRIVEN_READ);
                            shift     <= shift << 1;
                        end
                    end else if (tick == $bits(tick)'(HALF_BIT)) begin   // MDC rises: the PHY reads, or is read
                        clockMDIO <= 1'b1;
                        bitIndex  <= bitIndex + 1'b1;
                        if (bitIndex >= 7'(FRAME_BITS - 16)) readData <= {readData[14:0], inSync[1]};
                    end
                    if (tick == $bits(tick)'(2 * HALF_BIT - 1)) tick <= '0;
                end
                ST_DONE: begin                              // a frame ended: what next
                    waitCount <= '0;
                    tick      <= '0;
                    bitIndex  <= '0;
                    state     <= ST_FRAME;                  // unless a wait below
                    if (step == STEP_ID) begin
                        if (readData == PHY_ID) begin
                            foundPHY <= 1'b1;
                            step     <= STEP_ANAR;
                            shift    <= frame(1'b0, stepRegister(STEP_ANAR), 16'h0);
                        end else begin
                            state    <= ST_WAIT;
                        end
                    end else if (step == STEP_LINK) begin
                        linkUp <= readData[2];
                        state  <= ST_WAIT;
                    end else if (!writing) begin            // the read of a read-modify-write: now the write
                        writing <= 1'b1;
                        shift   <= frame(1'b1, stepRegister(step), (readData & stepKeep(step)) | stepSet(step));
                    end else begin                          // the write: the next step
                        writing <= 1'b0;
                        step    <= step_e'(step + 1'b1);
                        shift   <= frame(1'b0, stepRegister(step_e'(step + 1'b1)), 16'h0);
                        if (step == STEP_BMCR) setupDone <= 1'b1;
                    end
                end
                default: state <= ST_RESET;
            endcase
        end
    end
endmodule
