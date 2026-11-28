// Testbench for PioEngine: runs the independent test modules side by side.
//   PioIsaTest        ISA sweep (TestIsaA / TestIsaB)
//   PioAutoTest       autopush / autopull
//   PioUartLoopTest   real UartTx/UartRx programs in loopback at two dividers
//   PioFrameErrTest   UartRx framing error
//   PioSpiTest        SPI master programs loaded into the generic PioBlock
//   PioAutopushStallTest   a stalled IN into a full RX FIFO must not shift the ISR
`timescale 1ns/1ps
`default_nettype none

module PioEngineTb;
    logic clk = 0;
    always #5 clk = ~clk;
    logic        rstN = 0;

    logic [5:0]  done;
    logic [31:0] errIsa, errAuto, errUart, errFrame, errSpi, errStall;

    PioIsaTest      isa   (.clk(clk), .rstN(rstN), .done(done[0]), .errors(errIsa));
    PioAutoTest     auto  (.clk(clk), .rstN(rstN), .done(done[1]), .errors(errAuto));
    PioUartLoopTest uart  (.clk(clk), .rstN(rstN), .done(done[2]), .errors(errUart));
    PioFrameErrTest frame (.clk(clk), .rstN(rstN), .done(done[3]), .errors(errFrame));
    PioSpiTest      spi   (.clk(clk), .rstN(rstN), .done(done[4]), .errors(errSpi));
    PioAutopushStallTest stall (.clk(clk), .rstN(rstN), .done(done[5]), .errors(errStall));

    logic [31:0] errors;
    assign errors = errIsa + errAuto + errUart + errFrame + errSpi + errStall;

    initial begin
        repeat (5) @(posedge clk);
        rstN = 1;
        wait (&done);
        #1;
        if (errors == 0) $display("PASS: PioEngine testbench");
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end

    initial begin #20000000; $display("TIMEOUT"); $finish; end
endmodule
