# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

"""VCU118 system-address windows and the DDR bus addresses backing them."""
from dataclasses import dataclass

MIB = 1 << 20
# Keep existing low boot, Ethernet and accelerator reservations in the first GiB.
# A PA48 image relocates DDR above that GiB to a separate, high system window.
HIGH_DRAM_BASE = (1 << 47) + 0x80000000


class AddressConfigError(ValueError):
    """A configuration cannot be represented by the selected board memory map."""


@dataclass(frozen=True)
class DramRegion:
    system_base: int
    size: int
    memory_id: int
    controller_base: int

    @property
    def last_byte(self):
        return self.system_base + self.size - 1


def dram_tile_size_mb(size_mb, memories):
    # The seven-tile ProFPGA layout decodes seven slots of an eight-slot map.
    slots = 8 if memories > 4 else max(1, memories)
    return size_mb // slots


def dram_regions(cpu, width, size_mb, memories):
    base = 0x40000000 if cpu == "leon3" else 0x80000000
    if width == 48 and (memories not in (1, 2) or size_mb != 2048):
        raise AddressConfigError("VCU118 PA48 requires one or two memory tiles and CONFIG_DRAM_SIZE_MB = 2048 "
                         "(1 GiB low and 1 GiB high)")
    if not memories:
        return []
    size = dram_tile_size_mb(size_mb, memories) * MIB
    regions = []
    for memory_id in range(memories):
        start = base + memory_id * size
        end = start + size
        cutoff = base + (1024 * MIB) if width == 48 else end
        if start < cutoff and start < end:
            regions.append(DramRegion(start, min(cutoff, end) - start, memory_id, start))
        if end > cutoff:
            backing = max(cutoff, start)
            regions.append(DramRegion(HIGH_DRAM_BASE + backing - cutoff, end - backing, memory_id, backing))
    return regions


def write_vhdl_regions(fp, width, regions):
    digits = width // 4
    fp.write("""
  subtype system_paddr is std_logic_vector(GLOB_PHYS_ADDR_BITS - 1 downto 0);
  type dram_region_t is record
    system_base, last_byte, controller_base : system_paddr;
    memory_id : natural;
  end record;
  type dram_region_array is array (natural range <>) of dram_region_t;
""")
    high = [r for r in regions if r.system_base >= (1 << 32)]
    if high:
        fp.write(f'  constant DRAM_LOW_LENGTH : std_logic_vector(31 downto 0) := x"{sum(r.size for r in regions if r not in high):08x}";\n')
    else:
        fp.write("  constant DRAM_LOW_LENGTH : std_logic_vector(31 downto 0) := DRAM_LENGTH;\n")
    fp.write(f'  constant DRAM_HIGH_BASE : std_logic_vector(63 downto 0) := x"{high[0].system_base if high else 0:016x}";\n')
    fp.write(f'  constant DRAM_HIGH_LENGTH : std_logic_vector(63 downto 0) := x"{sum(r.size for r in high):016x}";\n')
    if regions:
        fp.write(f"  constant DRAM_REGIONS : dram_region_array(0 to {len(regions) - 1}) := (\n")
        values = [f'    {i} => (x"{r.system_base:0{digits}x}", x"{r.last_byte:0{digits}x}", '
                  f'x"{r.controller_base:0{digits}x}", {r.memory_id})' for i, r in enumerate(regions)]
        fp.write(",\n".join(values) + ");\n")
    else:
        fp.write("  constant DRAM_REGIONS : dram_region_array(1 to 0) := "
                 "(others => ((others => '0'), (others => '0'), (others => '0'), 0));\n")
    fp.write("""  function dram_region_index(address, last_address : std_logic_vector) return integer;
""")


REGION_PACKAGE_BODY = """
package body esp_global is
  function dram_region_index(address, last_address : std_logic_vector) return integer is
  begin
    if unsigned(last_address) < unsigned(address) then
      return -1;
    end if;
    for i in DRAM_REGIONS'range loop
      if unsigned(address) >= unsigned(DRAM_REGIONS(i).system_base) and
         unsigned(last_address) <= unsigned(DRAM_REGIONS(i).last_byte) then
        return i;
      end if;
    end loop;
    return -1;
  end;
end package body;
"""
