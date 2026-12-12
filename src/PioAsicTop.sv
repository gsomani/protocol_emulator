// Tiny Tapeout ASIC top level: the two-engine PIO loader (PioLoadCore) behind the TT pin interface.
// The same design as the FPGA board top (PioLoadTop), scaled for the tile area (small FIFOs, 30 MHz clock).
//
// Pins:  ui[0]  = uartRx (115200 8N1, programs and data come in here)
//        uo[0]  = uartTx
//        uo[1]  = a program is running     uo[2] = last frame rejected
//        uo[3]  = UART framing error seen  uo[4] = serial activity
//        uio[7:0] = PIO pins 0..7 (output enable per pin from the engines, open drain through the direction bit)
// rst_n resets everything.
`default_nettype none

module tt_um_pioEmulator #(
    parameter int CLK_HZ           = 30_000_000,
    parameter int BAUD             = 115_200,
    parameter int TIMEOUT_CLKS     = 300_000,    // 10 ms
    parameter int FIFO_DEPTH       = 64,
    parameter int MAX_FRAME_WORDS  = 64,
    parameter int LED_STRETCH_BITS = 22,         // 2^22 clocks = 140 ms
    parameter bit PROG_SRAM        = 1'b1,       // the program memories are IHP SRAM macros (RM_IHPSG13_1P_64x16_c2), placed and powered by the flow (src/config.json, librelane_plugin_PioSram.py)
    parameter bit FIFO_SRAM        = 1'b1,       // the two TX FIFOs are dual-port IHP SRAM macros (RM_IHPSG13_2P_64x32_c2), 64 words each
    parameter int RX_FIFO_DEPTH    = 16,         // the two RX FIFOs are flops: with four macros the routing did not fit (Asic/README.md)
    parameter bit RX_FIFO_SRAM     = 1'b0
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
                  .FIFO_DEPTH(FIFO_DEPTH), .MAX_FRAME_WORDS(MAX_FRAME_WORDS), .PROG_SRAM(PROG_SRAM),
                  .FIFO_SRAM(FIFO_SRAM), .RX_FIFO_DEPTH(RX_FIFO_DEPTH), .RX_FIFO_SRAM(RX_FIFO_SRAM)) core (
        .clk(clk), .rstN(rst_n), .uartRx(ui_in[0]), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError(uartFrameError));

    // pads: released while no program runs, so a half-loaded configuration cannot drive the bus. In a module of its own (PioAsicPads):
    // the Tiny Tapeout tools read this file's ports with read_verilog -sv, which does not parse interface member access
    PioAsicPads pads (
        .pins(pins), .run(run), .oeInvert(padOeInvert), .uioIn(uio_in), .uioOut(uio_out), .uioOe(uio_oe));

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
