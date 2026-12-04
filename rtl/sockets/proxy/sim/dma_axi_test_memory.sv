// Copyright (c) 2011-2026 Columbia University, System Level Design Group
// SPDX-License-Identifier: Apache-2.0

// Memory endpoint for esp_acc_dma_tb. Two bounded FIFOs connect the native
// socket to the production memory-tile proxy. The AXI slave stores actual
// write data and supplies the page table used by the scatter-gather test.
module dma_axi_test_memory
    import esp_global_sv::*;
    import noc2aximst_pkg::*;
#(parameter int multi_ot = 1, parameter int accept_two_reads = 0) (
    input  logic clk, rst, req_push, rsp_pop, delay_b,
    input  logic [DMA_NOC_FLIT_SIZE-1:0] req_data,
    output logic req_full, rsp_empty,
    output logic [DMA_NOC_FLIT_SIZE-1:0] rsp_data,
    output logic write_beat, two_reads, two_writes, writes_drained
);
    localparam int DEPTH = 8;
    logic [DMA_NOC_FLIT_SIZE-1:0] requests[DEPTH], replies[DEPTH];
    int unsigned req_wr, req_rd, rsp_wr, rsp_rd;
    logic req_pop, rsp_push;
    logic [DMA_NOC_FLIT_SIZE-1:0] reply;
    assign req_full = req_wr - req_rd == DEPTH;
    assign rsp_empty = rsp_wr == rsp_rd;
    assign rsp_data = replies[rsp_rd % DEPTH];

    always @(posedge clk) begin
        if (!rst) begin
            req_rd <= 0;
            req_wr <= 0;
            rsp_rd <= 0;
            rsp_wr <= 0;
        end else begin
            if (req_push) begin
                assert (!req_full) else $fatal(1, "request FIFO overflow");
                requests[req_wr % DEPTH] <= req_data;
                req_wr <= req_wr + 1;
            end
            if (req_pop) begin
                assert (req_wr != req_rd) else $fatal(1, "request FIFO underflow");
                req_rd <= req_rd + 1;
            end
            if (rsp_push) begin
                assert (rsp_wr - rsp_rd < DEPTH) else $fatal(1, "reply FIFO overflow");
                replies[rsp_wr % DEPTH] <= reply;
                rsp_wr <= rsp_wr + 1;
            end
            if (rsp_pop) begin
                assert (!rsp_empty) else $fatal(1, "reply FIFO underflow");
                rsp_rd <= rsp_rd + 1;
            end
        end
    end

    logic [31:0] ar_addr, aw_addr, read_addr, write_addr;
    logic [7:0] ar_len, aw_len;
    logic [1:0] ar_id, r_id, aw_id, b_id;
    logic ar_valid, aw_valid, r_ready, w_valid, w_last, b_ready, b_valid;
    logic [63:0] w_data, r_data;
    logic [7:0] w_strb;
    int unsigned read_left, write_left, latency;
    // Optional two-entry AXI target. Accepted ARs age independently and R
    // bursts drain in order. Both slots contain real, uncompleted AXI bursts.
    logic pending;
    logic [31:0] pending_addr;
    logic [7:0] pending_len;
    logic [1:0] pending_id;
    int unsigned pending_latency;
    wire ar_ready = !pending && (read_left == 0 || accept_two_reads != 0);
    assign two_reads = pending && read_left != 0;
    // During the write benchmark, allow two posted AWs and delay each B.
    // AW IDs and response release cycles are kept in issue order, independently
    // of WLAST. Other tests use the original one-burst, immediate-B target.
    int unsigned cycle, aw_count, wlast_count, b_count;
    int unsigned release_cycle[2];
    logic [1:0] response_id[2];
    wire aw_ready = write_left == 0 && aw_count - b_count < (delay_b ? 2 : 1);
    assign b_valid = b_count != wlast_count && cycle >= release_cycle[b_count % 2];
    assign b_id = response_id[b_count % 2];
    assign two_writes = aw_count - b_count == 2;
    assign writes_drained = aw_count == b_count;
    wire r_valid = read_left != 0 && latency == 0;
    wire w_ready = write_left != 0;
    assign write_beat = w_valid && w_ready;

    noc2aximst #(.dma_multi_ot(multi_ot), .this_coh_flit_size(COH_NOC_WIDTH + 2)) proxy (
        .ACLK(clk), .ARESETn(rst), .local_x('0), .local_y('0),
        .coherence_req_empty(1'b1), .coherence_req_data_out('0), .coherence_rsp_snd_full(1'b0),
        .dma_rcv_empty(req_wr == req_rd), .dma_rcv_data_out(requests[req_rd % DEPTH]),
        .dma_rcv_rdreq(req_pop), .dma_snd_full(rsp_wr - rsp_rd == DEPTH),
        .dma_snd_wrreq(rsp_push), .dma_snd_data_in(reply),
        .AR_VALID(ar_valid), .AR_READY(ar_ready), .AR_ADDR(ar_addr), .AR_LEN(ar_len), .AR_ID(ar_id),
        .R_VALID(r_valid), .R_READY(r_ready), .R_DATA(r_data), .R_LAST(read_left == 1), .R_ID(r_id), .R_RESP('0),
        .AW_VALID(aw_valid), .AW_READY(aw_ready), .AW_ADDR(aw_addr), .AW_LEN(aw_len), .AW_ID(aw_id),
        .W_VALID(w_valid), .W_READY(w_ready), .W_DATA(w_data), .W_STRB(w_strb), .W_LAST(w_last),
        .B_VALID(b_valid), .B_READY(b_ready), .B_ID(b_id), .B_RESP('0)
    );

    logic [63:0] memory[bit [31:0]];
    function automatic logic [63:0] load_word(input logic [31:0] addr);
        int unsigned chunk;
        if (addr >= 32'h10000000 && addr < 32'h10000040) begin
            chunk = (addr - 32'h10000000) / 8;
            return (chunk[0] ? 64'h80000000 : 64'h40000000) + (chunk << 20);
        end
        if (memory.exists(addr)) return memory[addr];
        return {addr, ~addr};
    endfunction
    assign r_data = load_word(read_addr);

    always @(posedge clk) begin
        if (!rst) begin
            read_left <= 0;
            pending <= 0;
            pending_latency <= 0;
            write_left <= 0;
            latency <= 0;
            cycle <= 0;
            aw_count <= 0;
            wlast_count <= 0;
            b_count <= 0;
            memory.delete();
        end else begin
            if (pending_latency != 0) pending_latency <= pending_latency - 1;
            if (read_left == 0 && pending) begin
                read_addr <= pending_addr;
                read_left <= int'(pending_len) + 1;
                r_id <= pending_id;
                latency <= pending_latency;
                pending <= 0;
            end else if (latency != 0) begin
                latency <= latency - 1;
            end else if (r_valid && r_ready) begin
                read_addr <= read_addr + 8;
                read_left <= read_left - 1;
            end
            if (ar_valid && ar_ready) begin
                if (read_left == 0) begin
                    read_addr <= ar_addr;
                    read_left <= int'(ar_len) + 1;
                    r_id <= ar_id;
                    latency <= 12;
                end else begin
                    pending <= 1;
                    pending_addr <= ar_addr;
                    pending_len <= ar_len;
                    pending_id <= ar_id;
                    pending_latency <= 12;
                end
            end
            cycle <= cycle + 1;
            if (b_ready && b_valid) b_count <= b_count + 1;
            if (aw_valid && aw_ready) begin
                write_addr <= aw_addr;
                write_left <= int'(aw_len) + 1;
                response_id[aw_count % 2] <= aw_id;
                aw_count <= aw_count + 1;
            end else if (write_beat) begin
                assert (w_strb == '1 && w_last == (write_left == 1))
                    else $fatal(1, "invalid write strobes or AXI burst boundary");
                memory[write_addr] = w_data;
                write_addr <= write_addr + 8;
                write_left <= write_left - 1;
                if (w_last) begin
                    release_cycle[wlast_count % 2] <= cycle + (delay_b ? 48 : 0);
                    wlast_count <= wlast_count + 1;
                end
            end
        end
    end
endmodule
