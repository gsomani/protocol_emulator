// FpgaTop echo test at real timing: 27 MHz clock, 115200 baud 8N1. Sends bytes
// into uartRx and decodes what the PIO engines send back on uartTx.
`timescale 1ns/1ps
`default_nettype none

module FpgaTopTb;
    localparam real CLK_HALF_NS = 18.5185;      // 27 MHz
    localparam real BIT_NS      = 8680.5556;    // 115200 baud

    reg clk = 0;
    always #(CLK_HALF_NS) clk = ~clk;
    reg  uartRx = 1;
    wire uartTx;
    wire [3:0] ledN;
    FpgaTop dut (.clk(clk), .keyRstN(1'b1), .uartRx(uartRx), .uartTx(uartTx), .ledN(ledN));

    integer errors = 0;
    reg [7:0] sent [0:3];
    reg [7:0] got  [0:3];
    integer gotCount = 0;

    task sendByte(input [7:0] b);
        integer k;
        begin
            uartRx = 0; #(BIT_NS);
            for (k = 0; k < 8; k = k + 1) begin uartRx = b[k]; #(BIT_NS); end
            uartRx = 1; #(BIT_NS);
        end
    endtask

    // Decode frames on uartTx: falling edge, then sample mid-bit.
    integer dk;
    reg [7:0] cur;
    initial begin
        forever begin
            @(negedge uartTx);
            #(BIT_NS * 1.5);
            for (dk = 0; dk < 8; dk = dk + 1) begin cur[dk] = uartTx; #(BIT_NS); end
            if (uartTx !== 1'b1) begin errors = errors + 1; $display("FAIL: bad stop bit"); end
            got[gotCount] = cur; gotCount = gotCount + 1;
        end
    end

    initial begin
        sent[0] = 8'h41; sent[1] = 8'h55; sent[2] = 8'h0F; sent[3] = 8'hC3;
        #(20 * BIT_NS);                       // let the power-on reset finish
        if (uartTx !== 1'b1) begin errors = errors + 1; $display("FAIL: uartTx not idle high"); end
        sendByte(sent[0]); sendByte(sent[1]); sendByte(sent[2]); sendByte(sent[3]);
        #(15 * BIT_NS);
        if (gotCount != 4) begin errors = errors + 1; $display("FAIL: echoed %0d bytes, want 4", gotCount); end
        for (dk = 0; dk < gotCount && dk < 4; dk = dk + 1)
            if (got[dk] !== sent[dk]) begin
                errors = errors + 1; $display("FAIL: byte %0d got %h want %h", dk, got[dk], sent[dk]);
            end
        if (ledN !== ~sent[3][3:0]) begin errors = errors + 1; $display("FAIL: leds %b", ledN); end
        if (errors == 0) $display("PASS: FpgaTop echo (%0d bytes)", gotCount);
        else $display("FAILED: %0d error(s)", errors);
        $finish;
    end
    initial begin #50000000; $display("TIMEOUT"); $finish; end
endmodule
