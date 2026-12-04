-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
--
-- Directed testbench for the accelerator socket (esp_acc_dma + esp_acc_tlb).
-- The socket is driven from both sides: an accelerator-side model issues
-- read/write requests and checks every data beat, and a memory-side model
-- answers the requests the socket puts on the DMA plane. The data pattern is
-- a function of the physical address, so a wrong address, a lost beat or a
-- reordered beat all show up as a data mismatch.
--
-- The scenarios target the paths the full-SoC regressions cannot reach
-- (multi-fragment requests, out-of-order responses, software reset with
-- reads in flight, P2P next to counted reads, no scatter-gather):
--
--   generic SG = 1 (scatter-gather, 4 KiB chunks alternating on two memory tiles)
--     T1   single read
--     T2   two back-to-back reads, in-order responses
--     T3   two back-to-back reads, responses swapped (reorder buffer)
--     T3b  three-fragment read + a second read, responses swapped pairwise
--     T4   three-fragment read with the next read requested right after its
--          grant (a grant must never be lost)
--     T4w  same for writes
--     T5a  software reset with two reads in flight
--     T5b  software reset in the middle of a three-fragment read
--     T6   write then read, single-beat transfers included
--     T7   mixed reads/writes with random back-pressure on every channel
--     T8   P2P read requested while a counted read is in flight
--   generic SG = 0 (no scatter-gather)
--     N1   write then read at different addresses
--     N2   two back-to-back reads
--     N3   two back-to-back writes
--
-- D1 compares disjoint streams and reads back the stored output. D2-D5
-- exercise coincident tails, fragmented stalls, reset and packet arbitration.
-- AXI_OT selects D1 against the real AXI proxy. Other tests control return
-- timing and ordering directly. DISJOINT limits requests to one per direction.
--
-- Run from an existing SoC modelsim workspace (all packages precompiled):
--   see run_dma_tb.sh next to this file.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.esp_global.all;
use work.amba.all;
use work.stdlib.all;
use work.sld_devices.all;
use work.devices.all;
use work.gencomp.all;
use work.genacc.all;
use work.monitor_pkg.all;
use work.nocpackage.all;
use work.cachepackage.all;
use work.tile.all;
use work.esp_acc_regmap.all;

entity esp_acc_dma_tb is
  generic (
    SG : integer range 0 to 1 := 1;
    DISJOINT : boolean := false;
    SPLIT_ISSUE : boolean := false;
    PEER_TEST : boolean := false;
    INDEPENDENT_PRODUCER : boolean := true;
    WRITE_DEPTH : integer range 1 to 2 := 1;
    READ_DEPTH : integer range 1 to 2 := 1;
    PACKET_LLC : boolean := false;
    AXI_PIPE : boolean := false;
    COH_MODE : natural range ACC_COH_NONE to ACC_COH_FULL := ACC_COH_NONE;
    PRIVATE_L2 : boolean := true;
    -- -1 uses the directed packet model. 0/1 selects the real AXI proxy
    -- with its memory-tile multiple-outstanding option disabled/enabled.
    AXI_OT : integer range -1 to 1 := -1);
end esp_acc_dma_tb;

architecture tb of esp_acc_dma_tb is

  constant TLB_ENTRIES : integer := 16;
  constant NCHUNK      : integer := 8;
  constant CHUNK_SHIFT : integer := 12;
  constant CHUNK_BYTES : integer := 2**CHUNK_SHIFT;
  constant FLIT_BYTES  : integer := DMA_NOC_WIDTH / 8;
  constant MAX_OT      : integer := CFG_DMA_MAX_READS;

  constant PT_ADDR         : unsigned(31 downto 0) := x"10000000";
  constant NOSG_SRC_OFFSET : unsigned(31 downto 0) := x"40000000";
  constant NOSG_DST_OFFSET : unsigned(31 downto 0) := x"80000000";

  subtype word_t is std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
  subtype tag_t is std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);

  -- Two memory tiles: 0x4xxxxxxx and 0x8xxxxxxx
  constant TB_MEM_INFO : tile_mem_info_vector(0 to CFG_NMEM_TILE + CFG_NSLM_TILE + CFG_NSLMDDR_TILE) := (
    0      => (x => std_logic_vector(to_unsigned(0, YX_WIDTH)),
               y => std_logic_vector(to_unsigned(0, YX_WIDTH)),
               haddr => 16#400#, hmask => 16#C00#),
    1      => (x => std_logic_vector(to_unsigned(1, YX_WIDTH)),
               y => std_logic_vector(to_unsigned(1, YX_WIDTH)),
               haddr => 16#800#, hmask => 16#C00#),
    others => tile_mem_info_none);

  -- Physical base of virtual chunk c: even chunks on tile 0, odd on tile 1
  function chunk_base (c : natural) return unsigned is
    variable b : unsigned(31 downto 0);
  begin
    if c mod 2 = 0 then
      b := x"40000000";
    else
      b := x"80000000";
    end if;
    return b + to_unsigned(c * 16#100000#, 32);
  end chunk_base;

  -- Virtual byte offset -> physical address (scatter-gather)
  function v2p (v : natural) return unsigned is
  begin
    return chunk_base(v / CHUNK_BYTES) + to_unsigned(v mod CHUNK_BYTES, 32);
  end v2p;

  -- Memory content at physical address a
  function pattern (a : unsigned(31 downto 0)) return word_t is
    variable w : word_t := (others => '0');
  begin
    w(63 downto 32) := std_logic_vector(a);
    w(31 downto 0)  := not std_logic_vector(a);
    return w;
  end pattern;

  -- Data produced by the P2P source model
  function p2p_pattern (k : natural) return word_t is
    variable w : word_t := (others => '0');
  begin
    w(63 downto 32) := x"B2B2B2B2";
    w(31 downto 0)  := std_logic_vector(to_unsigned(k, 32));
    return w;
  end p2p_pattern;

  constant QMAX : integer := 16384;
  type word_arr is array (0 to QMAX - 1) of word_t;
  type tag_arr is array (0 to QMAX - 1) of tag_t;
  type bit_arr is array (0 to QMAX - 1) of std_ulogic;

  -- Scoreboard for the accelerator read channel (filled at request time)
  shared variable exp_data     : word_arr;
  shared variable exp_tag      : tag_arr;
  shared variable exp_last     : bit_arr;
  shared variable exp_wr       : integer := 0;
  shared variable exp_rd       : integer := 0;
  -- Data the accelerator model will write
  shared variable wq_data      : word_arr;
  shared variable wq_wr        : integer := 0;
  shared variable wq_rd        : integer := 0;
  shared variable w_flits_exp  : integer := 0;
  -- Memory-model statistics
  shared variable w_flits_rx   : integer := 0;
  shared variable stat_max_ot  : integer := 0;
  shared variable errors       : integer := 0;

  procedure err (msg : string) is
  begin
    errors := errors + 1;
    if errors <= 25 then
      report "ERROR: " & msg severity error;
    end if;
  end err;

  signal clk : std_ulogic := '0';
  signal rst : std_ulogic := '0';
  signal done : boolean := false;

  -- Testbench control
  signal tb_flush  : std_ulogic := '0';
  signal m_latency : integer := 0;      -- cycles before a counted read is answered
  signal measure_reads : boolean := false;
  signal peak_reads, peak_descriptors, waiting_for_data : natural := 0;
  signal m_swap    : boolean := false;  -- answer counted reads pairwise swapped
  signal m_bp      : boolean := false;  -- random dma_snd_full
  signal a_bp      : boolean := false;  -- random bufdin_ready
  signal w_bp      : boolean := false;  -- random bufdout_valid

  signal hold_read, hold_write : boolean := false;
  signal align_read : boolean := false;
  signal reader_ready : std_ulogic;
  signal check_memory : boolean := false;
  signal overlap_cycles, paired_tails : natural := 0;
  signal write_during_read, read_during_write : boolean := false;

  -- A 64-flit output buffer that can also be read back. With scatter-gather,
  -- virtual index 512 starts the second page, on the other memory tile.
  function output_base return unsigned is
  begin
    if SG = 1 then return v2p(512 * FLIT_BYTES); end if;
    return NOSG_DST_OFFSET + 512 * FLIT_BYTES;
  end function;

  -- DUT ports
  signal apbi : apb_slv_in_type;
  signal apbo : apb_slv_out_type;
  signal bank : bank_type(0 to MAXREGNUM - 1);
  signal bankdef : bank_type(0 to MAXREGNUM - 1) := (others => (others => '0'));
  signal acc_rst, conf_done : std_ulogic;
  signal rd_request : std_ulogic := '0';
  signal rd_index, rd_length : std_logic_vector(31 downto 0) := (others => '0');
  signal rd_size : std_logic_vector(2 downto 0) := "011";
  signal rd_source : std_logic_vector(5 downto 0) := (others => '0');
  signal rd_tag_in : tag_t := (others => '0');
  signal rd_grant : std_ulogic;
  signal bufdin_ready : std_ulogic := '0';
  signal bufdin_data : word_t;
  signal bufdin_valid : std_ulogic;
  signal bufdin_tag : tag_t;
  signal bufdin_last : std_ulogic;
  signal wr_request : std_ulogic := '0';
  signal wr_index, wr_length : std_logic_vector(31 downto 0) := (others => '0');
  signal wr_size : std_logic_vector(2 downto 0) := "011";
  signal wr_ndests : std_logic_vector(5 downto 0) := (others => '0');
  signal wr_grant : std_ulogic;
  signal bufdout_ready : std_ulogic;
  signal bufdout_data : word_t := (others => '0');
  signal bufdout_valid : std_ulogic := '0';
  signal acc_done : std_ulogic := '0';
  signal dma_rcv_rdreq : std_ulogic;
  signal dma_rcv_data_out : dma_noc_flit_type := (others => '0');
  signal dma_rcv_empty : std_ulogic := '1';
  signal dma_snd_wrreq : std_ulogic;
  signal dma_snd_data_in : dma_noc_flit_type;
  signal dma_snd_full : std_ulogic := '0';

  component dma_axi_test_memory is
    generic (multi_ot, accept_two_reads : integer);
    port (
      clk, rst             : in std_logic;
      req_push, rsp_pop, delay_b : in std_logic;
      req_data             : in dma_noc_flit_type;
      req_full, rsp_empty  : out std_logic;
      rsp_data             : out dma_noc_flit_type;
      write_beat, two_reads, two_writes, writes_drained : out std_logic
    );
  end component;
  component dma_cache_test_memory is
    generic (private_l2, disjoint_dma : boolean; read_depth : integer range 1 to 2 := 1);
    port (clk, rst, rd_cmd, wr_cmd : in std_ulogic;
      length, address : in addr_t; cmd_ready : out std_ulogic;
      l2_send, l2_pop, llc_send, llc_pop : in std_ulogic;
      l2_tx, llc_tx : in dma_noc_flit_type;
      l2_full, l2_empty, llc_full, llc_empty : out std_ulogic;
      l2_rx, llc_rx : out dma_noc_flit_type;
      flush : in std_ulogic; flushed, write_tail_consumed : out std_ulogic);
  end component;
  constant VIA_L2 : boolean := COH_MODE = ACC_COH_FULL and PRIVATE_L2;
  signal use_l2 : boolean;
  signal l2_full, l2_empty, coherent_empty, coherent_full : std_ulogic;
  signal l2_rx : dma_noc_flit_type;
  signal cache_read, cache_write, cache_ready, cache_flush, flushed : std_ulogic;
  signal cache_length, cache_address : addr_t;
  signal llc_send, llc_pop : std_ulogic;
  signal cache_rx, llc_tx, plain_tx : dma_noc_flit_type;
  signal plain_pop, plain_send : std_ulogic;
  signal socket_rx : dma_noc_flit_type;
  signal socket_empty, socket_full, llc_empty, llc_full : std_ulogic;
  signal axi_two, axi_two_seen : std_logic;
  signal measure_writes : std_ulogic := '0';
  signal peak_writes, peak_write_packets, write_packets, retired_writes : natural := 0;
  signal axi_two_writes, axi_writes_drained, axi_write_overlap : std_logic;
  signal llc_write_tail : std_ulogic;
  signal axi_write_beat, axi_full, model_full : std_logic;

  constant PEER_ON_PLAIN : boolean := PEER_TEST and COH_MODE /= ACC_COH_NONE and not VIA_L2;
  constant PEER_ON_LLC : boolean := PEER_TEST and not PEER_ON_PLAIN;
  signal peer_empty : std_ulogic := '1';
  signal peer_full, peer_pop, peer_push : std_ulogic := '0';
  signal peer_input, peer_output, cache_reply : dma_noc_flit_type := (others => '0');
  signal memory_plain_send, memory_plain_pop, memory_llc_send, memory_llc_pop : std_ulogic;
  signal peer_beats, peer_headers, peer_tails : natural := 0;
  signal peer_word_offset : natural := 0;
  signal multicast_check : boolean := false;

  -- The accelerator model is idle between a software reset and the next start
  signal acc_soft_reset_seen : std_ulogic := '0';

begin

  assert DMA_NOC_WIDTH = 64 and ARCH_BITS = 64 and GLOB_PHYS_ADDR_BITS = 32
    report "esp_acc_dma_tb assumes a 64-bit DMA NoC, 64-bit CPU and 32-bit physical addresses"
    severity failure;

  clk <= not clk after 5 ns when not done else '0';

  dut : entity work.esp_acc_dma
    generic map (
      independent_p2p_write => INDEPENDENT_PRODUCER,
      disjoint_dma   => DISJOINT,
      split_dma_issue => SPLIT_ISSUE,
      disjoint_read_depth => READ_DEPTH,
      disjoint_write_depth => WRITE_DEPTH,
      tech           => virtex7,
      mem_num        => 1 + boolean'pos(AXI_OT < 0 and (COH_MODE = ACC_COH_NONE or PACKET_LLC)),
      mem_info       => TB_MEM_INFO,
      io_y           => std_logic_vector(to_unsigned(1, YX_WIDTH)),
      io_x           => std_logic_vector(to_unsigned(0, YX_WIDTH)),
      pindex         => 0,
      devid          => 16#075#,
      scatter_gather => SG,
      has_l2         => boolean'pos(PRIVATE_L2 and COH_MODE /= ACC_COH_NONE),
      tlb_entries    => TLB_ENTRIES)
    port map (
      rst                          => rst,
      clk                          => clk,
      local_y                      => std_logic_vector(to_unsigned(0, YX_WIDTH)),
      local_x                      => std_logic_vector(to_unsigned(1, YX_WIDTH)),
      paddr                        => 16#100#,
      pmask                        => 16#fff#,
      pirq                         => 6,
      apbi                         => apbi,
      apbo                         => apbo,
      bank                         => bank,
      bankdef                      => bankdef,
      acc_rst                      => acc_rst,
      conf_done                    => conf_done,
      rd_request                   => rd_request,
      rd_index                     => rd_index,
      rd_length                    => rd_length,
      rd_size                      => rd_size,
      rd_source                    => rd_source,
      rd_tag_in                    => rd_tag_in,
      rd_grant                     => rd_grant,
      bufdin_ready                 => bufdin_ready,
      bufdin_data                  => bufdin_data,
      bufdin_valid                 => bufdin_valid,
      bufdin_tag                   => bufdin_tag,
      bufdin_last                  => bufdin_last,
      wr_request                   => wr_request,
      wr_index                     => wr_index,
      wr_length                    => wr_length,
      wr_size                      => wr_size,
      wr_ndests                    => wr_ndests,
      wr_grant                     => wr_grant,
      bufdout_ready                => bufdout_ready,
      bufdout_data                 => bufdout_data,
      bufdout_valid                => bufdout_valid,
      acc_done                     => acc_done,
      flush                        => cache_flush,
      acc_flush_done               => flushed,
      mon_dvfs                     => open,
      acc_activity                 => open,
      coherent_dma_read            => cache_read,
      coherent_dma_write           => cache_write,
      coherent_dma_length          => cache_length,
      coherent_dma_address         => cache_address,
      coherent_dma_ready           => cache_ready,
      llc_coherent_dma_rcv_rdreq   => llc_pop,
      llc_coherent_dma_rcv_data_out => cache_rx,
      llc_coherent_dma_rcv_empty   => llc_empty,
      llc_coherent_dma_snd_wrreq   => llc_send,
      llc_coherent_dma_snd_data_in => llc_tx,
      llc_coherent_dma_snd_full    => llc_full,
      dma_rcv_rdreq                => plain_pop,
      dma_rcv_data_out             => socket_rx,
      dma_rcv_empty                => socket_empty,
      dma_snd_wrreq                => plain_send,
      dma_snd_data_in              => plain_tx,
      dma_snd_full                 => socket_full,
      interrupt_wrreq              => open,
      interrupt_data_in            => open,
      interrupt_full               => '0');

  -----------------------------------------------------------------------------
  -- Memory-side model: collects the requests the socket sends on the DMA
  -- plane and answers reads (page table, memory, P2P source) on the receive
  -- queue. Write bursts are checked against the address-derived pattern.
  -----------------------------------------------------------------------------
  use_l2 <= COH_MODE /= ACC_COH_NONE and PRIVATE_L2 and
            unsigned(bank(COHERENCE_REG)(1 downto 0)) = ACC_COH_FULL;
  socket_rx <= peer_input when PEER_ON_PLAIN else l2_rx when use_l2 else dma_rcv_data_out;
  socket_empty <= peer_empty when PEER_ON_PLAIN else l2_empty when use_l2 else dma_rcv_empty;
  socket_full <= peer_full when PEER_ON_PLAIN else l2_full when use_l2 else dma_snd_full;
  llc_empty <= peer_empty when PEER_ON_LLC else coherent_empty when COH_MODE /= ACC_COH_NONE else '1';
  llc_full <= peer_full when PEER_ON_LLC else coherent_full when COH_MODE /= ACC_COH_NONE else '0';
  dma_rcv_rdreq <= llc_pop when PACKET_LLC else plain_pop;
  dma_snd_wrreq <= llc_send when PACKET_LLC else plain_send;
  dma_snd_data_in <= llc_tx when PACKET_LLC else plain_tx;

  cache_rx <= peer_input when PEER_ON_LLC else cache_reply;
  memory_plain_send <= '0' when PEER_ON_PLAIN else plain_send;
  memory_plain_pop <= '0' when PEER_ON_PLAIN else plain_pop;
  memory_llc_send <= '0' when PEER_ON_LLC else llc_send;
  memory_llc_pop <= '0' when PEER_ON_LLC else llc_pop;
  peer_pop <= plain_pop when PEER_ON_PLAIN else llc_pop;
  peer_push <= plain_send when PEER_ON_PLAIN else llc_send;
  peer_output <= plain_tx when PEER_ON_PLAIN else llc_tx;
  check_peer: if PEER_TEST generate
    process(clk)
      variable packet_open : boolean := false;
      variable x, y : yx_vec(MAX_MCAST_DESTS - 2 downto 0) := (others => (others => '0'));
      variable expected : dma_noc_flit_type;
    begin
      if rising_edge(clk) and peer_push = '1' then
        assert peer_full = '0' report "peer FIFO overflow" severity failure;
        if not packet_open then
          x(0) := std_logic_vector(to_unsigned(1, YX_WIDTH));
          if multicast_check then
            expected := create_header_mcast(DMA_NOC_FLIT_SIZE, TB_MEM_INFO(0).y, TB_MEM_INFO(1).x,
              y, x, TB_MEM_INFO(0).y, std_logic_vector(to_unsigned(2,YX_WIDTH)), 1, RSP_P2P);
          else
            expected := create_header_mcast(DMA_NOC_FLIT_SIZE, TB_MEM_INFO(0).y, TB_MEM_INFO(1).x,
              y, x, TB_MEM_INFO(0).y, TB_MEM_INFO(1).x, 0, RSP_P2P);
          end if;
          assert peer_output = expected report "wrong peer response header" severity failure;
          peer_headers <= peer_headers + 1;
          packet_open := true;
        else
          assert peer_output(DMA_NOC_WIDTH-1 downto 0) = wq_data(peer_beats + peer_word_offset)
            report "P2P payload mismatch" severity failure;
          peer_beats <= peer_beats + 1;
          if get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & peer_output) = PREAMBLE_TAIL then
            peer_tails <= peer_tails + 1;
            packet_open := false;
          else
            assert get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & peer_output) = PREAMBLE_BODY severity failure;
          end if;
        end if;
      end if;
    end process;
  end generate;

  packet_memory: if PACKET_LLC generate
    coherent_empty <= dma_rcv_empty;
    coherent_full <= model_full;
    cache_reply <= dma_rcv_data_out;
  end generate;
  coherent_memory: if COH_MODE /= ACC_COH_NONE and not PACKET_LLC generate
    mem: dma_cache_test_memory generic map (PRIVATE_L2, DISJOINT, READ_DEPTH)
      port map (clk, rst, cache_read, cache_write, cache_length, cache_address, cache_ready,
        memory_plain_send, memory_plain_pop, memory_llc_send, memory_llc_pop, plain_tx, llc_tx,
        l2_full, l2_empty, coherent_full, coherent_empty, l2_rx, cache_reply, cache_flush, flushed, llc_write_tail);
    monitor: process(clk)
    begin
      if rising_edge(clk) and rst = '1' and not PEER_TEST then
        if bufdout_valid = '1' and bufdout_ready = '1' then
          w_flits_rx := w_flits_rx + 1;
        end if;
        if not use_l2 then
          assert (plain_send or plain_pop or cache_read or cache_write) = '0'
            report "coherent DMA used the wrong port" severity failure;
        else
          assert (llc_send or llc_pop) = '0'
            report "private L2 traffic leaked to LLC DMA" severity failure;
        end if;
      end if;
    end process;
  end generate;
  dma_snd_full <= axi_full when AXI_OT >= 0 else model_full;
  axi_memory: if AXI_OT >= 0 generate

    mem: dma_axi_test_memory
      generic map (multi_ot => AXI_OT, accept_two_reads => boolean'pos(AXI_PIPE))
      port map (clk => clk, rst => rst, req_push => dma_snd_wrreq, rsp_pop => dma_rcv_rdreq,
                req_data => dma_snd_data_in, req_full => axi_full, rsp_empty => dma_rcv_empty,
                rsp_data => dma_rcv_data_out, write_beat => axi_write_beat, two_reads => axi_two,
                delay_b => measure_writes, two_writes => axi_two_writes, writes_drained => axi_writes_drained);
    count_writes: process(clk)
    begin
      if rising_edge(clk) then
        if axi_write_beat = '1' then w_flits_rx := w_flits_rx + 1; end if;
        if measure_writes = '0' then axi_write_overlap <= '0';
        elsif axi_two_writes = '1' then axi_write_overlap <= '1'; end if;
        if not measure_reads then axi_two_seen <= '0';
        elsif axi_two = '1' then axi_two_seen <= '1'; end if;
      end if;
    end process;
  end generate;

  directed_memory: if AXI_OT < 0 and (COH_MODE = ACC_COH_NONE or PACKET_LLC) generate
  mem_model : process (clk)
    constant PMAX : integer := 256;
    type pk_t is (k_read, k_pt, k_p2p);
    type pend_t is record
      kind   : pk_t;
      x, y   : local_yx;
      id     : dma_tran_id_type;
      addr   : unsigned(31 downto 0);
      len    : integer;
      t      : integer;
      rel    : boolean;
      served : boolean;
    end record;
    type pend_arr is array (0 to PMAX - 1) of pend_t;
    variable pq     : pend_arr;
    variable p_tail : integer := 0;
    variable tmp    : pend_t;
    type flit_arr is array (0 to QMAX - 1) of dma_noc_flit_type;
    variable ff     : flit_arr;
    variable f_wr   : integer := 0;
    variable f_rd   : integer := 0;
    type rx_t is (rx_hdr, rx_addr, rx_len, rx_wdata);
    type output_words is array (0 to 63) of word_t;
    variable output_buffer : output_words;
    variable beat_address : unsigned(31 downto 0);
    variable rx      : rx_t := rx_hdr;
    variable cur_msg : noc_msg_type;
    variable cur_id  : dma_tran_id_type;
    variable target_x, target_y : local_yx;
    variable cur_addr : unsigned(31 downto 0);
    variable cur_len : integer;
    variable cur_cnt : integer;
    variable cyc     : integer := 0;
    variable fl      : dma_noc_flit_type;
    variable pre     : noc_preamble_type;
    variable n_ot    : integer;
    variable i1, i2  : integer;
  begin
    if rising_edge(clk) then
      if tb_flush = '1' then
        output_buffer := (others => (others => '0'));
        p_tail := 0;
        f_wr := 0;
        f_rd := 0;
        rx := rx_hdr;
        dma_rcv_empty <= '1';
      else
        cyc := cyc + 1;

        -- the socket pops the head of the receive queue
        if dma_rcv_rdreq = '1' and f_rd < f_wr then
          f_rd := f_rd + 1;
        end if;

        -- the socket pushes a request flit
        if dma_snd_wrreq = '1' then
          fl := dma_snd_data_in;
          pre := fl(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_FLIT_SIZE - PREAMBLE_WIDTH);
          case rx is
            when rx_hdr =>
              if pre /= PREAMBLE_HEADER then
                err("memory model: expected a header flit");
              end if;
              cur_msg := get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & fl);
              cur_id := get_dma_tran_id(fl);
              target_x := get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & fl);
              target_y := get_destination_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & fl);
              cur_addr := (others => '0');
              if cur_msg = REQ_P2P then
                rx := rx_len;
              else
                rx := rx_addr;
              end if;
            when rx_addr =>
              cur_addr := unsigned(fl(31 downto 0));
              rx := rx_len;
            when rx_len =>
              cur_len := to_integer(unsigned(fl(31 downto 0)));
              if cur_msg = DMA_FROM_DEV then
                cur_cnt := 0;
                rx := rx_wdata;
              else
                if pre /= PREAMBLE_TAIL then
                  err("memory model: read request length flit is not the tail");
                end if;
                pq(p_tail).id := cur_id;
                pq(p_tail).x := target_x;
                pq(p_tail).y := target_y;
                pq(p_tail).addr := cur_addr;
                pq(p_tail).len := cur_len;
                pq(p_tail).t := cyc;
                pq(p_tail).rel := false;
                pq(p_tail).served := false;
                if cur_msg = REQ_P2P then
                  pq(p_tail).kind := k_p2p;
                elsif (cur_msg = DMA_TO_DEV or cur_msg = REQ_DMA_READ) and cur_addr = PT_ADDR then
                  pq(p_tail).kind := k_pt;
                elsif cur_msg = DMA_TO_DEV or cur_msg = REQ_DMA_READ then
                  pq(p_tail).kind := k_read;
                else
                  pq(p_tail).kind := k_read;
                  err("memory model: unexpected message type on a read-like request");
                end if;
                p_tail := p_tail + 1;
                rx := rx_hdr;
              end if;
            when rx_wdata =>
              beat_address := cur_addr + to_unsigned(FLIT_BYTES * cur_cnt, 32);
              if check_memory then
                if beat_address >= output_base and beat_address < output_base + 64 * FLIT_BYTES then
                  output_buffer(to_integer(beat_address - output_base) / FLIT_BYTES) := fl(DMA_NOC_WIDTH - 1 downto 0);
                else
                  err("write outside the output buffer");
                end if;
              elsif fl(DMA_NOC_WIDTH - 1 downto 0) /= pattern(beat_address) then
                err("memory model: write data mismatch at address 0x" &
                    integer'image(to_integer(cur_addr(31 downto 28))) & "... beat " &
                    integer'image(cur_cnt));
              end if;
              cur_cnt := cur_cnt + 1;
              w_flits_rx := w_flits_rx + 1;
              if pre = PREAMBLE_TAIL then
                if cur_cnt /= cur_len then
                  err("memory model: write burst of " & integer'image(cur_cnt) &
                      " beats, header announced " & integer'image(cur_len));
                end if;
                rx := rx_hdr;
              elsif cur_cnt >= cur_len then
                err("memory model: write burst longer than announced");
                rx := rx_hdr;
              end if;
          end case;
        end if;

        -- outstanding counted reads as seen from memory
        n_ot := 0;
        for i in 0 to p_tail - 1 loop
          if pq(i).kind = k_read and not pq(i).served then
            n_ot := n_ot + 1;
          end if;
        end loop;
        if n_ot > stat_max_ot then
          stat_max_ot := n_ot;
        end if;

        -- release policy
        i1 := -1;
        i2 := -1;
        for i in 0 to p_tail - 1 loop
          if not pq(i).rel then
            if pq(i).kind /= k_read then
              pq(i).rel := true;
            elsif not m_swap then
              if cyc - pq(i).t >= m_latency then
                pq(i).rel := true;
              end if;
            elsif i1 < 0 then
              i1 := i;
            elsif i2 < 0 then
              i2 := i;
            end if;
          end if;
        end loop;
        if m_swap and i1 >= 0 then
          if i2 >= 0 then
            -- two counted reads pending: answer the younger one first
            tmp := pq(i1);
            pq(i1) := pq(i2);
            pq(i2) := tmp;
            pq(i1).rel := true;
            pq(i2).rel := true;
          elsif cyc - pq(i1).t >= m_latency then
            pq(i1).rel := true;
          end if;
        end if;

        -- serve released requests, in queue order
        for i in 0 to p_tail - 1 loop
          if pq(i).rel and not pq(i).served then
            pq(i).served := true;
            fl := (others => '0');
            fl(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_FLIT_SIZE - PREAMBLE_WIDTH) := PREAMBLE_HEADER;
            if PACKET_LLC then
              fl := create_header(DMA_NOC_FLIT_SIZE, pq(i).y, pq(i).x,
                                  TB_MEM_INFO(0).y, TB_MEM_INFO(1).x, RSP_DATA_DMA, x"00");
            else
              fl := set_dma_tran_id(fl, pq(i).id);
            end if;
            ff(f_wr) := fl;
            f_wr := f_wr + 1;
            for k in 0 to pq(i).len - 1 loop
              fl := (others => '0');
              if k = pq(i).len - 1 then
                fl(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_FLIT_SIZE - PREAMBLE_WIDTH) := PREAMBLE_TAIL;
              else
                fl(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_FLIT_SIZE - PREAMBLE_WIDTH) := PREAMBLE_BODY;
              end if;
              case pq(i).kind is
                when k_read =>
                  beat_address := pq(i).addr + to_unsigned(FLIT_BYTES * k, 32);
                  if check_memory and beat_address >= output_base and beat_address < output_base + 64 * FLIT_BYTES then
                    fl(DMA_NOC_WIDTH - 1 downto 0) := output_buffer(to_integer(beat_address - output_base) / FLIT_BYTES);
                  else
                    fl(DMA_NOC_WIDTH - 1 downto 0) := pattern(beat_address);
                  end if;
                when k_pt =>
                  fl(31 downto 0) := std_logic_vector(chunk_base(k));
                when k_p2p =>
                  fl(DMA_NOC_WIDTH - 1 downto 0) := p2p_pattern(k);
              end case;
              ff(f_wr) := fl;
              f_wr := f_wr + 1;
            end loop;
          end if;
        end loop;

        if f_rd < f_wr then
          dma_rcv_empty <= '0';
          dma_rcv_data_out <= ff(f_rd);
        else
          dma_rcv_empty <= '1';
        end if;
      end if;
    end if;
  end process mem_model;
  end generate;

  bufdin_ready <= bufdout_ready and bufdout_valid when align_read else reader_ready;

  -- Back-pressure generators and accelerator-side channels
  channels : process (clk)
    variable lfsr : unsigned(15 downto 0) := x"ACE1";
    variable fb   : std_ulogic;
  begin
    if rising_edge(clk) then
      fb := lfsr(0) xor lfsr(2) xor lfsr(3) xor lfsr(5);
      lfsr := fb & lfsr(15 downto 1);

      if m_bp then
        model_full <= lfsr(4);
      else
        model_full <= '0';
      end if;

      -- accelerator model state
      if rst = '0' or tb_flush = '1' or conf_done = '1' then
        acc_soft_reset_seen <= '0';
      elsif acc_rst = '0' then
        acc_soft_reset_seen <= '1';
      end if;

      if acc_soft_reset_seen = '1' or (rst = '1' and acc_rst = '0') then
        reader_ready <= '0';
      elsif hold_read then
        reader_ready <= '0';
      elsif a_bp then
        reader_ready <= lfsr(7);
      else
        reader_ready <= '1';
      end if;

      -- write data source
      if bufdout_valid = '1' and bufdout_ready = '1' then
        wq_rd := wq_rd + 1;
      end if;
      if wq_rd < wq_wr and not hold_write and not (w_bp and lfsr(9) = '1') then
        bufdout_valid <= '1';
        bufdout_data <= wq_data(wq_rd);
      else
        bufdout_valid <= '0';
      end if;
    end if;
  end process channels;

  -- Scoreboard on the accelerator read channel
  -- Count issued fragments until the return tail crosses the socket boundary,
  -- independently of descriptor grants and IP delivery. The private endpoint
  -- is the L2 bridge command handshake; the DMA planes use a request tail.
  occupancy: process(clk)
    variable reads, descriptors : integer := 0;
    variable read_packet : boolean := false;
    variable send, receive : std_ulogic;
    variable tx, rx : dma_noc_flit_type;
    variable msg : noc_msg_type;
  begin
    if rising_edge(clk) then
      if not measure_reads then
        reads := 0;
        descriptors := 0;
        read_packet := false;
        waiting_for_data <= 0;
        peak_reads <= 0;
        peak_descriptors <= 0;
      else
        if COH_MODE /= ACC_COH_NONE and not VIA_L2 then
          send := llc_send; tx := llc_tx; receive := llc_pop; rx := cache_rx;
        else
          send := plain_send; tx := plain_tx; receive := plain_pop; rx := socket_rx;
        end if;
        if VIA_L2 then
          if (cache_read and cache_ready) = '1' then reads := reads + 1; end if;
        elsif send = '1' then
          case get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & tx) is
            when PREAMBLE_HEADER =>
              msg := get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & tx);
              read_packet := msg = DMA_TO_DEV or msg = REQ_DMA_READ;
            when PREAMBLE_TAIL =>
              if read_packet then reads := reads + 1; end if;
              read_packet := false;
            when others => null;
          end case;
        end if;
        if receive = '1' and get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & rx) = PREAMBLE_TAIL then
          reads := reads - 1;
        end if;
        if descriptors > 0 and bufdin_ready = '1' and bufdin_valid = '0' then
          waiting_for_data <= waiting_for_data + 1;
        end if;
        if (rd_request and rd_grant) = '1' then descriptors := descriptors + 1; end if;
        if (bufdin_ready and bufdin_valid and bufdin_last) = '1' then descriptors := descriptors - 1; end if;
        if reads < 0 or reads > READ_DEPTH or descriptors < 0 or descriptors > READ_DEPTH then
          err("Q: read credits out of range");
        end if;
        if reads > peak_reads then peak_reads <= reads; end if;
        if descriptors > peak_descriptors then peak_descriptors <= descriptors; end if;
      end if;
    end if;
  end process;

  -- Count write admission through final IP data beat. Separately count packets
  -- from socket header/command to the target's tail handshake (injection for
  -- the uncached path). AXI AW through B is observed independently at the slave.
  write_occupancy: process(clk)
    type lengths is array (0 to 1) of natural;
    variable left_in_desc : lengths;
    variable head, tail : natural range 0 to 1;
    variable live, packets, issued, retired : integer;
    variable send, finish : std_ulogic;
    variable flit : dma_noc_flit_type;
    variable msg : noc_msg_type;
    variable in_write : boolean;
  begin
    if rising_edge(clk) then
      if measure_writes = '0' then
        head := 0; tail := 0; live := 0; packets := 0;
        issued := 0; retired := 0; in_write := false;
        peak_writes <= 0; peak_write_packets <= 0;
        write_packets <= 0; retired_writes <= 0;
      else
        if (bufdout_valid and bufdout_ready) = '1' then
          assert live > 0 report "write data without descriptor" severity failure;
          left_in_desc(head) := left_in_desc(head) - 1;
          if left_in_desc(head) = 0 then
            head := 1 - head; live := live - 1; retired := retired + 1;
          end if;
        end if;
        if (wr_request and wr_grant) = '1' then
          assert live < WRITE_DEPTH report "write credit overrun" severity failure;
          left_in_desc(tail) := to_integer(unsigned(wr_length));
          if SG = 0 then left_in_desc(tail) := left_in_desc(tail) / 2; end if;
          tail := 1 - tail; live := live + 1;
        end if;
        finish := '0';
        if VIA_L2 then
          if (cache_write and cache_ready) = '1' then
            packets := packets + 1; issued := issued + 1;
          end if;
          if plain_send = '1' and get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & plain_tx) = PREAMBLE_TAIL then
            finish := '1';
          end if;
        else
          if COH_MODE = ACC_COH_NONE then send := plain_send; flit := plain_tx;
          else send := llc_send; flit := llc_tx; end if;
          if send = '1' then
            case get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) is
              when PREAMBLE_HEADER =>
                msg := get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit);
                in_write := msg = DMA_FROM_DEV or msg = REQ_DMA_WRITE;
                if in_write then packets := packets + 1; issued := issued + 1; end if;
              when PREAMBLE_TAIL =>
                if in_write and COH_MODE = ACC_COH_NONE then finish := '1'; end if;
                in_write := false;
              when others => null;
            end case;
          end if;
          if COH_MODE /= ACC_COH_NONE then finish := llc_write_tail; end if;
        end if;
        if finish = '1' then packets := packets - 1; end if;
        assert packets >= 0 report "write tail without issued packet" severity failure;
        if packets > peak_write_packets then peak_write_packets <= packets; end if;
        if live > peak_writes then peak_writes <= live; end if;
        retired_writes <= retired; write_packets <= issued;
      end if;
    end if;
  end process;

  checker : process (clk)
    variable flagged : boolean := false;
    variable stalled : boolean := false;
    variable held_data : word_t;
    variable held_tag : tag_t;
    variable held_last : std_ulogic;
  begin
    if rising_edge(clk) then
      if tb_flush = '1' then
        flagged := false;
        stalled := false;
        overlap_cycles <= 0;
        paired_tails <= 0;
        write_during_read <= false;
        read_during_write <= false;
      else
        if stalled and (bufdin_valid /= '1' or bufdin_data /= held_data or
                        bufdin_tag /= held_tag or bufdin_last /= held_last) then
          err("offered read data, tag or last changed under backpressure");
        end if;
        stalled := bufdin_valid = '1' and bufdin_ready = '0';
        held_data := bufdin_data;
        held_tag := bufdin_tag;
        held_last := bufdin_last;
        if (bufdout_valid and bufdout_ready) = '1' and exp_rd < exp_wr then
          write_during_read <= true;
        end if;
        if (bufdin_valid and bufdin_ready) = '1' and w_flits_rx < w_flits_exp then
          read_during_write <= true;
        end if;
        if (bufdin_valid and bufdin_ready and bufdout_valid and bufdout_ready) = '1' then
          overlap_cycles <= overlap_cycles + 1;
          if bufdin_last = '1' and get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_snd_data_in) = PREAMBLE_TAIL then
            paired_tails <= paired_tails + 1;
          end if;
        end if;
      end if;
      if bufdin_valid = '1' and acc_soft_reset_seen = '1' and not flagged then
        flagged := true;
        err("read data offered to the accelerator after it was reset");
      end if;
      if bufdin_valid = '1' and bufdin_ready = '1' then
        if exp_rd >= exp_wr then
          err("unexpected read data beat");
        else
          if bufdin_data /= exp_data(exp_rd) then
            err("read data mismatch at beat " & integer'image(exp_rd) &
                ": got address field 0x" & integer'image(to_integer(unsigned(bufdin_data(63 downto 60)))) &
                "..., low " & integer'image(to_integer(unsigned(bufdin_data(42 downto 32)))));
          end if;
          if bufdin_tag /= exp_tag(exp_rd) then
            err("read tag mismatch at beat " & integer'image(exp_rd));
          end if;
          if bufdin_last /= exp_last(exp_rd) then
            err("read last-marker mismatch at beat " & integer'image(exp_rd));
          end if;
          exp_rd := exp_rd + 1;
        end if;
      end if;
    end if;
  end process checker;

  -----------------------------------------------------------------------------
  -- Stimulus
  -----------------------------------------------------------------------------
  stim : process
    variable e0 : integer;
    variable started : time;
    variable n  : integer;

    procedure tick (cycles : natural) is
    begin
      for i in 1 to cycles loop
        wait until rising_edge(clk);
      end loop;
    end tick;

    procedure apb_write (reg : natural; data : std_logic_vector(31 downto 0)) is
    begin
      wait until falling_edge(clk);
      apbi.paddr <= std_logic_vector(to_unsigned(reg * 4, 32));
      apbi.pwdata <= data;
      apbi.psel(0) <= '1';
      apbi.penable <= '1';
      apbi.pwrite <= '1';
      wait until falling_edge(clk);
      apbi.psel(0) <= '0';
      apbi.penable <= '0';
      apbi.pwrite <= '0';
      -- park the address bus away from PT_ADDRESS (its decode clears the TLB)
      apbi.paddr <= std_logic_vector(to_unsigned(STATUS_REG * 4, 32));
      wait until rising_edge(clk);
    end apb_write;

    procedure start_run (name : string) is
      variable k : integer := 0;
    begin
      apb_write(CMD_REG, x"00000001");
      loop
        exit when conf_done = '1';
        wait until rising_edge(clk);
        k := k + 1;
        if k > 2000 then
          err(name & ": the accelerator was never started (no conf_done)");
          exit;
        end if;
      end loop;
      tick(2);
    end start_run;

    -- Full reset, register setup and start
    procedure boot (name : string) is
    begin
      report "---- " & name severity note;
      rd_request <= '0';
      wr_request <= '0';
      tb_flush <= '1';
      rst <= '0';
      tick(5);
      exp_wr := 0;
      exp_rd := 0;
      wq_wr := 0;
      wq_rd := 0;
      w_flits_exp := 0;
      w_flits_rx := 0;
      stat_max_ot := 0;
      tb_flush <= '0';
      rst <= '1';
      -- The RTL caches initialize every set/way following reset.
      if COH_MODE /= ACC_COH_NONE then
        tick(CFG_LLC_SETS * CFG_LLC_WAYS + CFG_ACC_L2_SETS * CFG_ACC_L2_WAYS + 32);
      end if;
      tick(3);
      apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(COH_MODE, 32)));
      apb_write(P2P_REG, x"00000000");
      if SG = 1 then
        apb_write(PT_NCHUNK_REG, std_logic_vector(to_unsigned(NCHUNK, 32)));
        apb_write(PT_SHIFT_REG, std_logic_vector(to_unsigned(CHUNK_SHIFT, 32)));
        apb_write(SRC_OFFSET_REG, x"00000000");
        apb_write(DST_OFFSET_REG, x"00000000");
        apb_write(PT_ADDRESS_REG, std_logic_vector(PT_ADDR));
      else
        apb_write(SRC_OFFSET_REG, std_logic_vector(NOSG_SRC_OFFSET));
        apb_write(DST_OFFSET_REG, std_logic_vector(NOSG_DST_OFFSET));
      end if;
      start_run(name);
    end boot;

    -- Physical address of beat k of a transfer starting at flit index idx
    impure function beat_addr (idx, k : natural; is_write : boolean) return unsigned is
    begin
      if SG = 1 then
        return v2p((idx + k) * FLIT_BYTES);
      elsif is_write then
        return NOSG_DST_OFFSET + to_unsigned((idx + k) * FLIT_BYTES, 32);
      else
        return NOSG_SRC_OFFSET + to_unsigned((idx + k) * FLIT_BYTES, 32);
      end if;
    end beat_addr;

    -- Read request: index and length in DMA flits
    procedure present_read (idx, len, tag : natural; src : natural := 0; readback : boolean := false) is
      variable t : tag_t;
    begin
      if SG = 1 or DISJOINT then
        t := std_logic_vector(to_unsigned(tag mod 2**DMA_ACC_TAG_WIDTH, DMA_ACC_TAG_WIDTH));
      else
        t := (others => '0');
      end if;
      for i in 0 to len - 1 loop
        if src /= 0 then
          exp_data(exp_wr) := p2p_pattern(i);
        elsif readback then
          exp_data(exp_wr) := not pattern(beat_addr(idx, i, false));
        else
          exp_data(exp_wr) := pattern(beat_addr(idx, i, false));
        end if;
        exp_tag(exp_wr) := t;
        if i = len - 1 then
          exp_last(exp_wr) := '1';
        else
          exp_last(exp_wr) := '0';
        end if;
        exp_wr := exp_wr + 1;
      end loop;
      if SG = 1 then
        rd_index <= std_logic_vector(to_unsigned(idx, 32));
        rd_length <= std_logic_vector(to_unsigned(len, 32));
      else
        -- without scatter-gather the socket counts 32-bit words
        rd_index <= std_logic_vector(to_unsigned(idx * 2, 32));
        rd_length <= std_logic_vector(to_unsigned(len * 2, 32));
      end if;
      rd_tag_in <= t;
      rd_source <= std_logic_vector(to_unsigned(src, 6));
      rd_request <= '1';
    end present_read;

    procedure rd_req (name : string; idx, len, tag : natural; src : natural := 0; readback : boolean := false) is
      variable k : integer := 0;
    begin
      present_read(idx, len, tag, src, readback);
      loop
        wait until rising_edge(clk);
        exit when rd_grant = '1';
        k := k + 1;
        if k > 20000 then
          err(name & ": read request never granted");
          exit;
        end if;
      end loop;
      rd_request <= '0';
    end rd_req;

    -- Write request: index and length in DMA flits; data follows on bufdout
    procedure present_write (idx, len : natural) is
    begin
      for i in 0 to len - 1 loop
        wq_data(wq_wr) := pattern(beat_addr(idx, i, true));
        if check_memory then wq_data(wq_wr) := not wq_data(wq_wr); end if;
        wq_wr := wq_wr + 1;
      end loop;
      w_flits_exp := w_flits_exp + len;
      if SG = 1 then
        wr_index <= std_logic_vector(to_unsigned(idx, 32));
        wr_length <= std_logic_vector(to_unsigned(len, 32));
      else
        wr_index <= std_logic_vector(to_unsigned(idx * 2, 32));
        wr_length <= std_logic_vector(to_unsigned(len * 2, 32));
      end if;
      wr_request <= '1';
    end present_write;

    procedure wr_req (name : string; idx, len : natural) is
      variable k : integer := 0;
    begin
      present_write(idx, len);
      loop
        wait until rising_edge(clk);
        exit when wr_grant = '1';
        k := k + 1;
        if k > 20000 then
          err(name & ": write request never granted");
          exit;
        end if;
      end loop;
      wr_request <= '0';
    end wr_req;

    procedure issue_pair (ri, rn, wi, wn : natural) is
    begin
      present_read(ri, rn, 3);
      present_write(wi, wn);
      wait until rising_edge(clk);
      if (rd_grant and wr_grant) /= '1' then err("simultaneous descriptors were not accepted"); end if;
      rd_request <= '0';
      wr_request <= '0';
      -- The descriptor producer may change every field after a handshake.
      rd_index <= (others => '1');
      wr_index <= (others => '1');
      rd_length <= (others => '0');
      wr_length <= (others => '0');
      rd_tag_in <= (others => '0');
    end issue_pair;

    -- Wait until every expected beat has moved
    procedure wait_all (name : string; timeout : natural; settle : natural := 20) is
      variable k : integer := 0;
    begin
      loop
        wait until rising_edge(clk);
        exit when exp_rd = exp_wr and w_flits_rx = w_flits_exp;
        k := k + 1;
        if k > timeout then
          err(name & ": timeout, " & integer'image(exp_wr - exp_rd) & " read beats and " &
              integer'image(w_flits_exp - w_flits_rx) & " write beats missing");
          exit;
        end if;
      end loop;
      tick(settle);
    end wait_all;

    procedure verdict (name : string; e_before : integer) is
    begin
      if errors = e_before then
        report name & " PASS" severity note;
      else
        report name & " FAIL (" & integer'image(errors - e_before) & " errors)" severity note;
      end if;
    end verdict;

    procedure wait_done (name : string; signal_done : boolean := true) is
    begin
      if signal_done then
        acc_done <= '1';
        tick(1);
        acc_done <= '0';
      end if;
      for i in 0 to 100000 loop
        wait until rising_edge(clk);
        exit when bank(STATUS_REG)(STATUS_BIT_DONE) = '1';
      end loop;
      if bank(STATUS_REG)(STATUS_BIT_DONE) /= '1' then err(name & ": DONE missing"); end if;
    end wait_done;

    -- Software reset: must be taken only once nothing is in flight
    procedure soft_reset (name : string) is
      variable k : integer := 0;
    begin
      apb_write(CMD_REG, x"00000000");
      loop
        exit when acc_soft_reset_seen = '1';
        wait until rising_edge(clk);
        k := k + 1;
        if k > 20000 then
          err(name & ": software reset never taken");
          exit;
        end if;
      end loop;
      if exp_rd /= exp_wr then
        err(name & ": software reset taken with " & integer'image(exp_wr - exp_rd) &
            " read beats still in flight");
      end if;
      tick(10);
    end soft_reset;

    -- A peer sends a two-flit request. Delaying either flit must leave memory
    -- reads serviceable. Keep the FIFO head stable until it is consumed.
    procedure peer_put(flit : dma_noc_flit_type) is
    begin
      peer_input <= flit;
      peer_empty <= '0';
      for i in 1 to 100 loop
        tick(1);
        exit when peer_pop = '1';
        assert i < 100 report "peer request was not consumed" severity failure;
      end loop;
      peer_empty <= '1';
    end procedure;

    procedure peer_header(x : natural) is
    begin
      peer_put(create_header(DMA_NOC_FLIT_SIZE, TB_MEM_INFO(0).y,
        std_logic_vector(to_unsigned(x, YX_WIDTH)), TB_MEM_INFO(0).y, TB_MEM_INFO(1).x, REQ_P2P, x"00"));
    end procedure;

    procedure peer_length(words : natural) is
    begin
      peer_put(PREAMBLE_TAIL & std_logic_vector(to_unsigned(words, DMA_NOC_WIDTH)));
    end procedure;

    procedure memory_read(idx : natural) is
    begin
      rd_req("ordinary read alongside P2P", idx, 8, 3);
      for i in 1 to 1500 loop
        tick(1); exit when exp_wr = exp_rd;
        assert i < 1500 report "ordinary read blocked by P2P producer" severity failure;
      end loop;
    end procedure;

    procedure wait_peer(beats : natural) is
    begin
      for i in 1 to 1000 loop
        tick(1); exit when peer_beats = beats;
        assert i < 1000 report "missing peer payload" severity failure;
      end loop;
    end procedure;

  begin
    apbi.psel <= (others => '0');
    apbi.penable <= '0';
    apbi.paddr <= std_logic_vector(to_unsigned(STATUS_REG * 4, 32));
    apbi.pwrite <= '0';
    apbi.pwdata <= (others => '0');
    apbi.pirq <= (others => '0');
    apbi.testen <= '0';
    apbi.testrst <= '0';
    apbi.scanen <= '0';
    apbi.testoen <= '0';
    apbi.testin <= (others => '0');
    tick(2);

    report "esp_acc_dma_tb: scatter_gather = " & integer'image(SG) &
      ", CFG_DMA_MAX_READS = " & integer'image(MAX_OT) severity note;

    if PEER_TEST then
      boot("P2P producer progress");
      hold_write <= true;
      wr_ndests <= std_logic_vector(to_unsigned(1, wr_ndests'length));
      wr_req("P2P producer", 512, 8);
      wr_ndests <= (others => '0');
      if not INDEPENDENT_PRODUCER then
        -- The original producer parks the shared controller until its peer
        -- supplies a request. This is the control for the progress test.
        present_read(0, 8, 3);
        for i in 1 to 128 loop
          tick(1);
          assert rd_grant = '0' and peer_push = '0' severity failure;
        end loop;
        peer_header(1); peer_length(8); hold_write <= false;
        for i in 1 to 1000 loop
          tick(1); exit when rd_grant = '1'; assert i < 1000 severity failure;
        end loop;
        rd_request <= '0';
        wait_peer(8);
        for i in 1 to 1000 loop
          tick(1); exit when exp_rd = exp_wr; assert i < 1000 severity failure;
        end loop;
        assert errors = 0 severity failure;
        report "P2P LEGACY CONTROL PASSED";
        done <= true;
        wait;
      end if;
      memory_read(0);
      assert peer_headers = 0 and peer_beats = 0 severity failure;
      peer_header(1);
      memory_read(32);
      peer_length(8);
      memory_read(64);
      assert peer_headers = 0 report "P2P header preceded first producer beat" severity failure;
      peer_full <= '1';
      hold_write <= false;
      tick(8);
      assert peer_headers = 0 severity failure;
      peer_full <= '0';
      wait_peer(1);
      peer_full <= '1';
      tick(1);
      n := peer_beats;
      memory_read(96);
      assert peer_beats = n report "P2P advanced into full FIFO" severity failure;
      peer_full <= '0';
      wait_peer(8);
      assert peer_headers = 1 and peer_tails = 1 severity failure;
      report "P2P ordinary reads passed before consumer, between request flits, before data and during output stall";

      -- Static multicast with unequal consumer windows, two-beat packet
      -- limit and a producer descriptor boundary inside the second window.
      multicast_check <= true;
      apb_write(P2P_REG, std_logic_vector(shift_left(to_unsigned(1,32), P2P_BIT_DST_IS_P2P)));
      apb_write(MCAST_REG, std_logic_vector(shift_left(to_unsigned(1,32), MCAST_BIT_DESTS)
        or shift_left(to_unsigned(1,32), MCAST_BIT_PACKET) or shift_left(to_unsigned(1,32), MCAST_BIT_PACKET_SIZE)));
      wr_req("multicast first", 640, 4);
      peer_header(1); peer_length(3);
      memory_read(128);
      assert peer_beats = 8 and peer_headers = 1 report "multicast started with a missing consumer" severity failure;
      peer_header(2); peer_length(6);
      wait_peer(11);
      memory_read(160);
      assert peer_beats = 11 and peer_tails = 3 severity failure;
      peer_header(1); peer_length(3);
      wait_peer(12);
      wr_req("multicast continuation", 704, 2);
      acc_done <= '1'; tick(1); acc_done <= '0';
      assert bank(STATUS_REG)(STATUS_BIT_DONE) = '0' severity failure;
      wait_peer(14);
      assert peer_tails = 5 and peer_headers = 5 report "multicast packet boundaries" severity failure;
      wait_done("peer drain", false);
      soft_reset("new peer job");
      multicast_check <= false;
      apb_write(P2P_REG, x"00000000"); apb_write(MCAST_REG, x"00000000");
      start_run("P2P reset");
      wr_ndests <= std_logic_vector(to_unsigned(1, wr_ndests'length));
      wr_req("P2P reset drain", 768, 3);
      wr_ndests <= (others => '0');
      apb_write(CMD_REG, x"00000000");
      tick(10);
      assert acc_soft_reset_seen = '0' report "reset abandoned parked producer" severity failure;
      rd_request <= '1';
      for i in 1 to 8 loop tick(1); assert rd_grant = '0' report "new read during reset drain" severity failure; end loop;
      rd_request <= '0';
      peer_header(1); peer_length(7);
      wait_peer(17); tick(16);
      assert acc_soft_reset_seen = '1' report "reset failed to drain" severity failure;
      start_run("P2P restart");
      wr_ndests <= std_logic_vector(to_unsigned(1, wr_ndests'length));
      wr_req("P2P restart", 800, 1);
      wr_ndests <= (others => '0');
      tick(12);
      assert peer_headers = 6 report "unused credit leaked across jobs" severity failure;
      peer_header(1); peer_length(1);
      wait_peer(18);

      -- Both producers share an untagged accelerator payload port. A P2P
      -- descriptor must wait for an older memory write and vice versa.
      check_memory <= true;
      hold_write <= true; tick(1);
      wr_req("older memory write", 512, 4);
      wr_ndests <= std_logic_vector(to_unsigned(1, wr_ndests'length));
      present_write(896, 4);
      for i in 1 to 12 loop tick(1); assert wr_grant = '0' report "P2P bypassed a memory write" severity failure; end loop;
      hold_write <= false;
      for i in 1 to 2000 loop
        tick(1); exit when wr_grant = '1'; assert i < 2000 severity failure;
      end loop;
      peer_word_offset <= 4;
      wr_ndests <= (others => '0');
      wr_request <= '0';
      memory_read(192);
      present_write(520, 4);
      for i in 1 to 12 loop tick(1); assert wr_grant = '0' report "memory write bypassed P2P" severity failure; end loop;
      peer_header(1); peer_length(4);
      for i in 1 to 2000 loop
        tick(1); exit when wr_grant = '1'; assert i < 2000 severity failure;
      end loop;
      assert peer_beats = 22 report "memory write took the P2P data stream" severity failure;
      wr_request <= '0';
      for i in 1 to 2000 loop tick(1); exit when wq_rd = wq_wr; assert i < 2000 severity failure; end loop;
      n := 512;
      if SG = 0 then n := n + to_integer(NOSG_DST_OFFSET - NOSG_SRC_OFFSET) / FLIT_BYTES; end if;
      for i in 0 to 1 loop
        rd_req("ordinary write readback", n + 8 * i, 4, 3, 0, true);
        for j in 1 to 2000 loop tick(1); exit when exp_rd = exp_wr; assert j < 2000 severity failure; end loop;
      end loop;
      assert errors = 0 severity failure;
      report "P2P PRODUCER TB PASSED";
      done <= true;
      wait;
    end if;

    if PACKET_LLC then
      e0 := errors;
      boot("Q3 two untagged LLC origins");
      -- Adjacent virtual pages alternate physical memory tiles. Reverse the
      -- two return packets with zero ID bits and wrap the slot indices.
      m_swap <= true;
      m_latency <= 64;
      measure_reads <= true;
      for i in 0 to 3 loop
        rd_req("Q3 first", 2+i, 8, 2+i);
        rd_req("Q3 second", CHUNK_BYTES/FLIT_BYTES+3+i, 12, 9+i);
        wait_all("Q3", 2000);
      end loop;
      if peak_reads /= READ_DEPTH then err("Q3: unexpected downstream occupancy"); end if;
      measure_reads <= false;
      verdict("Q3", e0);
      done <= true;
      if errors = 0 then report "TB PASSED: two-LLC routing";
      else report "TB FAILED: two-LLC routing" severity error; end if;
      wait;
    end if;

    if SG = 1 and AXI_OT < 0 and COH_MODE = ACC_COH_NONE then
      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 20; m_swap <= false; m_bp <= false; a_bp <= false; w_bp <= false;
      boot("T1 single read");
      rd_req("T1", 3, 16, 5);
      wait_all("T1", 5000);
      verdict("T1", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 100;
      boot("T2 two back-to-back reads");
      rd_req("T2", 0, 16, 1);
      rd_req("T2", 100, 16, 2);
      wait_all("T2", 5000);
      if (MAX_OT > 1 and not DISJOINT) or (DISJOINT and READ_DEPTH = 2) then
        n := 2;
      else
        n := 1;
      end if;
      if stat_max_ot /= n then
        err("T2: memory saw at most " & integer'image(stat_max_ot) &
            " reads outstanding, expected " & integer'image(n));
      end if;
      verdict("T2", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 80; m_swap <= true;
      boot("T3 swapped responses");
      rd_req("T3", 10, 16, 3);
      rd_req("T3", 200, 24, 4);
      wait_all("T3", 5000);
      verdict("T3", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      boot("T3b swapped responses, multi-fragment");
      rd_req("T3b", 0, 600, 6);
      rd_req("T3b", 700, 200, 7);
      wait_all("T3b", 20000);
      verdict("T3b", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 20; m_swap <= false;
      boot("T4 request right after a multi-fragment grant (read)");
      rd_req("T4", 0, 600, 8);
      rd_req("T4", 700, 16, 9);
      rd_req("T4", 1000, 16, 10);
      wait_all("T4", 20000);
      verdict("T4", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      boot("T4w request right after a multi-fragment grant (write)");
      wr_req("T4w", 0, 600);
      wr_req("T4w", 700, 16);
      wr_req("T4w", 1000, 16);
      wait_all("T4w", 20000);
      verdict("T4w", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 200;
      boot("T5a software reset with reads in flight");
      rd_req("T5a", 0, 16, 1);
      rd_req("T5a", 100, 16, 2);
      tick(10);
      soft_reset("T5a");
      m_latency <= 20;
      start_run("T5a second run");
      rd_req("T5a second run", 300, 16, 3);
      wait_all("T5a", 5000);
      verdict("T5a", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 30;
      boot("T5b software reset in the middle of a multi-fragment read");
      rd_req("T5b", 0, 600, 4);
      tick(6);
      soft_reset("T5b");
      m_latency <= 20;
      start_run("T5b second run");
      rd_req("T5b second run", 800, 16, 5);
      wait_all("T5b", 20000);
      verdict("T5b", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 20;
      boot("T6 write then read");
      wr_req("T6", 50, 32);
      wr_req("T6", 90, 1);
      wait_all("T6", 5000);
      rd_req("T6", 50, 32, 11);
      rd_req("T6", 90, 1, 12);
      wait_all("T6", 5000);
      verdict("T6", e0);

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 15; m_bp <= true; a_bp <= true; w_bp <= true;
      boot("T7 random back-pressure");
      rd_req("T7", 0, 300, 1);
      rd_req("T7", 400, 40, 2);
      wr_req("T7", 1000, 300);
      rd_req("T7", 2000, 17, 3);
      wr_req("T7", 1500, 20);
      rd_req("T7", 5, 1, 4);
      rd_req("T7", 3000, 520, 5);
      wait_all("T7", 60000);
      verdict("T7", e0);
      m_bp <= false; a_bp <= false; w_bp <= false;

      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 400;
      boot("T8 P2P read while a counted read is in flight");
      rd_req("T8", 0, 16, 1);
      rd_req("T8", 0, 8, 2, 1);
      wait_all("T8", 20000);
      m_latency <= 20;
      rd_req("T8", 64, 16, 3);
      wait_all("T8", 5000);
      verdict("T8", e0);

    elsif SG = 0 and AXI_OT < 0 and COH_MODE = ACC_COH_NONE then
      -------------------------------------------------------------------------
      e0 := errors;
      m_latency <= 20;
      boot("N1 write then read (no scatter-gather)");
      wr_req("N1", 128, 8);
      wait_all("N1", 5000);
      rd_req("N1", 16, 4, 0);
      wait_all("N1", 5000);
      verdict("N1", e0);

      e0 := errors;
      boot("N2 two back-to-back reads (no scatter-gather)");
      rd_req("N2", 32, 4, 0);
      rd_req("N2", 48, 6, 0);
      wait_all("N2", 5000);
      verdict("N2", e0);

      e0 := errors;
      boot("N3 two back-to-back writes (no scatter-gather)");
      wr_req("N3", 512, 4);
      wr_req("N3", 768, 6);
      wait_all("N3", 5000);
      verdict("N3", e0);
    end if;

    e0 := errors;
    boot("D1 simultaneous streams and output readback");
    check_memory <= true;
    m_latency <= 24;
    tick(1);
    started := now;
    if DISJOINT then
      issue_pair(0, 64, 512, 64);
    else
      rd_req("D1", 0, 64, 3);
      wr_req("D1", 512, 64);
    end if;
    wait_all("D1", 3000, 0);
    report "D1 paired transfer cycles = " & integer'image((now - started) / (10 ns));
    tick(20);
    if DISJOINT and not VIA_L2 and AXI_OT /= 0 and overlap_cycles = 0 then
      err("D1: serialized payloads");
    elsif not DISJOINT and overlap_cycles /= 0 then
      err("D1: legacy socket unexpectedly overlapped");
    end if;
    if DISJOINT and VIA_L2 and not (write_during_read and read_during_write) then
      err("D1: private-cache input and output transfers did not interleave");
    end if;
    report "D1 simultaneous payload cycles = " & integer'image(overlap_cycles);
    n := 512;
    if SG = 0 then n := n + to_integer(NOSG_DST_OFFSET - NOSG_SRC_OFFSET) / FLIT_BYTES; end if;
    rd_req("D1 readback", n, 64, 7, 0, true);
    wait_all("D1 readback", 3000);
    check_memory <= false;
    verdict("D1", e0);

    if COH_MODE /= ACC_COH_NONE then
      if DISJOINT then
        e0 := errors;
        -- Align an offered read beat with a writer transfer. A cold L2 can
        -- interleave both streams without coincident beats on a free-running sink.
        hold_write <= true;
        n := overlap_cycles;
        align_read <= true;
        rd_req("C0", 4, 1, 3);
        for i in 0 to 4000 loop
          wait until rising_edge(clk);
          exit when bufdin_valid = '1';
        end loop;
        if bufdin_valid /= '1' then err("C0: read was never offered"); end if;
        wr_req("C0", 1024, 32);
        hold_write <= false;
        wait_all("C0 aligned transfer", 5000);
        align_read <= false;
        if overlap_cycles = n then err("C0: no simultaneous payload transfer"); end if;
        verdict("C0 simultaneous coherent payload", e0);

        e0 := errors;
        hold_read <= true;
        rd_req("C2", 1400, 128, 3);
        for i in 0 to 4000 loop
          wait until rising_edge(clk);
          exit when bufdin_valid = '1';
        end loop;
        if bufdin_valid /= '1' then err("C2: read was never offered"); end if;
        wr_req("C2", 2400, 96);
        acc_done <= '1';
        tick(1);
        acc_done <= '0';
        for i in 0 to 30000 loop
          wait until rising_edge(clk);
          exit when w_flits_rx = w_flits_exp;
        end loop;
        if exp_rd = exp_wr or w_flits_rx /= w_flits_exp then err("C2 stalled reader blocked writer"); end if;
        if bank(STATUS_REG)(STATUS_BIT_DONE) = '1' then err("C2 premature DONE"); end if;
        hold_read <= false;
        wait_all("C2 drain", 10000);
        wait_done("C2", false);
        soft_reset("C2 reset");
        start_run("C2 restart");
        verdict("C2 independent writer and early DONE", e0);
      end if;
      -- Exercise initial offsets, page splits, cache-line sharing by disjoint
      -- words, read backpressure, and completion through the real cache path.
      e0 := errors;
      a_bp <= true; w_bp <= true;
      if DISJOINT then
        issue_pair(1535, 263, 2049, 271);
      else
        rd_req("C1", 1535, 263, 3);
        wr_req("C1", 2049, 271);
      end if;
      wait_all("C1 page split", 100000);
      if DISJOINT then
        check_memory <= true;
        tick(1);
        issue_pair(2, 1, 3, 1);
        wait_all("C1 disjoint words", 5000);
        n := 3;
        if SG = 0 then n := n + to_integer(NOSG_DST_OFFSET - NOSG_SRC_OFFSET) / FLIT_BYTES; end if;
        rd_req("C1 modified word", n, 1, 4, 0, true);
        rd_req("C1 adjacent word", n - 1, 1, 5);
        wait_all("C1 word readbacks", 5000);
        check_memory <= false;
      end if;
      wait_done("C1");
      soft_reset("C1");
      verdict("C1 cache traffic and completion", e0);

      if PRIVATE_L2 then
        -- The two agents are the private L2 and the LLC DMA port. Produce
        -- dirty data in L2, fetch it over LLC DMA, then reverse ownership.
        e0 := errors;
        a_bp <= false; w_bp <= false;
        check_memory <= true;
        apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(ACC_COH_FULL, 32)));
        start_run("C3 private owner");
        wr_req("C3 private producer", 3200, 8);
        wait_all("C3 private producer", 3000);
        -- A Spandex store may still be in its local combining buffer. Its
        -- release fence drains that buffer, allowing other agents to recall
        -- ownership. MESI recall can probe a dirty private cache directly.
        if COH_MODE = ACC_COH_LLC or USE_SPANDEX /= 0 then
          wait_done("C3 private producer release");
        end if;
        soft_reset("C3 switch to LLC DMA");
        if COH_MODE = ACC_COH_LLC then
          apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(ACC_COH_LLC, 32)));
        else
          apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(ACC_COH_RECALL, 32)));
        end if;
        start_run("C3 shared observer");
        n := 3200;
        if SG = 0 then n := n + to_integer(NOSG_DST_OFFSET - NOSG_SRC_OFFSET) / FLIT_BYTES; end if;
        rd_req("C3 shared readback", n, 8, 5, 0, true);
        wait_all("C3 shared readback", 3000);
        check_memory <= false;
        tick(1);
        wr_req("C3 shared overwrite", 3200, 8);
        wait_all("C3 shared overwrite", 3000);
        wait_done("C3 shared done");
        soft_reset("C3 switch to private L2");
        apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(ACC_COH_FULL, 32)));
        start_run("C3 private observer");
        rd_req("C3 private readback", n, 8, 1);
        wait_all("C3 private readback", 3000);
        verdict("C3 private/LLC ownership handoff", e0);

        -- A partial recall-mode store must invalidate the clean private copy
        -- and preserve the neighboring word when the LLC merges the update.
        e0 := errors;
        soft_reset("C4 keep the private read copy");
        apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(ACC_COH_RECALL, 32)));
        start_run("C4 recall writer");
        check_memory <= true;
        tick(1);
        wr_req("C4 one word", 3201, 1);
        wait_all("C4 one word", 3000);
        wait_done("C4 recall writer");
        soft_reset("C4 switch to private L2");
        apb_write(COHERENCE_REG, std_logic_vector(to_unsigned(ACC_COH_FULL, 32)));
        start_run("C4 private observer");
        rd_req("C4 untouched neighbor", n, 1, 2);
        rd_req("C4 updated word", n + 1, 1, 3, 0, true);
        wait_all("C4 private readback", 3000);
        check_memory <= false;
        verdict("C4 partial write with a private reader", e0);
      end if;
    end if;

    if DISJOINT and AXI_OT < 0 and COH_MODE = ACC_COH_NONE then
      e0 := errors;
      boot("D2 coincident read/write tails and early DONE");
      hold_read <= true;
      hold_write <= true;
      issue_pair(0, 1, 512, 1);
      acc_done <= '1';
      tick(1);
      acc_done <= '0';
      for i in 0 to 300 loop
        wait until rising_edge(clk);
        exit when (bufdin_valid and bufdout_ready) = '1';
      end loop;
      if (bufdin_valid and bufdin_last and bufdout_ready) /= '1' then err("D2: missing held tails"); end if;
      if bank(STATUS_REG)(STATUS_BIT_DONE) = '1' then err("D2: premature DONE"); end if;
      hold_read <= false;
      hold_write <= false;
      wait_all("D2", 300);
      if paired_tails /= 1 then err("D2: tails did not retire together"); end if;
      if bank(STATUS_REG)(STATUS_BIT_DONE) /= '1' then err("D2: DONE missing after drain"); end if;
      verdict("D2", e0);

      e0 := errors;
      boot("D3 write progresses while a fragmented read is stalled");
      hold_read <= true;
      m_bp <= true; w_bp <= true;
      issue_pair(500, 550, 2000, 650);
      for i in 0 to 8000 loop
        wait until rising_edge(clk);
        exit when w_flits_rx = 650;
      end loop;
      if w_flits_rx /= 650 or exp_rd /= 0 then err("D3: stalled reader blocked writer"); end if;
      hold_read <= false;
      a_bp <= true;
      wait_all("D3", 10000);
      m_bp <= false; w_bp <= false; a_bp <= false;
      verdict("D3", e0);

      e0 := errors;
      boot("D4 read admission during a stalled write and software reset");
      hold_write <= true;
      wr_req("D4", 2048, 16);
      for i in 0 to 300 loop
        wait until rising_edge(clk);
        exit when bufdout_ready = '1';
      end loop;
      if bufdout_ready /= '1' then err("D4: write packet did not open"); end if;
      rd_req("D4", 8, 16, 4);
      apb_write(CMD_REG, x"00000000");
      tick(6);
      if acc_soft_reset_seen = '1' then err("D4: premature reset"); end if;
      hold_write <= false;
      wait_all("D4", 3000);
      if acc_soft_reset_seen /= '1' then err("D4: missing reset after drain"); end if;
      start_run("D4 restart");
      rd_req("D4 restart", 80, 2, 5);
      wait_all("D4 restart", 1000);
      verdict("D4", e0);

      e0 := errors;
      boot("D5 a read issues between packets of an older long write");
      m_latency <= 4;
      wr_req("D5", 2048, 600);
      for i in 0 to 300 loop
        wait until rising_edge(clk);
        exit when w_flits_rx /= 0;
      end loop;
      if w_flits_rx = 0 then err("D5: write did not start"); end if;
      rd_req("D5", 16, 8, 6);
      for i in 0 to 1000 loop
        wait until rising_edge(clk);
        exit when exp_rd /= 0;
      end loop;
      if exp_rd = 0 or w_flits_rx >= 600 then err("D5: read waited for the entire write descriptor"); end if;
      wait_all("D5", 5000);
      verdict("D5", e0);

      e0 := errors;
      boot("D6 read translation behind a stalled write packet");
      wr_req("D6", 512, 64);
      for i in 0 to 300 loop
        tick(1);
        exit when w_flits_rx > 0;
      end loop;
      if w_flits_rx = 0 then err("D6: write did not start"); end if;
      hold_write <= true;
      rd_req("D6", 16, 8, 6);
      tick(30);
      if exp_rd /= 0 then err("D6: read overtook an open write packet"); end if;
      hold_write <= false;
      for i in 0 to 300 loop
        tick(1);
        exit when dma_snd_wrreq = '1' and
          get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_snd_data_in) = PREAMBLE_TAIL;
        if i = 300 then err("D6: missing write tail"); end if;
      end loop;
      started := now;
      for i in 1 to 100 loop
        tick(1);
        if dma_snd_wrreq = '1' then
          if get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_snd_data_in) /= PREAMBLE_HEADER or
             get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_snd_data_in) /= DMA_TO_DEV then
            err("D6: expected read header after write tail");
          end if;
          exit;
        end if;
        if i = 100 then err("D6: missing read header"); end if;
      end loop;
      n := (now - started) / (10 ns);
      report "D6 write tail to read header cycles = " & integer'image(n);
      if SPLIT_ISSUE and n > 2 then err("D6: next translation was not ready"); end if;
      wait_all("D6", 1000);
      verdict("D6", e0);
    end if;

    if DISJOINT then
      e0 := errors;
      boot("Q1 eight disjoint reads with one independent write");
      m_latency <= 40;
      measure_reads <= true;
      started := now;
      for i in 0 to 7 loop
        rd_req("Q1", i*32, 16, i+1);
        if i = 1 then wr_req("Q1", 512, 8); end if;
      end loop;
      wait_all("Q1", 8000, 0);
      report "Q1 cycles / issued reads / accepted descriptors = " &
        integer'image((now-started)/(10 ns)) & " / " & integer'image(peak_reads) &
        " / " & integer'image(peak_descriptors);
      report "Q1 IP ready cycles without read data = " & integer'image(waiting_for_data);
      if AXI_PIPE then
        report "Q1 two uncompleted AXI read bursts = " & std_logic'image(axi_two_seen);
        if (axi_two_seen = '1') /= (READ_DEPTH = 2 and AXI_OT = 1) then
          err("Q1: incorrect occupancy between AXI AR and RLAST");
        end if;
      end if;
      if peak_reads /= READ_DEPTH or peak_descriptors /= READ_DEPTH then
        err("Q1: requested depth was not observed at the downstream interface");
      end if;
      measure_reads <= false;
      tick(20);
      verdict("Q1", e0);

      if READ_DEPTH = 2 then
        e0 := errors;
        boot("Q2 full queue, blocked IP, write progress and same-edge slot reuse");
        hold_read <= true;
        m_swap <= COH_MODE = ACC_COH_NONE and AXI_OT < 0;
        m_latency <= 60;
        rd_req("Q2", 0, 16, 2);
        rd_req("Q2 full fragment", 512, 256, 6);
        wr_req("Q2", 1024, 8);
        present_read(64, 8, 9);
        for i in 0 to 4000 loop
          tick(1);
          if rd_grant = '1' then err("Q2: overwrote a live descriptor"); exit; end if;
          exit when w_flits_rx = w_flits_exp and bufdin_valid = '1';
        end loop;
        if exp_rd /= 0 or w_flits_rx /= w_flits_exp then err("Q2: stalled IP blocked writer"); end if;
        hold_read <= false;
        for i in 0 to 1000 loop
          tick(1);
          exit when rd_grant = '1';
          if i = 1000 then err("Q2: replacement request timed out"); end if;
        end loop;
        if (bufdin_valid and bufdin_ready and bufdin_last) /= '1' then err("Q2: slot reuse missed tail"); end if;
        rd_request <= '0';
        acc_done <= '1'; tick(1); acc_done <= '0';
        if bank(STATUS_REG)(STATUS_BIT_DONE) = '1' then err("Q2: premature DONE"); end if;
        wait_all("Q2", 30000);
        wait_done("Q2", false);
        m_swap <= false;
        verdict("Q2", e0);

        e0 := errors;
        boot("Q4 software reset drains two reads before restart");
        hold_read <= true;
        rd_req("Q4", 0, 12, 11);
        rd_req("Q4", 64, 12, 12);
        apb_write(CMD_REG, x"00000000");
        tick(50);
        if acc_soft_reset_seen = '1' then err("Q4: reset with accepted reads outstanding"); end if;
        hold_read <= false;
        wait_all("Q4 drain", 5000);
        if acc_soft_reset_seen /= '1' then err("Q4: reset missing after drain"); end if;
        start_run("Q4 restart");
        rd_req("Q4 restart", 32, 8, 13);
        wait_all("Q4 restart", 5000);
        verdict("Q4", e0);
      end if;
    end if;

    if DISJOINT then
      e0 := errors;
      boot("W1 eight disjoint writes and independent reads");
      check_memory <= true;
      measure_writes <= '1';
      tick(1);
      started := now;
      issue_pair(0, 8, 512, 8);
      for i in 1 to 7 loop
        wr_req("W1", 512 + i*8, 8);
        if i = 3 then rd_req("W1", 32, 8, 5); end if;
      end loop;
      wait_all("W1", 12000, 0);
      report "W1 cycles / accepted peak / packet peak = " & integer'image((now-started)/(10 ns)) &
             " / " & integer'image(peak_writes) & " / " & integer'image(peak_write_packets);
      tick(1);
      if peak_writes /= WRITE_DEPTH or retired_writes /= 8 or write_packets /= 8 or peak_write_packets < 1 then
        err("W1: write grants, packets or retirements mismatch");
      end if;
      if AXI_OT >= 0 then
        report "W1 two AXI writes awaiting B = " & std_logic'image(axi_write_overlap);
        if axi_write_overlap /= '1' then err("W1: no two accepted AWs before B"); end if;
        for i in 0 to 1000 loop
          tick(1); exit when axi_writes_drained = '1';
          if i = 1000 then err("W1: outstanding B responses did not drain"); end if;
        end loop;
      end if;
      measure_writes <= '0';
      n := 512;
      if SG = 0 then n := n + to_integer(NOSG_DST_OFFSET - NOSG_SRC_OFFSET) / FLIT_BYTES; end if;
      rd_req("W1 all writes read back", n, 64, 7, 0, true);
      wait_all("W1 readback", 15000);
      check_memory <= false;
      verdict("W1", e0);

      if WRITE_DEPTH = 2 then
        e0 := errors;
        boot("W2 fragmented head, full queue and final-tail replacement");
        hold_write <= true; hold_read <= true; measure_writes <= '1';
        issue_pair(0, 8, 500, 257);
        wr_req("W2 second", 1024, 1);
        if READ_DEPTH = 2 then rd_req("W2 second read", 32, 8, 6); end if;
        present_write(1200, 17);
        for i in 1 to 15 loop
          tick(1);
          if wr_grant = '1' then err("W2: third descriptor accepted while full"); end if;
        end loop;
        hold_read <= false; hold_write <= false; w_bp <= true;
        n := 0;
        for i in 1 to 30000 loop
          tick(1);
          if (bufdout_valid and bufdout_ready) = '1' then n := n + 1; end if;
          exit when wr_grant = '1';
          if i = 30000 then err("W2: queue failed to release credit"); end if;
        end loop;
        if n /= 257 then err("W2: replacement did not coincide with final descriptor beat"); end if;
        wr_request <= '0';
        acc_done <= '1'; tick(1); acc_done <= '0';
        if bank(STATUS_REG)(STATUS_BIT_DONE) = '1' then err("W2: premature DONE"); end if;
        wait_all("W2 drain", 30000);
        if retired_writes /= 3 or write_packets < 4 then err("W2: fragment/descriptor accounting"); end if;
        wait_done("W2", false);
        measure_writes <= '0'; w_bp <= false;
        verdict("W2", e0);

        e0 := errors;
        boot("W3 software reset with two writes");
        hold_write <= true;
        wr_req("W3", 512, 8); wr_req("W3", 640, 12);
        apb_write(CMD_REG, x"00000000");
        tick(30);
        if acc_soft_reset_seen = '1' then err("W3: reset abandoned accepted writes"); end if;
        hold_write <= false;
        wait_all("W3 drain", 10000);
        if acc_soft_reset_seen /= '1' then err("W3: missing reset"); end if;
        start_run("W3 restart");
        wr_req("W3 restart", 768, 4); wait_all("W3 restart", 4000);
        verdict("W3", e0);
      end if;
    end if;

    if errors = 0 then
      report "TB PASSED: esp_acc_dma (scatter_gather = " & integer'image(SG) &
        ", CFG_DMA_MAX_READS = " & integer'image(MAX_OT) & ", disjoint = " & boolean'image(DISJOINT) & ", split_issue = " & boolean'image(SPLIT_ISSUE) & ", write_depth = " & integer'image(WRITE_DEPTH) & ", read_depth = " & integer'image(READ_DEPTH) & ", axi_pipe = " & boolean'image(AXI_PIPE) & ", packet_llc = " & boolean'image(PACKET_LLC) & ", coherence = " & integer'image(COH_MODE) & ", private L2 = " & boolean'image(PRIVATE_L2) & ", axi_ot = " & integer'image(AXI_OT) & ")" severity note;
    else
      report "TB FAILED: esp_acc_dma, " & integer'image(errors) & " errors (scatter_gather = " &
        integer'image(SG) & ", CFG_DMA_MAX_READS = " & integer'image(MAX_OT) & ", disjoint = " & boolean'image(DISJOINT) & ", split_issue = " & boolean'image(SPLIT_ISSUE) & ", write_depth = " & integer'image(WRITE_DEPTH) & ", read_depth = " & integer'image(READ_DEPTH) & ", axi_pipe = " & boolean'image(AXI_PIPE) & ", packet_llc = " & boolean'image(PACKET_LLC) & ", coherence = " & integer'image(COH_MODE) & ", private L2 = " & boolean'image(PRIVATE_L2) & ", axi_ot = " & integer'image(AXI_OT) & ")" severity note;
    end if;
    done <= true;
    wait;
  end process stim;

end tb;
