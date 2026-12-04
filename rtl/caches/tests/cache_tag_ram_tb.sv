// SPDX-License-Identifier: Apache-2.0
`timescale 1ns / 1ps
`include "cache_consts.svh"
`include "cache_types.svh"

module cache_tag_ram_tb;
    logic clk = 0;
    always #5 clk = ~clk;
    logic l2_we = 0, llc_we = 0;
    l2_set_t l2_set;
    llc_set_t llc_set;
    l2_way_t l2_way;
    llc_way_t llc_way;
    l2_tag_t l2_input;
    llc_tag_t llc_input;
    wire [`L2_TAG_BITS-1:0] l2_tags [`L2_NUM_PORTS];
    wire [`LLC_TAG_BITS-1:0] llc_tags [`LLC_NUM_PORTS];

    l2_localmem l2 (.clk(clk), .rst(1'b1), .rd_en(1'b1), .wr_en_line(1'b0),
        .wr_en_state(1'b0), .wr_en_evict_way(1'b0), .wr_rst(1'b0),
        .wr_en_put_reqs(l2_we), .set_in(l2_set), .way(l2_way),
        .wr_data_line(line_t'(0)), .wr_data_tag(l2_input), .wr_data_hprot(hprot_t'(0)),
        .wr_data_evict_way(l2_way_t'(0)), .wr_data_state(state_t'(0)), .rd_data_tag(l2_tags));

    llc_localmem llc (.clk(clk), .rst(1'b1), .rd_en(1'b1), .wr_en(llc_we),
        .wr_en_evict_way(1'b0), .wr_rst_flush({`LLC_NUM_PORTS{1'b0}}),
        .wr_data_dirty_bit(1'b0), .set_in(llc_set), .way(llc_way),
        .wr_data_line(line_t'(0)), .wr_data_tag(llc_input), .wr_data_sharers(sharers_t'(0)),
        .wr_data_owner(owner_t'(0)), .wr_data_hprot(hprot_t'(0)),
        .wr_data_evict_way(llc_way_t'(0)), .wr_data_state(llc_state_t'(0)), .rd_data_tag(llc_tags));

    // Way 0/1 differ only at the highest implemented PA bit. Other ways
    // exercise mixed patterns across byte lanes, including physical bit 32.
    function automatic addr_t address(input int row, input int way, input int sets);
        addr_t a, line_index_mask;
        a = addr_t'(48'h0000_4567_0000);
        if (way >= 2) a = a ^ (addr_t'(48'h39b7_a5cb_0000) * (way / 2));
        if (way % 2) a[`ADDR_BITS-1] = ~a[`ADDR_BITS-1];
        if (row == 1) a = a ^ addr_t'(48'h70c5_25a8_0000);
        line_index_mask = addr_t'(sets * (`BITS_PER_LINE / 8) - 1);
        // Address the first and the last set. With 2048 sets they reside in different tag banks.
        return (a & ~line_index_mask) | addr_t'((row ? sets - 1 : 0) * (`BITS_PER_LINE / 8));
    endfunction

    initial begin
        repeat (20) @(negedge clk);
        for (int row = 0; row < 2; row++) begin
            for (int way = 0; way < `L2_NUM_PORTS || way < `LLC_NUM_PORTS; way++) begin
                @(negedge clk);
                l2_set = row ? l2_set_t'('1) : '0;
                llc_set = row ? llc_set_t'('1) : '0;
                l2_way = l2_way_t'(way);
                llc_way = llc_way_t'(way);
                l2_we = way < `L2_NUM_PORTS;
                llc_we = way < `LLC_NUM_PORTS;
                l2_input = address(row, way, `L2_SETS) >> (`OFFSET_BITS + `L2_SET_BITS);
                llc_input = address(row, way, `LLC_SETS) >> (`OFFSET_BITS + `LLC_SET_BITS);
            end
        end
        @(negedge clk);
        l2_we = 0;
        llc_we = 0;
        for (int row = 0; row < 2; row++) begin
            l2_set = row ? l2_set_t'('1) : '0;
            llc_set = row ? llc_set_t'('1) : '0;
            @(posedge clk);
            #2;
            for (int way = 0; way < `L2_NUM_PORTS; way++) begin
                if ({l2_tags[way], l2_set, {`OFFSET_BITS{1'b0}}} !== address(row, way, `L2_SETS))
                    $fatal(1, "L2 PA%0d row=%0d way=%0d tag=%h expected PA=%h",
                           `ADDR_BITS, row, way, l2_tags[way], address(row, way, `L2_SETS));
            end
            for (int way = 0; way < `LLC_NUM_PORTS; way++) begin
                if ({llc_tags[way], llc_set, {`OFFSET_BITS{1'b0}}} !== address(row, way, `LLC_SETS))
                    $fatal(1, "LLC PA%0d row=%0d way=%0d tag=%h expected PA=%h",
                           `ADDR_BITS, row, way, llc_tags[way], address(row, way, `LLC_SETS));
            end
            @(negedge clk);
        end
        $display("PASS cache tag RAM PA%0d L2 %0d sets x %0d ways, LLC %0d sets x %0d ways; pairs %h %h",
                 `ADDR_BITS, `L2_SETS, `L2_NUM_PORTS, `LLC_SETS, `LLC_NUM_PORTS,
                 address(0,0,`LLC_SETS), address(0,1,`LLC_SETS));
        $finish;
    end
endmodule
