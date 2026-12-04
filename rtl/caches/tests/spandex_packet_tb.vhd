-- SPDX-License-Identifier: Apache-2.0
-- Exercise the production LLC packet wrappers through the actual generated
-- Spandex component port. Backpressure and response opcodes are independently controlled.
library ieee;
use ieee.std_logic_1164.all;
package spandex_packet_probe is
  signal accept_req, offer_rsp, rsp_ready, req_valid : std_logic := '0';
  signal req_opcode : std_logic_vector(4 downto 0);
  signal req_id, rsp_id : std_logic_vector(7 downto 0);
  signal req_line_addr : std_logic_vector(27 downto 0);
  signal req_offset, req_words, rsp_offset : std_logic_vector(1 downto 0);
  signal req_data : std_logic_vector(127 downto 0);
  signal req_hprot : std_logic_vector(1 downto 0);
  signal rsp_opcode : std_logic_vector(3 downto 0);
  signal requests : natural := 0;
  constant response_line : std_logic_vector(127 downto 0) := x"112233445566778899aabbccddeeff00";
end;

library ieee;
use ieee.std_logic_1164.all;
use work.spandex_packet_probe.all;
architecture packet_sink of llc_spandex is
begin
  assert llc_dma_req_in_data_req_id'length=8 and llc_dma_rsp_out_data_req_id'length=8
    report "Spandex HLS requester ID pins must preserve all 8 bits" severity failure;
  assert llc_dma_req_in_data_word_offset'length=2 and llc_dma_req_in_data_valid_words'length=2 and
    llc_dma_rsp_out_data_word_offset'length=2 report "lost DMA subword offset" severity failure;
  llc_dma_req_in_ready<=accept_req;
  req_valid<=llc_dma_req_in_valid; req_opcode<=llc_dma_req_in_data_coh_msg;
  req_line_addr<=llc_dma_req_in_data_addr; req_id<=llc_dma_req_in_data_req_id;
  req_offset<=llc_dma_req_in_data_word_offset; req_words<=llc_dma_req_in_data_valid_words;
  req_data<=llc_dma_req_in_data_line; req_hprot<=llc_dma_req_in_data_hprot;
  process(clk) begin
    if rising_edge(clk) then
      if rst='0' then requests<=0;
      elsif llc_dma_req_in_valid='1' and accept_req='1' then
        assert llc_dma_req_in_data_word_mask="00" report "undefined unused Spandex DMA word mask" severity failure;
        requests<=requests+1;
      end if;
    end if;
  end process;
  llc_dma_rsp_out_valid<=offer_rsp; rsp_ready<=llc_dma_rsp_out_ready;
  llc_dma_rsp_out_data_coh_msg<=rsp_opcode; llc_dma_rsp_out_data_req_id<=rsp_id;
  llc_dma_rsp_out_data_word_offset<=rsp_offset; llc_dma_rsp_out_data_invack_cnt<="0001";
  llc_dma_rsp_out_data_line<=response_line; llc_dma_rsp_out_data_dest_id<=(others=>'0');
  llc_dma_rsp_out_data_addr<=(others=>'0'); llc_dma_rsp_out_data_word_mask<=(others=>'1');
  llc_req_in_ready<='0'; llc_rsp_in_ready<='0'; llc_mem_rsp_ready<='0'; llc_rst_tb_ready<='0';
  llc_rsp_out_valid<='0'; llc_fwd_out_valid<='0'; llc_mem_req_valid<='0'; llc_stats_valid<='0';
  llc_stats_data<='0'; llc_rst_tb_done_valid<='0'; llc_rst_tb_done_data<='0';
  llc_rsp_out_data_coh_msg<=(others=>'0'); llc_rsp_out_data_addr<=(others=>'0'); llc_rsp_out_data_line<=(others=>'0');
  llc_rsp_out_data_word_mask<=(others=>'0'); llc_rsp_out_data_req_id<=(others=>'0'); llc_rsp_out_data_dest_id<=(others=>'0');
  llc_rsp_out_data_invack_cnt<=(others=>'0'); llc_rsp_out_data_word_offset<=(others=>'0');
  llc_fwd_out_data_coh_msg<=(others=>'0'); llc_fwd_out_data_addr<=(others=>'0'); llc_fwd_out_data_line<=(others=>'0');
  llc_fwd_out_data_req_id<=(others=>'0'); llc_fwd_out_data_dest_id<=(others=>'0'); llc_fwd_out_data_word_mask<=(others=>'0');
  llc_mem_req_data_hwrite<='0'; llc_mem_req_data_hsize<=(others=>'0'); llc_mem_req_data_hprot<=(others=>'0');
  llc_mem_req_data_addr<=(others=>'0'); llc_mem_req_data_line<=(others=>'0');
end;

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.esp_global.all;
use work.nocpackage.all;
use work.spandex_packet_probe.all;
use std.env.all;
entity spandex_packet_driver is
  generic (ahb : natural);
  port (clk : in std_logic; rst : out std_logic; req : out dma_noc_flit_type; empty : out std_logic;
        pop : in std_logic; rsp : in dma_noc_flit_type; push : in std_logic; full : out std_logic);
end;
architecture test of spandex_packet_driver is
  constant z : local_yx := (others=>'0');
  constant o : local_yx := std_logic_vector(to_unsigned(1,YX_WIDTH));
begin
  assert USE_SPANDEX=1 and CFG_CACHE_RTL=0 and CFG_CACHE_DMA_FENCE=1 and GLOB_PHYS_ADDR_BITS=32 severity failure;
  process
    procedure tick is begin wait until falling_edge(clk); end;
    function header(x,y,dx : local_yx; operation : noc_msg_type; pre : noc_preamble_type;
                    flags : reserved_field_type := (others=>'0')) return dma_noc_flit_type is
      variable f : dma_noc_flit_type;
    begin
      f:=create_header(DMA_NOC_FLIT_SIZE,y,x,z,dx,operation,flags);
      f(f'high downto f'high-1):=pre;
      return f;
    end;
    procedure send(f : dma_noc_flit_type) is
    begin
      req<=f; empty<='0';
      loop wait until rising_edge(clk); exit when pop='1'; end loop;
      tick; empty<='1';
    end;
    procedure reject_marker(f : dma_noc_flit_type) is
      variable before : natural := requests;
    begin
      accept_req<='1'; send(f); tick;
      assert requests=before report "malformed/misrouted marker reached the HLS LLC" severity failure;
    end;
    procedure marker(origin : local_yx; id : std_logic_vector(7 downto 0)) is
      variable expected_count : natural := requests+1;
    begin
      req<=header(origin,z,z,DMA_FENCE_REQ,PREAMBLE_1FLIT); empty<='0'; accept_req<='0';
      for stall in 1 to 5 loop
        tick;
        assert req_valid='1' and req_opcode="00000" and req_id=id and pop='0' and requests=expected_count-1
          report "unstable fence request under HLS backpressure or truncated requester ID" severity failure;
      end loop;
      accept_req<='1'; wait until rising_edge(clk); assert pop='1' severity failure;
      tick; empty<='1'; tick;
      assert requests=expected_count severity failure;
    end;
    procedure core_response(op : natural; id : std_logic_vector(7 downto 0); dest_x : local_yx;
                            offset : std_logic_vector(1 downto 0); payload : std_logic_vector(63 downto 0)) is
      variable f : dma_noc_flit_type;
      variable msg : noc_msg_type;
    begin
      offer_rsp<='1'; rsp_id<=id; rsp_opcode<=std_logic_vector(to_unsigned(op,4)); rsp_offset<=offset; full<='1';
      -- A data response may enter the wrapper's registered header buffer;
      -- terminal responses instead stay on the HLS port while NoC is full.
      wait until rising_edge(clk);
      assert push='0' severity failure;
      if op/=13 then assert rsp_ready='1' severity failure; end if;
      tick;
      if op/=13 then offer_rsp<='0'; end if;
      for stall in 1 to 5 loop
        tick; assert push='0' severity failure;
        if op=13 then assert rsp_ready='0' report "terminal core response taken while NoC full" severity failure; end if;
      end loop;
      full<='0'; wait until rising_edge(clk);
      assert push='1' report "missing output header" severity failure;
      f:=rsp;
      assert get_origin_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=z and
        get_origin_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=z and
        get_destination_x(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=dest_x and
        get_destination_y(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=z and
        get_reserved_field(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f)=x"00" report "wrong DMA packet routing/status" severity failure;
      msg:=get_msg_type(DMA_NOC_FLIT_SIZE,dma_noc_flit_pad & f);
      if op=13 then
        assert rsp_ready='1' and f(f'high downto f'high-1)=PREAMBLE_1FLIT and msg=DMA_FENCE_ACK
          report "Spandex opcode 13 did not produce one terminal acknowledgment" severity failure;
        tick; offer_rsp<='0';
      else
        assert f(f'high downto f'high-1)=PREAMBLE_HEADER and unsigned(msg)=op
          report "ordinary Spandex response became a terminal ACK" severity failure;
        tick; wait until rising_edge(clk);
        assert push='1' and rsp(rsp'high downto rsp'high-1)=PREAMBLE_TAIL and rsp(63 downto 0)=payload
          report "data/error packet lost its separate payload" severity failure;
        tick;
      end if;
      for idle in 1 to 3 loop tick; assert push='0' report "duplicate packet" severity failure; end loop;
    end;
    variable f : dma_noc_flit_type;
    variable before : natural;
  begin
    rst<='0'; req<=(others=>'0'); empty<='1'; full<='0'; offer_rsp<='0'; accept_req<='1';
    for i in 1 to 10 loop tick; end loop; rst<='1'; tick;
    reject_marker(header((others=>'1'),z,z,DMA_FENCE_REQ,PREAMBLE_1FLIT));
    reject_marker(header(z,o,z,DMA_FENCE_REQ,PREAMBLE_1FLIT));
    reject_marker(header(o,z,o,DMA_FENCE_REQ,PREAMBLE_1FLIT));
    reject_marker(header(o,z,z,DMA_FENCE_REQ,PREAMBLE_1FLIT,x"01"));
    -- IDs 05 and C5 alias if the actual component pins lose their top two bits.
    marker(z,x"05"); core_response(13,x"05",z,"00",x"0000000000000000");
    marker(o,x"c5"); core_response(13,x"c5",o,"00",x"0000000000000000");
    -- Unknown HLS requester IDs can map to coordinates 0,0 by default.
    rsp_id<=x"45"; rsp_opcode<="1101"; offer_rsp<='1';
    wait until rising_edge(clk);
    assert rsp_ready='1' and push='0' report "unknown HLS requester misrouted a terminal acknowledgment" severity failure;
    tick; offer_rsp<='0'; tick;
    -- Exercise the highest 32-bit lane of a line and an address above signed 2 GiB.
    before:=requests;
    send(header(o,z,z,REQ_DMA_WRITE,PREAMBLE_HEADER));
    f:=PREAMBLE_BODY & x"00000000a234567c"; send(f);
    req<=PREAMBLE_TAIL & x"00000000d9e83a16"; empty<='0';
    wait until rising_edge(clk);
    assert pop='1' and req_valid='1' and req_opcode=REQ_DMA_WRITE and req_id=x"c5" and
      req_line_addr=x"a234567" and req_offset="11" and req_words="00" and req_data(127 downto 96)=x"d9e83a16" and req_hprot(0)='1'
      report "wrong external physical address, DMA lane, payload, count or ID at the HLS pins" severity failure;
    tick; empty<='1'; tick; assert requests=before+1 severity failure;
    -- A complete 128-bit line uses both valid_words bits. The four narrow
    -- beats and two wide beats must produce the same physical HLS line.
    for variant in 0 to 1 loop
      before:=requests;
      if variant=0 then send(header(o,z,z,REQ_DMA_WRITE,PREAMBLE_HEADER));
      else send(header(z,z,z,REQ_DMA_WRITE,PREAMBLE_HEADER)); end if;
      send(PREAMBLE_BODY & x"00000000b2345680");
      if variant=0 then
        send(PREAMBLE_BODY & x"00000000ddeeff00");
        send(PREAMBLE_BODY & x"0000000099aabbcc");
        send(PREAMBLE_BODY & x"0000000055667788");
        req<=PREAMBLE_TAIL & x"0000000011223344";
      else
        send(PREAMBLE_BODY & x"99aabbccddeeff00");
        req<=PREAMBLE_TAIL & x"1122334455667788";
      end if;
      empty<='0'; wait until rising_edge(clk);
      assert pop='1' and req_valid='1' and req_opcode=REQ_DMA_WRITE and
        ((variant=0 and req_id=x"c5") or (variant=1 and req_id=x"05")) and
        req_line_addr=x"b234568" and req_offset="00" and req_words="11" and req_data=response_line
        report "narrow/wide HLS line packing, full requester ID or valid_words MSB lost" severity failure;
      tick; empty<='1'; tick; assert requests=before+1 severity failure;
    end loop;
    -- Full-width normal and error response nibbles, including low-two-bit ACK aliases.
    core_response(1,x"05",z,"00",x"99aabbccddeeff00");
    core_response(3,x"05",z,"00",x"99aabbccddeeff00"); -- Spandex NACK
    core_response(5,x"c5",o,"11",x"0000000011223344");
    core_response(9,x"c5",o,"11",x"0000000011223344");
    report "PASS PA32 Spandex LLC packet AHB=" & integer'image(ahb) &
      " HLS fence 0/13, 8-bit IDs 05/C5, backpressure, rejected malformed routes, opcode 1/3/5/9 data and 32-bit DMA lane" severity note;
    finish;
  end process;
end;
