// SPDX-License-Identifier: Apache-2.0
module cpu_decode_test #(
    parameter int Width = 48,
    parameter bit HighCached = 0
) (
    input logic clk,
    rstn,
    output logic done
);
    logic arvalid, awvalid, wvalid, arready, awready, wready, rvalid, bvalid;
    logic dram_read, dram_write, high_cacheable, high_executable;
    logic [1:0] rresp, bresp;
    logic [63:0] addr, rdata, dram_read_addr, dram_write_addr;
    cpu_decode_tb #(
        .Width(Width),
        .HighCached(HighCached)
    ) driver (
        .*
    );

    int index, cycles, memory_requests;
    bit write_access, active, mapped;
    localparam int Cases = Width == 48 ? 8 : 4;
    always_comb begin
        mapped = 1;
        case (index)
            0: addr = 64'h80000000;
            1: addr = 64'hbffffff8;
            2: addr = Width == 48 ? 64'h8000_80000000 : 64'hc0000000;
            3: addr = Width == 48 ? 64'h8000_bffffff8 : 64'hfffffff8;
            4: begin
                addr   = 64'h8000_c0000000;
                mapped = 0;
            end
            5: begin
                addr   = 64'hc0000000;
                mapped = 0;
            end
            6: begin
                addr   = 64'h0001_0000_80000000;
                mapped = 0;
            end
            default: begin
                addr   = 64'h0001_0000_00010000;
                mapped = 0;
            end
        endcase
    end
    always_ff @(posedge clk) begin
        if (!rstn) begin
            index           <= 0;
            write_access    <= 0;
            active          <= 0;
            done            <= 0;
            arvalid         <= 0;
            awvalid         <= 0;
            wvalid          <= 0;
            cycles          <= 0;
            memory_requests <= 0;
        end else if (!done) begin
            if (!active) begin
                if (high_cacheable !== HighCached || high_executable !== HighCached)
                    $fatal(1, "incorrect high-window CPU physical memory attributes");
                active          <= 1;
                arvalid         <= !write_access;
                awvalid         <= write_access;
                wvalid          <= write_access;
                cycles          <= 0;
                memory_requests <= 0;
            end else begin
                cycles <= cycles + 1;
                if (cycles >= 128) $fatal(1, "timeout at %h write=%0d", addr, write_access);
                if (arvalid && arready) arvalid <= 0;
                if (awvalid && awready) awvalid <= 0;
                if (wvalid && wready) wvalid <= 0;
                if (dram_read || dram_write) begin
                    if (!mapped || dram_write !== write_access || (dram_write ? dram_write_addr : dram_read_addr) !== addr)
                        $fatal(1, "unexpected DDR address/channel for %h", addr);
                    memory_requests <= memory_requests + 1;
                end
                if (write_access ? bvalid : rvalid) begin
                    if ((write_access ? bresp : rresp) !== (mapped ? 2'b00 : 2'b11) ||
                        memory_requests != int'(mapped) || (!write_access && mapped && rdata !== 64'h5a))
                        $fatal(1, "incorrect AXI result for %h write=%0d", addr, write_access);
                    active <= 0;
                    if (index + 1 == Cases) begin
                        index <= 0;
                        if (write_access) begin
                            done <= 1;
                            $display(
                                "PASS CPU PA%0d read/write routing, AXI responses, high cached=%0d",
                                Width, HighCached);
                        end
                        write_access <= 1;
                    end else index <= index + 1;
                end
            end
        end
    end
endmodule

`ifdef ESP_XSIM_TB
module cpu_decode_xsim #(
    parameter int Width = 48,
    parameter bit HighCached = 0
);
    bit clk, rstn;
    logic done;
    always #5 clk = !clk;
    cpu_decode_test #(
        .Width(Width),
        .HighCached(HighCached)
    ) test_driver (
        .*
    );
    initial begin
        repeat (5) @(negedge clk);
        rstn = 1;
        wait (done);
        $finish;
    end
    initial #50000 $fatal(1, "test timed out");
endmodule
`endif
