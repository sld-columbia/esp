// SPDX-License-Identifier: Apache-2.0
// VCU118 RV64 memory-side proxy. The testbench drives NoC requests directly.
`timescale 1ns / 1ps
module proxy_address_tb #(
    parameter WIDTH = 32,
    parameter MULTI = 0,
    parameter DMA_BOUNDARY = 0
);
    import esp_global_sv::*;
    import noc2aximst_pkg::*;
    localparam MSG_MSB = 63 - 4 * GLOB_YX_WIDTH;
    localparam RESERVED_LSB = MSG_MSB - 5 - 7;
    localparam SLOTS = 7;
    typedef logic [63:0] word_t;
    typedef logic [65:0] flit_t;

    // Six disjoint sparse windows and the final aligned word. Slots 0, 1 and 2
    // differ only above bit 31 at PA48. Slots 3 and 4 straddle a 4 KiB boundary.
    function automatic word_t address(input int slot);
        case (slot)
            0: return 64'h0000_0000_8000_1010;
            1: return WIDTH == 48 ? 64'h0000_8000_8000_1010 : 64'h0000_0000_8010_1010;
            2: return WIDTH == 48 ? 64'h0000_0001_8000_1010 : 64'h0000_0000_8020_1010;
            3: return WIDTH == 48 ? 64'h0000_0000_ffff_fff8 : 64'h0000_0000_8000_0ff8;
            4: return WIDTH == 48 ? 64'h0000_0001_0000_0000 : 64'h0000_0000_8000_1000;
            5: return WIDTH == 48 ? 64'h0000_aaaa_1357_2468 : 64'h0000_0000_1357_2468;
            6: return WIDTH == 48 ? 64'h0000_ffff_ffff_fff8 : 64'h0000_0000_ffff_fff8;
            default: $fatal(1, "illegal RAM slot %0d", slot);
        endcase
    endfunction

    // Decode actual AXI addresses, independently of the driver's expected slot.
    function automatic int decode(input word_t actual);
        for (int slot = 0; slot < SLOTS; slot++) if (actual === address(slot)) return slot;
        $fatal(1, "unmapped AXI address %h", actual);
        return -1;
    endfunction

    function automatic word_t sentinel(input int slot);
        return 64'h0123_4567_89ab_cdef ^ (64'h1e37_5a41_769c_83b5 * (slot + 1));
    endfunction

    function automatic word_t swapped(input word_t data);
        return {<<8{data}};
    endfunction

    function automatic flit_t header(input logic [4:0] msg, input logic [3:0] id);
        flit_t bits = '0;
        bits[65:64] = PREAMBLE_HEADER;
        bits[MSG_MSB-:5] = msg;
        bits[RESERVED_LSB+3] = 1;  // AXI size MSB for doubleword coherence-port accesses
        bits[DMA_TRAN_ID_MSB:DMA_TRAN_ID_LSB] = id;
        return bits;
    endfunction

    bit clk, rst, hold_ar, permit_r = 1;
    always #5 clk = !clk;
    logic [1:0] empty = '1, pop, push, full = '0;
    flit_t rx[2], tx[2];  // port 0 = DMA, port 1 = coherence network
    logic [GLOB_PHYS_ADDR_BITS-1:0] araddr, awaddr;
    logic [1:0] arid, rid, arburst, awburst, awid;
    logic [7:0] arlen, awlen, strb;
    logic [2:0] arsize, awsize;
    logic arvalid, awvalid, wvalid, rvalid, bready, rready, wlast;
    bit arready, awready, wready, bvalid;
    word_t wdata, rdata;
    noc2aximst #(
        .this_coh_flit_size(66),
        .axitran(1),
        .little_end(1),
        .dma_multi_ot(MULTI)
    ) dut (
        .ACLK(clk),
        .ARESETn(rst),
        .local_y('0),
        .local_x('0),
        .dma_rcv_empty(empty[0]),
        .dma_rcv_rdreq(pop[0]),
        .dma_rcv_data_out(rx[0]),
        .dma_snd_full(full[0]),
        .dma_snd_wrreq(push[0]),
        .dma_snd_data_in(tx[0]),
        .coherence_req_empty(empty[1]),
        .coherence_req_rdreq(pop[1]),
        .coherence_req_data_out(rx[1]),
        .coherence_rsp_snd_full(full[1]),
        .coherence_rsp_snd_wrreq(push[1]),
        .coherence_rsp_snd_data_in(tx[1]),
        .AR_VALID(arvalid),
        .AR_READY(arready),
        .AR_ADDR(araddr),
        .AR_LEN(arlen),
        .AR_SIZE(arsize),
        .AR_ID(arid),
        .AR_BURST(arburst),
        .R_VALID(rvalid),
        .R_READY(rready),
        .R_DATA(rdata),
        .R_ID(rid),
        .R_RESP('0),
        .R_LAST(1'b1),
        .AW_VALID(awvalid),
        .AW_READY(awready),
        .AW_ADDR(awaddr),
        .AW_LEN(awlen),
        .AW_SIZE(awsize),
        .AW_ID(awid),
        .AW_BURST(awburst),
        .W_VALID(wvalid),
        .W_READY(wready),
        .W_DATA(wdata),
        .W_STRB(strb),
        .W_LAST(wlast),
        .B_VALID(bvalid),
        .B_READY(bready),
        .B_RESP('0),
        .B_ID('0)
    );

    // Sequential log indices are independent for accepted AW, W, B, AR, R and NoC responses.
    int wr_slot[32], rd_slot[32], rd_port[32], accepted_aw[32], accepted_ar[32];
    logic [3:0] rd_id[32];
    bit rd_tail[32];
    logic [1:0] accepted_id[32];
    word_t ram[SLOTS];
    int wr_issued, rd_issued, aw_count, w_count, b_count, ar_count, r_count, responses;
    int ar_stalls, aw_stalls, w_stalls, r_stalls, peak_reads;
    bit packet_open;
    assign bvalid = b_count < w_count;
    assign rvalid = permit_r && r_count < ar_count;
    assign rdata  = rvalid ? ram[accepted_ar[r_count]] : '0;
    assign rid    = rvalid ? accepted_id[r_count] : '0;

    always @(posedge clk)
        if (rst) begin
            // Every accepted AR, AW and W first sees at least one wait state.
            arready <= !hold_ar && arvalid && !arready;
            awready <= awvalid && !awready;
            wready  <= wvalid && !wready;
            if (arvalid && !arready) ar_stalls++;
            if (awvalid && !awready) aw_stalls++;
            if (wvalid && !wready) w_stalls++;
            if (rvalid && !rready) r_stalls++;
            if (ar_count - r_count > peak_reads) peak_reads = ar_count - r_count;

            if (awvalid && awready) begin
                if (int'(awaddr[11:0]) + ((int'(awlen) + 1) << awsize) > 4096)
                    $fatal(
                        1, "AXI AW crosses 4 KiB. addr=%h len=%d size=%d", awaddr, awlen, awsize
                    );
                if (aw_count >= wr_issued || {awaddr, awlen, awsize, awburst, awid} !==
          {GLOB_PHYS_ADDR_BITS'(address(
                        wr_slot[aw_count]
                    )), 8'd0, 3'd3, 2'd1, 2'd0})
                    $fatal(1, "AW[%0d] addr=%h len=%d size=%d", aw_count, awaddr, awlen, awsize);
                accepted_aw[aw_count] <= decode(64'(awaddr));
                aw_count              <= aw_count + 1;
            end
            if (wvalid && wready) begin
                if (w_count >= aw_count || {wdata, strb, wlast} !== {swapped(
                        sentinel(wr_slot[w_count])
                    ), 8'hff, 1'b1})
                    $fatal(1, "W[%0d] data=%h strb=%h last=%b", w_count, wdata, strb, wlast);
                ram[accepted_aw[w_count]] <= wdata;
                w_count                   <= w_count + 1;
            end
            if (bvalid && bready) b_count <= b_count + 1;

            if (arvalid && arready) begin
                if (int'(araddr[11:0]) + ((int'(arlen) + 1) << arsize) > 4096)
                    $fatal(
                        1, "AXI AR crosses 4 KiB. addr=%h len=%d size=%d", araddr, arlen, arsize
                    );
                if (ar_count >= rd_issued || {araddr, arlen, arsize, arburst} !==
          {GLOB_PHYS_ADDR_BITS'(address(
                        rd_slot[ar_count]
                    )), 8'd0, 3'd3, 2'd1})
                    $fatal(1, "AR[%0d] addr=%h len=%d size=%d", ar_count, araddr, arlen, arsize);
                for (int i = r_count; i < ar_count; i++)
                if (accepted_id[i] == arid && rd_id[i] != rd_id[ar_count])
                    $fatal(1, "reused live AXI read ID %d", arid);
                accepted_ar[ar_count] <= decode(64'(araddr));
                accepted_id[ar_count] <= arid;
                ar_count              <= ar_count + 1;
            end
            if (rvalid && rready) r_count <= r_count + 1;

            for (int p = 0; p < 2; p++)
            if (push[p]) begin
                if (full[p] || responses >= rd_issued || p != rd_port[responses])
                    $fatal(1, "unexpected response port %d, index %d", p, responses);
                if (!packet_open) begin
                    if (tx[p][65:64] !== PREAMBLE_HEADER ||
            tx[p][MSG_MSB -: 5] !== (p == 1 ? RSP_DATA : DMA_TO_DEV))
                        $fatal(1, "bad response header %h", tx[p]);
                    if (p == 0 && tx[p][DMA_TRAN_ID_MSB:DMA_TRAN_ID_LSB] !== rd_id[responses])
                        $fatal(1, "DMA response ID mismatch, index %d", responses);
                    packet_open <= 1;
                end else begin
                    if (tx[p] !== {(rd_tail[responses] ? PREAMBLE_TAIL : PREAMBLE_BODY), sentinel(
                            rd_slot[responses]
                        )})
                        $fatal(1, "response %0d wrong data or tail %h", responses, tx[p]);
                    packet_open <= !rd_tail[responses];
                    responses   <= responses + 1;
                end
            end
        end

    assert property (@(posedge clk) disable iff (!rst) arvalid && !arready |=> arvalid && $stable(
        {araddr, arlen, arsize, arburst, arid}
    ))
    else $fatal(1, "AR changed while stalled");
    assert property (@(posedge clk) disable iff (!rst) awvalid && !awready |=> awvalid && $stable(
        {awaddr, awlen, awsize, awburst, awid}
    ))
    else $fatal(1, "AW changed while stalled");
    assert property (@(posedge clk) disable iff (!rst) wvalid && !wready |=> wvalid && $stable(
        {wdata, strb, wlast}
    ))
    else $fatal(1, "W changed while stalled");

    task automatic send(input int p, input flit_t flit);
        rx[p]    = flit;
        empty[p] = 0;
        do @(posedge clk); while (!pop[p]);
        @(negedge clk);
        empty[p] = 1;
    endtask

    task automatic dma_write(input int slot);
        wr_slot[wr_issued++] = slot;
        send(0, header(DMA_FROM_DEV, 0));
        send(0, {PREAMBLE_BODY, address(slot)});
        send(0, {PREAMBLE_BODY, 64'd1});
        send(0, {PREAMBLE_TAIL, sentinel(slot)});
    endtask

    task automatic read_slot(input int p, input int slot);
        logic [3:0] id;
        id                 = 4'(rd_issued + 3);
        rd_slot[rd_issued] = slot;
        rd_port[rd_issued] = p;
        rd_tail[rd_issued] = 1;
        rd_id[rd_issued++] = id;
        send(p, header(p ? REQ_GETS_W : DMA_TO_DEV, id));
        send(p, {PREAMBLE_BODY, address(slot)});
        send(p, {PREAMBLE_TAIL, 64'd1});
    endtask

    initial begin
        if (WIDTH != GLOB_PHYS_ADDR_BITS || !(WIDTH inside {32,48}) ||
        ARCH_BITS != 64 || DMA_NOC_WIDTH != 64 || COH_NOC_WIDTH != 64 || DMA_TRAN_ID_WIDTH != 4)
            $fatal(1, "unexpected package for requested PA%0d RV64 profile", WIDTH);
        repeat (3) @(negedge clk);
        rst = 1;
        for (int s = 0; s < SLOTS; s++) if (s != 3 && s != 4) dma_write(s);
        // One two-beat NoC write. Each beat produces a separate legal AXI INCR burst.
        // Exercise the proxy's actual increment/carry from 0xfffffff8 to 0x100000000.
        wr_slot[wr_issued++] = 3;
        wr_slot[wr_issued++] = 4;
        if (DMA_BOUNDARY == 2) begin
            send(0, header(DMA_FROM_DEV, 0));
            send(0, {PREAMBLE_BODY, address(3)});
            send(0, {PREAMBLE_BODY, 64'd2});
            send(0, {PREAMBLE_BODY, sentinel(3)});
            send(0, {PREAMBLE_TAIL, sentinel(4)});
        end else begin
            send(1, header(REQ_GETM_W, 0));
            send(1, {PREAMBLE_BODY, address(3)});
            send(1, {PREAMBLE_BODY, sentinel(3)});
            send(1, {PREAMBLE_TAIL, sentinel(4)});
        end
        wait (b_count == wr_issued);
        @(negedge clk);
        for (int s = 0; s < SLOTS; s++) begin
            if (ram[s] !== swapped(sentinel(s))) $fatal(1, "wrong backing slot %0d", s);
            full[s%2] = 1;
            read_slot(s % 2, s);
            repeat (7) @(negedge clk);
            full[s%2] = 0;
            wait (responses == rd_issued);
            @(negedge clk);
        end

        // Check the coherence-network length path separately from DMA. Each
        // request spans two memory-side bursts while returning one NoC packet.
        for (int p = 1; p >= (DMA_BOUNDARY == 1 ? 0 : 1); p--) begin
            for (int slot = 3; slot <= 4; slot++) begin
                rd_slot[rd_issued] = slot;
                rd_port[rd_issued] = p;
                rd_tail[rd_issued] = slot == 4;
                rd_id[rd_issued++] = 4'hb;
            end
            send(p, header(p ? REQ_GETS_W : DMA_TO_DEV, 4'hb));
            send(p, {PREAMBLE_BODY, address(3)});
            send(p, {PREAMBLE_TAIL, 64'd2});
            wait (responses == rd_issued);
            @(negedge clk);
        end

        if (MULTI) begin
            // Four concurrent DMA reads. Leave the fifth header at the head of the
            // input queue until a context retires. The AXI responder returns in order.
            permit_r = 0;
            for (int s = 0; s < 4; s++) read_slot(0, s);
            wait (ar_count == rd_issued);
            @(negedge clk);
            fork
                read_slot(0, 4);
                begin
                    repeat (4) begin
                        @(posedge clk);
                        if (empty[0] || pop[0] || ar_count != rd_issued - 1)
                            $fatal(1, "fifth DMA header accepted before any context retired");
                    end
                    @(negedge clk);
                    permit_r = 1;
                end
            join
            wait (responses == rd_issued);
            @(negedge clk);

            // Retire the older, lower-numbered slot while a newer AR is stalled.
            // AXI requires the newer ID to remain stable throughout the stall.
            permit_r = 0;
            read_slot(0, 5);
            wait (ar_count == rd_issued);
            @(negedge clk);
            hold_ar = 1;
            read_slot(0, 6);
            wait (arvalid);
            @(negedge clk);
            permit_r = 1;
            wait (responses == rd_issued - 1);
            repeat (3) @(negedge clk);
            hold_ar = 0;
            wait (responses == rd_issued);
            @(negedge clk);
        end
        repeat (5) @(negedge clk);
        if (aw_count != wr_issued || w_count != wr_issued || b_count != wr_issued ||
        ar_count != rd_issued || r_count != rd_issued || responses != rd_issued ||
        packet_open || ar_stalls == 0 || aw_stalls == 0 || w_stalls == 0 || r_stalls == 0 ||
        peak_reads != (MULTI ? 4 : 1))
            $fatal(1, "scoreboard/coverage incomplete at end");
        $display(
            "PASS memory-proxy PA%0d multi=%0d boundary=%0d writes=%0d read_beats=%0d peak_reads=%0d",
            WIDTH, MULTI, DMA_BOUNDARY, w_count, responses, peak_reads);
        $finish;
    end
    initial
        #25000
            $fatal(
                1,
                "timeout AW/W/B=%0d/%0d/%0d AR/R/responses=%0d/%0d/%0d",
                aw_count,
                w_count,
                b_count,
                ar_count,
                r_count,
                responses
            );
endmodule
