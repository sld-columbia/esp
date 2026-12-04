-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.amba.all;
use work.esp_global.all;

entity board_ram_tb is end;
architecture test of board_ram_tb is
  signal clk : std_logic := '0';
  signal rstn : std_logic := '0';
  signal axi : axi_mosi_type := axi_mosi_none;
  signal resp : axi_somi_type;
  subtype word_t is std_logic_vector(63 downto 0);
  constant low_base : unsigned(31 downto 0) := x"80000000";
  constant high_base : unsigned(31 downto 0) := x"c0000000";
begin
  clk <= not clk after 5 ns;
  ram : entity work.axi_ram_sim
    generic map (kbytes => 4, DATA_WIDTH => 64, ADDR_WIDTH => GLOB_PHYS_ADDR_BITS, STRB_WIDTH => 8)
    port map (clk => clk, rst => rstn, ddr_axi_si => axi, ddr_axi_so => resp);
  process
    variable unknown_address : unsigned(31 downto 0);
    procedure write_address(a : unsigned; size : natural; len : natural := 0) is
    begin
      axi.aw.addr <= std_logic_vector(resize(a, GLOB_PHYS_ADDR_BITS));
      axi.aw.valid <= '1'; axi.aw.burst <= "01";
      axi.aw.size <= std_logic_vector(to_unsigned(size,3));
      axi.aw.len <= std_logic_vector(to_unsigned(len,8));
      wait until rising_edge(clk) and resp.aw.ready = '1'; axi.aw.valid <= '0';
    end;
    procedure write_beat(data : word_t; strobe : std_logic_vector(7 downto 0); last : std_logic) is
    begin
      axi.w.valid <= '1'; axi.w.data <= data; axi.w.strb <= strobe; axi.w.last <= last;
      wait until rising_edge(clk) and resp.w.ready = '1'; axi.w.valid <= '0';
      if last = '1' then
        wait until rising_edge(clk) and resp.b.valid = '1';
        assert resp.b.resp = "00" report "write error" severity failure;
      end if;
    end;
    procedure read_address(a : unsigned; size : natural; len : natural := 0) is
    begin
      axi.ar.addr <= std_logic_vector(resize(a, GLOB_PHYS_ADDR_BITS));
      axi.ar.valid <= '1'; axi.ar.burst <= "01";
      axi.ar.size <= std_logic_vector(to_unsigned(size,3));
      axi.ar.len <= std_logic_vector(to_unsigned(len,8));
      wait until rising_edge(clk) and resp.ar.ready = '1'; axi.ar.valid <= '0';
    end;
    procedure read_beat(data : word_t; last : std_logic) is
    begin
      wait until rising_edge(clk) and resp.r.valid = '1';
      assert resp.r.resp = "00" and resp.r.last = last and resp.r.data = data
        report "AXI RAM expected " & to_hstring(data) & " got " & to_hstring(resp.r.data)
        severity failure;
    end;
  begin
    axi.r.ready <= '1'; axi.b.ready <= '1';
    wait for 25 ns; wait until falling_edge(clk); rstn <= '1';
    read_address(low_base,3); read_beat(x"0123456789abcdef",'1');
    write_address(low_base+8,3,1);
    write_beat(x"deadbeef40302010",x"ff",'0');
    write_beat(x"8877665544332211",x"ff",'1');
    read_address(low_base+8,3,1);
    read_beat(x"deadbeef40302010",'0');
    read_beat(x"8877665544332211",'1');
    if GLOB_PHYS_ADDR_BITS = 48 then
      write_address(high_base+8,3,1);
      write_beat(x"0a0b0c0d0e0f1234",x"ff",'0'); write_beat(x"1234567890abcdef",x"ff",'1');
      write_address(high_base+12,2,1);
      write_beat(x"a1a2a3a400000000",x"f0",'0'); write_beat(x"00000000c1c2c3c4",x"0f",'1');
      read_address(high_base+12,2,1);
      read_beat(x"a1a2a3a40e0f1234",'0'); read_beat(x"12345678c1c2c3c4",'1');
      write_address(high_base+4096+8,3); write_beat(x"2233445566778899",x"ff",'1');
      read_address(high_base+8,3); read_beat(x"a1a2a3a40e0f1234",'1');
      read_address(high_base+4096+8,3); read_beat(x"2233445566778899",'1');
      -- A four-state key with an unknown bit must not select the initialized
      -- word obtained by coercing that bit to zero.
      unknown_address := high_base + 8;
      unknown_address(20) := 'X';
      read_address(unknown_address,3); read_beat((others => 'X'),'1');
    end if;
    read_address(low_base+8,3); read_beat(x"deadbeef40302010",'1');
    read_address(low_base,3); read_beat(x"0123456789abcdef",'1');
    report "PASS board AXI RAM wrapper PA" & integer'image(GLOB_PHYS_ADDR_BITS);
    std.env.finish;
    wait;
  end process;
  process begin wait for 20 us; assert false report "AXI RAM timeout" severity failure; end process;
end;
