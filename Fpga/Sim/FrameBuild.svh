// Frame helpers for the byte-level loader testbenches. Include inside a module
// that declares clk, byteValid and byteData. Frames are built by hand here,
// independent of Tools/PioFrame.py.
//   buildFrame(type, lenField, nWords)  load-frame layout (26 config bytes + words)
//   buildData(lenField, nWords)         data frame, word i = dataWord(i)
logic [7:0] frame [0:127];
integer frameBytes;

function logic [7:0] hdrByte(input integer i);
    case (i)
        0: hdrByte = 8'h03;  1: hdrByte = 8'h09;  2: hdrByte = 8'h1B;   // wrap 3..9, side-set 3 bits opt pindirs
        3: hdrByte = 8'h34;  4: hdrByte = 8'h12;  5: hdrByte = 8'h56;   // divider 0x1234 + 0x56/256
        6: hdrByte = 8'h07;  7: hdrByte = 8'h08;  8: hdrByte = 8'h1F;   // inBase outBase outCount
        9: hdrByte = 8'h0A; 10: hdrByte = 8'h05; 11: hdrByte = 8'h0C; 12: hdrByte = 8'h0D;
        13: hdrByte = 8'h0A; 14: hdrByte = 8'h11; 15: hdrByte = 8'h12;  // shift flags, thresholds
        16: hdrByte = 8'h11; 17: hdrByte = 8'h22; 18: hdrByte = 8'h33; 19: hdrByte = 8'h44;
        20: hdrByte = 8'h55; 21: hdrByte = 8'h66; 22: hdrByte = 8'h77; 23: hdrByte = 8'h88;
        24: hdrByte = 8'h15;                                            // status: sel 1, n 10
        default: hdrByte = 8'h13;                                       // padOeInvert
    endcase
endfunction

function logic [15:0] wordOf(input integer i);
    wordOf = {8'(8'hA0 + i), 8'(8'h10 + i)};
endfunction

function logic [31:0] dataWord(input integer i);
    dataWord = {8'(8'hD0 + i), 8'(8'hC0 + i), 8'(8'hB0 + i), 8'(8'hA0 + i)};
endfunction

// set the checksum byte so that type..checksum sums to 0
task sealFrame;
    integer i;
    logic [7:0] s;
    begin
        s = 8'd0;
        for (i = 2; i < frameBytes - 1; i = i + 1) s = s + frame[i];
        frame[frameBytes - 1] = 8'd0 - s;
    end
endtask

task buildFrame(input logic [7:0] frameType, input integer lenField, input integer nWords);
    integer i, k;
    logic [15:0] w;
    begin
        frame[0] = 8'hA5;  frame[1] = 8'h5A;  frame[2] = frameType;  frame[3] = lenField[7:0];
        for (i = 0; i < 26; i = i + 1) frame[4 + i] = hdrByte(i);
        for (k = 0; k < nWords; k = k + 1) begin
            w = wordOf(k);
            frame[30 + 2 * k]     = w[7:0];
            frame[30 + 2 * k + 1] = w[15:8];
        end
        frameBytes = 30 + 2 * nWords + 1;
        sealFrame;
    end
endtask

task good(input integer nWords);
    buildFrame(8'h01, nWords, nWords);
endtask

task buildData(input integer lenField, input integer nWords);
    integer k;
    logic [31:0] w;
    begin
        frame[0] = 8'hA5;  frame[1] = 8'h5A;  frame[2] = 8'h02;  frame[3] = lenField[7:0];
        for (k = 0; k < nWords; k = k + 1) begin
            w = dataWord(k);
            frame[4 + 4 * k] = w[7:0];   frame[5 + 4 * k] = w[15:8];
            frame[6 + 4 * k] = w[23:16]; frame[7 + 4 * k] = w[31:24];
        end
        frameBytes = 4 + 4 * nWords + 1;
        sealFrame;
    end
endtask

task sendRange(input integer first, input integer last);
    integer i;
    begin
        for (i = first; i <= last; i = i + 1) begin
            byteData <= frame[i];  byteValid <= 1;  @(posedge clk);
            byteValid <= 0;  repeat (3) @(posedge clk);
        end
    end
endtask

task sendFrame;
    begin sendRange(0, frameBytes - 1); repeat (5) @(posedge clk); end
endtask

task idle(input integer clks);
    repeat (clks) @(posedge clk);
endtask
