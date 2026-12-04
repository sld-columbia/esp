// SPDX-License-Identifier: Apache-2.0
// The test master replaces only the processor pipeline. The production address
// decoder, interconnect and DRAM atomic adapter stay in the path.
module cpu_decode_tb #(
    parameter int Width = 48,
    parameter bit HighCached = 1
) (
    input logic clk,
    rstn,
    input logic arvalid,
    awvalid,
    wvalid,
    input logic [63:0] addr,
    output logic arready,
    rvalid,
    awready,
    wready,
    bvalid,
    output logic [1:0] rresp,
    bresp,
    output logic [63:0] rdata,
    dram_read_addr,
    dram_write_addr,
    output logic dram_read,
    dram_write,
    output logic high_cacheable,
    high_executable
);
    ariane_axi::req_t  req;
    ariane_axi::resp_t rsp;
    always_comb begin
        req          = '0;
        req.ar_valid = arvalid;
        req.ar.addr  = addr;
        req.ar.id    = 1;
        req.ar.size  = 3;
        req.ar.burst = 1;
        req.aw_valid = awvalid;
        req.aw.addr  = addr;
        req.aw.id    = 1;
        req.aw.size  = 3;
        req.aw.burst = 1;
        req.w_valid  = wvalid;
        req.w.last   = 1;
        req.w.strb   = '1;
        req.w.data   = 64'hbadcafe;
        req.r_ready  = 1;
        req.b_ready  = 1;
    end
    assign arready = rsp.ar_ready, rvalid = rsp.r_valid, rresp  = rsp.r.resp,  rdata = rsp.r.data;
    assign awready = rsp.aw_ready, wready = rsp.w_ready, bvalid = rsp.b_valid, bresp = rsp.b.resp;

    logic [4:0] arid, awid, rid, bid;
    logic [Width-1:0] dram_araddr, dram_awaddr;
    logic dram_rvalid, dram_rready, dram_bvalid, dram_bready, dram_wvalid, got_aw, got_w;
    assign dram_read_addr = dram_araddr, dram_write_addr = dram_awaddr;
    always_ff @(posedge clk) begin
        if (!rstn) begin
            dram_rvalid <= 0;
            dram_bvalid <= 0;
            got_aw      <= 0;
            got_w       <= 0;
            bid         <= '0;
            rid         <= '0;
        end else begin
            if (dram_rvalid && dram_rready) dram_rvalid <= 0;
            if (dram_read) begin
                dram_rvalid <= 1;
                rid         <= arid;
            end
            if (dram_bvalid && dram_bready) dram_bvalid <= 0;
            if (dram_write) begin
                got_aw <= 1;
                bid    <= awid;
            end
            if (dram_wvalid) got_w <= 1;
            if (got_aw && got_w) begin
                dram_bvalid <= 1;
                got_aw      <= 0;
                got_w       <= 0;
            end
        end
    end

`ifdef ESP_CVA6
    assign rsp = dut.axi_cva6_resp;
    assign high_cacheable = config_pkg::is_inside_cacheable_regions(dut.Cva6Cfg, 64'h8000_80000000);
    assign high_executable = config_pkg::is_inside_execute_regions(dut.Cva6Cfg, 64'h8000_80000000);
    `define ESP_DECODE_TEST_CORE cva6_wrap
`else
    assign rsp = dut.axi_ariane_resp;
    assign high_cacheable = ariane_pkg::is_inside_cacheable_regions(
        dut.ArianeSocCfg, 64'h8000_80000000
    );
    assign high_executable = ariane_pkg::is_inside_execute_regions(
        dut.ArianeSocCfg, 64'h8000_80000000
    );
    `define ESP_DECODE_TEST_CORE ariane_wrap
`endif
    `ESP_DECODE_TEST_CORE #(
        .AXI_ADDR_WIDTH(Width),
        .AXI_ID_WIDTH(4),
        .AXI_ID_WIDTH_SLV(5),
        .AXI_DATA_WIDTH(64),
        .SLMDDRLength(64'd0),
        .DRAMBase(64'h80000000),
        .DRAMLength(Width == 48 ? 64'h40000000 : 64'h80000000),
        .DRAMCachedLength(64'h40000000),
        .DRAMHighBase(64'h8000_80000000),
        .DRAMHighLength(Width == 48 ? 64'h40000000 : 64'd0),
        .DRAMHighCachedLength(Width == 48 && HighCached ? 64'h40000000 : 64'd0)
    ) dut (
        .clk(clk),
        .rstn(rstn),
        .HART_ID(64'd0),
        .irq('0),
        .ipi(1'b0),
        .timer_irq(1'b0),
        .flush_l1(1'b0),
        .dram_ar_valid(dram_read),
        .dram_ar_addr(dram_araddr),
        .dram_ar_id(arid),
        .dram_ar_ready(1'b1),
        .dram_r_valid(dram_rvalid),
        .dram_r_id(rid),
        .dram_r_data(64'h5a),
        .dram_r_resp(2'b0),
        .dram_r_last(1'b1),
        .dram_r_ready(dram_rready),
        .dram_r_user('0),
        .dram_aw_valid(dram_write),
        .dram_aw_addr(dram_awaddr),
        .dram_aw_id(awid),
        .dram_aw_ready(1'b1),
        .dram_w_valid(dram_wvalid),
        .dram_w_ready(1'b1),
        .dram_b_valid(dram_bvalid),
        .dram_b_ready(dram_bready),
        .dram_b_resp(2'b0),
        .dram_b_id(bid),
        .rom_b_valid(1'b0),
        .rom_r_valid(1'b0),
        .clint_b_valid(1'b0),
        .clint_r_valid(1'b0),
        .slm_b_valid(1'b0),
        .slm_r_valid(1'b0),
        .slmddr_b_valid(1'b0),
        .slmddr_r_valid(1'b0),
        .pready(1'b0),
        .pslverr(1'b0)
    );
    `undef ESP_DECODE_TEST_CORE
endmodule
