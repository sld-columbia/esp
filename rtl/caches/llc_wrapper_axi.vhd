-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0

library ieee;
  use ieee.std_logic_1164.all;
  use ieee.numeric_std.all;
  use ieee.std_logic_misc.all;
  -- pragma translate_off
  use std.textio.all;
  use ieee.std_logic_textio.all;
  -- pragma translate_on
  use work.esp_global.all;
  use work.amba.all;
  use work.stdlib.all;
  use work.sld_devices.all;
  use work.devices.all;
  use work.gencomp.all;
  use work.genacc.all;
  use work.gencaches.all;
  use work.nocpackage.all;
  use work.allcaches.all;
  use work.cachepackage.all;              -- contains llc cache component
  use work.monitor_pkg.all;
  use work.misc.all;

entity llc_wrapper_axi is
  generic (
    tech          : integer                        := virtex7;
    sets          : integer                        := 256;
    ways          : integer                        := 16;
    ahb_if_en     : integer range 0 to 1           := 1;
    nl2           : integer                        := 4;
    nllc          : integer                        := 0;
    noc_xlen      : integer                        := 2;
    noc_ylen      : integer                        := 2;
    hindex        : integer range 0 to NAHBSLV - 1 := 4;
    pindex        : integer range 0 to NAPBSLV - 1 := 5;
    pirq          : integer                        := 4;
    cacheline     : integer;
    little_end    : integer range 0 to 1           := 0;
    l2_cache_en   : integer                        := 0;
    cache_tile_id : cache_attribute_array;
    dma_tile_id   : dma_attribute_array;
    tile_cache_id : attribute_vector(0 to CFG_TILES_NUM - 1);
    tile_dma_id   : attribute_vector(0 to CFG_TILES_NUM - 1);
    eth_dma_id    : integer;
    dma_y         : yx_vec(0 to 2 ** NLLC_MAX_LOG2 - 1);
    dma_x         : yx_vec(0 to 2 ** NLLC_MAX_LOG2 - 1);
    cache_y       : yx_vec(0 to 2 ** NL2_MAX_LOG2 - 1);
    cache_x       : yx_vec(0 to 2 ** NL2_MAX_LOG2 - 1)
  );
  port (
    rst : in    std_ulogic;
    clk : in    std_ulogic;

    local_y : in    local_yx;
    local_x : in    local_yx;
    pconfig : in    apb_config_type;

    ar_id    : out   std_logic_vector(          1 downto 0);
    ar_addr  : out   std_logic_vector(GLOB_PHYS_ADDR_BITS - 1 downto 0);
    ar_len   : out   std_logic_vector(          7 downto 0);
    ar_size  : out   std_logic_vector(          2 downto 0);
    ar_burst : out   std_logic_vector(          1 downto 0);
    ar_lock  : out   std_ulogic;
    ar_prot  : out   std_logic_vector(          2 downto 0);
    ar_valid : out   std_ulogic;
    ar_ready : in    std_ulogic;

    r_id    : in    std_logic_vector(          1 downto 0);
    r_data  : in    std_logic_vector(AXIDW - 1 downto 0);
    r_resp  : in    std_logic_vector(          1 downto 0);
    r_last  : in    std_ulogic;
    r_valid : in    std_ulogic;
    r_ready : out   std_ulogic;

    aw_id    : out   std_logic_vector(          1 downto 0);
    aw_addr  : out   std_logic_vector(GLOB_PHYS_ADDR_BITS - 1 downto 0);
    aw_len   : out   std_logic_vector(          7 downto 0);
    aw_size  : out   std_logic_vector(          2 downto 0);
    aw_burst : out   std_logic_vector(          1 downto 0);
    aw_lock  : out   std_ulogic;
    aw_prot  : out   std_logic_vector(          2 downto 0);
    aw_valid : out   std_ulogic;
    aw_ready : in    std_ulogic;

    w_data  : out   std_logic_vector(AXIDW - 1 downto 0);
    w_strb  : out   std_logic_vector(AW - 1 downto 0);
    w_last  : out   std_ulogic;
    w_valid : out   std_ulogic;
    w_ready : in    std_ulogic;

    b_id    : in    std_logic_vector(          1 downto 0);
    b_resp  : in    std_logic_vector(          1 downto 0);
    b_valid : in    std_ulogic;
    b_ready : out   std_ulogic;

    apbi : in    apb_slv_in_type;
    apbo : out   apb_slv_out_type;

    -- NoC1->tile
    coherence_req_rdreq    : out   std_ulogic;
    coherence_req_data_out : in    coh_noc_flit_type;
    coherence_req_empty    : in    std_ulogic;
    -- tile->NoC2
    coherence_fwd_wrreq   : out   std_ulogic;
    coherence_fwd_data_in : out   coh_noc_flit_type;
    coherence_fwd_full    : in    std_ulogic;
    -- tile->NoC3
    coherence_rsp_snd_wrreq   : out   std_ulogic;
    coherence_rsp_snd_data_in : out   coh_noc_flit_type;
    coherence_rsp_snd_full    : in    std_ulogic;
    -- NoC3->tile
    coherence_rsp_rcv_rdreq    : out   std_ulogic;
    coherence_rsp_rcv_data_out : in    coh_noc_flit_type;
    coherence_rsp_rcv_empty    : in    std_ulogic;
    -- NoC4->tile
    dma_rcv_rdreq    : out   std_ulogic;
    dma_rcv_data_out : in    dma_noc_flit_type;
    dma_rcv_empty    : in    std_ulogic;
    -- tile->NoC6
    dma_snd_wrreq   : out   std_ulogic;
    dma_snd_data_in : out   dma_noc_flit_type;
    dma_snd_full    : in    std_ulogic;
    -- LLC->ext
    ext_req_ready : in    std_ulogic;
    ext_req_valid : out   std_ulogic;
    ext_req_data  : out   std_logic_vector(CFG_MEM_LINK_BITS - 1 downto 0);
    -- ext->LLC
    ext_rsp_ready : out   std_ulogic;
    ext_rsp_valid : in    std_ulogic;
    ext_rsp_data  : in    std_logic_vector(CFG_MEM_LINK_BITS - 1 downto 0);
    -- Monitor
    mon_cache : out   monitor_cache_type
  );
end entity llc_wrapper_axi;

architecture rtl of llc_wrapper_axi is

  -- Helpers

  function fix_endian (
    le : std_logic_vector(ARCH_BITS - 1 downto 0)
  )
    return std_logic_vector is

    variable be : std_logic_vector(ARCH_BITS - 1 downto 0);

  begin

    if (little_end = 0) then
      be := le;
    else

      for i in 0 to (ARCH_BITS / 8) - 1 loop

        be(8 * (i + 1) - 1 downto 8 * i) := le(ARCH_BITS - 8 * i - 1 downto ARCH_BITS - 8 * (i + 1));

      end loop; -- i

    end if;

    return be;

  end function fix_endian;

  -- Interface with LLC cache

  -- NoC to cache
  signal llc_req_in_ready            : std_ulogic;
  signal llc_req_in_valid            : std_ulogic;
  signal llc_req_in_data_coh_msg     : mix_msg_t;
  signal llc_req_in_data_hprot       : hprot_t;
  signal llc_req_in_data_addr        : line_addr_t;
  signal llc_req_in_data_word_offset : word_offset_t;
  signal llc_req_in_data_valid_words : word_offset_t;
  signal llc_req_in_data_line        : line_t;
  signal llc_req_in_data_word_mask   : word_mask_t;
  signal llc_req_in_data_req_id      : cache_id_t;

  constant routable_dma_ids : std_logic_vector(dma_x'range) :=
    dma_route_mask(tile_dma_id, dma_x, dma_y, noc_xlen, noc_ylen);
  signal llc_dma_req_in_ready            : std_ulogic;
  signal llc_dma_req_in_valid            : std_ulogic;
  signal llc_dma_req_in_data_coh_msg     : mix_msg_t;
  signal llc_dma_req_in_data_hprot       : hprot_t;
  signal llc_dma_req_in_data_addr        : line_addr_t;
  signal llc_dma_req_in_data_word_offset : dma_word_offset_t;
  signal llc_dma_req_in_data_valid_words : dma_word_offset_t;
  signal llc_dma_req_in_data_line        : line_t;
  signal llc_dma_req_in_data_req_id      : llc_coh_dev_id_t;

  signal llc_rsp_in_ready          : std_ulogic;
  signal llc_rsp_in_valid          : std_ulogic;
  signal llc_rsp_in_data_coh_msg   : coh_msg_t;
  signal llc_rsp_in_data_addr      : line_addr_t;
  signal llc_rsp_in_data_line      : line_t;
  signal llc_rsp_in_data_word_mask : word_mask_t;
  signal llc_rsp_in_data_req_id    : cache_id_t;

  -- cache to NoC
  signal llc_rsp_out_ready            : std_ulogic;
  signal llc_rsp_out_valid            : std_ulogic;
  signal llc_rsp_out_data_coh_msg     : coh_msg_t;
  signal llc_rsp_out_data_addr        : line_addr_t;
  signal llc_rsp_out_data_line        : line_t;
  signal llc_rsp_out_data_word_mask   : word_mask_t;
  signal llc_rsp_out_data_invack_cnt  : invack_cnt_t;
  signal llc_rsp_out_data_req_id      : cache_id_t;
  signal llc_rsp_out_data_dest_id     : cache_id_t;
  signal llc_rsp_out_data_word_offset : word_offset_t;

  signal llc_dma_rsp_out_ready            : std_ulogic;
  signal llc_dma_rsp_out_valid            : std_ulogic;
  signal llc_dma_rsp_out_data_coh_msg     : coh_msg_t;
  signal llc_dma_rsp_out_data_addr        : line_addr_t;
  signal llc_dma_rsp_out_data_line        : line_t;
  signal llc_dma_rsp_out_data_invack_cnt  : invack_cnt_t;
  signal llc_dma_rsp_out_data_req_id      : llc_coh_dev_id_t;
  signal llc_dma_rsp_out_data_dest_id     : cache_id_t; -- not used
  signal llc_dma_rsp_out_data_word_offset : dma_word_offset_t;
  signal llc_dma_rsp_out_data_word_mask   : word_mask_t;

  signal llc_fwd_out_ready          : std_ulogic;
  signal llc_fwd_out_valid          : std_ulogic;
  signal llc_fwd_out_data_coh_msg   : mix_msg_t;
  signal llc_fwd_out_data_addr      : line_addr_t;
  signal llc_fwd_out_data_req_id    : cache_id_t;
  signal llc_fwd_out_data_dest_id   : cache_id_t;
  signal llc_fwd_out_data_word_mask : word_mask_t;
  signal llc_fwd_out_data_line      : line_t;

  -- AHB to cache
  signal llc_mem_rsp_ready     : std_ulogic;
  signal llc_mem_rsp_valid     : std_ulogic;
  signal llc_mem_rsp_data_line : line_t;

  -- cache to AHB
  signal llc_mem_req_ready       : std_ulogic;
  signal llc_mem_req_valid       : std_ulogic;
  signal llc_mem_req_data_hwrite : std_ulogic;
  signal llc_mem_req_data_hsize  : hsize_t;
  signal llc_mem_req_data_hprot  : hprot_t;
  signal llc_mem_req_data_addr   : line_addr_t;
  signal llc_mem_req_data_line   : line_t;

  -- debug
  -- signal asserts    : llc_asserts_t;
  -- signal bookmark   : llc_bookmark_t;
  -- signal custom_dbg : custom_dbg_t;

  -- statistics
  signal llc_stats_ready : std_ulogic;
  signal llc_stats_valid : std_ulogic;
  signal llc_stats_data  : std_ulogic;

  -- signal led_wrapper_asserts : std_ulogic;

  constant NL2_BITS : integer := log2(nl2);

  subtype sharers_t is std_logic_vector(nl2 - 1 downto 0);

  subtype owner_t is std_logic_vector(get_owner_bits(NL2_BITS) - 1 downto 0);

  -- cache flush and soft reset
  signal llc_flush_resetn_req  : std_ulogic;
  signal llc_flush_resetn      : std_ulogic;
  signal llc_flush_resetn_ack  : std_ulogic;
  signal llc_flush_resetn_done : std_ulogic;

  type llc_cmd_state_t is (idle, do_cmd, pending_cmd, wait_irq_clear);

  signal llc_cmd_state, llc_cmd_next : llc_cmd_state_t;

  -----------------------------------------------------------------------------
  -- APB slave signals
  -----------------------------------------------------------------------------

  -- Register bank
  signal cmd_reg    : std_logic_vector(31 downto 0);
  signal status_reg : std_logic_vector(31 downto 0);
  signal cmd_in     : std_logic_vector(31 downto 0);
  signal cmd_sample : std_ulogic;
  signal readdata   : std_logic_vector(31 downto 0);

  -----------------------------------------------------------------------------
  -- AXI master FSM signals
  -----------------------------------------------------------------------------

  type axim_fsm is (idle, read_request, load_line, send_mem_rsp, write_request, store_line, write_response_wait);

  type axim_reg_type is record
    state    : axim_fsm;
    ar_addr  : addr_t;
    aw_addr  : addr_t;
    ar_prot  : hprot_t;
    aw_prot  : hprot_t;
    line     : line_t;
    word_cnt : integer;
    asserts  : asserts_llc_ahbm_t;
  end record axim_reg_type;

  constant AXIM_REG_DEFAULT : axim_reg_type :=
  (
    state    => idle,
    ar_addr  => (others => '0'),
    aw_addr  => (others => '0'),
    ar_prot  => (others => '0'),
    aw_prot  => (others => '0'),
    line     => (others => '0'),
    word_cnt => 0,
    asserts  => (others => '0')
  );

  signal axim_reg      : axim_reg_type;
  signal axim_reg_next : axim_reg_type;

  -----------------------------------------------------------------------------
  -- EXT FSM
  -----------------------------------------------------------------------------

  type ext_fsm is (idle, load_line, send_mem_rsp, store_line);

  type ext_reg_type is record
    state    : ext_fsm;
    hwrite   : std_ulogic;
    haddr    : addr_t;
    line     : line_t;
    word_cnt : integer;
  end record ext_reg_type;

  constant EXT_REG_DEFAULT : ext_reg_type :=
  (
    state    => idle,
    hwrite   => '0',
    haddr    => (others => '0'),
    line     => (others => '0'),
    word_cnt => 0
  );

  signal ext_reg      : ext_reg_type;
  signal ext_reg_next : ext_reg_type;

  -------------------------------------------------------------------------------
  -- FSM: Forward to NoC
  -------------------------------------------------------------------------------

  type fwd_out_fsm is (send_header, send_addr, send_data);

  type fwd_out_reg_type is record
    state    : fwd_out_fsm;
    addr     : line_addr_t;
    word_cnt : natural range 0 to 31;
    coh_msg  : mix_msg_t;
    line     : line_t;
    asserts  : asserts_fwd_t;
  end record fwd_out_reg_type;

  constant FWD_OUT_REG_DEFAULT : fwd_out_reg_type :=
  (
    state    => send_header,
    addr     => (others => '0'),
    asserts  => (others => '0'),
    line     => (others => '0'),
    coh_msg  => (others => '0'),
    word_cnt => 0
  );

  signal fwd_out_reg      : fwd_out_reg_type;
  signal fwd_out_reg_next : fwd_out_reg_type;

  -------------------------------------------------------------------------------
  -- FSM: Response to NoC
  -------------------------------------------------------------------------------

  type rsp_out_fsm is (send_header, send_header_stall, send_addr, send_data);

  type dma_rsp_out_fsm is (send_header, send_header_dma_stall, send_data_dma);

  type rsp_out_reg_type is record
    state      : rsp_out_fsm;
    coh_msg    : coh_msg_t;
    addr       : line_addr_t;
    woffset    : word_offset_t;
    line       : line_t;
    word_mask  : word_mask_t;
    word_cnt   : natural range 0 to 31;
    invack_cnt : invack_cnt_t;
    dest_x     : local_yx;
    dest_y     : local_yx;
    reserved   : reserved_field_type;
    stall      : std_ulogic;
    asserts    : asserts_rsp_out_t;
  end record rsp_out_reg_type;

  type dma_rsp_out_reg_type is record
    state      : dma_rsp_out_fsm;
    coh_msg    : coh_msg_t;
    dma32      : std_ulogic;
    dma32_cnt  : integer range 0 to dma_words - 1;
    addr       : line_addr_t;
    woffset    : dma_word_offset_t;
    line       : line_t;
    word_cnt   : natural range 0 to 31;
    invack_cnt : invack_cnt_t;
    dest_x     : local_yx;
    dest_y     : local_yx;
    reserved   : reserved_field_type;
    stall      : std_ulogic;
    asserts    : asserts_rsp_out_t;
  end record dma_rsp_out_reg_type;

  constant RSP_OUT_REG_DEFAULT : rsp_out_reg_type :=
  (
    state      => send_header,
    coh_msg    => (others => '0'),
    addr       => (others => '0'),
    woffset    => (others => '0'),
    line       => (others => '0'),
    word_mask  => (others => '0'),
    word_cnt   => 0,
    invack_cnt => (others => '0'),
    dest_x     => (others => '0'),
    dest_y     => (others => '0'),
    reserved   => (others => '0'),
    stall      => '0',
    asserts    => (others => '0')
  );

  constant DMA_RSP_OUT_REG_DEFAULT : dma_rsp_out_reg_type :=
  (
    state      => send_header,
    coh_msg    => (others => '0'),
    dma32      => '0',
    dma32_cnt  => 0,
    addr       => (others => '0'),
    woffset    => (others => '0'),
    line       => (others => '0'),
    word_cnt   => 0,
    invack_cnt => (others => '0'),
    dest_x     => (others => '0'),
    dest_y     => (others => '0'),
    reserved   => (others => '0'),
    stall      => '0',
    asserts    => (others => '0')
  );

  signal rsp_out_reg      : rsp_out_reg_type;
  signal rsp_out_reg_next : rsp_out_reg_type;

  signal dma_rsp_out_reg      : dma_rsp_out_reg_type;
  signal dma_rsp_out_reg_next : dma_rsp_out_reg_type;

  -------------------------------------------------------------------------------
  -- FSM: Request from NoC
  -------------------------------------------------------------------------------

  type req_in_fsm is (rcv_header, rcv_addr, rcv_data);

  type dma_req_in_fsm is (rcv_header, rcv_addr_dma, rcv_length_dma, rcv_data_dma);

  type req_in_reg_type is record
    state     : req_in_fsm;
    coh_msg   : mix_msg_t;
    hprot     : hprot_t;
    addr      : line_addr_t;
    woffset   : word_offset_t;
    line      : line_t;
    word_mask : word_mask_t;
    req_id    : cache_id_t;
    word_cnt  : natural range 0 to 31;
    origin_x  : local_yx;
    origin_y  : local_yx;
    tile_id   : integer;
    asserts   : asserts_req_t;
  end record req_in_reg_type;

  type dma_req_in_reg_type is record
    state     : dma_req_in_fsm;
    coh_msg   : mix_msg_t;
    dma32     : std_ulogic;
    dma32_cnt : integer range 0 to dma_words - 1;
    hprot     : hprot_t;
    addr      : line_addr_t;
    woffset   : dma_word_offset_t;
    line      : line_t;
    req_id    : llc_coh_dev_id_t;
    word_cnt  : natural range 0 to 31;
    origin_x  : local_yx;
    origin_y  : local_yx;
    tile_id   : integer;
    asserts   : asserts_req_t;
  end record dma_req_in_reg_type;

  constant REQ_IN_REG_DEFAULT : req_in_reg_type :=
  (
    state     => rcv_header,
    coh_msg   => (others => '0'),
    hprot     => (others => '0'),
    addr      => (others => '0'),
    woffset   => (others => '0'),
    line      => (others => '0'),
    word_mask => (others => '0'),
    req_id    => (others => '0'),
    word_cnt  => 0,
    origin_x  => (others => '0'),
    origin_y  => (others => '0'),
    tile_id   => 0,
    asserts   => (others => '0')
  );

  constant DMA_REQ_IN_REG_DEFAULT : dma_req_in_reg_type :=
  (
    state     => rcv_header,
    coh_msg   => (others => '0'),
    dma32     => '0',
    dma32_cnt => 0,
    hprot     => (others => '0'),
    addr      => (others => '0'),
    woffset   => (others => '0'),
    line      => (others => '0'),
    req_id    => (others => '0'),
    word_cnt  => 0,
    origin_x  => (others => '0'),
    origin_y  => (others => '0'),
    tile_id   => 0,
    asserts   => (others => '0')
  );

  signal req_in_reg      : req_in_reg_type;
  signal req_in_reg_next : req_in_reg_type;

  signal dma_req_in_reg      : dma_req_in_reg_type;
  signal dma_req_in_reg_next : dma_req_in_reg_type;

  -------------------------------------------------------------------------------
  -- FSM: Response from NoC
  -------------------------------------------------------------------------------

  type rsp_in_fsm is (rcv_header, rcv_addr, snd_invack, rcv_data, drop_response);

  type rsp_in_reg_type is record
    state     : rsp_in_fsm;
    coh_msg   : noc_msg_type;
    addr      : line_addr_t;
    line      : line_t;
    word_mask : word_mask_t;
    req_id    : cache_id_t;
    word_cnt  : natural range 0 to 31;
    origin_x  : local_yx;
    origin_y  : local_yx;
    tile_id   : integer;
    asserts   : asserts_rsp_in_t;
  end record rsp_in_reg_type;

  constant RSP_IN_REG_DEFAULT : rsp_in_reg_type :=
  (
    state     => rcv_header,
    coh_msg   => (others => '0'),
    addr      => (others => '0'),
    line      => (others => '0'),
    word_mask => (others => '0'),
    req_id    => (others => '0'),
    word_cnt  => 0,
    origin_x  => (others => '0'),
    origin_y  => (others => '0'),
    tile_id   => 0,
    asserts   => (others => '0')
  );

  signal rsp_in_reg      : rsp_in_reg_type;
  signal rsp_in_reg_next : rsp_in_reg_type;

  -------------------------------------------------------------------------------
  -- Others
  -------------------------------------------------------------------------------

  constant EMPTY_OFFSET : std_logic_vector(OFFSET_BITS - 1 downto 0) := (others => '0');

  -------------------------------------------------------------------------------
  -- Debug
  -------------------------------------------------------------------------------

  signal ahbm_asserts : asserts_llc_ahbm_t;

  signal axim_reg_state : axim_fsm;
  signal fwd_out_state  : fwd_out_fsm;
  signal rsp_out_state  : rsp_out_fsm;
  signal req_in_state   : req_in_fsm;
  signal rsp_in_state   : rsp_in_fsm;

-- attribute mark_debug : string;

-- attribute mark_debug of llc_req_in_ready            : signal is "true";
-- attribute mark_debug of llc_req_in_valid            : signal is "true";
-- attribute mark_debug of llc_req_in_data_coh_msg     : signal is "true";
-- attribute mark_debug of llc_req_in_data_hprot       : signal is "true";
-- attribute mark_debug of llc_req_in_data_addr        : signal is "true";
-- attribute mark_debug of llc_req_in_data_word_offset : signal is "true";
-- attribute mark_debug of llc_req_in_data_valid_words : signal is "true";
-- attribute mark_debug of llc_req_in_data_line        : signal is "true";
-- attribute mark_debug of llc_req_in_data_req_id      : signal is "true";

-- attribute mark_debug of llc_dma_req_in_ready            : signal is "true";
-- attribute mark_debug of llc_dma_req_in_valid            : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_coh_msg     : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_hprot       : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_addr        : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_word_offset : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_valid_words : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_line        : signal is "true";
-- attribute mark_debug of llc_dma_req_in_data_req_id      : signal is "true";
-- attribute mark_debug of dma_req_in_reg                  : signal is "true";

-- attribute mark_debug of llc_rsp_in_ready        : signal is "true";
-- attribute mark_debug of llc_rsp_in_valid        : signal is "true";
-- attribute mark_debug of llc_rsp_in_data_coh_msg : signal is "true";
-- attribute mark_debug of llc_rsp_in_data_addr    : signal is "true";
-- attribute mark_debug of llc_rsp_in_data_line   : signal is "true";
-- attribute mark_debug of llc_rsp_in_data_req_id  : signal is "true";

-- attribute mark_debug of llc_rsp_out_ready            : signal is "true";
-- attribute mark_debug of llc_rsp_out_valid            : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_coh_msg     : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_addr        : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_line        : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_invack_cnt  : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_req_id      : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_dest_id     : signal is "true";
-- attribute mark_debug of llc_rsp_out_data_word_offset : signal is "true";

-- attribute mark_debug of llc_dma_rsp_out_ready            : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_valid            : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_coh_msg     : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_addr        : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_line        : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_invack_cnt  : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_req_id      : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_dest_id     : signal is "true";
-- attribute mark_debug of llc_dma_rsp_out_data_word_offset : signal is "true";
-- attribute mark_debug of dma_rsp_out_reg                  : signal is "true";

-- attribute mark_debug of llc_fwd_out_ready        : signal is "true";
-- attribute mark_debug of llc_fwd_out_valid        : signal is "true";
-- attribute mark_debug of llc_fwd_out_data_coh_msg : signal is "true";
-- attribute mark_debug of llc_fwd_out_data_addr    : signal is "true";
-- attribute mark_debug of llc_fwd_out_data_req_id  : signal is "true";
-- attribute mark_debug of llc_fwd_out_data_dest_id : signal is "true";

-- attribute mark_debug of llc_mem_rsp_ready : signal is "true";
-- attribute mark_debug of llc_mem_rsp_valid : signal is "true";
-- attribute mark_debug of llc_mem_rsp_data_line : signal is "true";

-- attribute mark_debug of llc_mem_req_ready       : signal is "true";
-- attribute mark_debug of llc_mem_req_valid       : signal is "true";
-- attribute mark_debug of llc_mem_req_data_hwrite : signal is "true";
-- attribute mark_debug of llc_mem_req_data_hsize  : signal is "true";
-- attribute mark_debug of llc_mem_req_data_hprot  : signal is "true";
-- attribute mark_debug of llc_mem_req_data_addr   : signal is "true";
-- attribute mark_debug of llc_mem_req_data_line   : signal is "true";

-- attribute mark_debug of llc_stats_ready         : signal is "true";
-- attribute mark_debug of llc_stats_valid         : signal is "true";
-- attribute mark_debug of llc_stats_data          : signal is "true";

-- attribute mark_debug of asserts    : signal is "true";
-- attribute mark_debug of bookmark   : signal is "true";
-- attribute mark_debug of custom_dbg : signal is "true";

-- attribute mark_debug of ahbm_asserts : signal is "true";

-- attribute mark_debug of llc_cmd_state : signal is "true";
-- attribute mark_debug of llc_cmd_next  : signal is "true";
-- attribute mark_debug of cmd_reg       : signal is "true";
-- attribute mark_debug of status_reg    : signal is "true";
-- attribute mark_debug of cmd_in        : signal is "true";
-- attribute mark_debug of cmd_sample    : signal is "true";
-- attribute mark_debug of readdata      : signal is "true";

-- attribute mark_debug of ahbm_reg_state : signal is "true";
-- attribute mark_debug of fwd_out_state  : signal is "true";
-- attribute mark_debug of rsp_out_state  : signal is "true";
-- attribute mark_debug of req_in_state   : signal is "true";
-- attribute mark_debug of rsp_in_state   : signal is "true";

-- attribute mark_debug of  dma_rcv_rdreq              : signal is "true";
-- attribute mark_debug of  dma_rcv_data_out           : signal is "true";
-- attribute mark_debug of  dma_rcv_empty              : signal is "true";
-- attribute mark_debug of  dma_snd_wrreq              : signal is "true";
-- attribute mark_debug of  dma_snd_data_in            : signal is "true";
-- attribute mark_debug of  dma_snd_full               : signal is "true";

begin  -- architecture rtl

  -------------------------------------------------------------------------------
  -- APB slave interface (flush, soft reset)
  -------------------------------------------------------------------------------

  -- APB Interface
  apbo.prdata  <= readdata;
  apbo.pirq    <= (others => '0');
  apbo.pindex  <= pindex;
  apbo.pconfig <= pconfig;

  -- rd/wr registers
  reg_rd_wr : process (apbi, status_reg, cmd_reg) is
  begin

    cmd_in     <= apbi.pwdata;
    cmd_sample <= apbi.psel(pindex) and apbi.penable and apbi.pwrite and (not apbi.paddr(2));

    case apbi.paddr(2) is

      when '0' =>

        readdata <= cmd_reg;

      when others =>

        readdata <= status_reg;

    end case;

  end process reg_rd_wr;

  -- Command and status register
  cmd_status : process (clk, rst) is
  begin                                            -- process cmd_status

    if (rst = '0') then                            -- asynchronous reset (active low)
      cmd_reg    <= (others => '0');
      status_reg <= (others => '0');
    elsif (clk'event and clk = '1') then           -- rising clock edge
      if (llc_flush_resetn_done = '1') then
        status_reg(0) <= '1';
      end if;
      if (cmd_reg(1 downto 0) = "00") then
        status_reg(0) <= '0';
      end if;
      if (cmd_sample = '1') then
        cmd_reg(1 downto 0) <= cmd_in(1 downto 0);
      end if;
    end if;

  end process cmd_status;

  -- Do flush/resetn
  llc_cmd_state_update : process (clk, rst) is
  begin                                   -- process llc_cmd_state_update

    if (rst = '0') then                   -- asynchronous reset (active low)
      llc_cmd_state <= idle;
    elsif (clk'event and clk = '1') then  -- rising clock edge
      llc_cmd_state <= llc_cmd_next;
    end if;

  end process llc_cmd_state_update;

  llc_cmd_state_fsm : process (llc_cmd_state, llc_flush_resetn_ack, llc_flush_resetn_done, cmd_reg) is
  begin  -- process llc_cmd_state_fsm

    llc_cmd_next         <= llc_cmd_state;
    llc_flush_resetn_req <= '0';
    llc_flush_resetn     <= '0';

    case llc_cmd_state is

      when idle =>

        if (cmd_reg(1 downto 0) /= "00") then
          -- Reset has priority over flush
          llc_flush_resetn     <= (cmd_reg(1) and (not cmd_reg(0)));
          llc_flush_resetn_req <= '1';
          if (llc_flush_resetn_ack = '1') then
            llc_cmd_next <= pending_cmd;
          else
            llc_cmd_next <= do_cmd;
          end if;
        end if;

      when do_cmd =>

        llc_flush_resetn     <= (cmd_reg(1) and (not cmd_reg(0)));
        llc_flush_resetn_req <= '1';

        if (llc_flush_resetn_ack = '1') then
          llc_cmd_next <= pending_cmd;
        end if;

      when pending_cmd =>

        if (llc_flush_resetn_done = '1') then
          llc_cmd_next <= wait_irq_clear;
        end if;

      when wait_irq_clear =>

        if (cmd_reg(1 downto 0) = "00") then
          llc_cmd_next <= idle;
        end if;

      when others =>

        llc_cmd_next <= idle;

    end case;

  end process llc_cmd_state_fsm;

  -------------------------------------------------------------------------------
  -- Static outputs: AHB master, NoC
  -------------------------------------------------------------------------------

  ariane_cache_word_gen : if GLOB_CPU_ARCH = ariane or GLOB_CPU_ARCH = cva6 generate
    ar_size <= XSIZE_DWORD;
    aw_size <= XSIZE_DWORD;
  end generate ariane_cache_word_gen;

  leon3_cache_word_gen : if GLOB_CPU_ARCH = leon3 or GLOB_CPU_ARCH = ibex generate
    ar_size <= XSIZE_WORD;
    aw_size <= XSIZE_WORD;
  end generate leon3_cache_word_gen;

  ar_id    <= std_logic_vector(to_unsigned(hindex, ar_id'length));
  aw_id    <= std_logic_vector(to_unsigned(hindex, aw_id'length));
  ar_len   <= std_logic_vector(to_unsigned(WORDS_PER_LINE - 1, ar_len'length));
  aw_len   <= std_logic_vector(to_unsigned(WORDS_PER_LINE - 1, aw_len'length));
  ar_burst <= XBURST_INCR;
  aw_burst <= XBURST_INCR;
  ar_lock  <= '0';
  aw_lock  <= '0';
  b_ready  <= '1';

  llc_stats_ready <= '1';
  mon_cache.clk   <= clk;
  mon_cache.miss  <= llc_stats_valid and (not llc_stats_data);
  mon_cache.hit   <= llc_stats_valid and llc_stats_data;

  -------------------------------------------------------------------------------
  -- State update for all the FSMs
  -------------------------------------------------------------------------------
  fsms_state_update : process (clk, rst) is
  begin

    if (rst = '0') then
      axim_reg        <= AXIM_REG_DEFAULT;
      req_in_reg      <= REQ_IN_REG_DEFAULT;
      dma_req_in_reg  <= DMA_REQ_IN_REG_DEFAULT;
      rsp_in_reg      <= RSP_IN_REG_DEFAULT;
      fwd_out_reg     <= FWD_OUT_REG_DEFAULT;
      rsp_out_reg     <= RSP_OUT_REG_DEFAULT;
      dma_rsp_out_reg <= DMA_RSP_OUT_REG_DEFAULT;
      ext_reg         <= EXT_REG_DEFAULT;
    elsif (clk'event and clk = '1') then
      axim_reg        <= axim_reg_next;
      req_in_reg      <= req_in_reg_next;
      dma_req_in_reg  <= dma_req_in_reg_next;
      rsp_in_reg      <= rsp_in_reg_next;
      fwd_out_reg     <= fwd_out_reg_next;
      rsp_out_reg     <= rsp_out_reg_next;
      dma_rsp_out_reg <= dma_rsp_out_reg_next;
      ext_reg         <= ext_reg_next;
    end if;

  end process fsms_state_update;

  axi_mst_if_gen : if ahb_if_en /= 0 generate

    -------------------------------------------------------------------------------
    -- FSM: Bridge from LLC cache to AXI bus
    -------------------------------------------------------------------------------
    fsm_axim : process (axim_reg,
                        ar_ready, r_id, r_data, r_resp, r_last, r_valid,
                        aw_ready, w_ready,
                        b_id, b_resp, b_valid,
                        llc_mem_req_valid, llc_mem_req_data_hwrite,
                        llc_mem_req_data_hprot, llc_mem_req_data_addr,
                        llc_mem_req_data_line, llc_mem_rsp_ready) is

      variable reg : axim_reg_type;

    begin  -- process fsm_ahbm

      -- save current state into a variable
      reg         := axim_reg;
      reg.asserts := (others => '0');

      -- default values for output signals
      llc_mem_req_ready     <= '0';
      llc_mem_rsp_valid     <= '0';
      llc_mem_rsp_data_line <= (others => '0');

      ar_valid <= '0';
      aw_valid <= '0';

      r_ready <= '0';
      w_valid <= '0';
      w_last  <= '0';
      w_data  <= (others => '0');
      w_strb  <= (others => '0');

      -- select next state and set outputs
      case axim_reg.state is

        -- IDLE
        when idle =>

          llc_mem_req_ready <= '1';

          if (llc_mem_req_valid = '1') then
            reg.line     := llc_mem_req_data_line;
            reg.word_cnt := 1;

            if (llc_mem_req_data_hwrite = '0') then
              reg.ar_addr := llc_mem_req_data_addr & EMPTY_OFFSET;
              reg.ar_prot := llc_mem_req_data_hprot;
              ar_valid    <= '1';
              if (ar_ready = '0') then
                reg.state := read_request;
              else
                reg.state := load_line;
              end if;
            else
              reg.aw_addr := llc_mem_req_data_addr & EMPTY_OFFSET;
              reg.aw_prot := llc_mem_req_data_hprot;
              aw_valid    <= '1';
              if (aw_ready = '0') then
                reg.state := write_request;
              else
                reg.state := store_line;
              end if;
            end if;
          end if;

        when read_request =>

          ar_valid <= '1';

          if (ar_ready = '1') then
            reg.state := load_line;
          end if;

        when write_request =>

          aw_valid <= '1';

          if (aw_ready = '1') then
            -- A stalled write-address handshake must resume the write-data path.
            reg.state := store_line;
          end if;

        -- LOAD LINE
        when load_line =>

          r_ready <= '1';

          if (r_valid = '1') then
            reg.line(reg.word_cnt * BITS_PER_WORD - 1 downto (reg.word_cnt - 1) * BITS_PER_WORD) := fix_endian(r_data);
            reg.word_cnt                                                                         := reg.word_cnt + 1;
            if (r_last = '1') then
              llc_mem_rsp_valid <= '1';
              if (llc_mem_rsp_ready = '1') then
                llc_mem_rsp_data_line <= reg.line;
                reg.state             := idle;
              else
                reg.state := send_mem_rsp;
              end if;
            end if;
          end if;

        -- SEND MEM RSP
        when send_mem_rsp =>

          llc_mem_rsp_valid <= '1';

          if (llc_mem_rsp_ready = '1') then
            llc_mem_rsp_data_line <= reg.line;
            reg.state             := idle;
          end if;

        -- STORE LINE
        when store_line =>

          w_data  <= fix_endian(reg.line(reg.word_cnt * BITS_PER_WORD - 1 downto (reg.word_cnt - 1) * BITS_PER_WORD));
          w_valid <= '1';
          w_strb  <= (others => '1');

          if (reg.word_cnt = WORDS_PER_LINE) then
            w_last <= '1';
          end if;

          if (w_ready = '1') then
            if (reg.word_cnt = WORDS_PER_LINE) then
              reg.state := write_response_wait;
            else
              reg.word_cnt := reg.word_cnt + 1;
            end if;
          end if;

        when write_response_wait =>

          if (b_valid = '1') then
            reg.state := idle;
          end if;

      end case;

      ar_addr <= reg.ar_addr;
      aw_addr <= reg.aw_addr;

      ar_prot <= reg.ar_prot(0) & '0' & reg.ar_prot(1);
      aw_prot <= reg.aw_prot(0) & '0' & reg.aw_prot(1);

      axim_reg_next <= reg;

    end process fsm_axim;

    -- Do not use FPGA-based memory link
    ext_req_data  <= (others => '0');
    ext_req_valid <= '0';
    ext_rsp_ready <= '0';
  end generate axi_mst_if_gen;

  ext_if_gen : if ahb_if_en = 0 generate
    -------------------------------------------------------------------------------
    -- Memory request through FPGA link
    -------------------------------------------------------------------------------

    fsm_ext : process (ext_reg, ext_req_ready, ext_rsp_valid, ext_rsp_data,
                       llc_mem_req_valid, llc_mem_req_data_hwrite,
                       llc_mem_req_data_hprot, llc_mem_req_data_addr,
                       llc_mem_req_data_line, llc_mem_rsp_ready) is

      variable reg : ext_reg_type;

    begin  -- process fsm_ext

      -- save current state into a variable
      reg := ext_reg;

      -- default values for output signals
      llc_mem_req_ready     <= '0';
      llc_mem_rsp_valid     <= '0';
      llc_mem_rsp_data_line <= (others => '0');

      ext_req_data  <= (others => '0');
      ext_req_valid <= '0';
      ext_rsp_ready <= '0';

      -- select next state and set outputs
      case ext_reg.state is

        -- IDLE
        when idle =>

          llc_mem_req_ready <= '1';

          -- Use address LSB as write/not read control bit
          reg.hwrite   := llc_mem_req_data_hwrite;
          reg.haddr    := llc_mem_req_data_addr & empty_offset(OFFSET_BITS - 1 downto 1) & llc_mem_req_data_hwrite;
          reg.line     := llc_mem_req_data_line;
          reg.word_cnt := 0;

          if (llc_mem_req_valid = '1') then
            if (llc_mem_req_data_hwrite = '0') then
              reg.state := load_line;
            else
              reg.state := store_line;
            end if;
          end if;

        -- LOAD LINE
        when load_line =>

          if (reg.word_cnt = 0) then
            ext_req_valid <= '1';
            if (GLOB_PHYS_ADDR_BITS < CFG_MEM_LINK_BITS) then
              ext_req_data(CFG_MEM_LINK_BITS - 1 downto GLOB_PHYS_ADDR_BITS) <= (others => '0');
              ext_req_data(GLOB_PHYS_ADDR_BITS - 1 downto 0)                 <= reg.haddr;
            end if;
            if (GLOB_PHYS_ADDR_BITS = CFG_MEM_LINK_BITS) then
              ext_req_data <= reg.haddr;
            end if;
            if (ext_req_ready = '1') then
              reg.word_cnt := reg.word_cnt + 1;
            end if;
          elsif (reg.word_cnt = CFG_CACHE_LINE_SIZE / CFG_MEM_LINK_BITS) then
            ext_rsp_ready <= llc_mem_rsp_ready;

            if (ext_rsp_valid = '1') then
              reg.line(CFG_CACHE_LINE_SIZE - 1 downto CFG_CACHE_LINE_SIZE - CFG_MEM_LINK_BITS) := ext_rsp_data;

              llc_mem_rsp_valid <= '1';
              if (llc_mem_rsp_ready = '1') then
                llc_mem_rsp_data_line <= ext_rsp_data & reg.line(CFG_CACHE_LINE_SIZE - CFG_MEM_LINK_BITS - 1 downto 0);
                reg.state             := idle;
              else
                reg.state := send_mem_rsp;
              end if;
            end if;
          else
            ext_rsp_ready <= '1';

            if (ext_rsp_valid = '1') then
              reg.line(reg.word_cnt * CFG_MEM_LINK_BITS - 1 downto (reg.word_cnt - 1) * CFG_MEM_LINK_BITS) := ext_rsp_data;
              reg.word_cnt                                                                                 := reg.word_cnt + 1;
            end if;
          end if;

        -- SEND MEM RSP
        when send_mem_rsp =>

          llc_mem_rsp_valid <= '1';

          if (llc_mem_rsp_ready = '1') then
            llc_mem_rsp_data_line <= reg.line;
            reg.state             := idle;
          end if;

        -- STORE LINE
        when store_line =>

          if (reg.word_cnt = 0) then
            ext_req_valid <= '1';
            if (GLOB_PHYS_ADDR_BITS < CFG_MEM_LINK_BITS) then
              ext_req_data(CFG_MEM_LINK_BITS - 1 downto GLOB_PHYS_ADDR_BITS) <= (others => '0');
              ext_req_data(GLOB_PHYS_ADDR_BITS - 1 downto 0)                 <= reg.haddr;
            end if;
            if (GLOB_PHYS_ADDR_BITS = CFG_MEM_LINK_BITS) then
              ext_req_data <= reg.haddr;
            end if;
            if (ext_req_ready = '1') then
              reg.word_cnt := reg.word_cnt + 1;
            end if;
          elsif (reg.word_cnt = CFG_CACHE_LINE_SIZE / CFG_MEM_LINK_BITS) then
            ext_req_data  <= reg.line(CFG_CACHE_LINE_SIZE - 1 downto CFG_CACHE_LINE_SIZE - CFG_MEM_LINK_BITS);
            ext_req_valid <= '1';
            if (ext_req_ready = '1') then
              reg.state := idle;
            end if;
          else
            ext_req_data  <= reg.line(reg.word_cnt * CFG_MEM_LINK_BITS - 1 downto (reg.word_cnt - 1) * CFG_MEM_LINK_BITS);
            ext_req_valid <= '1';
            if (ext_req_ready = '1') then
              reg.word_cnt := reg.word_cnt + 1;
            end if;
          end if;

      end case;

      ext_reg_next <= reg;

    end process fsm_ext;

    -- Do not use AXI master interface
    ar_addr  <= (others => '0');
    ar_prot  <= (others => '0');
    ar_valid <= '0';
    r_ready  <= '0';
    aw_addr  <= (others => '0');
    aw_prot  <= (others => '0');
    aw_valid <= '0';

    w_data  <= (others => '0');
    w_strb  <= (others => '0');
    w_last  <= '0';
    w_valid <= '0';

    b_ready <= '0';

    axim_reg_next <= AXIM_REG_DEFAULT;

  end generate ext_if_gen;

  -----------------------------------------------------------------------------
  -- FSM: Requests from NoC (from private caches only)
  -----------------------------------------------------------------------------
  fsm_req_in : process (req_in_reg, llc_req_in_ready,
                        coherence_req_empty, coherence_req_data_out) is

    variable reg      : req_in_reg_type;
    variable msg_type : noc_msg_type;
    variable reserved : reserved_field_type;
    variable preamble : noc_preamble_type;

  begin  -- process fsm_req_in

    -- initialize variables
    reg         := req_in_reg;
    reg.asserts := (others => '0');

    -- initialize signals toward cache (send to cache)
    llc_req_in_valid            <= '0';
    llc_req_in_data_coh_msg     <= (others => '0');
    llc_req_in_data_hprot       <= (others => '0');
    llc_req_in_data_addr        <= (others => '0');
    llc_req_in_data_word_offset <= (others => '0');
    llc_req_in_data_valid_words <= (others => '0');
    llc_req_in_data_line        <= (others => '0');
    llc_req_in_data_req_id      <= (others => '0');
    llc_req_in_data_word_mask   <= (others => '0');

    -- initialize signals toward noc (receive from noc)
    coherence_req_rdreq <= '0';

    -- incoming NoC messages parsing
    preamble := get_preamble(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_req_data_out);

    -- fsm states
    case reg.state is

      -- RECEIVE HEADER
      when rcv_header =>

        -- coherence requests
        if (coherence_req_empty = '0' and preamble(1) = '1') then
          coherence_req_rdreq <= '1';

          reg.coh_msg := get_msg_type(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_req_data_out);
          reserved    := get_reserved_field(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_req_data_out);
          reg.hprot   := reserved(HPROT_WIDTH - 1 downto 0);
          if (USE_SPANDEX = 0) then
            reg.word_mask := (others => '0');
          else
            reg.word_mask := reserved(RESERVED_WIDTH - 1 downto RESERVED_WIDTH - WORDS_PER_LINE);
          end if;

          reg.origin_x := get_origin_x(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_req_data_out);
          reg.origin_y := get_origin_y(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_req_data_out);
          if (unsigned(reg.origin_x) >= 0 and unsigned(reg.origin_x) < noc_xlen and
              unsigned(reg.origin_y) >= 0 and unsigned(reg.origin_y) < noc_ylen) then
            reg.tile_id := to_integer(unsigned(reg.origin_x)) +
                           to_integer(unsigned(reg.origin_y)) * noc_xlen;

            if (tile_cache_id(reg.tile_id) >= 0) then
              reg.req_id := std_logic_vector(to_unsigned(tile_cache_id(reg.tile_id), NL2_MAX_LOG2));
            end if;
          end if;

          reg.state := rcv_addr;
        end if;

      -- RECEIVE ADDRESS
      when rcv_addr =>

        if (coherence_req_empty = '0') then

          case reg.coh_msg is

            when REQ_PUTM | REQ_WB | REQ_WTdata | REQ_WT | REQ_WTfwd | REQ_AMO_ADD | REQ_AMO_AND | REQ_AMO_OR | REQ_AMO_XOR | REQ_AMO_MAX | REQ_AMO_MAXU | REQ_AMO_MIN | REQ_AMO_MINU =>

              coherence_req_rdreq <= '1';

              reg.addr     := coherence_req_data_out(ADDR_BITS - 1 downto LINE_RANGE_LO);
              reg.word_cnt := 0;
              reg.state    := rcv_data;

            when others =>

              if (llc_req_in_ready = '1') then
                coherence_req_rdreq <= '1';

                llc_req_in_valid          <= '1';
                llc_req_in_data_coh_msg   <= reg.coh_msg;
                llc_req_in_data_addr      <= coherence_req_data_out(ADDR_BITS - 1 downto LINE_RANGE_LO);
                llc_req_in_data_hprot     <= reg.hprot;
                llc_req_in_data_req_id    <= reg.req_id;
                llc_req_in_data_word_mask <= reg.word_mask;

                reg.state := rcv_header;
              end if;

          end case;

        end if;

      -- RECEIVE DATA
      when rcv_data =>

        if (coherence_req_empty = '0') then
          if (reg.word_cnt = BITS_PER_LINE / COH_NOC_WIDTH - 1) then
            if (llc_req_in_ready = '1') then
              coherence_req_rdreq <= '1';

              reg.line((COH_NOC_WIDTH * reg.word_cnt) + COH_NOC_WIDTH - 1 downto
              COH_NOC_WIDTH * reg.word_cnt)
                        := coherence_req_data_out(COH_NOC_WIDTH - 1 downto 0);
              reg.state := rcv_header;

              llc_req_in_valid          <= '1';
              llc_req_in_data_coh_msg   <= reg.coh_msg;
              llc_req_in_data_hprot     <= reg.hprot;
              llc_req_in_data_addr      <= reg.addr;
              llc_req_in_data_line      <= reg.line;
              llc_req_in_data_req_id    <= reg.req_id;
              llc_req_in_data_word_mask <= reg.word_mask;
            end if;
          else
            coherence_req_rdreq <= '1';

            reg.line((COH_NOC_WIDTH * reg.word_cnt) + COH_NOC_WIDTH - 1 downto
            (COH_NOC_WIDTH * reg.word_cnt))
 := coherence_req_data_out(COH_NOC_WIDTH - 1 downto 0);

            reg.word_cnt := reg.word_cnt + 1;
          end if;
        end if;

    end case;

    req_in_reg_next <= reg;

  end process fsm_req_in;

  -----------------------------------------------------------------------------
  -- FSM: Requests from NoC (from DMA controllers only)
  -----------------------------------------------------------------------------
  fsm_dma_req_in : process (dma_req_in_reg, llc_dma_req_in_ready,
                            dma_rcv_data_out, dma_rcv_empty, local_x, local_y) is

    variable reg          : dma_req_in_reg_type;
    variable msg_type     : noc_msg_type;
    variable reserved     : reserved_field_type;
    variable dma_preamble : noc_preamble_type;
    variable known_dma_origin : boolean;
    variable word32_tmp   : std_logic_vector(31 downto 0);

  begin  -- process fsm_dma_req_in

    -- initialize variables
    reg         := dma_req_in_reg;
    reg.asserts := (others => '0');
    word32_tmp  := (others => '0');

    -- initialize signals toward cache (send to cache)
    llc_dma_req_in_valid            <= '0';
    llc_dma_req_in_data_coh_msg     <= (others => '0');
    llc_dma_req_in_data_hprot       <= (others => '0');
    llc_dma_req_in_data_addr        <= (others => '0');
    llc_dma_req_in_data_word_offset <= (others => '0');
    llc_dma_req_in_data_valid_words <= (others => '0');
    llc_dma_req_in_data_line        <= (others => '0');
    llc_dma_req_in_data_req_id      <= (others => '0');

    -- initialize signals toward noc (receive from noc)
    dma_rcv_rdreq <= '0';

    -- incoming NoC messages parsing
    dma_preamble := get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out);
    known_dma_origin := false;

    -- fsm states
    case reg.state is

      -- RECEIVE HEADER
      when rcv_header =>

        -- dma requests coherent with LLC
        if (dma_rcv_empty = '0' and dma_preamble(1) = '1') then
          dma_rcv_rdreq <= '1';

          reg.coh_msg := get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out);

          reg.origin_x := get_origin_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out);
          reg.origin_y := get_origin_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out);

          if (unsigned(reg.origin_x) >= 0 and unsigned(reg.origin_x) < noc_xlen and
              unsigned(reg.origin_y) >= 0 and unsigned(reg.origin_y) < noc_ylen) then
            reg.tile_id := to_integer(unsigned(reg.origin_x)) +
                           to_integer(unsigned(reg.origin_y)) * noc_xlen;

            if tile_dma_id(reg.tile_id) >= 0 and tile_dma_id(reg.tile_id) < 2**NLLC_MAX_LOG2 then
              known_dma_origin := true;
              reg.req_id := std_logic_vector(to_unsigned(tile_dma_id(reg.tile_id), NLLC_MAX_LOG2));
            end if;

            if (DMA_NOC_WIDTH /= 32 and eth_dma_id = tile_dma_id(reg.tile_id)) then
              reg.dma32 := '1';
            else
              reg.dma32 := '0';
            end if;
          end if;

          if dma_preamble = PREAMBLE_1FLIT and reg.coh_msg = DMA_FENCE_REQ then
            -- A terminal marker is local, addressed, and carries no request flags.
            if CFG_CACHE_DMA_FENCE /= 0 and known_dma_origin and
                get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out) = local_x and
                get_destination_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out) = local_y and
                get_reserved_field(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out) = x"00" then
              llc_dma_req_in_valid <= '1';
              llc_dma_req_in_data_coh_msg <= LLC_DMA_FENCE_REQ;
              llc_dma_req_in_data_req_id <= reg.req_id;
              dma_rcv_rdreq <= llc_dma_req_in_ready;
            end if;
          else
            reg.state := rcv_addr_dma;
          end if;
        end if;

      -- RECEIVE ADDRESS DMA
      when rcv_addr_dma =>

        if (dma_rcv_empty = '0') then
          dma_rcv_rdreq <= '1';

          reg.addr    := dma_rcv_data_out(ADDR_BITS - 1 downto LINE_RANGE_LO);
          reg.woffset := dma_rcv_data_out(DMA_OFF_RANGE_HI downto DMA_OFF_RANGE_LO);

          reg.line := (others => '0');

          if (reg.coh_msg = REQ_DMA_READ) then
            reg.state := rcv_length_dma;
          else
            reg.word_cnt := to_integer(unsigned(reg.woffset)) / dma_words;
            reg.state    := rcv_data_dma;
            if (reg.dma32 = '1') then
              reg.dma32_cnt := to_integer(unsigned(reg.woffset)) mod dma_words;
            end if;
          end if;
        end if;

      -- RECEIVE DMA READ LENGTH
      when rcv_length_dma =>

        if (dma_rcv_empty = '0') then
          if (llc_dma_req_in_ready = '1') then
            dma_rcv_rdreq <= '1';

            llc_dma_req_in_valid            <= '1';
            llc_dma_req_in_data_coh_msg     <= reg.coh_msg;
            llc_dma_req_in_data_addr        <= reg.addr;
            llc_dma_req_in_data_word_offset <= reg.woffset;
            llc_dma_req_in_data_req_id      <= reg.req_id;
            -- Save DMA read length to most significant word in line field
            if (eth_dma_id = tile_dma_id(reg.tile_id) or ARCH_BITS = 32) then
              reg.line(BITS_PER_LINE - 1 downto BITS_PER_LINE - ADDR_BITS) := dma_rcv_data_out(ADDR_BITS - 1 downto 0);
            else
              -- on 64-bit architectures, accelerator DMA requests have lengths in terms of 64-bit words
              reg.line(BITS_PER_LINE - 1 downto BITS_PER_LINE - ADDR_BITS) := dma_rcv_data_out(ADDR_BITS - 2 downto 0) & '0';
            end if;
            llc_dma_req_in_data_line <= reg.line;

            reg.state := rcv_header;
          end if;
        end if;

      -- RECEIVE DMA WRITE DATA
      when rcv_data_dma =>

        if (dma_rcv_empty = '0') then
          if (reg.word_cnt = BITS_PER_LINE / DMA_NOC_WIDTH - 1 or dma_preamble = PREAMBLE_TAIL) then
            if (llc_dma_req_in_ready = '1') then
              dma_rcv_rdreq <= '1';

              if (reg.dma32 = '1') then
                reg.line((DMA_NOC_WIDTH * reg.word_cnt) + (32 * reg.dma32_cnt) + 32 - 1 downto
                (DMA_NOC_WIDTH * reg.word_cnt) + (32 * reg.dma32_cnt)) := dma_rcv_data_out(31 downto 0);

                reg.dma32_cnt := (reg.dma32_cnt + 1) mod dma_words;
              else
                reg.line((DMA_NOC_WIDTH * reg.word_cnt) + DMA_NOC_WIDTH - 1 downto
                DMA_NOC_WIDTH * reg.word_cnt) := dma_rcv_data_out(DMA_NOC_WIDTH - 1 downto 0);
              end if;

              if (reg.dma32_cnt = 0 or reg.dma32 = '0' or dma_preamble = PREAMBLE_TAIL) then
                llc_dma_req_in_valid            <= '1';
                llc_dma_req_in_data_coh_msg     <= reg.coh_msg;
                llc_dma_req_in_data_addr        <= reg.addr;
                llc_dma_req_in_data_word_offset <= reg.woffset;
                if (reg.dma32 = '0') then
                  llc_dma_req_in_data_valid_words <= std_logic_vector(to_unsigned(reg.word_cnt * dma_words + dma_words - 1, DMA_WORD_OFFSET_BITS)) - reg.woffset;
                else
                  llc_dma_req_in_data_valid_words <= std_logic_vector(to_unsigned(reg.word_cnt * dma_words + dma_req_in_reg.dma32_cnt, DMA_WORD_OFFSET_BITS)) - reg.woffset;
                end if;
                llc_dma_req_in_data_line   <= reg.line;
                llc_dma_req_in_data_req_id <= reg.req_id;

                -- Let LLC know it's the last line to be written
                if (dma_preamble = PREAMBLE_TAIL) then
                  llc_dma_req_in_data_hprot(0) <= '1';

                  reg.state := rcv_header;
                end if;

                reg.dma32_cnt := 0;
                reg.word_cnt  := 0;
                reg.woffset   := (others => '0');
              end if;
            end if;
          else
            dma_rcv_rdreq <= '1';

            if (reg.dma32 = '1') then
              reg.line((DMA_NOC_WIDTH * reg.word_cnt) + (32 * reg.dma32_cnt) + 32 - 1 downto
              (DMA_NOC_WIDTH * reg.word_cnt) + (32 * reg.dma32_cnt)) := dma_rcv_data_out(31 downto 0);

              reg.dma32_cnt := (reg.dma32_cnt + 1) mod dma_words;

              if (reg.dma32_cnt = 0) then
                reg.word_cnt := reg.word_cnt + 1;
              end if;
            else
              reg.line((DMA_NOC_WIDTH * reg.word_cnt) + DMA_NOC_WIDTH - 1 downto
              (DMA_NOC_WIDTH * reg.word_cnt)) := dma_rcv_data_out(DMA_NOC_WIDTH - 1 downto 0);

              reg.word_cnt := reg.word_cnt + 1;
            end if;
          end if;
        end if;

    end case;

    dma_req_in_reg_next <= reg;

  end process fsm_dma_req_in;

  -----------------------------------------------------------------------------
  -- FSM: Responses from NoC
  -----------------------------------------------------------------------------
  fsm_rsp_in : process (rsp_in_reg, llc_rsp_in_ready,
                        coherence_rsp_rcv_empty, coherence_rsp_rcv_data_out) is

    variable known_cache_origin : boolean;
    variable reg      : rsp_in_reg_type;
    variable msg      : noc_msg_type;
    variable preamble : noc_preamble_type;
    variable reserved : reserved_field_type;

  begin  -- process fsm_rsp_in

    -- initialize variables
    reg         := rsp_in_reg;
    reg.asserts := (others => '0');
    known_cache_origin := false;

    -- initialize signals toward cache (send to cache)
    llc_rsp_in_valid          <= '0';
    llc_rsp_in_data_coh_msg   <= (others => '0');
    llc_rsp_in_data_addr      <= (others => '0');
    llc_rsp_in_data_line      <= (others => '0');
    llc_rsp_in_data_req_id    <= (others => '0');
    llc_rsp_in_data_word_mask <= (others => '0');

    -- initialize signals toward noc (receive from noc)
    coherence_rsp_rcv_rdreq <= '0';

    -- incoming NoC messages parsing
    preamble := get_preamble(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_rsp_rcv_data_out);

    -- fsm states
    case reg.state is

      -- RECEIVE HEADER
      when rcv_header =>

        if coherence_rsp_rcv_empty = '0' and CFG_CACHE_DMA_FENCE /= 0 and
           CFG_CACHE_RTL /= 0 and USE_SPANDEX = 0 and preamble(1) = '0' then
          -- An orphan body or tail has no outstanding frame to discard.
          coherence_rsp_rcv_rdreq <= '1';
        elsif (coherence_rsp_rcv_empty = '0' and preamble(1) = '1') then
          coherence_rsp_rcv_rdreq <= '1';

          reg.coh_msg  := get_msg_type(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_rsp_rcv_data_out);
          reg.origin_x := get_origin_x(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_rsp_rcv_data_out);
          reg.origin_y := get_origin_y(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_rsp_rcv_data_out);
          reserved     := get_reserved_field(COH_NOC_FLIT_SIZE, coh_noc_flit_pad & coherence_rsp_rcv_data_out);

          if (USE_SPANDEX = 0) then
            reg.word_mask := (others => '0');
          else
            reg.word_mask := reserved(RESERVED_WIDTH - 1 downto RESERVED_WIDTH - WORDS_PER_LINE);
          end if;

          if (unsigned(reg.origin_x) >= 0 and unsigned(reg.origin_x) < noc_xlen and
              unsigned(reg.origin_y) >= 0 and unsigned(reg.origin_y) < noc_ylen) then
            reg.tile_id := to_integer(unsigned(reg.origin_x)) + to_integer(unsigned(reg.origin_y)) * noc_xlen;
            if (tile_cache_id(reg.tile_id) >= 0) then
              known_cache_origin := true;
              reg.req_id := std_logic_vector(to_unsigned(tile_cache_id(reg.tile_id), NL2_MAX_LOG2));
            end if;
          end if;

          if CFG_CACHE_DMA_FENCE /= 0 and
             (not known_cache_origin or
              (USE_SPANDEX = 0 and reg.coh_msg /= RSP_INV_ACK and reg.coh_msg /= RSP_DATA) or
              (USE_SPANDEX /= 0 and reg.coh_msg /= RSP_INV_ACK_SPDX and reg.coh_msg /= RSP_RVK_O) or
              preamble /= PREAMBLE_HEADER) then
            -- A bad tile must never inherit the previous header's peer ID.
            if preamble /= PREAMBLE_1FLIT then
              reg.state := drop_response;
            end if;
          else
            reg.state := rcv_addr;
          end if;
        end if;

      when drop_response =>
        if coherence_rsp_rcv_empty = '0' then
          coherence_rsp_rcv_rdreq <= '1';
          if preamble(0) = '1' then
            reg.state := rcv_header;
          end if;
        end if;

      -- RECEIVE ADDRESS
      when rcv_addr =>

        if (coherence_rsp_rcv_empty = '0') then
          coherence_rsp_rcv_rdreq <= '1';

          reg.addr := coherence_rsp_rcv_data_out(ADDR_BITS - 1 downto LINE_RANGE_LO);

          case reg.coh_msg is

            when RSP_DATA | RSP_S | RSP_Odata | RSP_RVK_O | RSP_WTdata | RSP_V =>

              reg.word_cnt := 0;
              reg.state    := rcv_data;

            when others =>

              llc_rsp_in_valid          <= '1';
              llc_rsp_in_data_coh_msg   <= reg.coh_msg(COH_MSG_TYPE_WIDTH - 1 downto 0);
              llc_rsp_in_data_addr      <= reg.addr;
              llc_rsp_in_data_req_id    <= reg.req_id;
              llc_rsp_in_data_word_mask <= reg.word_mask;

              if (llc_rsp_in_ready = '1') then
                reg.state := rcv_header;
              else
                reg.state := snd_invack;
              end if;

          end case;

        end if;

      -- SEND RSP INVACK
      when snd_invack =>

        llc_rsp_in_valid          <= '1';
        llc_rsp_in_data_coh_msg   <= reg.coh_msg(COH_MSG_TYPE_WIDTH - 1 downto 0);
        llc_rsp_in_data_addr      <= reg.addr;
        llc_rsp_in_data_req_id    <= reg.req_id;
        llc_rsp_in_data_word_mask <= reg.word_mask;

        if (llc_rsp_in_ready = '1') then
          reg.state := rcv_header;
        end if;

      -- RECEIVE DATA
      when rcv_data =>

        if (coherence_rsp_rcv_empty = '0') then
          if (reg.word_cnt = BITS_PER_LINE / COH_NOC_WIDTH - 1) then
            if (llc_rsp_in_ready = '1') then
              coherence_rsp_rcv_rdreq <= '1';

              reg.line((COH_NOC_WIDTH * reg.word_cnt) + COH_NOC_WIDTH - 1 downto
              COH_NOC_WIDTH * reg.word_cnt)
 := coherence_rsp_rcv_data_out(COH_NOC_WIDTH - 1 downto 0);

              reg.state := rcv_header;

              llc_rsp_in_valid          <= '1';
              llc_rsp_in_data_coh_msg   <= reg.coh_msg(COH_MSG_TYPE_WIDTH - 1 downto 0);
              llc_rsp_in_data_addr      <= reg.addr;
              llc_rsp_in_data_line      <= reg.line;
              llc_rsp_in_data_req_id    <= reg.req_id;
              llc_rsp_in_data_word_mask <= reg.word_mask;
            end if;
          else
            coherence_rsp_rcv_rdreq <= '1';

            reg.line((COH_NOC_WIDTH * reg.word_cnt) + COH_NOC_WIDTH - 1 downto
            (COH_NOC_WIDTH * reg.word_cnt))
 := coherence_rsp_rcv_data_out(COH_NOC_WIDTH - 1 downto 0);

            reg.word_cnt := reg.word_cnt + 1;
          end if;
        end if;

    end case;

    rsp_in_reg_next <= reg;

  end process fsm_rsp_in;

  -------------------------------------------------------------------------------
  -- FSM: Forwards to NoC
  -------------------------------------------------------------------------------
  fsm_fwd_out : process (fwd_out_reg, coherence_fwd_full,
                         llc_fwd_out_valid, llc_fwd_out_data_coh_msg, llc_fwd_out_data_addr,
                         llc_fwd_out_data_req_id, llc_fwd_out_data_dest_id, llc_fwd_out_data_word_mask,
                         llc_fwd_out_data_line, local_y, local_x) is

    variable reg       : fwd_out_reg_type;
    variable dest_init : integer;
    variable dest_x    : local_yx;
    variable dest_y    : local_yx;
    variable req_id    : reserved_field_type;

  begin  -- process fsm_cache2noc

    -- initialize variables
    reg         := fwd_out_reg;
    reg.asserts := (others => '0');

    dest_init := 0;
    dest_x    := (others => '0');
    dest_y    := (others => '0');
    req_id    := (others => '0');

    -- initialize signals toward cache (receive from cache)
    llc_fwd_out_ready <= '0';

    -- initialize signals toward noc
    coherence_fwd_wrreq   <= '0';
    coherence_fwd_data_in <= (others => '0');

    case reg.state is

      -- SEND HEADER
      when send_header =>

        if (coherence_fwd_full = '0') then
          llc_fwd_out_ready <= '1';

          if (llc_fwd_out_valid = '1') then
            reg.addr    := llc_fwd_out_data_addr;
            reg.coh_msg := llc_fwd_out_data_coh_msg;
            reg.line    := llc_fwd_out_data_line;

            if (llc_fwd_out_data_dest_id >= "0") then
              dest_init := to_integer(unsigned(llc_fwd_out_data_dest_id));
              if (dest_init >= 0) then
                dest_x := cache_x(dest_init);
                dest_y := cache_y(dest_init);
              end if;
            end if;

            if (llc_fwd_out_data_req_id'length < RESERVED_WIDTH) then
              req_id(RESERVED_WIDTH - 1 downto llc_fwd_out_data_req_id'length) := (others => '0');
            end if;
            if (USE_SPANDEX /= 0) then
              req_id(RESERVED_WIDTH - 1 downto RESERVED_WIDTH - WORDS_PER_LINE) := llc_fwd_out_data_word_mask;
            end if;
            req_id(llc_fwd_out_data_req_id'length - 1 downto 0) := llc_fwd_out_data_req_id;

            coherence_fwd_wrreq   <= '1';
            coherence_fwd_data_in <= create_header(COH_NOC_FLIT_SIZE, local_y, local_x, dest_y, dest_x,
                                                   reg.coh_msg, req_id);

            reg.state := send_addr;
          end if;
        end if;

      -- SEND ADDRESS
      when send_addr =>

        if (coherence_fwd_full = '0') then
          coherence_fwd_wrreq <= '1';

          case reg.coh_msg is

            when FWD_WTfwd =>

              coherence_fwd_data_in(COH_NOC_FLIT_SIZE - 1 downto COH_NOC_FLIT_SIZE - PREAMBLE_WIDTH) <= PREAMBLE_BODY;
              coherence_fwd_data_in(GLOB_PHYS_ADDR_BITS - 1 downto 0)                                <= reg.addr & EMPTY_OFFSET;
              reg.state                                                                              := send_data;
              reg.word_cnt                                                                           := 0;

            when others =>

              coherence_fwd_data_in(COH_NOC_FLIT_SIZE - 1 downto COH_NOC_FLIT_SIZE - PREAMBLE_WIDTH) <= PREAMBLE_TAIL;
              coherence_fwd_data_in(GLOB_PHYS_ADDR_BITS - 1 downto 0)                                <= reg.addr & EMPTY_OFFSET;
              reg.state                                                                              := send_header;

          end case;

        end if;

      when send_data =>

        if (coherence_fwd_full = '0') then
          coherence_fwd_wrreq <= '1';

          if (reg.word_cnt = BITS_PER_LINE / COH_NOC_WIDTH - 1) then
            coherence_fwd_data_in <= PREAMBLE_TAIL & reg.line((COH_NOC_WIDTH * reg.word_cnt) + COH_NOC_WIDTH - 1 downto
                                                              (COH_NOC_WIDTH * reg.word_cnt));

            reg.state := send_header;
          else
            coherence_fwd_data_in <= PREAMBLE_BODY & reg.line((COH_NOC_WIDTH * reg.word_cnt) + COH_NOC_WIDTH - 1 downto
                                                              (COH_NOC_WIDTH * reg.word_cnt));

            reg.word_cnt := reg.word_cnt + 1;
          end if;
        end if;

    end case;

    fwd_out_reg_next <= reg;

  end process fsm_fwd_out;

  -------------------------------------------------------------------------------
  -- FSM: Responses to NoC (to private caches only)
  -------------------------------------------------------------------------------
  fsm_rsp_out : process (rsp_out_reg, coherence_rsp_snd_full,
                         llc_rsp_out_valid, llc_rsp_out_data_coh_msg, llc_rsp_out_data_addr,
                         llc_rsp_out_data_line, llc_rsp_out_data_invack_cnt, llc_rsp_out_data_word_offset,
                         llc_rsp_out_data_req_id, llc_rsp_out_data_dest_id, llc_rsp_out_data_word_mask, local_y, local_x) is

    variable reg       : rsp_out_reg_type;
    variable dest_init : integer;
    variable dest_x    : local_yx;
    variable dest_y    : local_yx;
    variable reserved  : reserved_field_type;
    variable preamble  : noc_preamble_type;
    variable last_lv   : std_logic_vector(DMA_WORD_OFFSET_BITS - 1 downto 0);
    variable last      : integer range 0 to WORDS_PER_LINE - 1;
    variable mix_msg   : mix_msg_t;

  begin  -- process fsm_rsp_out

    -- initialize variables
    reg         := rsp_out_reg;
    reg.asserts := (others => '0');

    last    := WORDS_PER_LINE - 1;
    last_lv := std_logic_vector(to_unsigned(last, DMA_WORD_OFFSET_BITS));

    dest_init := 0;
    dest_x    := (others => '0');
    dest_y    := (others => '0');

    -- initialize signals toward cache (receive from cache)
    llc_rsp_out_ready <= '0';

    -- initialize signals toward noc
    coherence_rsp_snd_wrreq   <= '0';
    coherence_rsp_snd_data_in <= (others => '0');

    case reg.state is

      -- SEND HEADER
      when send_header =>

        llc_rsp_out_ready <= '1';

        if (llc_rsp_out_valid = '1') then
          reg.coh_msg   := llc_rsp_out_data_coh_msg;
          reg.addr      := llc_rsp_out_data_addr;
          reg.line      := llc_rsp_out_data_line;
          reg.word_mask := llc_rsp_out_data_word_mask;

          dest_init := to_integer(unsigned(llc_rsp_out_data_req_id));
          dest_x    := cache_x(dest_init);
          dest_y    := cache_y(dest_init);

          reserved := std_logic_vector(resize(unsigned(
                                                       llc_rsp_out_data_invack_cnt), RESERVED_WIDTH));

          -- do not send word mask when spandex is disabled to enable larger cache lines
          if (USE_SPANDEX /= 0) then
            reserved(RESERVED_WIDTH - 1 downto RESERVED_WIDTH - WORDS_PER_LINE) := reg.word_mask;
          end if;

          if (USE_SPANDEX = 0) then
            -- Set ESP legacy coherence message types
            mix_msg := '1' & reg.coh_msg;
          else
            -- Use Spandex coherence message types
            mix_msg := '0' & reg.coh_msg;
          end if;

          if (coherence_rsp_snd_full = '0') then
            coherence_rsp_snd_wrreq   <= '1';
            coherence_rsp_snd_data_in <= create_header(COH_NOC_FLIT_SIZE, local_y, local_x, dest_y, dest_x,
                                                       mix_msg, reserved);

            reg.state := send_addr;
          else
            reg.dest_x   := dest_x;
            reg.dest_y   := dest_y;
            reg.reserved := reserved;

            reg.state := send_header_stall;
          end if;
        end if;

      -- SEND HEADER STALL
      when send_header_stall =>

        if (USE_SPANDEX = 0) then
          -- Set ESP legacy coherence message types
          mix_msg := '1' & reg.coh_msg;
        else
          -- Use Spandex coherence message types
          mix_msg := '0' & reg.coh_msg;
        end if;

        if (coherence_rsp_snd_full = '0') then
          coherence_rsp_snd_wrreq   <= '1';
          coherence_rsp_snd_data_in <= create_header(COH_NOC_FLIT_SIZE, local_y, local_x, reg.dest_y, reg.dest_x,
                                                     mix_msg, reg.reserved);

          reg.state := send_addr;
        end if;

      -- SEND ADDRESS
      when send_addr =>

        if (coherence_rsp_snd_full = '0') then
          if (USE_SPANDEX = 0) then
            -- Set ESP legacy coherence message types
            mix_msg := '1' & reg.coh_msg;
          else
            -- Use Spandex coherence message types
            mix_msg := '0' & reg.coh_msg;
          end if;

          case mix_msg is

            when RSP_DATA | RSP_EDATA | RSP_S | RSP_Odata | RSP_RVK_O | RSP_WTdata | RSP_V =>

              coherence_rsp_snd_wrreq                                                                    <= '1';
              coherence_rsp_snd_data_in(COH_NOC_FLIT_SIZE - 1 downto COH_NOC_FLIT_SIZE - PREAMBLE_WIDTH) <= PREAMBLE_BODY;
              coherence_rsp_snd_data_in(GLOB_PHYS_ADDR_BITS - 1 downto 0)                                <= reg.addr & EMPTY_OFFSET;
              reg.state                                                                                  := send_data;
              reg.word_cnt                                                                               := 0;

            when others =>

              -- RSP_INV_ACK

              coherence_rsp_snd_wrreq                                                                    <= '1';
              coherence_rsp_snd_data_in(COH_NOC_FLIT_SIZE - 1 downto COH_NOC_FLIT_SIZE - PREAMBLE_WIDTH) <= PREAMBLE_TAIL;
              coherence_rsp_snd_data_in(GLOB_PHYS_ADDR_BITS - 1 downto 0)                                <= reg.addr & EMPTY_OFFSET;
              reg.state                                                                                  := send_header;

          end case;

        end if;

      -- SEND DATA
      when send_data =>

        if (coherence_rsp_snd_full = '0') then
          coherence_rsp_snd_wrreq <= '1';

          if (reg.word_cnt = BITS_PER_LINE / COH_NOC_WIDTH - 1) then
            coherence_rsp_snd_data_in <= PREAMBLE_TAIL & read_coh_noc_word(reg.line, reg.word_cnt);

            reg.state := send_header;
          else
            coherence_rsp_snd_data_in <= PREAMBLE_BODY & read_coh_noc_word(reg.line, reg.word_cnt);

            reg.word_cnt := reg.word_cnt + 1;
          end if;
        end if;

    end case;

    rsp_out_reg_next <= reg;

  end process fsm_rsp_out;

  -------------------------------------------------------------------------------
  -- FSM: Responses to NoC (to DMA controllers only)
  -------------------------------------------------------------------------------
  dma_fsm_rsp_out : process (dma_rsp_out_reg, dma_snd_full,
                             llc_dma_rsp_out_valid, llc_dma_rsp_out_data_coh_msg, llc_dma_rsp_out_data_addr,
                             llc_dma_rsp_out_data_line, llc_dma_rsp_out_data_invack_cnt, llc_dma_rsp_out_data_word_offset,
                             llc_dma_rsp_out_data_req_id, llc_dma_rsp_out_data_dest_id,
                             local_y, local_x) is

    variable reg       : dma_rsp_out_reg_type;
    variable dest_init : integer;
    variable dest_x    : local_yx;
    variable dest_y    : local_yx;
    variable preamble  : noc_preamble_type;
    variable last_lv   : std_logic_vector(DMA_WORD_OFFSET_BITS - 1 downto 0);
    variable last      : integer range 0 to WORDS_PER_LINE - 1;
    variable mix_msg   : mix_msg_t;

  begin                                                                                                                            -- process dma_fsm_rsp_out

    -- initialize variables
    reg         := dma_rsp_out_reg;
    reg.asserts := (others => '0');

    last    := WORDS_PER_LINE - 1;
    last_lv := std_logic_vector(to_unsigned(last, DMA_WORD_OFFSET_BITS));

    dest_init := 0;
    dest_x    := (others => '0');
    dest_y    := (others => '0');

    -- initialize signals toward cache (receive from cache)
    llc_dma_rsp_out_ready <= '0';

    -- initialize signals toward noc
    dma_snd_wrreq   <= '0';
    dma_snd_data_in <= (others => '0');

    case reg.state is

      -- SEND HEADER
      when send_header =>

        llc_dma_rsp_out_ready <= '1';

        if (llc_dma_rsp_out_valid = '1') then
          reg.coh_msg := llc_dma_rsp_out_data_coh_msg;
          reg.addr    := llc_dma_rsp_out_data_addr;
          reg.line    := llc_dma_rsp_out_data_line;
          -- invack_cnt(0) => DMA read last
          -- invack_cnt(WORD_OFFSET_BITS downto 1) => valid word count
          reg.invack_cnt := llc_dma_rsp_out_data_invack_cnt;
          reg.woffset    := llc_dma_rsp_out_data_word_offset;
          reg.word_cnt   := to_integer(unsigned(reg.woffset)) / dma_words;

          if (llc_dma_rsp_out_data_req_id >= "0") then
            dest_init := to_integer(unsigned(llc_dma_rsp_out_data_req_id));
            if (dest_init >= 0) then
              dest_x := dma_x(dest_init);
              dest_y := dma_y(dest_init);
            end if;
          end if;

          if (DMA_NOC_WIDTH /= 32 and dest_init = eth_dma_id) then
            reg.dma32     := '1';
            reg.dma32_cnt := to_integer(unsigned(reg.woffset)) mod dma_words;
          else
            reg.dma32 := '0';
          end if;

          if (USE_SPANDEX = 0) then
            -- Set ESP legacy coherence message types
            mix_msg := '1' & reg.coh_msg;
          else
            -- Use Spandex coherence message types
            mix_msg := '0' & reg.coh_msg;
          end if;

          if CFG_CACHE_DMA_FENCE /= 0 and
             ((USE_SPANDEX = 0 and reg.coh_msg(1 downto 0) = LLC_DMA_FENCE_ACK) or
              (USE_SPANDEX /= 0 and reg.coh_msg = LLC_DMA_FENCE_ACK_SPDX)) then
            -- Consume invalid core IDs without emitting to an unassigned default XY.
            if routable_dma_ids(dest_init) = '1' then
              llc_dma_rsp_out_ready <= not dma_snd_full;
              dma_snd_wrreq <= not dma_snd_full;
              dma_snd_data_in <= create_header(DMA_NOC_FLIT_SIZE, local_y, local_x, dest_y,
                                               dest_x, DMA_FENCE_ACK, (others => '0'));
              dma_snd_data_in(DMA_NOC_FLIT_SIZE-1 downto DMA_NOC_FLIT_SIZE-PREAMBLE_WIDTH) <= PREAMBLE_1FLIT;
            end if;
          elsif dma_snd_full = '0' then
            dma_snd_wrreq   <= '1';
            dma_snd_data_in <= create_header(DMA_NOC_FLIT_SIZE, local_y, local_x, dest_y,
                                             dest_x, mix_msg, (others => '0'));

            reg.state := send_data_dma;
          else
            reg.dest_x := dest_x;
            reg.dest_y := dest_y;

            reg.state := send_header_dma_stall;
          end if;
        end if;

      -- SEND HEADER DMA STALL
      when send_header_dma_stall =>

        if (USE_SPANDEX = 0) then
          -- Set ESP legacy coherence message types
          mix_msg := '1' & reg.coh_msg;
        else
          -- Use Spandex coherence message types
          mix_msg := '0' & reg.coh_msg;
        end if;

        if (dma_snd_full = '0') then
          dma_snd_wrreq   <= '1';
          dma_snd_data_in <= create_header(DMA_NOC_FLIT_SIZE, local_y, local_x, reg.dest_y, reg.dest_x, mix_msg, (others => '0'));

          reg.state := send_data_dma;
        end if;

      -- SEND DATA DMA
      when send_data_dma =>

        last_lv := reg.woffset + reg.invack_cnt(DMA_WORD_OFFSET_BITS downto 1);
        last    := to_integer(unsigned(last_lv)) / dma_words;

        if (reg.invack_cnt(0) = '1' and reg.word_cnt = last and ((reg.dma32 = '0') or (reg.dma32_cnt = to_integer(unsigned(last_lv)) mod dma_words))) then
          preamble := PREAMBLE_TAIL;
        else
          preamble := PREAMBLE_BODY;
        end if;

        if (reg.dma32 = '1') then
          dma_snd_data_in <= preamble & read_word32(reg.line, reg.word_cnt, reg.dma32_cnt);
        else
          dma_snd_data_in <= preamble & read_dma_noc_word(reg.line, reg.word_cnt);
        end if;

        if (dma_snd_full = '0') then
          if (reg.word_cnt = last) then
            dma_snd_wrreq <= not reg.stall;                                                                                        -- send last word from this cache line

            -- A 32-bit requester may finish in any subword of a NoC flit.
            if (preamble = PREAMBLE_TAIL) then
              reg.dma32_cnt := 0;
            elsif (reg.dma32 /= '0') then
              reg.dma32_cnt := (reg.dma32_cnt + 1) mod dma_words;
            end if;

            if (reg.dma32_cnt = 0) then
              reg.word_cnt := 0;

              if (reg.invack_cnt(0) = '0') then
                llc_dma_rsp_out_ready <= '1';                                                                                      -- get new line from cache

                if (llc_dma_rsp_out_valid = '1') then
                  reg.line       := llc_dma_rsp_out_data_line;
                  reg.invack_cnt := llc_dma_rsp_out_data_invack_cnt;
                  reg.woffset    := llc_dma_rsp_out_data_word_offset;
                  reg.stall      := '0';
                else
                  reg.stall := '1';
                end if;
              else
                reg.state := send_header;                                                                                          -- DMA read done
                reg.stall := '0';
              end if;
            end if;
          else                                                                                                                     -- reg.word_cnt /= last
            if (reg.stall = '1') then
              llc_dma_rsp_out_ready <= '1';                                                                                        -- get new line from cache

              if (llc_dma_rsp_out_valid = '1') then
                reg.line       := llc_dma_rsp_out_data_line;
                reg.invack_cnt := llc_dma_rsp_out_data_invack_cnt;
                reg.woffset    := llc_dma_rsp_out_data_word_offset;
                reg.stall      := '0';
              end if;
            else
              dma_snd_wrreq <= '1';                                                                                                -- send current word from this cache line

              if (reg.dma32 /= '0') then
                reg.dma32_cnt := (reg.dma32_cnt + 1) mod dma_words;
              end if;

              if (reg.dma32_cnt = 0) then
                reg.word_cnt := reg.word_cnt + 1;
              end if;
            end if;
          end if;
        end if;

    end case;

    dma_rsp_out_reg_next <= reg;

  end process dma_fsm_rsp_out;

  -------------------------------------------------------------------------------
  -- Instantiations
  -------------------------------------------------------------------------------

  -- instantiation of llc cache on cpu tile

  llc_gen : if USE_SPANDEX = 0 generate

    llc_cache_i : component llc
      generic map (
        use_rtl => CFG_CACHE_RTL,
        sets    => sets,
        ways    => ways
      )
      port map (
        clk => clk,
        rst => rst,

        llc_rst_tb_valid      => llc_flush_resetn_req,
        llc_rst_tb_data       => llc_flush_resetn,
        llc_rst_tb_ready      => llc_flush_resetn_ack,
        llc_rst_tb_done_valid => llc_flush_resetn_done,
        llc_rst_tb_done_data  => open,
        llc_rst_tb_done_ready => std_logic' ('1'),

        -- NoC to cache
        llc_req_in_ready            => llc_req_in_ready,
        llc_req_in_valid            => llc_req_in_valid,
        llc_req_in_data_coh_msg     => llc_req_in_data_coh_msg(2 downto 0),
        llc_req_in_data_hprot       => llc_req_in_data_hprot,
        llc_req_in_data_addr        => llc_req_in_data_addr,
        llc_req_in_data_line        => llc_req_in_data_line,
        llc_req_in_data_req_id      => llc_req_in_data_req_id,
        llc_req_in_data_word_offset => llc_req_in_data_word_offset,
        llc_req_in_data_valid_words => llc_req_in_data_valid_words,

        llc_dma_req_in_ready            => llc_dma_req_in_ready,
        llc_dma_req_in_valid            => llc_dma_req_in_valid,
        llc_dma_req_in_data_coh_msg     => llc_dma_req_in_data_coh_msg(2 downto 0),
        llc_dma_req_in_data_hprot       => llc_dma_req_in_data_hprot,
        llc_dma_req_in_data_addr        => llc_dma_req_in_data_addr,
        llc_dma_req_in_data_line        => llc_dma_req_in_data_line,
        llc_dma_req_in_data_req_id      => llc_dma_req_in_data_req_id,
        llc_dma_req_in_data_word_offset => llc_dma_req_in_data_word_offset,
        llc_dma_req_in_data_valid_words => llc_dma_req_in_data_valid_words,

        llc_rsp_in_ready        => llc_rsp_in_ready,
        llc_rsp_in_valid        => llc_rsp_in_valid,
        llc_rsp_in_data_coh_msg => llc_rsp_in_data_coh_msg(1 downto 0),
        llc_rsp_in_data_addr    => llc_rsp_in_data_addr,
        llc_rsp_in_data_line    => llc_rsp_in_data_line,
        llc_rsp_in_data_req_id  => llc_rsp_in_data_req_id,

        -- cache to NoC
        llc_rsp_out_ready            => llc_rsp_out_ready,
        llc_rsp_out_valid            => llc_rsp_out_valid,
        llc_rsp_out_data_coh_msg     => llc_rsp_out_data_coh_msg(1 downto 0),
        llc_rsp_out_data_addr        => llc_rsp_out_data_addr,
        llc_rsp_out_data_line        => llc_rsp_out_data_line,
        llc_rsp_out_data_invack_cnt  => llc_rsp_out_data_invack_cnt,
        llc_rsp_out_data_req_id      => llc_rsp_out_data_req_id,
        llc_rsp_out_data_dest_id     => llc_rsp_out_data_dest_id,
        llc_rsp_out_data_word_offset => llc_rsp_out_data_word_offset,

        llc_dma_rsp_out_ready            => llc_dma_rsp_out_ready,
        llc_dma_rsp_out_valid            => llc_dma_rsp_out_valid,
        llc_dma_rsp_out_data_coh_msg     => llc_dma_rsp_out_data_coh_msg(1 downto 0),
        llc_dma_rsp_out_data_addr        => llc_dma_rsp_out_data_addr,
        llc_dma_rsp_out_data_line        => llc_dma_rsp_out_data_line,
        llc_dma_rsp_out_data_invack_cnt  => llc_dma_rsp_out_data_invack_cnt,
        llc_dma_rsp_out_data_req_id      => llc_dma_rsp_out_data_req_id,
        llc_dma_rsp_out_data_dest_id     => llc_dma_rsp_out_data_dest_id,
        llc_dma_rsp_out_data_word_offset => llc_dma_rsp_out_data_word_offset,

        llc_fwd_out_ready        => llc_fwd_out_ready,
        llc_fwd_out_valid        => llc_fwd_out_valid,
        llc_fwd_out_data_coh_msg => llc_fwd_out_data_coh_msg(2 downto 0),
        llc_fwd_out_data_addr    => llc_fwd_out_data_addr,
        llc_fwd_out_data_req_id  => llc_fwd_out_data_req_id,
        llc_fwd_out_data_dest_id => llc_fwd_out_data_dest_id,

        -- AHB to cache
        llc_mem_rsp_ready     => llc_mem_rsp_ready,
        llc_mem_rsp_valid     => llc_mem_rsp_valid,
        llc_mem_rsp_data_line => llc_mem_rsp_data_line,

        -- cache to AHB
        llc_mem_req_ready       => llc_mem_req_ready,
        llc_mem_req_valid       => llc_mem_req_valid,
        llc_mem_req_data_hwrite => llc_mem_req_data_hwrite,
        llc_mem_req_data_hsize  => llc_mem_req_data_hsize,
        llc_mem_req_data_hprot  => llc_mem_req_data_hprot,
        llc_mem_req_data_addr   => llc_mem_req_data_addr,
        llc_mem_req_data_line   => llc_mem_req_data_line,

        -- statistics
        llc_stats_ready => llc_stats_ready,
        llc_stats_valid => llc_stats_valid,
        llc_stats_data  => llc_stats_data
      );

    -- ESP (USE_SPANDEX = 0) cache coherence messages begin with "110" on the NoC
    -- We append the additional '1' in the FSM based on USE_SPANDEX
    llc_rsp_out_data_coh_msg(COH_MSG_TYPE_WIDTH - 1 downto COH_MSG_TYPE_WIDTH - 2)     <= "10";
    llc_dma_rsp_out_data_coh_msg(COH_MSG_TYPE_WIDTH - 1 downto COH_MSG_TYPE_WIDTH - 2) <= "10";
    llc_fwd_out_data_coh_msg(MIX_MSG_TYPE_WIDTH - 1 downto MIX_MSG_TYPE_WIDTH - 2)     <= "11";

    -- Spandex concatenates hprot with a word mask to forward writes of
    -- granularity smaller than a cache line to the next levels of hierarchy.
    -- When USE_SPANDEX is set to zero, word_mask is ignored, but we set all
    -- bits to '1' to indicate that the entire line is going to be written.
    llc_rsp_out_data_word_mask     <= (others => '1');
    llc_dma_rsp_out_data_word_mask <= (others => '1');
    llc_fwd_out_data_word_mask     <= (others => '1');

    -- Spandex sends data responses on the FWD plane
    -- Set fwd_out_data_line to when USE_SPANDEX is 0
    llc_fwd_out_data_line <= (others => '0');

  end generate llc_gen;

  llc_spandex_gen : if USE_SPANDEX = 1 generate

    llc_cache_i : component llc_spandex
      generic map (
        use_rtl => CFG_CACHE_RTL,
        sets    => sets,
        ways    => ways
      )
      port map (
        clk => clk,
        rst => rst,

        llc_rst_tb_valid      => llc_flush_resetn_req,
        llc_rst_tb_data       => llc_flush_resetn,
        llc_rst_tb_ready      => llc_flush_resetn_ack,
        llc_rst_tb_done_valid => llc_flush_resetn_done,
        llc_rst_tb_done_data  => open,
        llc_rst_tb_done_ready => std_logic' ('1'),

        -- NoC to cache
        llc_req_in_ready            => llc_req_in_ready,
        llc_req_in_valid            => llc_req_in_valid,
        llc_req_in_data_coh_msg     => llc_req_in_data_coh_msg,
        llc_req_in_data_hprot       => llc_req_in_data_hprot,
        llc_req_in_data_addr        => llc_req_in_data_addr,
        llc_req_in_data_line        => llc_req_in_data_line,
        llc_req_in_data_word_mask   => llc_req_in_data_word_mask,
        llc_req_in_data_req_id      => llc_req_in_data_req_id,
        llc_req_in_data_word_offset => llc_req_in_data_word_offset,
        llc_req_in_data_valid_words => llc_req_in_data_valid_words,

        llc_dma_req_in_ready            => llc_dma_req_in_ready,
        llc_dma_req_in_valid            => llc_dma_req_in_valid,
        llc_dma_req_in_data_coh_msg     => llc_dma_req_in_data_coh_msg,
        llc_dma_req_in_data_hprot       => llc_dma_req_in_data_hprot,
        llc_dma_req_in_data_addr        => llc_dma_req_in_data_addr,
        llc_dma_req_in_data_line        => llc_dma_req_in_data_line,
        llc_dma_req_in_data_req_id      => llc_dma_req_in_data_req_id,
        llc_dma_req_in_data_word_offset => llc_dma_req_in_data_word_offset,
        llc_dma_req_in_data_valid_words => llc_dma_req_in_data_valid_words,
        -- DMA uses the offset/count fields for subword writes.
        llc_dma_req_in_data_word_mask   => (others => '0'),

        llc_rsp_in_ready          => llc_rsp_in_ready,
        llc_rsp_in_valid          => llc_rsp_in_valid,
        llc_rsp_in_data_coh_msg   => llc_rsp_in_data_coh_msg,
        llc_rsp_in_data_addr      => llc_rsp_in_data_addr,
        llc_rsp_in_data_line      => llc_rsp_in_data_line,
        llc_rsp_in_data_word_mask => llc_rsp_in_data_word_mask,
        llc_rsp_in_data_req_id    => llc_rsp_in_data_req_id,

        -- cache to NoC
        llc_rsp_out_ready            => llc_rsp_out_ready,
        llc_rsp_out_valid            => llc_rsp_out_valid,
        llc_rsp_out_data_coh_msg     => llc_rsp_out_data_coh_msg,
        llc_rsp_out_data_addr        => llc_rsp_out_data_addr,
        llc_rsp_out_data_line        => llc_rsp_out_data_line,
        llc_rsp_out_data_word_mask   => llc_rsp_out_data_word_mask,
        llc_rsp_out_data_invack_cnt  => llc_rsp_out_data_invack_cnt,
        llc_rsp_out_data_req_id      => llc_rsp_out_data_req_id,
        llc_rsp_out_data_dest_id     => llc_rsp_out_data_dest_id,
        llc_rsp_out_data_word_offset => llc_rsp_out_data_word_offset,

        llc_dma_rsp_out_ready            => llc_dma_rsp_out_ready,
        llc_dma_rsp_out_valid            => llc_dma_rsp_out_valid,
        llc_dma_rsp_out_data_coh_msg     => llc_dma_rsp_out_data_coh_msg,
        llc_dma_rsp_out_data_addr        => llc_dma_rsp_out_data_addr,
        llc_dma_rsp_out_data_line        => llc_dma_rsp_out_data_line,
        llc_dma_rsp_out_data_invack_cnt  => llc_dma_rsp_out_data_invack_cnt,
        llc_dma_rsp_out_data_req_id      => llc_dma_rsp_out_data_req_id,
        llc_dma_rsp_out_data_dest_id     => llc_dma_rsp_out_data_dest_id,
        llc_dma_rsp_out_data_word_offset => llc_dma_rsp_out_data_word_offset,
        llc_dma_rsp_out_data_word_mask   => llc_dma_rsp_out_data_word_mask,

        llc_fwd_out_ready          => llc_fwd_out_ready,
        llc_fwd_out_valid          => llc_fwd_out_valid,
        llc_fwd_out_data_coh_msg   => llc_fwd_out_data_coh_msg,
        llc_fwd_out_data_addr      => llc_fwd_out_data_addr,
        llc_fwd_out_data_req_id    => llc_fwd_out_data_req_id,
        llc_fwd_out_data_dest_id   => llc_fwd_out_data_dest_id,
        llc_fwd_out_data_word_mask => llc_fwd_out_data_word_mask,
        llc_fwd_out_data_line      => llc_fwd_out_data_line,

        -- AHB to cache
        llc_mem_rsp_ready     => llc_mem_rsp_ready,
        llc_mem_rsp_valid     => llc_mem_rsp_valid,
        llc_mem_rsp_data_line => llc_mem_rsp_data_line,

        -- cache to AHB
        llc_mem_req_ready       => llc_mem_req_ready,
        llc_mem_req_valid       => llc_mem_req_valid,
        llc_mem_req_data_hwrite => llc_mem_req_data_hwrite,
        llc_mem_req_data_hsize  => llc_mem_req_data_hsize,
        llc_mem_req_data_hprot  => llc_mem_req_data_hprot,
        llc_mem_req_data_addr   => llc_mem_req_data_addr,
        llc_mem_req_data_line   => llc_mem_req_data_line,

        -- statistics
        llc_stats_ready => llc_stats_ready,
        llc_stats_valid => llc_stats_valid,
        llc_stats_data  => llc_stats_data
      );

  end generate llc_spandex_gen;

  -------------------------------------------------------------------------------
  -- Debug
  -------------------------------------------------------------------------------

  axim_reg_state <= axim_reg.state;
  fwd_out_state  <= fwd_out_reg.state;
  rsp_out_state  <= rsp_out_reg.state;
  req_in_state   <= req_in_reg.state;
  rsp_in_state   <= rsp_in_reg.state;

  ahbm_asserts <= axim_reg.asserts;

-- led_wrapper_asserts <= or_reduce(ahbm_reg.asserts);

end architecture rtl;
