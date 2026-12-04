`timescale 1ns / 1ps
module subsystem_tb;
    localparam logic [63:0] HIGH = 64'h8000_8000_0100;
    localparam bit WIDE = esp_global_sv::GLOB_PHYS_ADDR_BITS == 48;
    import ariane_pkg::*;
    import wt_cache_pkg::*;
`ifdef TEST_CVA6
    function automatic config_pkg::cva6_cfg_t cache_config();
        config_pkg::cva6_cfg_t cfg = build_config_pkg::build_config(cva6_config_pkg::cva6_cfg);
        if (WIDE) begin
            cfg.NrCachedRegionRules     = 2;
            cfg.CachedRegionAddrBase[1] = HIGH & ~64'h3fffffff;
            cfg.CachedRegionLength[1]   = 64'h40000000;
        end
        return cfg;
    endfunction
    localparam config_pkg::cva6_cfg_t CVA6Cfg = cache_config();
    typedef logic [7:0] cbo_t;
    `include "core_types.svh"
    localparam int DW = CVA6Cfg.DCACHE_INDEX_WIDTH, Ports = 4;
    icache_areq_t i_translation;
    icache_dreq_t i_fetch;
    icache_drsp_t i_response;
`else
    function automatic ariane_cfg_t cache_config();
        ariane_cfg_t cfg = ArianeDefaultConfig;
        if (WIDE) begin
            cfg.NrCachedRegionRules     = 2;
            cfg.CachedRegionAddrBase[1] = HIGH & ~64'h3fffffff;
            cfg.CachedRegionLength[1]   = 64'h40000000;
        end
        return cfg;
    endfunction
    localparam int DW = DCACHE_INDEX_WIDTH, Ports = 3;
    icache_areq_i_t i_translation;
    icache_dreq_i_t i_fetch;
    icache_dreq_o_t i_response;
`endif
    dcache_req_i_t [Ports-1:0] d_request;
    dcache_req_o_t [Ports-1:0] d_response;
    ariane_axi::req_t axi_req;
    ariane_axi::resp_t axi_resp;
    ariane_axi::snoop_req_t ac;
    ariane_axi::snoop_resp_t snoop;
    amo_req_t amo;
    amo_resp_t amo_response;
    logic store_empty;
    bit clk;
    logic rst_n = 0;
    always #5 clk = !clk;

    wt_cache_subsystem #(
`ifdef TEST_CVA6
        .CVA6Cfg(CVA6Cfg),
        .icache_areq_t(icache_areq_t),
        .icache_arsp_t(icache_arsp_t),
        .icache_dreq_t(icache_dreq_t),
        .icache_drsp_t(icache_drsp_t),
        .icache_req_t(icache_req_t),
        .icache_rtrn_t(icache_rtrn_t),
        .dcache_req_i_t(dcache_req_i_t),
        .dcache_req_o_t(dcache_req_o_t),
        .NumPorts(Ports),
        .noc_req_t(ariane_axi::req_t),
        .noc_resp_t(ariane_axi::resp_t)
`else
        .ArianeCfg(cache_config())
`endif
    ) dut (
        .clk_i(clk),
        .rst_ni(rst_n),
        .icache_en_i(1'b1),
        .icache_flush_i(1'b0),
        .icache_areq_i(i_translation),
        .icache_dreq_i(i_fetch),
        .icache_dreq_o(i_response),
        .dcache_enable_i(1'b1),
        .dcache_flush_i(1'b0),
        .dcache_amo_req_i(amo),
        .dcache_amo_resp_o(amo_response),
        .wbuffer_empty_o(store_empty),
        .dcache_req_ports_i(d_request),
        .dcache_req_ports_o(d_response),
`ifdef TEST_CVA6
        .mbe_i(1'b0),
        .inval_addr_i('0),
        .inval_valid_i(1'b0),
        .noc_req_o(axi_req),
        .noc_resp_i(axi_resp),
`else
        .axi_req_o(axi_req),
        .axi_resp_i(axi_resp),
`endif
        .ace_req_i(ac),
        .ace_resp_o(snoop)
    );

    localparam logic [63:0] A = 'h80000100, B = 'h80000200, C = 'h80000300;
    localparam logic [31:0] OLD = 'hda7a1234, NEW = 'h0123cafe;
    logic [31:0] backing = OLD, high_backing = 'hbacc1234, snapshot;
    int remaining, num_ar, store_conflicts;
    always @(posedge clk) begin
        if (dut.i_wt_dcache.i_wt_dcache_missunit.inv_req_i.vld &&
        dut.i_wt_dcache.i_wt_dcache_missunit.mem_rtrn_vld_i &&
        dut.i_wt_dcache.i_wt_dcache_missunit.mem_rtrn_i.rtype == DCACHE_STORE_ACK) begin
            if (snoop.ac_ready !== 0) $fatal(1, "D snoop acknowledged during real store return");
            store_conflicts++;
        end
    end
    bit pending, return_enabled = 1;
    bit aw_pending, w_pending, b_enabled;
    logic [$bits(axi_req.aw.id)-1:0] write_id;
    logic [$bits(axi_req.ar.id)-1:0] id;
    always_comb begin
        axi_resp          = '0;
        axi_resp.ar_ready = !pending;
        axi_resp.aw_ready = !aw_pending;
        axi_resp.w_ready  = !w_pending;
        axi_resp.b_valid  = aw_pending && w_pending && b_enabled;
        axi_resp.b.id     = write_id;
        axi_resp.r_valid  = pending && return_enabled;
        axi_resp.r.id     = id;
        axi_resp.r.last   = remaining == 0;
        axi_resp.r.data   = {2{snapshot}};
    end
    always @(posedge clk) begin
        if (axi_req.aw_valid && axi_resp.aw_ready) begin
            aw_pending <= 1;
            write_id   <= axi_req.aw.id;
        end
        if (axi_req.w_valid && axi_resp.w_ready) w_pending <= 1;
        if (axi_resp.b_valid && axi_req.b_ready) begin
            aw_pending <= 0;
            w_pending  <= 0;
        end
        if (axi_req.ar_valid && axi_resp.ar_ready) begin
            pending   <= 1;
            snapshot  <= axi_req.ar.addr[47] ? high_backing : backing;
            id        <= axi_req.ar.id;
            remaining <= axi_req.ar.len;
            num_ar    <= num_ar + 1;
        end
        if (axi_resp.r_valid && axi_req.r_ready) begin
            if (remaining == 0) pending <= 0;
            else remaining <= remaining - 1;
        end
    end

    task automatic read_data(input logic [63:0] addr, input logic [31:0] expected);
        @(negedge clk);
        d_request[0].address_index = addr[DW-1:0];
        d_request[0].address_tag   = addr >> DW;
        d_request[0].data_size     = 3;
        d_request[0].data_be       = '1;
        d_request[0].data_req      = 1;
        do @(posedge clk); while (d_response[0].data_gnt !== 1);
        @(negedge clk);
        d_request[0].data_req  = 0;
        d_request[0].tag_valid = 1;
        do @(posedge clk); while (d_response[0].data_rvalid !== 1);
        if (d_response[0].data_rdata !== {2{expected}})
            $fatal(
                1, "D read addr=%h got=%h expected=%h", addr, d_response[0].data_rdata, expected
            );
        @(negedge clk);
        d_request[0].tag_valid = 0;
    endtask

    task automatic read_inst(input logic [63:0] addr, input logic [31:0] expected);
        @(negedge clk);
        i_translation.fetch_paddr = addr;
        i_translation.fetch_valid = 1;
        i_fetch.req               = 1;
        i_fetch.vaddr             = addr;
        do @(posedge clk); while (i_response.ready !== 1);
        @(negedge clk);
        i_fetch.req = 0;
        do @(posedge clk); while (i_response.valid !== 1);
        if (i_response.data[31:0] !== expected)
            $fatal(1, "I fetch addr=%h got=%h expected=%h", addr, i_response.data, expected);
        @(negedge clk);
        i_translation.fetch_valid = 0;
    endtask

    task automatic invalidate(input bit instruction, input logic [63:0] addr);
        int cycles;
        @(negedge clk);
        ac.ac_valid = 1;
        ac.ac.addr  = addr;
        ac.ac.prot  = {instruction, 2'b01};
        ac.ac.snoop = axi_pkg::SNOOP_MAKEINVALID;
        do begin
            @(posedge clk);
            cycles++;
        end while (snoop.ac_ready !== 1);
        if (!instruction && cycles < 2) $fatal(1, "D invalidation ACK before tag lookup");
        @(negedge clk);
        ac.ac_valid = 0;
    endtask

    task automatic read_both(input logic [63:0] addr, input logic [31:0] data, input int extra);
        int previous;
        previous = num_ar;
        read_data(addr, data);
        read_inst(addr, data);
        if (num_ar != previous + extra)
            $fatal(1, "reads=%0d expected=%0d", num_ar - previous, extra);
    endtask

    task automatic stale_fill(input bit instruction, input logic [63:0] addr,
                              input bit snoop_instruction);
        int previous;
        backing        = OLD;
        return_enabled = 0;
        previous       = num_ar;
        fork
            begin
                if (instruction) read_inst(addr, OLD);
                else read_data(addr, OLD);
            end
            begin
                wait (pending);
                invalidate(snoop_instruction, addr);
                if (!pending) $fatal(1, "snoop failed to pass stalled refill");
                backing        = NEW;
                return_enabled = 1;
            end
        join
        if (instruction) read_inst(addr, NEW);
        else read_data(addr, NEW);
        if (num_ar != previous + 2) $fatal(1, "stale refill installed instruction=%b", instruction);
    endtask


    task automatic translation_stall(input logic [63:0] addr);
        int previous;
        backing = OLD;
        read_inst(addr, OLD);
        previous = num_ar;
        @(negedge clk);
        i_translation.fetch_paddr = addr;
        i_translation.fetch_valid = 0;
        i_fetch.req               = 1;
        i_fetch.vaddr             = addr;
        do @(posedge clk); while (i_response.ready !== 1);
        @(negedge clk);
        i_fetch.req = 0;
        repeat (3) @(negedge clk);
        invalidate(1, addr);
        backing                   = NEW;
        i_translation.fetch_valid = 1;
        do @(posedge clk); while (i_response.valid !== 1);
        if (num_ar != previous + 1 || i_response.data[31:0] !== NEW)
            $fatal(1, "I translation replay returned stale pre-snoop tag/data");
        @(negedge clk);
        i_translation.fetch_valid = 0;
    endtask

    task automatic outstanding_store(input logic [63:0] addr);
        backing = OLD;
        read_data(addr, OLD);
        @(negedge clk);
        d_request[Ports-1].data_req      = 1;
        d_request[Ports-1].data_we       = 1;
        d_request[Ports-1].address_index = addr[DW-1:0];
        d_request[Ports-1].address_tag   = addr >> DW;
        d_request[Ports-1].data_be       = '1;
        d_request[Ports-1].data_size     = 3;
        d_request[Ports-1].data_wdata    = 64'h2222333344445555;
        do @(posedge clk); while (d_response[Ports-1].data_gnt !== 1);
        @(negedge clk);
        d_request[Ports-1] = '0;
        wait (aw_pending && w_pending);
        if (store_empty !== 0) $fatal(1, "store already retired unexpectedly");
        // The write reached the backing store before this simulated peer update.
        backing = NEW;
        invalidate(0, addr);
        invalidate(1, addr);
        b_enabled = 1;
        wait (store_empty);
        read_data(addr, NEW);
    endtask

    task automatic outstanding_lr(input logic [63:0] addr);
        backing = OLD;
        read_data(addr, OLD);
        return_enabled = 0;
        @(negedge clk);
        amo.req       = 1;
        amo.amo_op    = AMO_LR;
        amo.size      = 3;
        amo.operand_a = addr;
        do @(posedge clk); while (!(axi_req.ar_valid && axi_resp.ar_ready && axi_req.ar.lock));
        invalidate(0, addr);
        invalidate(1, addr);
        if (!pending || amo_response.ack) $fatal(1, "LR failed to stay outstanding");
        backing        = NEW;
        return_enabled = 1;
        do @(posedge clk); while (amo_response.ack !== 1);
        if (amo_response.result !== {2{OLD}}) $fatal(1, "incorrect pre-snoop LR snapshot");
        @(negedge clk);
        amo = '0;
        read_data(addr, NEW);
    endtask


    task automatic coincident_allocation(input logic [63:0] addr);
        int previous;
        backing        = OLD;
        return_enabled = 0;
        previous       = num_ar;
        fork
            read_data(addr, OLD);
            begin
                wait (dut.i_wt_dcache.i_wt_dcache_missunit.mshr_allocate);
                // The internal address has been arbitrated, but the MSHR is still
                // empty until this same edge. Observe the I half of the pair here.
                ac.ac_valid = 1;
                ac.ac.addr  = addr;
                ac.ac.prot  = 5;
                ac.ac.snoop = axi_pkg::SNOOP_MAKEINVALID;
                @(posedge clk);
                if (!snoop.ac_ready || !dut.i_wt_dcache.i_wt_dcache_missunit.mshr_allocate)
                    $fatal(1, "expected same-edge acceptance and MSHR allocation");
                @(negedge clk);
                ac.ac_valid = 0;
                wait (pending);
                backing        = NEW;
                return_enabled = 1;
            end
        join
        read_data(addr, NEW);
        if (num_ar != previous + 2) $fatal(1, "same-edge allocated stale fill installed");
    endtask

    task automatic killed_fetch(input logic [63:0] addr);
        backing        = OLD;
        return_enabled = 0;
        @(negedge clk);
        i_translation.fetch_paddr = addr;
        i_translation.fetch_valid = 1;
        i_fetch.req               = 1;
        i_fetch.vaddr             = addr;
        do @(posedge clk); while (i_response.ready !== 1);
        @(negedge clk);
        i_fetch.req = 0;
        wait (pending);
        @(negedge clk);
        i_fetch.kill_s2 = 1;
        invalidate(1, addr);
        backing        = NEW;
        return_enabled = 1;
        repeat (6) begin
            @(posedge clk);
            if (i_response.valid) $fatal(1, "killed instruction returned");
        end
        @(negedge clk);
        i_fetch.kill_s2 = 0;
        read_inst(addr, NEW);
    endtask

    task automatic store_return_race(input logic [63:0] addr);
        int previous;
        previous = store_conflicts;
        backing  = OLD;
        read_data(addr, OLD);
        b_enabled = 0;
        @(negedge clk);
        d_request[Ports-1].data_req      = 1;
        d_request[Ports-1].data_we       = 1;
        d_request[Ports-1].address_index = addr[DW-1:0];
        d_request[Ports-1].address_tag   = addr >> DW;
        d_request[Ports-1].data_be       = '1;
        d_request[Ports-1].data_size     = 3;
        d_request[Ports-1].data_wdata    = 64'h9999aaaabbbbcccc;
        do @(posedge clk); while (d_response[Ports-1].data_gnt !== 1);
        @(negedge clk);
        d_request[Ports-1] = '0;
        wait (aw_pending && w_pending);
        fork
            invalidate(0, addr);
            begin
                @(negedge clk);
                b_enabled = 1;
            end
        join
        if (store_conflicts <= previous)
            $fatal(1, "missing genuine store return vs snoop contention");
        backing = NEW;
        read_data(addr, NEW);
    endtask

    initial begin
        amo           = '0;
        ac            = '0;
        d_request     = '0;
        i_translation = '0;
        i_fetch       = '0;
        repeat (4) @(negedge clk);
        rst_n = 1;
        repeat (1024) @(negedge clk);
        read_both(A, OLD, 2);
        read_both(A, OLD, 0);
        backing = NEW;
        fork
            invalidate(0, A);
            begin
                // A return already owns the shared D tag write port after lookup.
                do
                @(posedge clk);
                while (dut.i_wt_dcache.i_wt_dcache_inval.rd_req_o !== 1 ||
                       dut.i_wt_dcache.i_wt_dcache_inval.rd_ack_i !== 1);
                @(negedge clk);
                force dut.i_wt_dcache.i_wt_dcache_missunit.mem_rtrn_vld_i = 1'b1;
                repeat (4) begin
                    @(posedge clk);
                    if (snoop.ac_ready !== 0 || dut.i_wt_dcache.i_wt_dcache_missunit.inv_req_i.vld !== 1)
                        $fatal(1, "D hit acknowledged while tag write port unavailable");
                end
                @(negedge clk);
                release dut.i_wt_dcache.i_wt_dcache_missunit.mem_rtrn_vld_i;
            end
        join
        invalidate(1, A);
        read_both(A, NEW, 2);
        read_both(A, NEW, 0);
        if (WIDE) begin : high_twins
            int previous;
            read_both(HIGH, high_backing, 2);
            read_both(A, NEW, 0);
            high_backing = 32'hbeefcafe;
            invalidate(0, HIGH);
            invalidate(1, HIGH);
            previous = num_ar;
            read_data(A, NEW);
            if (num_ar != previous) $fatal(1, "high D snoop invalidated low twin");
            read_both(HIGH, high_backing, 2);
            // The I$ invalidates this set in all ways, so its low twin misses too.
            read_both(A, NEW, 1);
        end
        stale_fill(0, B, 0);
        stale_fill(1, C, 1);
        // A new D miss behind the completed first phase must also be discarded
        // when it races the I half of the same external invalidation.
        stale_fill(0, C + 16, 1);
        translation_stall(C + 32);
        outstanding_store(C + 48);
        outstanding_lr(C + 64);
        coincident_allocation(C + 80);
        killed_fetch(C + 96);
        store_return_race(C + 112);
        $display(
            "PASS PA%0d native WT D/I hit, translation, kill, MSHR allocation, stale D/I refill, pending store/LR, completed store conflict, read transactions=%0d",
            esp_global_sv::GLOB_PHYS_ADDR_BITS, num_ar);
        $finish;
    end
    initial begin
        repeat (3000) @(posedge clk);
        $fatal(1, "timed out ar=%0d pending=%b d_req=%b i_req=%b ac=%b", num_ar, pending,
               d_request[0].data_req, i_fetch.req, ac.ac_valid);
    end
endmodule
