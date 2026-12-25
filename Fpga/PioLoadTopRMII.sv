// Tang Primer 20K Dock top level with the Dock's own Ethernet PHY (RTL8201F, RMII, jack J9) instead of ours: the two
// PIO engines of PioLoadCore, programmed over the BL702 USB-serial port, with the same MII on the engine pins, so the
// MACs (EthMacTX.pio, EthMacRX.pio) run at 10 Mb/s. The link is 115200 baud (PIO_BAUD=115200 for the tools), and
// Tools/PioEthernet.py sends through it but no longer decodes what EthMacRX.pio receives:
//   pins 8-11 = TXD[3:0], pin 12 = TX_EN (engine 0's outputs), pin 13 = TX_CLK,
//   pins 14-17 = RXD[3:0], pin 18 = RX_DV, pin 19 = RX_CLK, pin 20 = CRS (see MIIRXAlign).
// RMIITX and RMIIRX turn that MII into the PHY's RMII on its 50 MHz REF_CLK; MDIOSetup resets the PHY and makes it
// advertise 10BASE-T only (half and full duplex). The PHY sends link pulses, autonegotiates and drives the line; its
// LEDs on J9 show the link and activity. Our own PHY (PMOD J6) is not in this build.
//
// EthRecorder records, at 120 MHz, the line under J9 (four wires tapped from its pins 1, 2, 3 and 6 to PMOD J6, each
// through about 1 kohm) and the RMII, for reference data; a PIO program (EthRecRead.pio, engine 1) reads it out:
//   pins 21-28 = the recorder's byte, pin 29 = done, pin 30 = more (inputs); pin 5 = next, pin 6 = arm, pin 7 = the
//   TX_EN trigger enable, pin 5 at the rise of arm the CRS_DV one (outputs of engine 1, which drives pins 0-7 only).
//   Tools/EthRecorder.py runs it.
// LEDs (lit = on): led2 = a program is running, led3 = last load/frame was rejected (until the next good load), led4 =
// the PHY (instead of the UART error): off = not found over MDIO (or still in reset), blinking = set up, no
// link, on = link up; led5 = serial activity. Key 2 restarts everything (and resets the PHY). PIO pins 0..4 are PMOD J5 pins 5..9.
`default_nettype none

module PioLoadTopRMII #(
    parameter int LED_STRETCH_BITS = 22,       // activity LED hold time, 2^22 clocks = 155 ms
    parameter int BLINK_BIT        = 23,       // led4 blinks with 2^(BLINK_BIT+1) clocks (0.6 s)
    parameter int PHY_RESET_CLOCKS = 540_000,  // MDIOSetup's times (27 MHz clocks): 20 ms of reset,
    parameter int PHY_START_CLOCKS = 5_400_000,//   200 ms before the first MDIO frame,
    parameter int PHY_POLL_CLOCKS  = 1_350_000,//   the link read every 50 ms
    parameter int REC_DEPTH_LOG2   = 15,       // EthRecorder: 32768 words of block RAM,
    parameter int REC_PRE_WORDS    = 2048      //   up to 2048 of them before the trigger
) (
    input  logic       clk,                    // 27 MHz
    input  logic       keyRstN,                // key2, idle high, low = reset
    input  logic       uartRx,                 // from BL702 USB-UART bridge
    output logic       uartTx,                 // to BL702 USB-UART bridge
    inout  wire  [4:0] pad,                    // PMOD J5 pins 5..9
    output logic [3:0] ledN,                   // led2..led5, active low
    input  logic       clockREF,               // RMII REF_CLK, 50 MHz from the PHY (its TXC pin)
    output logic [1:0] dataTXRMII,             // RMII TXD[1:0]
    output logic       enableTXRMII,           // RMII TX_EN
    input  logic [1:0] dataRXRMII,             // RMII RXD[1:0]
    input  logic       validRXRMII,            // RMII CRS_DV
    output logic       clockMDIO,              // MDC
    inout  wire        dataMDIO,               // MDIO
    output logic       rstPHYN,                // PHYRSTB (also the USB3317's reset on the Dock)
    input  logic       plusTapTX,              // the line under J9, for EthRecorder: pin 1 (the PHY's TX+), PMOD J6 pin 11
    input  logic       minusTapTX,             //   pin 2 (TX-), J6 pin 12
    input  logic       plusTapRX,              //   pin 3 (RX+), J6 pin 6
    input  logic       minusTapRX              //   pin 6 (RX-), J6 pin 5
);
    localparam int MII_TXD_PIN       = 8;      // TXD[3:0] on pins 8-11
    localparam int MII_TX_EN_PIN     = 12;
    localparam int MII_TX_CLOCK_PIN  = 13;
    localparam int MII_RXD_PIN       = 14;     // RXD[3:0] on pins 14-17
    localparam int MII_RX_DV_PIN     = 18;
    localparam int MII_RX_CLOCK_PIN  = 19;
    localparam int MII_CRS_PIN       = 20;
    localparam int REC_NEXT_PIN      = 5;      // also the CRS_DV trigger enable at the rise of arm
    localparam int REC_ARM_PIN       = 6;
    localparam int REC_TX_ENABLE_PIN = 7;
    localparam int REC_BYTE_PIN      = 21;     // the byte on pins 21-28
    localparam int REC_DONE_PIN      = 29;
    localparam int REC_MORE_PIN      = 30;

    // reset: a few clocks after configuration, and while the key is down
    logic [3:0] porCnt = 0;
    logic       keySync0 = 1'b1, keySync = 1'b1;
    always_ff @(posedge clk) begin
        if (porCnt != 4'hF) porCnt <= porCnt + 1;
        keySync0 <= keyRstN;
        keySync  <= keySync0;
    end
    logic rstN;
    assign rstN = (porCnt == 4'hF) && keySync;

    PioPinsIf    pins ();
    /* verilator lint_off UNUSEDSIGNAL */  // only the 5 pad bits are wired out
    logic [7:0]  padOeInvert;
    /* verilator lint_on UNUSEDSIGNAL */
    logic        run, byteValid, frameOk, frameError;
    // not converted to the chip's 60/30 MHz clocks yet: its engines run at the 27 MHz board clock
    PioLoadCore #(.CLK_HZ(27_000_000), .TIMEOUT_CLKS(270_000)) core (
        .clk(clk), .rstN(rstN), .uartRx(uartRx), .uartTx(uartTx),
        .pins(pins), .padOeInvert(padOeInvert),
        .run(run), .byteValid(byteValid), .frameOk(frameOk), .frameError(frameError),
        .uartFrameError());

    logic [31:0] padsIn;
    PioPads #(.N_PADS(5)) pads (
        .pad(pad), .enable(run), .oeInvert(padOeInvert[4:0]), .pinsOut(pins.pinsOut), .pinsDir(pins.pinsDir), .pinsIn(padsIn));

    // the engines read the pads and, above them, the MII from the RMII adapter
    logic       clockTX, validRX, clockRX, carrierRX;
    logic [3:0] dataRX;
    logic       recDone, recMore;
    logic [7:0] recByte;
    always_comb begin
        pins.pinsIn                       = padsIn;
        pins.pinsIn[MII_TX_CLOCK_PIN]     = clockTX;
        pins.pinsIn[MII_RXD_PIN +: 4]     = dataRX;
        pins.pinsIn[MII_RX_DV_PIN]        = validRX;
        pins.pinsIn[MII_RX_CLOCK_PIN]     = clockRX;
        pins.pinsIn[MII_CRS_PIN]          = carrierRX;
        pins.pinsIn[REC_BYTE_PIN +: 8]    = recByte;
        pins.pinsIn[REC_DONE_PIN]         = recDone;
        pins.pinsIn[REC_MORE_PIN]         = recMore;
    end

    // MII TXD and TX_EN from engine 0's pins: only while the engine runs and the direction is set,
    // from flops (they cross into the REF_CLK domain)
    logic       enableTX;
    logic [3:0] dataTX;
    always_ff @(posedge clk) begin
        if (!rstN) begin
            enableTX <= 1'b0;
            dataTX   <= '0;
        end else begin
            enableTX <= run && pins.pinsDir[MII_TX_EN_PIN] && pins.pinsOut[MII_TX_EN_PIN];
            dataTX   <= pins.pinsOut[MII_TXD_PIN +: 4];
        end
    end

    // the PHY's setup and link, over MDIO (27 MHz domain)
    logic outMDIO, driveMDIO, foundPHY, setupDone, linkUp;
    MDIOSetup #(.RESET_CLOCKS(PHY_RESET_CLOCKS), .START_CLOCKS(PHY_START_CLOCKS), .POLL_CLOCKS(PHY_POLL_CLOCKS)) mdio (
        .clk(clk), .rstN(rstN), .rstPHYN(rstPHYN), .clockMDIO(clockMDIO), .outMDIO(outMDIO), .driveMDIO(driveMDIO),
        .inMDIO(dataMDIO), .foundPHY(foundPHY), .setupDone(setupDone), .linkUp(linkUp));
    assign dataMDIO = driveMDIO ? outMDIO : 1'bz;

    // the RMII adapter in the REF_CLK domain. REF_CLK runs only while the PHY is out of reset, so this reset is
    // released by REF_CLK's own edges after rstN (two flops). clockRMII is REF_CLK after the input buffer, the net
    // PioLoadTopRMII.sdc constrains (named here, or nextpnr sees it under the name of a module's port).
    logic clockRMII;
    assign clockRMII = clockREF;
    logic [1:0] syncREF = 2'b00;
    always_ff @(posedge clockRMII) syncREF <= {syncREF[0], rstN};
    RMIITX rmiiTX (
        .clk(clockRMII), .rstN(syncREF[1]), .enableTX(enableTX), .dataTX(dataTX), .clockTX(clockTX),
        .enableRMII(enableTXRMII), .dataRMII(dataTXRMII));
    RMIIRX rmiiRX (
        .clk(clockRMII), .rstN(syncREF[1]), .dataRMII(dataRXRMII), .validRMII(validRXRMII), .dataRX(dataRX),
        .validRX(validRX), .clockRX(clockRX), .carrier(carrierRX));

    // the recorder at 120 MHz; its controls from engine pins (only while running, where the direction is set)
    logic clk120, rst120N;
    EthernetPLL pll (.clk27(clk), .rstN(rstN), .clk120(clk120), .rst120N(rst120N));
    function automatic logic enginePin(logic [4:0] n);
        return run && pins.pinsDir[n] && pins.pinsOut[n];
    endfunction
    EthRecorder #(.DEPTH_LOG2(REC_DEPTH_LOG2), .PRE_WORDS(REC_PRE_WORDS)) recorder (
        .clk120(clk120), .rst120N(rst120N), .taps({plusTapTX, minusTapTX, plusTapRX, minusTapRX}),
        .rmiiTX({enableTXRMII, dataTXRMII}), .rmiiRX({validRXRMII, dataRXRMII}),
        .clk(clk), .rstN(rstN), .arm(enginePin(5'(REC_ARM_PIN))),
        .triggerEnable({enginePin(5'(REC_NEXT_PIN)), enginePin(5'(REC_TX_ENABLE_PIN))}), .next(enginePin(5'(REC_NEXT_PIN))),
        .done(recDone), .more(recMore), .readByte(recByte));

    // status LEDs
    logic rejected = 1'b0, activity;
    always_ff @(posedge clk) begin
        if (!rstN)           rejected <= 1'b0;
        else if (frameOk)    rejected <= 1'b0;
        else if (frameError) rejected <= 1'b1;
    end
    PulseStretch #(.BITS(LED_STRETCH_BITS)) stretch (
        .clk(clk), .rstN(rstN), .pulse(byteValid || !uartTx), .stretched(activity));
    logic [BLINK_BIT:0] blink = '0;
    always_ff @(posedge clk) blink <= blink + 1'b1;
    logic phyLed;
    assign phyLed = foundPHY && setupDone && (linkUp || blink[BLINK_BIT]);

    assign ledN = ~{activity, phyLed, rejected, run};
endmodule
