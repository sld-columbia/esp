// SPDX-License-Identifier: Apache-2.0
// Native DMA fenced completion at one DDR home. AXI returns B in AW order for
// the one shared master ID. Delay responses across both split and unrelated
// requests, and maintain the completion oracle outside the DUT.
`timescale 1ns / 1ps
module proxy_fence_tb #(
    parameter WIDTH = 48,
    parameter MULTI = 0
);
    import esp_global_sv::*;
    import noc2aximst_pkg::*;
    typedef logic [63:0] word_t;
    typedef logic [DMA_NOC_FLIT_SIZE-1:0] flit_t;
    localparam int MSG = DMA_NOC_WIDTH - 1 - 4 * GLOB_YX_WIDTH;
    localparam int FLAGS = MSG - 5 - 7;
    localparam word_t BASE = WIDTH == 48 ? 64'h8000_8000_0000 : 64'h8000_0000;
    // A, B and C exercise both coordinate fields and distinct source indices.
    localparam int A = 1, B = 4, C = 5;

    bit clk, rst, input_empty = 1, output_full, bvalid, rvalid;
    always #5 clk = !clk;
    flit_t input_flit, output_flit;
    wire pop, push, awvalid, wvalid, wlast, bready, arvalid, rready;
    wire [7:0] awlen;
    wire [WIDTH-1:0] awaddr;
    wire [1:0] awid, arid;
    bit [1:0] bid = 2, bresp, rid;
    noc2aximst #(
        .mst_index(2),
        .this_coh_flit_size(66),
        .native_dma_fence(1),
        .noc_xlen(4),
        .noc_ylen(2),
        .dma_multi_ot(MULTI)
    ) dut (
        .ACLK(clk),
        .ARESETn(rst),
        .local_x(4'd2),
        .local_y(4'd1),
        .dma_rcv_empty(input_empty),
        .dma_rcv_data_out(input_flit),
        .dma_rcv_rdreq(pop),
        .dma_snd_full(output_full),
        .dma_snd_data_in(output_flit),
        .dma_snd_wrreq(push),
        .coherence_req_empty(1'b1),
        .coherence_req_data_out('0),
        .coherence_rsp_snd_full(1'b0),
        .AW_READY(1'b1),
        .AW_VALID(awvalid),
        .AW_ADDR(awaddr),
        .AW_LEN(awlen),
        .AW_ID(awid),
        .W_READY(1'b1),
        .W_VALID(wvalid),
        .W_LAST(wlast),
        .B_ID(bid),
        .B_RESP(bresp),
        .B_VALID(bvalid),
        .B_READY(bready),
        .AR_READY(1'b1),
        .AR_VALID(arvalid),
        .AR_ID(arid),
        .R_VALID(rvalid),
        .R_READY(rready),
        .R_RESP(2'b00),
        .R_LAST(1'b1),
        .R_ID(rid),
        .R_DATA(64'h6378_1a92_bcf0_169a)
    );

    function automatic flit_t header(input int src, input logic [4:0] op, input logic [1:0] pre);
        flit_t f = '0;
        f[DMA_NOC_WIDTH+:2]                               = pre;
        f[DMA_NOC_WIDTH-1-:GLOB_YX_WIDTH]                 = src / 4;
        f[DMA_NOC_WIDTH-1-GLOB_YX_WIDTH-:GLOB_YX_WIDTH]   = src % 4;
        f[DMA_NOC_WIDTH-1-2*GLOB_YX_WIDTH-:GLOB_YX_WIDTH] = 1;
        f[DMA_NOC_WIDTH-1-3*GLOB_YX_WIDTH-:GLOB_YX_WIDTH] = 2;
        f[MSG-:5]                                         = op;
        return f;
    endfunction

    task automatic send_flit(input flit_t f);
        input_flit  = f;
        input_empty = 0;
        do @(posedge clk); while (!pop);
        @(negedge clk);
        input_empty = 1;
    endtask
    task automatic write_packet(input int src, input word_t addr, input int n);
        send_flit(header(src, DMA_FROM_DEV, PREAMBLE_HEADER));
        send_flit({PREAMBLE_BODY, addr});
        send_flit({PREAMBLE_BODY, 64'(n)});
        for (int j = 0; j < n; j++)
            send_flit({j + 1 == n ? PREAMBLE_TAIL : PREAMBLE_BODY, 64'(j + 1)});
    endtask
    task automatic marker(input int src);
        send_flit(header(src, DMA_FENCE_REQ, PREAMBLE_1FLIT));
    endtask
    task automatic send_b(input logic [1:0] result, input logic [1:0] id = 2);
        bid    = id;
        bresp  = result;
        bvalid = 1;
        do @(posedge clk); while (!bready);
        @(negedge clk);
        bvalid = 0;
    endtask

    int aw_seen = 0, w_beats = 0, w_bursts = 0, ack_seen = 0, ar_seen = 0, read_flits = 0;
    bit expect_read;
    int expected_source[5] = '{B, A, C, A, B};
    bit expected_error [5] = '{0, 1, 1, 0, 0};
    always @(posedge clk)
        if (rst) begin
            if (awvalid) begin
                if (awid !== 2) $fatal(1, "unexpected AWID");
                if (aw_seen == 0 && (awaddr != BASE + 4088 || awlen != 0))
                    $fatal(1, "bad first split burst");
                if (aw_seen == 1 && (awaddr != BASE + 4096 || awlen != 255))
                    $fatal(1, "bad 256-beat continuation");
                if (aw_seen == 2 && (awaddr != BASE + 6144 || awlen != 0))
                    $fatal(1, "bad final continuation");
                aw_seen <= aw_seen + 1;
            end
            if (wvalid) begin
                w_beats <= w_beats + 1;
                if (wlast) w_bursts <= w_bursts + 1;
            end
            if (arvalid) begin
                rid     <= arid;
                ar_seen <= ar_seen + 1;
            end
            if (push) begin
                if (output_full) $fatal(1, "pushed into a full response FIFO");
                if (output_flit[DMA_NOC_WIDTH+:2] == PREAMBLE_1FLIT) begin
                    if (ack_seen>=5 || output_flit[MSG -: 5]!==DMA_FENCE_ACK ||
            output_flit[DMA_NOC_WIDTH-1 -: GLOB_YX_WIDTH]!==1 ||
            output_flit[DMA_NOC_WIDTH-1-GLOB_YX_WIDTH -: GLOB_YX_WIDTH]!==2 ||
            output_flit[DMA_NOC_WIDTH-1-2*GLOB_YX_WIDTH -: GLOB_YX_WIDTH]!==expected_source[ack_seen]/4 ||
            output_flit[DMA_NOC_WIDTH-1-3*GLOB_YX_WIDTH -: GLOB_YX_WIDTH]!==expected_source[ack_seen]%4 ||
            output_flit[FLAGS+:8]!==8'(expected_error[ack_seen]))
                        $fatal(1, "bad ACK index %0d, flit %h", ack_seen, output_flit);
                    if (expect_read && read_flits != 2)
                        $fatal(1, "marker interleaved into an older read response");
                    ack_seen <= ack_seen + 1;
                end else begin
                    if (!expect_read ||
            (read_flits==0 && output_flit[DMA_NOC_WIDTH+:2]!==PREAMBLE_HEADER) ||
            (read_flits==1 && output_flit!=={PREAMBLE_TAIL,64'h6378_1a92_bcf0_169a}) ||
            read_flits>=2)
                        $fatal(1, "unexpected extra/fragmented read response");
                    read_flits <= read_flits + 1;
                end
            end
        end

    initial begin
        if (DMA_NOC_WIDTH != 64 || GLOB_PHYS_ADDR_BITS != WIDTH) $fatal(1, "wrong fixture");
        repeat (4) @(negedge clk);
        rst = 1;
        write_packet(A, BASE + 4088, 258);
        write_packet(B, BASE, 1);
        write_packet(C, BASE + 8, 1);
        write_packet(B, BASE + 16, 1);
        write_packet(C, BASE + 24, 1);
        write_packet(B, BASE + 32, 1);
        fork
            begin
                write_packet(A, BASE + 40, 1);
                marker(B);
                marker(A);
                marker(C);
                marker(A);
            end
            begin
                wait (w_bursts == 8);
                repeat (12) @(negedge clk);
                if (aw_seen != 8 || w_beats != 263 || ack_seen != 0)
                    $fatal(1, "ninth AW exceeded credit limit");
                // An unrelated response cannot release a write credit or charge an error.
                send_b(2'b11, 1);
                repeat (4) @(negedge clk);
                if (aw_seen != 8 || ack_seen != 0) $fatal(1, "wrong BID released a write");
                send_b(0);
                wait (w_bursts == 9);
                @(negedge clk);
                send_b(2'b10);
                send_b(0);
                send_b(0);
                send_b(2'b11);
                send_b(0);
                send_b(0);
                send_b(0);
                repeat (8) @(negedge clk);
                if (ack_seen != 0) $fatal(1, "marker preceded the last B");
                output_full = 1;
                send_b(0);
                repeat (5) @(negedge clk);
                if (ack_seen != 0) $fatal(1, "lost backpressure");
                output_full = 0;
            end
        join
        wait (ack_seen == 4);
        @(negedge clk);
        // A later marker must share its output FIFO safely with a pending read,
        // including when the independent multi-outstanding response FSM owns it.
        expect_read = 1;
        send_flit(header(B, DMA_TO_DEV, PREAMBLE_HEADER));
        send_flit({PREAMBLE_BODY, BASE});
        send_flit({PREAMBLE_TAIL, 64'd1});
        fork
            marker(B);
            begin
                wait (ar_seen == 1);
                repeat (8) @(negedge clk);
                if (ack_seen != 4) $fatal(1, "early marker during read");
                rvalid = 1;
                do @(posedge clk); while (!rready);
                @(negedge clk);
                rvalid = 0;
            end
        join
        wait (ack_seen == 5);
        repeat (5) @(negedge clk);
        if (aw_seen != 9 || w_bursts != 9 || w_beats != 264 || ar_seen != 1 || read_flits != 2)
            $fatal(1, "incomplete scoreboard");
        $display("PASS terminal-fence PA%0d multi=%0d 9 AW 264 W 3 sources 5 ACK", WIDTH, MULTI);
        $finish;
    end
    initial begin
        #30000;
        $fatal(1, "timeout AW=%0d W=%0d ACK=%0d AR=%0d read=%0d", aw_seen, w_beats, ack_seen,
               ar_seen, read_flits);
    end
endmodule
