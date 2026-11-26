// Tang Primer 20K Dock top level: a UART echo built from two PIO engines
// running the same programs as the Pico (UartRx.pio, UartTx.pio).
//
//   BL702 USB-UART  --uartRx-->  [PioEngine: UartRx]  --FIFO-->  [PioEngine: UartTx]  --uartTx-->  PC
//
// Two serial ports are served by the same engines:
//   * the BL702 USB-UART bridge (uartRx / uartTx): open the board's USB serial
//     port at 115200 8N1 and every byte typed is echoed back;
//   * PMOD J5 (pmodRx / pmodTx): wire a Pico's PIO UART to it (see docs).
// Both receive pins idle high, so the engine's RX line is their AND; the echo is
// driven onto both transmit pins. Use one port at a time. The last received
// byte shows on the LEDs.
`default_nettype none

// UART echo core. rxData/rxValid expose the received bytes to other top levels
// (HdmiTextTop); FpgaTop is the plain board top level without them.
module UartEcho (
    input  logic       clk,      // 27 MHz
    input  logic       keyRstN,  // key2, idle high, low = restart both engines
    input  logic       uartRx,   // from BL702 USB-UART bridge
    output logic       uartTx,   // to BL702 USB-UART bridge
    input  logic       pmodRx,   // PMOD J5 pin 5 (L9), 3.3 V, pull-up
    output logic       pmodTx,   // PMOD J5 pin 6 (N8), 3.3 V
    output logic [3:0] ledN,     // led2..led5, active low
    output logic [7:0] rxData,   // last received byte, valid while rxValid
    output logic       rxValid   // one-clock strobe per received byte
);
    // 8 PIO cycles per bit: divide = 27 MHz / (8 * 115200) = 29 + 76/256
    localparam [15:0] CLK_DIV_INT  = 16'd29;
    localparam [7:0]  CLK_DIV_FRAC = 8'd76;

    // Hold the engines in reset for a few cycles after configuration, and while the key is down.
    logic [3:0] porCnt = 4'd0;
    always_ff @(posedge clk) if (porCnt != 4'hF) porCnt <= porCnt + 4'd1;
    logic keySync0 = 1'b1, keySync = 1'b1;
    always_ff @(posedge clk) begin keySync0 <= keyRstN; keySync <= keySync0; end
    logic run;
    assign run = (porCnt == 4'hF) && keySync;

    logic rxLine;
    assign rxLine = uartRx & pmodRx;   // both idle high

    // ---------------------------------------------------------------- receiver
    logic [4:0]  rxAddr;   logic [15:0] rxInstr;
    logic [4:0] rxWrapBottom, rxWrapTop;
    logic [2:0]  rxSideCount; logic rxSideOpt, rxSidePindirs;
    UartRxRom rxRom (
        .addr(rxAddr), .instr(rxInstr), .wrapBottom(rxWrapBottom), .wrapTop(rxWrapTop),
        .sideSetCount(rxSideCount), .sideSetOpt(rxSideOpt), .sideSetPindirs(rxSidePindirs)
    );

    logic [31:0] rxFifoData;
    logic        rxFifoEmpty;
    logic        txFifoFull;
    logic [31:0] rxPinsOut, rxPinsDir;
    logic [7:0]  rxIrq;
    logic        echo;
    assign echo = !rxFifoEmpty && !txFifoFull;   // move one byte per cycle when possible

    PioEngine #(.SM_ID(0)) rxEngine (
        .clk(clk), .rstN(1'b1), .enable(run),
        .clkDivInt(CLK_DIV_INT), .clkDivFrac(CLK_DIV_FRAC),
        .instrAddr(rxAddr), .instr(rxInstr), .wrapBottom(rxWrapBottom), .wrapTop(rxWrapTop),
        .sideSetCount(rxSideCount), .sideSetOpt(rxSideOpt), .sideSetPindirs(rxSidePindirs),
        .inBase(5'd0), .outBase(5'd0), .outCount(6'd0), .setBase(5'd0), .setCount(3'd0),
        .sideBase(5'd0), .jmpPin(5'd0),
        .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
        .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
        .pinsIn({31'd0, rxLine}), .pinsOutInit(32'd0), .pinsDirInit(32'd0),
        .pinsOut(rxPinsOut), .pinsDir(rxPinsDir),
        .txWrEn(1'b0), .txWrData(32'd0), .txFull(), .txLevel(),
        .rxRdEn(echo), .rxRdData(rxFifoData), .rxEmpty(rxFifoEmpty), .rxLevel(),
        .irqFlags(rxIrq), .irqClear(8'd0)
    );

    // ---------------------------------------------------------------- transmitter
    logic [4:0]  txAddr;   logic [15:0] txInstr;
    logic [4:0] txWrapBottom, txWrapTop;
    logic [2:0]  txSideCount; logic txSideOpt, txSidePindirs;
    UartTxRom txRom (
        .addr(txAddr), .instr(txInstr), .wrapBottom(txWrapBottom), .wrapTop(txWrapTop),
        .sideSetCount(txSideCount), .sideSetOpt(txSideOpt), .sideSetPindirs(txSidePindirs)
    );

    logic [31:0] txPinsOut, txPinsDir;
    PioEngine #(.SM_ID(0)) txEngine (
        .clk(clk), .rstN(1'b1), .enable(run),
        .clkDivInt(CLK_DIV_INT), .clkDivFrac(CLK_DIV_FRAC),
        .instrAddr(txAddr), .instr(txInstr), .wrapBottom(txWrapBottom), .wrapTop(txWrapTop),
        .sideSetCount(txSideCount), .sideSetOpt(txSideOpt), .sideSetPindirs(txSidePindirs),
        .inBase(5'd0), .outBase(5'd0), .outCount(6'd1), .setBase(5'd0), .setCount(3'd1),
        .sideBase(5'd0), .jmpPin(5'd0),
        .inShiftRight(1'b1), .outShiftRight(1'b1), .autoPush(1'b0), .autoPull(1'b0),
        .pushThresh(5'd0), .pullThresh(5'd0), .statusSel(1'b0), .statusN(4'd0),
        .pinsIn(32'd0), .pinsOutInit(32'd1), .pinsDirInit(32'd1),   // line idles high
        .pinsOut(txPinsOut), .pinsDir(txPinsDir),
        .txWrEn(echo), .txWrData({24'd0, rxFifoData[31:24]}), .txFull(txFifoFull), .txLevel(),
        .rxRdEn(1'b0), .rxRdData(), .rxEmpty(), .rxLevel(),
        .irqFlags(), .irqClear(8'd0)
    );

    logic txLine;
    assign txLine = txPinsDir[0] ? txPinsOut[0] : 1'b1;
    assign uartTx = txLine;
    assign pmodTx = txLine;

    assign rxData  = rxFifoData[31:24];
    assign rxValid = echo;

    // ---------------------------------------------------------------- LEDs
    logic [3:0] lastByte = 4'd0;
    always_ff @(posedge clk) if (echo) lastByte <= rxFifoData[27:24];
    assign ledN = ~lastByte;

    logic _unused;
    assign _unused = &{rxPinsOut, rxPinsDir, rxIrq, txPinsOut[31:1], txPinsDir[31:1], 1'b0};
endmodule
