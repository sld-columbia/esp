-- SPDX-License-Identifier: Apache-2.0
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use std.env.all;
use work.esp_global.all;
use work.amba.all;
use work.nocpackage.all;

entity axi_route_fsm_tb is
  generic (TP : natural range 0 to 1 := 0);
end;
architecture test of axi_route_fsm_tb is
  constant NMST : positive := 3 - 2*TP;
  constant MEM : natural := 1-TP;
  constant HOMES : tile_mem_info_vector(0 to 1) :=
    ((x"1",x"2",16#800#,16#c00#),(x"3",x"4",16#c00#,16#c00#));
  constant LOW  : system_paddr := x"000080001000";
  constant HIGH : system_paddr := x"800080001000";
  constant HOLE : system_paddr := x"400080001000";
  constant EDGE : system_paddr := x"0000c0000000";
  signal clk : std_logic := '0';
  signal rst : std_logic := '0';
  signal m : axi_mosi_vector(0 to NMST-1) := (others=>axi_mosi_none);
  signal s : axi_somi_vector(0 to NMST-1);
  signal qsend, qrecv, msend, mrecv, empty, full : std_logic;
  signal tx, rx : dma_noc_flit_type := (others=>'0');
  type packets_t is array(0 to 127) of dma_noc_flit_type;
  signal flits : packets_t;
  signal nf, ticks, bhand, rhand, whand, arhand, awhand : natural := 0;
  signal phase : natural := 0;
  signal block_packets, force_full : boolean := false;
  function id(n : natural) return std_logic_vector is
  begin return std_logic_vector(to_unsigned(n,XID_WIDTH)); end;
  function last(i,count : positive) return std_logic is
  begin if i=count then return '1'; else return '0'; end if; end;
begin
  clk<=not clk after 5 ns;
  full<='1' when force_full or ticks mod 5=1 else '0';
  assert GLOB_PHYS_ADDR_BITS=48 and CFG_NMEM_TILE=2 and COH_NOC_FLIT_SIZE=DMA_NOC_FLIT_SIZE and DMA_NOC_WIDTH=64 severity failure;
  cpu: if TP=0 generate
    dut: entity work.axislv2noc
      generic map(tech=>1,nmst=>NMST,retarget_for_dma=>0,mem_axi_port=>MEM,mem_num=>2,mem_info=>HOMES,
        this_noc_flit_size=>COH_NOC_FLIT_SIZE,slv_y=>x"5",slv_x=>x"6")
      port map(rst=>rst,clk=>clk,local_y=>x"0",local_x=>x"0",mosi=>m,somi=>s,
        coherence_req_wrreq=>qsend,coherence_req_data_in=>tx,coherence_req_full=>full,
        coherence_rsp_rcv_rdreq=>qrecv,coherence_rsp_rcv_data_out=>rx,coherence_rsp_rcv_empty=>empty,
        remote_ahbs_snd_wrreq=>msend,remote_ahbs_snd_data_in=>open,remote_ahbs_snd_full=>'0',
        remote_ahbs_rcv_rdreq=>mrecv,remote_ahbs_rcv_data_out=>(others=>'0'),remote_ahbs_rcv_empty=>'1',coherence=>0);
  end generate;
  accelerator: if TP=1 generate
    dut: entity work.tp_axislv2noc
      generic map(tech=>1,nmst=>NMST,retarget_for_dma=>1,mem_axi_port=>MEM,mem_num=>2,mem_info=>HOMES,
        this_noc_flit_size=>DMA_NOC_FLIT_SIZE,slv_y=>x"5",slv_x=>x"6")
      port map(rst=>rst,clk=>clk,local_y=>x"0",local_x=>x"0",mosi=>m,somi=>s,
        coherence_req_wrreq=>qsend,coherence_req_data_in=>tx,coherence_req_full=>full,
        coherence_rsp_rcv_rdreq=>qrecv,coherence_rsp_rcv_data_out=>rx,coherence_rsp_rcv_empty=>empty,
        remote_ahbs_snd_wrreq=>msend,remote_ahbs_snd_data_in=>open,remote_ahbs_snd_full=>'0',
        remote_ahbs_rcv_rdreq=>mrecv,remote_ahbs_rcv_data_out=>(others=>'0'),remote_ahbs_rcv_empty=>'1',coherence=>0);
  end generate;

  monitor: process(clk)
  begin
    if rising_edge(clk) then
      ticks<=ticks+1;
      if rst='1' then
        assert msend/='1' and mrecv/='1' report "unexpected misc NoC activity" severity failure;
        if qsend='1' then
          assert not block_packets and full/='1' report "rejected request or full FIFO emitted flit" severity failure;
          flits(nf)<=tx; nf<=nf+1;
        end if;
        assert not (qrecv='1' and empty='1') report "popped empty NoC response FIFO" severity failure;
        for i in m'range loop
          if m(i).b.ready='1' and s(i).b.valid='1' then bhand<=bhand+1; end if;
          if m(i).r.ready='1' and s(i).r.valid='1' then rhand<=rhand+1; end if;
          if m(i).w.valid='1' and s(i).w.ready='1' then whand<=whand+1; end if;
          if m(i).ar.valid='1' and s(i).ar.ready='1' then arhand<=arhand+1; end if;
          if m(i).aw.valid='1' and s(i).aw.ready='1' then awhand<=awhand+1; end if;
        end loop;
      end if;
    end if;
  end process;

  driver: process
    procedure edge is begin wait until rising_edge(clk); end;
    procedure fall is begin wait until falling_edge(clk); end;
    procedure ar(portno,axi_id,beats : natural; a : system_paddr; size : std_logic_vector(2 downto 0) := "011";
                 burst : std_logic_vector(1 downto 0) := "01") is
    begin
      m(portno).ar.addr<=a; m(portno).ar.id<=id(axi_id); m(portno).ar.len<=std_logic_vector(to_unsigned(beats-1,8));
      m(portno).ar.size<=size; m(portno).ar.burst<=burst; m(portno).ar.valid<='1';
      loop edge; exit when s(portno).ar.ready='1'; end loop;
      fall; m(portno).ar.valid<='0';
    end;
    procedure aw(portno,axi_id,beats : natural; a : system_paddr) is
    begin
      m(portno).aw.addr<=a; m(portno).aw.id<=id(axi_id); m(portno).aw.len<=std_logic_vector(to_unsigned(beats-1,8));
      m(portno).aw.size<="011"; m(portno).aw.burst<="01"; m(portno).aw.valid<='1';
      loop edge; exit when s(portno).aw.ready='1'; end loop;
      fall; m(portno).aw.valid<='0';
    end;
    procedure err_r(portno,axi_id,beats : natural) is
      variable accepted : natural := rhand;
    begin
      for i in 1 to beats loop
        loop edge; exit when s(portno).r.valid='1'; end loop;
        for stall in 0 to i mod 3 loop
          assert s(portno).r.valid='1' and s(portno).r.id=id(axi_id) and s(portno).r.resp="11" and
                 s(portno).r.data=(s(portno).r.data'range=>'0') and s(portno).r.last=last(i,beats)
            report "stalled DECERR R unstable or incorrect beat " & integer'image(i) severity failure;
          for j in m'range loop
            if j/=portno then assert s(j).r.valid/='1' report "error R leaked across ports" severity failure; end if;
          end loop;
          edge;
        end loop;
        fall; m(portno).r.ready<='1'; edge;
        assert s(portno).r.valid='1' and s(portno).r.id=id(axi_id) and s(portno).r.resp="11" and
               s(portno).r.last=last(i,beats) and s(portno).r.data=(s(portno).r.data'range=>'0')
          report "incorrect DECERR R handshake" severity failure;
        fall; m(portno).r.ready<='0';
      end loop;
      assert rhand=accepted+beats severity failure;
    end;
    procedure bad_read(portno,axi_id,beats : natural; a : system_paddr; size : std_logic_vector(2 downto 0) := "011";
                       burst : std_logic_vector(1 downto 0) := "01") is
      variable before : natural := nf;
    begin
      block_packets<=true; force_full<=true;
      ar(portno,axi_id,beats,a,size,burst); err_r(portno,axi_id,beats);
      for i in 1 to 3 loop edge; assert s(portno).r.valid/='1' severity failure; end loop;
      fall; assert nf=before severity failure; block_packets<=false; force_full<=false;
    end;
    procedure bad_write(portno,axi_id,beats : natural; a : system_paddr) is
      variable wb : natural := whand;
      variable bb : natural := bhand;
      variable before : natural := nf;
    begin
      block_packets<=true; force_full<=true;
      aw(portno,axi_id,beats,a);
      for i in 1 to beats loop
        -- WLAST with WVALID low is a bubble, never the end of a write.
        m(portno).w.last<='1';
        edge; assert s(portno).b.valid/='1' severity failure; fall;
        m(portno).w.valid<='1'; m(portno).w.last<=last(i,beats);
        m(portno).w.strb<=(others=>'1'); m(portno).w.data<=std_logic_vector(to_unsigned(i,AXIDW));
        loop edge; assert s(portno).b.valid/='1' report "early B response" severity failure;
          exit when s(portno).w.ready='1'; end loop;
        fall; m(portno).w.valid<='0';
      end loop;
      loop edge; exit when s(portno).b.valid='1'; end loop;
      for i in 1 to 6 loop
        assert s(portno).b.valid='1' and s(portno).b.id=id(axi_id) and s(portno).b.resp="11"
          report "stalled DECERR B unstable or incorrect" severity failure;
        for j in m'range loop
          if j/=portno then assert s(j).b.valid/='1' report "error B leaked across ports" severity failure; end if;
        end loop;
        edge;
      end loop;
      fall; m(portno).b.ready<='1'; edge;
      assert s(portno).b.valid='1' and s(portno).b.id=id(axi_id) and s(portno).b.resp="11" severity failure;
      fall; m(portno).b.ready<='0';
      for i in 1 to 3 loop edge; assert s(portno).b.valid/='1' severity failure; end loop;
      fall; assert whand=wb+beats and bhand=bb+1 and nf=before severity failure;
      block_packets<=false; force_full<=false;
    end;
    procedure good_write(axi_id : natural; a : system_paddr; home : natural) is
      variable first : natural := nf;
      variable msg : noc_msg_type := REQ_GETM_W;
      constant data : std_logic_vector(63 downto 0) := x"70c2d38e4f1569ba";
    begin
      if TP=1 then msg:=DMA_FROM_DEV; end if;
      aw(MEM,axi_id,1,a);
      m(MEM).w.valid<='1'; m(MEM).w.last<='1'; m(MEM).w.strb<=(others=>'1'); m(MEM).w.data<=data;
      loop edge; exit when s(MEM).w.ready='1'; end loop;
      fall; m(MEM).w.valid<='0';
      loop edge; exit when s(MEM).b.valid='1'; end loop;
      for i in 1 to 4 loop
        assert s(MEM).b.valid='1' and s(MEM).b.id=id(axi_id) and s(MEM).b.resp="00" severity failure;
        edge;
      end loop;
      fall; m(MEM).b.ready<='1'; edge; assert s(MEM).b.valid='1' severity failure;
      fall; m(MEM).b.ready<='0';
      assert nf=first+3+TP and
             get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=msg and
             get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=HOMES(home).x and
             get_destination_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=HOMES(home).y
        report "incorrect successful write route" severity failure;
      assert flits(first+1)=PREAMBLE_BODY & std_logic_vector(resize(unsigned(a),DMA_NOC_WIDTH)) and
             flits(nf-1)=PREAMBLE_TAIL & data report "wrong write address or stale W payload" severity failure;
      if TP=1 then assert flits(first+2)=PREAMBLE_BODY & std_logic_vector(to_unsigned(1,DMA_NOC_WIDTH)) severity failure; end if;
    end;
    procedure legal_request(axi_id : natural; a : system_paddr; home : natural; variable tid : out dma_tran_id_type) is
      variable first : natural := nf;
      variable expected_msg : noc_msg_type := REQ_GETS_W;
    begin
      if TP=1 then expected_msg:=DMA_TO_DEV; end if;
      ar(MEM,axi_id,1,a);
      while nf<first+3 loop edge; fall; end loop;
      assert nf=first+3 and get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=PREAMBLE_HEADER and
             get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=expected_msg and
             get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=HOMES(home).x and
             get_destination_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & flits(first))=HOMES(home).y
        report "incorrect NoC home or message for " & to_hstring(a) severity failure;
      assert flits(first+1)=PREAMBLE_BODY & std_logic_vector(resize(unsigned(a),DMA_NOC_WIDTH)) and
             flits(first+2)=PREAMBLE_TAIL & std_logic_vector(to_unsigned(1,DMA_NOC_WIDTH))
        report "incorrect address or length flit" severity failure;
      tid:=get_dma_tran_id(flits(first));
    end;
    procedure legal_reply(axi_id : natural; tid : dma_tran_id_type; data : std_logic_vector(63 downto 0)) is
      variable f : dma_noc_flit_type;
    begin
      f:=create_header(DMA_NOC_FLIT_SIZE,x"0",x"0",x"0",x"0",RSP_DATA_DMA,(others=>'0'));
      rx<=set_dma_tran_id(f,tid); empty<='0';
      loop edge; exit when qrecv='1'; end loop;
      fall; rx<=PREAMBLE_TAIL & data;
      loop edge; exit when s(MEM).r.valid='1'; end loop;
      for i in 1 to 3 loop
        assert s(MEM).r.id=id(axi_id) and s(MEM).r.resp="00" and s(MEM).r.last='1' and s(MEM).r.data=data
          report "incorrect valid read completion" severity failure;
        assert qrecv/='1' severity failure;
        edge;
      end loop;
      fall; m(MEM).r.ready<='1'; edge;
      assert s(MEM).r.valid='1' and qrecv='1' and s(MEM).r.last='1' and s(MEM).r.data=data severity failure;
      fall; m(MEM).r.ready<='0'; empty<='1';
    end;
    variable tid : dma_tran_id_type;
  begin
    empty<='1';
    wait for 120 ns; fall; rst<='1'; fall;
    phase<=1; legal_request(541,LOW,0,tid); legal_reply(541,tid,x"84af113356ce9900");
    phase<=2; bad_read(MEM,773,1,HOLE);
    phase<=3; bad_write(MEM,938,5,HOLE);
    phase<=4; legal_request(773,HIGH,1,tid); legal_reply(773,tid,x"76d2a9802543fe0c");
    phase<=5; bad_read(MEM,812,256,HOLE);
    phase<=6; bad_read(MEM,1022,4,EDGE);
    phase<=7; bad_read(MEM,249,2,LOW,"011","00"); -- Multi-beat FIXED is rejected.
    phase<=8; bad_write(MEM,938,1,EDGE);
    if TP=0 then
      phase<=9; bad_read(0,811,3,HIGH); -- misc remote port may carry only 32-bit addresses
      bad_write(2,911,2,HIGH);
    else
      phase<=10; legal_request(301,LOW,0,tid);
      -- Hold a legitimate remote response back while a different ID fails locally.
      bad_read(MEM,913,3,HOLE); legal_reply(301,tid,x"84af113356ce9900");
    end if;
    phase<=11; legal_request(938,HIGH,1,tid); legal_reply(938,tid,x"76d2a9802543fe0c");
    phase<=12; good_write(938,HIGH,1);
    assert nf=12+4*TP severity failure;
    report "PASS PA48 route FSM TP=" & integer'image(TP) & " AR=" & integer'image(arhand) &
      " R=" & integer'image(rhand) & " AW=" & integer'image(awhand) & " W=" & integer'image(whand) &
      " B=" & integer'image(bhand) & " accepted NoC flits=" & integer'image(nf);
    finish;
  end process;
  watchdog: process begin wait for 60 us; assert false report "timeout phase " & integer'image(phase) &
    " NoC flits=" & integer'image(nf) & " AR=" & integer'image(arhand) & " R=" & integer'image(rhand) &
    " AW=" & integer'image(awhand) & " W=" & integer'image(whand) & " B=" & integer'image(bhand) severity failure; end process;
end;
