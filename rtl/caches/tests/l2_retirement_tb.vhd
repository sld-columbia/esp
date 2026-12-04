-- SPDX-License-Identifier: Apache-2.0
-- Private native L2 port is driven by the simulator to control backpressure.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.amba.all;
use work.nocpackage.all;

entity l2_retirement_tb is end;
architecture sim of l2_retirement_tb is
  constant xy : local_yx := (others => '0');
  signal width : integer := GLOB_PHYS_ADDR_BITS;
  signal strict : integer := CFG_CACHE_DMA_FENCE;
  signal clk : std_logic := '0';
  signal rst : std_logic := '0';
  signal si : ahb_slv_in_type := ahbs_in_none;
  signal so : ahb_slv_out_type;
  signal mosi : axi_mosi_type := axi_mosi_none;
  signal somi : axi_somi_type;
  signal req : ace_req_type;
  signal rsp : ace_resp_type := ace_resp_none;
begin
  clk <= not clk after 5 ns;
  dut: entity work.l2_wrapper generic map (
    mem_hconfig => (others => (others=>'0')), mem_info => (others => tile_mem_info_none),
    cache_x => (others=>xy), cache_y => (others=>xy), cache_tile_id => (others=>0))
    port map (clk => clk, rst => rst, local_y => xy, local_x => xy,
      pconfig=>pconfig_none,cache_id=>0,tile_id=>0,ahbsi=>si,ahbso=>so,
      ahbmi=>ahbm_in_none,ahbmo=>open,mosi=>mosi,somi=>somi,ace_req=>req,ace_resp=>rsp,
      apbi=>apb_slv_in_none,apbo=>open,flush=>'0',flush_l1=>open,fence_l2=>"00",
      coherence_req_wrreq=>open,coherence_req_data_in=>open,coherence_req_full=>'0',
      coherence_fwd_rdreq=>open,coherence_fwd_data_out=>(others=>'0'),coherence_fwd_empty=>'1',
      coherence_rsp_rcv_rdreq=>open,coherence_rsp_rcv_data_out=>(others=>'0'),coherence_rsp_rcv_empty=>'1',
      coherence_rsp_snd_wrreq=>open,coherence_rsp_snd_data_in=>open,coherence_rsp_snd_full=>'0',
      coherence_fwd_snd_wrreq=>open,coherence_fwd_snd_data_in=>open,coherence_fwd_snd_full=>'0',mon_cache=>open);
end;
