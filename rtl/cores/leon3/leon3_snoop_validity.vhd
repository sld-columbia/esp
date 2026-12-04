-- Copyright (c) 2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.stdlib.log2;

-- The LEON3 caches have virtual tags. Keep one validity qualifier per line
-- alongside the existing tags, and clear all virtual colors and ways of the
-- addressed physical page offset in one clock. Normal CPU RAM ports and
-- diagnostic/tag writes remain usable while DMA snoops a blocked CPU fill.
entity leon3_snoop_validity is
  generic (ways : positive; way_kib : positive; words_per_line : positive);
  port (clk, rstn : in std_ulogic;
        snoop_valid : in std_ulogic;
        snoop_address : in std_logic_vector(31 downto 0);
        fill_idle : in std_ulogic;
        cpu_word_address : in std_logic_vector(19 downto 0);
        tag_enable, tag_write : in std_logic_vector(0 to ways-1);
        qualified : out std_logic_vector(0 to ways-1));
end;

architecture rtl of leon3_snoop_validity is
  constant line_bits : natural := log2(words_per_line);
  constant entries : positive := way_kib * 256 / words_per_line;
  function page_entries return positive is
  begin
    if way_kib > 4 then return 1024 / words_per_line; end if;
    return entries;
  end;
  constant colors : positive := entries / page_entries;
  constant bits_per_page : natural := log2(page_entries);
  subtype index_type is unsigned(bits_per_page-1 downto 0);
  signal cpu_offset, snoop_offset : index_type;
  signal cpu_color : natural range 0 to colors-1;
  signal block_reinstall : std_ulogic;
begin
  cpu_offset <= unsigned(cpu_word_address(line_bits+bits_per_page-1 downto line_bits));
  snoop_offset <= unsigned(snoop_address(2+line_bits+bits_per_page-1 downto 2+line_bits));
  one_color: if colors = 1 generate cpu_color <= 0; end generate;
  many_colors: if colors > 1 generate
    cpu_color <= to_integer(unsigned(cpu_word_address(8+log2(way_kib)-1 downto line_bits+bits_per_page)));
  end generate;
  process(clk)
  begin
    if rising_edge(clk) then
      if rstn = '0' then block_reinstall <= '0';
      elsif snoop_valid = '1' then block_reinstall <= '1';
      elsif fill_idle = '1' then block_reinstall <= '0';
      end if;
    end if;
  end process;

  way_gen: for way in 0 to ways-1 generate
    signal selected_color : natural range 0 to colors-1;
    signal selected_offset : index_type;
    signal was_write : std_ulogic;
    signal valid_color : std_logic_vector(0 to colors-1);
  begin
    -- Same synchronous read address and enable as the real tag RAM.
    process(clk)
    begin
      if rising_edge(clk) and tag_enable(way) = '1' then
        was_write <= tag_write(way);
        selected_color <= cpu_color;
        selected_offset <= cpu_offset;
      end if;
    end process;
    color_gen: for color in 0 to colors-1 generate
      -- Single write port per bank. The original tag valid bit is always
      -- authoritative, including at reset and for software cache flushes.
      type valid_array is array (0 to page_entries-1) of std_ulogic;
      signal valid : valid_array := (others => '1');
    begin
      process(clk)
      begin
        if rising_edge(clk) then
          if snoop_valid = '1' then
            valid(to_integer(snoop_offset)) <= '0';
          elsif block_reinstall = '0' and tag_enable(way) = '1' and tag_write(way) = '1'
                and cpu_color = color then
            valid(to_integer(cpu_offset)) <= '1';
          end if;
        end if;
      end process;
      valid_color(color) <= valid(to_integer(selected_offset));
    end generate;
    -- Single-port FPGA RAMs can retain the old tag on a write edge.
    -- A fresh lookup qualifies its tag and way together on the read edge.
    qualified(way) <= valid_color(selected_color) and not was_write;
  end generate;
end;
