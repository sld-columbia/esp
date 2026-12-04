// SPDX-License-Identifier: Apache-2.0
// Two real ESP private caches and the shared directory, joined at their
// native cache message ports by independent lossless queues.
`timescale 1ns/1ps
`include "cache_consts.svh"
`include "cache_types.svh"
module coherent_cache_tb #(parameter WIDTH=48);
  localparam addr_t LOW = 'h80001010;
  localparam addr_t HIGH = LOW ^ (addr_t'(1) << (WIDTH == 48 ? 47 : 28));
  localparam int FILLERS = 2 * `LLC_WAYS;
  localparam int WALK_BASE = FILLERS + 2;
  localparam int WALK_COUNT = WIDTH == 48 ? 15 : 0;
  localparam addr_t OTHER_SET = LOW + (`BITS_PER_LINE/8);
  localparam line_t OTHER_DATA = 128'h2927ba759ff8b254_12a9114c7acdd301;
  // Bits 32..46 each select another same-set line. HIGH covers bit 47.
  function automatic addr_t walking_addr(input int i);
    return LOW ^ (addr_t'(1) << (32+i));
  endfunction
  localparam line_t LOW_START = 128'h7017_2204_3344_5566_0132_4576_98ab_cdef;
  localparam line_t HIGH_START = 128'h1032_5476_89ab_cdef_aabd_1204_3376_5589;
  localparam word_t A = 64'hfa12_3918_cdef_4537, B = 64'hbc61_9273_e587_3489, C = 64'hd70a_8b53_164c_fe29;

  function automatic addr_t filler_addr(input int i);
    return LOW + addr_t'((i+1) * `LLC_SETS * (`BITS_PER_LINE/8));
  endfunction
  function automatic line_t initial_line(input int i);
    return {64'h5136_4123_5176_6389 ^ 64'(i), 64'h9cdd_7743_1239_86ba + 64'(i)};
  endfunction
  function automatic int slot(input line_addr_t a);
    if (a === LOW[`LINE_RANGE_HI:`LINE_RANGE_LO]) return 0;
    if (a === HIGH[`LINE_RANGE_HI:`LINE_RANGE_LO]) return 1;
    if (a === line_addr_t'(OTHER_SET>>`OFFSET_BITS)) return WALK_BASE+WALK_COUNT;
    for (int i=0; i<FILLERS; i++) if (a === line_addr_t'(filler_addr(i)>>`OFFSET_BITS)) return i+2;
    for (int i=0; i<WALK_COUNT; i++)
      if (a === line_addr_t'(walking_addr(i)>>`OFFSET_BITS)) return WALK_BASE+i;
    $fatal(1, "unexpected system line address %h", a);
    return -1;
  endfunction

  typedef struct packed {
    mix_msg_t msg;
    line_addr_t addr;
    line_t line;
    cache_id_t id;
    invack_cnt_t acks;
    logic [1:0] prot;
  } packet_t;
  // 0 = LLC requests, 1/2 = forwards to each L2, 3/4 = replies to each
  // L2, 5 = private-cache replies to the LLC directory.
  packet_t fifo[6][256], item[6];
  int head[6], tail[6];
  logic [5:0] valid='0, ready;
  logic [1:0] private_flush_valid='0, private_flush_ready, private_flush_done;
  task automatic enqueue(input int ch, input packet_t entry);
    if (tail[ch] >= 256) $fatal(1, "queue overflow");
    fifo[ch][tail[ch]] = entry;
    tail[ch]++;
  endtask

  bit clk, rst;
  bit stall_links, hold_cpu0_data, hold_req0;
  logic [3:0] cycle=0;
  always @(posedge clk) cycle <= cycle+1'b1;
  wire [1:0] req_sink_ready = {1'b1,!hold_req0} & (stall_links ? {cycle[1],cycle[2]} : 2'b11);
  wire [1:0] rsp_sink_ready = stall_links ? {cycle[2],cycle[1]} : 2'b11;
  wire fwd_sink_ready = !stall_links || cycle[2];
  wire home_rsp_sink_ready = !stall_links || cycle[1];
  wire dma_rsp_sink_ready = !stall_links || cycle[0];
  int held_forwards, held_responses;

  always #5 clk = !clk;
  logic [1:0] invalidate_ready='1;
  bit [1:0] victim_retired;
  logic [1:0] cpu_valid='0, cpu_ready, req_valid, rsp_valid, rd_valid, inv_valid;
  cpu_msg_t cpu_msg[2];
  addr_t cpu_addr[2], inv_addr[2];
  word_t cpu_word[2];
  coh_msg_t req_msg[2], rsp_msg[2];
  logic [1:0] req_prot[2], rsp_is_peer[2];
  line_addr_t req_addr[2], rsp_addr[2];
  line_t req_data[2], rsp_data[2], rd_line[2], last_read[2];
  cache_id_t rsp_id[2];
  int reads[2];
  for (genvar n=0; n<2; n++) begin : node
    assert property (@(posedge clk) disable iff (!rst)
      inv_valid[n] && !invalidate_ready[n] |=> inv_valid[n] && $stable(inv_addr[n]))
      else $fatal(1,"private invalidation changed while retirement was blocked");
    l2_rtl_top private_cache(
      .clk(clk), .rst(rst), .l2_cpu_req_valid(cpu_valid[n]), .l2_cpu_req_ready(cpu_ready[n]),
      .l2_cpu_req_data_cpu_msg(cpu_msg[n]), .l2_cpu_req_data_hsize(3'd3),
      .l2_cpu_req_data_hprot(2'd1), .l2_cpu_req_data_addr(cpu_addr[n]),
      .l2_cpu_req_data_word(cpu_word[n]), .l2_cpu_req_data_amo('0),
      .l2_fwd_in_valid(valid[1+n]), .l2_fwd_in_ready(ready[1+n]), .l2_fwd_in_data_coh_msg(item[1+n].msg),
      .l2_fwd_in_data_addr(item[1+n].addr), .l2_fwd_in_data_req_id(item[1+n].id),
      .l2_rsp_in_valid(valid[3+n]), .l2_rsp_in_ready(ready[3+n]), .l2_rsp_in_data_coh_msg(coh_msg_t'(item[3+n].msg)),
      .l2_rsp_in_data_addr(item[3+n].addr), .l2_rsp_in_data_line(item[3+n].line),
      .l2_rsp_in_data_invack_cnt(item[3+n].acks),
      .l2_req_out_ready(req_sink_ready[n]), .l2_req_out_valid(req_valid[n]), .l2_req_out_data_coh_msg(req_msg[n]),
      .l2_req_out_data_hprot(req_prot[n]), .l2_req_out_data_addr(req_addr[n]), .l2_req_out_data_line(req_data[n]),
      .l2_rsp_out_ready(rsp_sink_ready[n]), .l2_rsp_out_valid(rsp_valid[n]), .l2_rsp_out_data_coh_msg(rsp_msg[n]),
      .l2_rsp_out_data_req_id(rsp_id[n]), .l2_rsp_out_data_to_req(rsp_is_peer[n]),
      .l2_rsp_out_data_addr(rsp_addr[n]), .l2_rsp_out_data_line(rsp_data[n]),
      .l2_rd_rsp_ready(1'b1), .l2_rd_rsp_valid(rd_valid[n]), .l2_rd_rsp_data_line(rd_line[n]),
      .l2_flush_valid(private_flush_valid[n]), .l2_flush_data(1'b1),
      .l2_flush_ready(private_flush_ready[n]), .flush_done(private_flush_done[n]), .l2_inval_ready(invalidate_ready[n]),
      .l2_inval_valid(inv_valid[n]), .l2_inval_data_addr(inv_addr[n]),
      .l2_stats_ready(1'b1), .l2_bresp_ready(1'b1));
  end

  logic dma_valid=0, dma_ready, dma_reply;
  bit hold_putacks, hold_owner, hold_sharers, hold_private_request, defer_owner;
  packet_t deferred_owner[8];
  int deferred_count, peer_acks[2], retirements[2];
  int fence_replies, private_flushes;
  mix_msg_t dma_msg;
  coh_msg_t dma_reply_msg;
  line_addr_t dma_addr, dma_reply_addr;
  line_t dma_data, dma_reply_data, expected_dma;
  invack_cnt_t dma_info;
  llc_coh_dev_id_t dma_reply_id;
  dma_word_offset_t dma_offset;
  dma_word_offset_t write_words_minus_one = dma_word_offset_t'(`DMA_WORDS_PER_LINE-1);
  int dma_replies, dma_recall, dma_return, dma_shared_inv[2];
  logic home_rsp, home_fwd, mem_req, mem_write, mem_ready, mem_valid=0;
  logic cmd_valid=0, cmd, cmd_ready, cmd_done;
  line_addr_t home_rsp_addr, home_fwd_addr, mem_addr;
  coh_msg_t home_rsp_msg;
  mix_msg_t home_fwd_msg;
  cache_id_t home_rsp_id, home_fwd_dest, home_fwd_req;
  invack_cnt_t home_acks;
  line_t home_rsp_data, mem_out, mem_in;
  llc_rtl_top directory(
    .clk(clk), .rst(rst),
    .llc_req_in_valid(valid[0]), .llc_req_in_ready(ready[0]), .llc_req_in_data_coh_msg(item[0].msg),
    .llc_req_in_data_addr(item[0].addr), .llc_req_in_data_line(item[0].line),
    .llc_req_in_data_hprot(item[0].prot), .llc_req_in_data_req_id(item[0].id),
    .llc_req_in_data_word_offset('0), .llc_req_in_data_valid_words('0),
    .llc_rsp_in_valid(valid[5]), .llc_rsp_in_ready(ready[5]), .llc_rsp_in_data_coh_msg(coh_msg_t'(item[5].msg)),
    .llc_rsp_in_data_addr(item[5].addr), .llc_rsp_in_data_line(item[5].line), .llc_rsp_in_data_req_id(item[5].id),
    .llc_dma_req_in_valid(dma_valid), .llc_dma_req_in_ready(dma_ready), .llc_dma_req_in_data_coh_msg(dma_msg),
    .llc_dma_req_in_data_hprot(2'b01), .llc_dma_req_in_data_addr(dma_addr), .llc_dma_req_in_data_line(dma_data),
    .llc_dma_req_in_data_req_id(llc_coh_dev_id_t'(5)), .llc_dma_req_in_data_word_offset('0),
    .llc_dma_req_in_data_valid_words(write_words_minus_one),
    .llc_dma_rsp_out_ready(dma_rsp_sink_ready), .llc_dma_rsp_out_valid(dma_reply), .llc_dma_rsp_out_data_coh_msg(dma_reply_msg),
    .llc_dma_rsp_out_data_addr(dma_reply_addr), .llc_dma_rsp_out_data_line(dma_reply_data),
    .llc_dma_rsp_out_data_req_id(dma_reply_id), .llc_dma_rsp_out_data_invack_cnt(dma_info),
    .llc_dma_rsp_out_data_word_offset(dma_offset),
    .llc_mem_rsp_valid(mem_valid), .llc_mem_rsp_ready(mem_ready), .llc_mem_rsp_data_line(mem_in),
    .llc_mem_req_ready(1'b1), .llc_mem_req_valid(mem_req), .llc_mem_req_data_hwrite(mem_write),
    .llc_mem_req_data_addr(mem_addr), .llc_mem_req_data_line(mem_out),
    .llc_fwd_out_ready(fwd_sink_ready), .llc_fwd_out_valid(home_fwd), .llc_fwd_out_data_coh_msg(home_fwd_msg),
    .llc_fwd_out_data_addr(home_fwd_addr), .llc_fwd_out_data_req_id(home_fwd_req), .llc_fwd_out_data_dest_id(home_fwd_dest),
    .llc_rsp_out_ready(home_rsp_sink_ready), .llc_rsp_out_valid(home_rsp), .llc_rsp_out_data_coh_msg(home_rsp_msg),
    .llc_rsp_out_data_req_id(home_rsp_id), .llc_rsp_out_data_addr(home_rsp_addr),
    .llc_rsp_out_data_line(home_rsp_data), .llc_rsp_out_data_invack_cnt(home_acks),
    .llc_rst_tb_valid(cmd_valid), .llc_rst_tb_data(cmd), .llc_rst_tb_ready(cmd_ready),
    .llc_rst_tb_done_ready(1'b1), .llc_rst_tb_done_valid(cmd_done), .llc_stats_ready(1'b1));

  line_t ram[WALK_BASE+WALK_COUNT+1], read_fifo[128];
  int read_in, read_out, commands, stage, fwd_gets[2], invalidated, acked, peer_data[2], putm, wb;
  int fills[WALK_BASE+WALK_COUNT+1];
  bit verbose;
  always @(negedge clk) if (rst) begin
    for (int ch=0; ch<6; ch++) begin
      valid[ch] = head[ch] < tail[ch];
      if (hold_putacks && ((`CACHE_DMA_FENCE && ch == 1) || (!`CACHE_DMA_FENCE && ch == 3)))
        valid[ch] = 0;
      if (hold_owner && ch == 5) valid[ch] = 0;
      if (hold_cpu0_data && ch == 3 && valid[ch] &&
          fifo[ch][head[ch]].addr == line_addr_t'(OTHER_SET>>`OFFSET_BITS)) valid[ch] = 0;
      if (hold_private_request && ch == 0 && valid[ch] &&
          fifo[ch][head[ch]].addr == line_addr_t'(HIGH>>`OFFSET_BITS))
        valid[ch] = 0;
      if (hold_sharers && (ch == 1 || ch == 2)) valid[ch] = 0;
      item[ch] = valid[ch] ? fifo[ch][head[ch]] : '0;
    end
    mem_valid = read_out < read_in;
    mem_in = mem_valid ? read_fifo[read_out] : '0;
  end
  always @(posedge clk) if (rst) begin
    if (cmd_done) commands++;
    if (private_flush_done[0]) private_flushes++;
    if (dma_reply && dma_rsp_sink_ready && dma_reply_msg == `LLC_DMA_FENCE_ACK) begin
      if (dma_reply_id !== 5) $fatal(1,"fence returned to wrong origin");
      fence_replies++;
    end else if (dma_reply && dma_rsp_sink_ready) begin
      if (dma_reply_msg !== `RSP_DATA_DMA || dma_reply_addr !== dma_addr || dma_reply_data !== expected_dma ||
          dma_reply_id !== 5 || dma_offset !== 0 || dma_info !== invack_cnt_t'(2*`DMA_WORDS_PER_LINE-1))
        $fatal(1,"bad coherent DMA completion stage=%d line=%h data=%h info=%h",stage,dma_reply_addr,dma_reply_data,dma_info);
      dma_replies++;
    end
    for (int ch=0; ch<6; ch++) if (valid[ch] && ready[ch]) head[ch]++;
    if (mem_valid && mem_ready) read_out++;
    if (mem_req) begin
      int s;
      s = slot(mem_addr);
      if (verbose) $display("mem writes=%b line=%h",mem_write,mem_addr);
      if (mem_write) begin
        if (stage == 31) begin
          // Returned owner DATA conservatively dirties the LLC line.
          if (mem_out !== ram[s] || (!fills[4] && (s != 0 || victim_retired != 2'b11)))
            $fatal(1,"directory victim write before retirement or with incorrect data");
        end else if (s != 1 || stage < 8 || mem_out !== (stage >= 12 ? {C,A} : {B,C}))
          $fatal(1,"unexpected backing write slot=%d data=%h stage=%d",s,mem_out,stage);
        wb++;
        ram[s] = mem_out;
      end else begin
        if (read_in >= 128) $fatal(1, "memory response queue overflow");
        read_fifo[read_in++] = ram[s];
        fills[s]++;
      end
    end
    for (int n=0; n<2; n++) begin
      if (rd_valid[n]) begin last_read[n]=rd_line[n]; reads[n]++; end
      if (req_valid[n] && req_sink_ready[n]) begin
        if (verbose) $display("L2 %d req %h line=%h",n,req_msg[n],req_addr[n]);
        enqueue(0, '{mix_msg_t'(req_msg[n]), req_addr[n], req_data[n], cache_id_t'(n), '0, req_prot[n]});
        if (stage==8 && req_msg[n] == `REQ_PUTM && req_addr[n] == line_addr_t'(HIGH>>`OFFSET_BITS)) begin
          if (n != 1 || stage < 8 || req_data[n] !== {B,C}) $fatal(1,"wrong dirty replacement %h",req_data[n]);
          putm++;
        end
      end
      if (rsp_valid[n] && rsp_sink_ready[n]) begin
        int ch;
        ch = rsp_is_peer[n][0] ? 3+int'(rsp_id[n]) : 5;
        if (ch > 5 || (rsp_is_peer[n][0] && rsp_id[n] >= 2)) $fatal(1,"bad peer ID");
        if (verbose) $display("L2 %d rsp %h line=%h ch=%d data=%h",n,rsp_msg[n],rsp_addr[n],ch,rsp_data[n]);
        if (defer_owner && ch==5 && n==0) begin
          if (deferred_count>=8) $fatal(1,"deferred owner queue overflow");
          deferred_owner[deferred_count]='{mix_msg_t'(rsp_msg[n]),rsp_addr[n],rsp_data[n],cache_id_t'(n),'0,'0};
          deferred_count++;
        end else enqueue(ch, '{mix_msg_t'(rsp_msg[n]), rsp_addr[n], rsp_data[n], cache_id_t'(n), '0, '0});
        if (ch==5 && rsp_msg[n]==`RSP_INVACK && rsp_addr[n]==line_addr_t'(HIGH>>`OFFSET_BITS))
          peer_acks[n]++;
        if (stage == 7 && n == 1 && rsp_is_peer[n][0] == 0 && rsp_msg[n] == `RSP_DATA &&
            rsp_addr[n] == line_addr_t'(HIGH>>`OFFSET_BITS) && rsp_data[n] == {B,C})
          dma_return++;
        if (rsp_addr[n] == line_addr_t'(HIGH>>`OFFSET_BITS) && rsp_is_peer[n][0]) begin
          if (rsp_msg[n] == `RSP_DATA && stage inside {4,6}) begin
            if (n == (stage==4 ? 1 : 0) || rsp_id[n] == n || rsp_data[n] !== (stage==4 ? {HIGH_START[127:64],A} : {B,A}))
              $fatal(1,"incorrect owner-supplied high line %h",rsp_data[n]);
            peer_data[n]++;
          end
          if (rsp_msg[n] == `RSP_INVACK && n == 0 && rsp_id[n] == 1) acked++;
        end
      end
      if (stage==31 && inv_valid[n] && invalidate_ready[n] && inv_addr[n]==LOW) victim_retired[n]=1;
      if (inv_valid[n] && invalidate_ready[n] && inv_addr[n]==HIGH) retirements[n]++;
      if (inv_valid[n] && invalidate_ready[n] && n == 0 && inv_addr[n] == HIGH) invalidated++;
    end
    if (home_fwd && !fwd_sink_ready) held_forwards++;
    if (|(rsp_valid & ~rsp_sink_ready)) held_responses++;
    if (home_fwd && fwd_sink_ready) begin
      if (home_fwd_dest >= 2) $fatal(1, "LLC forward to unknown private cache");
      if (verbose) $display("LLC fwd %h line=%h dest=%d req=%d",home_fwd_msg,home_fwd_addr,home_fwd_dest,home_fwd_req);
      enqueue(1+int'(home_fwd_dest), '{home_fwd_msg, home_fwd_addr, '0, home_fwd_req, '0, '0});
      if (home_fwd_addr == line_addr_t'(HIGH>>`OFFSET_BITS) && home_fwd_msg == `FWD_GETM_LLC &&
          stage == 7 && home_fwd_dest == 1) dma_recall++;
      if (home_fwd_addr == line_addr_t'(HIGH>>`OFFSET_BITS) && home_fwd_msg == `FWD_INV_LLC && stage == 11)
        dma_shared_inv[home_fwd_dest]++;
      if (home_fwd_addr == line_addr_t'(HIGH>>`OFFSET_BITS) && home_fwd_msg == `FWD_GETS && home_fwd_dest != home_fwd_req)
        fwd_gets[home_fwd_dest]++;
    end
    if (home_rsp && home_rsp_sink_ready) begin
      if (home_rsp_id >= 2) $fatal(1,"LLC response to unknown private cache");
      enqueue(3+int'(home_rsp_id), '{mix_msg_t'(home_rsp_msg), home_rsp_addr, home_rsp_data, '0, home_acks, '0});
    end
  end

  // Use the LLC's native request sideband. DMA length counts 32-bit words.
  task automatic dma(input bit write, input addr_t a, input line_t data);
    int before_reply = dma_replies;
    dma_msg = write ? `REQ_DMA_WRITE_BURST : `REQ_DMA_READ_BURST;
    dma_addr = line_addr_t'(a >> `OFFSET_BITS);
    dma_data = write ? data : '0;
    if (!write) dma_data[`BITS_PER_LINE-1 -: `ADDR_BITS] = `DMA_WORDS_PER_LINE;
    expected_dma=data;
    dma_valid=1;
    do @(posedge clk); while (!dma_ready);
    @(negedge clk); dma_valid=0;
    if (!write) begin wait (dma_replies == before_reply+1); @(negedge clk); end
  endtask

  task automatic issue_fence;
    dma_msg = `LLC_DMA_FENCE_REQ;
    dma_addr = '1; // A fence must not initiate an access to this invalid address.
    dma_valid = 1;
    do @(posedge clk); while (!dma_ready);
    @(negedge clk); dma_valid = 0;
  endtask

  task automatic command(input bit flush);
    int before_cmd = commands;
    cmd = flush; cmd_valid=1;
    do @(posedge clk); while (!cmd_ready);
    @(negedge clk); cmd_valid=0;
    wait (commands > before_cmd); @(negedge clk);
  endtask
  task automatic cpu(input int n, input bit write, input addr_t a, input word_t data, input line_t expected);
    int before_read = reads[n];
    cpu_addr[n]=a; cpu_word[n]=data; cpu_msg[n]=write ? `WRITE : `READ; cpu_valid[n]=1;
    do @(posedge clk); while (!cpu_ready[n]);
    @(negedge clk); cpu_valid[n]=0;
    if (!write) begin
      wait(reads[n] > before_read);
      if (last_read[n] !== expected) $fatal(1,"L2 %0d read %h expected %h got %h stage %0d",n,a,expected,last_read[n],stage);
      @(negedge clk);
    end
  endtask

  initial begin
    if (WIDTH != `ADDR_BITS || (!$test$plusargs("sublines") && `BITS_PER_LINE != 128) || `BITS_PER_WORD != 64) $fatal(1,"wrong fixture");
    verbose = $test$plusargs("trace");
    stall_links = $test$plusargs("shared-fence") || $test$plusargs("directory-evict") ||
                  $test$plusargs("owner-order");
    ram[0]=LOW_START; ram[1]=HIGH_START; ram[WALK_BASE+WALK_COUNT]=OTHER_DATA;
    for (int i=0; i<FILLERS; i++) ram[i+2]=initial_line(i);
    for (int i=0; i<WALK_COUNT; i++) ram[WALK_BASE+i]=initial_line(WALK_BASE+i);
    repeat (24) @(negedge clk);
    rst=1;
    @(negedge clk);
    command(0);
    if ($test$plusargs("sublines")) begin
      addr_t base = (HIGH >> `OFFSET_BITS) << `OFFSET_BITS;
      if (!(`NUM_INVALS inside {2,4})) $fatal(1,"wrong subline geometry");
      stage=32;
      cpu(0,0,base,0,HIGH_START); cpu(1,0,base,0,HIGH_START);
      invalidate_ready=0;
      dma(1,base,line_t'({C,A})); issue_fence();
      for (int n=0; n<2; n++) begin
        for (int i=0; i<`NUM_INVALS; i++) begin
          do @(negedge clk); while(!inv_valid[n]);
          repeat(3) @(negedge clk);
          if (fence_replies || inv_addr[n]!==base+16*i || !inv_valid[n])
            $fatal(1,"subline address or early completion peer=%d subline=%d",n,i);
          invalidate_ready[n]=1;
          @(negedge clk); invalidate_ready[n]=0;
        end
      end
      wait(fence_replies==1); @(negedge clk);
      invalidate_ready='1;
      cpu(0,0,base,0,line_t'({C,A})); cpu(1,0,base,0,line_t'({C,A}));
      $display("PASS coherent RTL PA%0d two peers retired each of %0d physical L1 sublines",WIDTH,`NUM_INVALS);
      $finish;
    end
    if ($test$plusargs("directory-evict")) begin
      if (`LLC_WAYS!=4 || `L2_WAYS<4) $fatal(1,"directory eviction fixture requires four LLC ways");
      stage=31;
      cpu(0,0,LOW,0,LOW_START); cpu(1,0,LOW,0,LOW_START);
      cpu(0,0,HIGH,0,HIGH_START); cpu(1,0,HIGH,0,HIGH_START);
      cpu(0,0,filler_addr(0),0,initial_line(0)); cpu(1,0,filler_addr(0),0,initial_line(0));
      // The fourth way is owned only by node 1. Node 0 still has a free
      // way for the fifth request, so its L2 cannot cause the eviction.
      cpu(1,0,filler_addr(1),0,initial_line(1));
      invalidate_ready=0;
      fork
        cpu(0,0,filler_addr(2),0,initial_line(2));
        begin
          wait(inv_valid==2'b11);
          if (inv_addr[0]!=LOW || inv_addr[1]!=LOW) $fatal(1,"wrong directory victim");
          repeat(15) @(negedge clk); invalidate_ready[1]=1;
          repeat(50) @(negedge clk); if(fills[4]) $fatal(1,"directory victim reused before final sharer retired");
          invalidate_ready[0]=1;
        end
      join
      if (fills[4]!=1) $fatal(1,"replacement did not fill new line");
      cpu(1,0,LOW,0,LOW_START); cpu(0,0,HIGH,0,HIGH_START);
      $display("PASS coherent RTL PA%0d ordinary LLC eviction retained victim until both peers retired",WIDTH);
      $finish;
    end
    if ($test$plusargs("forward-stall")) begin : forward_stall
      int before_read;
      line_addr_t victim;
      stage=32;
      // Fill one entire set while a different-set ISD can still be outstanding.
      for (int i=0; i<`L2_WAYS; i++) cpu(0,0,filler_addr(i),0,initial_line(i));
      before_read=reads[0];
      hold_cpu0_data=1;
      cpu_addr[0]=OTHER_SET; cpu_msg[0]=`READ; cpu_valid[0]=1;
      do @(posedge clk); while (!cpu_ready[0]);
      @(negedge clk); cpu_valid[0]=0;
      do @(negedge clk); while (tail[3]<=head[3] || fifo[3][head[3]].addr!=line_addr_t'(OTHER_SET>>`OFFSET_BITS));
      if (verbose) $display("held initial E grant to private 0");
      // The old response plane remains independent. A stale ordered ACK for
      // the exact live ISD tag also must not release its MSHR.
      enqueue(1,'{mix_msg_t'(`FWD_PUTACK),line_addr_t'(OTHER_SET>>`OFFSET_BITS),'0,0,'0,'0});
      cpu(1,1,OTHER_SET+8,B,0);
      do @(negedge clk); while (!node[0].private_cache.l2_u.fwd_stall);
      if (verbose) $display("older GETM is stalled in private 0");

      enqueue(2,'{mix_msg_t'(`FWD_PUTACK),line_addr_t'(OTHER_SET>>`OFFSET_BITS),'0,1,'0,'0});
      // A second CPU miss in the full set generates a real PUT and matching
      // home PUTACK. That ACK waits behind the genuinely stalled FWD_GETM.
      cpu_addr[0]=filler_addr(`L2_WAYS); cpu_msg[0]=`READ; cpu_valid[0]=1;
      do @(posedge clk); while (!cpu_ready[0]);
      @(negedge clk); cpu_valid[0]=0;
      do @(posedge clk); while (!(home_fwd && fwd_sink_ready && home_fwd_dest==0 && home_fwd_msg==`FWD_PUTACK));
      victim=home_fwd_addr;
      if (verbose) $display("ordered ACK queued for distinct victim %h",victim);
      @(negedge clk); hold_req0=1;
      repeat(25) @(negedge clk);
      if (!node[0].private_cache.l2_u.fwd_stall || reads[0]!=before_read ||
          node[0].private_cache.l2_u.reqs_cnt!=`N_REQS-2) $fatal(1,"stalled GETM or live evictions lost");
      hold_cpu0_data=0;
      wait(reads[0]==before_read+1);
      if(last_read[0]!==OTHER_DATA) $fatal(1,"wrong previously held ISD response");
      do @(negedge clk); while (!req_valid[0]);
      repeat(30) begin
        if(!req_valid[0] || req_sink_ready[0] || req_msg[0]!=`REQ_GETS ||
           req_addr[0]!=line_addr_t'(filler_addr(`L2_WAYS)>>`OFFSET_BITS))
          $fatal(1,"replacement after ordered ACK changed while request FIFO was full");
        @(negedge clk);
      end
      hold_req0=0;
      wait(reads[0]==before_read+2);
      if(last_read[0]!==initial_line(`L2_WAYS)) $fatal(1,"replacement returned wrong data");
      @(negedge clk); cpu(1,0,OTHER_SET,0,{B,OTHER_DATA[63:0]});
      cpu(0,0,OTHER_SET,0,{B,OTHER_DATA[63:0]});
      hold_req0=1;
      cpu(0,1,OTHER_SET+8,C,0);
      wait(req_valid[0] && req_msg[0]==`REQ_GETM);
      // The SMAD upgrade is active. A matched stale PUTACK cannot free it.
      enqueue(1,'{mix_msg_t'(`FWD_PUTACK),line_addr_t'(OTHER_SET>>`OFFSET_BITS),'0,0,'0,'0});
      repeat(25) @(negedge clk); hold_req0=0;
      cpu(0,0,OTHER_SET,0,{C,OTHER_DATA[63:0]});
      cpu(1,0,OTHER_SET,0,{C,OTHER_DATA[63:0]});
      enqueue(1,'{mix_msg_t'(`FWD_PUTACK),victim,'0,0,'0,'0});
      repeat(40) @(negedge clk);
      if(node[0].private_cache.l2_u.reqs_cnt!=`N_REQS || node[0].private_cache.l2_u.fwd_stall)
        $fatal(1,"stale victim ACK changed free slots or the forward never resumed");
      $display("PASS coherent RTL PA%0d stalled ownership forward before eviction ACK, held replacement GETS, rejected matching ISD/IMAD/SMAD and duplicate ACK",WIDTH);
      $finish;
    end
    if ($test$plusargs("owner-order")) begin : owner_order
      bit dirty, getm, saw_owner_data;
      line_t owner_line;
      int peer_tail, home_tail;
      dirty = !$test$plusargs("clean-owner");
      getm = $test$plusargs("getm");
      owner_line=dirty ? {B,A} : HIGH_START;
      stage=26;
      cpu(0,0,LOW,0,LOW_START); cpu(0,0,HIGH,0,HIGH_START);
      if (dirty) begin cpu(0,1,HIGH,A,0); cpu(0,1,HIGH+8,B,0); end
      cpu(0,0,HIGH,0,owner_line);
      hold_sharers=1;
      fork
        begin
          if (getm) cpu(1,1,HIGH,A,0);
          else cpu(1,0,HIGH,0,owner_line);
        end
        begin
          wait(tail[1]>head[1]);
          if (fifo[1][head[1]].msg!=(getm ? `FWD_GETM : `FWD_GETS) ||
              fifo[1][head[1]].addr != line_addr_t'(HIGH>>`OFFSET_BITS))
            $fatal(1,"did not hold the earlier forward to the evicting owner");
          private_flush_valid[0]=1;
          do @(posedge clk); while(!private_flush_ready[0]);
          @(negedge clk); private_flush_valid[0]=0;
          // A different DMA line can complete while the owner's forward is blocked.
          dma(0,filler_addr(0),initial_line(0));
          repeat(20*`L2_SETS*`L2_WAYS) @(negedge clk);
          if (private_flushes || tail[1]-head[1] != 3)
            $fatal(1,"eviction raced prior forward or the two eviction acknowledgments are missing");
          // A response-plane PUTACK must leave the two live transactions alone.
          enqueue(3,'{mix_msg_t'(`RSP_PUTACK), line_addr_t'(HIGH>>`OFFSET_BITS), '0, '0, '0, '0});
          fork
            begin
              write_words_minus_one=1; dma(1,HIGH,line_t'(C)); issue_fence();
              wait(fence_replies==1); @(negedge clk);
            end
            begin
              repeat(40) @(negedge clk);
              if (private_flushes) $fatal(1,"response-plane PUTACK released eviction");
              hold_sharers=0;
            end
          join
        end
        begin
          do @(posedge clk); while (!(rsp_valid[0] && rsp_sink_ready[0] && rsp_is_peer[0][0] &&
              rsp_msg[0]==`RSP_DATA && rsp_addr[0]==line_addr_t'(HIGH>>`OFFSET_BITS)));
          if (rsp_data[0] !== owner_line) $fatal(1,"owner returned wrong full line %h",rsp_data[0]);
          saw_owner_data=1;
        end
      join
      wait(private_flushes==1); @(negedge clk);
      if (!saw_owner_data || fence_replies!=1) $fatal(1,"missing owner data or terminal ACK");
      cpu(0,0,HIGH,0,{owner_line[127:64],C});
      cpu(1,0,HIGH,0,{owner_line[127:64],C});
      cpu(0,0,LOW,0,LOW_START);
      repeat(50) @(negedge clk);
      peer_tail=tail[4]; home_tail=tail[5];
      enqueue(1,'{mix_msg_t'(`FWD_GETS), line_addr_t'(filler_addr(1)>>`OFFSET_BITS), '0, 1, '0, '0});
      enqueue(1,'{mix_msg_t'(`FWD_GETM), line_addr_t'(filler_addr(1)>>`OFFSET_BITS), '0, 1, '0, '0});
      enqueue(1,'{mix_msg_t'(`FWD_PUTACK), line_addr_t'(filler_addr(1)>>`OFFSET_BITS), '0, 0, '0, '0});
      repeat(50) @(negedge clk);
      if (tail[4]!=peer_tail || tail[5]!=home_tail) $fatal(1,"stale owner probe returned data for missing line");
      cpu(0,0,LOW,0,LOW_START);
      $display("PASS coherent RTL PA%0d %s owner %s before PUTACK, unrelated DMA and partial write/fence preserved untouched dirty/clean lane",WIDTH,dirty?"dirty":"clean",getm?"GETM":"GETS");
      $finish;
    end
    stage=1; cpu(0,0,LOW,0,LOW_START);
    stage=2; cpu(0,0,HIGH,0,HIGH_START);
    stage=3; cpu(0,1,HIGH,A,0); cpu(0,0,HIGH,0,{HIGH_START[127:64],A});
    stage=4; cpu(1,0,HIGH,0,{HIGH_START[127:64],A});
    stage=5; cpu(1,1,HIGH+8,B,0); cpu(1,0,HIGH,0,{B,A});
    stage=6; cpu(0,0,HIGH,0,{B,A}); cpu(0,0,LOW,0,LOW_START);
    if (ram[1] !== HIGH_START || fills[1] != 1 || !peer_data[0] || !peer_data[1] ||
        !fwd_gets[0] || !fwd_gets[1] || !acked || !invalidated) $fatal(1,"coherence witness missing");
    stage=7; cpu(1,1,HIGH,C,0); cpu(1,0,HIGH,0,{B,C});
    dma(0,HIGH,{B,C});
    if (dma_recall != 1 || dma_return != 1 || ram[1] !== HIGH_START || fills[1] != 1)
      $fatal(1,"missing direct dirty-owner-to-DMA recall witness");
    cpu(1,1,HIGH,C,0); cpu(1,0,HIGH,0,{B,C});
    stage=8;
    for (int i=0; i<FILLERS && !putm; i++) cpu(1,0,filler_addr(i),0,initial_line(i));
    if (!putm) $fatal(1,"same-set conflicts did not evict dirty high line");
    stage=9; command(1);
    if (!wb || ram[0] !== LOW_START || ram[1] !== {B,C}) $fatal(1,"final backing mismatch");
    stage=10; cpu(0,0,HIGH,0,{B,C});
    if (fills[1] != 2) $fatal(1,"high line was not refilled from backing after eviction");
    cpu(1,0,HIGH,0,{B,C});
    stage=11;
    if ($test$plusargs("shared-fence")) begin
      // Both L2s hold this line clean. Keep their forwards queued while DMA
      // overwrites the line and requests its terminal completion.
      int ack0, ack1, retired0, retired1;
      ack0=peer_acks[0]; ack1=peer_acks[1]; retired0=retirements[0]; retired1=retirements[1];
      hold_sharers=1; invalidate_ready=0;
      dma(1,HIGH,{C,A});
      issue_fence();
      repeat(100) @(negedge clk);
      if (head[1]==tail[1] || head[2]==tail[2])
        $fatal(1,"both L2 invalidations must still be queued");
      if (fence_replies != 0) begin
        cpu(0,0,HIGH,0,{B,C});
        $fatal(1,"CPU read stale data after DMA fence with clean invalidations still queued");
      end
      hold_sharers=0;
      wait(inv_valid==2'b11); repeat(8) @(negedge clk);
      if (peer_acks[0]!=ack0 || peer_acks[1]!=ack1 || fence_replies) $fatal(1,"peer acknowledged before L1 retirement");
      // Wrong address and nonsharer must neither release a peer nor alter data.
      enqueue(5,'{mix_msg_t'(`RSP_INVACK),line_addr_t'(LOW>>`OFFSET_BITS),'0,cache_id_t'(1),'0,'0});
      enqueue(5,'{mix_msg_t'(`RSP_INVACK),line_addr_t'(HIGH>>`OFFSET_BITS),'0,cache_id_t'(3),'0,'0});
      invalidate_ready[0]=1;
      wait(peer_acks[0]==ack0+1); @(negedge clk);
      enqueue(5,'{mix_msg_t'(`RSP_INVACK),line_addr_t'(HIGH>>`OFFSET_BITS),'0,cache_id_t'(0),'0,'0});
      repeat(70) @(negedge clk);
      if (peer_acks[1]!=ack1 || fence_replies || retirements[0]!=retired0+1 || retirements[1]!=retired1)
        $fatal(1,"first or duplicate ACK released both sharers");
      invalidate_ready[1]=1;
      wait(fence_replies == 1); @(negedge clk);
      cpu(0,0,HIGH,0,{C,A});
      cpu(1,0,HIGH,0,{C,A});
      if (peer_acks[1]!=ack1+1 || retirements[1]!=retired1+1) $fatal(1,"missing second private retirement");
      $display("PASS two private L1 retirements, wrong-address/source and duplicate ACK rejection");

      // CPU0 requests an upgrade while the home still knows a shared line.
      // Let the DMA recall overtake the upgrade; private state is SMAD.
      stage=21; hold_private_request=1; invalidate_ready[0]=0;
      cpu(0,1,HIGH,B,0);
      do @(negedge clk); while (!(head[0]<tail[0] && fifo[0][head[0]].msg==`REQ_GETM));
      dma(1,HIGH,{A,C}); issue_fence();
      wait(inv_valid[0]); repeat(25) @(negedge clk);
      if (fence_replies!=1) $fatal(1,"pending upgrade issued early ACK");
      invalidate_ready[0]=1; wait(fence_replies==2); @(negedge clk); hold_private_request=0;
      cpu(0,0,HIGH,0,{A,B});
      $display("PASS shared upgrade during home recall, retried CPU write preserves DMA upper word");

      // Request sharing from a dirty owner. Permit the peer data response to
      // arrive, but delay all responses from owner 0 to the home in FIFO order.
      stage=22; defer_owner=1;
      cpu(1,0,HIGH,0,{A,B});
      wait(deferred_count==1);
      if (deferred_owner[0].msg!=`RSP_DATA || deferred_owner[0].line!={A,B})
        $fatal(1,"missing SD owner data");
      ack1=peer_acks[1];
      dma(1,HIGH,{B,C}); issue_fence();
      wait(peer_acks[1]==ack1+1 && deferred_count==2);
      repeat(24) @(negedge clk);
      if (fence_replies!=2 || deferred_owner[1].msg!=`RSP_INVACK) $fatal(1,"SD released on first clean ACK");
      enqueue(5,deferred_owner[0]); repeat(21) @(negedge clk);
      if (fence_replies!=2) $fatal(1,"SD released on data before owner's clean ACK");
      enqueue(5,deferred_owner[1]); defer_owner=0;
      wait(fence_replies==3); @(negedge clk);
      cpu(0,0,HIGH,0,{B,C}); cpu(1,0,HIGH,0,{B,C});
      $display("PASS SD waits for independent owner DATA and all clean ACKs");

      // Eviction PUTS can reach the request network while the line remains
      // represented as SHARED at home. Keep the PUTS queued during the recall.
      stage=23; if (verbose) $display("SIA: requesting private flush"); hold_private_request=1; invalidate_ready[0]=0;
      private_flush_valid[0]=1;
      do @(posedge clk); while(!private_flush_ready[0]);
      @(negedge clk); private_flush_valid[0]=0;
      // Let earlier unrelated flush work advance one line at a time; hold HIGH only.
      while (!(inv_valid[0] && inv_addr[0]==HIGH)) begin
        invalidate_ready[0]=inv_valid[0] && inv_addr[0]!=HIGH;
        @(negedge clk);
      end
      if (verbose) $display("SIA: got pending private L1 invalidate");
      invalidate_ready[0]=0; repeat(7) @(negedge clk);
      if (head[0]<tail[0] && fifo[0][head[0]].addr==line_addr_t'(HIGH>>`OFFSET_BITS))
        $fatal(1,"PUT made a live L1 copy invisible to the directory");
      invalidate_ready[0]=1;
      do @(negedge clk); while (!(head[0]<tail[0] && fifo[0][head[0]].msg==`REQ_PUTS &&
                                      fifo[0][head[0]].addr==line_addr_t'(HIGH>>`OFFSET_BITS)));
      if (verbose) $display("SIA: private PUTS held at home request input");
      dma(1,HIGH,{C,A}); issue_fence();
      if (verbose) $display("SIA: fence issued");
      wait(fence_replies==4); @(negedge clk);
      hold_private_request=0; wait(private_flushes==1); @(negedge clk);
      cpu(0,0,HIGH,0,{C,A}); cpu(1,0,HIGH,0,{C,A});
      $display("PASS clean eviction held before PUT, then SIA recall completed before PUTACK");

      // A FULL requester acquires M through peer FWD_INV. Its flush may not
      // report done while a peer L1 can still serve the previous shared value.
      stage=24; if (verbose) $display("FULL: begin"); invalidate_ready[1]=0;
      cpu(0,1,HIGH,B,0); wait(inv_valid[1] && inv_addr[1]==HIGH);
      private_flush_valid[0]=1;
      do @(posedge clk); while(!private_flush_ready[0]);
      @(negedge clk); private_flush_valid[0]=0;
      repeat(20*`L2_SETS*`L2_WAYS) @(negedge clk);
      if (private_flushes!=1) $fatal(1,"FULL completion passed an outstanding peer invalidation");
      invalidate_ready[1]=1;
      wait(private_flushes==2); @(negedge clk);
      cpu(1,0,HIGH,0,{C,B});
      // Stall a CPU upgrade on SD while the previous GETS owner's DATA
      // is in flight, with no DMA recall pending.
      stage=25; cpu(0,1,HIGH,A,0); cpu(0,0,HIGH,0,{C,A});
      defer_owner=1; cpu(1,0,HIGH,0,{C,A});
      wait(deferred_count==3);
      cpu(1,1,HIGH,B,0);
      wait(directory.llc_core_u.req_stall);
      enqueue(5,'{mix_msg_t'(`RSP_INVACK),line_addr_t'(HIGH>>`OFFSET_BITS),'0,cache_id_t'(0),'0,'0});
      enqueue(5,'{mix_msg_t'(`RSP_DATA),line_addr_t'(HIGH>>`OFFSET_BITS),'1,cache_id_t'(1),'0,'0});
      repeat(45) @(negedge clk);
      if (!directory.llc_core_u.req_stall) $fatal(1,"invalid ACK or nonowner DATA released stalled SD request");
      if (deferred_owner[2].msg!=`RSP_DATA || deferred_owner[2].line!={C,A}) $fatal(1,"missing ordinary downgrade");
      enqueue(5,deferred_owner[2]); defer_owner=0;
      cpu(1,0,HIGH,0,{C,B}); cpu(0,0,HIGH,0,{C,B});
      $display("PASS stalled CPU upgrade released only by the earlier SD owner's DATA");
      if (!held_forwards || !held_responses) $fatal(1,"cache link backpressure was not exercised");
      $display("stalled forward cycles=%0d response cycles=%0d",held_forwards,held_responses);
      $display("PASS coherent RTL PA%0d peer retirement for SHARED SD SMAD SIA and FULL flush",WIDTH);
      $finish;
    end
    dma(1,HIGH,{C,A}); dma(0,HIGH,{C,A});
    if (!dma_shared_inv[0] || !dma_shared_inv[1]) $fatal(1,"DMA write failed to invalidate both sharers");
    cpu(0,0,HIGH,0,{C,A}); cpu(1,0,HIGH,0,{C,A});
    cpu(0,0,LOW,0,LOW_START);
    stage=12;
    for (int i=0; i<WALK_COUNT; i++) begin
      cpu(i%2,0,walking_addr(i),0,initial_line(WALK_BASE+i));
      if (fills[WALK_BASE+i] != 1) $fatal(1,"missing independent fill for PA bit %d",32+i);
    end
    cpu(0,0,LOW,0,LOW_START);
    cpu(1,0,HIGH,0,{C,A});
    if (!`CACHE_DMA_FENCE) begin
      $display("PASS coherent RTL PA%0d legacy no-marker cache paths",WIDTH);
      $finish;
    end
    stage=13;
    // Force a dirty owner return to wait behind a blocked coherence response.
    cpu(1,1,HIGH,C,0); cpu(1,0,HIGH,0,{C,C});
    hold_owner=1;
    dma(1,HIGH,{B,A}); issue_fence();
    repeat(60) @(negedge clk);
    if (fence_replies || head[5]==tail[5]) $fatal(1,"missing stalled dirty-owner return or premature fence");
    hold_owner=0;
    wait(fence_replies == 1); @(negedge clk);
    cpu(0,0,HIGH,0,{B,A});
    // End a fully coherent job with a dirty LOW line. A held PUTACK must
    // keep completion low after the set scan has had time to finish.
    stage=14;
    cpu(0,1,LOW,B,0); cpu(0,0,LOW,0,{LOW_START[127:64],B});
    hold_putacks=1;
    private_flush_valid[0]=1;
    do @(posedge clk); while (!private_flush_ready[0]);
    @(negedge clk); private_flush_valid[0]=0;
    wait(`CACHE_DMA_FENCE ? head[1] < tail[1] : head[3] < tail[3]);
    repeat(20*`L2_SETS*`L2_WAYS) @(negedge clk);
    if (private_flushes) $fatal(1,"flush completed while a PUTACK was held");
    hold_putacks=0;
    wait(private_flushes == 1); @(negedge clk);
    cpu(1,0,LOW,0,{LOW_START[127:64],B});
    $display("PASS coherent fence after owner return and full flush after final PUTACK");
    $display("additional same-set one-hot PA upper-bit fills=%0d",WALK_COUNT);
    $display("DMA dirty recalls=%0d owner_returns=%0d shared_invalidations=%0d/%0d",dma_recall,dma_return,dma_shared_inv[0],dma_shared_inv[1]);
    $display("PASS coherent RTL PA%0d low=%h high=%h FWD_GETS=%0d/%0d peer_DATA=%0d/%0d inv=%0d ack=%0d PUTM=%0d backing_writes=%0d", WIDTH,LOW,HIGH,fwd_gets[0],fwd_gets[1],peer_data[0],peer_data[1],invalidated,acked,putm,wb);
    $finish;
  end
  always @(stage) if (stage==32) begin : watchdog_forward
    repeat(20000) @(negedge clk);
    if (stage==32) begin
      $display("home response FIFO head=%0d tail=%0d address=%h opcode=%h CPU1 valid/ready=%b/%b",
        head[3],tail[3],fifo[3][head[3]].addr,fifo[3][head[3]].msg,cpu_valid[1],cpu_ready[1]);
      $fatal(1,"forward test timeout reads=%0d/%0d reqs=%0d stall=%b held_cpu=%b held_req=%b req_valid=%b ready=%b req_addr=%h",
        reads[0],reads[1],node[0].private_cache.l2_u.reqs_cnt,node[0].private_cache.l2_u.fwd_stall,
        hold_cpu0_data,hold_req0,req_valid,req_sink_ready,req_addr[0]);
    end
  end
  always @(stage) if (stage==23) begin : watchdog_transient
    int watching;
    watching=stage;
    repeat(20000) @(negedge clk);
    if (stage==watching)
      $fatal(1,"transient timeout stage=%d fence=%d priv_flush=%d inv=%b ready=%b head=%d tail=%d req_msg=%h req_addr=%h home_ready=%b",
             stage,fence_replies,private_flushes,inv_valid,invalidate_ready,head[0],tail[0],
             fifo[0][head[0]].msg,fifo[0][head[0]].addr,dma_ready);
  end
  initial #3000000 $fatal(1,"timeout stage %d req=%0d/%0d commands=%d",stage,head[0],tail[0],commands);
endmodule
