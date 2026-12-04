-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.amba.all;
use work.nocpackage.all;

entity ahb_dma_fence_tb is
  generic (ETH_WORD : integer := 0);
end;
architecture test of ahb_dma_fence_tb is
  signal clk : std_ulogic := '0';
  signal rst : std_ulogic := '0';
  signal bus_in : ahb_mst_in_type := ahbm_in_none;
  signal bus_out : ahb_mst_out_type;
  signal req, rsp : dma_noc_flit_type := (others => '0');
  signal empty, full : std_ulogic := '1';
  signal pop, push : std_ulogic;
  signal finished : boolean := false;
  constant X0 : local_yx := (others => '0');
  constant X1 : local_yx := std_logic_vector(to_unsigned(1, YX_WIDTH));
  constant ADDR : std_logic_vector(47 downto 0) := x"8000a0400000";
  constant DATA : std_logic_vector(63 downto 0) := x"0123456789abcdef";
  function header(x : local_yx; msg : noc_msg_type; pre : noc_preamble_type) return dma_noc_flit_type is
    variable f : dma_noc_flit_type;
  begin
    f := create_header(DMA_NOC_FLIT_SIZE, X0, x, X1, X0, msg, (others => '0'));
    f(f'high downto f'high - 1) := pre;
    return f;
  end;
begin
  clk <= not clk after 5 ns when not finished else '0';
  dut : entity work.noc2ahbmst generic map (tech => 0, hindex => 0, eth_dma => ETH_WORD,
      cacheline => 4, l2_cache_en => 0, this_coh_flit_size => COH_NOC_FLIT_SIZE)
    port map (rst => rst, clk => clk, local_y => X1, local_x => X0, ahbmi => bus_in, ahbmo => bus_out,
      coherence_req_rdreq => open, coherence_req_data_out => (others => '0'), coherence_req_empty => '1',
      coherence_fwd_wrreq => open, coherence_fwd_data_in => open, coherence_fwd_full => '0',
      coherence_rsp_snd_wrreq => open, coherence_rsp_snd_data_in => open, coherence_rsp_snd_full => '0',
      dma_rcv_rdreq => pop, dma_rcv_data_out => req, dma_rcv_empty => empty,
      dma_snd_wrreq => push, dma_snd_data_in => rsp, dma_snd_full => full,
      dma_snd_atleast_4slots => '1', dma_snd_exactly_3slots => '0');
  process
    procedure send(f : dma_noc_flit_type) is
    begin
      req <= f; empty <= '0';
      loop wait until rising_edge(clk); exit when pop = '1'; end loop;
      empty <= '1';
    end;
    procedure write_word(x : local_yx; msg : noc_msg_type; error : boolean) is
      variable f : dma_noc_flit_type := (others => '0');
    begin
      send(header(x, msg, PREAMBLE_HEADER));
      f(ADDR'range) := ADDR; send(f);
      if msg = DMA_FROM_DEV then f := (others => '0'); f(0) := '1'; send(f); end if;
      f := PREAMBLE_TAIL & DATA; send(f);
      wait until rising_edge(clk) and bus_out.htrans(1) = '1' and bus_out.hwrite = '1';
      assert bus_out.haddr = ADDR(GLOB_PHYS_ADDR_BITS-1 downto 0) report "wrong AHB address" severity failure;
      bus_in.hready <= '0';
      req <= header(x,DMA_FENCE_REQ,PREAMBLE_1FLIT); empty <= '0'; full <= '0';
      if error then bus_in.hresp <= HRESP_ERROR; end if;
      for i in 1 to 3 loop
        wait until rising_edge(clk);
        if ETH_WORD = 1 then
          assert bus_out.hsize = HSIZE_WORD and bus_out.hwdata = ahbdrivedata(DATA(31 downto 0))
            report "wrong 32-bit AHB write lanes" severity failure;
        else
          assert bus_out.hsize = HSIZE_DWORD and bus_out.hwdata = DATA
            report "wrong 64-bit AHB write lanes" severity failure;
        end if;
        assert pop = '0' and push = '0' report "early DMA reply during AHB data stall" severity failure;
      end loop;
      bus_in.hready <= '1'; wait until rising_edge(clk); bus_in.hresp <= HRESP_OKAY;
      empty <= '1'; full <= '1';
    end;
    procedure burst_error is
      variable f : dma_noc_flit_type := (others => '0');
    begin
      -- Revoke the grant on the last address phase. Its data response still
      -- belongs to this master, including the cycle in which HREADY rises.
      bus_in.hgrant(0) <= '1';
      send(header(X0, DMA_FROM_DEV, PREAMBLE_HEADER));
      f(ADDR'range) := ADDR; send(f); f := (others => '0'); f(1) := '1'; send(f);
      f := PREAMBLE_BODY & DATA; send(f);
      f := PREAMBLE_TAIL & not DATA; send(f);
      bus_in.hgrant(0) <= '0';
      -- First word's response and last word's address share this cycle.
      bus_in.hresp <= HRESP_ERROR; bus_in.hready <= '0';
      wait until rising_edge(clk); bus_in.hready <= '1';
      wait until rising_edge(clk); bus_in.hresp <= HRESP_OKAY;
      wait until rising_edge(clk); bus_in.hgrant(0) <= '1';
    end;
    procedure marker(x : local_yx; error : std_ulogic) is
      variable pad : max_noc_flit_type := (others => '0');
    begin
      req <= header(x,DMA_FENCE_REQ,PREAMBLE_1FLIT); empty <= '0'; full <= '1';
      for i in 1 to 4 loop wait until rising_edge(clk); assert pop = '0' and push = '0' severity failure; end loop;
      full <= '0'; wait until rising_edge(clk); assert pop = '1' and push = '1' severity failure;
      pad(rsp'range) := rsp;
      assert get_preamble(DMA_NOC_FLIT_SIZE,pad) = PREAMBLE_1FLIT and get_msg_type(DMA_NOC_FLIT_SIZE,pad) = DMA_FENCE_ACK severity failure;
      assert get_origin_x(DMA_NOC_FLIT_SIZE,pad) = X0 and get_origin_y(DMA_NOC_FLIT_SIZE,pad) = X1 severity failure;
      assert get_destination_x(DMA_NOC_FLIT_SIZE,pad) = x and get_destination_y(DMA_NOC_FLIT_SIZE,pad) = X0 severity failure;
      assert get_reserved_field(DMA_NOC_FLIT_SIZE,pad)(0) = error report "wrong source-specific AHB status" severity failure;
      empty <= '1'; full <= '1'; wait until rising_edge(clk); assert push = '0' severity failure;
    end;
  begin
    bus_in.hgrant(0) <= '1'; bus_in.hready <= '1'; wait for 30 ns; wait until falling_edge(clk); rst <= '1';
    write_word(X0,DMA_FROM_DEV,true); write_word(X1,REQ_DMA_WRITE,false);
    marker(X1,'0'); marker(X0,'1'); marker(X0,'0');
    write_word(X1,REQ_DMA_WRITE,true); marker(X1,'1');
    burst_error; marker(X0,'1');
    -- A one-flit marker from outside the mesh has no address beat.
    send(header((others => '1'),DMA_FENCE_REQ,PREAMBLE_1FLIT)); marker(X0,'0');
    report "PASS AHB DMA completion, delayed data response and independent writers" severity note;
    finished <= true; wait;
  end process;
  process begin wait for 10 us; assert finished report "AHB fence timeout" severity failure; wait; end process;
end;
