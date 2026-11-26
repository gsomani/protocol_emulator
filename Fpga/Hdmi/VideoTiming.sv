// 640x480 @ 60 Hz video timing (VESA), pixel clock 25.2 MHz (nominal 25.175).
// Horizontal: 640 active + 16 front + 96 sync + 48 back = 800
// Vertical:   480 active + 10 front +  2 sync + 33 back = 525
// Both sync pulses are active low. x/y are valid while de is high.
`default_nettype none

module VideoTiming (
    input  logic       clk,     // pixel clock
    input  logic       rstN,
    output logic       de,      // data enable (inside the active area)
    output logic       hSync,   // active low
    output logic       vSync,   // active low
    output logic [9:0] x,       // pixel column, 0..639 when de
    output logic [9:0] y        // pixel row, 0..479 when de
);
    localparam [9:0] H_ACTIVE = 10'd640, H_FRONT = 10'd16, H_SYNC = 10'd96, H_TOTAL = 10'd800;
    localparam [9:0] V_ACTIVE = 10'd480, V_FRONT = 10'd10, V_SYNC = 10'd2,  V_TOTAL = 10'd525;

    logic [9:0] hCount;
    logic [9:0] vCount;

    always_ff @(posedge clk) begin
        if (!rstN) begin
            hCount <= 10'd0;
            vCount <= 10'd0;
        end else if (hCount == H_TOTAL - 10'd1) begin
            hCount <= 10'd0;
            vCount <= (vCount == V_TOTAL - 10'd1) ? 10'd0 : vCount + 10'd1;
        end else begin
            hCount <= hCount + 10'd1;
        end
    end

    // Registered outputs, aligned with each other (one clock after the counters).
    always_ff @(posedge clk) begin
        de    <= (hCount < H_ACTIVE) && (vCount < V_ACTIVE);
        hSync <= ~((hCount >= H_ACTIVE + H_FRONT) && (hCount < H_ACTIVE + H_FRONT + H_SYNC));
        vSync <= ~((vCount >= V_ACTIVE + V_FRONT) && (vCount < V_ACTIVE + V_FRONT + V_SYNC));
        x     <= hCount;
        y     <= vCount;
    end
endmodule
