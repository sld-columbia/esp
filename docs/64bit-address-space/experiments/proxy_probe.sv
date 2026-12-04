// Integration probe for the VCU118 RV64 memory proxy across physical address widths.
// Drives a single legal read to the last aligned word of the PA namespace.
`timescale 1ns / 1ps
module proxy_probe #(
    parameter MULTI   = 0,
    parameter AXITRAN = 0
);
    import esp_global_sv::*;
    import noc2aximst_pkg::*;
    logic clk = 0, rst = 0, empty = 1, ready = 0, rvalid = 0;
    always #5 clk = !clk;
    logic [DMA_NOC_FLIT_SIZE-1:0] rx = '0, tx;
    logic pop, push, arvalid, rready;
    localparam logic [GLOB_PHYS_ADDR_BITS-1:0] LAST_WORD = {GLOB_PHYS_ADDR_BITS{1'b1}} - 7;
    localparam logic [63:0] FLIT_ADDR = 64'(LAST_WORD);
    logic [GLOB_PHYS_ADDR_BITS-1:0] araddr;
    logic [7:0] arlen;
    logic [2:0] arsize;
    logic [1:0] arid, rid = 0;
    int headers = 0, tails = 0, requests = 0;
    logic [GLOB_PHYS_ADDR_BITS-1:0] accepted_address;
    int cycle = 0, address_cycle, header_cycle, tail_cycle, flits = 0;
    localparam logic [63:0] DATA = 64'h1234_5678_cafe_b0ba;
    localparam logic [63:0] SWAPPED = 64'hbab0_feca_7856_3412;
    noc2aximst #(
        .this_coh_flit_size(66),
        .dma_multi_ot(MULTI),
        .little_end(1),
        .axitran(AXITRAN)
    ) dut (
        .ARESETn(rst),
        .ACLK(clk),
        .local_y('0),
        .local_x('0),
        .coherence_req_empty(1'b1),
        .coherence_req_data_out('0),
        .coherence_rsp_snd_full(1'b0),
        .dma_rcv_empty(empty),
        .dma_rcv_data_out(rx),
        .dma_rcv_rdreq(pop),
        .dma_snd_full(1'b0),
        .dma_snd_data_in(tx),
        .dma_snd_wrreq(push),
        .AR_READY(ready),
        .AR_VALID(arvalid),
        .AR_ADDR(araddr),
        .AR_LEN(arlen),
        .AR_SIZE(arsize),
        .AR_ID(arid),
        .R_ID(rid),
        .R_VALID(rvalid),
        .R_LAST(1'b1),
        .R_DATA(DATA),
        .R_READY(rready),
        .R_RESP('0),
        .AW_READY(1'b1),
        .W_READY(1'b1),
        .B_VALID(1'b0),
        .B_ID('0),
        .B_RESP('0)
    );
    always @(posedge clk)
        if (rst) begin
            cycle++;
            if (pop && !empty) begin
                if (flits == 0) header_cycle = cycle;
                flits++;
            end
            if (arvalid && ready) begin
                accepted_address = araddr;
                address_cycle    = cycle;
                if ({araddr, arlen, arsize} !== {LAST_WORD, 8'd0, 3'd3}) $fatal(1, "unexpected AR");
                requests++;
            end
            if (push) begin
                case (tx[65:64])
                    PREAMBLE_HEADER: begin
                        if (tx[DMA_TRAN_ID_MSB:DMA_TRAN_ID_LSB] !== 4'ha)
                            $fatal(1, "wrong return ID");
                        headers++;
                    end
                    PREAMBLE_TAIL: begin
                        if (tx[63:0] !== SWAPPED || headers != 1)
                            $fatal(1, "wrong return data or order");
                        tail_cycle = cycle;
                        tails++;
                    end
                    default: $fatal(1, "unexpected preamble");
                endcase
            end
        end
    task automatic send(input logic [65:0] flit);
        rx    = flit;
        empty = 0;
        do @(posedge clk); while (!pop);
        @(negedge clk);
        empty = 1;
    endtask
    logic [65:0] header;
    initial begin
        if (ARCH_BITS != 64 || GLOB_PHYS_ADDR_BITS < 32 || GLOB_PHYS_ADDR_BITS > 64 || DMA_NOC_WIDTH != 64 || DMA_TRAN_ID_WIDTH != 4)
            $fatal;
        repeat (3) @(negedge clk);
        rst                                        = 1;
        header                                     = '0;
        header[65:64]                              = PREAMBLE_HEADER;
        header[DMA_NOC_WIDTH-4*GLOB_YX_WIDTH-1-:5] = DMA_TO_DEV;
        header[DMA_TRAN_ID_MSB:DMA_TRAN_ID_LSB]    = 4'ha;
        send(header);
        send({PREAMBLE_BODY, FLIT_ADDR});
        send({PREAMBLE_TAIL, 64'd1});
        wait (arvalid);
        repeat (2) @(negedge clk);
        rid   = arid;
        ready = 1;
        @(negedge clk);
        ready  = 0;
        rvalid = 1;
        do @(posedge clk); while (!rready);
        @(negedge clk);
        rvalid = 0;
        repeat (3) @(negedge clk);
        if (requests != 1 || headers != 1 || tails != 1)
            $fatal(1, "counts AR=%d H=%d T=%d", requests, headers, tails);
        if (flits != 3) $fatal(1, "expected three accepted request flits, got %0d", flits);
        $display("PASS proxy PA%0d addr=%0h len=1 data=asymmetric ID=a multi=%0d",
                 GLOB_PHYS_ADDR_BITS, accepted_address, MULTI);
        $display("LATENCY request_flits=%0d header_to_ar=%0d header_to_response_tail=%0d", flits,
                 address_cycle - header_cycle, tail_cycle - header_cycle);
        $finish;
    end
    initial #2000 $fatal(1, "timeout");
endmodule
