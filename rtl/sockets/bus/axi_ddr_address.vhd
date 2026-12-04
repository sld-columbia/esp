-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;

package axi_ddr_address is
  -- Outside both memory-tile crossbar slaves (ROM 0..4095, DDR from DRAM_BASE).
  -- Its existing decode-error slave consumes the rejected AXI transaction.
  constant DDR_DECODE_ERROR : system_paddr :=
    std_logic_vector(to_unsigned(16#1000#, GLOB_PHYS_ADDR_BITS));
  function controller_address(address : system_paddr;
                              len     : std_logic_vector(7 downto 0);
                              size    : std_logic_vector(2 downto 0);
                              burst   : std_logic_vector(1 downto 0);
                              memory_id : natural) return system_paddr;
end package;

package body axi_ddr_address is
  function controller_address(address : system_paddr;
                              len     : std_logic_vector(7 downto 0);
                              size    : std_logic_vector(2 downto 0);
                              burst   : std_logic_vector(1 downto 0);
                              memory_id : natural) return system_paddr is
    variable beat_bytes : natural range 1 to 128;
    -- AXI's largest burst has 256 beats of 128 bytes. The page offset plus
    -- its last-byte displacement fits 16 bits regardless of the system PA.
    variable burst_bytes, last_offset : unsigned(15 downto 0);
    variable last_addr : system_paddr;
    variable idx : integer;

  begin
    if GLOB_PHYS_ADDR_BITS = 32 then
      return address;
    end if;
    beat_bytes := 2 ** to_integer(unsigned(size));
    if burst /= "01" or beat_bytes > MEM_AXIDW / 8 or
       (unsigned(address) and to_unsigned(beat_bytes - 1, address'length)) /= 0 then
      return DDR_DECODE_ERROR;
    end if;
    burst_bytes := shift_left(resize(unsigned(len), burst_bytes'length) + 1, to_integer(unsigned(size)));
    last_offset := resize(unsigned(address(11 downto 0)), last_offset'length) + burst_bytes - 1;
    if last_offset(last_offset'high downto 12) /= 0 then
      return DDR_DECODE_ERROR;
    end if;
    last_addr := address(address'high downto 12) & std_logic_vector(last_offset(11 downto 0));
    idx := dram_region_index(address, last_addr);
    if idx < 0 then
      return DDR_DECODE_ERROR;
    end if;
    if DRAM_REGIONS(idx).memory_id /= memory_id then
      return DDR_DECODE_ERROR;
    end if;
    -- The generator checks the full backing interval against the 32-bit MIG.
    -- After validating the complete system burst, modular 32-bit addition
    -- gives the same channel-local address and has no physical upper bits.
    return std_logic_vector(resize(unsigned(address(31 downto 0))
                  - unsigned(DRAM_REGIONS(idx).system_base(31 downto 0))
                  + unsigned(DRAM_REGIONS(idx).controller_base(31 downto 0)), address'length));
  end;
end package body;
