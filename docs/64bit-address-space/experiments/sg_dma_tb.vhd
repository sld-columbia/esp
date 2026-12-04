-- FPGA scatter-gather regression over APB. The socket tests drive NoC responses
-- directly. MEMORY_PROXY connects the real memory proxy to sparse AXI backing.
library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.amba.all;
use work.gencomp.all;
use work.nocpackage.all;
use work.esp_acc_regmap.all;

entity sg_dma_tb is
  generic (MODE : natural := 0; MEMORY_PROXY : boolean := false;
           FENCE_ENABLE : integer := CFG_CACHE_DMA_FENCE; CHECK_WRITE_DRAIN : natural range 0 to 5 := 0;
           HIGH_PT : std_logic_vector(63 downto 0) := x"0000800080010000";
           HIGH_CHUNK : std_logic_vector(63 downto 0) := x"0000800080020000";
           LOW_PT : std_logic_vector(63 downto 0) := x"0000000080010000";
           LOW_CHUNK : std_logic_vector(63 downto 0) := x"0000000080020000");
end;

architecture test of sg_dma_tb is
  function memories return tile_mem_info_vector is
    variable info : tile_mem_info_vector(0 to CFG_NMEM_TILE + CFG_NSLM_TILE + CFG_NSLMDDR_TILE) :=
      (others => tile_mem_info_none);
  begin
    for i in 0 to CFG_NMEM_TILE - 1 loop
      info(i).x := std_logic_vector(to_unsigned(i, YX_WIDTH));
      info(i).y := std_logic_vector(to_unsigned(i + 1, YX_WIDTH));
    end loop;
    return info;
  end;

  component sg_proxy_memory
    port(clk, rst : in std_logic; request_push : in std_logic; request_data : in std_logic_vector(65 downto 0);
         request_full : out std_logic; response_pop : in std_logic; response_data : out std_logic_vector(65 downto 0);
         response_empty, seed_done : out std_logic; check_backing : in std_logic;
         drain_probe, release_w, release_b, fail_b : in std_logic; write_accepted, b_accepted : out std_logic);
  end component;
  signal drain_probe, release_w, release_b, fail_b, write_accepted, b_accepted : std_logic := '0';
  signal native_in : dma_noc_flit_type;
  signal native_empty, native_full, seed_done, check_backing : std_logic := '0';
  signal clk, rst, finished : std_logic := '0';
  signal apbi : apb_slv_in_type := apb_slv_in_none;
  signal apbo : apb_slv_out_type;
  signal bank : bank_type(0 to MAXREGNUM - 1);
  signal rd, grant_rd, wr, grant_wr, valid_rd, conf, done, irq : std_ulogic := '0';
  signal source_select, dest_count : std_logic_vector(5 downto 0) := (others=>'0');
  signal index_words, length_words : std_logic_vector(31 downto 0) := (others => '0');
  signal outgoing, incoming : dma_noc_flit_type := (others => '0');
  signal pop, push, empty, full : std_ulogic := '0';
  signal noc_pop, noc_push, llc_pop, llc_push, l2_read, l2_write : std_ulogic;
  signal noc_out, llc_out : dma_noc_flit_type;
  signal l2_addr, l2_length : std_logic_vector(GLOB_PHYS_ADDR_BITS-1 downto 0);
  signal l2_ready, flush, flush_done : std_ulogic := '1';
  signal accept_read : std_ulogic := '1';
  signal returned_data : std_logic_vector(DMA_NOC_WIDTH-1 downto 0);
  constant WRITE_DATA : std_logic_vector(63 downto 0) := x"9a3b17385a01deed";
  signal sent, irqs : integer := 0;
  signal flush_requests : natural := 0;
begin
  clk <= not clk after 5 ns when finished = '0' else '0';
  pop <= llc_pop when MODE = 1 or MODE = 2 else noc_pop;
  push <= llc_push when MODE = 1 or MODE = 2 else noc_push;
  outgoing <= llc_out when MODE = 1 or MODE = 2 else noc_out;
  l2_ready <= not full;
  unit_responder: if not MEMORY_PROXY generate
    native_in <= incoming; native_empty <= empty; native_full <= full;
  end generate;
  joint_responder: if MEMORY_PROXY generate
    drain_probe <= '1' when CHECK_WRITE_DRAIN /= 0 else '0';
    mem: sg_proxy_memory port map(clk => clk, rst => rst, request_push => noc_push, request_data => noc_out,
      request_full => native_full, response_pop => noc_pop, response_data => native_in, response_empty => native_empty,
      seed_done => seed_done, check_backing => check_backing, drain_probe => drain_probe,
      release_w => release_w, release_b => release_b, fail_b => fail_b, write_accepted => write_accepted, b_accepted => b_accepted);
  end generate;
  dut: entity work.esp_acc_dma
    generic map(tech => inferred, native_dma_fence => FENCE_ENABLE, tlb_entries => 4, mem_num => CFG_NMEM_TILE, mem_info => memories,
                io_y => (others => '0'), io_x => (others => '0'))
    port map(rst => rst, clk => clk, local_y => (others => '0'), local_x => (others => '0'),
             paddr => 0, pmask => 0, pirq => 1, apbi => apbi, apbo => apbo,
             bank => bank, bankdef => (others => (others => '0')), acc_rst => open,
             conf_done => conf, rd_request => rd, rd_index => index_words, rd_length => length_words,
             rd_size => "011", rd_source => source_select, rd_grant => grant_rd,
             bufdin_ready => accept_read, bufdin_data => returned_data, bufdin_valid => valid_rd,
             wr_request => wr, wr_index => index_words, wr_length => length_words,
             wr_size => "011", wr_ndests => dest_count, wr_grant => grant_wr,
             bufdout_ready => open, bufdout_data => WRITE_DATA, bufdout_valid => '1',
             acc_done => done, flush => flush, acc_flush_done => flush_done, mon_dvfs => open,
             acc_activity => open, coherent_dma_read => l2_read, coherent_dma_write => l2_write,
             coherent_dma_length => l2_length, coherent_dma_address => l2_addr, coherent_dma_ready => l2_ready,
             llc_coherent_dma_rcv_rdreq => llc_pop, llc_coherent_dma_rcv_data_out => incoming,
             llc_coherent_dma_rcv_empty => empty, llc_coherent_dma_snd_wrreq => llc_push,
             llc_coherent_dma_snd_data_in => llc_out, llc_coherent_dma_snd_full => full,
             dma_rcv_rdreq => noc_pop, dma_rcv_data_out => native_in, dma_rcv_empty => native_empty,
             dma_snd_wrreq => noc_push, dma_snd_data_in => noc_out, dma_snd_full => native_full,
             interrupt_wrreq => irq, interrupt_data_in => open, interrupt_full => '0');

  monitor: process(clk)
  begin
    if rising_edge(clk) then
      if push = '1' and full = '0' then sent <= sent+1; end if;
      if irq = '1' then irqs <= irqs+1; end if;
      if flush='1' then flush_requests <= flush_requests+1; end if;
    end if;
  end process;

  stimulus: process
    subtype word is std_logic_vector(31 downto 0);
    subtype addr is std_logic_vector(63 downto 0);
    variable expected_homes : std_logic_vector(0 to CFG_NMEM_TILE-1) := (others=>'0');
    procedure tick is begin wait until falling_edge(clk); end;
    procedure hold_private_flush(previous_flushes, previous_irqs : natural; reason : string) is
    begin
      for i in 1 to 32 loop
        exit when flush_requests /= previous_flushes;
        tick;
      end loop;
      assert flush_requests = previous_flushes+1 report reason & ": missing or duplicate private flush" severity failure;
      -- Hold longer than the allowed post-acknowledgment response window.
      for i in 1 to 31 loop
        tick;
        assert bank(STATUS_REG)=x"00000001" and irqs=previous_irqs
          report reason & ": FULL retired before the private cache flush" severity failure;
        assert flush_requests=previous_flushes+1 report reason & ": duplicate private flush" severity failure;
      end loop;
    end;
    procedure write_reg(i:natural; value:word) is
    begin
      apbi.paddr <= std_logic_vector(to_unsigned(4*i,32)); apbi.pwdata <= value;
      apbi.psel(0) <= '1'; apbi.pwrite <= '1'; apbi.penable <= '0'; tick;
      apbi.penable <= '1'; tick;
      apbi <= apb_slv_in_none; tick;
    end;
    procedure read_reg(i:natural; value:word) is
    begin
      apbi.paddr <= std_logic_vector(to_unsigned(4*i,32)); apbi.psel(0) <= '1';
      tick; apbi.penable <= '1'; tick;
      assert apbo.prdata = value report "APB readback mismatch" severity failure;
      apbi <= apb_slv_in_none; tick;
    end;
    procedure set_pt(a:addr; count:natural := 1) is
    begin
      if GLOB_PHYS_ADDR_BITS > 32 then write_reg(PT_ADDRESS_EXTENDED_REG,a(63 downto 32)); end if;
      write_reg(PT_ADDRESS_REG,a(31 downto 0));
      write_reg(PT_NCHUNK_REG,std_logic_vector(to_unsigned(count,32))); write_reg(PT_SHIFT_REG,x"0000000c");
    end;
    procedure start is
    begin
      -- Return immediately after the command takes effect, before it can send.
      write_reg(CMD_REG,x"00000001");
    end;
    procedure next_flit(pre:noc_preamble_type; expected:addr; check_data:boolean := true; home:natural := 0; msg:noc_msg_type := DMA_TO_DEV) is
      variable expected_y : natural := home + 1;
    begin
      if msg=REQ_P2P then expected_y:=0; end if;
      loop wait until rising_edge(clk); exit when push='1' and full='0'; end loop;
      assert outgoing(65 downto 64)=pre report "incorrect outgoing preamble" severity failure;
      if pre = PREAMBLE_HEADER or pre = PREAMBLE_1FLIT then
        assert unsigned(get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & outgoing)) = home
          report "incorrect outgoing memory tile X" severity failure;
        assert unsigned(get_destination_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & outgoing)) = expected_y and
            get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & outgoing) = msg
          report "incorrect outgoing Y or message type" severity failure;
      end if;
      if pre=PREAMBLE_1FLIT then
        assert get_reserved_field(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & outgoing)=x"00" and
               unsigned(get_origin_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & outgoing))=0 and
               unsigned(get_origin_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & outgoing))=0
          report "malformed fence flags/origin" severity failure;
      end if;
      if check_data then assert outgoing(63 downto 0)=expected report "incorrect outgoing full payload" severity failure; end if;
      tick;
    end;
    procedure req(a:addr; n:natural := 1; home:natural := 0) is
      variable expected_home : natural := home;
    begin
      if MODE=3 then
        loop wait until rising_edge(clk); exit when l2_read='1' and l2_ready='1'; end loop;
        assert unsigned(l2_addr)=unsigned(a) and unsigned(l2_length)=n severity failure;
        tick; return;
      end if;
      if GLOB_PHYS_ADDR_BITS = 48 and a(47) = '1' then expected_home := CFG_NMEM_TILE - 1; end if;
      if MODE=1 or MODE=2 then next_flit(PREAMBLE_HEADER,LOW_PT,false,expected_home,REQ_DMA_READ);
      else next_flit(PREAMBLE_HEADER,LOW_PT,false,expected_home); end if;
      next_flit(PREAMBLE_BODY,a);
      next_flit(PREAMBLE_TAIL,std_logic_vector(to_unsigned(n,64)));
    end;
    procedure reply(pre:noc_preamble_type; value:addr; delivers_data:boolean := false) is
    begin
      if MODE=3 and pre=PREAMBLE_HEADER then return; end if;
      incoming <= pre & value; empty <= '0';
      if delivers_data then
        accept_read<='0';
        for i in 1 to 2 loop
          wait until rising_edge(clk);
          assert valid_rd='1' and returned_data=value and pop='0'
            report "read data changed or consumed while stalled" severity failure;
          tick;
        end loop;
        accept_read<='1';
      end if;
      loop wait until rising_edge(clk); exit when pop='1'; end loop;
      if delivers_data then
        assert valid_rd='1' and returned_data=value report "accelerator did not accept the expected data" severity failure;
      else
        assert valid_rd='0' report "configuration flit leaked to accelerator" severity failure;
      end if;
      tick; empty <= '1';
    end;
    procedure write_one(a:addr; expected_home:natural := 0) is
      variable home:natural := expected_home;
    begin
      if GLOB_PHYS_ADDR_BITS=48 and a(47)='1' then home:=CFG_NMEM_TILE - 1; end if;
      if MODE=3 then
        loop wait until rising_edge(clk); exit when l2_write='1' and l2_ready='1'; end loop;
        assert unsigned(l2_addr)=unsigned(a) and unsigned(l2_length)=1 severity failure; tick;
      else
        if FENCE_ENABLE /= 0 then expected_homes(home):='1'; end if;
        if MODE=0 then next_flit(PREAMBLE_HEADER,LOW_PT,false,home,DMA_FROM_DEV);
        else next_flit(PREAMBLE_HEADER,LOW_PT,false,home,REQ_DMA_WRITE); end if;
        next_flit(PREAMBLE_BODY,a);
        if MODE=0 then next_flit(PREAMBLE_BODY,x"0000000000000001"); end if;
      end if;
      full<='1';
      for i in 1 to 2 loop
        wait until rising_edge(clk);
        assert push='0' report "wrote a flit into a full FIFO" severity failure; tick;
      end loop;
      full<='0'; next_flit(PREAMBLE_TAIL,WRITE_DATA);
    end;
    procedure ack is
    begin write_reg(CMD_REG,x"00000000"); for i in 1 to 4 loop tick; end loop;
      assert bank(STATUS_REG)=x"00000000" report "command clear did not clear status" severity failure;
    end;
    procedure answer_fences(bad_home : integer := -1) is
      variable hdr : dma_noc_flit_type;
      variable flags : reserved_field_type;
      constant origin : local_yx := (others=>'0');
      variable initial_irqs : natural := irqs;
    begin
      for h in expected_homes'range loop
        if expected_homes(h)='1' then
          next_flit(PREAMBLE_1FLIT, LOW_PT, false, h, DMA_FENCE_REQ);
          -- A wrong-home response cannot be used as evidence of completion.
          hdr := create_header(DMA_NOC_FLIT_SIZE, origin, origin, origin, origin, DMA_FENCE_ACK,x"00");
          incoming <= PREAMBLE_1FLIT & hdr(63 downto 0); empty<='0';
          for j in 1 to 3 loop
            tick; assert pop='0' and push='0' and bank(STATUS_REG)=x"00000001" and irqs=initial_irqs
              report "consumed an unrelated reply or posted an early terminal" severity failure;
          end loop;
          flags := (others=>'0');
          if h=bad_home then flags(0):='1'; end if;
          hdr := create_header(DMA_NOC_FLIT_SIZE, memories(h).y, memories(h).x,origin,origin,DMA_FENCE_ACK,flags);
          reply(PREAMBLE_1FLIT,hdr(63 downto 0));
          expected_homes(h):='0';
        end if;
      end loop;
    end;
    procedure complete_job(bad_home : integer := -1) is
      variable initial_irqs : natural := irqs;
      variable initial_flushes : natural := flush_requests;
    begin
      if MODE=3 then flush_done<='0'; end if;
      full<='1'; done<='1'; tick; done<='0';
      if expected_homes /= (expected_homes'range=>'0') then
        for j in 1 to 6 loop
          tick;
          assert push='0' and bank(STATUS_REG)=x"00000001" and irqs=initial_irqs
            report "marker bypassed request FIFO backpressure" severity failure;
        end loop;
      end if;
      full<='0';
      if MODE=3 then
        hold_private_flush(initial_flushes, initial_irqs, "DONE");
        flush_done<='1';
      end if;
      answer_fences(bad_home);
      for i in 1 to 5 loop tick; end loop;
      if bad_home=-1 then
        assert bank(STATUS_REG)=x"00000002" report "valid job did not complete" severity failure;
        if MODE=3 then
          assert irqs=initial_irqs+1 report "FULL DONE must raise one IRQ" severity failure;
        end if;
      else
        assert bank(STATUS_REG)=x"00000004" report "failed home did not produce terminal ERR" severity failure;
      end if;
      ack;
    end;
    procedure fault(expected_sent:natural) is
      variable irq_before, markers:natural;
    begin
      irq_before:=irqs; markers:=0;
      for h in expected_homes'range loop
        if expected_homes(h)='1' then markers:=markers+1; end if;
      end loop;
      answer_fences;
      for i in 1 to 12 loop tick; end loop;
      assert bank(STATUS_REG)=x"00000004" report "expected ERR without DONE/RUN" severity failure;
      assert sent=expected_sent+markers report "invalid transfer issued a request" severity failure;
      assert irqs=irq_before+1 report "missing or repeated error IRQ" severity failure;
      ack;
    end;
    procedure configure(a,chunk:addr) is
    begin
      set_pt(a); start; req(a); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,chunk);
      wait until rising_edge(clk) and conf='1'; tick;
    end;
    procedure request_read(i,l: word) is
    begin
      index_words<=i; length_words<=l; rd<='1';
      loop wait until rising_edge(clk); exit when grant_rd='1'; end loop;
      tick; rd<='0';
    end;
    procedure peer_write(dynamic : boolean; table_pointer, chunk_address : addr) is
      constant peer_x : local_yx := std_logic_vector(to_unsigned(3,YX_WIDTH));
      constant peer_y : local_yx := std_logic_vector(to_unsigned(2,YX_WIDTH));
      constant origin : local_yx := (others=>'0');
    begin
      if dynamic then write_reg(P2P_REG,x"00000000"); dest_count<="000001";
      else write_reg(P2P_REG,x"00000008"); dest_count<=(others=>'0'); end if;
      configure(table_pointer,chunk_address);
      index_words<=x"00000200"; length_words<=x"00000001"; wr<='1';
      wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
      -- Peer request arrives over the alternate NoC queue in coherence mode 0.
      incoming<=create_header(DMA_NOC_FLIT_SIZE,peer_y,peer_x,origin,origin,REQ_P2P,x"03");
      empty<='0'; wait until rising_edge(clk) and llc_pop='1'; tick;
      incoming<=PREAMBLE_TAIL & x"0000000000000001";
      wait until rising_edge(clk) and llc_pop='1'; tick; empty<='1';
      wait until rising_edge(clk) and llc_push='1';
      assert get_preamble(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & llc_out)=PREAMBLE_HEADER and
             get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & llc_out)=RSP_P2P and
             get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & llc_out)=peer_x and
             get_destination_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & llc_out)=peer_y
             report "incorrect P2P write return path" severity failure;
      tick; wait until rising_edge(clk) and llc_push='1';
      assert llc_out=PREAMBLE_TAIL & WRITE_DATA report "incorrect P2P write payload" severity failure;
      tick; complete_job; dest_count<=(others=>'0');
    end;
    procedure backed_read(table_pointer : addr; expected : addr; write_after : boolean) is
    begin
      set_pt(table_pointer); start;
      wait until rising_edge(clk) and conf='1'; tick;
      request_read(x"00000000", x"00000001");
      wait until rising_edge(clk) and valid_rd='1';
      assert returned_data=expected report "wrong data from joint sparse backing" severity failure; tick;
      if write_after then
        index_words <= (others=>'0'); length_words <= x"00000001"; wr<='1';
        wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
        wait until rising_edge(clk) and push='1' and outgoing(65 downto 64)=PREAMBLE_TAIL; tick;
      end if;
      done<='1'; tick; done<='0';
      wait until rising_edge(clk) and bank(STATUS_REG)(STATUS_BIT_DONE)='1'; tick; ack;
    end;
    variable pt, chunk : addr;
    variable before, irq_before, flush_before : natural;
    variable early_terminal_w, early_terminal_b : boolean := false;
    variable terminal_status : word;
  begin
    assert ARCH_BITS=64 and DMA_NOC_WIDTH=64 severity failure;
    empty<='1'; for i in 1 to 3 loop tick; end loop; rst<='1'; tick;
    if MEMORY_PROXY then
      assert MODE=0 and GLOB_PHYS_ADDR_BITS=48 and CFG_NMEM_TILE=1 severity failure;
      wait until rising_edge(clk) and seed_done='1'; tick;
      if CHECK_WRITE_DRAIN /= 0 then
        set_pt(HIGH_PT); start; wait until rising_edge(clk) and conf='1'; tick;
        if CHECK_WRITE_DRAIN/=2 then
          index_words<=x"00000000"; length_words<=x"00000001"; terminal_status:=x"00000002";
        else
          -- The first word is valid, and the second needs a nonexistent chunk.
          index_words<=x"000001ff"; length_words<=x"00000002"; terminal_status:=x"00000004";
        end if;
        if CHECK_WRITE_DRAIN=3 or CHECK_WRITE_DRAIN=5 then terminal_status:=x"00000004"; fail_b<='1'; end if;
        if CHECK_WRITE_DRAIN=4 then terminal_status:=x"00000000"; end if;
        irq_before:=irqs; wr<='1'; wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
        wait until rising_edge(clk) and push='1' and outgoing(65 downto 64)=PREAMBLE_TAIL; tick;
        if CHECK_WRITE_DRAIN=1 or CHECK_WRITE_DRAIN=3 then done<='1'; tick; done<='0';
        elsif CHECK_WRITE_DRAIN=4 or CHECK_WRITE_DRAIN=5 then write_reg(CMD_REG,x"00000000"); end if;
        for i in 1 to 32 loop
          tick;
          early_terminal_w := early_terminal_w or bank(STATUS_REG)/=x"00000001" or irqs/=irq_before;
        end loop;
        assert write_accepted='0' report "fixture did not stall the AXI write" severity failure;
        release_w<='1'; wait until rising_edge(clk) and write_accepted='1'; tick;
        for i in 1 to 8 loop
          tick;
          early_terminal_b := early_terminal_b or bank(STATUS_REG)/=x"00000001" or irqs/=irq_before;
        end loop;
        assert b_accepted='0' report "fixture did not stall the AXI B handshake" severity failure;
        release_b<='1';
        for i in 1 to 100 loop
          tick;
          if b_accepted='0' then
            assert bank(STATUS_REG)=x"00000001" and irqs=irq_before
              report "retired before the physical B handshake" severity failure;
          end if;
          exit when bank(STATUS_REG)=terminal_status;
          assert bank(STATUS_REG)=x"00000001" report "unexpected intermediate terminal status" severity failure;
        end loop;
        assert b_accepted='1' and bank(STATUS_REG)=terminal_status report "incorrect drained status" severity failure;
        if CHECK_WRITE_DRAIN=5 then
          -- CMD is already zero. The error wins once, then the pending clear retires.
          report "command clear plus failed B observed ERR" severity note;
          for i in 1 to 100 loop
            tick; exit when bank(STATUS_REG)=x"00000000";
            assert bank(STATUS_REG)=terminal_status report "unexpected status following ERR" severity failure;
          end loop;
          for i in 1 to 16 loop
            assert bank(STATUS_REG)=x"00000000" report "did not stay idle after command clear" severity failure; tick;
          end loop;
        else
          for i in 1 to 4 loop tick; end loop;
          assert bank(STATUS_REG)=terminal_status report "terminal status changed without command clear" severity failure;
        end if;
        if CHECK_WRITE_DRAIN=4 then
          assert irqs=irq_before report "command clear raised IRQ" severity failure;
        else
          assert irqs=irq_before+1 report "expected exactly one terminal IRQ" severity failure;
        end if;
        if CHECK_WRITE_DRAIN=5 then
          report "PASS command clear plus failed B returned to idle after ERR, IRQ count " &
            integer'image(irqs-irq_before) severity note;
        end if;
        check_backing<='1'; tick; check_backing<='0';
        assert not early_terminal_w report "terminal status or IRQ preceded AXI write acceptance" severity failure;
        assert not early_terminal_b report "terminal status or IRQ preceded AXI write response" severity failure;
        report "PASS SG DMA PA48 terminal status follows accepted AXI write response" severity note;
        finished<='1'; wait;
      end if;
      backed_read(HIGH_PT, x"d3b68128ae097371", true);
      backed_read(LOW_PT, x"18ad72ce49a07613", false);
      backed_read(HIGH_PT, WRITE_DATA, false);
      check_backing<='1'; tick; check_backing<='0';
      report "PASS SG DMA PA48 joint proxy, mapped native PT and data, read/write" severity note;
      finished <= '1'; wait;
    end if;
    pt:=LOW_PT; chunk:=LOW_CHUNK;
    if GLOB_PHYS_ADDR_BITS=48 then pt:=HIGH_PT; chunk:=HIGH_CHUNK; end if;
    assert MODE=0 or CFG_LLC_ENABLE=1 report "coherence test requires an enabled cache configuration" severity failure;
    write_reg(COHERENCE_REG,std_logic_vector(to_unsigned(MODE,32)));
    full<='1'; set_pt(pt); start;
    if GLOB_PHYS_ADDR_BITS=48 then
      write_reg(PT_ADDRESS_EXTENDED_REG,x"ffffffff"); write_reg(PT_ADDRESS_REG,x"deadbeef");
      read_reg(PT_ADDRESS_EXTENDED_REG,x"00000000"); read_reg(PT_ADDRESS_REG,pt(31 downto 0));
    end if;
    full<='0'; req(pt); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,chunk);
    wait until rising_edge(clk) and conf='1'; tick;
    if GLOB_PHYS_ADDR_BITS=48 then read_reg(PT_ADDRESS_REG,pt(31 downto 0)); end if;
    request_read(x"00000001",x"00000001"); req(std_logic_vector(unsigned(chunk)+8));
    reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"123456789abcdef0",true);
    -- Exercise the write channel independently of the preceding read.
    index_words<=x"00000002"; length_words<=x"00000001"; wr<='1';
    loop wait until rising_edge(clk); exit when grant_wr='1'; end loop; tick; wr<='0';
    write_one(std_logic_vector(unsigned(chunk)+16));
    if FENCE_ENABLE/=0 and MODE/=3 then
      index_words<=x"00000003"; wr<='1';
      wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
      write_one(std_logic_vector(unsigned(chunk)+24));
    end if;
    complete_job;
    if MODE=3 and FENCE_ENABLE/=0 then
      -- First clear a running command, then clear one whose DONE flush is
      -- already in flight. Neither case may release the job before L2 retires.
      for pending_done in 0 to 1 loop
        ack;
        configure(pt,chunk);
        index_words<=x"00000002"; length_words<=x"00000001"; wr<='1';
        wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
        write_one(std_logic_vector(unsigned(chunk)+16));
        irq_before:=irqs; flush_before:=flush_requests;
        flush_done<='0';
        if pending_done=1 then
          done<='1'; tick; done<='0';
          wait until rising_edge(clk) and flush='1'; tick;
        end if;
        write_reg(CMD_REG,x"00000000");
        hold_private_flush(flush_before, irq_before, "command clear");
        flush_done<='1';
        for i in 1 to 10 loop tick; end loop;
        assert bank(STATUS_REG)=x"00000000" and irqs=irq_before
          report "FULL command clear must retire quietly after cache completion" severity failure;
      end loop;
      report "PASS FULL early clear and clear during the DONE flush" severity note;
    end if;
    if GLOB_PHYS_ADDR_BITS=48 and MODE=0 then
      -- Discard uncommitted high on command, and zero-extend a later low-only commit.
      write_reg(PT_ADDRESS_EXTENDED_REG,x"deadbeef"); read_reg(PT_ADDRESS_EXTENDED_REG,x"deadbeef");
      write_reg(CMD_REG,x"00000000"); read_reg(PT_ADDRESS_EXTENDED_REG,x"00000000");
      write_reg(PT_ADDRESS_REG,LOW_PT(31 downto 0)); start; req(LOW_PT);
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,LOW_CHUNK);
      wait until rising_edge(clk) and conf='1'; tick;
      -- First out-of-range chunk index, no aliased TLB read.
      before:=sent; request_read(x"00000200",x"00000001"); fault(before);
      -- Pointer bit 48, alignment, count and map gap.
      before:=sent; set_pt(x"0001000080010000"); start; fault(before);
      set_pt(x"0000000080010001"); start; fault(before);
      set_pt(LOW_PT,0); start; fault(before);
      set_pt(LOW_PT,5); start; fault(before);
      set_pt(x"000000007f000000"); start; fault(before);
      set_pt(LOW_PT); write_reg(PT_SHIFT_REG,x"00000002"); start; fault(before);
      set_pt(LOW_PT); write_reg(PT_SHIFT_REG,x"00000020"); start; fault(before);
      -- A TAIL cannot open a PT reply.
      set_pt(pt); start; req(pt); reply(PREAMBLE_TAIL,chunk); fault(before+3);
      before:=sent;
      -- Bad high descriptor, drain a two-entry packet and recover.
      set_pt(pt,2); start; req(pt,2); reply(PREAMBLE_HEADER,(others=>'0'));
      reply(PREAMBLE_BODY,x"0001000080020000"); reply(PREAMBLE_TAIL,LOW_CHUNK); fault(before+3);
      -- Premature tail, and missing tail at the expected descriptor count.
      before:=sent; set_pt(pt,2); start; req(pt,2); reply(PREAMBLE_HEADER,(others=>'0'));
      reply(PREAMBLE_TAIL,chunk); fault(before+3);
      before:=sent; set_pt(pt); start; req(pt); reply(PREAMBLE_HEADER,(others=>'0'));
      reply(PREAMBLE_BODY,chunk); reply(PREAMBLE_TAIL,chunk); fault(before+3);
      -- Legal recovery after a fault, followed by a physically unmapped segment.
      configure(pt,x"000000007f000000"); before:=sent;
      request_read(x"00000000",x"00000001"); fault(before);
      configure(pt,chunk); before:=sent;
      index_words<=x"40000000"; length_words<=x"00000001"; rd<='1'; tick; rd<='0'; fault(before);
      -- One logical read crosses the page-table translation boundary. The two
      -- entries map distinct low/high pages with identical low address bits.
      set_pt(LOW_PT,2); start; req(LOW_PT,2);
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_BODY,LOW_CHUNK); reply(PREAMBLE_TAIL,HIGH_CHUNK);
      wait until rising_edge(clk) and conf='1'; tick;
      request_read(x"000001ff",x"00000002");
      req(std_logic_vector(unsigned(LOW_CHUNK)+4088)); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"0102030405060708",true);
      req(HIGH_CHUNK); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"1122334455667788",true);
      tick; complete_job;
      configure(pt,chunk); request_read(x"00000000",x"00000001"); req(chunk);
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"deadbeefcafefeed",true);
      tick; complete_job;
      -- P2P requests have a peer and length, with no DRAM address flit or local page.
      write_reg(P2P_REG,x"00000014"); configure(pt,chunk);
      request_read(x"00000200",x"00000001");
      next_flit(PREAMBLE_HEADER,LOW_PT,false,1,REQ_P2P); next_flit(PREAMBLE_TAIL,x"0000000000000001");
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"1020304050607080",true);
      tick; complete_job; write_reg(P2P_REG,x"00000000");
      write_reg(YX_REG,x"00000200"); source_select<="000001"; configure(pt,chunk);
      request_read(x"00000200",x"00000001");
      next_flit(PREAMBLE_HEADER,LOW_PT,false,2,REQ_P2P); next_flit(PREAMBLE_TAIL,x"0000000000000001");
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"285532ac8bd75129",true);
      tick; complete_job; source_select<=(others=>'0');
      peer_write(false,pt,chunk); peer_write(true,pt,chunk); write_reg(P2P_REG,x"00000000");
      report "PASS register and accelerator-directed P2P reads and writes outside local page table" severity note;
    end if;
    if GLOB_PHYS_ADDR_BITS=48 then
      -- A page-table fetch and then a data transfer cross adjacent synthetic
      -- regions at 4 GiB with the second segment routed to the other home.
      if CFG_NMEM_TILE=2 and dram_region_index(x"00000000fffffff8",x"00000000ffffffff") >= 0 then
        set_pt(x"00000000fffffff8",2); start;
        req(x"00000000fffffff8"); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"00000000fffffff8");
        req(x"0000000100000000",1,1); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,LOW_CHUNK);
        wait until rising_edge(clk) and conf='1'; tick;
        request_read(x"00000000",x"00000002");
        req(x"00000000fffffff8"); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"1122334455667788",true);
        req(x"0000000100000000",1,1); reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"aabbccddeeff0000",true);
        tick; complete_job;
        set_pt(x"00000000fffffff8",1); start; req(x"00000000fffffff8");
        reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,x"00000000fffffff8");
        wait until rising_edge(clk) and conf='1'; tick;
        length_words<=x"00000002"; index_words<=(others=>'0'); wr<='1';
        wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
        write_one(x"00000000fffffff8"); write_one(x"0000000100000000",1);
        tick;
        if MODE=3 then
          complete_job;
          report "PASS adjacent 4 GiB PT and data segments at the private L2 interface" severity note;
        else
          complete_job(0);
          report "PASS adjacent 4 GiB PT and data transfers across two memory homes" severity note;
        end if;
      end if;
      if MODE/=0 then
        before:=sent; set_pt(x"000000007f000000"); start; fault(before);
        set_pt(pt); start; req(pt); before:=sent;
        if MODE=3 then
          -- FULL has no response header. A single-flit packet is illegal as a PT entry.
          reply(PREAMBLE_1FLIT,chunk);
        else
          reply(PREAMBLE_TAIL,chunk);
        end if;
        fault(before);
        set_pt(pt,2); start; req(pt,2); before:=sent;
        reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_BODY,x"0001000080020000");
        reply(PREAMBLE_TAIL,chunk); fault(before);
        configure(pt,chunk); before:=sent;
        index_words<=x"40000000"; length_words<=x"00000001"; rd<='1'; tick; rd<='0';
        fault(before);
        report "PASS coherent PT rejection, malformed reply drain and virtual overflow" severity note;
      end if;
      -- The last aligned table slot fits the first region, but the next
      -- descriptor fetch falls into a gap and must fault before issuing.
      pt:=std_logic_vector(resize(unsigned(DRAM_REGIONS(0).last_byte)-7,64));
      set_pt(pt,2); start; req(pt); before:=sent;
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_TAIL,chunk); fault(before);
      pt:=HIGH_PT;
      report "PASS second PT segment in map gap" severity note;
      -- After grant and one completed segment, the next translation misses.
      -- A fault remains observable in every mode, including a stalled L2 flush.
      set_pt(pt,2); start; req(pt,2);
      reply(PREAMBLE_HEADER,(others=>'0')); reply(PREAMBLE_BODY,chunk); reply(PREAMBLE_TAIL,x"000000007f000000");
      wait until rising_edge(clk) and conf='1'; tick;
      request_read(x"000001ff",x"00000002");
      req(std_logic_vector(unsigned(chunk)+4088)); reply(PREAMBLE_HEADER,(others=>'0'));
      flush_done<='0'; before:=sent; irq_before:=irqs; flush_before:=flush_requests;
      reply(PREAMBLE_TAIL,x"1122334455667788",true);
      if MODE=3 then
        hold_private_flush(flush_before, irq_before, "ERR");
      end if;
      flush_done<='1'; fault(before);
      -- Earlier writes can take effect before an out-of-bounds next entry
      -- raises ERR. The socket must never issue the rejected second write.
      configure(pt,chunk);
      index_words<=x"000001ff"; length_words<=x"00000002"; wr<='1';
      wait until rising_edge(clk) and grant_wr='1'; tick; wr<='0';
      write_one(std_logic_vector(unsigned(chunk)+4088)); before:=sent;
      fault(before);
      report "PASS second-segment read and write translation faults after grant" severity note;
    end if;
    report "PASS SG DMA PA" & integer'image(GLOB_PHYS_ADDR_BITS) & " coherence mode " & integer'image(MODE) severity note;
    finished <= '1'; wait;
  end process;
  process begin wait for 30 us; assert finished='1' report "SG DMA test timeout" severity failure; wait; end process;
end;
