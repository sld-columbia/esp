-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
-----------------------------------------------------------------------------
-- Testbench for ESP on Xilinx ZCU102 (NB: the host ARM core is not simulated)
------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use work.libdcom.all;
use work.sim.all;
use work.amba.all;
use work.stdlib.all;
use work.devices.all;
use work.gencomp.all;
use work.grlib_config.all;
use work.sim.all;
use work.esp_global.all;
use work.socmap.all;

entity testbench is
end;

architecture behav of testbench is

  constant SIMULATION : boolean := true;

  component top is
    generic (
      SIMULATION : boolean);
    port (
      reset         : in  std_ulogic;
      chip_refclk   : in  std_ulogic;
      uart_rxd      : in  std_ulogic;
      uart_txd      : out std_ulogic;
      uart_ctsn     : in  std_ulogic;
      uart_rtsn     : out std_ulogic;
      led           : out std_logic_vector(6 downto 0);
      m_axi_awid    : out std_logic_vector(3 downto 0);
      m_axi_awaddr  : out std_logic_vector(31 downto 0);
      m_axi_awlen   : out std_logic_vector(7 downto 0);
      m_axi_awsize  : out std_logic_vector(2 downto 0);
      m_axi_awburst : out std_logic_vector(1 downto 0);
      m_axi_awlock  : out std_ulogic;
      m_axi_awcache : out std_logic_vector(3 downto 0);
      m_axi_awprot  : out std_logic_vector(2 downto 0);
      m_axi_awqos   : out std_logic_vector(3 downto 0);
      m_axi_awvalid : out std_ulogic;
      m_axi_awready : in  std_ulogic;
      m_axi_wdata   : out std_logic_vector(AXIDW - 1 downto 0);
      m_axi_wstrb   : out std_logic_vector(AXIDW/8 - 1 downto 0);
      m_axi_wlast   : out std_ulogic;
      m_axi_wvalid  : out std_ulogic;
      m_axi_wready  : in  std_ulogic;
      m_axi_bid     : in  std_logic_vector(3 downto 0);
      m_axi_bresp   : in  std_logic_vector(1 downto 0);
      m_axi_bvalid  : in  std_ulogic;
      m_axi_bready  : out std_ulogic;
      m_axi_arid    : out std_logic_vector(3 downto 0);
      m_axi_araddr  : out std_logic_vector(31 downto 0);
      m_axi_arlen   : out std_logic_vector(7 downto 0);
      m_axi_arsize  : out std_logic_vector(2 downto 0);
      m_axi_arburst : out std_logic_vector(1 downto 0);
      m_axi_arlock  : out std_ulogic;
      m_axi_arcache : out std_logic_vector(3 downto 0);
      m_axi_arprot  : out std_logic_vector(2 downto 0);
      m_axi_arqos   : out std_logic_vector(3 downto 0);
      m_axi_arvalid : out std_ulogic;
      m_axi_arready : in  std_ulogic;
      m_axi_rid     : in  std_logic_vector(3 downto 0);
      m_axi_rdata   : in  std_logic_vector(AXIDW - 1 downto 0);
      m_axi_rresp   : in  std_logic_vector(1 downto 0);
      m_axi_rlast   : in  std_ulogic;
      m_axi_rvalid  : in  std_ulogic;
      m_axi_rready  : out std_ulogic;
      mi_hready     : out std_ulogic;
      mi_hresp      : out std_logic_vector(1 downto 0);
      mi_hrdata     : out std_logic_vector(31 downto 0);
      mo_hlock      : in  std_ulogic;
      mo_htrans     : in  std_logic_vector(1 downto 0);
      mo_haddr      : in  std_logic_vector(31 downto 0);
      mo_hwrite     : in  std_ulogic;
      mo_hsize      : in  std_logic_vector(2 downto 0);
      mo_hburst     : in  std_logic_vector(2 downto 0);
      mo_hprot      : in  std_logic_vector(3 downto 0);
      mo_hwdata     : in  std_logic_vector(31 downto 0));
  end component top;

  -- PS-side DDR model (AXI slave). top.vhd moves ESP DRAM (0x8000_0000) to
  -- PS address 0x4000_0000; the model only decodes the low address bits, so
  -- ram.vhx is still seen at the start of ESP DRAM.
  signal ddr_axi_si : axi_mosi_type;
  signal ddr_axi_so : axi_somi_type;

  -- Reset and clock
  signal reset           : std_ulogic := '1';
  signal rstn            : std_ulogic;
  signal chip_refclk_int : std_logic  := '0';
  signal chip_refclk     : std_logic;

  -- UART
  signal uart_rxd  : std_ulogic;
  signal uart_txd  : std_ulogic;
  signal uart_ctsn : std_ulogic;
  signal uart_rtsn : std_ulogic;

  -- GPIO
  signal led : std_logic_vector(6 downto 0);

begin

  -- clock and reset
  reset           <= '0'                 after 2500 ns;
  chip_refclk_int <= not chip_refclk_int after 6.67 ns;
  chip_refclk     <= chip_refclk_int;

  -- UART
  uart_rxd  <= '0';
  uart_ctsn <= '0';

  -- DDR model
  rstn <= not reset;

  -- Fields not driven by top
  ddr_axi_si.aw.id(XID_WIDTH - 1 downto 4)             <= (others => '0');
  ddr_axi_si.aw.addr(GLOB_PHYS_ADDR_BITS - 1 downto 32) <= (others => '0');
  ddr_axi_si.aw.atop                                   <= (others => '0');
  ddr_axi_si.aw.region                                 <= (others => '0');
  ddr_axi_si.aw.user                                   <= (others => '0');
  ddr_axi_si.w.user                                    <= (others => '0');
  ddr_axi_si.ar.id(XID_WIDTH - 1 downto 4)             <= (others => '0');
  ddr_axi_si.ar.addr(GLOB_PHYS_ADDR_BITS - 1 downto 32) <= (others => '0');
  ddr_axi_si.ar.region                                 <= (others => '0');
  ddr_axi_si.ar.user                                   <= (others => '0');

  ddr_model : axi_ram_sim
    generic map (
      kbytes     => 2048,
      DATA_WIDTH => AXIDW,
      ADDR_WIDTH => GLOB_PHYS_ADDR_BITS,
      STRB_WIDTH => AXIDW/8
      )
    port map(
      rst        => rstn,
      clk        => chip_refclk,
      ddr_axi_si => ddr_axi_si,
      ddr_axi_so => ddr_axi_so
      );

  -- ESP top
  cpu : top
    generic map (
      SIMULATION => SIMULATION)
    port map (
      reset         => reset,
      chip_refclk   => chip_refclk,
      uart_rxd      => uart_rxd,
      uart_txd      => uart_txd,
      uart_ctsn     => uart_ctsn,
      uart_rtsn     => uart_rtsn,
      led           => led,
      m_axi_awid    => ddr_axi_si.aw.id(3 downto 0),
      m_axi_awaddr  => ddr_axi_si.aw.addr(31 downto 0),
      m_axi_awlen   => ddr_axi_si.aw.len,
      m_axi_awsize  => ddr_axi_si.aw.size,
      m_axi_awburst => ddr_axi_si.aw.burst,
      m_axi_awlock  => ddr_axi_si.aw.lock,
      m_axi_awcache => ddr_axi_si.aw.cache,
      m_axi_awprot  => ddr_axi_si.aw.prot,
      m_axi_awqos   => ddr_axi_si.aw.qos,
      m_axi_awvalid => ddr_axi_si.aw.valid,
      m_axi_awready => ddr_axi_so.aw.ready,
      m_axi_wdata   => ddr_axi_si.w.data,
      m_axi_wstrb   => ddr_axi_si.w.strb,
      m_axi_wlast   => ddr_axi_si.w.last,
      m_axi_wvalid  => ddr_axi_si.w.valid,
      m_axi_wready  => ddr_axi_so.w.ready,
      m_axi_bid     => ddr_axi_so.b.id(3 downto 0),
      m_axi_bresp   => ddr_axi_so.b.resp,
      m_axi_bvalid  => ddr_axi_so.b.valid,
      m_axi_bready  => ddr_axi_si.b.ready,
      m_axi_arid    => ddr_axi_si.ar.id(3 downto 0),
      m_axi_araddr  => ddr_axi_si.ar.addr(31 downto 0),
      m_axi_arlen   => ddr_axi_si.ar.len,
      m_axi_arsize  => ddr_axi_si.ar.size,
      m_axi_arburst => ddr_axi_si.ar.burst,
      m_axi_arlock  => ddr_axi_si.ar.lock,
      m_axi_arcache => ddr_axi_si.ar.cache,
      m_axi_arprot  => ddr_axi_si.ar.prot,
      m_axi_arqos   => ddr_axi_si.ar.qos,
      m_axi_arvalid => ddr_axi_si.ar.valid,
      m_axi_arready => ddr_axi_so.ar.ready,
      m_axi_rid     => ddr_axi_so.r.id(3 downto 0),
      m_axi_rdata   => ddr_axi_so.r.data,
      m_axi_rresp   => ddr_axi_so.r.resp,
      m_axi_rlast   => ddr_axi_so.r.last,
      m_axi_rvalid  => ddr_axi_so.r.valid,
      m_axi_rready  => ddr_axi_si.r.ready,
      mi_hready     => open,
      mi_hresp      => open,
      mi_hrdata     => open,
      mo_hlock      => '0',
      mo_htrans     => (others => '0'),
      mo_haddr      => (others => '0'),
      mo_hwrite     => '0',
      mo_hsize      => (others => '0'),
      mo_hburst     => (others => '0'),
      mo_hprot      => (others => '0'),
      mo_hwdata     => (others => '0')
      );

end;
