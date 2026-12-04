// SPDX-License-Identifier: Apache-2.0
// External memory link for a 128-bit cache line carried in two 64-bit beats.
module dma_cache_backing(input logic clk, rst, req_valid, rsp_ready,
                         input logic [63:0] req_data,
                         output logic rsp_valid, output logic [63:0] rsp_data);
    logic [63:0] memory[bit [31:0]];
    logic [31:0] addr;
    int unsigned reads, writes;

    function automatic logic [63:0] load(input logic [31:0] a);
        int unsigned chunk;
        if (memory.exists(a)) return memory[a];
        if (a >= 'h10000000 && a < 'h10000040) begin
            chunk = (a - 'h10000000) / 8;
            return (chunk[0] ? 64'h80000000 : 64'h40000000) + (chunk << 20);
        end
        return {a, ~a};
    endfunction
    assign rsp_valid = reads != 0;
    assign rsp_data = load(addr);

    always @(posedge clk) begin
        if (!rst) begin
            reads <= 0;
            writes <= 0;
            addr <= 0;
            memory.delete();
        end else if (req_valid && writes != 0) begin
            memory[addr] = req_data;
            writes <= writes - 1;
            addr <= addr + 8;
        end else if (req_valid) begin
            assert (reads == 0) else $fatal(1, "overlapping memory link commands");
            addr <= {req_data[31:1], 1'b0};
            if (req_data[0]) writes <= 2;
            else reads <= 2;
        end else if (rsp_valid && rsp_ready) begin
            reads <= reads - 1;
            addr <= addr + 8;
        end
    end
endmodule
