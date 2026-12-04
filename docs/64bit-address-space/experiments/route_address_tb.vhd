-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.allcaches.all;
use work.nocpackage.all;
use work.cachepackage.all;

-- Uses the two-memory VCU118 PA48 profile. Entries 0/1 have identical low
-- address bits, entry 2 describes an independent low SLM BAR.
entity route_address_tb is end;
architecture test of route_address_tb is
  constant low_addr : system_paddr := x"000080000020";
  constant high_addr : system_paddr := x"800080000020";
  constant slm_addr : system_paddr := x"000004000010";
  constant empty_table : tile_mem_info_vector(0 to 0) := (others => tile_mem_info_none);
  constant memory : tile_mem_info_vector(0 to 2) := (
    (x"1", x"2", 16#800#, 16#c00#),
    (x"3", x"4", 16#c00#, 16#c00#),
    (x"5", x"6", 16#040#, 16#fff#));
begin
  process
    variable env : noc_axi_envelope_t;
    variable route : noc_mem_route_t;
    variable homes : tile_mem_info_vector(0 to MEM_ID_RANGE_MSB);
    variable peer_x, peer_y : yx_vec(0 to 2**NL2_MAX_LOG2 - 1);
    variable to_peer : std_ulogic;
    variable line : line_addr_t;
    variable hdr : coh_noc_flit_type;
    variable padded : max_noc_flit_type;
    variable dest_x, dest_y : local_yx;
  begin
    assert GLOB_PHYS_ADDR_BITS = 48 and CFG_NMEM_TILE = 2 severity failure;
    for i in 0 to 2 loop
      if i=0 then
        route := noc_mem_route(memory, 3, 2, low_addr, low_addr);
      elsif i=1 then
        route := noc_mem_route(memory, 3, 2, high_addr, high_addr);
      else
        route := noc_mem_route(memory, 3, 2, slm_addr, slm_addr);
      end if;
      assert route.valid and route.x = memory(i).x and route.y = memory(i).y severity failure;
    end loop;
    route := noc_mem_route(memory(2 to 2), 1, 0, slm_addr, slm_addr);
    assert route.valid and route.x = x"5" and route.y = x"6" severity failure;
    route := noc_mem_route(memory(2 to 2), 1, 0, low_addr, low_addr);
    assert not route.valid severity failure;
    route := noc_mem_route(memory, 3, 2, x"0000bffffff8", x"0000c0000007");
    assert not route.valid severity failure;
    route := noc_mem_route(memory, 3, 2, x"100004000010", x"100004000017");
    assert not route.valid severity failure;
    route := noc_mem_route(empty_table, 0, 0, high_addr, high_addr);
    assert not route.valid severity failure;
    env := noc_axi_envelope(high_addr, "000000010", "011", "01");
    assert env.valid and env.first = high_addr and env.last = x"80008000002f" severity failure;
    env := noc_axi_envelope(x"800080000ff8", "000000010", "011", "01");
    assert not env.valid severity failure;
    env := noc_axi_envelope(x"fffffffffff8", "000000010", "011", "01");
    assert not env.valid severity failure;
    env := noc_axi_envelope(high_addr, "000000010", "100", "01");
    assert not env.valid severity failure;
    assert not noc_addr_fits(high_addr, 32) severity failure;
    assert noc_payload_to_addr(noc_addr_to_payload(high_addr, 64)) = high_addr severity failure;
    assert noc_payload_to_addr(x"80000020") = low_addr severity failure;
    homes := (others => tile_mem_info_none);
    homes(0) := memory(0);
    homes(1) := memory(1);
    peer_x := (others => x"7");
    peer_y := (others => x"8");
    for select_home in 0 to 2 loop
      if select_home=0 then
        line := low_addr(low_addr'high downto LINE_RANGE_LO);
      else
        line := high_addr(high_addr'high downto LINE_RANGE_LO);
      end if;
      if select_home=2 then to_peer := '1'; else to_peer := '0'; end if;
      for dcs in boolean loop
        if dcs then
          hdr := make_dcs_header((others => '0'), homes, 2, (others => '0'), line, x"0", x"0",
            to_peer, (others => '0'), (others => '0'),
            peer_x, peer_y, (others => '1'));
        else
          hdr := make_header((others => '0'), homes, 2, (others => '0'), line, x"0", x"0",
            to_peer, (others => '0'),
            peer_x, peer_y, (others => '1'));
        end if;
        padded := std_logic_vector(resize(unsigned(hdr), padded'length));
        dest_x := get_destination_x(COH_NOC_FLIT_SIZE, padded);
        dest_y := get_destination_y(COH_NOC_FLIT_SIZE, padded);
        if select_home=2 then
          assert dest_x = x"7" and dest_y = x"8" severity failure;
        else
          assert dest_x = memory(select_home).x and dest_y = memory(select_home).y severity failure;
        end if;
      end loop;
    end loop;
    report "PASS PA48 DDR and SLM routes, both cache header formats, peer destinations and invalid burst envelopes";
    wait;
  end process;
end;
