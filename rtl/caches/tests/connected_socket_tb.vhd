-- SPDX-License-Identifier: Apache-2.0
-- Public APB command/DONE, real SG DMA, native accelerator + CPU peer L2,
-- LLC packet wrapper and AXI backing. CPU L1 retirement is independently stalled.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.esp_global.all;
use work.amba.all;
use work.gencomp.all;
use work.nocpackage.all;
use work.esp_acc_regmap.all;
use work.cache_link_pkg.all;
entity connected_socket_tb is end;
architecture sim of connected_socket_tb is
  constant CLOCK_PERIOD : time := 10 ns;
  subtype word is std_logic_vector(63 downto 0);
  subtype pa is std_logic_vector(GLOB_PHYS_ADDR_BITS-1 downto 0);
  constant Z : local_yx := (others=>'0');
  constant O : local_yx := std_logic_vector(to_unsigned(1,YX_WIDTH));
  constant LOW_ADDR : word := x"0000000080020000";
  function bank_address(low_word : word) return word is
    variable a : word := low_word;
  begin
    if GLOB_PHYS_ADDR_BITS=48 then a(47):='1'; else a(28):='1'; end if;
    return a;
  end;
  constant TARGET : word := bank_address(LOW_ADDR);
  constant PT : word := bank_address(x"0000000080010000");
  constant PT_NEXT : word := std_logic_vector(unsigned(PT) + 16);
  constant NEXT_LOW : word := x"cded005a7400bf18";
  constant NEXT_HIGH : word := x"52eed61224a184fb";
  constant OLD_DATA : word := x"1a2b3c4d5e6f7081";
  constant NEW_DATA : word := x"9a3b17385a01deed";
  constant LOW_DATA : word := x"dfe1683ab514296f";
  constant OTHER_HALF : word := x"871f07ee5ab4cb67";
  function memories(last : natural) return tile_mem_info_vector is
    variable v : tile_mem_info_vector(0 to last) := (others=>tile_mem_info_none);
  begin v(0).x:=Z; v(0).y:=O; return v; end;
  signal rst, clk : std_logic := '0';
  signal mode : natural range 1 to 3 := 1;
  signal stage : natural := 0;
  signal apbi : apb_slv_in_type := apb_slv_in_none;
  signal apbo : apb_slv_out_type;
  signal bank : bank_type(0 to MAXREGNUM-1);
  signal cpu : axi_mosi_type := axi_mosi_none;
  signal peer : axi_somi_type;
  signal ac : ace_req_type;
  signal cr : ace_resp_type := ace_resp_none;
  signal req_put, req_get, req_full, req_empty : pins;
  signal fwd_put, fwd_get, fwd_full, fwd_empty : pins;
  signal rsp_put, rsp_get, rsp_full, rsp_empty : pins;
  signal req_tx, req_rx, fwd_tx, fwd_rx, rsp_tx, rsp_rx : flits;
  signal dma_put, dma_get, dma_full, dma_empty, reply_put, reply_get, reply_full, reply_empty : std_logic;
  signal dma_tx, dma_rx, reply_tx, reply_rx : dma_noc_flit_type;
  signal wr, grant_wr, data_ready, data_valid, acc_done : std_logic := '0';
  signal irq, config_done, flush, flush_done : std_logic;
  signal l2_read, l2_write, l2_ready, l2_pop, l2_put, l2_valid, l2_space : std_logic;
  signal l2_in, l2_out : dma_noc_flit_type;
  signal l2_addr, l2_length, wrapper_addr, wrapper_length : pa;
  signal probe_select, probe_read, probe_ready : std_logic := '0';
  signal wrapper_read : std_logic;
  signal l2_input_ready, l2_input_valid, socket_empty, socket_full : std_logic;
  signal ar_addr : pa;
  signal ar_len : std_logic_vector(7 downto 0);
  signal ar_valid, ar_ready, r_ready, r_valid, r_last, aw_valid : std_logic;
  signal r_data : word;
  signal active_addr : word := (others=>'0');
  signal beat : natural range 0 to 2 := 2;
  signal count_low, count_target, count_pt, count_pt_next, irqs, fences, flush_starts, flushes : natural := 0;
  function bus_word(a : word; second : boolean) return word is
    variable v, bytes : word;
  begin
    if a=PT_NEXT and second then v:=NEXT_HIGH;
    elsif a=PT_NEXT then v:=NEXT_LOW;
    elsif second then v:=OTHER_HALF;
    elsif a=LOW_ADDR then v:=LOW_DATA;
    elsif a=TARGET then v:=OLD_DATA;
    elsif a=PT then v:=TARGET;
    else assert false report "unexpected LLC backing line " & to_hstring(a) severity failure; end if;
    -- This board's production LLC swaps each AXI beat on its external port.
    for i in 0 to 7 loop bytes(8*i+7 downto 8*i):=v(63-8*i downto 56-8*i); end loop;
    return bytes;
  end;
begin
  clk <= not clk after CLOCK_PERIOD/2;
  assert GLOB_CPU_AXI=1 and CFG_LLC_ENABLE=1 and CFG_CACHE_DMA_FENCE=1 and CFG_NMEM_TILE=1 and
    GLOB_CPU_RISCV=1 and ARCH_BITS=64 and COH_NOC_WIDTH=64 and DMA_NOC_WIDTH=64
    report "requires generated single-home RV64 FPGA native MESI" severity failure;
  req_link: entity work.cache_link port map(clk,rst,req_put,req_tx,req_full,req_get,req_rx,req_empty);
  fwd_link: entity work.cache_link port map(clk,rst,fwd_put,fwd_tx,fwd_full,fwd_get,fwd_rx,fwd_empty);
  rsp_link: entity work.cache_link port map(clk,rst,rsp_put,rsp_tx,rsp_full,rsp_get,rsp_rx,rsp_empty);
  req_get(0 to 1)<="00"; req_tx(2)<=(others=>'0'); req_put(2)<='0'; fwd_get(2)<='0';
  dma_request: entity work.fifo_custom generic map(depth=>4,width=>DMA_NOC_FLIT_SIZE)
    port map(clk,rst,dma_get,dma_put,dma_tx,dma_empty,dma_full,open,dma_rx);
  dma_response: entity work.fifo_custom generic map(depth=>4,width=>DMA_NOC_FLIT_SIZE)
    port map(clk,rst,reply_get,reply_put,reply_tx,reply_empty,reply_full,open,reply_rx);
  -- Same FULL mux as socketgen's noc_interface template. Other modes use
  -- the LLC DMA queues; the unused peer-to-peer input is empty.
  wrapper_read <= probe_read when probe_select='1' else l2_read;
  wrapper_addr <= PT(pa'range) when probe_select='1' else l2_addr;
  wrapper_length <= std_logic_vector(to_unsigned(4, pa'length)) when probe_select='1' else l2_length;
  l2_input_ready <= probe_ready when probe_select='1' else l2_pop when bank(COHERENCE_REG)(1 downto 0)="11" else '0';
  l2_input_valid <= l2_put when bank(COHERENCE_REG)(1 downto 0)="11" else '0';
  socket_empty <= '1' when probe_select='1' else not l2_valid when bank(COHERENCE_REG)(1 downto 0)="11" else '1';
  socket_full <= not l2_space when bank(COHERENCE_REG)(1 downto 0)="11" else '0';
  socket: entity work.esp_acc_dma
    generic map(tech=>inferred,tlb_entries=>4,mem_num=>1,mem_info=>memories(1),io_x=>Z,io_y=>Z)
    port map(rst=>rst,clk=>clk,local_x=>O,local_y=>Z,paddr=>0,pmask=>0,pirq=>1,apbi=>apbi,apbo=>apbo,
      bank=>bank,bankdef=>(others=>(others=>'0')),acc_rst=>open,conf_done=>config_done,
      rd_request=>'0',rd_index=>(others=>'0'),rd_length=>(others=>'0'),rd_size=>"011",rd_source=>(others=>'0'),
      rd_grant=>open,bufdin_ready=>'1',bufdin_data=>open,bufdin_valid=>open,
      wr_request=>wr,wr_index=>(others=>'0'),wr_length=>x"00000001",wr_size=>"011",wr_ndests=>(others=>'0'),
      wr_grant=>grant_wr,bufdout_ready=>data_ready,bufdout_data=>NEW_DATA,bufdout_valid=>data_valid,
      acc_done=>acc_done,flush=>flush,acc_flush_done=>flush_done,mon_dvfs=>open,acc_activity=>open,
      coherent_dma_read=>l2_read,coherent_dma_write=>l2_write,coherent_dma_length=>l2_length,
      coherent_dma_address=>l2_addr,coherent_dma_ready=>l2_ready,
      llc_coherent_dma_rcv_rdreq=>reply_get,llc_coherent_dma_rcv_data_out=>reply_rx,
      llc_coherent_dma_rcv_empty=>reply_empty,llc_coherent_dma_snd_wrreq=>dma_put,
      llc_coherent_dma_snd_data_in=>dma_tx,llc_coherent_dma_snd_full=>dma_full,
      dma_rcv_rdreq=>l2_pop,dma_rcv_data_out=>l2_out,dma_rcv_empty=>socket_empty,
      dma_snd_wrreq=>l2_put,dma_snd_data_in=>l2_in,dma_snd_full=>socket_full,
      interrupt_wrreq=>irq,interrupt_data_in=>open,interrupt_full=>'0');
  peer_l2: entity work.l2_wrapper
    generic map(sets=>CFG_L2_SETS,ways=>CFG_L2_WAYS,mem_hconfig=>(others=>(others=>'0')),
      mem_info=>memories(0),cache_x=>(1=>O,others=>Z),cache_y=>(others=>Z),cache_tile_id=>(1=>1,others=>0))
    port map(clk=>clk,rst=>rst,local_x=>Z,local_y=>Z,pconfig=>pconfig_none,cache_id=>0,tile_id=>0,
      ahbsi=>ahbs_in_none,ahbso=>open,ahbmi=>ahbm_in_none,ahbmo=>open,mosi=>cpu,somi=>peer,
      ace_req=>ac,ace_resp=>cr,apbi=>apb_slv_in_none,apbo=>open,flush=>'0',flush_l1=>open,fence_l2=>"00",
      coherence_req_wrreq=>req_put(0),coherence_req_data_in=>req_tx(0),coherence_req_full=>req_full(0),
      coherence_fwd_rdreq=>fwd_get(0),coherence_fwd_data_out=>fwd_rx(0),coherence_fwd_empty=>fwd_empty(0),
      coherence_rsp_rcv_rdreq=>rsp_get(0),coherence_rsp_rcv_data_out=>rsp_rx(0),coherence_rsp_rcv_empty=>rsp_empty(0),
      coherence_rsp_snd_wrreq=>rsp_put(0),coherence_rsp_snd_data_in=>rsp_tx(0),coherence_rsp_snd_full=>rsp_full(0),
      coherence_fwd_snd_wrreq=>fwd_put(0),coherence_fwd_snd_data_in=>fwd_tx(0),coherence_fwd_snd_full=>fwd_full(0),mon_cache=>open);
  accelerator_l2: entity work.l2_acc_wrapper
    generic map(sets=>CFG_L2_SETS,ways=>CFG_L2_WAYS,mem_info=>memories(0),
      cache_x=>(1=>O,others=>Z),cache_y=>(others=>Z),cache_tile_id=>(1=>1,others=>0))
    port map(clk=>clk,rst=>rst,local_x=>O,local_y=>Z,tile_id=>1,dma_read=>wrapper_read,dma_write=>l2_write,
      dma_length=>wrapper_length,dma_address=>wrapper_addr,dma_ready=>l2_ready,dma_rcv_ready=>l2_input_ready,dma_rcv_data=>l2_out,
      dma_rcv_valid=>l2_valid,dma_snd_valid=>l2_input_valid,dma_snd_data=>l2_in,dma_snd_ready=>l2_space,
      flush=>flush,aq=>'0',rl=>'0',spandex_conf=>(others=>'0'),acc_flush_done=>flush_done,
      coherence_req_wrreq=>req_put(1),coherence_req_data_in=>req_tx(1),coherence_req_full=>req_full(1),
      coherence_fwd_rdreq=>fwd_get(1),coherence_fwd_data_out=>fwd_rx(1),coherence_fwd_empty=>fwd_empty(1),
      coherence_rsp_rcv_rdreq=>rsp_get(1),coherence_rsp_rcv_data_out=>rsp_rx(1),coherence_rsp_rcv_empty=>rsp_empty(1),
      coherence_rsp_snd_wrreq=>rsp_put(1),coherence_rsp_snd_data_in=>rsp_tx(1),coherence_rsp_snd_full=>rsp_full(1),
      coherence_fwd_snd_wrreq=>fwd_put(1),coherence_fwd_snd_data_in=>fwd_tx(1),coherence_fwd_snd_full=>fwd_full(1),mon_cache=>open);
  home: entity work.llc_wrapper_axi
    generic map(sets=>CFG_LLC_SETS,ways=>CFG_LLC_WAYS,cacheline=>16,hindex=>2,pindex=>1,little_end=>GLOB_CPU_RISCV,
      nl2=>2,nllc=>1,l2_cache_en=>1,noc_xlen=>2,noc_ylen=>2,cache_tile_id=>(1=>1,others=>0),dma_tile_id=>(0=>1,others=>0),
      tile_cache_id=>(0=>0,1=>1,others=>-1),tile_dma_id=>(1=>0,others=>-1),eth_dma_id=>1,
      dma_y=>(others=>Z),dma_x=>(0=>O,others=>Z),cache_y=>(others=>Z),cache_x=>(1=>O,others=>Z))
    port map(clk=>clk,rst=>rst,local_x=>Z,local_y=>O,pconfig=>pconfig_none,
      ar_id=>open,ar_addr=>ar_addr,ar_len=>ar_len,ar_size=>open,ar_burst=>open,ar_lock=>open,ar_prot=>open,
      ar_valid=>ar_valid,ar_ready=>ar_ready,r_id=>"01",r_data=>r_data,r_resp=>"00",r_last=>r_last,r_valid=>r_valid,r_ready=>r_ready,
      aw_id=>open,aw_addr=>open,aw_len=>open,aw_size=>open,aw_burst=>open,aw_lock=>open,aw_prot=>open,
      aw_valid=>aw_valid,aw_ready=>'1',w_data=>open,w_strb=>open,w_last=>open,w_valid=>open,w_ready=>'1',
      b_id=>"01",b_resp=>"00",b_valid=>'0',b_ready=>open,apbi=>apb_slv_in_none,apbo=>open,
      coherence_req_rdreq=>req_get(2),coherence_req_data_out=>req_rx(2),coherence_req_empty=>req_empty(2),
      coherence_fwd_wrreq=>fwd_put(2),coherence_fwd_data_in=>fwd_tx(2),coherence_fwd_full=>fwd_full(2),
      coherence_rsp_snd_wrreq=>rsp_put(2),coherence_rsp_snd_data_in=>rsp_tx(2),coherence_rsp_snd_full=>rsp_full(2),
      coherence_rsp_rcv_rdreq=>rsp_get(2),coherence_rsp_rcv_data_out=>rsp_rx(2),coherence_rsp_rcv_empty=>rsp_empty(2),
      dma_rcv_rdreq=>dma_get,dma_rcv_data_out=>dma_rx,dma_rcv_empty=>dma_empty,
      dma_snd_wrreq=>reply_put,dma_snd_data_in=>reply_tx,dma_snd_full=>reply_full,
      ext_req_ready=>'0',ext_req_valid=>open,ext_req_data=>open,ext_rsp_ready=>open,ext_rsp_valid=>'0',
      ext_rsp_data=>(others=>'0'),mon_cache=>open);
  ar_ready <= '1' when beat=2 else '0';
  r_valid <= '1' when beat/=2 else '0';
  r_last <= '1' when beat=1 else '0';
  r_data <= bus_word(active_addr,beat=1) when beat/=2 else (others=>'0');
  monitor: process(clk)
    variable a : word;
    variable pre : noc_preamble_type;
  begin
    if rising_edge(clk) then
      if rst='0' then
        beat<=2; count_low<=0; count_target<=0; count_pt<=0; count_pt_next<=0; irqs<=0; fences<=0; flush_starts<=0; flushes<=0;
      else
        if irq='1' then irqs<=irqs+1; end if;
        assert not ((dma_full='1' and dma_put='1') or (dma_empty='1' and dma_get='1') or
                    (reply_full='1' and reply_put='1') or (reply_empty='1' and reply_get='1'))
          report "native DMA FIFO overflow/underflow" severity failure;
        if dma_put='1' then
          pre:=get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & dma_tx);
          if pre=PREAMBLE_HEADER or pre=PREAMBLE_1FLIT then
            assert get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & dma_tx)=Z and
              get_destination_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & dma_tx)=O severity failure;
          end if;
        end if;
        if reply_put='1' then
          pre:=get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & reply_tx);
          if pre=PREAMBLE_HEADER or pre=PREAMBLE_1FLIT then
            assert get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & reply_tx)=O and
              get_destination_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & reply_tx)=Z severity failure;
          end if;
        end if;
        if flush='1' then flush_starts<=flush_starts+1; end if;
        if flush_done='1' then flushes<=flushes+1; end if;
        if reply_put='1' and get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & reply_tx)=PREAMBLE_1FLIT and
            get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & reply_tx)=DMA_FENCE_ACK then fences<=fences+1; end if;
        assert aw_valid/='1' report "unexpected dirty line eviction from LLC" severity failure;
        if ar_ready='1' and ar_valid='1' then
          a:=std_logic_vector(resize(unsigned(ar_addr),64)); active_addr<=a; beat<=0;
          assert ar_len=x"01" severity failure;
          if a=TARGET then count_target<=count_target+1;
          elsif a=LOW_ADDR then count_low<=count_low+1;
          elsif a=PT then count_pt<=count_pt+1;
          elsif a=PT_NEXT then count_pt_next<=count_pt_next+1;
          else assert false report "unmapped AR " & to_hstring(a) severity failure; end if;
        elsif r_valid='1' and r_ready='1' then beat<=beat+1; end if;
      end if;
    end if;
  end process;
  stimulus: process
    variable granted_at : time;
    procedure tick is begin wait until falling_edge(clk); end;
    procedure write_reg(i : natural; value : std_logic_vector(31 downto 0)) is
    begin
      apbi.paddr<=std_logic_vector(to_unsigned(4*i,32)); apbi.pwdata<=value; apbi.psel(0)<='1';
      apbi.pwrite<='1'; apbi.penable<='0'; tick; apbi.penable<='1'; tick; apbi<=apb_slv_in_none; tick;
    end;
    procedure read_status(expected : std_logic_vector(31 downto 0)) is
    begin
      apbi.paddr<=std_logic_vector(to_unsigned(4*STATUS_REG,32)); apbi.psel(0)<='1';
      tick; apbi.penable<='1'; tick;
      assert apbo.prdata=expected report "wrong software-visible APB STATUS" severity failure;
      apbi<=apb_slv_in_none; tick;
    end;
    procedure accept_stalled_word(expected : word; preamble : noc_preamble_type) is
    begin
      loop wait until rising_edge(clk); exit when l2_valid='1'; end loop;
      for stall in 1 to 5 loop
        assert l2_valid='1' and l2_out=preamble & expected
          report "unstable accelerator L2 flit before READY, expected " & to_hstring(preamble & expected) &
                 " got " & to_hstring(l2_out) severity failure;
        tick;
        wait until rising_edge(clk);
      end loop;
      tick; probe_ready<='1'; wait until rising_edge(clk);
      assert l2_valid='1' and l2_out=preamble & expected report "changed accelerator L2 flit at transfer" severity failure;
      tick; probe_ready<='0';
    end;
    procedure peer_read(a, expected : word) is
    begin
      cpu.ar.addr<=a(cpu.ar.addr'range); cpu.ar.size<="011"; cpu.ar.burst<="01"; cpu.ar.prot<="000";
      cpu.ar.id<=(others=>'0'); cpu.ar.valid<='1'; cpu.r.ready<='1';
      loop wait until rising_edge(clk); exit when peer.ar.ready='1'; end loop;
      tick; cpu.ar.valid<='0';
      loop wait until rising_edge(clk); exit when peer.r.valid='1'; end loop;
      assert peer.r.data=expected and peer.r.last='1' and peer.r.resp="00"
        report "peer read " & to_hstring(a) & " expected " & to_hstring(expected) & " got " & to_hstring(peer.r.data)
        severity failure;
      tick; cpu.r.ready<='0';
    end;
  begin
    for testmode in 1 to 3 loop
      mode<=testmode; rst<='0'; stage<=0; for i in 1 to 10 loop tick; end loop; rst<='1';
      tick; stage<=1; peer_read(LOW_ADDR,LOW_DATA); peer_read(TARGET,OLD_DATA);
      stage<=2; write_reg(COHERENCE_REG,std_logic_vector(to_unsigned(testmode,32)));
      if GLOB_PHYS_ADDR_BITS>32 then write_reg(PT_ADDRESS_EXTENDED_REG,PT(63 downto 32)); end if;
      write_reg(PT_ADDRESS_REG,PT(31 downto 0)); write_reg(PT_NCHUNK_REG,x"00000001");
      write_reg(PT_SHIFT_REG,x"0000000c"); write_reg(CMD_REG,x"00000001");
      loop wait until rising_edge(clk); exit when config_done='1'; end loop;
      stage<=3; tick; wr<='1';
      loop wait until rising_edge(clk); exit when grant_wr='1'; end loop;
      granted_at := now;
      tick; wr<='0'; data_valid<='1';
      loop wait until rising_edge(clk); exit when data_ready='1'; end loop;
      tick; data_valid<='0'; acc_done<='1'; tick; acc_done<='0'; stage<=4;
      for phase in 0 to 1 loop
        loop wait until rising_edge(clk); exit when ac.ac.valid='1'; end loop;
        for hold in 1 to 12 loop
          tick;
          assert ac.ac.valid='1' and unsigned(ac.ac.addr)=unsigned(TARGET) and
            ((phase=0 and ac.ac.prot(2)='0') or (phase=1 and ac.ac.prot(2)='1')) report "unstable peer invalidation" severity failure;
          assert bank(STATUS_REG)=x"00000001" and irqs=0 and fences=0
            report "public completion passed stalled peer retirement" severity failure;
        end loop;
        read_status(x"00000001"); cr.ac.ready<='1'; tick; cr.ac.ready<='0';
      end loop;
      stage<=5;
      loop wait until rising_edge(clk); exit when irqs>0; end loop;
      assert irqs=1 and bank(STATUS_REG)=x"00000002" report "bad terminal status/IRQ" severity failure;
      report "DMA fixture cycles PA" & integer'image(GLOB_PHYS_ADDR_BITS) &
        " mode=" & integer'image(testmode) & " write-grant-to-observed-IRQ=" &
        integer'image((now-granted_at)/CLOCK_PERIOD) severity note;
      tick;
      read_status(x"00000002");
      if testmode=3 then assert flush_starts=1 and flushes=1 and fences=0 report "missing native accelerator L2 flush" severity failure;
      else assert fences=1 report "missing native LLC DMA fence" severity failure; end if;
      stage<=6; peer_read(TARGET,NEW_DATA); peer_read(LOW_ADDR,LOW_DATA);
      peer_read(std_logic_vector(unsigned(TARGET)+8),OTHER_HALF);
      assert count_target=1 and count_low=1 and count_pt=1 report "incorrect physical backing reads" severity failure;
      if testmode=3 then
        -- Read two known cache lines through the real accelerator L2.
        -- The sink observes both the body and tail before asserting READY.
        probe_select<='1'; probe_read<='1';
        loop wait until rising_edge(clk); exit when l2_ready='1'; end loop;
        tick; probe_read<='0';
        accept_stalled_word(TARGET, PREAMBLE_BODY);
        accept_stalled_word(OTHER_HALF, PREAMBLE_BODY);
        accept_stalled_word(NEXT_LOW, PREAMBLE_BODY);
        accept_stalled_word(NEXT_HIGH, PREAMBLE_TAIL);
        tick;
        assert l2_valid='0' report "extra flit after stalled tail" severity failure;
        probe_select<='0';
        assert count_pt=1 and count_pt_next=1 and count_target=1 and count_low=1
          report "incorrect physical backing reads after multi-line receive" severity failure;
        report "PASS accelerator L2 holds body and tail data and preamble through five stalled clocks per beat" severity note;
      end if;
      report "PASS connected DMA PA" & integer'image(GLOB_PHYS_ADDR_BITS) & " mode " & integer'image(testmode) &
        " target=" & to_hstring(TARGET) & " retired D+I, exact post-DONE CPU target, neighbor and low sentinel" severity note;
    end loop;
    finish;
  end process;
  process begin wait for 2 ms; assert false report "timeout mode " & integer'image(mode) & " stage " &
    integer'image(stage) & " status " & to_hstring(bank(STATUS_REG)) severity failure; wait; end process;
end;
