-- SPDX-License-Identifier: Apache-2.0
-- Real VHDL NoC/AXI wrapper, generated RTL binding, LLC and FPGA RAM.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.esp_global.all;
use work.amba.all;
use work.allcaches.all;
use work.nocpackage.all;

entity llc_dma_packet_tb is
  generic (WIDTH : positive := 48; AHB : natural := 0; SPANDEX_PACKET : boolean := false);
end;

architecture test of llc_dma_packet_tb is
  subtype pa_t is unsigned(WIDTH-1 downto 0);
  constant BASE : pa_t := resize(unsigned'(x"80001000"), WIDTH);
  function upper_base return pa_t is
    variable a : pa_t := BASE;
  begin
    if WIDTH=48 then a(WIDTH-1) := '1'; else a(28) := '1'; end if;
    return a;
  end;
  constant HIGH : pa_t := upper_base;
  constant FOUR_G_MINUS_LINE : pa_t := resize(unsigned'(x"fffffff0"), WIDTH);
  subtype beat_t is std_logic_vector(63 downto 0);
  function backing(a : pa_t) return beat_t is
    variable bank : natural;
    variable offset : natural := to_integer(a(7 downto 0));
  begin
    if a - offset = BASE then bank := 0;
    elsif a - offset = HIGH then bank := 1;
    elsif WIDTH=48 and a >= FOUR_G_MINUS_LINE and a < FOUR_G_MINUS_LINE + 16 then bank := 2;
    elsif WIDTH=48 and a >= FOUR_G_MINUS_LINE + 16 and a < FOUR_G_MINUS_LINE + 32 then bank := 3;
    else assert false report "outside sparse AXI banks " & to_hstring(a) severity failure;
    end if;
    return std_logic_vector(to_unsigned(16#45879010# + 65536*bank + offset+4,32)) &
           std_logic_vector(to_unsigned(16#15678000# + 65536*bank + offset,32));
  end;
  constant ZERO_XY : local_yx := (others=>'0');
  constant ETH_X : local_yx := std_logic_vector(to_unsigned(1,YX_WIDTH));
  function requester_id(legacy, spandex : natural) return natural is
  begin
    if SPANDEX_PACKET then return spandex; end if;
    return legacy;
  end;
  constant accel_id : natural := requester_id(0,5);
  constant ethernet_id : natural := requester_id(1,197);
  component spandex_packet_driver is
    generic (ahb : natural);
    port (clk : in std_logic; rst : out std_logic; req : out dma_noc_flit_type; empty : out std_logic;
          pop : in std_logic; rsp : in dma_noc_flit_type; push : in std_logic; full : out std_logic);
  end component;
  function origins_x return yx_vec is
    variable v : yx_vec(0 to 2**NLLC_MAX_LOG2-1) := (others=>ZERO_XY);
  begin v(ethernet_id):=ETH_X; return v; end;
  signal clk : std_logic := '0';
  signal rst : std_logic := '0';
  signal apbi : apb_slv_in_type := apb_slv_in_none;
  signal apbo : apb_slv_out_type;
  signal private_req, private_rsp, private_fwd, home_rsp : coh_noc_flit_type := (others=>'0');
  signal private_req_empty, private_rsp_empty : std_logic := '1';
  signal private_req_read, private_rsp_read, private_fwd_write, home_rsp_write : std_logic;
  signal grants, dirty_grants, owner_recalls, fence_replies : natural := 0;
  signal req, rsp : dma_noc_flit_type := (others=>'0');
  signal empty : std_logic := '1';
  signal rdreq, wrreq, full : std_logic;
  signal ar_addr : std_logic_vector(WIDTH-1 downto 0);
  signal ar_len : std_logic_vector(7 downto 0);
  signal ar_size : std_logic_vector(2 downto 0);
  signal ar_id, ar_burst : std_logic_vector(1 downto 0);
  signal ar_valid, ar_ready, aw_valid, r_valid, r_ready, r_last : std_logic;
  signal r_data : beat_t := (others=>'0');
  signal cycle : natural := 0;
  signal ahbmi : ahb_mst_in_type := ahbm_in_none;
  signal ahbmo : ahb_mst_out_type;
  signal last_ahb : pa_t := BASE;
  signal fill_valid : std_logic;
  signal fill_addr : pa_t;
  signal axi_base : pa_t := BASE;
  signal axi_beat : natural range 0 to 2 := 2;
  type fills_t is array(0 to 33) of natural;
  signal fills : fills_t := (others=>0);
begin
  clk <= not clk after 5 ns;
  assert WIDTH = GLOB_PHYS_ADDR_BITS and ARCH_BITS=64 and DMA_NOC_WIDTH=64 and BITS_PER_LINE=128
    report "unexpected fixture geometry" severity failure;
  axi_wrapper: if AHB=0 generate
  dut: entity work.llc_wrapper_axi
    generic map (cacheline=>16,sets=>1024,ways=>16,hindex=>1,pindex=>0,eth_dma_id=>ethernet_id,
      cache_tile_id=>(1=>1,others=>0),dma_tile_id=>(others=>0),tile_cache_id=>(0=>0,1=>1,others=>-1),
      tile_dma_id=>(0=>accel_id,1=>ethernet_id,others=>-1),dma_y=>(others=>ZERO_XY),dma_x=>origins_x,
      cache_y=>(others=>ZERO_XY),cache_x=>(1=>ETH_X,others=>ZERO_XY))
    port map (rst=>rst,clk=>clk,local_x=>ZERO_XY,local_y=>ZERO_XY,pconfig=>pconfig_none,
      ar_id=>ar_id,ar_addr=>ar_addr,ar_len=>ar_len,ar_size=>ar_size,ar_burst=>ar_burst,
      ar_lock=>open,ar_prot=>open,ar_valid=>ar_valid,ar_ready=>ar_ready,
      r_id=>"01",r_data=>r_data,r_resp=>"00",r_last=>r_last,r_valid=>r_valid,r_ready=>r_ready,
      aw_id=>open,aw_addr=>open,aw_len=>open,aw_size=>open,aw_burst=>open,aw_lock=>open,
      aw_prot=>open,aw_valid=>aw_valid,aw_ready=>'1',w_data=>open,w_strb=>open,w_last=>open,
      w_valid=>open,w_ready=>'1',b_id=>"01",b_resp=>"00",b_valid=>'0',b_ready=>open,
      apbi=>apbi,apbo=>apbo,coherence_req_rdreq=>private_req_read,coherence_req_data_out=>private_req,
      coherence_req_empty=>private_req_empty,coherence_fwd_wrreq=>private_fwd_write,coherence_fwd_data_in=>private_fwd,
      coherence_fwd_full=>'0',coherence_rsp_snd_wrreq=>home_rsp_write,coherence_rsp_snd_data_in=>home_rsp,
      coherence_rsp_snd_full=>'0',coherence_rsp_rcv_rdreq=>private_rsp_read,coherence_rsp_rcv_data_out=>private_rsp,
      coherence_rsp_rcv_empty=>private_rsp_empty,dma_rcv_rdreq=>rdreq,dma_rcv_data_out=>req,dma_rcv_empty=>empty,
      dma_snd_wrreq=>wrreq,dma_snd_data_in=>rsp,dma_snd_full=>full,ext_req_ready=>'0',ext_req_valid=>open,
      ext_req_data=>open,ext_rsp_ready=>open,ext_rsp_valid=>'0',ext_rsp_data=>(others=>'0'),mon_cache=>open);
  end generate;
  ahb_wrapper: if AHB/=0 generate
  dut: entity work.llc_wrapper
    generic map (cacheline=>16,sets=>1024,ways=>16,hindex=>1,pindex=>0,eth_dma_id=>ethernet_id,
      cache_tile_id=>(1=>1,others=>0),dma_tile_id=>(others=>0),tile_cache_id=>(0=>0,1=>1,others=>-1),
      tile_dma_id=>(0=>accel_id,1=>ethernet_id,others=>-1),dma_y=>(others=>ZERO_XY),dma_x=>origins_x,
      cache_y=>(others=>ZERO_XY),cache_x=>(1=>ETH_X,others=>ZERO_XY))
    port map (rst=>rst,clk=>clk,local_x=>ZERO_XY,local_y=>ZERO_XY,pconfig=>pconfig_none,
      ahbmi=>ahbmi,ahbmo=>ahbmo,
      apbi=>apbi,apbo=>apbo,coherence_req_rdreq=>private_req_read,coherence_req_data_out=>private_req,
      coherence_req_empty=>private_req_empty,coherence_fwd_wrreq=>private_fwd_write,coherence_fwd_data_in=>private_fwd,
      coherence_fwd_full=>'0',coherence_rsp_snd_wrreq=>home_rsp_write,coherence_rsp_snd_data_in=>home_rsp,
      coherence_rsp_snd_full=>'0',coherence_rsp_rcv_rdreq=>private_rsp_read,coherence_rsp_rcv_data_out=>private_rsp,
      coherence_rsp_rcv_empty=>private_rsp_empty,dma_rcv_rdreq=>rdreq,dma_rcv_data_out=>req,dma_rcv_empty=>empty,
      dma_snd_wrreq=>wrreq,dma_snd_data_in=>rsp,dma_snd_full=>full,ext_req_ready=>'0',ext_req_valid=>open,
      ext_req_data=>open,ext_rsp_ready=>open,ext_rsp_valid=>'0',ext_rsp_data=>(others=>'0'),mon_cache=>open);
  end generate;

  native_flow: if not SPANDEX_PACKET generate
    full <= '1' when cycle mod 7 = 3 else '0';
  end generate;
  spandex_flow: if SPANDEX_PACKET generate
    driver: spandex_packet_driver generic map(AHB) port map(clk,rst,req,empty,rdreq,rsp,wrreq,full);
  end generate;
  ar_ready <= '1' when axi_beat=2 and cycle mod 4 /= 1 else '0';
  r_valid <= '1' when axi_beat < 2 else '0';
  r_last <= '1' when axi_beat=1 else '0';
  r_data <= backing(axi_base + 8*axi_beat) when axi_beat<2 else (others=>'0');
  axi_fill: if AHB=0 generate
    fill_valid<=ar_valid and ar_ready;
    fill_addr<=unsigned(ar_addr);
  end generate;
  ahb_fill: if AHB/=0 generate
    ahbmi.hgrant <= (1=>'1',others=>'0');
    ahbmi.hready <= '0' when cycle mod 7=2 else '1';
    ahbmi.hrdata <= backing(last_ahb);
    fill_valid <= '1' when ahbmi.hready='1' and ahbmo.htrans="10" else '0';
    fill_addr <= unsigned(ahbmo.haddr);
    process(clk)
    begin
      if rising_edge(clk) and ahbmi.hready='1' and ahbmo.htrans(1)='1' then
        assert ahbmo.hwrite='0' and ahbmo.hsize="011" report "bad AHB read" severity failure;
        if ahbmo.htrans="10" then
          assert ahbmo.haddr(3 downto 0)="0000" report "unaligned AHB start" severity failure;
        else
          assert unsigned(ahbmo.haddr)=last_ahb+8 report "wrong sequential AHB address" severity failure;
        end if;
        last_ahb<=unsigned(ahbmo.haddr);
      end if;
    end process;
  end generate;

  memory: process(clk)
    variable n : natural;
  begin
    if rising_edge(clk) then
      cycle <= cycle+1;
      if aw_valid='1' then assert false report "unexpected AXI write" severity failure; end if;
      if ar_valid='1' and ar_ready='1' then
        assert ar_len=x"01" and ar_size="011" and ar_burst="01" and ar_id="01" and ar_addr(3 downto 0)="0000"
          report "invalid AXI cache line read" severity failure;
        axi_base<=unsigned(ar_addr); axi_beat<=0;
      elsif r_valid='1' and r_ready='1' then axi_beat<=axi_beat+1;
      end if;
      if fill_valid='1' then
        n := to_integer(unsigned(fill_addr(7 downto 4)));
        if WIDTH=48 and fill_addr = FOUR_G_MINUS_LINE then n:=32;
        elsif WIDTH=48 and fill_addr = FOUR_G_MINUS_LINE + 16 then n:=33;
        elsif unsigned(fill_addr) - n*16 = HIGH then n:=n+16;
        else assert unsigned(fill_addr) - n*16 = BASE report "unknown AXI address " & to_hstring(fill_addr) severity failure; end if;
        fills(n)<=fills(n)+1;
      end if;
      assert not (full='1' and wrreq='1') report "response written to full FIFO" severity failure;
    end if;
  end process;

  observe: process(clk) is
  begin
    if rising_edge(clk) then
      if home_rsp_write='1' and get_preamble(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & home_rsp)=PREAMBLE_HEADER and
         get_msg_type(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & home_rsp)=RSP_EDATA then grants<=grants+1; end if;
      if home_rsp_write='1' and get_preamble(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & home_rsp)=PREAMBLE_HEADER and
         get_msg_type(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & home_rsp)=RSP_DATA then dirty_grants<=dirty_grants+1; end if;
      if private_fwd_write='1' and get_preamble(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & private_fwd)=PREAMBLE_HEADER and
         get_msg_type(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & private_fwd)=FWD_GETM_NOCOH then
        assert get_destination_x(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & private_fwd)=ZERO_XY severity failure;
        owner_recalls<=owner_recalls+1;
      end if;
      if wrreq='1' and get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & rsp)=PREAMBLE_1FLIT and
         get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & rsp)=DMA_FENCE_ACK then fence_replies<=fence_replies+1; end if;
    end if;
  end process;

  native_cases: if not SPANDEX_PACKET generate
  stimulus: process
    procedure send(f : dma_noc_flit_type) is
    begin
      req<=f; empty<='0';
      loop wait until rising_edge(clk); exit when rdreq='1'; end loop;
      wait until falling_edge(clk); empty<='1';
    end;
    procedure receive(variable f : out dma_noc_flit_type) is
    begin
      loop wait until rising_edge(clk); exit when wrreq='1'; end loop;
      f:=rsp; wait until falling_edge(clk);
    end;
    procedure dma_fence(origin : local_yx; expect_reply : boolean := true) is
      variable f : dma_noc_flit_type;
    begin
      f := create_header(DMA_NOC_FLIT_SIZE,ZERO_XY,origin,ZERO_XY,ZERO_XY,DMA_FENCE_REQ,(others=>'0'));
      f(f'high downto f'high-1) := PREAMBLE_1FLIT; send(f);
      if not expect_reply then
        for i in 1 to 30 loop
          wait until rising_edge(clk);
          assert wrreq='0' report "unexpected reply to discarded marker" severity failure;
        end loop;
        wait until falling_edge(clk);
        return;
      end if;
      receive(f);
      assert get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=PREAMBLE_1FLIT and
             get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=origin and
             get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=DMA_FENCE_ACK and
             get_reserved_field(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=x"00"
        report "wrong DMA fence acknowledgment" severity failure;
      wait until falling_edge(clk);
    end;
    procedure send_private(signal data : out coh_noc_flit_type; signal is_empty : out std_logic;
                           signal accept : in std_logic; f : coh_noc_flit_type) is
    begin
      data<=f; is_empty<='0';
      loop wait until rising_edge(clk); exit when accept='1'; end loop;
      wait until falling_edge(clk); is_empty<='1';
    end;
    procedure owner_reply(origin : local_yx; opcode : noc_msg_type) is
      variable f : coh_noc_flit_type := (others=>'0');
    begin
      send_private(private_rsp,private_rsp_empty,private_rsp_read,
                   create_header(COH_NOC_FLIT_SIZE,ZERO_XY,origin,ZERO_XY,ZERO_XY,opcode,(others=>'0')));
      f(f'high downto f'high-1):=PREAMBLE_TAIL; f(WIDTH-1 downto 0):=std_logic_vector(HIGH);
      send_private(private_rsp,private_rsp_empty,private_rsp_read,f);
    end;
    procedure owner_data(origin : local_yx; corrupt : boolean := false) is
      variable f : coh_noc_flit_type := (others=>'0');
    begin
      send_private(private_rsp,private_rsp_empty,private_rsp_read,
                   create_header(COH_NOC_FLIT_SIZE,ZERO_XY,origin,ZERO_XY,ZERO_XY,RSP_DATA,(others=>'0')));
      f(f'high downto f'high-1):=PREAMBLE_BODY; f(WIDTH-1 downto 0):=std_logic_vector(HIGH);
      send_private(private_rsp,private_rsp_empty,private_rsp_read,f);
      for i in 0 to 1 loop
        if i=1 then f(f'high downto f'high-1):=PREAMBLE_TAIL; end if;
        f(63 downto 0):=backing(HIGH+i*8);
        if corrupt then f(63 downto 0):=not f(63 downto 0); end if;
        send_private(private_rsp,private_rsp_empty,private_rsp_read,f);
      end loop;
    end;
    procedure check_eviction_ack is
      variable f : coh_noc_flit_type := (others=>'0');
      variable ack : coh_noc_flit_type;
      variable granted : natural := grants;
    begin
      send_private(private_req,private_req_empty,private_req_read,
                   create_header(COH_NOC_FLIT_SIZE,ZERO_XY,ETH_X,ZERO_XY,ZERO_XY,REQ_GETS_W,x"01"));
      f(f'high downto f'high-1):=PREAMBLE_TAIL; f(WIDTH-1 downto 0):=std_logic_vector(HIGH);
      send_private(private_req,private_req_empty,private_req_read,f);
      if grants=granted then wait until grants=granted+1; end if;
      for i in 1 to 20 loop wait until rising_edge(clk); end loop;
      wait until falling_edge(clk);
      send_private(private_req,private_req_empty,private_req_read,
                   create_header(COH_NOC_FLIT_SIZE,ZERO_XY,ETH_X,ZERO_XY,ZERO_XY,REQ_PUTS,x"01"));
      send_private(private_req,private_req_empty,private_req_read,f);
      for i in 0 to 1 loop
        loop
          wait until rising_edge(clk);
          if CFG_CACHE_DMA_FENCE /= 0 then
            assert home_rsp_write='0' report "unordered eviction response in capable mode" severity failure;
            ack:=private_fwd; exit when private_fwd_write='1';
          else
            assert private_fwd_write='0' report "legacy response changed plane" severity failure;
            ack:=home_rsp; exit when home_rsp_write='1';
          end if;
        end loop;
        if i=0 then
          -- MESI PUTACK uses the low opcode 3 on either plane.
          assert get_preamble(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & ack)=PREAMBLE_HEADER and
                 get_msg_type(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & ack)=FWD_PUT_ACK and
                 get_destination_x(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & ack)=ETH_X
              report "bad eviction acknowledgment header " & to_hstring(ack) severity failure;
        else
          assert get_preamble(COH_NOC_FLIT_SIZE,coh_noc_flit_pad & ack)=PREAMBLE_TAIL and
                 unsigned(ack(WIDTH-1 downto 0))=HIGH report "bad eviction acknowledgment address" severity failure;
        end if;
      end loop;
      wait until falling_edge(clk);
      report "checked private eviction acknowledgment plane and high address, capability=" & integer'image(CFG_CACHE_DMA_FENCE);
    end;
    procedure check_owner_recall(modified : boolean) is
      variable p : coh_noc_flit_type := (others=>'0');
      variable d : dma_noc_flit_type := (others=>'0');
      variable before_replies : natural := fence_replies;
      variable before_recalls : natural := owner_recalls;
      variable opcode : noc_msg_type := REQ_GETS_W;
    begin
      if modified then opcode:=REQ_GETM_W; end if;
      send_private(private_req,private_req_empty,private_req_read,
                   create_header(COH_NOC_FLIT_SIZE,ZERO_XY,ZERO_XY,ZERO_XY,ZERO_XY,opcode,x"01"));
      p(p'high downto p'high-1):=PREAMBLE_TAIL; p(WIDTH-1 downto 0):=std_logic_vector(HIGH);
      send_private(private_req,private_req_empty,private_req_read,p);
      if modified then wait until dirty_grants=1; else wait until grants=1; end if;
      send(create_header(DMA_NOC_FLIT_SIZE,ZERO_XY,ZERO_XY,ZERO_XY,ZERO_XY,REQ_DMA_WRITE,(others=>'0')));
      d(d'high downto d'high-1):=PREAMBLE_BODY; d(WIDTH-1 downto 0):=std_logic_vector(HIGH); send(d);
      d(d'high downto d'high-1):=PREAMBLE_TAIL; d(63 downto 0):=backing(HIGH); send(d);
      d:=create_header(DMA_NOC_FLIT_SIZE,ZERO_XY,ZERO_XY,ZERO_XY,ZERO_XY,DMA_FENCE_REQ,(others=>'0'));
      d(d'high downto d'high-1):=PREAMBLE_1FLIT; send(d);
      if owner_recalls=before_recalls then wait until owner_recalls=before_recalls+1; end if;
      owner_reply((others=>'1'),RSP_INV_ACK); -- Unmapped origin, matches reset ID by truncation.
      p(p'high downto p'high-1):=PREAMBLE_TAIL;
      send_private(private_rsp,private_rsp_empty,private_rsp_read,p);
      owner_reply(ZERO_XY,"00010");          -- Foreign opcode with native ACK low bits.
      owner_reply(ETH_X,RSP_INV_ACK);        -- Real peer, different from current owner.
      if modified then
        owner_reply(ZERO_XY,RSP_INV_ACK); -- M must return data even for the correct source.
        owner_data(ETH_X,true);
      end if;
      for i in 1 to 80 loop wait until rising_edge(clk); end loop;
      assert fence_replies=before_replies report "invalid NoC response retired current owner" severity failure;
      wait until falling_edge(clk);
      if modified then owner_data(ZERO_XY); else owner_reply(ZERO_XY,RSP_INV_ACK); end if;
      receive(d);
      assert get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & d)=DMA_FENCE_ACK and
             get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & d)=PREAMBLE_1FLIT and
             get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & d)=ZERO_XY and fence_replies=before_replies+1
        report "missing clean-owner fence completion" severity failure;
      if modified then owner_data(ZERO_XY,true); end if; -- late duplicate cannot corrupt current line
      report "checked native owner recall and invalid source/opcode rejection, modified=" & boolean'image(modified);
    end;
    procedure dma_read(a : pa_t; count : positive; eth : boolean) is
      variable f : dma_noc_flit_type;
      variable start_x : local_yx := ZERO_XY;
      variable nbytes : positive := 8;
      variable addr : pa_t;
      variable expected : beat_t;
      variable preamble : noc_preamble_type;
    begin
      if eth then start_x:=ETH_X; nbytes:=4; end if;
      send(create_header(DMA_NOC_FLIT_SIZE,ZERO_XY,start_x,ZERO_XY,ZERO_XY,REQ_DMA_READ,(others=>'0')));
      f:=(others=>'0'); f(f'high downto f'high-1):=PREAMBLE_BODY;
      f(WIDTH-1 downto 0):=std_logic_vector(a); send(f);
      f:=(others=>'0'); f(f'high downto f'high-1):=PREAMBLE_TAIL;
      f(31 downto 0):=std_logic_vector(to_unsigned(count,32)); send(f);
      receive(f);
      assert get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=PREAMBLE_HEADER and
             get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=start_x and
             get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=RSP_DATA_DMA
        report "wrong response header " & to_hstring(f) severity failure;
      for i in 0 to count-1 loop
        receive(f); addr:=a+(i*nbytes);
        expected:=backing(addr - to_integer(addr(2 downto 0)));
        if eth then
          if addr(2)='1' then expected:=x"00000000" & expected(63 downto 32);
          else expected:=x"00000000" & expected(31 downto 0); end if;
        end if;
        if i=count-1 then preamble:=PREAMBLE_TAIL; else preamble:=PREAMBLE_BODY; end if;
        assert f(f'high downto f'high-1)=preamble and f(63 downto 0)=expected
          report "unexpected response at " & to_hstring(addr) & " count=" & integer'image(count) &
                 " word=" & integer'image(i) & " eth=" & boolean'image(eth) & " got=" & to_hstring(f) &
                 " expected=" & to_hstring(preamble & expected) severity failure;
      end loop;
      for i in 1 to 18 loop
        wait until rising_edge(clk);
        assert wrreq/='1' report "extra response after tail" severity failure;
      end loop;
      wait until falling_edge(clk);
      report "checked DMA address=" & to_hstring(a) & " count=" & integer'image(count) &
             " bytes_per_word=" & integer'image(nbytes);
    end;
  begin
    wait for 250 ns; wait until falling_edge(clk); rst<='1';
    -- Start with an explicit directory reset through its actual APB port.
    wait until falling_edge(clk);
    apbi.psel(0)<='1'; apbi.penable<='1'; apbi.pwrite<='1'; apbi.pwdata<=x"00000001";
    wait until falling_edge(clk);
    apbi<=apb_slv_in_none; apbi.paddr(2)<='1';
    loop wait until rising_edge(clk); exit when apbo.prdata(0)='1'; end loop;
    wait until falling_edge(clk);
    dma_read(BASE,1,false);
    dma_read(HIGH+8,5,false);
    dma_read(BASE+8,3,false);
    dma_read(HIGH+16#40#,4,true);
    dma_read(HIGH+16#54#,3,true);
    dma_read(HIGH+16#60#,1,true);
    for offset in 0 to 3 loop
      for n in 1 to 6 loop
        dma_read(HIGH+16#80#+4*offset,n,true);
      end loop;
    end loop;
    dma_read(BASE,1,false);
    assert fills=fills_t'(0=>1,1=>1,16=>1,17=>1,18=>1,20=>1,21=>1,22=>1,24=>1,25=>1,26=>1,others=>0)
      report "wrong independent AXI line fills" severity failure;
    if WIDTH=48 then
      dma_read(FOUR_G_MINUS_LINE+8,3,false);
      dma_read(FOUR_G_MINUS_LINE+12,4,true);
      assert fills(32)=1 and fills(33)=1 report "missing independent fills across 4 GiB" severity failure;
    end if;
    if CFG_CACHE_DMA_FENCE /= 0 then
      check_owner_recall(false);
      check_owner_recall(true);
      dma_read(HIGH,2,false);
    end if;
    check_eviction_ack;
    dma_fence((others=>'1'), false);
    dma_fence(ZERO_XY, CFG_CACHE_DMA_FENCE /= 0);
    dma_fence(ETH_X, CFG_CACHE_DMA_FENCE /= 0);
    dma_read(BASE,1,false);
    report "PASS LLC packet wrapper PA" & integer'image(WIDTH) & " AHB=" & integer'image(AHB) & " RV64 and Ethernet reads";
    finish;
  end process;
  end generate;
  watchdog: process begin wait for 600 us; assert false report "wrapper test timed out" severity failure; end process;
end architecture;
