// Tiny Tapeout ASIC top level: the two-engine PIO loader (PioLoadCore) behind the TT pin interface.
// The same design as the FPGA board top (PioLoadTop), scaled for the tile area (small FIFOs, 5 MHz clock).
//
// Pins:  ui[0]  = uartRx (115200 8N1, programs and data come in here)
//        uo[0]  = uartTx
//        uo[1]  = a program is running     uo[2] = last frame rejected
//        uo[3]  = UART framing error seen  uo[4] = serial activity
//        uio[7:0] = PIO pins 0..7 (output enable per pin from the engines, open drain through the direction bit)
// rst_n resets everything.
`default_nettype none

module tt_um_pioEmulator #(
    parameter int CLK_HZ           = 5_000_000,
    parameter int BAUD             = 115_200,
    parameter int TIMEOUT_CLKS     = 50_000,     // 10 ms
    parameter int FIFO_DEPTH       = 4,
    parameter int MAX_FRAME_WORDS  = 4,
    parameter int LED_STRETCH_BITS = 19,         // 2^19 clocks = 105 ms
    parameter bit PROG_SRAM        = 1'b0        // 1: the program memories are IHP SRAM macros (RM_IHPSG13_1P_64x16_c2); needs macro placement and power in the flow, see docs
) (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    PioPinsIf   pins ();
    logic [7:0] padOeInvert;
    logic       run, byteValid, frameOk, frameError, uartFrameError, uartTx;

    PioLoadCore #(.CLK_HZ(CLK_HZ), .BAUD(BAUD), .TIMEOUT_CLKS(TIMEOUT_CLKS),
                  .FIFO_DEPTH(FIFO_DEPTH), .MAX_FRAME_WORDS(MAX_FRAME_WORDS), .PROG_SRAM(PROG_SRAM)) core (
        .clk(clk), .rstN(rst_n), .uartRx(ui_in[0]), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    // pads: released while no program runs, so a half-loaded configuration cannot drive the bus
    /* verilator lint_off UNUSEDSIGNAL */
    logic [31:0] pinsDirNow;
    /* verilator lint_on UNUSEDSIGNAL */
    assign pinsDirNow  = pins.pinsDir;
    assign uio_out     = pins.pinsOut[7:0];
    assign uio_oe      = {8{run}} & (pinsDirNow[7:0] ^ padOeInvert);
    assign pins.pinsIn = {24'b0, uio_in};

    logic rejected, uartError, activity;
    always_ff @(posedge clk) begin
        if (!rst_n) begin
            rejected  <= 1'b0;
            uartError <= 1'b0;
        end else begin
            if (frameOk)         rejected  <= 1'b0;
            else if (frameError) rejected  <= 1'b1;
            if (uartFrameError)  uartError <= 1'b1;
        end
    end
    PulseStretch #(.BITS(LED_STRETCH_BITS)) stretch (
        .clk(clk), .rstN(rst_n), .pulse(byteValid || !uartTx), .stretched(activity));

    assign uo_out = {3'b0, activity, uartError, rejected, run, uartTx};

    wire unused = &{ena, ui_in[7:1], 1'b0};
endmodule
