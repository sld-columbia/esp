-- SPDX-License-Identifier: Apache-2.0
-- The real generated Spandex component binds this deterministic fence sink.
-- Data traffic is idle; the sink controls request readiness and later retirement.
library ieee;
use ieee.std_logic_1164.all;
package spandex_fence_probe is
  signal cpu_available, fence_available, retire : std_logic := '0';
  signal offered : std_logic;
  signal requests, stores : natural := 0;
  constant write_address : std_logic_vector(31 downto 0) := x"80000100";
  constant write_data : std_logic_vector(63 downto 0) := x"89abcdef10234567";
end package;

library ieee;
use ieee.std_logic_1164.all;
use work.spandex_fence_probe.all;
architecture fence_sink of l2_spandex is
begin
  l2_cpu_req_ready <= cpu_available;
  l2_fence_ready <= fence_available;
  offered <= l2_fence_valid;
  acc_flush_done <= retire;
  flush_done <= '0';
  l2_rd_rsp_valid<='0'; l2_inval_valid<='0'; l2_req_out_valid<='0';
  l2_rsp_out_valid<='0'; l2_fwd_out_valid<='0'; l2_stats_valid<='0';
  l2_fwd_in_ready<='0'; l2_rsp_in_ready<='0'; l2_flush_ready<='1'; l2_bresp_valid<='0'; l2_stats_data<='0';
  l2_rd_rsp_data_line<=(others=>'0'); l2_inval_data_addr<=(others=>'0'); l2_inval_data_hprot<=(others=>'0');
  l2_bresp_data<=(others=>'0'); l2_req_out_data_coh_msg<=(others=>'0'); l2_req_out_data_hprot<=(others=>'0');
  l2_req_out_data_addr<=(others=>'0'); l2_req_out_data_line<=(others=>'0'); l2_req_out_data_word_mask<=(others=>'0');
  l2_rsp_out_data_coh_msg<=(others=>'0'); l2_rsp_out_data_req_id<=(others=>'0'); l2_rsp_out_data_to_req<=(others=>'0');
  l2_rsp_out_data_addr<=(others=>'0'); l2_rsp_out_data_line<=(others=>'0'); l2_rsp_out_data_word_mask<=(others=>'0');
  l2_fwd_out_data_coh_msg<=(others=>'0'); l2_fwd_out_data_req_id<=(others=>'0'); l2_fwd_out_data_to_req<=(others=>'0');
  l2_fwd_out_data_addr<=(others=>'0'); l2_fwd_out_data_line<=(others=>'0'); l2_fwd_out_data_word_mask<=(others=>'0');
  process(clk) begin
    if rising_edge(clk) then
      if rst='0' then requests<=0; stores<=0;
      else
        if l2_cpu_req_valid='1' and cpu_available='1' then
          assert l2_cpu_req_data_cpu_msg="10" and l2_cpu_req_data_addr=write_address and l2_cpu_req_data_word=write_data
            report "unexpected final store at Spandex HLS pins" severity failure;
          stores<=stores+1;
        end if;
        if l2_fence_valid='1' then
          assert stores>requests report "fence overtook the accepted final CPU-port store" severity failure;
          assert l2_fence_data="11" report "wrong accelerator Spandex fence operation" severity failure;
          if l2_fence_ready='1' then requests<=requests+1; end if;
        end if;
      end if;
    end if;
  end process;
end;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.esp_global.all;
use work.gencomp.all;
use work.amba.all;
use work.nocpackage.all;
use work.esp_acc_regmap.all;
use work.spandex_fence_probe.all;
entity spandex_fence_tb is end;
architecture sim of spandex_fence_tb is
  constant xy : local_yx := (others=>'0');
  signal clk, rst, done : std_logic := '0';
  signal apbi : apb_slv_in_type := apb_slv_in_none;
  signal apbo : apb_slv_out_type;
  signal bank : bank_type(0 to MAXREGNUM-1);
  signal flush, retired, irq : std_logic;
  signal irqs, flushes : natural := 0;
  signal wr, payload_valid : std_logic := '0';
  signal grant_wr, payload_ready, l2_read, l2_write, l2_ready, pop, push, valid, space : std_logic;
  signal addr, length : std_logic_vector(GLOB_PHYS_ADDR_BITS-1 downto 0);
  signal to_l2, from_l2 : dma_noc_flit_type;
begin
  clk<=not clk after 5 ns;
  assert GLOB_PHYS_ADDR_BITS=32 and GLOB_CPU_RISCV=1 and USE_SPANDEX=1 and CFG_LLC_ENABLE=1 and CFG_CACHE_RTL=0
    report "requires an officially generated PA32 RV64 Spandex cache configuration" severity failure;
  socket: entity work.esp_acc_dma generic map(tech=>inferred,has_l2=>1,scatter_gather=>0,
    mem_info=>(others=>tile_mem_info_none),io_x=>xy,io_y=>xy)
    port map(rst=>rst,clk=>clk,local_x=>xy,local_y=>xy,paddr=>0,pmask=>0,pirq=>1,apbi=>apbi,apbo=>apbo,
      bank=>bank,bankdef=>(others=>(others=>'0')),acc_rst=>open,conf_done=>open,
      rd_request=>'0',rd_index=>(others=>'0'),rd_length=>(others=>'0'),rd_size=>"011",rd_source=>(others=>'0'),
      rd_grant=>open,bufdin_ready=>'1',bufdin_data=>open,bufdin_valid=>open,
      wr_request=>wr,wr_index=>x"20000040",wr_length=>x"00000002",wr_size=>"011",wr_ndests=>(others=>'0'),
      wr_grant=>grant_wr,bufdout_ready=>payload_ready,bufdout_data=>write_data,bufdout_valid=>payload_valid,acc_done=>done,
      flush=>flush,acc_flush_done=>retired,mon_dvfs=>open,acc_activity=>open,
      coherent_dma_read=>l2_read,coherent_dma_write=>l2_write,coherent_dma_length=>length,coherent_dma_address=>addr,
      coherent_dma_ready=>l2_ready,llc_coherent_dma_rcv_rdreq=>open,llc_coherent_dma_rcv_data_out=>(others=>'0'),
      llc_coherent_dma_rcv_empty=>'1',llc_coherent_dma_snd_wrreq=>open,llc_coherent_dma_snd_data_in=>open,
      llc_coherent_dma_snd_full=>'0',dma_rcv_rdreq=>pop,dma_rcv_data_out=>from_l2,dma_rcv_empty=>not valid,
      dma_snd_wrreq=>push,dma_snd_data_in=>to_l2,dma_snd_full=>not space,interrupt_wrreq=>irq,
      interrupt_data_in=>open,interrupt_full=>'0');
  accel_l2: entity work.l2_acc_wrapper generic map(sets=>CFG_L2_SETS,ways=>CFG_L2_WAYS,
    mem_info=>(others=>tile_mem_info_none),cache_x=>(others=>xy),cache_y=>(others=>xy),cache_tile_id=>(others=>0))
    port map(clk=>clk,rst=>rst,local_x=>xy,local_y=>xy,tile_id=>0,
      dma_read=>l2_read,dma_write=>l2_write,dma_address=>addr,dma_length=>length,dma_ready=>l2_ready,
      dma_rcv_ready=>pop,dma_rcv_data=>from_l2,dma_rcv_valid=>valid,dma_snd_valid=>push,dma_snd_data=>to_l2,
      dma_snd_ready=>space,flush=>flush,aq=>'0',rl=>'0',spandex_conf=>(others=>'0'),acc_flush_done=>retired,
      coherence_req_wrreq=>open,coherence_req_data_in=>open,coherence_req_full=>'0',
      coherence_fwd_rdreq=>open,coherence_fwd_data_out=>(others=>'0'),coherence_fwd_empty=>'1',
      coherence_rsp_rcv_rdreq=>open,coherence_rsp_rcv_data_out=>(others=>'0'),coherence_rsp_rcv_empty=>'1',
      coherence_rsp_snd_wrreq=>open,coherence_rsp_snd_data_in=>open,coherence_rsp_snd_full=>'0',
      coherence_fwd_snd_wrreq=>open,coherence_fwd_snd_data_in=>open,coherence_fwd_snd_full=>'0',mon_cache=>open);
  process(clk) begin
    if rising_edge(clk) then
      if rst='0' then irqs<=0; flushes<=0;
      else
        if irq='1' then irqs<=irqs+1; end if;
        if flush='1' then flushes<=flushes+1; end if;
      end if;
    end if;
  end process;
  process
    procedure tick is begin wait until falling_edge(clk); end;
    procedure access_reg(i, value : natural; write_enable : std_logic) is
    begin
      apbi.psel(0)<='1'; apbi.paddr<=std_logic_vector(to_unsigned(4*i,32));
      apbi.pwrite<=write_enable; apbi.pwdata<=std_logic_vector(to_unsigned(value,32));
      tick; apbi.penable<='1'; tick;
      if write_enable='0' then assert unsigned(apbo.prdata)=value report "wrong software-visible terminal status" severity failure; end if;
      apbi<=apb_slv_in_none; tick;
    end;
  begin
    for i in 1 to 5 loop tick; end loop; rst<='1'; tick;
    access_reg(COHERENCE_REG,3,'1');
    for job in 1 to 2 loop
      cpu_available<='0';
      if job=1 then fence_available<='1'; else fence_available<='0'; end if;
      access_reg(CMD_REG,1,'1'); access_reg(STATUS_REG,1,'0');
      wr<='1'; loop wait until rising_edge(clk); exit when grant_wr='1'; end loop;
      tick; wr<='0'; cpu_available<='1'; payload_valid<='1';
      loop tick; exit when payload_ready='1'; end loop;
      -- Accelerator DONE and its last data beat sample on the same rising edge.
      done<='1'; tick; done<='0'; payload_valid<='0'; cpu_available<='0';
      assert stores=job report "missing last socket write at native HLS CPU port" severity failure;
      for i in 1 to 8 loop tick; assert offered='0' and requests=job-1 severity failure; end loop;
      assert flushes=job severity failure; cpu_available<='1';
      if job=2 then
        for i in 1 to 8 loop
          tick; assert offered='1' and requests=job-1 and irqs=job-1
            report "Spandex request not kept valid under backpressure" severity failure;
        end loop;
        access_reg(STATUS_REG,1,'0'); fence_available<='1';
      end if;
      for i in 1 to 8 loop tick; end loop;
      assert requests=job and offered='0' report "duplicated or missing accelerator Spandex fence: expected total " & integer'image(job) & " got " & integer'image(requests) severity failure;
      assert irqs=job-1 severity failure; access_reg(STATUS_REG,1,'0');
      retire<='1'; tick; retire<='0';
      for i in 1 to 8 loop tick; end loop;
      access_reg(STATUS_REG,2,'0');
      assert irqs=job and requests=job and flushes=job report "expected exactly one fence, completion and IRQ per command" severity failure;
      access_reg(CMD_REG,0,'1'); access_reg(STATUS_REG,0,'0');
    end loop;
    report "PASS PA32 Spandex accelerator wrapper final store with concurrent accelerator DONE, immediate and stalled fence, one handshake and late APB DONE/IRQ per job" severity note;
    finish;
  end process;
  process begin wait for 5 us; assert false report "Spandex handshake timeout" severity failure; wait; end process;
end;
