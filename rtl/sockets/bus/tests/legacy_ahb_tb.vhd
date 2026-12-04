-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.amba.all;

entity legacy_ahb_tb is
  generic (mode : natural range 0 to 3 := 0);
end;

architecture test of legacy_ahb_tb is
  -- 0 = aggregate DDR proxy, 1 = split DDR, 2 = legacy BARs, 3 = 4-GiB slave
  function ports return hindex_vector is
    constant empty : hindex_vector(1 to 0) := (others => 0);
  begin
    if mode = 0 then return (0 to 1 => 2);
    elsif mode = 1 then return (0 => 2, 1 => 3);
    else return empty; end if;
  end;
  function per_slave return ahb_slv_out_vector is
    variable s : ahb_slv_out_vector := ahbsv_none;
  begin
    s(0).hconfig(4) := ahb_membar(16#600#, '0', '0', 16#fff#);
    s(1).hconfig(4) := ahb_iobar(16#123#, 16#fff#);
    if mode = 0 then
      s(2).hconfig(4) := ahb_membar(16#800#, '1', '1', 16#800#);
    else
      s(2).hconfig(4) := ahb_membar(16#800#, '1', '1', 16#c00#);
      s(3).hconfig(4) := ahb_membar(16#c00#, '1', '1', 16#c00#);
    end if;
    for i in 0 to 3 loop
      s(i).hindex := i;
      s(i).hrdata := ahbdrivedata(std_logic_vector(to_unsigned(16#50# + i, 32)));
    end loop;
    return s;
  end;
  constant wide : boolean := GLOB_PHYS_ADDR_BITS > 32;
  constant whole_bus : integer := boolean'pos(mode = 3);
  type pa is array (natural range <>) of std_logic_vector(47 downto 0);
  constant invalid_high : pa := (
    x"000160000008", x"800060000008", x"0001fff12300", x"8000fffff000",
    x"000180000000", x"ffff80000000", x"8000c0000000", x"80007ffffffc");
  signal clk : std_ulogic := '0';
  signal rst : std_ulogic := '0';
  signal finished : boolean := false;
  signal msto : ahb_mst_out_vector := (others => ahbm_none);
  signal msti : ahb_mst_in_type;
  signal slvi : ahb_slv_in_type;
  signal slvo : ahb_slv_out_vector := per_slave;
begin
  clk <= not clk after 5 ns when not finished else '0';
  dut : entity work.ahbctrl
    generic map (nahbm => 1, nahbs => 4, debug => 0, ahbtrace => 1,
                 fourgslv => whole_bus, wide_ddr_ports => ports)
    port map (rst, clk, msti, msto, slvi, slvo);

  run : process
    procedure select_address(a : std_logic_vector(47 downto 0);
                             trans : std_logic_vector(1 downto 0) := HTRANS_NONSEQ;
                             write_access : std_ulogic := '0') is
    begin
      msto(0).haddr <= std_logic_vector(resize(unsigned(a), GLOB_PHYS_ADDR_BITS));
      msto(0).htrans <= trans;
      msto(0).hwrite <= write_access;
    end;
    procedure selection(expected : integer) is
      variable mask : std_logic_vector(slvi.hsel'range) := (others => '0');
    begin
      if expected >= 0 then mask(expected) := '1'; end if;
      assert slvi.hsel = mask report "wrong address-phase HSEL at " &
        integer'image(integer(now / 1 ns)) severity failure;
      if expected >= 0 then
        assert slvi.hmbsel = std_logic_vector'(0 => '1', 1 to NAHBAMR - 1 => '0') report "wrong selected BAR" severity failure;
      end if;
      assert slvi.haddr = msto(0).haddr report "HADDR narrowed" severity failure;
    end;
    procedure response(ready : std_ulogic; resp : std_logic_vector(1 downto 0)) is
    begin
      assert msti.hready = ready and slvi.hready = ready and msti.hresp = resp
        report "wrong HREADY/HRESP at " & integer'image(integer(now / 1 ns)) severity failure;
    end;
    procedure transaction(a : std_logic_vector(47 downto 0); expected : integer;
                          pnp : boolean := false; trans : std_logic_vector(1 downto 0) := HTRANS_NONSEQ;
                          wr : std_ulogic := '0') is
    begin
      wait until falling_edge(clk);
      select_address(a, trans, wr);
      wait for 1 ns;
      selection(expected);
      wait until rising_edge(clk);
      select_address(x"000000000000", HTRANS_IDLE);
      wait for 1 ns;
      if trans(1) = '0' then
        response('1', HRESP_OKAY);
      elsif expected >= 0 then
        response('1', HRESP_OKAY);
        assert msti.hrdata(31 downto 0) = std_logic_vector(to_unsigned(16#50# + expected, 32))
          report "response from wrong slave" severity failure;
      elsif pnp then
        response('0', HRESP_OKAY);
        wait until rising_edge(clk); wait for 1 ns;
        response('1', HRESP_OKAY);
        assert msti.hrdata(31 downto 0) = x"12345678" report "wrong PnP data" severity failure;
      else
        response('0', HRESP_ERROR);
        wait until rising_edge(clk); wait for 1 ns;
        response('1', HRESP_ERROR);
      end if;
    end;
    variable high_home : natural;
  begin
    msto(0).hsize <= HSIZE_WORD;
    msto(0).hconfig(0) <= x"12345678";
    wait for 22 ns;
    rst <= '1';
    transaction(x"000060000008", 0);
    if mode = 3 then
      transaction(x"0000fff12300", 0);
      transaction(x"000080000000", 0);
      transaction(x"000040001000", 0);
    else
      transaction(x"0000fff12300", 1, wr => '1');
      transaction(x"000080000000", 2);
      transaction(x"0000bffffffc", 2);
      if wide and mode <= 1 then
        transaction(x"0000c0000000", -1);
      elsif mode = 0 then
        transaction(x"0000c0000000", 2);
      else
        transaction(x"0000c0000000", 3);
      end if;
      transaction(x"000040001000", -1);
    end if;
    transaction(x"0000fffff000", -1, pnp => true);
    if wide then
      for i in invalid_high'range loop transaction(invalid_high(i), -1, wr => '1'); end loop;
      if mode <= 1 then
        high_home := 2;
        if mode = 1 then high_home := 2 + DRAM_REGIONS(1).memory_id; end if;
        transaction(x"800080000000", high_home);
        transaction(x"8000bffffffc", high_home, wr => '1');
      else
        transaction(x"800080000000", -1);
      end if;
      transaction(x"0001fff12300", -1, trans => HTRANS_IDLE);
      transaction(x"8000fffff000", -1, trans => HTRANS_BUSY);
    end if;

    -- While slave 0 holds its data phase, keep an illegal next address
    -- stable. Changing HSEL must not replace the outstanding slave's response.
    if wide then
      wait until falling_edge(clk);
      select_address(x"000060000008");
      wait until rising_edge(clk);
      slvo(0).hready <= '0';
      select_address(x"000160000008");
      wait for 1 ns;
      selection(-1); response('0', HRESP_OKAY);
      wait until rising_edge(clk); wait for 1 ns;
      selection(-1); response('0', HRESP_OKAY);
      slvo(0).hready <= '1'; wait for 1 ns;
      response('1', HRESP_OKAY);
      wait until rising_edge(clk);
      select_address(x"000060000008");
      wait for 1 ns;
      selection(0); response('0', HRESP_ERROR);
      wait until rising_edge(clk); wait for 1 ns;
      selection(0); response('1', HRESP_ERROR);
      wait until rising_edge(clk);
      select_address(x"000000000000", HTRANS_IDLE);
      wait for 1 ns;
      response('1', HRESP_OKAY);
    end if;
    report "PASS AHB legacy/DDR decode PA" & integer'image(GLOB_PHYS_ADDR_BITS) &
      " mode " & integer'image(mode) severity note;
    finished <= true;
    wait;
  end process;
end;
