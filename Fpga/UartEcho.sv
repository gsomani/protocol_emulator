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

// UART echo core: FpgaTop is the board top level around it.
module UartEcho (
    input  logic       clk,      // 27 MHz
    input  logic       keyRstN,  // key2, idle high, low = restart both engines
    input  logic       uartRx,   // from BL702 USB-UART bridge
    output logic       uartTx,   // to BL702 USB-UART bridge
    input  logic       pmodRx,   // PMOD J5 pin 5 (L9), 3.3 V, pull-up
    output logic       pmodTx,   // PMOD J5 pin 6 (N8), 3.3 V
    output logic [3:0] ledN      // led2..led5, active low
);
    // 8 PIO cycles per bit: divide = 27 MHz / (8 * 115200) = 29 + 76/256
    localparam [15:0] CLK_DIV_INT  = 29;
    localparam [7:0]  CLK_DIV_FRAC = 76;

    // Hold the engines in reset for a few cycles after configuration, and while the key is down.
    logic [3:0] porCnt = 0;
    always_ff @(posedge clk) if (porCnt != 4'hF) porCnt <= porCnt + 1;
    logic keySync0 = 1'b1, keySync = 1'b1;
    always_ff @(posedge clk) begin keySync0 <= keyRstN; keySync <= keySync0; end
    logic run;
    assign run = (porCnt == 4'hF) && keySync;

    logic rxLine;
    assign rxLine = uartRx & pmodRx;   // both idle high

    // ---------------------------------------------------------------- receiver
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  rxAddr;   logic [15:0] rxInstr;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] rxWrapBottom, rxWrapTop;
    logic [2:0]  rxSideCount; logic rxSideOpt, rxSidePindirs;
    UartRxRom rxRom (
        .addr(rxAddr), .instr(rxInstr), .wrapBottom(rxWrapBottom), .wrapTop(rxWrapTop),
        .sideSetCount(rxSideCount), .sideSetOpt(rxSideOpt), .sideSetPindirs(rxSidePindirs)
    );

    logic [7:0]  rxFifoData;            // the received byte sits in the top byte of the FIFO word
    logic        rxFifoEmpty;
    logic        txFifoFull;
    logic [7:0]  rxIrq;
    logic        echo;
    assign echo = !rxFifoEmpty && !txFifoFull;   // move one byte per cycle when possible

    PioProgramCfgIf rxProgCfg ();

    PioClockCfgIf rxClkCfg ();

    PioPinCfgIf rxPinCfg ();

    PioShiftCfgIf rxShiftCfg ();
    PioRomConfig #(.CLK_DIV_INT(CLK_DIV_INT), .CLK_DIV_FRAC(CLK_DIV_FRAC), .OUT_COUNT(0), .SET_COUNT(0)) rxCfgGen (
        .wrapBottom(rxWrapBottom), .wrapTop(rxWrapTop), .sideSetCount(rxSideCount),
        .sideSetOpt(rxSideOpt), .sideSetPindirs(rxSidePindirs),
        .progCfg(rxProgCfg), .clkCfg(rxClkCfg), .pinCfg(rxPinCfg), .shiftCfg(rxShiftCfg));
    PioPinsIf rxPins ();
    TxPortIf  rxFifoIn ();
    RxPortIf  rxFifoOut ();
    assign rxPins.pinsIn   = {31'(0), rxLine};
    assign rxFifoIn.wrEn   = 1'b0;
    assign rxFifoIn.wrData = 0;
    assign rxFifoOut.rdEn  = echo;
    assign rxFifoData      = rxFifoOut.rdData[31:24];
    assign rxFifoEmpty     = rxFifoOut.empty;
    PioEngine #(.SM_ID(0)) rxEngine (
        .clk(clk), .rstN(1'b1), .enable(run), .instrAddr(rxAddr), .instr(rxInstr),

        .progCfg(rxProgCfg), .clkCfg(rxClkCfg), .pinCfg(rxPinCfg), .shiftCfg(rxShiftCfg), .pins(rxPins), .tx(rxFifoIn), .rx(rxFifoOut), .irqFlags(rxIrq), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr()
    );

    // ---------------------------------------------------------------- transmitter
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0]  txAddr;   logic [15:0] txInstr;
    logic [PioIsaPkg::PROG_ADDR_BITS-1:0] txWrapBottom, txWrapTop;
    logic [2:0]  txSideCount; logic txSideOpt, txSidePindirs;
    UartTxRom txRom (
        .addr(txAddr), .instr(txInstr), .wrapBottom(txWrapBottom), .wrapTop(txWrapTop),
        .sideSetCount(txSideCount), .sideSetOpt(txSideOpt), .sideSetPindirs(txSidePindirs)
    );

    PioProgramCfgIf txProgCfg ();

    PioClockCfgIf txClkCfg ();

    PioPinCfgIf txPinCfg ();

    PioShiftCfgIf txShiftCfg ();
    PioRomConfig #(.CLK_DIV_INT(CLK_DIV_INT), .CLK_DIV_FRAC(CLK_DIV_FRAC), .OUT_COUNT(1), .SET_COUNT(1),
                   .PINS_OUT_INIT(1), .PINS_DIR_INIT(1)) txCfgGen (   // line idles high
        .wrapBottom(txWrapBottom), .wrapTop(txWrapTop), .sideSetCount(txSideCount),
        .sideSetOpt(txSideOpt), .sideSetPindirs(txSidePindirs),
        .progCfg(txProgCfg), .clkCfg(txClkCfg), .pinCfg(txPinCfg), .shiftCfg(txShiftCfg));
    PioPinsIf txPins ();
    TxPortIf  txFifoIn ();
    RxPortIf  txFifoOut ();
    assign txPins.pinsIn   = 0;
    assign txFifoIn.wrEn   = echo;
    assign txFifoIn.wrData = {24'(0), rxFifoData};
    assign txFifoFull      = txFifoIn.full;
    assign txFifoOut.rdEn  = 1'b0;
    PioEngine #(.SM_ID(0)) txEngine (
        .clk(clk), .rstN(1'b1), .enable(run), .instrAddr(txAddr), .instr(txInstr),

        .progCfg(txProgCfg), .clkCfg(txClkCfg), .pinCfg(txPinCfg), .shiftCfg(txShiftCfg), .pins(txPins), .tx(txFifoIn), .rx(txFifoOut), .irqFlags(), .irqClear(0), .irqExtSet(8'h00), .irqExtClr(8'h00), .irqSet(), .irqClr()
    );

    logic txLine;
    assign txLine = txPins.pinsDir[0] ? txPins.pinsOut[0] : 1'b1;
    assign uartTx = txLine;
    assign pmodTx = txLine;

    // ---------------------------------------------------------------- LEDs
    logic [3:0] lastByte = 0;
    always_ff @(posedge clk) if (echo) lastByte <= rxFifoData[3:0];
    assign ledN = ~lastByte;

    logic _unused;
    assign _unused = &{rxPins.pinsOut, rxPins.pinsDir, rxIrq, txPins.pinsOut[31:1], txPins.pinsDir[31:1], 1'b0};
endmodule
