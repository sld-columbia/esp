-- SPDX-License-Identifier: Apache-2.0
-- A 32-bit DMA writer and a 64-bit native reader share a cold cache line.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.nocpackage.all;
use work.cachepackage.all;

entity dma_cache_subword_tb is
end;

architecture test of dma_cache_subword_tb is
  signal clk : std_ulogic := '0';
  signal rst, send, pop, full, empty : std_ulogic := '0';
  signal push, pull : std_ulogic;
  signal tx, rx : dma_noc_flit_type;
  signal finished : boolean := false;
  constant zero_xy : local_yx := (others => '0');
  constant one_xy : local_yx := std_logic_vector(to_unsigned(1, YX_WIDTH));
begin
  clk <= not clk after 5 ns when not finished else '0';
  push <= send and not full;
  pull <= pop and not empty;
  mem: entity work.dma_cache_test_memory
    generic map (private_l2 => false, disjoint_dma => false)
    port map (clk => clk, rst => rst, rd_cmd => '0', wr_cmd => '0',
      length => (others => '0'), address => (others => '0'), cmd_ready => open,
      l2_send => '0', l2_pop => '0', llc_send => push, llc_pop => pull,
      l2_tx => (others => '0'), llc_tx => tx, l2_full => open, l2_empty => open,
      llc_full => full, llc_empty => empty, l2_rx => open, llc_rx => rx,
      flush => '0', flushed => open, write_tail_consumed => open);

  stimulus: process
    procedure put (flit : dma_noc_flit_type) is
    begin
      tx <= flit;
      send <= '1';
      wait until rising_edge(clk) and full = '0';
      send <= '0';
    end;
    procedure get (variable flit : out dma_noc_flit_type) is
    begin
      pop <= '1';
      wait until rising_edge(clk) and empty = '0';
      flit := rx;
      pop <= '0';
    end;
    procedure header (origin : local_yx; msg : noc_msg_type) is
    begin
      put(create_header(DMA_NOC_FLIT_SIZE, zero_xy, origin, zero_xy, zero_xy,
                        msg, (others => '0'))(DMA_NOC_FLIT_SIZE - 1 downto 0));
    end;
    procedure write32 (addr : natural; data : std_logic_vector(31 downto 0)) is
    begin
      header(zero_xy, REQ_DMA_WRITE);
      put(PREAMBLE_BODY & std_logic_vector(to_unsigned(addr, DMA_NOC_WIDTH)));
      put(PREAMBLE_TAIL & x"00000000" & data);
    end;
    variable flit : dma_noc_flit_type;
  begin
    wait until rising_edge(clk);
    wait until rising_edge(clk);
    rst <= '1';
    -- External memory starts with {byte address, complement of byte address}.
    -- The two untouched lanes distinguish a subword write from a full store.
    write32(16#404#, x"decafbad");
    write32(16#408#, x"01234567");
    header(one_xy, REQ_DMA_READ);
    put(PREAMBLE_BODY & x"0000000000000400");
    put(PREAMBLE_TAIL & x"0000000000000002");
    get(flit);
    assert get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = PREAMBLE_HEADER
      and get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & flit) = one_xy
      report "wrong response header or truncated DMA destination ID" severity failure;
    get(flit);
    assert flit = PREAMBLE_BODY & x"decafbadfffffbff"
      report "first partial write damaged the low lane or lost the high lane" severity failure;
    get(flit);
    assert flit = PREAMBLE_TAIL & x"0000040801234567"
      report "second partial write damaged the high lane or lost the low lane" severity failure;
    report "DMA SUBWORD TB PASSED";
    finished <= true;
    wait;
  end process;
  watchdog: process
  begin
    wait until finished for 3 ms;
    assert finished report "cache subword test timed out" severity failure;
    wait;
  end process;
end;
