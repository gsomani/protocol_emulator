// 80x30 text terminal on 640x480 @ 60 Hz: character RAM, 8x16 font ROM, a small
// terminal state machine (printable ASCII, CR, LF, backspace, scrolling) and a
// blinking block cursor. All logic runs on the pixel clock; bytes arrive through
// newByte (one-clock strobe) with byteIn stable at that moment.
//
// After reset it clears the screen and writes a banner through the same path.
// Output is aligned: de/hSync/vSync/red/green/blue all lag the timing by 4 clocks.
`default_nettype none

module TextDisplay (
    input  logic       clk,        // pixel clock
    input  logic       rstN,
    input  logic       newByte,
    input  logic [7:0] byteIn,
    output logic       de,
    output logic       hSync,
    output logic       vSync,
    output logic [7:0] red,
    output logic [7:0] green,
    output logic [7:0] blue
);
    localparam [6:0] COLS = 7'd80;
    localparam [4:0] ROWS = 5'd30;
    localparam [7:0] BANNER_LEN = 8'd135;
    localparam [8*BANNER_LEN-1:0] BANNER = {"PIO UART -> HDMI text terminal", 8'h0A, "Tang Primer 20K Dock, 115200 8N1 on the USB-UART port", 8'h0A, "Type in your terminal and the text appears here.", 8'h0A, 8'h0A};

    // ---------------------------------------------------------------- timing
    logic       de0, hs0, vs0;
    logic [9:0] x0, y0;
    VideoTiming timing (.clk(clk), .rstN(rstN), .de(de0), .hSync(hs0), .vSync(vs0), .x(x0), .y(y0));

    // ---------------------------------------------------------------- memories
    logic [7:0] charRam [0:4095];
    logic [7:0] fontRom [0:2047];
    initial $readmemh("Fpga/Hdmi/Font8x16.hex", fontRom);

    logic        wrEn;
    logic [11:0] wrAddr;
    logic [7:0]  wrData;
    always_ff @(posedge clk) if (wrEn) charRam[wrAddr] <= wrData;

    // ---------------------------------------------------------------- terminal
    localparam [1:0] ST_INIT = 2'd0, ST_BANNER = 2'd1, ST_RUN = 2'd2, ST_CLEAR = 2'd3;

    logic [1:0]  state;
    logic [11:0] initCnt;
    logic [7:0]  bannerIdx;
    logic [6:0]  col;
    logic [4:0]  row;          // logical cursor row 0..29
    logic [4:0]  topRow;       // physical row shown at the top of the screen
    logic        prevCr;
    logic [4:0]  clearRow;
    logic [6:0]  clearCnt;

    // physical row of a logical row
    function automatic logic [4:0] physOf(input logic [4:0] logicalRow, input logic [4:0] top);
        logic [5:0] sum;
        begin
            sum = {1'b0, logicalRow} + {1'b0, top};
            physOf = (sum >= {1'b0, ROWS}) ? sum - {1'b0, ROWS} : sum[4:0];
        end
    endfunction

    function automatic logic [11:0] cellOf(input logic [4:0] physRow, input logic [6:0] column);
        cellOf = {2'b00, physRow, 6'b0} + {4'b0, physRow, 4'b0} + {5'b0, column};   // physRow*80 + column
    endfunction

    logic [4:0] cursorPhys;
    assign cursorPhys = physOf(row, topRow);

    logic bannerBusy;
    assign bannerBusy = (state == ST_BANNER);
    logic reqValid;
    assign reqValid = (state == ST_RUN) ? newByte : bannerBusy;
    logic [7:0] reqCode;
    assign reqCode = (state == ST_RUN) ? byteIn :
                             BANNER[8 * (BANNER_LEN - 8'd1 - bannerIdx) +: 8];

    task newline;
        begin
            col    <= 7'd0;
            if (row == ROWS - 5'd1) begin
                topRow   <= (topRow == ROWS - 5'd1) ? 5'd0 : topRow + 5'd1;
                clearRow <= topRow;          // the row scrolled off becomes the new bottom row
                clearCnt <= 7'd0;
                state    <= ST_CLEAR;
            end else begin
                row <= row + 5'd1;
            end
        end
    endtask

    always_ff @(posedge clk) begin
        wrEn <= 1'b0;
        if (!rstN) begin
            state     <= ST_INIT;
            initCnt   <= 12'd0;
            bannerIdx <= 8'd0;
            col       <= 7'd0;
            row       <= 5'd0;
            topRow    <= 5'd0;
            prevCr    <= 1'b0;
        end else begin
            case (state)
                ST_INIT: begin                       // fill the whole RAM with spaces
                    wrEn   <= 1'b1;
                    wrAddr <= initCnt;
                    wrData <= 8'h20;
                    initCnt <= initCnt + 12'd1;
                    if (initCnt == 12'd4095) state <= ST_BANNER;
                end
                ST_CLEAR: begin                      // blank the row that just scrolled in
                    wrEn   <= 1'b1;
                    wrAddr <= cellOf(clearRow, clearCnt);
                    wrData <= 8'h20;
                    clearCnt <= clearCnt + 7'd1;
                    if (clearCnt == COLS - 7'd1) state <= bannerIdx == BANNER_LEN ? ST_RUN : ST_BANNER;
                end
                default: ;
            endcase

            if ((state == ST_RUN || state == ST_BANNER) && reqValid) begin
                if (state == ST_BANNER) begin
                    bannerIdx <= bannerIdx + 8'd1;
                    if (bannerIdx == BANNER_LEN - 8'd1) state <= ST_RUN;
                end
                case (reqCode)
                    8'h0D: begin newline; prevCr <= 1'b1; end
                    8'h0A: begin if (!prevCr) newline; prevCr <= 1'b0; end
                    8'h08, 8'h7F: begin
                        prevCr <= 1'b0;
                        if (col != 7'd0) begin
                            col    <= col - 7'd1;
                            wrEn   <= 1'b1;
                            wrAddr <= cellOf(cursorPhys, col - 7'd1);
                            wrData <= 8'h20;
                        end
                    end
                    default: begin
                        prevCr <= 1'b0;
                        if (reqCode >= 8'h20 && reqCode <= 8'h7E) begin
                            wrEn   <= 1'b1;
                            wrAddr <= cellOf(cursorPhys, col);
                            wrData <= reqCode;
                            if (col == COLS - 7'd1) newline;
                            else                    col <= col + 7'd1;
                        end
                    end
                endcase
            end
        end
    end

    // ---------------------------------------------------------------- renderer
    logic [5:0] frameCnt = 6'd0;
    always_ff @(posedge clk) if (x0 == 10'd0 && y0 == 10'd0) frameCnt <= frameCnt + 6'd1;

    logic [4:0] logicalRow;
    assign logicalRow = y0[8:4];
    logic [4:0] physRow;
    assign physRow = physOf(logicalRow, topRow);
    logic [6:0] charCol;
    assign charCol = x0[9:3];
    logic isCursor;
    assign isCursor = (logicalRow == row) && (charCol == col) && frameCnt[5];

    // stage 1: character RAM address
    logic [11:0] rdAddr;
    logic        de1, hs1, vs1, cur1;
    logic [2:0]  xLow1;
    logic [3:0]  yLow1;
    always_ff @(posedge clk) begin
        rdAddr <= cellOf(physRow, charCol);
        de1 <= de0; hs1 <= hs0; vs1 <= vs0; cur1 <= isCursor;
        xLow1 <= x0[2:0]; yLow1 <= y0[3:0];
    end

    // stage 2: character code
    logic [7:0] charCode;
    logic       de2, hs2, vs2, cur2;
    logic [2:0] xLow2;
    logic [3:0] yLow2;
    always_ff @(posedge clk) begin
        charCode <= charRam[rdAddr];
        de2 <= de1; hs2 <= hs1; vs2 <= vs1; cur2 <= cur1;
        xLow2 <= xLow1; yLow2 <= yLow1;
    end

    // stage 3: font row
    logic [7:0] fontBits;
    logic       de3, hs3, vs3, cur3;
    logic [2:0] xLow3;
    always_ff @(posedge clk) begin
        fontBits <= fontRom[{charCode[6:0], yLow2}];
        de3 <= de2; hs3 <= hs2; vs3 <= vs2; cur3 <= cur2;
        xLow3 <= xLow2;
    end

    // stage 4: pixel colour (green phosphor on black, block cursor inverts the cell)
    logic pixelOn;
    assign pixelOn = fontBits[3'd7 - xLow3] ^ cur3;
    always_ff @(posedge clk) begin
        de    <= de3;
        hSync <= hs3;
        vSync <= vs3;
        red   <= (pixelOn && de3) ? 8'h40 : 8'h00;
        green <= (pixelOn && de3) ? 8'hFF : 8'h00;
        blue  <= (pixelOn && de3) ? 8'h40 : 8'h00;
    end
endmodule
