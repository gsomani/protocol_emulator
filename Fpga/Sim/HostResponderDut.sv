// HostResponder with a stub RX FIFO and a byte sink, with plain ports, the top level of
// the C++ testbench (HostResponderTb.cpp). The FIFO stub holds up to 16 words: the
// testbench writes the words into fifoMem and counts them in `tail`; the stub counts the
// words HostResponder pops in `head` (level = tail - head). The sink is always ready, or
// ready one clock in 7 when `slow` is set.
`default_nettype none

module HostResponderDut (
    input  logic        clk,
    input  logic        rstN,
    input  logic        ackValid,
    input  logic [2:0]  ackStatus,
    input  logic [31:0] fifoMem [16],
    input  logic [31:0] tail,
    input  logic        slow,
    output logic [31:0] level,
    output logic        outTaken,
    output logic [7:0]  outData
);
    logic [31:0] head = 0;
    logic        txReady;
    logic [31:0] tick = 0;
    assign level = tail - head;

    RxPortIf     rx ();
    ByteStreamIf txBytes ();
    assign rx.empty  = (level == 0);
    assign rx.level  = (level > 15) ? 15 : 4'(level);
    assign rx.rdData = fifoMem[head[3:0]];
    assign txBytes.ready = txReady;
    HostResponder #(.MAX_WORDS(4)) dut (
        .clk(clk), .rstN(rstN), .ackValid(ackValid), .ackStatus(ackStatus), .rx(rx), .out(txBytes));

    always_ff @(posedge clk) if (rx.rdEn) head <= head + 1;

    assign outTaken = txBytes.valid && txReady;
    assign outData  = txBytes.data;

    initial txReady = 1;
    always_ff @(posedge clk) begin
        tick    <= tick + 1;
        txReady <= slow ? (tick % 7 == 0) : 1;
    end
endmodule
