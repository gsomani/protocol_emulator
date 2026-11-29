// A JTAG TAP (IEEE 1149.1) for the testbench: the 16-state controller, a 4-bit instruction
// register and three data registers.
//  * IR 1 IDCODE (32 bits, read only, selected by reset), 2 USER (32 bits, a scratch register that
//    captures its value and takes the shifted-in value on Update-DR), F BYPASS (1 bit, captures 0);
//    any other instruction selects BYPASS, as the standard asks.
//  * Capture-IR loads 0001 (the two LSBs must be 01), Test-Logic-Reset (five TMS ones, or TRST,
//    which is not modelled) selects IDCODE.
// Timing follows the standard: TDI and TMS are sampled on the rising edge of TCK, the registers
// shift and update there, and TDO changes on the falling edge (it is released, and the bus pull-up
// reads it as 1, outside Shift-IR and Shift-DR).
`timescale 1ns/1ps
`default_nettype none

module JtagTapModel #(
    parameter [31:0] IDCODE = 32'h1BA00477
) (
    input wire tck,
    input wire tdi,
    input wire tms,
    inout wire tdo
);
    localparam [3:0] S_RESET = 4'd0, S_IDLE = 4'd1, S_DR_SELECT = 4'd2, S_DR_CAPTURE = 4'd3, S_DR_SHIFT = 4'd4,
                     S_DR_EXIT1 = 4'd5, S_DR_PAUSE = 4'd6, S_DR_EXIT2 = 4'd7, S_DR_UPDATE = 4'd8,
                     S_IR_SELECT = 4'd9, S_IR_CAPTURE = 4'd10, S_IR_SHIFT = 4'd11, S_IR_EXIT1 = 4'd12,
                     S_IR_PAUSE = 4'd13, S_IR_EXIT2 = 4'd14, S_IR_UPDATE = 4'd15;
    localparam [3:0] I_IDCODE = 4'h1, I_USER = 4'h2, I_BYPASS = 4'hF;

    reg [3:0]  state = S_RESET, prevState = S_RESET;
    reg [3:0]  ir = I_IDCODE, irShift = 0;
    reg [31:0] drShift = 0, user = 0;
    reg        bypass = 0;
    reg        tdoValue = 1, tdoEnable = 0;
    assign tdo = tdoEnable ? tdoValue : 1'bz;

    // what the testbench checks
    integer resetCount = 0, irScans = 0, drScans = 0, irBits = 0, drBits = 0, clockCount = 0;
    reg [3:0]  lastIr = I_IDCODE;
    reg [31:0] lastUserWrite = 0;

    function [3:0] nextState(input [3:0] s, input t);
        case (s)
            S_RESET:      nextState = t ? S_RESET : S_IDLE;
            S_IDLE:       nextState = t ? S_DR_SELECT : S_IDLE;
            S_DR_SELECT:  nextState = t ? S_IR_SELECT : S_DR_CAPTURE;
            S_DR_CAPTURE: nextState = t ? S_DR_EXIT1 : S_DR_SHIFT;
            S_DR_SHIFT:   nextState = t ? S_DR_EXIT1 : S_DR_SHIFT;
            S_DR_EXIT1:   nextState = t ? S_DR_UPDATE : S_DR_PAUSE;
            S_DR_PAUSE:   nextState = t ? S_DR_EXIT2 : S_DR_PAUSE;
            S_DR_EXIT2:   nextState = t ? S_DR_UPDATE : S_DR_SHIFT;
            S_DR_UPDATE:  nextState = t ? S_DR_SELECT : S_IDLE;
            S_IR_SELECT:  nextState = t ? S_RESET : S_IR_CAPTURE;
            S_IR_CAPTURE: nextState = t ? S_IR_EXIT1 : S_IR_SHIFT;
            S_IR_SHIFT:   nextState = t ? S_IR_EXIT1 : S_IR_SHIFT;
            S_IR_EXIT1:   nextState = t ? S_IR_UPDATE : S_IR_PAUSE;
            S_IR_PAUSE:   nextState = t ? S_IR_EXIT2 : S_IR_PAUSE;
            S_IR_EXIT2:   nextState = t ? S_IR_UPDATE : S_IR_SHIFT;
            default:      nextState = t ? S_DR_SELECT : S_IDLE;     // S_IR_UPDATE
        endcase
    endfunction

    // length of the selected data register
    function integer drLength(input [3:0] instruction);
        drLength = (instruction == I_IDCODE || instruction == I_USER) ? 32 : 1;
    endfunction

    always @(posedge tck) begin
        // the register actions of the state the TAP is in now, then the state moves
        clockCount = clockCount + 1;
        case (state)
            S_DR_CAPTURE: begin
                case (ir)
                    I_IDCODE: drShift = IDCODE;
                    I_USER:   drShift = user;
                    default:  bypass = 0;
                endcase
            end
            S_DR_SHIFT: begin
                drBits = drBits + 1;
                if (drLength(ir) == 32) drShift = {tdi, drShift[31:1]};
                else bypass = tdi;
            end
            S_DR_UPDATE: begin
                drScans = drScans + 1;
                if (ir == I_USER) begin user = drShift;  lastUserWrite = drShift; end
            end
            S_IR_CAPTURE: irShift = 4'b0001;
            S_IR_SHIFT: begin
                irBits = irBits + 1;
                irShift = {tdi, irShift[3:1]};
            end
            S_IR_UPDATE: begin
                irScans = irScans + 1;
                ir = irShift;  lastIr = irShift;
            end
            default: ;
        endcase
        prevState = state;
        state = nextState(state, tms);
        if (state == S_RESET) begin
            ir = I_IDCODE;                                          // reset selects IDCODE
            if (prevState != S_RESET) resetCount = resetCount + 1;
        end
    end

    always @(negedge tck) begin
        if (state == S_DR_SHIFT) begin
            tdoEnable = 1;
            tdoValue  = (drLength(ir) == 32) ? drShift[0] : bypass;
        end else if (state == S_IR_SHIFT) begin
            tdoEnable = 1;
            tdoValue  = irShift[0];
        end else tdoEnable = 0;
    end
endmodule
