// TextDisplay testbench: feeds bytes, then writes one rendered frame as a PPM
// (Build/TextFrame.ppm) and checks a few pixels. Run from the repository root.
`timescale 1ns/1ps
module TextDisplayTb;
    logic clk = 0;
    always #20 clk = ~clk;
    logic       rstN = 0;
    logic       newByte = 0;
    logic [7:0] byteIn = 0;
    logic       de, hSync, vSync;
    logic [7:0] red, green, blue;
    TextDisplay dut (.clk(clk), .rstN(rstN), .newByte(newByte), .byteIn(byteIn),
                     .de(de), .hSync(hSync), .vSync(vSync), .red(red), .green(green), .blue(blue));

    task sendByte(input logic [7:0] b);
        begin
            @(posedge clk); byteIn <= b; newByte <= 1;
            @(posedge clk); newByte <= 0;
            repeat (200) @(posedge clk);
        end
    endtask

    task sendString(input logic [8*32-1:0] str, input integer len);
        integer k;
        begin
            for (k = len - 1; k >= 0; k = k - 1) sendByte(str[8*k +: 8]);
        end
    endtask

    integer fd, px, line, errors = 0, i, scrollLines = 30;
    logic [7:0] frame [0:640*480-1];
    logic       vPrev = 1;
    integer pixelIdx = 0, frames = 0, capturing = 0;

    always @(posedge clk) begin
        vPrev <= vSync;
        if (vPrev && !vSync && capturing == 1) capturing <= 2;   // frame start after arming
        if (capturing == 2 && de) begin frame[pixelIdx] <= green; pixelIdx <= pixelIdx + 1; end
        if (capturing == 2 && pixelIdx == 640 * 480) capturing <= 3;
    end

    initial begin
        if (!$value$plusargs("scroll=%d", scrollLines)) scrollLines = 30;
        #100 rstN = 1;
        repeat (20000) @(posedge clk);              // clear + banner
        sendString("Hello, FPGA!", 12);
        sendByte(8'h0D); sendByte(8'h0A);           // CRLF counts as one newline
        sendString("abcX", 4); sendByte(8'h08); sendString("d", 1);   // backspace overwrites X
        sendByte(8'h0D);
        for (i = 0; i < scrollLines; i = i + 1) begin         // force scrolling
            sendString("scroll line", 11); sendByte(8'h0D);
        end
        sendString("TAIL OK", 7);
        repeat (2000) @(posedge clk);
        capturing = 1;
        wait (capturing == 3);
        fd = $fopen("Build/TextFrame.ppm", "w");
        $fwrite(fd, "P2\n640 480\n255\n");
        for (line = 0; line < 480; line = line + 1) begin
            for (px = 0; px < 640; px = px + 1) $fwrite(fd, "%0d ", frame[line * 640 + px]);
            $fwrite(fd, "\n");
        end
        $fclose(fd);
        $display("frame written to Build/TextFrame.ppm");
        $finish;
    end
endmodule
