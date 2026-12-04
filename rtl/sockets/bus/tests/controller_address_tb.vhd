-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.axi_ddr_address.all;

entity controller_address_tb is
  generic (high_home : natural := 0);
end entity;

architecture test of controller_address_tb is
begin
  process
    procedure check(constant first, expected : std_logic_vector(47 downto 0);
                    home : natural := 0;
                    len : natural := 0;
                    size : natural := 3;
                    burst : std_logic_vector(1 downto 0) := "01") is
      variable actual : system_paddr;
    begin
      actual := controller_address(std_logic_vector(resize(unsigned(first), GLOB_PHYS_ADDR_BITS)),
                                   std_logic_vector(to_unsigned(len, 8)), std_logic_vector(to_unsigned(size, 3)), burst, home);
      assert unsigned(actual) = unsigned(expected)
        report "controller address mismatch for " & to_hstring(first) & " got " & to_hstring(actual)
        severity failure;
    end;
    constant high_base : unsigned(47 downto 0) := x"800080000000";
    constant high_backing : unsigned(47 downto 0) := x"0000c0000000";
    variable offset : natural;
  begin
    if GLOB_PHYS_ADDR_BITS = 48 then
      -- For each supported beat size and AXI length, end exactly on a 4 KiB
      -- boundary. Shifting a multi-beat request forward one beat must fail.
      for size in 0 to 3 loop
        for len in 0 to 255 loop
          offset := 4096 - (len + 1) * (2 ** size);
          check(std_logic_vector(high_base + offset), std_logic_vector(high_backing + offset), high_home, len, size);
          if len /= 0 then
            check(std_logic_vector(high_base + offset + (2 ** size)), x"000000001000", high_home, len, size);
          end if;
        end loop;
      end loop;
      check(x"000000000000", x"000000001000");
      check(x"000000000ff8", x"000000001000");
      check(x"000080000000", x"000080000000");
      check(x"800080000000", x"0000c0000000", high_home);
      check(x"8000bffff800", x"0000fffff800", high_home, 255);
      check(x"8000bffffff8", x"0000fffffff8", high_home);
      check(x"8000bffffff8", x"000000001000", high_home, 1);
      check(x"800080000ff8", x"000000001000", high_home, 1);
      check(x"800080000003", x"000000001000", high_home);
      check(x"800080000000", x"000000001000", high_home, 0, 3, "10");
      check(x"800080000000", x"000000001000", 1 - high_home);
      check(x"8000c0000000", x"000000001000", high_home);
      check(x"0000bffffff8", x"0000bffffff8");
      check(x"0000bffffff8", x"000000001000", 0, 1);
      check(x"000080000000", x"000000001000", 1);
      check(x"800080000000", x"000000001000", high_home, 0, 7);
      check(x"800080000000", x"000000001000", high_home, 0, 3, "00");
      check(x"0000c0000000", x"000000001000");
      check(x"ffffffffffF8", x"000000001000", high_home, 1);
    else
      check(x"000080000000", x"000080000000");
      check(x"0000ffffffF8", x"0000ffffffF8");
    end if;
    report "PASS controller_address PA" & integer'image(GLOB_PHYS_ADDR_BITS) &
           " high memory tile " & integer'image(high_home) severity note;
    wait;
  end process;
end architecture;
