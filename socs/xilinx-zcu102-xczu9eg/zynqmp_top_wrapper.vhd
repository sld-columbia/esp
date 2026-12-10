-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.grlib_config.all;
use work.stdlib.all;
use work.amba.all;
use work.gencomp.all;
use work.config.all;
use work.esp_global.all;
use work.socmap.all;

entity zynqmp_top_wrapper is
  port (
    uart_rxd         : in    std_ulogic;
    uart_txd         : out   std_ulogic;
    uart_ctsn        : in    std_ulogic;
    uart_rtsn        : out   std_ulogic;
    switch           : in    std_logic_vector(7 downto 0);
    led              : out   std_logic_vector(6 downto 0)
    );

end zynqmp_top_wrapper;

architecture rtl of zynqmp_top_wrapper is

  component top is
    generic (
      SIMULATION : boolean);
    port (
      reset       : in  std_ulogic;
      chip_refclk : in  std_ulogic;
      uart_rxd    : in  std_ulogic;
      uart_txd    : out std_ulogic;
      uart_ctsn   : in  std_ulogic;
      uart_rtsn   : out std_ulogic;
      led         : out std_logic_vector(6 downto 0);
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
      mi_hready   : out std_ulogic;
      mi_hresp    : out std_logic_vector(1 downto 0);
      mi_hrdata   : out std_logic_vector(31 downto 0);
      mo_hlock    : in  std_ulogic;
      mo_htrans   : in  std_logic_vector(1 downto 0);
      mo_haddr    : in  std_logic_vector(31 downto 0);
      mo_hwrite   : in  std_ulogic;
      mo_hsize    : in  std_logic_vector(2 downto 0);
      mo_hburst   : in  std_logic_vector(2 downto 0);
      mo_hprot    : in  std_logic_vector(3 downto 0);
      mo_hwdata   : in  std_logic_vector(31 downto 0));
  end component top;

  component zynqmpsoc is
    port (
      peripheral_reset_0         : out std_logic_vector (0 to 0);
      pl_clk0                    : out std_logic;
      dip_switches_8bits_tri_i   : in  std_logic_vector(7 downto 0);
      s_axi_esp_awid      : in  std_logic_vector(3 downto 0);
      s_axi_esp_awaddr    : in  std_logic_vector(31 downto 0);
      s_axi_esp_awlen     : in  std_logic_vector(7 downto 0);
      s_axi_esp_awsize    : in  std_logic_vector(2 downto 0);
      s_axi_esp_awburst   : in  std_logic_vector(1 downto 0);
      s_axi_esp_awlock    : in  std_logic_vector(0 to 0);
      s_axi_esp_awcache   : in  std_logic_vector(3 downto 0);
      s_axi_esp_awprot    : in  std_logic_vector(2 downto 0);
      s_axi_esp_awqos     : in  std_logic_vector(3 downto 0);
      s_axi_esp_awvalid   : in  std_logic;
      s_axi_esp_awready   : out std_logic;
      s_axi_esp_wdata     : in  std_logic_vector(AXIDW - 1 downto 0);
      s_axi_esp_wstrb     : in  std_logic_vector(AXIDW/8 - 1 downto 0);
      s_axi_esp_wlast     : in  std_logic;
      s_axi_esp_wvalid    : in  std_logic;
      s_axi_esp_wready    : out std_logic;
      s_axi_esp_bid       : out std_logic_vector(3 downto 0);
      s_axi_esp_bresp     : out std_logic_vector(1 downto 0);
      s_axi_esp_bvalid    : out std_logic;
      s_axi_esp_bready    : in  std_logic;
      s_axi_esp_arid      : in  std_logic_vector(3 downto 0);
      s_axi_esp_araddr    : in  std_logic_vector(31 downto 0);
      s_axi_esp_arlen     : in  std_logic_vector(7 downto 0);
      s_axi_esp_arsize    : in  std_logic_vector(2 downto 0);
      s_axi_esp_arburst   : in  std_logic_vector(1 downto 0);
      s_axi_esp_arlock    : in  std_logic_vector(0 to 0);
      s_axi_esp_arcache   : in  std_logic_vector(3 downto 0);
      s_axi_esp_arprot    : in  std_logic_vector(2 downto 0);
      s_axi_esp_arqos     : in  std_logic_vector(3 downto 0);
      s_axi_esp_arvalid   : in  std_logic;
      s_axi_esp_arready   : out std_logic;
      s_axi_esp_rid       : out std_logic_vector(3 downto 0);
      s_axi_esp_rdata     : out std_logic_vector(AXIDW - 1 downto 0);
      s_axi_esp_rresp     : out std_logic_vector(1 downto 0);
      s_axi_esp_rlast     : out std_logic;
      s_axi_esp_rvalid    : out std_logic;
      s_axi_esp_rready    : in  std_logic;
      m_ahb_0_haddr              : out std_logic_vector (31 downto 0);
      m_ahb_0_hburst             : out std_logic_vector (2 downto 0);
      m_ahb_0_hmastlock          : out std_logic;
      m_ahb_0_hprot              : out std_logic_vector (3 downto 0);
      m_ahb_0_hrdata             : in  std_logic_vector (31 downto 0);
      m_ahb_0_hready             : in  std_logic;
      m_ahb_0_hresp              : in  std_logic;
      m_ahb_0_hsize              : out std_logic_vector (2 downto 0);
      m_ahb_0_htrans             : out std_logic_vector (1 downto 0);
      m_ahb_0_hwdata             : out std_logic_vector (31 downto 0);
      m_ahb_0_hwrite             : out std_logic);
  end component zynqmpsoc;

  -- Clock and reset
  signal reset       : std_ulogic;
  signal chip_refclk : std_ulogic;

  -- AXI: ESP memory tile -> PS DDR
  signal m_axi_awid    : std_logic_vector(3 downto 0);
  signal m_axi_awaddr  : std_logic_vector(31 downto 0);
  signal m_axi_awlen   : std_logic_vector(7 downto 0);
  signal m_axi_awsize  : std_logic_vector(2 downto 0);
  signal m_axi_awburst : std_logic_vector(1 downto 0);
  signal m_axi_awlock  : std_ulogic;
  signal m_axi_awcache : std_logic_vector(3 downto 0);
  signal m_axi_awprot  : std_logic_vector(2 downto 0);
  signal m_axi_awqos   : std_logic_vector(3 downto 0);
  signal m_axi_awvalid : std_ulogic;
  signal m_axi_awready : std_ulogic;
  signal m_axi_wdata   : std_logic_vector(AXIDW - 1 downto 0);
  signal m_axi_wstrb   : std_logic_vector(AXIDW/8 - 1 downto 0);
  signal m_axi_wlast   : std_ulogic;
  signal m_axi_wvalid  : std_ulogic;
  signal m_axi_wready  : std_ulogic;
  signal m_axi_bid     : std_logic_vector(3 downto 0);
  signal m_axi_bresp   : std_logic_vector(1 downto 0);
  signal m_axi_bvalid  : std_ulogic;
  signal m_axi_bready  : std_ulogic;
  signal m_axi_arid    : std_logic_vector(3 downto 0);
  signal m_axi_araddr  : std_logic_vector(31 downto 0);
  signal m_axi_arlen   : std_logic_vector(7 downto 0);
  signal m_axi_arsize  : std_logic_vector(2 downto 0);
  signal m_axi_arburst : std_logic_vector(1 downto 0);
  signal m_axi_arlock  : std_ulogic;
  signal m_axi_arcache : std_logic_vector(3 downto 0);
  signal m_axi_arprot  : std_logic_vector(2 downto 0);
  signal m_axi_arqos   : std_logic_vector(3 downto 0);
  signal m_axi_arvalid : std_ulogic;
  signal m_axi_arready : std_ulogic;
  signal m_axi_rid     : std_logic_vector(3 downto 0);
  signal m_axi_rdata   : std_logic_vector(AXIDW - 1 downto 0);
  signal m_axi_rresp   : std_logic_vector(1 downto 0);
  signal m_axi_rlast   : std_ulogic;
  signal m_axi_rvalid  : std_ulogic;
  signal m_axi_rready  : std_ulogic;

  -- AHB master inputs
  signal mi_hready : std_ulogic;                          -- transfer done
  signal mi_hresp  : std_logic_vector(1 downto 0);        -- response type
  signal mi_hrdata : std_logic_vector(31 downto 0);       -- read data bus

  -- AHB master outputs
  signal mo_hlock  : std_ulogic;                          -- lock request
  signal mo_htrans : std_logic_vector(1 downto 0);        -- transfer type
  signal mo_haddr  : std_logic_vector(31 downto 0);       -- address bus (byte)
  signal mo_hwrite : std_ulogic;                          -- read/write
  signal mo_hsize  : std_logic_vector(2 downto 0);        -- transfer size
  signal mo_hburst : std_logic_vector(2 downto 0);        -- burst type
  signal mo_hprot  : std_logic_vector(3 downto 0);        -- protection control
  signal mo_hwdata : std_logic_vector(31 downto 0);       -- write data bus

begin

  esptop_i : top
    generic map (
      simulation => false)
    port map (
      reset       => reset,
      chip_refclk => chip_refclk,
      uart_rxd    => uart_rxd,
      uart_txd    => uart_txd,
      uart_ctsn   => uart_ctsn,
      uart_rtsn   => uart_rtsn,
      led         => led,
      m_axi_awid    => m_axi_awid,
      m_axi_awaddr  => m_axi_awaddr,
      m_axi_awlen   => m_axi_awlen,
      m_axi_awsize  => m_axi_awsize,
      m_axi_awburst => m_axi_awburst,
      m_axi_awlock  => m_axi_awlock,
      m_axi_awcache => m_axi_awcache,
      m_axi_awprot  => m_axi_awprot,
      m_axi_awqos   => m_axi_awqos,
      m_axi_awvalid => m_axi_awvalid,
      m_axi_awready => m_axi_awready,
      m_axi_wdata   => m_axi_wdata,
      m_axi_wstrb   => m_axi_wstrb,
      m_axi_wlast   => m_axi_wlast,
      m_axi_wvalid  => m_axi_wvalid,
      m_axi_wready  => m_axi_wready,
      m_axi_bid     => m_axi_bid,
      m_axi_bresp   => m_axi_bresp,
      m_axi_bvalid  => m_axi_bvalid,
      m_axi_bready  => m_axi_bready,
      m_axi_arid    => m_axi_arid,
      m_axi_araddr  => m_axi_araddr,
      m_axi_arlen   => m_axi_arlen,
      m_axi_arsize  => m_axi_arsize,
      m_axi_arburst => m_axi_arburst,
      m_axi_arlock  => m_axi_arlock,
      m_axi_arcache => m_axi_arcache,
      m_axi_arprot  => m_axi_arprot,
      m_axi_arqos   => m_axi_arqos,
      m_axi_arvalid => m_axi_arvalid,
      m_axi_arready => m_axi_arready,
      m_axi_rid     => m_axi_rid,
      m_axi_rdata   => m_axi_rdata,
      m_axi_rresp   => m_axi_rresp,
      m_axi_rlast   => m_axi_rlast,
      m_axi_rvalid  => m_axi_rvalid,
      m_axi_rready  => m_axi_rready,
      mi_hready   => mi_hready,
      mi_hresp    => mi_hresp,
      mi_hrdata   => mi_hrdata,
      mo_hlock    => mo_hlock,
      mo_htrans   => mo_htrans,
      mo_haddr    => mo_haddr,
      mo_hwrite   => mo_hwrite,
      mo_hsize    => mo_hsize,
      mo_hburst   => mo_hburst,
      mo_hprot    => mo_hprot,
      mo_hwdata   => mo_hwdata);

  zynqmpsoc_i : zynqmpsoc
    port map (
      peripheral_reset_0(0)      => reset,
      pl_clk0                    => chip_refclk,
      dip_switches_8bits_tri_i   => switch,
      s_axi_esp_awid      => m_axi_awid,
      s_axi_esp_awaddr    => m_axi_awaddr,
      s_axi_esp_awlen     => m_axi_awlen,
      s_axi_esp_awsize    => m_axi_awsize,
      s_axi_esp_awburst   => m_axi_awburst,
      s_axi_esp_awlock(0) => m_axi_awlock,
      s_axi_esp_awcache   => m_axi_awcache,
      s_axi_esp_awprot    => m_axi_awprot,
      s_axi_esp_awqos     => m_axi_awqos,
      s_axi_esp_awvalid   => m_axi_awvalid,
      s_axi_esp_awready   => m_axi_awready,
      s_axi_esp_wdata     => m_axi_wdata,
      s_axi_esp_wstrb     => m_axi_wstrb,
      s_axi_esp_wlast     => m_axi_wlast,
      s_axi_esp_wvalid    => m_axi_wvalid,
      s_axi_esp_wready    => m_axi_wready,
      s_axi_esp_bid       => m_axi_bid,
      s_axi_esp_bresp     => m_axi_bresp,
      s_axi_esp_bvalid    => m_axi_bvalid,
      s_axi_esp_bready    => m_axi_bready,
      s_axi_esp_arid      => m_axi_arid,
      s_axi_esp_araddr    => m_axi_araddr,
      s_axi_esp_arlen     => m_axi_arlen,
      s_axi_esp_arsize    => m_axi_arsize,
      s_axi_esp_arburst   => m_axi_arburst,
      s_axi_esp_arlock(0) => m_axi_arlock,
      s_axi_esp_arcache   => m_axi_arcache,
      s_axi_esp_arprot    => m_axi_arprot,
      s_axi_esp_arqos     => m_axi_arqos,
      s_axi_esp_arvalid   => m_axi_arvalid,
      s_axi_esp_arready   => m_axi_arready,
      s_axi_esp_rid       => m_axi_rid,
      s_axi_esp_rdata     => m_axi_rdata,
      s_axi_esp_rresp     => m_axi_rresp,
      s_axi_esp_rlast     => m_axi_rlast,
      s_axi_esp_rvalid    => m_axi_rvalid,
      s_axi_esp_rready    => m_axi_rready,
      m_ahb_0_haddr              => mo_haddr,
      m_ahb_0_hburst             => mo_hburst,
      m_ahb_0_hmastlock          => mo_hlock,
      m_ahb_0_hprot              => mo_hprot,
      m_ahb_0_hrdata             => mi_hrdata,
      m_ahb_0_hready             => mi_hready,
      m_ahb_0_hresp              => mi_hresp(0),
      m_ahb_0_hsize              => mo_hsize,
      m_ahb_0_htrans             => mo_htrans,
      m_ahb_0_hwdata             => mo_hwdata,
      m_ahb_0_hwrite             => mo_hwrite);

end;
