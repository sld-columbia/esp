-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.esp_global.all;
use work.amba.all;
use work.nocpackage.all;
entity tp_narrow_window_tb is end;
architecture test of tp_narrow_window_tb is
  constant homes : tile_mem_info_vector(0 to 1) := ((x"1",x"2",16#800#,16#c00#),(x"3",x"4",16#c00#,16#c00#));
  signal clk : std_logic := '0';
  signal rst : std_logic := '0';
  signal push, pop_rsp, empty_rsp : std_logic;
  signal rx : dma_noc_flit_type;
  signal accepted : std_logic_vector(7 downto 0);
  signal tx : dma_noc_flit_type;
  signal m : axi_mosi_vector(0 to 0) := (others=>axi_mosi_none);
  signal s : axi_somi_vector(0 to 0);
  component route_probe_endpoint
    port (clk, rst, push : in std_logic; tx : in std_logic_vector(65 downto 0); pop_rsp : in std_logic;
          rx : out std_logic_vector(65 downto 0); empty_rsp : out std_logic; accepted : out std_logic_vector(7 downto 0));
  end component;
begin
  clk<=not clk after 5 ns;
  endpoint: route_probe_endpoint port map(clk,rst,push,tx,pop_rsp,rx,empty_rsp,accepted);
  proxy: entity work.tp_axislv2noc generic map(tech=>1,nmst=>1,retarget_for_dma=>1,mem_axi_port=>0,mem_num=>2,mem_info=>homes,
        this_noc_flit_size=>DMA_NOC_FLIT_SIZE,slv_y=>x"0",slv_x=>x"0")
      port map(rst=>rst,clk=>clk,local_y=>x"0",local_x=>x"0",mosi=>m,somi=>s,
        coherence_req_wrreq=>push,coherence_req_data_in=>tx,coherence_req_full=>'0',
        coherence_rsp_rcv_rdreq=>pop_rsp,coherence_rsp_rcv_data_out=>rx,coherence_rsp_rcv_empty=>empty_rsp,
        remote_ahbs_snd_wrreq=>open,remote_ahbs_snd_data_in=>open,remote_ahbs_snd_full=>'0',
        remote_ahbs_rcv_rdreq=>open,remote_ahbs_rcv_data_out=>(others=>'0'),remote_ahbs_rcv_empty=>'1',coherence=>0);
  process
    constant low : system_paddr := x"0000bffffff8";
    constant high : system_paddr := x"8000bffffff8";
    procedure read_ax(a : system_paddr; size, count, ident : natural; err : boolean) is
      variable n : natural := to_integer(unsigned(accepted));
      variable lane, bytes : natural;
      variable expected : std_logic_vector(63 downto 0);
    begin
      m(0).ar.id<=std_logic_vector(to_unsigned(ident,XID_WIDTH)); m(0).ar.addr<=a;
      m(0).ar.len<=std_logic_vector(to_unsigned(count-1,8)); m(0).ar.size<=std_logic_vector(to_unsigned(size,3));
      m(0).ar.burst<="01"; m(0).ar.valid<='1';
      loop wait until rising_edge(clk); exit when s(0).ar.ready='1'; end loop;
      wait until falling_edge(clk); m(0).ar.valid<='0';
      if err then
        for stall in 1 to 20 loop wait until rising_edge(clk); end loop;
      end if;
      for i in 1 to count loop
        loop wait until rising_edge(clk); exit when s(0).r.valid='1'; end loop;
        for j in 1 to 5 loop
          assert s(0).r.valid='1' and s(0).r.id=std_logic_vector(to_unsigned(ident,XID_WIDTH))
            and ((s(0).r.last='1')=(i=count)) severity failure;
          if err then
            assert s(0).r.resp="11" and s(0).r.data=x"0000000000000000"
              report "request expected local DECERR without a remote response" severity failure;
          else
            if a(47)='1' then expected:=x"8897a6b5c4d3e2f1"; else expected:=x"7263544536271809"; end if;
            lane:=to_integer(unsigned(a(2 downto 0))); bytes:=2**size;
            assert s(0).r.resp="00" and s(0).r.data(8*(lane+bytes)-1 downto 8*lane)=expected(8*(lane+bytes)-1 downto 8*lane)
              report "wrong AXI lane for address=" & to_hstring(a) & " bytes=" & integer'image(bytes) severity failure;
          end if;
          wait until rising_edge(clk);
        end loop;
        wait until falling_edge(clk); m(0).r.ready<='1'; wait until rising_edge(clk);
        assert s(0).r.valid='1' severity failure;
        wait until falling_edge(clk); m(0).r.ready<='0';
      end loop;
      if err then assert to_integer(unsigned(accepted))=n report "DECERR reached memory" severity failure;
      else assert to_integer(unsigned(accepted))=n+1 report "single transfer did not issue exactly one memory AR" severity failure; end if;
    end;
    variable base : system_paddr;
  begin
    wait for 120 ns; wait until falling_edge(clk); rst<='1'; wait until falling_edge(clk);
    for bank in 0 to 1 loop
      if bank=0 then base:=low; else base:=high; end if;
      for size in 0 to 2 loop
        read_ax(base,size,2,711,true);
        for i in 0 to (8/(2**size))-1 loop
          read_ax(std_logic_vector(unsigned(base)+i*(2**size)),size,1,544+i,false);
        end loop;
      end loop;
      read_ax(base,3,1,402,false);
      read_ax(std_logic_vector(unsigned(base)+1),3,1,922,true);
    end loop;
    report "PASS mixed third-party narrow reads at DDR window ends, 30 single-beat AR and eight local DECERR transactions";
    finish;
  end process;
  process begin wait for 40 us; assert false report "narrow-read timeout" severity failure; end process;
end;
