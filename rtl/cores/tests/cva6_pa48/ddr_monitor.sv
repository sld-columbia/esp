// SPDX-License-Identifier: Apache-2.0
// Sample AXI address and data handshakes independently on every RAM clock.
module cva6_pa48_ram_monitor #(
    parameter int AddrWidth = 48,
    parameter int DataWidth = 64
) (
    input logic clk,
    input logic arvalid,
    input logic arready,
    input logic [AddrWidth-1:0] araddr,
    input logic [7:0] arlen,
    input logic [2:0] arsize,
    input logic rvalid,
    input logic rready,
    input logic [DataWidth-1:0] rdata,
    input logic [1:0] rresp,
    input logic rlast,
    input logic awvalid,
    input logic awready,
    input logic [AddrWidth-1:0] awaddr,
    input logic [7:0] awlen,
    input logic [2:0] awsize,
    input logic wvalid,
    input logic wready,
    input logic [DataWidth-1:0] wdata,
    input logic [DataWidth/8-1:0] wstrb,
    input logic wlast,
    input logic bvalid,
    input logic bready,
    input logic [1:0] bresp
);
    always @(posedge clk) begin
        if (arvalid && arready) $display("CVA6_PA48_AR %h %h %h", araddr, arlen, arsize);
        if (rvalid && rready) $display("CVA6_PA48_R %h %h %b", rdata, rresp, rlast);
        if (awvalid && awready) $display("CVA6_PA48_AW %h %h %h", awaddr, awlen, awsize);
        if (wvalid && wready) $display("CVA6_PA48_W %h %h %b", wdata, wstrb, wlast);
        if (bvalid && bready) $display("CVA6_PA48_B %h", bresp);
    end
endmodule

module cva6_pa48_observer;
    bind axi_ram_sim_model cva6_pa48_ram_monitor #(
        .AddrWidth(ADDR_WIDTH),
        .DataWidth(DATA_WIDTH)
    ) monitor (
        .clk(clk),
        .arvalid(s_axi_arvalid),
        .arready(s_axi_arready),
        .araddr(s_axi_araddr),
        .arlen(s_axi_arlen),
        .arsize(s_axi_arsize),
        .rvalid(s_axi_rvalid),
        .rready(s_axi_rready),
        .rdata(s_axi_rdata),
        .rresp(s_axi_rresp),
        .rlast(s_axi_rlast),
        .awvalid(s_axi_awvalid),
        .awready(s_axi_awready),
        .awaddr(s_axi_awaddr),
        .awlen(s_axi_awlen),
        .awsize(s_axi_awsize),
        .wvalid(s_axi_wvalid),
        .wready(s_axi_wready),
        .wdata(s_axi_wdata),
        .wstrb(s_axi_wstrb),
        .wlast(s_axi_wlast),
        .bvalid(s_axi_bvalid),
        .bready(s_axi_bready),
        .bresp(s_axi_bresp)
    );
endmodule
