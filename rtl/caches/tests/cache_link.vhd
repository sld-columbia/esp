-- SPDX-License-Identifier: Apache-2.0
-- Bounded packet transport among CPU(0,0), accelerator(1,0), home(0,1).
-- Every endpoint uses its production NoC queue interface.
library ieee;
use ieee.std_logic_1164.all;
use work.nocpackage.all;
package cache_link_pkg is
  type flits is array (0 to 2) of coh_noc_flit_type;
  subtype pins is std_logic_vector(0 to 2);
end package;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.nocpackage.all;
use work.cache_link_pkg.all;
entity cache_link is
  port (clk, rst : in std_logic; put : in pins; tx : in flits; full : out pins;
        get : in pins; rx : out flits; empty : out pins);
end;
architecture sim of cache_link is
  signal head : flits;
  signal pop, unavailable, push, blocked : pins;
  signal sent : coh_noc_flit_type;
  signal source, destination, next_source, selected, dest : integer range 0 to 2 := 0;
  signal locked, transfer : std_logic := '0';
begin
  ports: for i in 0 to 2 generate
    ingress: entity work.fifo_custom generic map(depth=>4, width=>COH_NOC_FLIT_SIZE)
      port map(clk,rst,pop(i),put(i),tx(i),unavailable(i),full(i),open,head(i));
    egress: entity work.fifo_custom generic map(depth=>4, width=>COH_NOC_FLIT_SIZE)
      port map(clk,rst,get(i),push(i),sent,empty(i),blocked(i),open,rx(i));
    process(clk) begin
      if rising_edge(clk) and rst='1' then
        assert not (put(i)='1' and full(i)='1') report "NoC source overflow" severity failure;
        assert not (get(i)='1' and empty(i)='1') report "NoC sink underflow" severity failure;
      end if;
    end process;
  end generate;
  process(all)
    variable s, d : integer range 0 to 2;
    variable x, y : local_yx;
  begin
    s:=source; d:=destination; pop<=(others=>'0'); push<=(others=>'0'); transfer<='0';
    if locked='0' then
      for offset in 0 to 2 loop
        s:=(next_source+offset) mod 3;
        exit when unavailable(s)='0';
      end loop;
      if unavailable(s)='0' then
        x:=get_destination_x(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & head(s));
        y:=get_destination_y(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & head(s));
        if unsigned(x)=0 and unsigned(y)=0 then d:=0;
        elsif unsigned(x)=1 and unsigned(y)=0 then d:=1;
        elsif unsigned(x)=0 and unsigned(y)=1 then d:=2;
        else d:=0;
        end if;
      end if;
    end if;
    selected<=s; dest<=d; sent<=head(s);
    if unavailable(s)='0' and blocked(d)='0' then pop(s)<='1'; push(d)<='1'; transfer<='1'; end if;
  end process;
  process(clk)
    variable pre : noc_preamble_type;
  begin
    if rising_edge(clk) then
      if rst='0' then locked<='0'; next_source<=0;
      elsif transfer='1' then
        pre:=get_preamble(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & sent);
        if locked='0' then
          assert pre=PREAMBLE_HEADER or pre=PREAMBLE_1FLIT report "packet did not start with header" severity failure;
          assert to_integer(unsigned(get_destination_x(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & sent)))+
            to_integer(unsigned(get_destination_y(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & sent)))<=1
            report "invalid destination XY" severity failure;
        end if;
        source<=selected; destination<=dest;
        if pre=PREAMBLE_TAIL or pre=PREAMBLE_1FLIT then locked<='0'; next_source<=(selected+1) mod 3;
        else locked<='1'; end if;
      end if;
    end if;
  end process;
end;
