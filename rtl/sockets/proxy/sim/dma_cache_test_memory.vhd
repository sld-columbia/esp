-- SPDX-License-Identifier: Apache-2.0
-- A private accelerator cache and a memory-tile LLC connected by bounded
-- NoC queues. Only the external memory link is modeled.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.nocpackage.all;
use work.cachepackage.all;
use work.amba.all;
use work.genacc.all;

entity dma_cache_test_memory is
  generic (private_l2, disjoint_dma : boolean; read_depth : integer range 1 to 2 := 1);
  port (
    clk, rst, rd_cmd, wr_cmd : in std_ulogic;
    length, address : in addr_t;
    cmd_ready : out std_ulogic;
    l2_send, l2_pop, llc_send, llc_pop : in std_ulogic;
    l2_tx, llc_tx : in dma_noc_flit_type;
    l2_full, l2_empty, llc_full, llc_empty : out std_ulogic;
    l2_rx, llc_rx : out dma_noc_flit_type;
    flush : in std_ulogic;
    flushed, write_tail_consumed : out std_ulogic
  );
end;

architecture test of dma_cache_test_memory is
  constant zero_xy : local_yx := (others => '0');
  constant one_xy : local_yx := std_logic_vector(to_unsigned(1, YX_WIDTH));
  signal push, pull, vacant, blocked : std_logic_vector(0 to 3) := (others => '0');
  type coh_links is array (0 to 3) of coh_noc_flit_type;
  signal incoming, outgoing : coh_links;
  signal rx_push, rx_full : std_ulogic;
  signal receiving_write : std_ulogic;
  signal tx_pop, tx_empty : std_ulogic;
  signal rx_in, tx_out : dma_noc_flit_type;
  signal l2_valid, l2_ready : std_ulogic;
  signal link_valid, rsp_valid, rsp_ready : std_ulogic;
  signal link_data, rsp_data : std_logic_vector(CFG_MEM_LINK_BITS - 1 downto 0);
  component dma_cache_backing
    port (clk, rst, req_valid, rsp_ready : in std_logic;
          req_data : in std_logic_vector(63 downto 0);
          rsp_valid : out std_logic; rsp_data : out std_logic_vector(63 downto 0));
  end component;
begin
  assert CFG_LLC_ENABLE = 1 and CFG_MEM_LINK_BITS = 64 and CFG_CACHE_LINE_SIZE = 128
    report "cache fixture needs an enabled LLC, 128-bit lines and a 64-bit memory link" severity failure;
  coh_queues: for i in push'range generate
    q: entity work.fifo0 generic map (8, COH_NOC_FLIT_SIZE)
      port map (clk, rst, pull(i), push(i), incoming(i), vacant(i), blocked(i), outgoing(i));
  end generate;
  check_forward: process(clk)
  begin
    if rising_edge(clk) and rst = '1' and push(1) = '1' then
      if get_preamble(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & incoming(1)) = PREAMBLE_HEADER then
        assert get_destination_x(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & incoming(1)) = one_xy
          report "LLC sent a forward to the wrong private cache" severity failure;
      end if;
    end if;
  end process;
  -- The LLC DMA protocol posts writes. Observe when the LLC wrapper takes
  -- the last flit from its request FIFO; memory visibility is checked by readback.
  llc_write_stream: process(clk, rst)
  begin
    if rst = '0' then
      receiving_write <= '0';
    elsif rising_edge(clk) and tx_pop = '1' then
      case get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & tx_out) is
        when PREAMBLE_HEADER =>
          if get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & tx_out) = REQ_DMA_WRITE then
            receiving_write <= '1';
          else receiving_write <= '0'; end if;
        when PREAMBLE_TAIL => receiving_write <= '0';
        when others => null;
      end case;
    end if;
  end process;
  write_tail_consumed <= receiving_write and tx_pop when
    get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & tx_out) = PREAMBLE_TAIL else '0';
  dma_requests: entity work.fifo0 generic map (8, DMA_NOC_FLIT_SIZE)
    port map (clk, rst, tx_pop, llc_send, llc_tx, tx_empty, llc_full, tx_out);
  dma_replies: entity work.fifo0 generic map (8, DMA_NOC_FLIT_SIZE)
    port map (clk, rst, llc_pop, rx_push, rx_in, llc_empty, rx_full, llc_rx);

  with_l2: if private_l2 generate
    l2_full <= not l2_ready;
    l2_empty <= not l2_valid;
    l2: entity work.l2_acc_wrapper
      generic map (disjoint_dma => disjoint_dma, disjoint_read_depth => read_depth, sets => CFG_ACC_L2_SETS, ways => CFG_ACC_L2_WAYS,
        mem_info => (others => tile_mem_info_none), cache_y => (others => zero_xy),
        cache_x => (1 => one_xy, others => zero_xy), cache_tile_id => (others => 1))
      port map (clk => clk, rst => rst, local_x => one_xy, local_y => zero_xy, tile_id => 1,
        dma_read => rd_cmd, dma_write => wr_cmd, dma_length => length, dma_address => address,
        dma_ready => cmd_ready, dma_rcv_ready => l2_pop, dma_rcv_valid => l2_valid,
        dma_rcv_data => l2_rx, dma_snd_valid => l2_send, dma_snd_ready => l2_ready,
        dma_snd_data => l2_tx, flush => flush, acc_flush_done => flushed,
        aq => '0', rl => '0', spandex_conf => (others => '0'),
        coherence_req_wrreq => push(0), coherence_req_data_in => incoming(0), coherence_req_full => blocked(0),
        coherence_fwd_rdreq => pull(1), coherence_fwd_data_out => outgoing(1), coherence_fwd_empty => vacant(1),
        coherence_rsp_rcv_rdreq => pull(2), coherence_rsp_rcv_data_out => outgoing(2), coherence_rsp_rcv_empty => vacant(2),
        coherence_rsp_snd_wrreq => push(3), coherence_rsp_snd_data_in => incoming(3), coherence_rsp_snd_full => blocked(3),
        coherence_fwd_snd_wrreq => open, coherence_fwd_snd_data_in => open, coherence_fwd_snd_full => '0',
        mon_cache => open);
  end generate;
  no_l2: if not private_l2 generate
    l2_full <= '1';
    l2_empty <= '1';
    l2_rx <= (others => '0');
    cmd_ready <= '0';
    flushed <= '0';
  end generate;

  llc: entity work.llc_wrapper_axi
    generic map (sets => CFG_LLC_SETS, ways => CFG_LLC_WAYS, ahb_if_en => 0,
      nl2 => 1, nllc => 1, cacheline => CFG_CACHE_LINE_SIZE, little_end => 1, l2_cache_en => 1,
      cache_tile_id => (others => 1), dma_tile_id => (others => 1), tile_cache_id => (1 => 1, others => 0),
      tile_dma_id => (1 => 193, others => 0), eth_dma_id => 0, dma_y => (others => zero_xy),
      dma_x => (193 => one_xy, others => zero_xy), cache_y => (others => zero_xy), cache_x => (1 => one_xy, others => zero_xy))
    port map (clk => clk, rst => rst, local_x => zero_xy, local_y => zero_xy,
      pconfig => pconfig_none, apbi => apb_slv_in_none, apbo => open,
      ar_id => open, ar_addr => open, ar_len => open, ar_size => open, ar_burst => open,
      ar_lock => open, ar_prot => open, ar_valid => open, ar_ready => '0',
      r_id => "00", r_data => (others => '0'), r_resp => "00", r_last => '0', r_valid => '0', r_ready => open,
      aw_id => open, aw_addr => open, aw_len => open, aw_size => open, aw_burst => open,
      aw_lock => open, aw_prot => open, aw_valid => open, aw_ready => '0',
      w_data => open, w_strb => open, w_last => open, w_valid => open, w_ready => '0',
      b_id => "00", b_resp => "00", b_valid => '0', b_ready => open,
      coherence_req_rdreq => pull(0), coherence_req_data_out => outgoing(0), coherence_req_empty => vacant(0),
      coherence_fwd_wrreq => push(1), coherence_fwd_data_in => incoming(1), coherence_fwd_full => blocked(1),
      coherence_rsp_snd_wrreq => push(2), coherence_rsp_snd_data_in => incoming(2), coherence_rsp_snd_full => blocked(2),
      coherence_rsp_rcv_rdreq => pull(3), coherence_rsp_rcv_data_out => outgoing(3), coherence_rsp_rcv_empty => vacant(3),
      dma_rcv_rdreq => tx_pop, dma_rcv_data_out => tx_out, dma_rcv_empty => tx_empty,
      dma_snd_wrreq => rx_push, dma_snd_data_in => rx_in, dma_snd_full => rx_full,
      ext_req_ready => '1', ext_req_valid => link_valid, ext_req_data => link_data,
      ext_rsp_ready => rsp_ready, ext_rsp_valid => rsp_valid, ext_rsp_data => rsp_data, mon_cache => open);
  mem: dma_cache_backing port map (clk, rst, link_valid, rsp_ready, link_data, rsp_valid, rsp_data);
end;
