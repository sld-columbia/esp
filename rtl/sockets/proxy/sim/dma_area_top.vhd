-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
--
-- Expose the native socket I/O to synthesis. Fix the memory map and TLB
-- depth so the two builds differ only in the disjoint DMA generic.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.esp_global.all;

use work.amba.all;
use work.stdlib.all;
use work.devices.all;

use work.gencomp.all;
use work.genacc.all;

use work.monitor_pkg.all;
use work.nocpackage.all;
use work.cachepackage.all;
use work.tile.all;

use work.esp_acc_regmap.all;

entity dma_area_top is
  generic (disjoint_dma, split_dma_issue : boolean := false;
           disjoint_read_depth, disjoint_write_depth : integer range 1 to 2 := 1;
           independent_p2p_write : boolean := true);
  port (
    rst           : in  std_ulogic;
    clk           : in  std_ulogic;
    local_y       : in  local_yx;
    local_x       : in  local_yx;
    paddr         : in  integer range 0 to 4095;
    pmask         : in  integer range 0 to 4095;
    pirq          : in  integer range 0 to NAHBIRQ - 1;
    -- APB interface
    apbi          : in  apb_slv_in_type;
    apbo          : out apb_slv_out_type;
    -- Accelerator interface
    bank          : out bank_type(0 to MAXREGNUM - 1);
    bankdef       : in  bank_type(0 to MAXREGNUM - 1);
    acc_rst       : out std_ulogic;
    conf_done     : out std_ulogic;
    rd_request    : in  std_ulogic;
    rd_index      : in  std_logic_vector(31 downto 0);
    rd_length     : in  std_logic_vector(31 downto 0);
    rd_size       : in  std_logic_vector(2 downto 0);
    rd_source     : in  std_logic_vector(5 downto 0);
    rd_tag_in     : in  std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
    rd_grant      : out std_ulogic;
    bufdin_ready  : in  std_ulogic;
    bufdin_data   : out std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
    bufdin_valid  : out std_ulogic;
    bufdin_tag    : out std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
    bufdin_last   : out std_ulogic;
    wr_request    : in  std_ulogic;
    wr_index      : in  std_logic_vector(31 downto 0);
    wr_length     : in  std_logic_vector(31 downto 0);
    wr_size       : in  std_logic_vector(2 downto 0);
    wr_ndests     : in  std_logic_vector(5 downto 0);
    wr_grant      : out std_ulogic;
    bufdout_ready : out std_ulogic;
    bufdout_data  : in  std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
    bufdout_valid : in  std_ulogic;
    acc_done      : in  std_ulogic;
    flush         : out std_ulogic;
    acc_flush_done: in  std_ulogic;
    --Monitor signals
    mon_dvfs      : out monitor_dvfs_type;
	--Direct output of tile status
	acc_activity  : out std_ulogic;

    -- Coherent requests parallel control
    coherent_dma_read    : out std_ulogic;
    coherent_dma_write   : out std_ulogic;
    coherent_dma_length  : out addr_t;
    coherent_dma_address : out addr_t;
    coherent_dma_ready   : in  std_ulogic;
    -- NoC6->tile
    llc_coherent_dma_rcv_rdreq          : out std_ulogic;
    llc_coherent_dma_rcv_data_out       : in  dma_noc_flit_type;
    llc_coherent_dma_rcv_empty          : in  std_ulogic;
    -- tile->NoC4
    llc_coherent_dma_snd_wrreq          : out std_ulogic;
    llc_coherent_dma_snd_data_in        : out dma_noc_flit_type;
    llc_coherent_dma_snd_full           : in  std_ulogic;
    -- NoC4->tile
    dma_rcv_rdreq                       : out std_ulogic;
    dma_rcv_data_out                    : in  dma_noc_flit_type;
    dma_rcv_empty                       : in  std_ulogic;
    -- tile->NoC6
    dma_snd_wrreq                       : out std_ulogic;
    dma_snd_data_in                     : out dma_noc_flit_type;
    dma_snd_full                        : in  std_ulogic;
    -- tile->NoC5
    interrupt_wrreq                     : out std_ulogic;
    interrupt_data_in                   : out misc_noc_flit_type;
    interrupt_full                      : in  std_ulogic);

end dma_area_top;
architecture rtl of dma_area_top is
  constant RAM_TILES : tile_mem_info_vector(0 to CFG_NMEM_TILE + CFG_NSLM_TILE + CFG_NSLMDDR_TILE) := (
    0      => (x => std_logic_vector(to_unsigned(0, YX_WIDTH)),
               y => std_logic_vector(to_unsigned(0, YX_WIDTH)),
               haddr => 16#400#, hmask => 16#C00#),
    1      => (x => std_logic_vector(to_unsigned(1, YX_WIDTH)),
               y => std_logic_vector(to_unsigned(1, YX_WIDTH)),
               haddr => 16#800#, hmask => 16#C00#),
    others => tile_mem_info_none);

begin
  dut : entity work.esp_acc_dma
    generic map (tech => virtex7, mem_num => 2, mem_info => RAM_TILES,
      io_x => (others => '0'), io_y => (others => '0'), tlb_entries => 16,
      disjoint_dma => disjoint_dma, split_dma_issue => split_dma_issue,
      disjoint_read_depth => disjoint_read_depth,
      disjoint_write_depth => disjoint_write_depth,
      independent_p2p_write => independent_p2p_write)
    port map (
      rst => rst,
      clk => clk,
      local_y => local_y,
      local_x => local_x,
      paddr => paddr,
      pmask => pmask,
      pirq => pirq,
      apbi => apbi,
      apbo => apbo,
      bank => bank,
      bankdef => bankdef,
      acc_rst => acc_rst,
      conf_done => conf_done,
      rd_request => rd_request,
      rd_index => rd_index,
      rd_length => rd_length,
      rd_size => rd_size,
      rd_source => rd_source,
      rd_tag_in => rd_tag_in,
      rd_grant => rd_grant,
      bufdin_ready => bufdin_ready,
      bufdin_data => bufdin_data,
      bufdin_valid => bufdin_valid,
      bufdin_tag => bufdin_tag,
      bufdin_last => bufdin_last,
      wr_request => wr_request,
      wr_index => wr_index,
      wr_length => wr_length,
      wr_size => wr_size,
      wr_ndests => wr_ndests,
      wr_grant => wr_grant,
      bufdout_ready => bufdout_ready,
      bufdout_data => bufdout_data,
      bufdout_valid => bufdout_valid,
      acc_done => acc_done,
      flush => flush,
      acc_flush_done => acc_flush_done,
      mon_dvfs => mon_dvfs,
      acc_activity => acc_activity,
      coherent_dma_read => coherent_dma_read,
      coherent_dma_write => coherent_dma_write,
      coherent_dma_length => coherent_dma_length,
      coherent_dma_address => coherent_dma_address,
      coherent_dma_ready => coherent_dma_ready,
      llc_coherent_dma_rcv_rdreq => llc_coherent_dma_rcv_rdreq,
      llc_coherent_dma_rcv_data_out => llc_coherent_dma_rcv_data_out,
      llc_coherent_dma_rcv_empty => llc_coherent_dma_rcv_empty,
      llc_coherent_dma_snd_wrreq => llc_coherent_dma_snd_wrreq,
      llc_coherent_dma_snd_data_in => llc_coherent_dma_snd_data_in,
      llc_coherent_dma_snd_full => llc_coherent_dma_snd_full,
      dma_rcv_rdreq => dma_rcv_rdreq,
      dma_rcv_data_out => dma_rcv_data_out,
      dma_rcv_empty => dma_rcv_empty,
      dma_snd_wrreq => dma_snd_wrreq,
      dma_snd_data_in => dma_snd_data_in,
      dma_snd_full => dma_snd_full,
      interrupt_wrreq => interrupt_wrreq,
      interrupt_data_in => interrupt_data_in,
      interrupt_full => interrupt_full);
end rtl;
