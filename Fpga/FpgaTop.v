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
// (HdmiTextTop); FpgaTop below is the plain board top level without them.
module UartEcho (
    input  wire       clk,      // 27 MHz
    input  wire       keyRstN,  // key2, idle high, low = restart both engines
    input  wire       uartRx,   // from BL702 USB-UART bridge
    output wire       uartTx,   // to BL702 USB-UART bridge
    input  wire       pmodRx,   // PMOD J5 pin 5 (L9), 3.3 V, pull-up
    output wire       pmodTx,   // PMOD J5 pin 6 (N8), 3.3 V
    output wire [3:0] ledN,     // led2..led5, active low
    output wire [7:0] rxData,   // last received byte, valid while rxValid
    output wire       rxValid   // one-clock strobe per received byte
);
    // 8 PIO cycles per bit: divide = 27 MHz / (8 * 115200) = 29 + 76/256
    localparam [15:0] CLK_DIV_INT  = 16'd29;
    localparam [7:0]  CLK_DIV_FRAC = 8'd76;

    // Hold the engines in reset for a few cycles after configuration, and while the key is down.
    reg [3:0] porCnt = 4'd0;
    always @(posedge clk) if (porCnt != 4'hF) porCnt <= porCnt + 4'd1;
    reg keySync0 = 1'b1, keySync = 1'b1;
    always @(posedge clk) begin keySync0 <= keyRstN; keySync <= keySync0; end
    wire run = (porCnt == 4'hF) && keySync;

    wire rxLine = uartRx & pmodRx;   // both idle high

    // ---------------------------------------------------------------- receiver
    wire [4:0]  rxAddr;   wire [15:0] rxInstr;
    wire [4:0]  rxWrapBottom, rxWrapTop;
    wire [2:0]  rxSideCount; wire rxSideOpt, rxSidePindirs;
    UartRxRom rxRom (
        .addr(rxAddr), .instr(rxInstr), .wrapBottom(rxWrapBottom), .wrapTop(rxWrapTop),
        .sideSetCount(rxSideCount), .sideSetOpt(rxSideOpt), .sideSetPindirs(rxSidePindirs)
    );

    wire [31:0] rxFifoData;
    wire        rxFifoEmpty;
    wire        txFifoFull;
    wire [31:0] rxPinsOut, rxPinsDir;
    wire [7:0]  rxIrq;
    wire        echo = !rxFifoEmpty && !txFifoFull;   // move one byte per cycle when possible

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
    wire [4:0]  txAddr;   wire [15:0] txInstr;
    wire [4:0]  txWrapBottom, txWrapTop;
    wire [2:0]  txSideCount; wire txSideOpt, txSidePindirs;
    UartTxRom txRom (
        .addr(txAddr), .instr(txInstr), .wrapBottom(txWrapBottom), .wrapTop(txWrapTop),
        .sideSetCount(txSideCount), .sideSetOpt(txSideOpt), .sideSetPindirs(txSidePindirs)
    );

    wire [31:0] txPinsOut, txPinsDir;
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

    wire txLine = txPinsDir[0] ? txPinsOut[0] : 1'b1;
    assign uartTx = txLine;
    assign pmodTx = txLine;

    assign rxData  = rxFifoData[31:24];
    assign rxValid = echo;

    // ---------------------------------------------------------------- LEDs
    reg [3:0] lastByte = 4'd0;
    always @(posedge clk) if (echo) lastByte <= rxFifoData[27:24];
    assign ledN = ~lastByte;

    wire _unused = &{rxPinsOut, rxPinsDir, rxIrq, txPinsOut[31:1], txPinsDir[31:1], 1'b0};
endmodule

module FpgaTop (
    input  wire       clk,      // 27 MHz
    input  wire       keyRstN,  // key2, idle high, low = restart both engines
    input  wire       uartRx,   // from BL702 USB-UART bridge
    output wire       uartTx,   // to BL702 USB-UART bridge
    input  wire       pmodRx,   // PMOD J5 pin 5 (L9), 3.3 V, pull-up
    output wire       pmodTx,   // PMOD J5 pin 6 (N8), 3.3 V
    output wire [3:0] ledN      // led2..led5, active low
);
    UartEcho core (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx),
        .pmodRx(pmodRx), .pmodTx(pmodTx), .ledN(ledN), .rxData(), .rxValid()
    );
endmodule
