// SPDX-License-Identifier: Apache-2.0
module route_probe_endpoint (
    input logic clk,
    rst,
    push,
    input logic [65:0] tx,
    input logic pop_rsp,
    output logic [65:0] rx,
    output logic empty_rsp,
    output logic [7:0] accepted
);
    logic [65:0] fifo[128], replies[128], rsp;
    int wr_rsp, rd_rsp, ticks;
    logic push_rsp;
    logic [63:0] rdata;
    assign rx        = replies[rd_rsp];
    assign empty_rsp = wr_rsp == rd_rsp;
    int wr, rd, reads, owed;
    assign accepted = 8'(reads);
    logic pop, arvalid, rready;
    logic [47:0] addr;
    logic [ 7:0] len;
    logic [ 2:0] size;
    logic [1:0] id, rid;
    noc2aximst #(
        .this_coh_flit_size(66),
        .axitran(1),
        .little_end(1),
        .dma_multi_ot(0)
    ) home (
        .ACLK(clk),
        .ARESETn(rst),
        .local_y('0),
        .local_x('0),
        .coherence_req_empty(1'b1),
        .coherence_req_data_out('0),
        .coherence_rsp_snd_full(1'b0),
        .dma_rcv_empty(wr == rd),
        .dma_rcv_data_out(fifo[rd]),
        .dma_rcv_rdreq(pop),
        .dma_snd_full(ticks % 7 == 2),
        .dma_snd_wrreq(push_rsp),
        .dma_snd_data_in(rsp),
        .AR_READY(ticks % 5 != 2),
        .AR_VALID(arvalid),
        .AR_ADDR(addr),
        .AR_LEN(len),
        .AR_SIZE(size),
        .AR_ID(id),
        .R_VALID(owed != 0),
        .R_DATA(rdata),
        .R_LAST(owed == 1),
        .R_RESP('0),
        .R_ID(rid),
        .R_READY(rready),
        .AW_READY(1'b1),
        .W_READY(1'b1),
        .B_VALID(1'b0),
        .B_ID('0),
        .B_RESP('0)
    );
    always @(posedge clk)
        if (rst) begin
            ticks <= ticks + 1;
            if (push_rsp) begin
                replies[wr_rsp] <= rsp;
                wr_rsp          <= wr_rsp + 1;
            end
            if (pop_rsp && !empty_rsp) rd_rsp <= rd_rsp + 1;
            if (push) begin
                if (wr >= 128) $fatal(1, "too many outgoing request flits");
                fifo[wr] <= tx;
                wr       <= wr + 1;
                $display("TP DMA NoC request flit %0d = %h", wr, tx);
            end
            if (pop && wr != rd) rd <= rd + 1;
            if (arvalid && ticks % 5 != 2) begin
                $display("Memory AXI accepted AR addr=%h len=%0d size=%0d", addr, len, size);
                if ({addr,len,size} !== {48'h0000bffffff8,8'd0,3'd3} &&
          {addr,len,size} !== {48'h8000bffffff8,8'd0,3'd3})
                    $fatal(
                        1, "retargeted narrow third-party read issued outside selected DDR region"
                    );
                reads <= reads + 1;
                // MIG-side words differ in every byte. The real little_end=1
                // endpoint reverses these bytes before transmitting the NoC word.
                rdata <= addr[47] ? 64'hf1e2d3c4b5a69788 : 64'h0918273645546372;
                rid   <= id;
                owed  <= int'(len) + 1;
            end else if (owed != 0 && rready) owed <= owed - 1;
        end
endmodule
