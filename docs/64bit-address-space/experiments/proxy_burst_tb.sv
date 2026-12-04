// SPDX-License-Identifier: Apache-2.0
// Stress long DMA packets and NoC packing across AXI burst boundaries.
`timescale 1ns / 1ps
module proxy_burst_tb #(
    parameter WIDTH = 32,
    parameter MULTI = 0
);
    import esp_global_sv::*;
    import noc2aximst_pkg::*;
    typedef logic [63:0] word_t;
    typedef logic [DMA_NOC_FLIT_SIZE-1:0] flit_t;
    localparam LANES = DMA_NOC_WIDTH / ARCH_BITS;
    localparam MSG_MSB = DMA_NOC_WIDTH - 1 - 4 * GLOB_YX_WIDTH;
    localparam RESERVED_LSB = MSG_MSB - 5 - 7;
    localparam word_t BASE = WIDTH == 48 ? 64'h0000_8001_2340_0000 : 64'h2340_0000;
    localparam RAM_WORDS = 4096;
    word_t mem[RAM_WORDS], expected_mem[RAM_WORDS];

    function automatic word_t swap(input word_t word_in);
        return {<<8{word_in}};
    endfunction
    function automatic word_t pattern(input int i);
        return 64'h8e13_724d_7ef3_bba5 ^ (i * 64'h120b_03ea_985f_6721);
    endfunction
    function automatic int index_for(input word_t addr);
        if (addr < BASE || addr >= BASE + 8 * RAM_WORDS) $fatal(1, "bad AXI address %h", addr);
        return int'((addr - BASE) / 8);
    endfunction
    function automatic int allowed_beats(input word_t addr, input int remaining, input int size);
        int bytes_per_beat = 1 << size;
        int aligned_offset = (int'(addr[11:0]) / bytes_per_beat) * bytes_per_beat;
        int n = (4096 - aligned_offset) / bytes_per_beat;
        if (n > 256) n = 256;
        return n < remaining ? n : remaining;
    endfunction
    // Byte oracle, independent of swap() and of the DUT strobe shift. With
    // little_end=1 the memory-side bus carries byte address a8+k on lane 7-k
    // (same layout as coherent REQ_GETM_* strobes and the EDCL/Ethernet halves),
    // while NoC payloads and the source AXI beat carry it on lane k.
    function automatic logic [7:0] addr_byte(input word_t a);
        return a[7:0] ^ {a[11:8], 4'h5};
    endfunction
    function automatic word_t bus_word(input word_t a);
        word_t a8, w;
        a8 = a & ~64'd7;
        for (int k = 0; k < 8; k++) w[8*(7-k)+:8] = addr_byte(a8 + k);
        return w;
    endfunction
    function automatic word_t noc_word(input word_t a);
        word_t a8, w;
        a8 = a & ~64'd7;
        for (int k = 0; k < 8; k++) w[8*k+:8] = addr_byte(a8 + k);
        return w;
    endfunction

    bit clk, rst, empty = 1;
    always #5 clk = !clk;
    flit_t rx, tx;
    logic pop, push, full;
    logic [GLOB_PHYS_ADDR_BITS-1:0] araddr, awaddr;
    logic [7:0] arlen, awlen, strb;
    logic [2:0] arsize, awsize;
    logic [1:0] arid, rid, arburst, awburst;
    logic arvalid, awvalid, wvalid, rvalid, rlast, rready, wlast, bready;
    logic arready, awready, wready;
    bit bvalid;
    word_t rdata, wdata;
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
        .dma_rcv_empty(empty),
        .dma_rcv_data_out(rx),
        .dma_rcv_rdreq(pop),
        .dma_snd_full(full),
        .dma_snd_data_in(tx),
        .dma_snd_wrreq(push),
        .coherence_req_empty(1'b1),
        .coherence_req_data_out('0),
        .coherence_rsp_snd_full(1'b0),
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
        .R_LAST(rlast),
        .AW_VALID(awvalid),
        .AW_READY(awready),
        .AW_ADDR(awaddr),
        .AW_LEN(awlen),
        .AW_SIZE(awsize),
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

    word_t write_base, read_base, next_aw, next_ar;
    int write_total, write_seen, read_total, response_words, write_size;
    int aw_left, ar_left, w_burst, w_beat, r_burst, r_beat, naws, nars, responses_b;
    int write_lengths[128], read_lengths[128];
    word_t actual_writes[128], actual_reads[128];
    logic [1:0] actual_ids[128], packet_id;
    logic [7:0] expected_strobe;
    bit need_header;
    int cycle;
    // Split-write oracle state: source beat in standard little-endian lanes and
    // the dword a NoC read of that address must return afterwards.
    bit partial_mode;
    word_t partial_src, partial_noc;
    // Memory R channel gaps and stall-stability history.
    bit r_open;
    logic rvalid_q, rready_q, rlast_q, wvalid_q, wready_q, wlast_q;
    logic [1:0] rid_q;
    logic [7:0] strb_q;
    word_t rdata_q, wdata_q;

    // Separate axitran=0 instance. Coherent reads carry no length flit there and
    // always fetch `cacheline` word-sized beats.
    localparam COH_MSG_MSB = 63 - 4 * GLOB_YX_WIDTH;
    localparam COH_BEATS = 4;
    bit c_empty = 1, c_ractive, c_ropen, c_header;
    logic [65:0] c_rx, c_tx;
    logic c_pop, c_push, c_arvalid, c_arready, c_rvalid, c_rready, c_rlast;
    logic [GLOB_PHYS_ADDR_BITS-1:0] c_araddr;
    logic [7:0] c_arlen;
    logic [2:0] c_arsize;
    word_t c_base, c_next, c_raddr, c_rdata;
    int c_left, c_flits, c_rbeats, c_rbeat;
    assign c_arready = !c_ractive && (cycle % 3 != 0);
    assign c_rvalid  = c_ractive && c_ropen;
    assign c_rlast   = c_rvalid && (c_rbeat + 1 == c_rbeats);
    assign c_rdata   = bus_word(c_raddr + 4 * c_rbeat);
    noc2aximst #(
        .this_coh_flit_size(66),
        .axitran(0),
        .little_end(1),
        .cacheline(COH_BEATS),
        .dma_multi_ot(MULTI)
    ) dut_axitran0 (
        .ACLK(clk),
        .ARESETn(rst),
        .local_y('0),
        .local_x('0),
        .dma_rcv_empty(1'b1),
        .dma_rcv_data_out('0),
        .dma_snd_full(1'b0),
        .coherence_req_empty(c_empty),
        .coherence_req_data_out(c_rx),
        .coherence_req_rdreq(c_pop),
        .coherence_rsp_snd_full(1'b0),
        .coherence_rsp_snd_data_in(c_tx),
        .coherence_rsp_snd_wrreq(c_push),
        .AR_VALID(c_arvalid),
        .AR_READY(c_arready),
        .AR_ADDR(c_araddr),
        .AR_LEN(c_arlen),
        .AR_SIZE(c_arsize),
        .R_VALID(c_rvalid),
        .R_READY(c_rready),
        .R_DATA(c_rdata),
        .R_ID('0),
        .R_RESP('0),
        .R_LAST(c_rlast),
        .AW_READY(1'b0),
        .W_READY(1'b0),
        .B_VALID(1'b0),
        .B_RESP('0),
        .B_ID('0)
    );
    assign arready = cycle % 4 != 1;
    assign awready = cycle % 4 != 2;
    assign wready  = cycle % 5 != 3;
    assign full    = cycle % 7 == 2 || cycle % 7 == 3;
    assign bvalid  = responses_b < w_burst;
    // RVALID has gaps between beats but, once raised, holds until accepted.
    assign rvalid  = r_burst < nars && r_open;
    assign rid     = rvalid ? actual_ids[r_burst] : '0;
    assign rlast   = rvalid && r_beat + 1 == read_lengths[r_burst];
    assign rdata   = rvalid ? mem[index_for(actual_reads[r_burst]+r_beat*8)] : '0;

    always @(posedge clk)
        if (rst) begin
            cycle <= cycle + 1;
            if (awvalid && awready) begin
                int n;
                n = allowed_beats(next_aw, aw_left, write_size);
                if (aw_left <= 0 || awaddr !== GLOB_PHYS_ADDR_BITS'(next_aw) || awlen !== 8'(n-1) ||
          awsize !== 3'(write_size) || awburst !== 1)
                    $fatal(1, "AW burst at %h, len %d", awaddr, awlen);
                actual_writes[naws] <= 64'(awaddr);
                write_lengths[naws] <= int'(awlen) + 1;
                naws                <= naws + 1;
                next_aw             <= next_aw + (n << write_size);
                aw_left             <= aw_left - n;
            end
            if (bvalid && bready) responses_b <= responses_b + 1;
            if (wvalid && wready) begin
                int slot;
                if (w_burst >= naws || write_seen >= write_total || strb !== expected_strobe ||
          wlast !== (w_beat+1 == write_lengths[w_burst]))
                    $fatal(
                        1,
                        "W beat %0d strb=%h expected %h last=%b",
                        write_seen,
                        strb,
                        expected_strobe,
                        wlast
                    );
                if (partial_mode) begin
                    // Bus lane b belongs to byte address a8+(7-b), which the source beat
                    // carried on lane 7-b. Lanes without a strobe are don't-care.
                    for (int b = 0; b < 8; b++)
                    if (strb[b] && wdata[8*b+:8] !== partial_src[8*(7-b)+:8])
                        $fatal(
                            1,
                            "split W lane %0d got %h, source %h strb=%h",
                            b,
                            wdata,
                            partial_src,
                            strb
                        );
                end else if (wdata !== swap(pattern(write_seen)))
                    $fatal(
                        1,
                        "W beat %0d, expected data=%h got %h",
                        write_seen,
                        swap(
                            pattern(write_seen)
                        ),
                        wdata
                    );
                slot = index_for(actual_writes[w_burst] + (w_beat << write_size));
                for (int b = 0; b < 8; b++) if (strb[b]) mem[slot][8*b+:8] <= wdata[8*b+:8];
                if (wlast) begin
                    w_burst <= w_burst + 1;
                    w_beat  <= 0;
                end else w_beat <= w_beat + 1;
                write_seen <= write_seen + 1;
            end

            if (arvalid && arready) begin
                int n;
                n = allowed_beats(next_ar, ar_left, 3);
                if (ar_left <= 0 || araddr !== GLOB_PHYS_ADDR_BITS'(next_ar) || arlen !== 8'(n-1) ||
          arsize !== 3 || arburst !== 1)
                    $fatal(1, "AR burst at %h, len %d", araddr, arlen);
                if (ar_left == read_total) packet_id <= arid;
                else if (arid !== packet_id) $fatal(1, "AXI ID changed between fragments");
                actual_ids[nars]   <= arid;
                actual_reads[nars] <= 64'(araddr);
                read_lengths[nars] <= int'(arlen) + 1;
                nars               <= nars + 1;
                next_ar            <= next_ar + n * 8;
                ar_left            <= ar_left - n;
            end
            if (rvalid && rready) begin
                if (rlast) begin
                    r_burst <= r_burst + 1;
                    r_beat  <= 0;
                end else r_beat <= r_beat + 1;
            end
            if (push) begin
                if (full) $fatal(1, "response while DMA queue was full");
                if (need_header) begin
                    if (tx[DMA_NOC_WIDTH+:2] !== PREAMBLE_HEADER || tx[MSG_MSB-:5] !== DMA_TO_DEV ||
            tx[DMA_TRAN_ID_MSB:DMA_TRAN_ID_LSB] !== 4'h6)
                        $fatal(1, "unexpected DMA header");
                    need_header <= 0;
                end else begin
                    int n;
                    n = read_total - response_words;
                    if (n <= 0 || tx[DMA_NOC_WIDTH+:2] !== (n <= LANES ? PREAMBLE_TAIL : PREAMBLE_BODY))
                        $fatal(1, "wrong NoC framing at word %0d", response_words);
                    if (n > LANES) n = LANES;
                    for (int i = 0; i < n; i++)
                    if (tx[64*i+:64] !== swap(
                            expected_mem[index_for(read_base+(response_words+i)*8)]
                        ))
                        $fatal(1, "NoC data mismatch at word %0d, lane %0d", response_words, i);
                    if (partial_mode && tx[63:0] !== partial_noc)
                        $fatal(1, "split readback %h, byte oracle %h", tx[63:0], partial_noc);
                    response_words <= response_words + n;
                end
            end

            if (rvalid && rready) r_open <= (cycle % 3 != 0);
            else if (!r_open) r_open <= (cycle % 4 != 2);
            if (rvalid_q && !rready_q &&
        (!rvalid || rdata !== rdata_q || rid !== rid_q || rlast !== rlast_q))
                $fatal(1, "memory R beat changed under backpressure");
            if (wvalid_q && !wready_q &&
        (!wvalid || wdata !== wdata_q || strb !== strb_q || wlast !== wlast_q))
                $fatal(1, "W beat changed while stalled");
            rvalid_q <= rvalid;
            rready_q <= rready;
            rdata_q  <= rdata;
            rid_q    <= rid;
            rlast_q  <= rlast;
            wvalid_q <= wvalid;
            wready_q <= wready;
            wdata_q  <= wdata;
            strb_q   <= strb;
            wlast_q  <= wlast;
        end

    // axitran=0 memory model and checker.
    always @(posedge clk)
        if (rst) begin
            if (c_arvalid && c_arready) begin
                int n;
                n = allowed_beats(c_next, c_left, 2);
                if (c_left <= 0 || c_araddr !== GLOB_PHYS_ADDR_BITS'(c_next) || c_arlen !== 8'(n-1) ||
          c_arsize !== 2)
                    $fatal(1, "axitran=0 AR at %h, len %d, size %d", c_araddr, c_arlen, c_arsize);
                c_raddr   <= c_next;
                c_rbeats  <= n;
                c_rbeat   <= 0;
                c_ractive <= 1;
                c_next    <= c_next + 4 * n;
                c_left    <= c_left - n;
            end
            if (c_rvalid && c_rready) begin
                c_ropen <= 0;
                if (c_rlast) c_ractive <= 0;
                else c_rbeat <= c_rbeat + 1;
            end else if (c_ractive) c_ropen <= 1;
            if (c_push) begin
                if (c_header) begin
                    if (c_tx[65:64] !== PREAMBLE_HEADER || c_tx[COH_MSG_MSB-:5] !== RSP_DATA)
                        $fatal(1, "unexpected axitran=0 header");
                    c_header <= 0;
                end else begin
                    if (c_flits >= COH_BEATS ||
            c_tx[65:64] !== (c_flits == COH_BEATS-1 ? PREAMBLE_TAIL : PREAMBLE_BODY) ||
            c_tx[63:0] !== noc_word(
                            c_base + 4 * c_flits
                        ))
                        $fatal(
                            1,
                            "axitran=0 flit %0d got %h, byte oracle %h",
                            c_flits,
                            c_tx,
                            noc_word(
                                c_base + 4 * c_flits
                            )
                        );
                    c_flits <= c_flits + 1;
                end
            end
        end

    task automatic send(input flit_t f);
        empty = 0;
        rx    = f;
        do @(posedge clk); while (!pop);
        @(negedge clk);
        empty = 1;
    endtask

    task automatic exercise(input int offset, input int count);
        flit_t f;
        word_t bus_data;
        int slot, write_start, read_start;
        partial_mode    = 0;
        write_size      = 3;
        expected_strobe = 8'hff;
        write_base      = BASE + offset;
        next_aw         = write_base;
        aw_left         = count;
        write_seen      = 0;
        write_total     = count;
        for (int i = 0; i < count; i++) begin
            slot               = index_for(write_base + (i << write_size));
            mem[slot]          = 64'hcafef00d_abad1dea;
            expected_mem[slot] = mem[slot];
            bus_data           = swap(pattern(i));
            for (int b = 0; b < 8; b++)
            if (expected_strobe[b]) expected_mem[slot][8*b+:8] = bus_data[8*b+:8];
        end
        f                   = '0;
        f[DMA_NOC_WIDTH+:2] = PREAMBLE_HEADER;
        f[MSG_MSB-:5]       = DMA_FROM_DEV;
        write_start         = cycle;
        send(f);
        send({PREAMBLE_BODY, DMA_NOC_WIDTH'(write_base)});
        send({PREAMBLE_BODY, DMA_NOC_WIDTH'(count)});
        for (int i = 0; i < count; i += LANES) begin
            f                   = '1;
            f[DMA_NOC_WIDTH+:2] = i + LANES >= count ? PREAMBLE_TAIL : PREAMBLE_BODY;
            for (int j = 0; j < LANES && i + j < count; j++) f[j*64+:64] = pattern(i + j);
            send(f);
        end
        wait (write_seen == count && aw_left == 0 && responses_b == naws);
        @(negedge clk);
        read_start = cycle;
        read_back(count);
        $display("DMA fixture cycles PA%0d multi=%0d bytes=%0d offset=%h write=%0d read=%0d",
                 WIDTH, MULTI, 8 * count, offset, read_start - write_start, cycle - read_start);
    endtask

    task automatic read_back(input int count);
        flit_t f;
        read_base                          = write_base & ~64'd7;
        next_ar                            = read_base;
        ar_left                            = count;
        read_total                         = count;
        response_words                     = 0;
        need_header                        = 1;
        f                                  = '0;
        f[DMA_NOC_WIDTH+:2]                = PREAMBLE_HEADER;
        f[MSG_MSB-:5]                      = DMA_TO_DEV;
        f[DMA_TRAN_ID_MSB:DMA_TRAN_ID_LSB] = 4'h6;
        send(f);
        send({PREAMBLE_BODY, DMA_NOC_WIDTH'(read_base)});
        send({PREAMBLE_TAIL, DMA_NOC_WIDTH'(count)});
        wait (response_words == count);
        @(negedge clk);
        if (ar_left || r_burst != nars || w_burst != naws) $fatal(1, "transaction counters failed");
    endtask

    // One WSTRB-split segment exactly as tp_axislv2noc emits it: its own header
    // with the size override, the segment address, length one, and a single
    // TAIL flit holding the selected source lanes replicated across the word
    // (ahbdrivedata). The producer never sends a multi-beat encoded partial.
    task automatic exercise_partial(input int offset, input int size, input int seed);
        flit_t f;
        word_t src, sub, payload, base8;
        logic [7:0] fill;
        int o, nbytes, slot;
        bit hit;
        o      = offset % 8;
        nbytes = 1 << size;
        if (o % nbytes) $fatal(1, "test bug: segment not naturally aligned");
        src             = pattern(seed);
        base8           = (BASE + offset) & ~64'd7;
        slot            = index_for(base8);
        expected_strobe = '0;
        for (int k = 0; k < 8; k++) begin
            fill                           = addr_byte(base8 + k);
            hit                            = k >= o && k < o + nbytes;
            mem[slot][8*(7-k)+:8]          = fill;
            expected_mem[slot][8*(7-k)+:8] = hit ? src[8*k+:8] : fill;
            partial_noc[8*k+:8]            = hit ? src[8*k+:8] : fill;
            if (hit) expected_strobe[7-k] = 1;
        end
        partial_src  = src;
        partial_mode = 1;
        write_size   = 3;  // AXI permits any byte strobe in an aligned full-width transfer.
        write_base   = BASE + offset;
        next_aw      = base8;
        aw_left      = 1;
        write_seen   = 0;
        write_total  = 1;
        sub          = src >> (8 * o);
        for (int k = 0; k < 8; k++) payload[8*k+:8] = sub[8*(k%nbytes)+:8];
        f                    = '0;
        f[DMA_NOC_WIDTH+:2]  = PREAMBLE_HEADER;
        f[MSG_MSB-:5]        = DMA_FROM_DEV;
        f[RESERVED_LSB+6]    = 1;
        f[RESERVED_LSB+4+:2] = 2'(size);
        send(f);
        send({PREAMBLE_BODY, DMA_NOC_WIDTH'(write_base)});
        send({PREAMBLE_BODY, DMA_NOC_WIDTH'(1)});
        f                   = '0;
        f[DMA_NOC_WIDTH+:2] = PREAMBLE_TAIL;
        f[63:0]             = payload;
        send(f);
        wait (write_seen == 1 && aw_left == 0 && responses_b == naws);
        @(negedge clk);
        read_back(1);
        partial_mode = 0;
    endtask

    task automatic csend(input logic [65:0] f);
        c_empty = 0;
        c_rx    = f;
        do @(posedge clk); while (!c_pop);
        @(negedge clk);
        c_empty = 1;
    endtask

    task automatic coherent_read(input word_t addr);
        logic [65:0] f;
        c_base            = addr;
        c_next            = addr;
        c_left            = COH_BEATS;
        c_flits           = 0;
        c_header          = 1;
        f                 = '0;
        f[65:64]          = PREAMBLE_HEADER;
        f[COH_MSG_MSB-:5] = REQ_GETS_W;
        csend(f);
        csend({PREAMBLE_TAIL, addr});
        wait (c_flits == COH_BEATS && !c_ractive);
        @(negedge clk);
        if (c_left || c_header) $fatal(1, "axitran=0 read counters failed");
    endtask

    initial begin
        int aw0, ar0;
        if (WIDTH != GLOB_PHYS_ADDR_BITS || !(WIDTH inside {32,48}) || ARCH_BITS != 64 ||
        !(DMA_NOC_WIDTH inside {64,128}) || COH_NOC_WIDTH != 64)
            $fatal(1, "wrong package");
        repeat (3) @(negedge clk);
        rst = 1;
        exercise('h0000, 255);
        exercise('h1000, 256);
        exercise('h2200, 257);
        exercise('h3fe8, 260);  // three words, 256 words, one word
        exercise('h4ff8, 513);  // one word, 256 words, 256 words
        // 256-beat cap first, then the 192 words left in the page, then five
        // words in the following page.
        aw0 = naws;
        ar0 = nars;
        exercise('h2200, 453);
        if (naws-aw0 != 3 || nars-ar0 != 3 || write_lengths[aw0] != 256 || write_lengths[aw0+1] != 192 ||
        write_lengths[aw0+2] != 5 || read_lengths[ar0] != 256 || read_lengths[ar0+1] != 192 ||
        read_lengths[ar0+2] != 5)
            $fatal(1, "0x2200 did not split as 256/192/5");
        // Halfwords at every aligned offset (offset six strobes lanes 1:0 on this
        // bus, see addr_byte), then the other segment sizes the splitter can emit.
        for (int i = 0; i < 4; i++) exercise_partial('h6540 + 2 * i, 1, 100 + i);
        for (int i = 0; i < 8; i++) exercise_partial('h6548 + i, 0, 200 + i);
        for (int i = 0; i < 2; i++) exercise_partial('h6550 + 4 * i, 2, 300 + i);
        coherent_read(BASE + 'h7000);
        coherent_read(BASE + 'h7ff8);  // two beats, page boundary, two beats
        repeat (4) @(negedge clk);
        $display("PASS proxy-bursts PA%0d multi=%0d DMA%0d AW=%0d AR=%0d", WIDTH, MULTI,
                 DMA_NOC_WIDTH, naws, nars);
        $finish;
    end
    initial #2000000 $fatal(1, "timeout");
endmodule
