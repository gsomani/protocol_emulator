// Shared by the PioEngine test modules: include inside a module that declares
// `output reg [31:0] errors`. Counts and reports a mismatch.
task check(input [255:0] name, input [31:0] got, input [31:0] want);
    if (got !== want) begin
        errors = errors + 1;
        $display("FAIL %0s: got %h want %h", name, got, want);
    end
endtask
