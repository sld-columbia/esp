// SPDX-License-Identifier: Apache-2.0
// Real memory-tile packet decoder connected to sparse AXI backing. Seed the PT
// and data through the CPU-side packet interface so byte ordering on writes,
// descriptor fetches and subsequent DMA reads is exercised independently.
`timescale 1ns / 1ps
module sg_proxy_memory (
    input wire clk,
    rst,
    input wire request_push,
    input wire [65:0] request_data,
    output wire request_full,
    input wire response_pop,
    output wire [65:0] response_data,
    output wire response_empty,
    output logic seed_done,
    input wire check_backing,
    input wire drain_probe,
    release_w,
    release_b,
    fail_b,
    output logic write_accepted,
    b_accepted
);
    import esp_global_sv::*;
    import noc2aximst_pkg::*;
    typedef logic [63:0] word_t;
    typedef logic [65:0] flit_t;
    localparam int MSG_MSB = 63 - 4 * GLOB_YX_WIDTH;
    localparam int RESERVED_LSB = MSG_MSB - 5 - 7;
    localparam word_t LO_PT = 64'h8001_0000;
    localparam word_t LO_DATA = 64'h8002_0000;
    localparam word_t HI_PT = (64'h1 << 47) | LO_PT;
    localparam word_t HI_DATA = (64'h1 << 47) | LO_DATA;
    localparam word_t LO_VALUE = 64'h18ad_72ce_49a0_7613;
    localparam word_t HI_VALUE = 64'hd3b6_8128_ae09_7371;
    localparam word_t WR_VALUE = 64'h9a3b_1738_5a01_deed;
    flit_t req_fifo[8], rsp_fifo[8], response_in, cpu_flit;
    int req_in = 0, req_out = 0, rsp_in = 0, rsp_out = 0;
    wire req_pop, rsp_push;
    assign request_full = req_in - req_out == 8;
    wire rsp_full = rsp_in - rsp_out == 8;
    assign response_empty = rsp_in == rsp_out;
    assign response_data  = rsp_fifo[rsp_out%8];
    always @(posedge clk)
        if (rst) begin
            if (request_push) begin
                if (request_full) $fatal(1, "request FIFO overflow");
                req_fifo[req_in%8] <= request_data;
                req_in             <= req_in + 1;
            end
            if (req_pop) begin
                if (req_out == req_in) $fatal(1, "request FIFO underflow");
                req_out <= req_out + 1;
            end
            if (rsp_push) begin
                if (rsp_full) $fatal(1, "response FIFO overflow");
                rsp_fifo[rsp_in%8] <= response_in;
                rsp_in             <= rsp_in + 1;
            end
            if (response_pop) begin
                if (response_empty) $fatal(1, "response FIFO underflow");
                rsp_out <= rsp_out + 1;
            end
        end

    bit cpu_empty = 1, arready, awready, wready, bvalid, rvalid;
    logic cpu_pop, awvalid, arvalid, wvalid, bready, rready, wlast;
    logic [GLOB_PHYS_ADDR_BITS-1:0] araddr, awaddr;
    logic [7:0] arlen, awlen, strobe;
    logic [2:0] arsize, awsize;
    logic [1:0] arburst, awburst;
    logic [1:0] aid, rid;
    word_t wdata, rdata;
    noc2aximst #(
        .little_end(1),
        .this_coh_flit_size(66),
        .axitran(1)
    ) proxy (
        .ACLK(clk),
        .ARESETn(rst),
        .local_y(4'd1),
        .local_x('0),
        .coherence_req_empty(cpu_empty),
        .coherence_req_data_out(cpu_flit),
        .coherence_req_rdreq(cpu_pop),
        .coherence_rsp_snd_full(1'b0),
        .dma_rcv_data_out(req_fifo[req_out%8]),
        .dma_rcv_empty(req_in == req_out),
        .dma_rcv_rdreq(req_pop),
        .dma_snd_full(rsp_full),
        .dma_snd_wrreq(rsp_push),
        .dma_snd_data_in(response_in),
        .AR_VALID(arvalid),
        .AR_READY(arready),
        .AR_ADDR(araddr),
        .AR_ID(aid),
        .AR_LEN(arlen),
        .AR_SIZE(arsize),
        .AR_BURST(arburst),
        .R_VALID(rvalid),
        .R_READY(rready),
        .R_ID(rid),
        .R_DATA(rdata),
        .R_LAST(1'b1),
        .R_RESP('0),
        .AW_VALID(awvalid),
        .AW_READY(awready),
        .AW_ADDR(awaddr),
        .AW_LEN(awlen),
        .AW_SIZE(awsize),
        .AW_BURST(awburst),
        .W_VALID(wvalid),
        .W_READY(wready),
        .W_DATA(wdata),
        .W_STRB(strobe),
        .W_LAST(wlast),
        .B_VALID(bvalid),
        .B_READY(bready),
        .B_RESP(fail_b && write_accepted ? 2'b10 : 2'b00),
        .B_ID('0)
    );

    word_t memory[5];
    bit delayed_b;
    function automatic word_t swap_bytes(input word_t data);
        return {<<8{data}};
    endfunction
    function automatic int slot(input word_t address);
        case (address)
            LO_PT: return 0;
            LO_DATA: return 1;
            64'hc0020ff8: return 4;  // last word of the high chunk
            64'hc0010000: return 2;  // upper 1-GiB backing, PT
            64'hc0020000: return 3;  // upper 1-GiB backing, data
            default: $fatal(1, "unmapped AXI address %h", address);
        endcase
    endfunction
    wire [GLOB_PHYS_ADDR_BITS-1:0] local_araddr, local_awaddr;
    // This fixture checks single-beat DDR address mapping on memory tile zero.
    // The controller adapter and proxy have separate multi-beat burst regressions.
    sg_controller_address read_map (
        .address(araddr),
        .len(arlen),
        .size(arsize),
        .burst(arburst),
        .local_address(local_araddr)
    );
    sg_controller_address write_map (
        .address(awaddr),
        .len(awlen),
        .size(awsize),
        .burst(awburst),
        .local_address(local_awaddr)
    );
    int aw_count = 0, w_count = 0, r_count = 0, write_slot;
    always @(posedge clk)
        if (rst) begin
            arready <= arvalid && !arready && !rvalid;
            awready <= awvalid && !awready;
            wready  <= wvalid && !wready && (!drain_probe || w_count < 4 || release_w);
            if (bvalid && bready) begin
                bvalid <= 0;
                if (write_accepted) begin
                    if (b_accepted) $fatal(1, "duplicate job write response");
                    b_accepted <= 1;
                    $display("AXI job write response accepted: BRESP=%b", proxy.B_RESP);
                end
            end
            if (awvalid && awready) begin
                if (aw_count != w_count || awlen != 0 || awsize != 3) $fatal(1, "invalid AW");
                write_slot <= slot(64'(local_awaddr));
                aw_count   <= aw_count + 1;
            end
            if (wvalid && wready) begin
                if (w_count >= aw_count || !wlast || strobe !== 8'hff) $fatal(1, "invalid W");
                memory[write_slot] <= wdata;
                if (drain_probe && w_count == 4) begin
                    delayed_b      <= 1;
                    write_accepted <= 1;
                end else bvalid <= 1;
                w_count <= w_count + 1;
            end
            if (delayed_b && release_b) begin
                delayed_b <= 0;
                bvalid    <= 1;
            end
            if (arvalid && arready) begin
                if (arlen != 0 || arsize != 3 || rvalid) $fatal(1, "invalid AR");
                rdata  <= memory[slot(64'(local_araddr))];
                rid    <= aid;
                rvalid <= 1;
            end
            if (rvalid && rready) begin
                rvalid  <= 0;
                r_count <= r_count + 1;
            end
            if (check_backing && drain_probe) begin
                if (w_count != 5 || r_count != 1 || delayed_b || !b_accepted ||
          (memory[3] !== swap_bytes(
                        WR_VALUE
                    ) && memory[4] !== swap_bytes(
                        WR_VALUE
                    )))
                    $fatal(1, "delayed AXI write did not reach backing");
                $display("PASS sparse backing: delayed job write reached memory, W and B released");
            end else if (check_backing) begin
                if (w_count != 5 || r_count != 6 || memory[0] !== swap_bytes(
                        LO_DATA
                    ) || memory[2] !== swap_bytes(
                        HI_DATA
                    ) || memory[1] !== swap_bytes(
                        LO_VALUE
                    ) || memory[3] !== swap_bytes(
                        WR_VALUE
                    ))
                    $fatal(
                        1,
                        "independent AXI sparse backing check failed, writes=%d reads=%d",
                        w_count,
                        r_count
                    );
                $display(
                    "PASS sparse backing: distinct low/high descriptors and buffers, five writes and six reads");
            end
        end

    task automatic send_cpu(input flit_t f);
        cpu_flit  = f;
        cpu_empty = 0;
        do @(posedge clk); while (!cpu_pop);
        @(negedge clk);
        cpu_empty = 1;
    endtask
    task automatic seed(input word_t address, input word_t data);
        flit_t header = '0;
        header[65:64]          = PREAMBLE_HEADER;
        header[MSG_MSB-:5]     = REQ_GETM_W;
        header[RESERVED_LSB+3] = 1;
        send_cpu(header);
        send_cpu({PREAMBLE_BODY, address});
        send_cpu({PREAMBLE_TAIL, data});
    endtask
    initial begin
        seed_done      = 0;
        write_accepted = 0;
        b_accepted     = 0;
        wait (rst);
        @(negedge clk);
        seed(LO_PT, LO_DATA);
        seed(HI_PT, HI_DATA);
        seed(LO_DATA, LO_VALUE);
        seed(HI_DATA, HI_VALUE);
        wait (w_count == 4);
        @(negedge clk);
        seed_done = 1;
    end
endmodule
