-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
------------------------------------------------------------------------------
--  ESP - xilinx - zcu102
------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.grlib_config.all;
use work.amba.all;
use work.stdlib.all;
use work.devices.all;
use work.gencomp.all;
use work.misc.all;
use work.nocpackage.all;
use work.cachepackage.all;
use work.config.all;
use work.esp_global.all;
use work.socmap.all;
use work.tiles_pkg.all;

entity top is
  generic (
    SIMULATION : boolean := false
    );
  port (
    reset            : in    std_ulogic;
    chip_refclk      : in    std_ulogic;  -- ZYNQ MP PL clock (configured to 75MHz)
    uart_rxd         : in    std_ulogic;  -- UART1_RX (u1i.rxd)
    uart_txd         : out   std_ulogic;  -- UART1_TX (u1o.txd)
    uart_ctsn        : in    std_ulogic;  -- UART1_RTSN (u1i.ctsn)
    uart_rtsn        : out   std_ulogic;  -- UART1_RTSN (u1o.rtsn)
    led              : out   std_logic_vector(6 downto 0);
    -- AXI master: ESP memory tile -> PS-side DDR4 (through S_AXI_HPC0_FPD)
    m_axi_awid       : out   std_logic_vector(3 downto 0);
    m_axi_awaddr     : out   std_logic_vector(31 downto 0);
    m_axi_awlen      : out   std_logic_vector(7 downto 0);
    m_axi_awsize     : out   std_logic_vector(2 downto 0);
    m_axi_awburst    : out   std_logic_vector(1 downto 0);
    m_axi_awlock     : out   std_ulogic;
    m_axi_awcache    : out   std_logic_vector(3 downto 0);
    m_axi_awprot     : out   std_logic_vector(2 downto 0);
    m_axi_awqos      : out   std_logic_vector(3 downto 0);
    m_axi_awvalid    : out   std_ulogic;
    m_axi_awready    : in    std_ulogic;
    m_axi_wdata      : out   std_logic_vector(AXIDW - 1 downto 0);
    m_axi_wstrb      : out   std_logic_vector(AXIDW/8 - 1 downto 0);
    m_axi_wlast      : out   std_ulogic;
    m_axi_wvalid     : out   std_ulogic;
    m_axi_wready     : in    std_ulogic;
    m_axi_bid        : in    std_logic_vector(3 downto 0);
    m_axi_bresp      : in    std_logic_vector(1 downto 0);
    m_axi_bvalid     : in    std_ulogic;
    m_axi_bready     : out   std_ulogic;
    m_axi_arid       : out   std_logic_vector(3 downto 0);
    m_axi_araddr     : out   std_logic_vector(31 downto 0);
    m_axi_arlen      : out   std_logic_vector(7 downto 0);
    m_axi_arsize     : out   std_logic_vector(2 downto 0);
    m_axi_arburst    : out   std_logic_vector(1 downto 0);
    m_axi_arlock     : out   std_ulogic;
    m_axi_arcache    : out   std_logic_vector(3 downto 0);
    m_axi_arprot     : out   std_logic_vector(2 downto 0);
    m_axi_arqos      : out   std_logic_vector(3 downto 0);
    m_axi_arvalid    : out   std_ulogic;
    m_axi_arready    : in    std_ulogic;
    m_axi_rid        : in    std_logic_vector(3 downto 0);
    m_axi_rdata      : in    std_logic_vector(AXIDW - 1 downto 0);
    m_axi_rresp      : in    std_logic_vector(1 downto 0);
    m_axi_rlast      : in    std_ulogic;
    m_axi_rvalid     : in    std_ulogic;
    m_axi_rready     : out   std_ulogic;
    -- AHB master inputs
    mi_hready        : out   std_ulogic;  -- transfer done
    mi_hresp         : out   std_logic_vector(1 downto 0);  -- response type
    mi_hrdata        : out   std_logic_vector(31 downto 0);  -- read data bus
    -- AHB master outputs
    mo_hlock         : in    std_ulogic;  -- lock request
    mo_htrans        : in    std_logic_vector(1 downto 0);  -- transfer type
    mo_haddr         : in    std_logic_vector(31 downto 0);  -- address bus (byte)
    mo_hwrite        : in    std_ulogic;  -- read/write
    mo_hsize         : in    std_logic_vector(2 downto 0);  -- transfer size
    mo_hburst        : in    std_logic_vector(2 downto 0);  -- burst type
    mo_hprot         : in    std_logic_vector(3 downto 0);  -- protection control
    mo_hwdata        : in    std_logic_vector(31 downto 0)  -- write data bus
    );
end top;


architecture rtl of top is

constant CPU_FREQ : integer := 75000;  -- cpu frequency in KHz

  -- clock and reset
  signal rstn      : std_ulogic;
  signal lock  : std_ulogic;

  -- UART
  signal uart_rxd_int  : std_logic;       -- UART1_RX (u1i.rxd)
  signal uart_txd_int  : std_logic;       -- UART1_TX (u1o.txd)
  signal uart_ctsn_int : std_logic;       -- UART1_RTSN (u1i.ctsn)
  signal uart_rtsn_int : std_logic;       -- UART1_RTSN (u1o.rtsn)

  -- Memory controller DDR4
  signal ddr_axi_si       : axi_mosi_vector(0 to MEM_ID_RANGE_MSB);
  signal ddr_axi_so       : axi_somi_vector(0 to MEM_ID_RANGE_MSB);

  -- DVI (unused on this board)
  signal dvi_apbi  : apb_slv_in_type;
  signal dvi_apbo  : apb_slv_out_type;
  signal dvi_ahbmi : ahb_mst_in_type;
  signal dvi_ahbmo : ahb_mst_out_type;

  -- Ethernet (unused on this board)
  signal eth0_apbi   : apb_slv_in_type;
  signal eth0_apbo   : apb_slv_out_type;
  signal sgmii0_apbi : apb_slv_in_type;
  signal sgmii0_apbo : apb_slv_out_type;
  signal eth0_ahbmi  : ahb_mst_in_type;
  signal eth0_ahbmo  : ahb_mst_out_type;
  signal edcl_ahbmo  : ahb_mst_out_type;

  -- PS DDR: single-beat narrow transfers promoted to full 64-bit beats
  signal ddr_aw_narrow : std_ulogic;
  signal ddr_ar_narrow : std_ulogic;

  -- Host (ARM) reads: 32-bit lane of the 64-bit ESP AHB read data
  signal edcl_rd_lane  : std_ulogic;

  -- CPU flags
  signal cpuerr : std_ulogic;

  -- NOC
  signal sys_clk        : std_logic_vector(0 to 0);

  attribute keep                    : boolean;
  attribute syn_keep                : string;
  attribute keep of chip_refclk     : signal is true;
  attribute syn_keep of chip_refclk : signal is "true";

  constant edcl_hconfig : ahb_config_type := (
    0      => ahb_device_reg (VENDOR_GAISLER, GAISLER_EDCLMST, 0, 0, 0),
    others => zero32);

begin

  ----------------------------------------------------------------------
  --- FPGA Reset and Clock generation  ---------------------------------
  ----------------------------------------------------------------------

  rst0      : rstgen                    -- reset generator
    generic map (acthigh => 1, syncin => 0)
    port map (reset, chip_refclk, lock, rstn, open);
  lock <= '1';

  -----------------------------------------------------------------------------
  -- LEDs
  -----------------------------------------------------------------------------

  -- From CPU 0
  led0_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(0), cpuerr);
  --pragma translate_off
  process(chip_refclk, rstn)
  begin  -- process
    if rstn = '1' then
      assert cpuerr = '0' report "Program Completed!" severity failure;
    end if;
  end process;
  --pragma translate_on

  -- From DDR controller (on FPGA)
  led2_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(2), '0');
  led3_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(3), '0');
  led4_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(4), ddr_axi_so(0).ar.ready);

  -- unused
  led1_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(1), '0');
  led5_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(5), '0');
  led6_pad : outpad generic map (tech => CFG_FABTECH, level => cmos, voltage => x33v)
    port map (led(6), '0');


  -----------------------------------------------------------------------------
  -- UART pads
  -----------------------------------------------------------------------------

  uart_rxd_pad   : inpad  generic map (level => cmos, voltage => x33v, tech => CFG_FABTECH) port map (uart_rxd, uart_rxd_int);
  uart_txd_pad   : outpad generic map (level => cmos, voltage => x33v, tech => CFG_FABTECH) port map (uart_txd, uart_txd_int);
  uart_ctsn_pad : inpad  generic map (level => cmos, voltage => x33v, tech => CFG_FABTECH) port map (uart_ctsn, uart_ctsn_int);
  uart_rtsn_pad : outpad generic map (level => cmos, voltage => x33v, tech => CFG_FABTECH) port map (uart_rtsn, uart_rtsn_int);

  ----------------------------------------------------------------------
  --- PS-side DDR4 interface: ESP AXI master -> SmartConnect -> S_AXI_HPC0
  ----------------------------------------------------------------------
  -- Address remap: ESP DRAM starts at 0x8000_0000. It is moved to PS DDR
  -- 0x4000_0000 (bits 31:30 forced to "01"), leaving the low 1 GB of PS DDR
  -- free for the PS (e.g. Linux). Hence ESP DDR size must be <= 1024 MB.
  --
  -- Narrow transfers: ESP's memory proxy (noc2aximst) places 8/16/32-bit data
  -- and WSTRB on the byte lanes of its own (big-endian) convention, which are
  -- not the lanes AXI assigns to that address. A MIG ignores AxSIZE and just
  -- honors WSTRB / returns the full beat, but the ZynqMP S_AXI_HPC port masks
  -- strobes outside the active lanes (writes silently dropped) and does not
  -- return valid data on them. Single-beat narrow transfers are therefore
  -- promoted to full 64-bit beats at the 8-byte-aligned address: WSTRB still
  -- selects the bytes written, and reads return the whole beat (MIG behavior).
  -- Bursts and full-width transfers are passed through unchanged.
  ddr_aw_narrow <= '1' when ddr_axi_si(0).aw.len = X"00" and
                            unsigned(ddr_axi_si(0).aw.size) < unsigned(XSIZE_DWORD) else '0';
  ddr_ar_narrow <= '1' when ddr_axi_si(0).ar.len = X"00" and
                            unsigned(ddr_axi_si(0).ar.size) < unsigned(XSIZE_DWORD) else '0';

  m_axi_awid                <= ddr_axi_si(0).aw.id(3 downto 0);
  m_axi_awaddr(31 downto 30) <= "01";
  m_axi_awaddr(29 downto 3) <= ddr_axi_si(0).aw.addr(29 downto 3);
  m_axi_awaddr(2 downto 0)  <= "000" when ddr_aw_narrow = '1' else ddr_axi_si(0).aw.addr(2 downto 0);
  m_axi_awlen               <= ddr_axi_si(0).aw.len;
  m_axi_awsize              <= XSIZE_DWORD when ddr_aw_narrow = '1' else ddr_axi_si(0).aw.size;
  m_axi_awburst             <= ddr_axi_si(0).aw.burst;
  m_axi_awlock              <= ddr_axi_si(0).aw.lock;
  m_axi_awcache             <= ddr_axi_si(0).aw.cache;
  m_axi_awprot              <= ddr_axi_si(0).aw.prot;
  m_axi_awqos               <= ddr_axi_si(0).aw.qos;
  m_axi_awvalid             <= ddr_axi_si(0).aw.valid;
  ddr_axi_so(0).aw.ready    <= m_axi_awready;

  m_axi_wdata               <= ddr_axi_si(0).w.data;
  m_axi_wstrb               <= ddr_axi_si(0).w.strb;
  m_axi_wlast               <= ddr_axi_si(0).w.last;
  m_axi_wvalid              <= ddr_axi_si(0).w.valid;
  ddr_axi_so(0).w.ready     <= m_axi_wready;

  ddr_axi_so(0).b.id        <= "000000" & m_axi_bid;
  ddr_axi_so(0).b.resp      <= m_axi_bresp;
  ddr_axi_so(0).b.valid     <= m_axi_bvalid;
  ddr_axi_so(0).b.user      <= (others => '0');
  m_axi_bready              <= ddr_axi_si(0).b.ready;

  m_axi_arid                <= ddr_axi_si(0).ar.id(3 downto 0);
  m_axi_araddr(31 downto 30) <= "01";
  m_axi_araddr(29 downto 3) <= ddr_axi_si(0).ar.addr(29 downto 3);
  m_axi_araddr(2 downto 0)  <= "000" when ddr_ar_narrow = '1' else ddr_axi_si(0).ar.addr(2 downto 0);
  m_axi_arlen               <= ddr_axi_si(0).ar.len;
  m_axi_arsize              <= XSIZE_DWORD when ddr_ar_narrow = '1' else ddr_axi_si(0).ar.size;
  m_axi_arburst             <= ddr_axi_si(0).ar.burst;
  m_axi_arlock              <= ddr_axi_si(0).ar.lock;
  m_axi_arcache             <= ddr_axi_si(0).ar.cache;
  m_axi_arprot              <= ddr_axi_si(0).ar.prot;
  m_axi_arqos               <= ddr_axi_si(0).ar.qos;
  m_axi_arvalid             <= ddr_axi_si(0).ar.valid;
  ddr_axi_so(0).ar.ready    <= m_axi_arready;

  ddr_axi_so(0).r.id        <= "000000" & m_axi_rid;
  ddr_axi_so(0).r.data      <= m_axi_rdata;
  ddr_axi_so(0).r.resp      <= m_axi_rresp;
  ddr_axi_so(0).r.last      <= m_axi_rlast;
  ddr_axi_so(0).r.valid     <= m_axi_rvalid;
  ddr_axi_so(0).r.user      <= (others => '0');
  m_axi_rready              <= ddr_axi_si(0).r.ready;

  -- Only one memory tile is supported on this board: tie off any others
  gen_mem_tieoff : for i in 1 to MEM_ID_RANGE_MSB generate
    ddr_axi_so(i) <= (aw => axi_aw_somi_none, w => axi_w_somi_none, b => axi_b_somi_none,
                      ar => axi_ar_somi_none, r => axi_r_somi_none);
  end generate gen_mem_tieoff;

  -----------------------------------------------------------------------------
  -- Host interface through Xilinx AXI-to-AHB-L adapter
  -----------------------------------------------------------------------------
  edcl_ahbmo.hbusreq <= '0' when edcl_ahbmo.htrans = HTRANS_IDLE else '1';
  edcl_ahbmo.hlock   <= mo_hlock;
  edcl_ahbmo.htrans  <= mo_htrans;
  edcl_ahbmo.haddr   <= mo_haddr;
  edcl_ahbmo.hwrite  <= mo_hwrite;
  edcl_ahbmo.hsize   <= mo_hsize;
  edcl_ahbmo.hburst  <= mo_hburst;
  edcl_ahbmo.hprot   <= mo_hprot;
  edcl_ahbmo.hwdata  <= ahbdrivedata(mo_hwdata);
  edcl_ahbmo.hirq    <= (others => '0');
  edcl_ahbmo.hconfig <= edcl_hconfig;
  edcl_ahbmo.hindex  <= 1;

  mi_hready <= eth0_ahbmi.hready;
  mi_hresp  <= eth0_ahbmi.hresp;

  -- The host bridge is 32-bit, ESP's AHB is 64-bit (GRLIB big-endian lanes):
  -- a word at an 8-byte-aligned address is returned in hrdata(63:32), the
  -- word at addr+4 in hrdata(31:0) (same as socs/terasic-de10-pro-sx).
  -- Address bit 2 is latched at the end of the address phase so that it is
  -- valid in the data phase, also for pipelined bursts from the bridge.
  gen_edcl_rd_64 : if AHBDW = 64 generate
    process (chip_refclk, rstn)
    begin
      if rstn = '0' then
        edcl_rd_lane <= '0';
      elsif rising_edge(chip_refclk) then
        if eth0_ahbmi.hready = '1' and mo_htrans(1) = '1' then
          edcl_rd_lane <= mo_haddr(2);
        end if;
      end if;
    end process;
    mi_hrdata <= eth0_ahbmi.hrdata(63 downto 32) when edcl_rd_lane = '0' else
                 eth0_ahbmi.hrdata(31 downto 0);
  end generate gen_edcl_rd_64;

  gen_edcl_rd_32 : if AHBDW = 32 generate
    edcl_rd_lane <= '0';
    mi_hrdata    <= eth0_ahbmi.hrdata(31 downto 0);
  end generate gen_edcl_rd_32;

  -----------------------------------------------------------------------
  ---  ETHERNET ---------------------------------------------------------
  -----------------------------------------------------------------------

  eth0_apbo   <= apb_none;
  sgmii0_apbo <= apb_none;
  eth0_ahbmo  <= ahbm_none;

  ------------------------------------------------------------------------
  -- CHIP
  ------------------------------------------------------------------------
  sys_clk(0)     <= chip_refclk;

  esp_1 : esp
    generic map (
      SIMULATION => SIMULATION)
    port map (
      rst         => rstn,
      sys_clk     => sys_clk(0 to MEM_ID_RANGE_MSB),
      refclk      => chip_refclk,
      uart_rxd    => uart_rxd_int,
      uart_txd    => uart_txd_int,
      uart_ctsn   => uart_ctsn_int,
      uart_rtsn   => uart_rtsn_int,
      cpuerr      => cpuerr,
      ddr_axi_si  => ddr_axi_si,
      ddr_axi_so  => ddr_axi_so,
      eth0_ahbmi  => eth0_ahbmi,
      eth0_ahbmo  => eth0_ahbmo,
      edcl_ahbmo  => edcl_ahbmo,
      eth0_apbi   => eth0_apbi,
      eth0_apbo   => eth0_apbo,
      sgmii0_apbi => sgmii0_apbi,
      sgmii0_apbo => sgmii0_apbo,
      dvi_apbi    => dvi_apbi,
      dvi_apbo    => dvi_apbo,
      dvi_ahbmi   => dvi_ahbmi,
      dvi_ahbmo   => dvi_ahbmo);

end;
