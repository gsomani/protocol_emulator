// The board top level PioLoadTopRMII for PioLoadTopRMIITb.cpp, with short PHY reset and poll times. The bench's model
// of the RTL8201F drives RXD, CRS_DV and its side of MDIO; MDIO is a wire with a pull-up (the pad's on the board). The
// PHY's 50 MHz REF_CLK runs only once the PHY is out of reset, as on the board, starting at a phase of its own. For the
// bench's checks the MII transmit signals between the engines and the adapter come out too, and the state of MDIOSetup.
`default_nettype none

module PioLoadTopRMIIDut (
    input  logic       clk,
    input  logic       keyRstN,
    input  logic       uartRx,
    output logic       uartTx,
    output logic [3:0] ledN,
    output logic       clockREF,             // the PHY's REF_CLK
    output logic [1:0] dataTXRMII,
    output logic       enableTXRMII,
    input  logic [1:0] dataRXRMII,
    input  logic       validRXRMII,
    output logic       clockMDIO,
    output logic       lineMDIO,             // MDIO as both ends see it
    output logic       driveMDIO,            // the FPGA drives MDIO
    input  logic       phyDriveMDIO,         // the model drives MDIO, with phyOutMDIO
    input  logic       phyOutMDIO,
    output logic       rstPHYN,
    output logic       clockTX,              // MII TX_CLK, from the adapter (REF_CLK domain)
    output logic       enableTX,             // MII TX_EN and TXD, from the top level's flops (27 MHz domain)
    output logic [3:0] dataTX,
    output logic       foundPHY,
    output logic       setupDone,
    output logic       linkUp,
    output logic       uartFrameError
);
    tri1 [4:0] pad;
    tri1       mdio;

    logic freeREF = 1'b0, runREF = 1'b0;
    initial #3.3 forever #10 freeREF = !freeREF;
    always @(negedge freeREF) runREF <= rstPHYN;
    assign clockREF = freeREF && runREF;

    assign mdio = phyDriveMDIO ? phyOutMDIO : 1'bz;
    assign lineMDIO = mdio;

    PioLoadTopRMII #(.LED_STRETCH_BITS(12), .BLINK_BIT(10), .PHY_RESET_CLOCKS(2000), .PHY_START_CLOCKS(3000),
                     .PHY_POLL_CLOCKS(20000)) dut (
        .clk(clk), .keyRstN(keyRstN), .uartRx(uartRx), .uartTx(uartTx), .pad(pad), .ledN(ledN),
        .clockREF(clockREF), .dataTXRMII(dataTXRMII), .enableTXRMII(enableTXRMII), .dataRXRMII(dataRXRMII),
        .validRXRMII(validRXRMII), .clockMDIO(clockMDIO), .dataMDIO(mdio), .rstPHYN(rstPHYN));

    assign driveMDIO = dut.driveMDIO;
    assign clockTX   = dut.clockTX;
    assign enableTX  = dut.enableTX;
    assign dataTX    = dut.dataTX;
    assign foundPHY  = dut.foundPHY;
    assign setupDone = dut.setupDone;
    assign linkUp    = dut.linkUp;

    assign uartFrameError = 1'b0;           // not on an LED in this top level
endmodule
