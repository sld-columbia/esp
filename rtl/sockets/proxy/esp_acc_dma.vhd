-- Copyright (c) 2011-2026 Columbia University, System Level Design Group
-- SPDX-License-Identifier: Apache-2.0

-------------------------------------------------------------------------------
-- ESP Accelerator DMA
--
-- The accelerators communicate with memory by issuing DMA requests. This module
-- serves DMA requests by issuing burst transactions over the NoC. Address
-- translation is performed thorugh a dedicated accelerator TLB
--
-- Note that the accelerator interface limits the accelerator virtual memory to
-- at most 4 GB. Therefore, accelerators can process up to 4 GB of data on a
-- single invocation.
--
-- NoC transactions can be non coherent DMA bursts that bypass the cache
-- hierarchy, LLC-coherent DMA bursts, or memory access requests that comply
-- with the MESI coherence protocol. The type of transaction is set at run time
-- by configuring bankreg[COHERENCE_REG]. The fully-coherent model requires a
-- private L2 cache to be instantiated through the ESP SoC generator.
-------------------------------------------------------------------------------

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

--pragma translate_off
use STD.textio.all;
use ieee.std_logic_textio.all;
--pragma translate_on

use work.esp_global.all;

use work.amba.all;
use work.stdlib.all;
use work.sld_devices.all;
use work.devices.all;

use work.gencomp.all;
use work.genacc.all;

use work.monitor_pkg.all;
use work.nocpackage.all;
use work.cachepackage.all;
use work.tile.all;

use work.esp_acc_regmap.all;

entity esp_acc_dma is
  generic (
    tech               : integer                              := virtex7;
    mem_num            : integer                              := 1;
    mem_info           : tile_mem_info_vector(0 to CFG_NMEM_TILE + CFG_NSLM_TILE + CFG_NSLMDDR_TILE);
    io_y               : local_yx;
    io_x               : local_yx;
    pindex             : integer                              := 0;
    revision           : integer                              := 0;
    devid              : devid_t                              := 16#001#;
    available_reg_mask : std_logic_vector(0 to MAXREGNUM - 1) := (others => '1');
    rdonly_reg_mask    : std_logic_vector(0 to MAXREGNUM - 1) := (others => '0');
    exp_registers      : integer range 0 to 1                 := 0;  -- Not implemented
    scatter_gather     : integer range 0 to 1                 := 1;
    has_l2             : integer range 0 to 1                 := 1;
    tlb_entries        : integer                              := 256;
    disjoint_dma       : boolean                              := false;
    split_dma_issue    : boolean                              := false;
    disjoint_read_depth : integer range 1 to 2                := 1;
    disjoint_write_depth : integer range 1 to 2               := 1;
    independent_p2p_write : boolean                          := true);
  port (
    rst           : in  std_ulogic;
    clk           : in  std_ulogic;
    local_y       : in  local_yx;
    local_x       : in  local_yx;
    paddr         : in  integer range 0 to 4095;
    pmask         : in  integer range 0 to 4095;
    pirq          : in  integer range 0 to NAHBIRQ - 1;
    -- APB interface
    apbi          : in  apb_slv_in_type;
    apbo          : out apb_slv_out_type;
    -- Accelerator interface
    bank          : out bank_type(0 to MAXREGNUM - 1);
    bankdef       : in  bank_type(0 to MAXREGNUM - 1);
    acc_rst       : out std_ulogic;
    conf_done     : out std_ulogic;
    rd_request    : in  std_ulogic;
    rd_index      : in  std_logic_vector(31 downto 0);
    rd_length     : in  std_logic_vector(31 downto 0);
    rd_size       : in  std_logic_vector(2 downto 0);
    rd_source     : in  std_logic_vector(5 downto 0);
    rd_tag_in     : in  std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
    rd_grant      : out std_ulogic;
    bufdin_ready  : in  std_ulogic;
    bufdin_data   : out std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
    bufdin_valid  : out std_ulogic;
    bufdin_tag    : out std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
    bufdin_last   : out std_ulogic;
    wr_request    : in  std_ulogic;
    wr_index      : in  std_logic_vector(31 downto 0);
    wr_length     : in  std_logic_vector(31 downto 0);
    wr_size       : in  std_logic_vector(2 downto 0);
    wr_ndests     : in  std_logic_vector(5 downto 0);
    wr_grant      : out std_ulogic;
    bufdout_ready : out std_ulogic;
    bufdout_data  : in  std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
    bufdout_valid : in  std_ulogic;
    acc_done      : in  std_ulogic;
    flush         : out std_ulogic;
    acc_flush_done: in  std_ulogic;
    --Monitor signals
    mon_dvfs      : out monitor_dvfs_type;
	--Direct output of tile status
	acc_activity  : out std_ulogic;

    -- Coherent requests parallel control
    coherent_dma_read    : out std_ulogic;
    coherent_dma_write   : out std_ulogic;
    coherent_dma_length  : out addr_t;
    coherent_dma_address : out addr_t;
    coherent_dma_ready   : in  std_ulogic;
    -- NoC6->tile
    llc_coherent_dma_rcv_rdreq          : out std_ulogic;
    llc_coherent_dma_rcv_data_out       : in  dma_noc_flit_type;
    llc_coherent_dma_rcv_empty          : in  std_ulogic;
    -- tile->NoC4
    llc_coherent_dma_snd_wrreq          : out std_ulogic;
    llc_coherent_dma_snd_data_in        : out dma_noc_flit_type;
    llc_coherent_dma_snd_full           : in  std_ulogic;
    -- NoC4->tile
    dma_rcv_rdreq                       : out std_ulogic;
    dma_rcv_data_out                    : in  dma_noc_flit_type;
    dma_rcv_empty                       : in  std_ulogic;
    -- tile->NoC6
    dma_snd_wrreq                       : out std_ulogic;
    dma_snd_data_in                     : out dma_noc_flit_type;
    dma_snd_full                        : in  std_ulogic;
    -- tile->NoC5
    interrupt_wrreq                     : out std_ulogic;
    interrupt_data_in                   : out misc_noc_flit_type;
    interrupt_full                      : in  std_ulogic);

end esp_acc_dma;

architecture rtl of esp_acc_dma is


  -- Descriptor slots for accelerators that opt into disjoint DMA.
  -- The transmitter borrows the existing TLB for one fragment at a time.
  type dma_descriptor is record
    valid     : std_ulogic;
    index     : unsigned(31 downto 0);
    remaining : unsigned(31 downto 0);
    size      : std_logic_vector(2 downto 0);
  end record;
  constant empty_descriptor : dma_descriptor :=
    ('0', (others => '0'), (others => '0'), (others => '0'));
  constant SPLIT_ISSUE_ENABLED : boolean := disjoint_dma and split_dma_issue;
  constant QUEUED_READS : boolean := disjoint_dma and disjoint_read_depth = 2;
  signal any_reads, read_space, read_eligible, capture_read, capture_write : std_ulogic;
  constant QUEUED_WRITES : boolean := disjoint_dma and disjoint_write_depth = 2;
  signal waiting_write : dma_descriptor;
  signal write_space, final_write_beat : std_ulogic;
  signal fragment_units : unsigned(31 downto 0);
  signal slot_wire_id : dma_tran_id_type;
  signal queue_valid, queue_last, queue_rx_pop : std_ulogic;
  signal queue_data : std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
  signal queue_tag : std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
  type read_issue_state is (ri_idle, ri_translate, ri_header, ri_address, ri_length, ri_private);
  type write_issue_state is (wi_idle, wi_translate, wi_header, wi_address, wi_length, wi_private, wi_data);
  signal read_issue, next_read_issue : read_issue_state;
  signal write_issue, next_write_issue : write_issue_state;
  signal release_translation : std_ulogic;
  type disjoint_reply_state is (no_reply, expect_header, deliver_data);
  signal read_desc, write_desc : dma_descriptor;
  signal read_tag : std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
  signal read_reply : disjoint_reply_state;
  signal disjoint_busy, disjoint_mode, plain_requests : std_ulogic;
  signal accept_read, accept_write, prefer_write : std_ulogic;
  signal read_sent, read_retired, write_retired : std_ulogic;
  signal issue_read, issue_write, legacy_rd_grant, legacy_wr_grant : std_ulogic;

  -- A long write may occupy the shared request FIFO only until the next
  -- packet boundary. Limit that interval even for physically contiguous DMA.
  constant DISJOINT_PACKET_FLITS : positive := 256;
  -- The LLC may block new requests until its entire DMA reply drains.
  -- Reserve space for one complete coherent read fragment at issue.
  constant LLC_READ_FLITS : positive := 16;
  signal llc_read, buffered_pop, buffered_valid : std_ulogic;
  signal buffered_data : dma_noc_flit_type;
  function packet_units(remaining : unsigned(31 downto 0);
                        max_flits : positive := DISJOINT_PACKET_FLITS) return std_logic_vector is
    variable limit : positive := max_flits;
  begin
    if scatter_gather = 0 then
      limit := max_flits * (DMA_NOC_WIDTH / 32);
    end if;
    if remaining > limit then
      return std_logic_vector(to_unsigned(limit, 32));
    end if;
    return std_logic_vector(remaining);
  end function;

  signal read_length : std_logic_vector(31 downto 0);

  -- plug & play info
  signal pconfig : apb_config_type;
  constant hprot : std_logic_vector(7 downto 0) := "00000011";

  constant len_pad : std_logic_vector(GLOB_BYTE_OFFSET_BITS - 1 downto 0) := (others => '0');
  constant WORDS_PER_FLIT : integer := DMA_NOC_WIDTH / ARCH_BITS;
  constant WPF_BITS : integer := ncpu_log(WORDS_PER_FLIT);

  constant dma_words : integer := DMA_NOC_WIDTH / ARCH_BITS;
  constant dma_word_bits : integer := ncpu_log(dma_words);
  constant dma_word_pad : std_logic_vector(dma_word_bits - 1 downto 0) := (others => '0');

  constant YX_REG_ENTRIES : integer := 36;

  -- Fix endianness
  function fix_endian (
    din : std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
    sz  : std_logic_vector(2 downto 0))
  return std_logic_vector is
    variable dout : std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
  begin
    -- If architecture is little endian, then return data as is
    if GLOB_CPU_RISCV = 1 then
      dout := din;
    else
      for j in 0 to (DMA_NOC_WIDTH / ARCH_BITS) - 1 loop
        case sz is
          when HSIZE_WORD =>
            for i in 0 to (ARCH_BITS / 32) - 1 loop
              dout(32 * (i + 1) - 1 + ARCH_BITS * j downto 32 * i + ARCH_BITS * j) := din(ARCH_BITS - 32 * i - 1 + ARCH_BITS * j downto ARCH_BITS - 32 * (i + 1) + ARCH_BITS * j);
            end loop;

          when HSIZE_HWORD =>
            for i in 0 to (ARCH_BITS / 16) - 1 loop
              dout(16 * (i + 1) - 1 + ARCH_BITS * j downto 16 * i + ARCH_BITS * j) := din(ARCH_BITS - 16 * i - 1 + ARCH_BITS * j downto ARCH_BITS - 16 * (i + 1) + ARCH_BITS * j);
            end loop;

          when HSIZE_BYTE =>
            for i in 0 to (ARCH_BITS / 8) - 1 loop
              dout(8 * (i + 1) - 1 + ARCH_BITS * j downto 8 * i + ARCH_BITS * j) := din(ARCH_BITS - 8 * i - 1 + ARCH_BITS * j downto ARCH_BITS - 8 * (i + 1) + ARCH_BITS * j);
            end loop;

          when others =>
            dout(ARCH_BITS * (j + 1) - 1 downto ARCH_BITS * j) := din(ARCH_BITS * (j + 1) - 1 downto ARCH_BITS * j);
        end case;
      end loop;
    end if;
    return dout;
  end fix_endian;

  -- Register bank
  signal bankreg   : bank_type(0 to MAXREGNUM - 1);
  signal bankin    : bank_type(0 to MAXREGNUM - 1);
  signal sample    : std_logic_vector(0 to MAXREGNUM - 1);
  signal readdata  : std_logic_vector(31 downto 0);

  -- Coherence
  signal coherence : integer range 0 to ACC_COH_FULL;
  signal coherence_tmp : integer range 0 to ACC_COH_FULL;

  -- P2P
  signal p2p_src_index_r      : integer range 0 to 2;
  signal p2p_src_index_inc    : std_ulogic;
  signal p2p_dst_y            : local_yx;
  signal p2p_dst_x            : local_yx;
  signal p2p_req_rcv_rdreq    : std_ulogic;
  signal p2p_req_rcv_data_out : dma_noc_flit_type;
  signal p2p_req_rcv_empty    : std_ulogic;
  signal p2p_rsp_snd_wrreq    : std_ulogic;
  signal p2p_rsp_snd_data_in  : dma_noc_flit_type;
  signal p2p_rsp_snd_full     : std_ulogic;
  signal p2p_dst_arr_x        : yx_vec(MAX_MCAST_DESTS - 1 downto 0);
  signal p2p_dst_arr_y        : yx_vec(MAX_MCAST_DESTS - 1 downto 0);
  signal count_n_dest         : integer range 0 to MAX_MCAST_DESTS - 1;
  signal p2p_mcast_ndests     : integer range 0 to MAX_MCAST_DESTS - 1;
  signal p2p_load             : std_ulogic;
  signal p2p_store            : std_ulogic;

  -- MCAST PACKET
  signal p2p_mcast_packet     : std_ulogic;
  signal p2p_mcast_packet_size: integer range 0 to 15;
  signal p2p_mcast_depth      : std_logic_vector(3 downto 0);

  -- IRQ
  signal irq      : std_ulogic;
  signal irqset   : std_ulogic;
  type irq_fsm is (idle, pending);
  signal irq_state, irq_next : irq_fsm;

  -- NoC flit
  signal header, header_r, p2p_header_r      : dma_noc_flit_type;
  signal payload_address, payload_address_r  : dma_noc_flit_type;
  signal payload_length, payload_length_r    : dma_noc_flit_type;
  signal sample_flits                        : std_ulogic;
  signal sample_rd, sample_wr                : std_ulogic;
  signal source_r                            : integer range 0 to YX_REG_ENTRIES - 1;
  signal size_r                              : std_logic_vector(2 downto 0);
  signal irq_header_i, irq_header            : misc_noc_flit_type;
  signal irq_info                            : std_logic_vector(RESERVED_WIDTH_MISC - 1 downto 0);

  -- DMA
  type dma_fsm is (idle, request_header, request_address, request_length,
                   request_data, reply_header, reply_data, config,
                   send_header, rd_handshake, wr_handshake, wait_req_p2p,
                   running, reset, wait_for_completion, wait_flush_done, fully_coherent_request, receive_p2p_length);
  signal acc_rst_next : std_ulogic;
  signal dma_state, dma_next : dma_fsm;
  -- Tracks whether a single-cycle rd_grant pulse has already been issued
  -- in the current visit to rd_handshake. Prevents phantom grants when an
  -- accelerator re-asserts rd_request before the previous request has been
  -- dispatched (concurrent multi-outstanding mode).
  signal rd_handshaken, rd_handshaken_n : std_ulogic;
  signal wr_handshaken, wr_handshaken_n : std_ulogic;
  -- The TLB may only sample a request the FSM has GRANTED (rd/wr_handshaken
  -- covers exactly the granted-but-not-yet-dispatched window). Without this
  -- gate the TLB eagerly pre-translates the accelerator's NEXT request while
  -- a previous one is still in flight and the running-state fragment
  -- priority then dispatches it WITHOUT the ctrl handshake - the accelerator
  -- never sees a grant and deadlocks on the data channel. Deterministic in
  -- classic mode (slow blocking reply); a latent race in multiOT mode.
  signal rd_request_granted : std_ulogic;
  signal wr_request_granted : std_ulogic;
  -- Request parameters latched at the grant pulse: valid/ready-style
  -- accelerators (e.g. AXI bridges) deassert the request lines the cycle
  -- after the handshake, before the TLB samples them.
  signal rd_index_r, rd_length_r : std_logic_vector(31 downto 0);
  signal wr_index_r, wr_length_r : std_logic_vector(31 downto 0);
  signal rd_tag_r : std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
  signal status : std_logic_vector(31 downto 0);
  signal sample_status : std_ulogic;
  -- flags for when producers creates smaller bursts than consumer requests
  -- to skip the p2p request handshake on the next iteration
  signal skip_wait_p2p_req, skip_wait_p2p_req_in : std_ulogic;

  -- Internal signals muxed to output queues depending on coherence configuration
  signal dma_rcv_rdreq_int    :  std_ulogic;
  signal dma_rcv_data_out_int :  dma_noc_flit_type;
  signal tlb_wr_data :  std_logic_vector(GLOB_PHYS_ADDR_BITS - 1 downto 0);
  signal dma_rcv_empty_int    :  std_ulogic;
  signal dma_snd_wrreq_int    :  std_ulogic;
  signal dma_snd_data_in_int  :  dma_noc_flit_type;
  signal dma_snd_full_int     :  std_ulogic;

  -- DMA word count
  signal burst_count            : std_logic_vector(31 downto 0);
  signal burst_count_mcast      : std_logic_vector(3  downto 0);
  signal tlb_count              : std_logic_vector(31 downto 0);
  signal word_count             : std_logic_vector(31 downto 0);
  signal increment_burst_count  : std_ulogic;
  signal increment_burst_count_mcast : std_ulogic;
  signal increment_tlb_count    : std_ulogic;
  signal increment_word_count   : std_ulogic;
  signal clear_burst_count      : std_ulogic;
  signal clear_burst_count_mcast : std_ulogic;
  signal clear_tlb_count        : std_ulogic;
  signal clear_word_count       : std_ulogic;
  signal set_word_count         : std_ulogic;
  signal p2p_count              : std_logic_vector(31 downto 0);
  signal increment_p2p_count    : std_ulogic;
  signal clear_p2p_count        : std_ulogic;
  signal dma_tran_done          : std_ulogic;
  signal dma_tran_header_sent   : std_ulogic;
  signal dma_tran_start         : std_ulogic;
  signal dma_tran_id            : std_logic_vector(DMA_TRAN_ID_WIDTH-1 downto 0);
  signal dma_tran_done_id       : std_logic_vector(DMA_TRAN_ID_WIDTH-1 downto 0);
  signal dma_tran_id_r          : std_logic_vector(DMA_TRAN_ID_WIDTH-1 downto 0);

  -- Phase 2: accelerator tag and last-fragment from TLB
  -- Port 1: looked up by dma_tran_done_id (completing transaction)
  signal acc_tag_from_tlb       : std_logic_vector(DMA_ACC_TAG_WIDTH-1 downto 0);
  signal acc_req_last_from_tlb  : std_ulogic;
  -- Port 2: looked up by acc_tag_lookup_id (current in-flight data)
  signal acc_tag_lookup_id      : std_logic_vector(DMA_TRAN_ID_WIDTH-1 downto 0);
  signal acc_tag_lookup_result  : std_logic_vector(DMA_ACC_TAG_WIDTH-1 downto 0);
  signal acc_req_last_lookup    : std_ulogic;

  -- Response FSM (Phase 4: decoupled read response handling)
  type rsp_fsm_type is (rsp_idle, rsp_passthru, rsp_buffer, rsp_drain);
  signal rsp_state, rsp_next : rsp_fsm_type;
  signal rsp_tran_id : std_logic_vector(DMA_TRAN_ID_WIDTH - 1 downto 0);

  -- Read-only concurrency for the original socket path (esp_global,
  -- CONFIG_DMA_MAX_READS). 1 = classic single-outstanding behavior: reads
  -- are routed down the legacy blocking reply path and the response FSM,
  -- read-id FIFO and reorder buffer are constant-folded away.
  constant MAX_DMA_READS : integer := CFG_DMA_MAX_READS;
  signal ot_read_count : unsigned(DMA_TRAN_ID_WIDTH downto 0);
  signal inc_ot_read : std_ulogic;
  signal dec_ot_read : std_ulogic;

  -- Read ID FIFO (dispatch order tracking)
  type read_id_fifo_type is array (0 to MAX_DMA_READS - 1) of std_logic_vector(DMA_TRAN_ID_WIDTH - 1 downto 0);
  signal read_id_fifo : read_id_fifo_type;
  signal read_id_fifo_rd : natural range 0 to MAX_DMA_READS - 1;
  signal read_id_fifo_wr : natural range 0 to MAX_DMA_READS - 1;
  signal read_id_fifo_push : std_ulogic;
  signal read_id_fifo_pop : std_ulogic;
  -- Transfer size of each outstanding read, in dispatch order: the size of
  -- a newer request must not be applied to the data of an older one
  type read_size_fifo_type is array (0 to MAX_DMA_READS - 1) of std_logic_vector(2 downto 0);
  signal read_size_fifo : read_size_fifo_type;

  -- Reorder buffer (single-transaction depth for non-HOL responses)
  constant ROB_DEPTH : integer := DMA_ROB_DEPTH;  -- shared with the TLB fragment clamp (nocpackage)
  constant ROB_ADDR_BITS : integer := log2(DMA_ROB_DEPTH);
  type rob_data_array is array (0 to ROB_DEPTH - 1) of std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
  signal rob_data : rob_data_array;
  signal rob_wr_ptr : unsigned(ROB_ADDR_BITS - 1 downto 0);
  signal rob_rd_ptr : unsigned(ROB_ADDR_BITS - 1 downto 0);
  signal rob_complete : std_ulogic;
  signal rob_tran_id : std_logic_vector(DMA_TRAN_ID_WIDTH - 1 downto 0);
  signal rob_wr_en : std_ulogic;
  signal sample_rsp_id : std_ulogic;

  -- TLB
  signal pending_dma_read, pending_dma_write : std_ulogic;
  signal tlb_req_ready : std_ulogic;
  signal tlb_valid, tlb_clear, tlb_empty, tlb_write : std_ulogic;
  signal tlb_wr_address : std_logic_vector((log2xx(tlb_entries) -1) downto 0);
  signal dma_address : addr_t;
  signal dma_length : std_logic_vector(31 downto 0);
  signal rcv_p2p_length,rcv_p2p_length_in : std_logic_vector(31 downto 0);  --not sure if necessary

  -- Sample acc_done:
  signal pending_acc_done, clear_acc_done : std_ulogic;

  -- DVFS
  signal dma_snd_delay : std_ulogic;
  signal dma_rcv_delay : std_ulogic;
  signal read_burst : std_ulogic;
  signal write_burst : std_ulogic;
  signal noc_delay : std_ulogic;
  signal burst : std_ulogic;
  signal acc_idle : std_ulogic;


  -----------------------------------------------------------------------------
  -- De-comment signals you wish to debug
  -----------------------------------------------------------------------------
   attribute mark_debug : string;
   --attribute mark_debug of dma_rcv_rdreq_int    : signal is "true";
   --attribute mark_debug of dma_rcv_data_out_int : signal is "true";
   --attribute mark_debug of dma_rcv_empty_int    : signal is "true";
   --attribute mark_debug of dma_snd_wrreq_int    : signal is "true";
   --attribute mark_debug of dma_snd_data_in_int  : signal is "true";
   --attribute mark_debug of dma_snd_full_int     : signal is "true";
   --attribute mark_debug of apbi    : signal is "true";
   --attribute mark_debug of apbo    : signal is "true";
   --attribute mark_debug of sample    : signal is "true";
   --attribute mark_debug of readdata  : signal is "true";
   --attribute mark_debug of irq      : signal is "true";
   --attribute mark_debug of irqset   : signal is "true";
   --attribute mark_debug of irq_state: signal is "true";
   --attribute mark_debug of header                    : signal is "true";
   --attribute mark_debug of payload_address: signal is "true";
   --attribute mark_debug of payload_length    : signal is "true";
   --attribute mark_debug of sample_flits                        : signal is "true";
   --attribute mark_debug of irq_header                : signal is "true";
   --attribute mark_debug of interrupt_full            : signal is "true";
   --attribute mark_debug of interrupt_data_in         : signal is "true";
   --attribute mark_debug of interrupt_wrreq           : signal is "true";
   --attribute mark_debug of dma_state : signal is "true";
   --attribute mark_debug of status : signal is "true";
   --attribute mark_debug of sample_status : signal is "true";
   --attribute mark_debug of burst_count                : signal is "true";
   --attribute mark_debug of increment_burst_count      : signal is "true";
   --attribute mark_debug of clear_burst_count          : signal is "true";
   --attribute mark_debug of dma_tran_done        : signal is "true";
   --attribute mark_debug of dma_tran_header_sent : signal is "true";
   --attribute mark_debug of dma_tran_start       : signal is "true";
   --attribute mark_debug of pending_dma_read : signal is "true";
   --attribute mark_debug of pending_dma_write : signal is "true";
   --attribute mark_debug of tlb_valid : signal is "true";
   --attribute mark_debug of tlb_clear : signal is "true";
   --attribute mark_debug of tlb_empty : signal is "true";
   --attribute mark_debug of tlb_write : signal is "true";
   --attribute mark_debug of tlb_wr_address : signal is "true";
   --attribute mark_debug of dma_address : signal is "true";
   --attribute mark_debug of dma_length : signal is "true";
   --attribute mark_debug of llc_coherent_dma_rcv_rdreq          : signal is "true";
   --attribute mark_debug of llc_coherent_dma_rcv_data_out       : signal is "true";
   --attribute mark_debug of llc_coherent_dma_rcv_empty          : signal is "true";
   --attribute mark_debug of llc_coherent_dma_snd_wrreq          : signal is "true";
   --attribute mark_debug of llc_coherent_dma_snd_data_in        : signal is "true";
   --attribute mark_debug of llc_coherent_dma_snd_full           : signal is "true";
   --attribute mark_debug of dma_rcv_rdreq                       : signal is "true";
   --attribute mark_debug of dma_rcv_data_out                    : signal is "true";
   --attribute mark_debug of dma_rcv_empty                       : signal is "true";
   --attribute mark_debug of dma_snd_wrreq                       : signal is "true";
   --attribute mark_debug of dma_snd_data_in                     : signal is "true";
   --attribute mark_debug of dma_snd_full                        : signal is "true";
   --attribute mark_debug of pending_acc_done : signal is "true";
   --attribute mark_debug of clear_acc_done : signal is "true";
   --attribute mark_debug of dma_snd_delay : signal is "true";
   --attribute mark_debug of dma_rcv_delay : signal is "true";
   --attribute mark_debug of read_burst : signal is "true";
   --attribute mark_debug of write_burst : signal is "true";
   --attribute mark_debug of noc_delay : signal is "true";
   --attribute mark_debug of burst : signal is "true";
   --attribute mark_debug of acc_idle : signal is "true";
   --attribute mark_debug of mon_dvfs_ctrl : signal is "true";
   --attribute mark_debug of rcv_p2p_length : signal is "true";
   --attribute mark_debug of rcv_p2p_length_in : signal is "true";
   --attribute mark_debug of skip_wait_p2p_req : signal is "true";
   --attribute mark_debug of skip_wait_p2p_req_in : signal is "true";

  signal admitted_rd_request : std_ulogic;
  signal peer_request, producer_busy, producer_grant, producer_ready : std_ulogic;
  signal memory_wr_request, memory_wr_grant, memory_data_ready : std_ulogic;
  signal producer_push, producer_pop, legacy_peer_push, legacy_peer_pop : std_ulogic;
  signal producer_flit, legacy_peer_flit : dma_noc_flit_type;

begin  -- rtl

  -- The read reorder buffer holds one fragment, which covers at most two
  -- outstanding reads
  assert MAX_DMA_READS = 1 or MAX_DMA_READS = 2
    report "esp_acc_dma: CONFIG_DMA_MAX_READS must be 1 (single outstanding read) or 2"
    severity failure;

  -- A producer and an ordinary memory write share the untagged accelerator
  -- data stream. Ordinary reads use independent data and packet interfaces.
  peer_request <= '1' when independent_p2p_write and
    (bankreg(P2P_REG)(P2P_BIT_DST_IS_P2P) = '1' or unsigned(wr_ndests) /= 0) else '0';
  admitted_rd_request <= '0' when producer_busy = '1' and dma_state = running and
    (bankreg(CMD_REG)(CMD_BIT_START) = '0' or pending_acc_done = '1' or acc_done = '1') else rd_request;
  memory_wr_request <= wr_request and not peer_request and not producer_busy;
  wr_grant <= memory_wr_grant or producer_grant;
  bufdout_ready <= producer_ready when producer_busy = '1' else memory_data_ready;

  p2p_rsp_snd_wrreq <= producer_push when independent_p2p_write else legacy_peer_push;
  p2p_rsp_snd_data_in <= producer_flit when independent_p2p_write else legacy_peer_flit;
  p2p_req_rcv_rdreq <= producer_pop when independent_p2p_write else legacy_peer_pop;

  producer: if independent_p2p_write generate
    type producer_state is (available, select_peer, peer_length, first_word, buffered_word, stream);
    type lengths is array (0 to MAX_MCAST_DESTS - 1) of unsigned(31 downto 0);
    signal state : producer_state;
    signal consumer_left : lengths;
    signal descriptor_left : unsigned(31 downto 0);
    signal size : std_logic_vector(2 downto 0);
    signal last_peer, missing_peer : natural range 0 to MAX_MCAST_DESTS - 1;
    signal dest_x, dest_y : yx_vec(MAX_MCAST_DESTS - 1 downto 0);
    signal need_peer, has_credit, consumer_tail, packet_tail : std_ulogic;
    signal memory_writing : std_ulogic;
    signal packetize : std_ulogic;
    signal packet_limit, packet_index : unsigned(3 downto 0);
    signal first_data, data : std_logic_vector(DMA_NOC_WIDTH - 1 downto 0);
    signal header : dma_noc_flit_type;
  begin
    producer_busy <= '0' when state = available else '1';
    producer_grant <= wr_request and peer_request when state = available and tlb_entries /= 0
      and bankreg(STATUS_REG)(STATUS_BIT_RUN) = '1' and dma_state /= config
      and bankreg(CMD_REG)(CMD_BIT_START) = '1' and (pending_acc_done or acc_done) = '0'
      and memory_writing = '0' and pending_dma_write = '0' and write_desc.valid = '0' else '0';

    -- A legacy direct-address write can outlive its input request and TLB flags.
    process(clk, rst)
    begin
      if rst = '0' then memory_writing <= '0';
      elsif rising_edge(clk) then
        if sample_wr = '1' then memory_writing <= '1';
        elsif dma_state = running then memory_writing <= '0'; end if;
      end if;
    end process;

    -- Each multicast member supplies its own length. Close a packet when
    -- any member exhausts its credit, retaining the others for the next one.
    scan_peers: process(consumer_left, last_peer)
    begin
      need_peer <= '0';
      has_credit <= '0';
      consumer_tail <= '0';
      missing_peer <= 0;
      for i in MAX_MCAST_DESTS - 1 downto 0 loop
        if i <= last_peer then
          if consumer_left(i) = 0 then need_peer <= '1'; missing_peer <= i;
          else has_credit <= '1'; end if;
          if consumer_left(i) = 1 then consumer_tail <= '1'; end if;
        end if;
      end loop;
    end process;

    header <= create_header_mcast(DMA_NOC_FLIT_SIZE, local_y, local_x,
                dest_y(MAX_MCAST_DESTS - 2 downto 0), dest_x(MAX_MCAST_DESTS - 2 downto 0),
                dest_y(last_peer), dest_x(last_peer), last_peer, RSP_P2P);
    packet_tail <= '1' when descriptor_left = 1 or consumer_tail = '1' or
      (packetize = '1' and packet_index = packet_limit) else '0';
    data <= first_data when state = buffered_word else fix_endian(bufdout_data, size);
    producer_flit <= header when state = first_word else
                     PREAMBLE_TAIL & data when packet_tail = '1' else PREAMBLE_BODY & data;
    producer_pop <= not p2p_req_rcv_empty when (state = select_peer and need_peer = '1')
                                             or state = peer_length else '0';
    producer_ready <= not p2p_rsp_snd_full when state = first_word or state = stream else '0';
    producer_push <= not p2p_rsp_snd_full when state = buffered_word else
                     producer_ready and bufdout_valid;

    sequence_write: process(clk, rst)
      variable words : unsigned(31 downto 0);
    begin
      if rst = '0' then
        state <= available;
        consumer_left <= (others => (others => '0'));
        descriptor_left <= (others => '0');
        dest_x <= (others => (others => '0')); dest_y <= (others => (others => '0'));
        size <= HSIZE_WORD;
        last_peer <= 0;
        packet_index <= (others => '0');
        packet_limit <= (others => '0');
        packetize <= '0';
        first_data <= (others => '0');
      elsif rising_edge(clk) then
        case state is
          when available =>
            if dma_state = reset or dma_state = idle then
              consumer_left <= (others => (others => '0'));
            elsif producer_grant = '1' then
              words := unsigned(wr_length);
              if scatter_gather = 0 then words := shift_right(words, log2(DMA_NOC_WIDTH / 32)); end if;
              descriptor_left <= words;
              size <= wr_size;
              packetize <= p2p_mcast_packet;
              packet_limit <= unsigned(p2p_mcast_depth);
              if has_credit = '0' then
                if unsigned(wr_ndests) /= 0 then last_peer <= to_integer(unsigned(wr_ndests)) - 1;
                else last_peer <= to_integer(unsigned(bankreg(MCAST_REG)(
                        MCAST_BIT_DESTS + MCAST_WIDTH_DESTS - 1 downto MCAST_BIT_DESTS))); end if;
              end if;
              if words /= 0 then state <= select_peer; end if;
            end if;
          when select_peer =>
            if need_peer = '0' then state <= first_word;
            elsif producer_pop = '1' then
              dest_x(missing_peer) <= p2p_dst_x;
              dest_y(missing_peer) <= p2p_dst_y;
              state <= peer_length;
            end if;
          when peer_length =>
            if producer_pop = '1' then
              words := unsigned(p2p_req_rcv_data_out(31 downto 0));
              if DMA_NOC_WIDTH > ARCH_BITS then words := shift_right(words, dma_word_bits); end if;
              consumer_left(missing_peer) <= words;
              state <= select_peer;
            end if;
          when first_word =>
            -- Accept the first beat on the edge that injects the header.
            if producer_push = '1' then
              first_data <= fix_endian(bufdout_data, size);
              packet_index <= (others => '0');
              state <= buffered_word;
            end if;
          when buffered_word | stream =>
            if producer_push = '1' then
              descriptor_left <= descriptor_left - 1;
              for i in consumer_left'range loop
                if i <= last_peer then consumer_left(i) <= consumer_left(i) - 1; end if;
              end loop;
              if descriptor_left = 1 then state <= available;
              elsif consumer_tail = '1' then state <= select_peer;
              elsif packet_tail = '1' then state <= first_word;
              else packet_index <= packet_index + 1; state <= stream; end if;
            end if;
        end case;
      end if;
    end process;
  end generate;

  shared_p2p_write: if not independent_p2p_write generate
    producer_busy <= '0'; producer_grant <= '0'; producer_ready <= '0';
    producer_push <= '0'; producer_pop <= '0'; producer_flit <= (others => '0');
  end generate;

  read_length <= rd_length;

  -- Consumer-side P2P reads use ordered service. An independent producer
  -- may occupy the write data port while ordinary reads are admitted.
  -- Qualify the per-request sidebands with valid: idle ports are don't-care.
  plain_requests <= '1' when disjoint_dma and tlb_entries /= 0
    and bankreg(P2P_REG)(P2P_BIT_SRC_IS_P2P) = '0'
    and (independent_p2p_write or bankreg(P2P_REG)(P2P_BIT_DST_IS_P2P) = '0')
    and (admitted_rd_request = '0' or unsigned(rd_source) = 0)
    and (memory_wr_request = '0' or unsigned(wr_ndests) = 0) else '0';
  disjoint_busy <= any_reads or write_desc.valid;
  disjoint_mode <= '1' when disjoint_busy = '1' or
    (plain_requests = '1' and dma_state = running and tlb_req_ready = '1'
     and pending_dma_read = '0' and pending_dma_write = '0' and ot_read_count = 0) else '0';

  accept_read <= admitted_rd_request and read_space when disjoint_mode = '1'
    and plain_requests = '1' and bankreg(CMD_REG)(CMD_BIT_START) = '1'
    and (pending_acc_done or acc_done) = '0' else '0';
  final_write_beat <= write_retired when write_desc.remaining = 0 else '0';
  write_space <= not waiting_write.valid or final_write_beat when QUEUED_WRITES else
                 not write_desc.valid;
  accept_write <= memory_wr_request and write_space when disjoint_mode = '1'
    and plain_requests = '1' and bankreg(CMD_REG)(CMD_BIT_START) = '1'
    and (pending_acc_done or acc_done) = '0' else '0';
  rd_grant <= accept_read when disjoint_mode = '1' else legacy_rd_grant;
  memory_wr_grant <= accept_write when disjoint_mode = '1' else legacy_wr_grant;

  issue_read <= read_eligible when disjoint_mode = '1' else
                '0' when dma_state = running and plain_requests = '1' else admitted_rd_request;
  issue_write <= write_desc.valid when disjoint_mode = '1' else
                 '0' when dma_state = running and plain_requests = '1' else memory_wr_request;

  llc_read <= '1' when coherence = ACC_COH_LLC or coherence = ACC_COH_RECALL else '0';

  llc_reply_buffer: if disjoint_dma and not QUEUED_READS and CFG_LLC_ENABLE /= 0 generate
    type reply_memory is array (0 to LLC_READ_FLITS - 1) of dma_noc_flit_type;
    signal words : reply_memory;
    signal write_ptr, read_ptr : unsigned(log2(LLC_READ_FLITS) downto 0);
    signal collecting : std_ulogic;
  begin
    -- The high pointer bit distinguishes full from empty. Only one read
    -- fragment can be in flight, including beats awaiting the accelerator.
    buffered_data <= words(to_integer(read_ptr(read_ptr'high - 1 downto 0)));
    buffered_valid <= '1' when read_ptr /= write_ptr else '0';
    buffered_pop <= collecting and not dma_rcv_empty_int;
    store: process(clk)
    begin
      if rising_edge(clk) and buffered_pop = '1' then
        words(to_integer(write_ptr(write_ptr'high - 1 downto 0))) <= dma_rcv_data_out_int;
      end if;
    end process;
    pointers: process(clk, rst)
    begin
      if rst = '0' then
        write_ptr <= (others => '0');
        read_ptr <= (others => '0');
        collecting <= '0';
      elsif rising_edge(clk) then
        if read_reply = expect_header and llc_read = '1' and dma_rcv_empty_int = '0' then
          collecting <= '1';
        elsif buffered_pop = '1' then
          write_ptr <= write_ptr + 1;
          if get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out_int) = PREAMBLE_TAIL then
            collecting <= '0';
          end if;
        end if;
        if buffered_valid = '1' and bufdin_ready = '1' then
          read_ptr <= read_ptr + 1;
        end if;
      end if;
    end process;
  end generate;
  no_llc_reply_buffer: if not disjoint_dma or QUEUED_READS or CFG_LLC_ENABLE = 0 generate
    buffered_data <= (others => '0');
    buffered_pop <= '0';
    buffered_valid <= '0';
  end generate;

  fragment_units <= shift_right(unsigned(dma_length), log2(DMA_NOC_WIDTH / 8)) when scatter_gather /= 0
                    else shift_right(unsigned(dma_length), 2);
  capture_read <= sample_flits and disjoint_mode when dma_state = rd_handshake or
                  read_issue = ri_translate else '0';
  capture_write <= sample_flits and disjoint_mode when dma_state = wr_handshake or
                   write_issue = wi_translate else '0';

  write_context: process(clk, rst)
    variable incoming : dma_descriptor;
  begin
    if rst = '0' then
      write_desc <= empty_descriptor;
      waiting_write <= empty_descriptor;
      prefer_write <= '0';
    elsif rising_edge(clk) then
      if capture_read = '1' then
        prefer_write <= '1';
      elsif capture_write = '1' then
        write_desc.index <= write_desc.index + fragment_units;
        write_desc.remaining <= write_desc.remaining - fragment_units;
        prefer_write <= '0';
      end if;
      -- Only the last data handshake of the final fragment releases a slot.
      -- The untagged write-data stream always belongs to the oldest descriptor.
      if final_write_beat = '1' then
        if QUEUED_WRITES then
          write_desc <= waiting_write;
          waiting_write.valid <= '0';
        else
          write_desc.valid <= '0';
        end if;
      end if;
      if accept_write = '1' then
        incoming := ('1', unsigned(wr_index), unsigned(wr_length), wr_size);
        if QUEUED_WRITES and write_desc.valid = '1' and
           (final_write_beat = '0' or waiting_write.valid = '1') then
          waiting_write <= incoming;
        else
          write_desc <= incoming;
        end if;
      end if;
    end if;
  end process;

  one_read: if not QUEUED_READS generate
    any_reads <= read_desc.valid;
    read_space <= not read_desc.valid;
    read_eligible <= read_desc.valid when read_reply = no_reply else '0';
    slot_wire_id <= (others => '0');
    queue_valid <= '0';
    queue_last <= '0';
    queue_rx_pop <= '0';
    queue_tag <= (others => '0');
    queue_data <= (others => '0');
    context_reg: process(clk, rst)
    begin
      if rst = '0' then
        read_desc <= empty_descriptor;
        read_reply <= no_reply;
        read_tag <= (others => '0');
      elsif rising_edge(clk) then
        if accept_read = '1' then
          read_desc <= ('1', unsigned(rd_index), unsigned(rd_length), rd_size);
          read_tag <= rd_tag_in;
        end if;
        if capture_read = '1' then
          read_desc.index <= read_desc.index + fragment_units;
          read_desc.remaining <= read_desc.remaining - fragment_units;
        end if;
        if read_sent = '1' then
          if coherence = ACC_COH_FULL then read_reply <= deliver_data;
          else read_reply <= expect_header; end if;
        elsif read_reply = expect_header and dma_rcv_empty_int = '0' then
          read_reply <= deliver_data;
        elsif read_retired = '1' then
          read_reply <= no_reply;
          if read_desc.remaining = 0 then read_desc.valid <= '0'; end if;
        end if;
      end if;
    end process;
  end generate;

  -- Each slot reserves a complete fragment before it is issued. This lets a
  -- younger packet leave the NoC even if the accelerator stalls the older one.
  two_reads: if QUEUED_READS generate
    type desc_pair is array (0 to 1) of dma_descriptor;
    type tag_pair is array (0 to 1) of std_logic_vector(DMA_ACC_TAG_WIDTH - 1 downto 0);
    type tile_pair is array (0 to 1) of std_logic_vector(2 * YX_WIDTH - 1 downto 0);
    constant OFFSET_BITS : positive := log2(DISJOINT_PACKET_FLITS);
    subtype cursor is unsigned(OFFSET_BITS downto 0);
    type cursor_pair is array (0 to 1) of cursor;
    type payload_ram is array (0 to 2 * DISJOINT_PACKET_FLITS - 1) of dma_noc_flit_type;
    signal descriptors : desc_pair;
    signal tags : tag_pair;
    signal destination : tile_pair;
    signal allocated, issuing, oldest, packet_slot, incoming : natural range 0 to 1;
    signal pending, waiting : std_logic_vector(0 to 1);
    signal in_packet, take_header, take_data, input_tail, pop, fragment_tail, retire : std_ulogic;
    signal wp, rp : cursor_pair;
    signal write_address, next_address : natural range 0 to 2 * DISJOINT_PACKET_FLITS - 1;
    signal words : payload_ram;
    signal stored_word, bypass_word, front : dma_noc_flit_type;
    signal bypass : std_ulogic;
  begin
    read_desc <= descriptors(issuing);
    any_reads <= descriptors(0).valid or descriptors(1).valid;
    read_space <= not descriptors(allocated).valid or retire when allocated = oldest else
                  not descriptors(allocated).valid;
    read_eligible <= descriptors(issuing).valid and not pending(issuing);
    slot_wire_id <= std_logic_vector(to_unsigned(issuing, DMA_TRAN_ID_WIDTH));
    read_reply <= no_reply;
    read_tag <= (others => '0');

    -- In-order issue within each descriptor. Only its final fragment can
    -- overlap the next descriptor. A slot cannot be reused before IP retirement.
    contexts: process(clk, rst)
    begin
      if rst = '0' then
        allocated <= 0;
        issuing <= 0;
        oldest <= 0;
        descriptors <= (others => empty_descriptor);
        tags <= (others => (others => '0'));
        pending <= (others => '0');
      elsif rising_edge(clk) then
        if capture_read = '1' then
          descriptors(issuing).remaining <= descriptors(issuing).remaining - fragment_units;
          descriptors(issuing).index <= descriptors(issuing).index + fragment_units;
        end if;
        if read_sent = '1' then
          pending(issuing) <= '1';
          if descriptors(issuing).remaining = 0 then issuing <= 1 - issuing; end if;
        end if;
        if pop = '1' and fragment_tail = '1' then
          pending(oldest) <= '0';
        end if;
        if retire = '1' then
          descriptors(oldest).valid <= '0';
          oldest <= 1 - oldest;
        end if;
        if accept_read = '1' then
          descriptors(allocated) <= ('1', unsigned(rd_index), unsigned(rd_length), rd_size);
          tags(allocated) <= rd_tag_in;
          allocated <= 1 - allocated;
        end if;
      end if;
    end process;

    -- The uncached proxy echoes the slot ID. Each LLC serializes its own
    -- DMA replies; different LLCs can reply in either order. Private L2
    -- streams commands in acceptance order without a reply header.
    match_reply: process(in_packet, packet_slot, coherence, llc_read, oldest,
                         waiting, destination, dma_rcv_data_out_int)
      variable origin : std_logic_vector(2 * YX_WIDTH - 1 downto 0);
      variable id : dma_tran_id_type;
    begin
      origin := get_origin_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out_int) &
                get_origin_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out_int);
      incoming <= oldest;
      if in_packet = '1' then
        incoming <= packet_slot;
      elsif coherence = ACC_COH_NONE then
        id := get_dma_tran_id(dma_rcv_data_out_int);
        if id(0) = '1' then incoming <= 1; else incoming <= 0; end if;
      elsif waiting(oldest) = '0' or
            (llc_read = '1' and waiting(1 - oldest) = '1' and
             origin /= destination(oldest) and origin = destination(1 - oldest)) then
        incoming <= 1 - oldest;
      end if;
    end process;
    take_header <= waiting(incoming) and not dma_rcv_empty_int when
                     in_packet = '0' and coherence /= ACC_COH_FULL else '0';
    take_data <= not dma_rcv_empty_int when in_packet = '1' or
                    (coherence = ACC_COH_FULL and waiting(incoming) = '1') else '0';
    input_tail <= '1' when get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out_int)
                          = PREAMBLE_TAIL else '0';
    queue_rx_pop <= take_header or take_data;

    receive: process(clk, rst)
    begin
      if rst = '0' then
        waiting <= (others => '0');
        in_packet <= '0';
        packet_slot <= 0;
        destination <= (others => (others => '0'));
        wp <= (others => (others => '0'));
        rp <= (others => (others => '0'));
      elsif rising_edge(clk) then
        if read_sent = '1' then
          waiting(issuing) <= '1';
          destination(issuing) <= get_destination_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & header_r) &
                                  get_destination_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & header_r);
        end if;
        if take_header = '1' or take_data = '1' then
          waiting(incoming) <= '0';
          packet_slot <= incoming;
          in_packet <= not (take_data and input_tail);
        end if;
        if take_data = '1' then wp(incoming) <= wp(incoming) + 1; end if;
        if pop = '1' then rp(oldest) <= rp(oldest) + 1; end if;
      end if;
    end process;

    -- A synchronous read port prefetches the next IP beat, including across
    -- a descriptor boundary. Forward a coincident write explicitly so the
    -- memory primitive's read-during-write mode does not affect the result.
    write_address <= incoming * DISJOINT_PACKET_FLITS + to_integer(wp(incoming)(OFFSET_BITS-1 downto 0));
    prefetch: process(oldest, rp, pop, retire)
      variable slot : natural range 0 to 1;
      variable offset : cursor;
    begin
      slot := oldest;
      offset := rp(oldest);
      if retire = '1' then
        slot := 1 - oldest;
        offset := rp(slot);
      elsif pop = '1' then
        offset := offset + 1;
      end if;
      next_address <= slot * DISJOINT_PACKET_FLITS + to_integer(offset(OFFSET_BITS-1 downto 0));
    end process;
    storage: process(clk)
    begin
      if rising_edge(clk) then
        if take_data = '1' then words(write_address) <= dma_rcv_data_out_int; end if;
        stored_word <= words(next_address);
        bypass <= '0';
        if take_data = '1' and write_address = next_address then
          bypass <= '1';
          bypass_word <= dma_rcv_data_out_int;
        end if;
      end if;
    end process;
    front <= bypass_word when bypass = '1' else stored_word;
    queue_valid <= '1' when wp(oldest) /= rp(oldest) else '0';
    pop <= queue_valid and bufdin_ready;
    fragment_tail <= '1' when get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & front) = PREAMBLE_TAIL else '0';
    queue_last <= fragment_tail when descriptors(oldest).remaining = 0 else '0';
    retire <= pop and queue_last;
    queue_data <= fix_endian(front(DMA_NOC_WIDTH - 1 downto 0), descriptors(oldest).size);
    queue_tag <= tags(oldest);
  end generate;

  -----------------------------------------------------------------------------
  -- IRQ packet
  -----------------------------------------------------------------------------
  irq_info <= conv_std_logic_vector(pirq, RESERVED_WIDTH_MISC);
  irq_header_i <= create_header_misc(MISC_NOC_FLIT_SIZE, local_y, local_x, io_y, io_x, INTERRUPT, irq_info)(MISC_NOC_FLIT_SIZE - 1 downto 0);
  irq_header(MISC_NOC_FLIT_SIZE-1 downto MISC_NOC_FLIT_SIZE-PREAMBLE_WIDTH) <= PREAMBLE_1FLIT;
  irq_header(MISC_NOC_FLIT_SIZE-PREAMBLE_WIDTH-1 downto 0) <=
    irq_header_i(MISC_NOC_FLIT_SIZE-PREAMBLE_WIDTH-1 downto 0);

  -----------------------------------------------------------------------------
  -- TLB
  -----------------------------------------------------------------------------

  tlb_gen: if tlb_entries /= 0 generate
    esp_acc_tlb_1 : esp_acc_tlb
      generic map (
        tech           => tech,
        scatter_gather => scatter_gather,
        tlb_entries    => tlb_entries)
      port map (
        clk                  => clk,
        rst                  => rst,
        bankreg              => bankreg,
        rd_request           => rd_request_granted,
        rd_index             => rd_index_r,
        rd_length            => rd_length_r,
        wr_request           => wr_request_granted,
        wr_index             => wr_index_r,
        wr_length            => wr_length_r,
        src_is_p2p           => p2p_load,
        dst_is_p2p           => p2p_store,
        dma_tran_start       => dma_tran_start,
        dma_tran_header_sent => dma_tran_header_sent,
        single_fragment      => disjoint_mode,
        dma_tran_done        => dma_tran_done,
        dma_tran_id          => dma_tran_id,
        dma_tran_done_id     => dma_tran_done_id,
        rd_tag_in            => rd_tag_r,
        acc_tag_out          => acc_tag_from_tlb,
        acc_req_last         => acc_req_last_from_tlb,
        acc_tag_lookup_id    => acc_tag_lookup_id,
        acc_tag_lookup_out   => acc_tag_lookup_result,
        acc_req_last_lookup  => acc_req_last_lookup,
        pending_dma_write    => pending_dma_write,
        pending_dma_read     => pending_dma_read,
        req_ready            => tlb_req_ready,
        tlb_empty            => tlb_empty,
        tlb_clear            => tlb_clear,
        tlb_valid            => tlb_valid,
        tlb_write            => tlb_write,
        tlb_wr_address       => tlb_wr_address,
        tlb_datain           => tlb_wr_data,
        dma_address          => dma_address,
        dma_length           => dma_length);
  end generate tlb_gen;


  no_tlb_gen: if tlb_entries = 0 generate
    -- No DMA transaction can occur
    dma_tran_start <= '0';
    dma_tran_id <= (others => '0');
    pending_dma_write <= '0';
    pending_dma_read <= '0';
    tlb_req_ready <= '1';
    -- Skip page-table fetch into the TLB
    tlb_empty <= '0';
    -- Don't care
    dma_address <= (others => '0');
    dma_length <= (others => '0');
    acc_tag_from_tlb <= (others => '0');
    acc_req_last_from_tlb <= '1';
    acc_tag_lookup_result <= (others => '0');
    acc_req_last_lookup <= '1';
  end generate no_tlb_gen;

  -- Grant-gated request view for the TLB (see signal declarations): the TLB
  -- sees a request only from its grant pulse until its dispatch, and reads
  -- the parameters from the grant-time latches.
  rd_request_granted <= rd_handshaken;
  wr_request_granted <= wr_handshaken;

  req_param_latch : process (clk, rst)
  begin
    if rst = '0' then
      rd_index_r  <= (others => '0');
      rd_length_r <= (others => '0');
      rd_tag_r    <= (others => '0');
      wr_index_r  <= (others => '0');
      wr_length_r <= (others => '0');
    elsif clk'event and clk = '1' then
      -- the grant pulse cycle == the set edge of the handshaken flag
      -- (rd/wr_grant are output ports, unreadable in VHDL-93)
      if rd_handshaken = '0' and rd_handshaken_n = '1' then
        if disjoint_mode = '1' then
          rd_index_r  <= std_logic_vector(read_desc.index);
          if llc_read = '1' then
            rd_length_r <= packet_units(read_desc.remaining, LLC_READ_FLITS);
          else
            rd_length_r <= packet_units(read_desc.remaining);
          end if;
        else
          rd_index_r  <= rd_index;
          rd_length_r <= rd_length;
        end if;
        rd_tag_r    <= rd_tag_in;
      end if;
      if wr_handshaken = '0' and wr_handshaken_n = '1' then
        if disjoint_mode = '1' then
          wr_index_r  <= std_logic_vector(write_desc.index);
          wr_length_r <= packet_units(write_desc.remaining);
        else
          wr_index_r  <= wr_index;
          wr_length_r <= wr_length;
        end if;
      end if;
    end if;
  end process req_param_latch;

  -----------------------------------------------------------------------------
  -- DMA packet
  -----------------------------------------------------------------------------
  coherence_tmp <= conv_integer(bankreg(COHERENCE_REG)(COH_T_LOG2 - 1 downto 0));

  coherence_model_select: process (bankreg, dma_rcv_rdreq_int, dma_rcv_data_out, dma_rcv_empty,
                                   dma_snd_wrreq_int, dma_snd_data_in_int, dma_snd_full,
                                   llc_coherent_dma_rcv_data_out, llc_coherent_dma_rcv_empty,
                                   llc_coherent_dma_snd_full, p2p_req_rcv_rdreq,
                                   p2p_rsp_snd_wrreq, p2p_rsp_snd_data_in, coherence_tmp, coherence) is
  begin  -- process coherence_model_select

    if CFG_LLC_ENABLE = 0 then
      coherence <= ACC_COH_NONE;
    elsif has_l2 = 0 and coherence_tmp = ACC_COH_FULL then
      coherence <= ACC_COH_RECALL;
    else
      coherence <= coherence_tmp;
    end if;

    if coherence = ACC_COH_LLC or coherence = ACC_COH_RECALL then
      -- P2P requests (1 flit each) share the LLC-coherent DMA queues in output
      -- from the tile. Given the NoC plane assignment to prevent deadlock,
      -- these P2P requests are received on the non-coherent DMA queues, which
      -- are otherwise not in use if coherence is set to LLC-coherent.
      -- P2P resposnes use the non-coherent DMA request queues in
      -- output, which are otherwise not in use if coherence is set to
      -- LLC-coherent. These P2P responses are received on the shared queues
      -- for LLC-coherent DMA as if memory replied.
      llc_coherent_dma_rcv_rdreq   <= dma_rcv_rdreq_int;
      dma_rcv_data_out_int         <= llc_coherent_dma_rcv_data_out;
      dma_rcv_empty_int            <= llc_coherent_dma_rcv_empty;
      llc_coherent_dma_snd_wrreq   <= dma_snd_wrreq_int;
      llc_coherent_dma_snd_data_in <= dma_snd_data_in_int;
      dma_snd_full_int             <= llc_coherent_dma_snd_full;
      dma_rcv_rdreq                <= p2p_req_rcv_rdreq;
      p2p_req_rcv_data_out         <= dma_rcv_data_out;
      p2p_req_rcv_empty            <= dma_rcv_empty;
      dma_snd_wrreq                <= p2p_rsp_snd_wrreq;
      dma_snd_data_in              <= p2p_rsp_snd_data_in;
      p2p_rsp_snd_full             <= dma_snd_full;
    else
      -- Symmetrically P2P requeusts share the non-coherent DMA queues in
      -- output, but are received on the LLC-coherent response queues.
      -- P2P responses use the LLC-coherent DMA request queues in output and
      -- are received on the non-coherent DMA queues.
      dma_rcv_rdreq                <= dma_rcv_rdreq_int;
      dma_rcv_data_out_int         <= dma_rcv_data_out;
      dma_rcv_empty_int            <= dma_rcv_empty;
      dma_snd_wrreq                <= dma_snd_wrreq_int;
      dma_snd_data_in              <= dma_snd_data_in_int;
      dma_snd_full_int             <= dma_snd_full;
      llc_coherent_dma_rcv_rdreq   <= p2p_req_rcv_rdreq;
      p2p_req_rcv_data_out         <= llc_coherent_dma_rcv_data_out;
      p2p_req_rcv_empty            <= llc_coherent_dma_rcv_empty;
      llc_coherent_dma_snd_wrreq   <= p2p_rsp_snd_wrreq;
      llc_coherent_dma_snd_data_in <= p2p_rsp_snd_data_in;
      p2p_rsp_snd_full             <= llc_coherent_dma_snd_full;
    end if;
  end process coherence_model_select;

  p2p_dst_y <= get_origin_y(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & p2p_req_rcv_data_out);
  p2p_dst_x <= get_origin_x(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & p2p_req_rcv_data_out);
  p2p_mcast_packet <= bankreg(MCAST_REG)(MCAST_BIT_PACKET);
  p2p_mcast_packet_size <= to_integer(unsigned(bankreg(MCAST_REG)(MCAST_BIT_PACKET_SIZE + MCAST_WIDTH_PACKET_SIZE - 1 downto MCAST_BIT_PACKET_SIZE)));
  p2p_mcast_depth <= conv_std_logic_vector(p2p_mcast_packet_size, 4);

  make_packet: process (bankreg, pending_dma_write, tlb_empty, dma_address, dma_length,
                        p2p_src_index_r, p2p_dst_arr_y, p2p_dst_arr_x, p2p_dst_y, p2p_dst_x,
                        coherence, local_y, local_x, dma_tran_done, source_r, dma_tran_id)
    variable msg_type : noc_msg_type;
    variable header_v : dma_noc_flit_type;
    variable tmp : std_logic_vector(63 downto 0);
    variable address : addr_t;
    variable offset : std_logic_vector(WPF_BITS - 1 downto 0);
    variable length : std_logic_vector(31 downto 0);
    variable len_tmp : std_logic_vector(31 downto 0);
    variable mem_x, mem_y : local_yx;
    variable is_p2p : std_ulogic;
    variable p2p_src_x, p2p_src_y : local_yx;
    variable p2p_header_v : dma_noc_flit_type;
  begin  -- process make_packet

    is_p2p := '0';
    len_tmp := (others => '0');
    offset := (others => '0');

    if tlb_empty = '1' then
      -- fetch page table
      if GLOB_PHYS_ADDR_BITS > 32 then
        tmp(63 downto 32) := bankreg(PT_ADDRESS_EXTENDED_REG);
      else
        tmp(63 downto 32) := (others => '0');
      end if;
      tmp(31 downto 0) := bankreg(PT_ADDRESS_REG);
      address := tmp(GLOB_PHYS_ADDR_BITS - 1 downto 0);
      length := bankreg(PT_NCHUNK_REG);
      if coherence = ACC_COH_LLC or coherence = ACC_COH_RECALL then
        msg_type := REQ_DMA_READ;
      else
        msg_type := DMA_TO_DEV;
      end if;
    elsif pending_dma_write = '1' then
      -- accelerator write burst
      address := dma_address;
      length  := len_pad & dma_length(31 downto GLOB_BYTE_OFFSET_BITS);
      if p2p_store = '1' then
        msg_type := RSP_P2P;
        is_p2p := '1';
      else
        if coherence = ACC_COH_LLC or coherence = ACC_COH_RECALL then
          msg_type := REQ_DMA_WRITE;
        else
          msg_type := DMA_FROM_DEV;
        end if;
      end if;
    else
      -- accelerator read burst
      address := dma_address;
      length  := len_pad & dma_length(31 downto GLOB_BYTE_OFFSET_BITS);
      if p2p_load = '1' then
        msg_type := REQ_P2P;
        is_p2p := '1';
      else
        if coherence = ACC_COH_LLC or coherence = ACC_COH_RECALL then
          msg_type := REQ_DMA_READ;
        else
          msg_type := DMA_TO_DEV;
        end if;
      end if;
    end if;

    mem_x := mem_info(0).x;
    mem_y := mem_info(0).y;
    if mem_num /= 1 then
      for i in 0 to mem_num - 1 loop
        if ((address(31 downto 20) xor conv_std_logic_vector(mem_info(i).haddr, 12))
            and conv_std_logic_vector(mem_info(i).hmask, 12)) = X"000" then
          mem_x := mem_info(i).x;
          mem_y := mem_info(i).y;
        end if;
      end loop;  -- i
    end if;

    if source_r /= 0 then
      p2p_src_y := bankreg(YX_REG + source_r / 4)(2 * YX_WIDTH - 1 + 2 * YX_WIDTH * (source_r mod 4) downto YX_WIDTH + 2 * YX_WIDTH * (source_r mod 4));
      p2p_src_x := bankreg(YX_REG + source_r / 4)(YX_WIDTH - 1 + 2 * YX_WIDTH * (source_r mod 4) downto 2 * YX_WIDTH * (source_r mod 4));
    else
      p2p_src_y := bankreg(P2P_REG)(P2P_BIT_SRCS_YX + 2 * YX_WIDTH - 1 + 2 * YX_WIDTH * p2p_src_index_r downto P2P_BIT_SRCS_YX + YX_WIDTH + 2 * YX_WIDTH * p2p_src_index_r);
      p2p_src_x := bankreg(P2P_REG)(P2P_BIT_SRCS_YX + YX_WIDTH - 1 + 2 * YX_WIDTH * p2p_src_index_r downto P2P_BIT_SRCS_YX + 2 * YX_WIDTH * p2p_src_index_r);
    end if;

    if msg_type = REQ_P2P then
      p2p_header_v := create_header(DMA_NOC_FLIT_SIZE, local_y, local_x, p2p_src_y, p2p_src_x, msg_type, hprot);
      p2p_header_v(DMA_NOC_FLIT_SIZE-1 downto DMA_NOC_FLIT_SIZE-PREAMBLE_WIDTH) := PREAMBLE_HEADER;
    else
      p2p_header_v := create_header_mcast(DMA_NOC_FLIT_SIZE, local_y, local_x,
                                          p2p_dst_arr_y(MAX_MCAST_DESTS - 2 downto 0),
                                          p2p_dst_arr_x(MAX_MCAST_DESTS - 2 downto 0),
                                          p2p_dst_y, p2p_dst_x, p2p_mcast_ndests, msg_type);
    end if;

    header_v := (others => '0');
    header_v := create_header(DMA_NOC_FLIT_SIZE, local_y, local_x, mem_y, mem_x, msg_type, hprot);
    -- Coherent headers keep their protocol-defined reserved bits.
    if msg_type = DMA_TO_DEV or msg_type = DMA_FROM_DEV then
      header_v := set_dma_tran_id(header_v, dma_tran_id);
    end if;
    if is_p2p = '0' then
      header <= header_v;
    else
      header <= p2p_header_v;
    end if;

    payload_address <= (others => '0');
    payload_address(DMA_NOC_FLIT_SIZE-1 downto DMA_NOC_FLIT_SIZE-PREAMBLE_WIDTH) <= PREAMBLE_BODY;
    payload_address(GLOB_PHYS_ADDR_BITS - 1 downto 0) <= address;

    payload_length <= (others => '0');
    payload_length(DMA_NOC_FLIT_SIZE-1 downto DMA_NOC_FLIT_SIZE-PREAMBLE_WIDTH) <= PREAMBLE_TAIL;
    payload_length(31 downto 0) <= length;

  end process make_packet;


  process (clk, rst)
    variable dma_offset : std_logic_vector(WPF_BITS - 1 downto 0);
  begin  -- process
    if rst = '0' then                   -- asynchronous reset (active low)
      header_r <= (others => '0');
      p2p_header_r <= (others => '0');
      payload_address_r <= (others => '0');
      payload_length_r <= (others => '0');
      burst_count <= conv_std_logic_vector(1, 32);
      burst_count_mcast <= (others => '0');
      p2p_count <= conv_std_logic_vector(1, 32);
      size_r <= HSIZE_WORD;
      p2p_src_index_r <= 0;
      tlb_count <= (others => '0');
      word_count <= (others => '0');
      p2p_mcast_ndests <= 0;
      p2p_store <= '0';
      p2p_load <= '0';
      source_r <= 0;
      dma_tran_id_r <= (others => '0');
    elsif clk'event and clk = '1' then  -- rising clock edge
      if sample_flits = '1' then
        if QUEUED_READS and capture_read = '1' and coherence = ACC_COH_NONE then
          header_r <= set_dma_tran_id(header, slot_wire_id);
        else
          header_r <= header;
        end if;
        payload_address_r <= payload_address;
        payload_length_r <= payload_length;
        dma_tran_id_r <= dma_tran_id;
        -- if msg_type = RSP_P2P and skip_wait_p2p_req = '0' then
        if skip_wait_p2p_req = '0' then
          p2p_header_r <= header;
        end if;
      end if;
      if increment_burst_count = '1' then
        burst_count <= burst_count + 1;
      end if;
      if clear_burst_count = '1' then
        burst_count <= conv_std_logic_vector(1, 32);
      end if;
      if increment_burst_count_mcast = '1' then
        burst_count_mcast <= burst_count_mcast + 1;
      end if;
      if clear_burst_count_mcast = '1' then
        burst_count_mcast <= (others => '0');
      end if;
      if increment_tlb_count = '1' then
        tlb_count <= tlb_count + 1;
      end if;
      if clear_tlb_count = '1' then
        tlb_count <= (others => '0');
      end if;
      if increment_word_count = '1' then
        word_count <= word_count + 1;
      end if;
      if clear_word_count = '1' then
        word_count <= (others => '0');
      end if;
      if set_word_count = '1' then
        dma_offset := payload_address(W_OFF_RANGE_LO + WPF_BITS - 1 downto W_OFF_RANGE_LO);
        word_count <= (others => '0');
        word_count(WPF_BITS - 1 downto 0) <= dma_offset;
      end if;
      if increment_p2p_count = '1' then
        p2p_count <= p2p_count + 1;
      end if;
      if clear_p2p_count = '1' then
        p2p_count <= conv_std_logic_vector(1, 32);
      end if;
      if disjoint_mode = '1' and (sample_rd or sample_wr) = '1' then
        p2p_load <= '0';
        p2p_store <= '0';
        source_r <= 0;
        if sample_wr = '1' then
          size_r <= write_desc.size;
        elsif not SPLIT_ISSUE_ENABLED then
          -- Split reads use read_desc.size on return. A translating read
          -- must preserve the byte order of a write packet still in flight.
          size_r <= read_desc.size;
        end if;
      elsif sample_rd = '1' then
        size_r <= rd_size;
        source_r <= to_integer(unsigned(rd_source));
        if rd_source = conv_std_logic_vector(0, 6) then
          p2p_load <= bankreg(P2P_REG)(P2P_BIT_SRC_IS_P2P);
        else
          p2p_load <= '1';
        end if;
      elsif sample_wr   = '1' then
        size_r <= wr_size;
        if wr_ndests = conv_std_logic_vector(0, 6) then
          p2p_mcast_ndests <= to_integer(unsigned(bankreg(MCAST_REG)(MCAST_BIT_DESTS + MCAST_WIDTH_DESTS - 1 downto MCAST_BIT_DESTS)));
          if not independent_p2p_write then p2p_store <= bankreg(P2P_REG)(P2P_BIT_DST_IS_P2P); end if;
        else
          p2p_mcast_ndests <= to_integer(unsigned(wr_ndests)) - 1;
          if not independent_p2p_write then p2p_store <= '1'; end if;
        end if;
      elsif dma_tran_done = '1' then
        p2p_load <= '0';
        p2p_store <= '0';
      end if;
      if p2p_src_index_inc = '1' then
        if p2p_src_index_r = conv_integer(bankreg(P2P_REG)(P2P_BIT_NSRCS + P2P_WIDTH_NSRCS - 1 downto P2P_BIT_NSRCS)) then
          p2p_src_index_r <= 0;
        else
          p2p_src_index_r <= p2p_src_index_r + 1 mod 3;
        end if;
      end if;
    end if;
  end process;

  fill_coherent_dma_req: process (payload_address_r, payload_length_r) is
  begin  -- process fill_coherent_dma_req
    coherent_dma_address <= payload_address_r(GLOB_PHYS_ADDR_BITS - 1 downto 0);
    coherent_dma_length <= (others => '0');
    coherent_dma_length(31 downto 0) <= payload_length_r(31 downto 0);
  end process fill_coherent_dma_req;

  -----------------------------------------------------------------------------
  -- DMA
  -----------------------------------------------------------------------------
  acc_rst_reg : process (clk)
  begin
    if clk'event and clk = '1' then -- rising clock edge
        acc_rst <= acc_rst_next;
    end if;
  end process acc_rst_reg;

  sample_acc_done: process (clk, rst)
  begin  -- process sample_acc_done
    if rst = '0' then                   -- asynchronous reset (active low)
      pending_acc_done <= '0';
    elsif clk'event and clk = '1' then  -- rising clock edge
      if acc_done = '1' then
        pending_acc_done <= '1';
      end if;
      if clear_acc_done = '1' then
        pending_acc_done <= '0';
      end if;
    end if;
  end process sample_acc_done;

  dma_roundtrip: process (producer_busy, dma_state, rst, burst_count, p2p_count, word_count,
                          tlb_count, admitted_rd_request, bufdin_ready, memory_wr_request, bufdout_valid, bufdout_data,
                          bankreg, pending_acc_done, dma_snd_full_int, dma_rcv_empty_int,
                          dma_rcv_data_out_int, header_r, payload_address_r, payload_length_r,
                          dma_tran_start, tlb_empty, pending_dma_write, pending_dma_read,
                          coherent_dma_ready, size_r, coherence, p2p_req_rcv_empty, p2p_req_rcv_data_out,
                          p2p_rsp_snd_full, acc_flush_done, read_length, rcv_p2p_length,
                          skip_wait_p2p_req, p2p_header_r,
                          rsp_state, ot_read_count, read_id_fifo, read_id_fifo_rd,
                          rob_data, rob_wr_ptr, rob_rd_ptr, rob_complete, rob_tran_id,
                          rsp_tran_id, dma_tran_id_r,
                          acc_tag_lookup_result, acc_req_last_lookup,
                          rd_handshaken, wr_handshaken,
                          rd_source, tlb_req_ready, read_size_fifo, disjoint_mode, disjoint_busy,
                          issue_read, issue_write, prefer_write, read_reply, read_desc, read_tag,
                          acc_tag_from_tlb, acc_req_last_from_tlb, llc_read,
                          buffered_pop, buffered_valid, buffered_data, read_issue, write_issue, release_translation,
                          queue_rx_pop, queue_valid, queue_last, queue_data, queue_tag)
    variable want_read, want_write : boolean;
    variable reply_flit : dma_noc_flit_type;
    variable payload_data : dma_noc_flit_type;
    variable preamble : noc_preamble_type;
    variable msg : noc_msg_type;
    variable len : std_logic_vector(31 downto 0);
    variable tlb_wr_address_next : std_logic_vector(31 downto 0);
    variable word_count_int : integer;
    variable continue_p2p : std_ulogic;
    variable p2p_length_v : std_logic_vector(31 downto 0);
    variable rd_is_p2p : std_ulogic;
    variable rsp_size : std_logic_vector(2 downto 0);
  begin  -- process dma_roundtrip

    dma_next <= dma_state;
    next_read_issue <= read_issue;
    next_write_issue <= write_issue;
    sample_flits <= '0';
    increment_burst_count <= '0';
    clear_burst_count <= '0';
    sample_rd <= '0';
    sample_wr <= '0';
    increment_tlb_count <= '0';
    increment_word_count <= '0';
    clear_tlb_count <= '0';
    clear_word_count <= '0';
    set_word_count <= '0';
    word_count_int := to_integer(unsigned(word_count));
    increment_p2p_count <= '0';
    clear_p2p_count <= '0';

    -- MCAST PACKET
    clear_burst_count_mcast <= '0';
    increment_burst_count_mcast <= '0';

    --TLB
    tlb_wr_address_next := tlb_count;
    tlb_wr_address <= tlb_wr_address_next(log2xx(tlb_entries) - 1 downto 0);
    tlb_write <= '0';
    tlb_valid <= '0';
    tlb_wr_data <= (others => '0');

    -- Change DMA status
    status <= (others => '0');
    sample_status <= '0';
    dma_tran_done <= '0';
    dma_tran_header_sent <= '0';
    dma_tran_done_id <= dma_tran_id_r;

    -- Response FSM defaults
    inc_ot_read <= '0';
    dec_ot_read <= '0';
    read_id_fifo_push <= '0';
    read_id_fifo_pop <= '0';
    rob_wr_en <= '0';
    sample_rsp_id <= '0';
    rsp_next <= rsp_state;

    dma_snd_data_in_int <= (others => '0');
    dma_snd_wrreq_int <= '0';
    dma_rcv_rdreq_int <= '0';

    legacy_peer_flit <= (others => '0');
    legacy_peer_push <= '0';
    legacy_peer_pop <= '0';

    p2p_src_index_inc <= '0';

    continue_p2p := skip_wait_p2p_req;
    p2p_length_v := rcv_p2p_length;

    -- The read being requested is a P2P read (same rule as sample_rd)
    if rd_source /= conv_std_logic_vector(0, 6) or bankreg(P2P_REG)(P2P_BIT_SRC_IS_P2P) = '1' then
      rd_is_p2p := '1';
    else
      rd_is_p2p := '0';
    end if;
    -- Size of the read at the head of the dispatch order
    rsp_size := read_size_fifo(read_id_fifo_rd);

    preamble := get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out_int);
    msg := get_msg_type(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & header_r);
    if DMA_NOC_WIDTH > ARCH_BITS then
      len := dma_word_pad & payload_length_r(31 downto dma_word_bits);
    else
      len := payload_length_r(31 downto 0);
    end if;
    if burst_count = len or burst_count = rcv_p2p_length or ((burst_count_mcast = p2p_mcast_depth) and (p2p_mcast_packet = '1') and (msg = RSP_P2P)) then
      payload_data(DMA_NOC_FLIT_SIZE-1 downto DMA_NOC_FLIT_SIZE-PREAMBLE_WIDTH) := PREAMBLE_TAIL;
    else
      payload_data(DMA_NOC_FLIT_SIZE-1 downto DMA_NOC_FLIT_SIZE-PREAMBLE_WIDTH) := PREAMBLE_BODY;
    end if;

    -- Note that DMA_NOC_FLIT_SIZE os DMA_NOC_WIDTH + PREAMBLE_WIDTH
    payload_data(DMA_NOC_WIDTH - 1 downto 0) := fix_endian(bufdout_data, size_r);

    -- Default private cache inputs
    coherent_dma_read  <= '0';
    coherent_dma_write <= '0';

    -- Default accelerator inputs
    acc_rst_next <= rst;
    conf_done <= '0';
    legacy_rd_grant <= '0';
    read_sent <= '0';
    read_retired <= '0';
    write_retired <= '0';
    -- Default: clear handshaken flags. They are only relevant inside
    -- rd_handshake / wr_handshake states.
    rd_handshaken_n <= '0';
    wr_handshaken_n <= '0';
    bufdin_data <= fix_endian(dma_rcv_data_out_int(DMA_NOC_WIDTH - 1 downto 0), size_r);
    bufdin_valid <= '0';
    bufdin_tag <= (others => '0');
    bufdin_last <= '0';
    acc_tag_lookup_id <= rsp_tran_id;  -- default: look up current response's tag
    legacy_wr_grant <= '0';
    memory_data_ready <= '0';

    clear_acc_done <= '0';
    flush <= '0';

    -- Default DVFS controller info
    dma_snd_delay <= '0';
    dma_rcv_delay <= '0';
    read_burst <= '0';
    write_burst <= '0';
    burst <= '0';

    case dma_state is
      when idle =>
        -- When TLB is empty, we need to fetch the page table. We wait for the
        -- command, because the driver should write all PT_* registers. This
        -- check could be done in hardware with multiple flags.
        -- There is no need to check the status register, because whenever the
        -- FSM returns to idle, the status register is set to zero.
        continue_p2p :='0';
        clear_acc_done <= '1';
        if bankreg(CMD_REG)(CMD_BIT_START) = '1' and tlb_empty = '1' and scatter_gather /= 0 then
          sample_flits <= '1';
          if DMA_NOC_WIDTH > ARCH_BITS and (coherence = ACC_COH_LLC or coherence = ACC_COH_RECALL) then
            set_word_count <= '1';
          end if;
          if coherence /= ACC_COH_FULL then
            dma_next <= send_header;
          else
            dma_next <= fully_coherent_request;
          end if;
        elsif bankreg(CMD_REG)(CMD_BIT_START) = '1' and (tlb_empty = '0' or scatter_gather = 0) then
          dma_next <= config;
          status <= (others => '0');
          status(STATUS_BIT_RUN) <= '1';
          sample_status <= '1';
        end if;

      when fully_coherent_request =>
        burst <= '1';
        if msg = DMA_TO_DEV then
          coherent_dma_read <= '1';
          if coherent_dma_ready = '1' then
            dma_tran_header_sent <= '1';
            if disjoint_mode = '1' then
              dma_tran_done <= '1';
              read_sent <= '1';
              dma_next <= running;
            else
              dma_next <= reply_data;
            end if;
          end if;
        else
          coherent_dma_write <= '1';
          if coherent_dma_ready = '1' then
            dma_tran_header_sent <= '1';
            dma_next <= request_data;
          end if;
        end if;

      when running =>
        -- Evaluation of inputs is done in the following order:
        -- 1) If there is a DMA transaction split across multiple chunks
        --    (scattered), we must first complete the transaction, because the
        --    length has been sent to the memory tile. If not completed deadlock
        --    will occur on the NoC.
        -- 2) If the software sends a reset command, both the accelerator and
        --    the FSM are reset during the next clock cycle (goto reset state)
        -- 3) If the accelerator has completed, the status register is updated;
        --    this causes an interrupt. At this point we wait for the software to
        --    reset the FSM and the accelerator by writing a 0 to the command
        --    register (goto wait_for_completion).
        -- 4) If there is a admitted_rd_request, a read transaction is initiated.
        -- 5) If there is a write request, initiate a write. The disjoint
        --    scheduler alternates directions when both have a fragment ready.
        -- Priority 1: dispatch pending fragments from TLB (scatter-gather)
        if SPLIT_ISSUE_ENABLED and disjoint_busy = '1' then
          -- Only one direction owns the translator. Once its result is in the
          -- packet registers, the other direction can translate even if the
          -- outgoing FIFO or the current packet's data producer is stalled.
          dma_tran_header_sent <= release_translation;
          dma_tran_done <= release_translation;
          want_read := issue_read = '1' and read_issue = ri_idle;
          want_write := issue_write = '1' and write_issue = wi_idle;
          if read_issue /= ri_translate and write_issue /= wi_translate and tlb_req_ready = '1' then
            if want_read and (not want_write or prefer_write = '0') then
              sample_rd <= '1';
              rd_handshaken_n <= '1';
              next_read_issue <= ri_translate;
            elsif want_write then
              sample_wr <= '1';
              wr_handshaken_n <= '1';
              next_write_issue <= wi_translate;
            end if;
          end if;

          -- The packet registers and output belong to one direction through
          -- its final flit. A translation result can wait in the TLB.
          if read_issue /= ri_idle or write_issue /= wi_idle then
            burst <= '1';
          end if;
          case read_issue is
            when ri_idle => null;
            when ri_translate =>
              rd_handshaken_n <= '1';
              if dma_tran_start = '1' and write_issue = wi_idle then
                sample_flits <= '1';
                rd_handshaken_n <= '0';
                if coherence = ACC_COH_FULL then
                  next_read_issue <= ri_private;
                else
                  next_read_issue <= ri_header;
                end if;
              end if;
            when ri_header | ri_address | ri_length =>
              if dma_snd_full_int = '0' then
                dma_snd_wrreq_int <= '1';
                if read_issue = ri_header then
                  dma_snd_data_in_int <= header_r;
                  next_read_issue <= ri_address;
                elsif read_issue = ri_address then
                  dma_snd_data_in_int <= payload_address_r;
                  next_read_issue <= ri_length;
                else
                  dma_snd_data_in_int <= payload_length_r;
                  read_sent <= '1';
                  next_read_issue <= ri_idle;
                end if;
              end if;
            when ri_private =>
              coherent_dma_read <= '1';
              if coherent_dma_ready = '1' then
                read_sent <= '1';
                next_read_issue <= ri_idle;
              end if;
          end case;

          case write_issue is
            when wi_idle => null;
            when wi_translate =>
              wr_handshaken_n <= '1';
              if dma_tran_start = '1' and read_issue = ri_idle then
                sample_flits <= '1';
                wr_handshaken_n <= '0';
                if coherence = ACC_COH_FULL then
                  next_write_issue <= wi_private;
                else
                  next_write_issue <= wi_header;
                end if;
              end if;
            when wi_header | wi_address | wi_length =>
              if dma_snd_full_int = '0' then
                dma_snd_wrreq_int <= '1';
                if write_issue = wi_header then
                  dma_snd_data_in_int <= header_r;
                  next_write_issue <= wi_address;
                elsif write_issue = wi_address then
                  dma_snd_data_in_int <= payload_address_r;
                  if llc_read = '1' then
                    next_write_issue <= wi_data;
                  else
                    next_write_issue <= wi_length;
                  end if;
                else
                  dma_snd_data_in_int <= payload_length_r;
                  dma_snd_data_in_int(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_WIDTH) <= PREAMBLE_BODY;
                  next_write_issue <= wi_data;
                end if;
              end if;
            when wi_private =>
              coherent_dma_write <= '1';
              if coherent_dma_ready = '1' then
                next_write_issue <= wi_data;
              end if;
            when wi_data =>
              dma_snd_delay <= dma_snd_full_int;
              if dma_snd_full_int = '0' then
                write_burst <= '1';
                memory_data_ready <= '1';
                if bufdout_valid = '1' then
                  dma_snd_wrreq_int <= '1';
                  dma_snd_data_in_int <= payload_data;
                  if burst_count = len then
                    dma_snd_data_in_int(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_WIDTH) <= PREAMBLE_TAIL;
                    clear_burst_count <= '1';
                    write_retired <= '1';
                    next_write_issue <= wi_idle;
                  else
                    dma_snd_data_in_int(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_WIDTH) <= PREAMBLE_BODY;
                    increment_burst_count <= '1';
                  end if;
                end if;
              end if;
          end case;
        elsif dma_tran_start = '1' and scatter_gather /= 0 then
          -- Stall if too many outstanding reads
          if pending_dma_read = '1' and ot_read_count >= MAX_DMA_READS then
            null;  -- stall: wait for a read completion
          else
            sample_flits <= '1';
            if coherence /= ACC_COH_FULL then
              dma_next <= send_header;
            else
              dma_next <= fully_coherent_request;
            end if;
          end if;
        -- Priority 2: software reset, taken once no DMA transaction is in
        -- progress. A read in flight would otherwise be delivered to an
        -- accelerator that has just been reset. While waiting, no new
        -- request is accepted.
        elsif producer_busy = '0' and bankreg(CMD_REG)(CMD_BIT_LAST downto 0) = zero(CMD_BIT_LAST downto 0) and disjoint_busy = '0' then
          if pending_dma_read = '0' and pending_dma_write = '0' and ot_read_count = 0 then
            dma_next <= reset;
          end if;
        -- Priority 3: accelerator done (only when no outstanding DMA)
        elsif producer_busy = '0' and disjoint_busy = '0' and pending_acc_done = '1' and pending_dma_read = '0' and pending_dma_write = '0'
          and ot_read_count = 0 then
          if coherence = ACC_COH_FULL then
            flush <= '1';
            dma_next <= wait_flush_done;
          else
            status <= (others => '0');
            status(STATUS_BIT_DONE) <= '1';
            sample_status <= '1';
            dma_next <= wait_for_completion;
          end if;
        -- Let the shared translator retire the previous fragment before
        -- arbitrating. Otherwise a lingering pending-write flag can mask
        -- the preferred read for a cycle, letting another write cut ahead.
        elsif disjoint_mode = '1' and (pending_dma_read or pending_dma_write) = '1' then
          null;
        -- Priority 4: new read request (allowed even with reads outstanding).
        -- A request is accepted only when the TLB can sample it, i.e. every
        -- fragment of the previous request has been dispatched: a grant
        -- issued earlier would be lost when the next fragment is dispatched.
        -- A P2P read uses the blocking reply path, which shares the receive
        -- queue with the response FSM: it waits for outstanding reads.
        elsif issue_read = '1' and not (disjoint_mode = '1' and prefer_write = '1' and issue_write = '1')
          and pending_dma_write = '0' and tlb_req_ready = '1'
          and not (rd_is_p2p = '1' and ot_read_count /= 0) then
          sample_rd <= '1';
          dma_next <= rd_handshake;
        -- The legacy request path must drain outstanding reads before a write.
        elsif issue_write = '1' and pending_dma_read = '0' and ot_read_count = 0
          and tlb_req_ready = '1' then
          sample_wr <= '1';
          dma_next <= wr_handshake;
        end if;

      when wait_flush_done =>
        if acc_flush_done = '1' then
          status <= (others => '0');
          status(STATUS_BIT_DONE) <= '1';
          sample_status <= '1';
          dma_next <= wait_for_completion;
        end if;

      when wait_for_completion =>
        -- The software must reset the accelerator on completion by writing a 0
        -- to the command register
        if bankreg(CMD_REG)(CMD_BIT_LAST downto 0) = zero(CMD_BIT_LAST downto 0) then
          dma_next <= reset;
        end if;

      when reset =>
        -- Reset the accelerator and go back to idle. Note that the TLB is
        -- still valid until the register PT_ADDRESS is written again.
        acc_rst_next <= '0';
        status <= (others => '0');
        sample_status <= '1';
        clear_acc_done <= '1';
        dma_next <= idle;
        p2p_length_v := (others => '0');

      when config =>
        -- Set conf_done to start the accelerator.
        conf_done <= '1';
        dma_next <= running;

      when rd_handshake =>
        burst <= '1';
        -- Keep the handshaken flag latched while in this state until dispatch.
        rd_handshaken_n <= rd_handshaken;
        if dma_snd_full_int = '0' or coherence = ACC_COH_FULL then
          -- Issue the rd_grant pulse exactly once per visit to rd_handshake.
          -- This avoids phantom grants when an accelerator (running in
          -- multi-outstanding/concurrent mode) re-asserts admitted_rd_request before
          -- the previous request has been dispatched to the TLB.
          if issue_read = '1' and rd_handshaken = '0' then
            legacy_rd_grant <= '1';
            rd_handshaken_n <= '1';
          end if;
          -- Once the grant pulse has been issued (or the accelerator dropped
          -- admitted_rd_request, matching the legacy single-outstanding protocol), wait
          -- for the TLB to be ready, then dispatch.
          if rd_handshaken = '1' or issue_read = '0' then
            if dma_tran_start = '1' and scatter_gather /= 0 then
              -- Stall if too many outstanding reads
              if ot_read_count >= MAX_DMA_READS then
                null;  -- stall: wait for a read completion
              else
                sample_flits <= '1';
                rd_handshaken_n <= '0';
                if coherence /= ACC_COH_FULL then
                  dma_next <= send_header;
                else
                  dma_next <= fully_coherent_request;
                end if;
              end if;
            elsif scatter_gather = 0 then
              -- Without scatter-gather every read carries transaction id 0
              -- (the TLB has no id counter in this mode), so the response
              -- FSM cannot tell transactions apart: keep the legacy
              -- single-outstanding behavior for non-SG reads.
              -- The request parameters are valid from the grant on, so the
              -- packet is sampled here and not when the request is accepted.
              if ot_read_count /= 0 then
                null;  -- stall: wait for the previous read to complete
              else
                sample_flits <= '1';
                rd_handshaken_n <= '0';
                if coherence /= ACC_COH_FULL then
                  dma_next <= send_header;
                else
                  dma_next <= fully_coherent_request;
                end if;
              end if;
            end if;
          end if;
        end if;

      when wr_handshake =>
        burst <= '1';
        -- Same single-pulse grant strategy as rd_handshake (see comment there).
        wr_handshaken_n <= wr_handshaken;
        if dma_snd_full_int = '0' or coherence = ACC_COH_FULL then
          if issue_write = '1' and wr_handshaken = '0' then
            legacy_wr_grant <= '1';
            wr_handshaken_n <= '1';
          end if;
          if wr_handshaken = '1' or issue_write = '0' then
            if dma_tran_start = '1' and scatter_gather /= 0 then
              sample_flits <= '1';
              wr_handshaken_n <= '0';
              if coherence /= ACC_COH_FULL then
                if p2p_store = '1' then
                  dma_next <= wait_req_p2p;
                else
                  dma_next <= send_header;
                end if;
              else
                dma_next <= fully_coherent_request;
              end if;
            elsif scatter_gather = 0 then
              sample_flits <= '1';
              wr_handshaken_n <= '0';
              if coherence /= ACC_COH_FULL then
                if p2p_store = '1' then
                  dma_next <= wait_req_p2p;
                else
                  dma_next <= send_header;
                end if;
              else
                dma_next <= fully_coherent_request;
              end if;
            end if;
          end if;
        end if;

      when wait_req_p2p =>
        burst <= '1';
        -- if the consumer has requested more data than the last burst produced,
        -- we skip the wait_req_p2p state and continue sending the next burst
        if skip_wait_p2p_req = '1' then
          dma_next <= send_header;
        elsif p2p_req_rcv_empty = '0' then
          legacy_peer_pop <= '1';
          if count_n_dest = p2p_mcast_ndests then
              sample_flits <= '1';
          end if;
          dma_next <= receive_p2p_length;
        end if;

      when receive_p2p_length =>
        burst <= '1';
        if p2p_req_rcv_empty = '0' then
          if DMA_NOC_WIDTH > ARCH_BITS then
            p2p_length_v := dma_word_pad & p2p_req_rcv_data_out(31 downto dma_word_bits);
          else
            p2p_length_v := p2p_req_rcv_data_out(31 downto 0);
          end if;
          legacy_peer_flit <= header_r;
          legacy_peer_pop <= '1';
          if count_n_dest = p2p_mcast_ndests then
            dma_next <= send_header;
          else
            dma_next <= wait_req_p2p;
          end if;
        end if;

      when send_header =>
        burst <= '1';
        if dma_snd_full_int = '0' and msg /= RSP_P2P then
          dma_snd_data_in_int <= header_r;
          dma_snd_wrreq_int <= '1';
          dma_tran_header_sent <= '1';
          -- Track outstanding non-coherent DMA reads (not page table fetch, not P2P)
          if disjoint_mode = '0' and (msg = DMA_TO_DEV) and tlb_empty = '0' and MAX_DMA_READS > 1 then
            inc_ot_read <= '1';
            read_id_fifo_push <= '1';
          end if;
          if msg = REQ_P2P then
            p2p_src_index_inc <= '1';
            dma_next <= request_length;
          else
            dma_next <= request_address;
          end if;
        elsif p2p_rsp_snd_full = '0' and msg = RSP_P2P then
          --in the case the consumer requested more data than the last burst,
          --we don't need to sample a new header, and can send the same p2p_header
          if skip_wait_p2p_req = '1'  then
            legacy_peer_flit <= p2p_header_r;
          else
            legacy_peer_flit <= header_r;
          end if;
          legacy_peer_push <= '1';
          dma_tran_header_sent <= '1';
          dma_next <= request_data;
        end if;

      when request_address =>
        burst <= '1';
        if dma_snd_full_int = '0' then
          dma_snd_data_in_int <= payload_address_r;
          dma_snd_wrreq_int <= '1';
          if msg = DMA_TO_DEV or msg = REQ_DMA_READ or msg = DMA_FROM_DEV then
            dma_next <= request_length;
          else
            dma_next <= request_data;
          end if;
        end if;

      when request_length =>
        burst <= '1';
        if dma_snd_full_int = '0' then
          dma_snd_data_in_int <= payload_length_r;
          dma_snd_wrreq_int <= '1';
          if msg = DMA_FROM_DEV then
            -- In case of a write, length is not the tail!
            dma_snd_data_in_int(DMA_NOC_FLIT_SIZE - 1 downto DMA_NOC_FLIT_SIZE - PREAMBLE_WIDTH) <= PREAMBLE_BODY;
            dma_next <= request_data;
          elsif disjoint_mode = '1' and (msg = DMA_TO_DEV or msg = REQ_DMA_READ) then
            -- Release the translator on injection. The read descriptor owns
            -- the response until the accelerator accepts its final beat.
            dma_tran_done <= '1';
            read_sent <= '1';
            dma_next <= running;
          elsif tlb_empty = '0' and msg = DMA_TO_DEV and MAX_DMA_READS > 1 then
            -- Non-coherent DMA read: response FSM handles the response
            dma_next <= running;
          else
            -- Page table fetch or P2P or coherent - or classic mode
            -- (MAX_DMA_READS = 1): main FSM handles the response on the
            -- legacy blocking path.
            -- NB the routing condition must match the ot_read accounting in
            -- send_header (msg = DMA_TO_DEV): a coherent read routed to
            -- "running" is never counted, so the response FSM would wait on
            -- ot_read_count = 0 forever while the LLC response sits in the
            -- receive queue - a hard hang in any coherent mode when
            -- MAX_DMA_READS > 1.
            dma_next <= reply_header;
          end if;
        end if;

      when request_data =>
        burst <= '1';
        if msg = RSP_P2P then
          dma_snd_delay <= p2p_rsp_snd_full;       -- for DVFS TRAFFIC policy
        else
          dma_snd_delay <= dma_snd_full_int;       -- for DVFS TRAFFIC policy
        end if;
        if ((msg = RSP_P2P and p2p_rsp_snd_full = '0') or
            (msg /= RSP_P2P and dma_snd_full_int = '0')) then
          write_burst <= '1';
          memory_data_ready <= '1';
          if bufdout_valid = '1' then
            if msg = RSP_P2P  then
              legacy_peer_flit <= payload_data;
              legacy_peer_push <= '1';
            else
              dma_snd_data_in_int <= payload_data;
              dma_snd_wrreq_int <= '1';
            end if;

            -- local accelerator has finished its write burst
            if burst_count = len then
              if p2p_count < rcv_p2p_length and msg = RSP_P2P then
                -- burst length is less than what consumer accelerator requested
                continue_p2p := '1';
              else
                -- burst length matches what consumer accelerator requested
                continue_p2p := '0';
                clear_p2p_count <= '1';
              end if;
	      if p2p_mcast_packet = '1' then
	        clear_burst_count_mcast <= '1';
	      end if;
              clear_burst_count <= '1';
              write_retired <= disjoint_mode;
              dma_tran_done <= '1';
              dma_next <= running;
            -- the amount request by the consumer has been sent, but the accelerator burst is not complete
            elsif burst_count > conv_std_logic_vector(0, 32) and burst_count = rcv_p2p_length and msg = RSP_P2P  then
              continue_p2p := '0';
              if (p2p_count = len) then
                --if burst completes, go back to idle
                dma_next <= running;
                dma_tran_done <='1';
                clear_p2p_count <='1';
              else
                --otherwise wait for another request from the consumer
                increment_p2p_count <= '1';
                dma_next <= wait_req_p2p;
              end if;
              clear_burst_count <= '1';
            else
              increment_burst_count <= '1';
              increment_p2p_count <= '1';
	      if p2p_mcast_packet = '1' then
	        if burst_count_mcast = p2p_mcast_depth then
		  clear_burst_count_mcast <= '1';
		  dma_next <= send_header;
		  continue_p2p := '1';
	        else
		  increment_burst_count_mcast <= '1';
		end if;
	      end if;
            end if;
          end if;
        end if;

      when reply_header =>
        burst <= '1';
        dma_rcv_delay <= dma_rcv_empty_int;       -- for DVFS TRAFFIC policy
        if dma_rcv_empty_int = '0' then
          dma_rcv_rdreq_int <= '1';
          dma_next <= reply_data;
        end if;

      when reply_data =>
        burst <= '1';
        dma_rcv_delay <= dma_rcv_empty_int;       -- for DVFS TRAFFIC policy
        if dma_rcv_empty_int = '0' and tlb_empty = '1' then
          tlb_write <= '1';
          increment_word_count <= '1';
          increment_tlb_count <= '1';
          tlb_wr_data <= dma_rcv_data_out_int(word_count_int * ARCH_BITS + GLOB_PHYS_ADDR_BITS - 1 downto word_count_int * ARCH_BITS);
          if word_count_int = WORDS_PER_FLIT - 1 or tlb_count = bankreg(PT_NCHUNK_REG) - 1 then
            dma_rcv_rdreq_int <= '1';
            increment_burst_count <= '1';
            clear_word_count <= '1';
            if preamble = PREAMBLE_TAIL and tlb_count = bankreg(PT_NCHUNK_REG) - 1 then
              clear_burst_count <= '1';
              clear_tlb_count <= '1';
              tlb_valid <= '1';
              dma_next <= idle;
            end if;
          end if;
        elsif dma_rcv_empty_int = '0' then
          bufdin_valid <= '1';
          read_burst <= '1';
          -- The blocking reply path (classic mode, coherent reads, P2P)
          -- honors the tagged accelerator interface too: echo the
          -- transaction's tag (the TLB tracks it by the id of the
          -- transaction being drained) and mark the last beat of the final
          -- fragment. P2P short reads that continue with another header
          -- are not the end of the transaction.
          bufdin_tag <= acc_tag_from_tlb;
          if preamble = PREAMBLE_TAIL and
             not (msg = REQ_P2P and burst_count < read_length) then
            bufdin_last <= acc_req_last_from_tlb;
          end if;
          if bufdin_ready = '1' then
            dma_rcv_rdreq_int <= '1';
            increment_burst_count <= '1';
            if preamble = PREAMBLE_TAIL then
              --if producer sends less data than requested, then wait for another header
              if msg = REQ_P2P and (burst_count < read_length) then
                  dma_next <= reply_header;
              else
                dma_tran_done <= '1';
                dma_next <= running;
                clear_burst_count <= '1';
              end if;
            end if;
          end if;
        end if;

      when others =>
        dma_next <= idle;

    end case;

    skip_wait_p2p_req_in <= continue_p2p;
    rcv_p2p_length_in <= p2p_length_v;

    ---------------------------------------------------------------------------
    -- Read returns on the disjoint and multi-read paths are mutually
    -- exclusive. Each owns the input FIFO until its response drains.
    ---------------------------------------------------------------------------
    -- The read return and write injection can retire on the same edge.
    if QUEUED_READS and disjoint_busy = '1' then
      dma_rcv_rdreq_int <= queue_rx_pop;
      bufdin_valid <= queue_valid;
      bufdin_last <= queue_last and queue_valid;
      bufdin_data <= queue_data;
      bufdin_tag <= queue_tag;
      if queue_valid = '1' then
        read_burst <= '1';
        burst <= '1';
      end if;
    elsif read_reply = expect_header and dma_rcv_empty_int = '0' then
      dma_rcv_rdreq_int <= '1';
    elsif read_reply = deliver_data then
      if llc_read = '1' then
        dma_rcv_rdreq_int <= buffered_pop;
        reply_flit := buffered_data;
        bufdin_valid <= buffered_valid;
      else
        dma_rcv_rdreq_int <= bufdin_ready and not dma_rcv_empty_int;
        reply_flit := dma_rcv_data_out_int;
        bufdin_valid <= not dma_rcv_empty_int;
      end if;
      bufdin_data <= fix_endian(reply_flit(DMA_NOC_WIDTH - 1 downto 0), read_desc.size);
      bufdin_tag <= read_tag;
      if (llc_read = '1' and buffered_valid = '1') or (llc_read = '0' and dma_rcv_empty_int = '0') then
        read_burst <= '1';
        burst <= '1';
        if get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & reply_flit) = PREAMBLE_TAIL then
          if read_desc.remaining = 0 then
            bufdin_last <= '1';
          end if;
          read_retired <= bufdin_ready;
        end if;
      end if;
    end if;
    case rsp_state is
      when rsp_idle =>
        if dma_rcv_empty_int = '0' and ot_read_count > 0 then
          -- A response header is available and we have outstanding reads
          dma_rcv_rdreq_int <= '1';  -- consume header flit
          sample_rsp_id <= '1';
          if get_dma_tran_id(dma_rcv_data_out_int) = read_id_fifo(read_id_fifo_rd) then
            -- Head-of-line: pass through directly to accelerator
            rsp_next <= rsp_passthru;
          else
            -- Non-HOL: buffer in ROB
            rsp_next <= rsp_buffer;
          end if;
        end if;

      when rsp_passthru =>
        -- Pass-through: data flows dma_rcv -> bufdin (zero overhead for in-order)
        -- acc_tag_lookup_id defaults to rsp_tran_id above
        if dma_rcv_empty_int = '0' then
          bufdin_data <= fix_endian(dma_rcv_data_out_int(DMA_NOC_WIDTH - 1 downto 0), rsp_size);
          bufdin_valid <= '1';
          bufdin_tag <= acc_tag_lookup_result;
          if preamble = PREAMBLE_TAIL then
            bufdin_last <= acc_req_last_lookup;
          end if;
          if bufdin_ready = '1' then
            dma_rcv_rdreq_int <= '1';
            if preamble = PREAMBLE_TAIL then
              dma_tran_done <= '1';
              dma_tran_done_id <= rsp_tran_id;
              dec_ot_read <= '1';
              read_id_fifo_pop <= '1';
              if rob_complete = '1' then
                -- The next transaction was already buffered; drain it
                rsp_next <= rsp_drain;
              else
                rsp_next <= rsp_idle;
              end if;
            end if;
          end if;
        end if;

      when rsp_buffer =>
        -- Buffer non-HOL response: data flows dma_rcv -> ROB
        if dma_rcv_empty_int = '0' then
          dma_rcv_rdreq_int <= '1';
          rob_wr_en <= '1';
          if preamble = PREAMBLE_TAIL then
            -- pragma translate_off
            report "[DMA-RSP] REORDER: fragment " &
              integer'image(to_integer(unsigned(rsp_tran_id))) &
              " fully buffered in ROB (HOL is " &
              integer'image(to_integer(unsigned(read_id_fifo(read_id_fifo_rd)))) &
              ")" severity note;
            -- pragma translate_on
            rsp_next <= rsp_idle;
          end if;
        end if;

      when rsp_drain =>
        -- Drain ROB to bufdin for the (now HOL) buffered transaction
        -- pragma translate_off
        if rsp_state /= rsp_drain then
          report "[DMA-RSP] REORDER: draining ROB for fragment " &
            integer'image(to_integer(unsigned(rob_tran_id))) severity note;
        end if;
        -- pragma translate_on
        acc_tag_lookup_id <= rob_tran_id;
        bufdin_data <= fix_endian(rob_data(to_integer(rob_rd_ptr)), rsp_size);
        bufdin_valid <= '1';
        bufdin_tag <= acc_tag_lookup_result;
        if rob_rd_ptr + 1 = rob_wr_ptr then
          bufdin_last <= acc_req_last_lookup;
        end if;
        if bufdin_ready = '1' then
          if rob_rd_ptr + 1 = rob_wr_ptr then
            -- Last word from ROB
            dma_tran_done <= '1';
            dma_tran_done_id <= rob_tran_id;
            dec_ot_read <= '1';
            read_id_fifo_pop <= '1';
            rsp_next <= rsp_idle;
          end if;
        end if;

      when others =>
        rsp_next <= rsp_idle;
    end case;

  end process dma_roundtrip;

  -- Interrupt over NoC
  irq_send: process (irq, interrupt_full, irq_state, irq_header)
  begin  -- process irq_send
    interrupt_data_in <= irq_header;
    interrupt_wrreq <= '0';
    irq_next <= irq_state;

    case irq_state is
      when idle =>
        if irq = '1' then
          if interrupt_full = '1' then
            irq_next <= pending;
          else
            interrupt_wrreq <= '1';
          end if;
        end if;

      when pending =>
          if interrupt_full = '0' then
            interrupt_wrreq <= '1';
            irq_next <= idle;
          end if;

      when others =>
        irq_next <= idle;
    end case;
  end process irq_send;

  -- Update FSM state
  process (clk, rst)
  begin  -- process
    if rst = '0' then                   -- asynchronous reset (active low)
      dma_state <= idle;
      read_issue <= ri_idle;
      write_issue <= wi_idle;
      release_translation <= '0';
      irq_state <= idle;
      skip_wait_p2p_req <= '0';
      rcv_p2p_length <= (others => '0');
      rd_handshaken <= '0';
      wr_handshaken <= '0';
      -- Response FSM reset
      rsp_state <= rsp_idle;
      ot_read_count <= (others => '0');
      read_id_fifo_rd <= 0;
      read_id_fifo_wr <= 0;
      rsp_tran_id <= (others => '0');
      rob_wr_ptr <= (others => '0');
      rob_rd_ptr <= (others => '0');
      rob_complete <= '0';
      rob_tran_id <= (others => '0');
    elsif clk'event and clk = '1' then  -- rising clock edge
      dma_state <= dma_next;
      read_issue <= next_read_issue;
      write_issue <= next_write_issue;
      -- The scatter/gather TLB consumes the acknowledgement in its header
      -- wait state. The saved ID and packet are already stable on this edge.
      if SPLIT_ISSUE_ENABLED and scatter_gather /= 0 then
        release_translation <= sample_flits and disjoint_busy;
      end if;
      irq_state <= irq_next;
      rd_handshaken <= rd_handshaken_n;
      wr_handshaken <= wr_handshaken_n;
      skip_wait_p2p_req <= skip_wait_p2p_req_in;
      rcv_p2p_length <= rcv_p2p_length_in;
      -- Response FSM state update
      rsp_state <= rsp_next;

      -- Outstanding read counter
      if inc_ot_read = '1' and dec_ot_read = '1' then
        null;  -- simultaneous dispatch + completion: count unchanged
      elsif inc_ot_read = '1' then
        ot_read_count <= ot_read_count + 1;
      elsif dec_ot_read = '1' then
        ot_read_count <= ot_read_count - 1;
      end if;

      -- Read ID FIFO push (dispatch order)
      if read_id_fifo_push = '1' then
        read_id_fifo(read_id_fifo_wr) <= dma_tran_id;
        read_size_fifo(read_id_fifo_wr) <= size_r;
        if read_id_fifo_wr = MAX_DMA_READS - 1 then
          read_id_fifo_wr <= 0;
        else
          read_id_fifo_wr <= read_id_fifo_wr + 1;
        end if;
      end if;

      -- Read ID FIFO pop (completion order)
      if read_id_fifo_pop = '1' then
        if read_id_fifo_rd = MAX_DMA_READS - 1 then
          read_id_fifo_rd <= 0;
        else
          read_id_fifo_rd <= read_id_fifo_rd + 1;
        end if;
      end if;

      -- Sample response transaction ID from header
      if sample_rsp_id = '1' then
        rsp_tran_id <= get_dma_tran_id(dma_rcv_data_out_int);
      end if;

      -- ROB write pointer advance
      if rob_wr_en = '1' then
        rob_wr_ptr <= rob_wr_ptr + 1;
      end if;

      -- ROB read pointer advance during drain
      if rsp_state = rsp_drain and bufdin_ready = '1' then
        rob_rd_ptr <= rob_rd_ptr + 1;
      end if;

      -- ROB completion tracking
      if rsp_state = rsp_buffer and dma_rcv_empty_int = '0' then
        if get_preamble(DMA_NOC_FLIT_SIZE, dma_noc_flit_pad & dma_rcv_data_out_int) = PREAMBLE_TAIL then
          rob_complete <= '1';
          rob_tran_id <= rsp_tran_id;
        end if;
      end if;

      -- Clear ROB state when drain completes
      if rsp_state = rsp_drain and bufdin_ready = '1' then
        if rob_rd_ptr + 1 = rob_wr_ptr then
          rob_complete <= '0';
          rob_wr_ptr <= (others => '0');
          rob_rd_ptr <= (others => '0');
        end if;
      end if;
    end if;
  end process;

  process (clk, rst)
  begin  -- process
    if rst = '0' then                   -- asynchronous reset (active low)
      count_n_dest <= 0;
    elsif clk'event and clk = '1' then  -- rising clock edge
      if dma_state = receive_p2p_length then
        if count_n_dest = p2p_mcast_ndests and p2p_req_rcv_empty = '0' then
          count_n_dest <= 0;
        elsif p2p_req_rcv_empty = '0' then
          count_n_dest <= count_n_dest + 1;
        end if;
      end if;
    end if;
  end process;

  dest_arr_mod : process (clk, rst, dma_state, p2p_req_rcv_rdreq, p2p_dst_x, p2p_dst_y)
  begin
  if rst = '0' then                   -- asynchronous reset (active low)
      p2p_dst_arr_x <= (others => (others => '0'));
      p2p_dst_arr_y <= (others => (others => '0'));
    elsif clk'event and clk = '1' then  -- rising clock edge
      if dma_state = wait_req_p2p and p2p_req_rcv_rdreq = '1' then
        p2p_dst_arr_x(count_n_dest) <= p2p_dst_x;
        p2p_dst_arr_y(count_n_dest) <= p2p_dst_y;
      end if;
    end if;
  end process;

  -- ROB data write (inferred block RAM); not generated in classic mode
  rob_gen: if MAX_DMA_READS > 1 generate
    rob_data_write: process (clk)
    begin
      if clk'event and clk = '1' then
        if rob_wr_en = '1' then
          rob_data(to_integer(rob_wr_ptr)) <= dma_rcv_data_out_int(DMA_NOC_WIDTH - 1 downto 0);
        end if;
      end if;
    end process rob_data_write;
  end generate rob_gen;

  -------------------------------------------------------------------------------
  -- DMA Controller APB Slave
  -------------------------------------------------------------------------------

  -- APB Interface
  pconfig(0) <=  ahb_device_reg (VENDOR_SLD, devid, 0, revision, pirq);
  pconfig(1) <=  apb_iobar(paddr, pmask);
  pconfig(2) <=  (others => '0');

  apbo.prdata <= readdata;
  apbo.pirq    <= (others => '0');      -- IRQ forwarded to the NoC directly
  apbo.pindex  <= pindex;
  apbo.pconfig <= pconfig;

  reg_out: for i in 0 to MAXREGNUM - 1 generate
    bank(i) <= bankreg(i);
  end generate reg_out;

  drive_irq: process (clk, rst)
  begin  -- process drive_irq
    if rst = '0' then                   -- asynchronous reset (active low)
      irq <= '0';
      irqset <= '0';
    elsif clk'event and clk = '1' then  -- rising clock edge
      if irqset = '1' then
        irq <= '0';
      elsif ((bankreg(STATUS_REG)(STATUS_BIT_DONE) or
              bankreg(STATUS_REG)(STATUS_BIT_ERR)) = '1' and
             irqset = '0') then
        irq <= '1';
        irqset <=  '1';
      end if;
      if ((bankreg(STATUS_REG)(STATUS_BIT_RUN) or
           bankreg(STATUS_REG)(STATUS_BIT_DONE) or
           bankreg(STATUS_REG)(STATUS_BIT_ERR)) = '0') then
        -- Equivalent to clear IRQ
        irqset <= '0';
      end if;
    end if;
  end process drive_irq;

  -- rd/wr registers
  process(apbi, bankreg)
    variable addr : integer range 0 to MAXREGNUM - 1;
  begin
    addr := conv_integer(apbi.paddr(8 downto 2));

    bankin <= (others => (others => '0'));
    sample <= (others => '0');

    -- Clear TLB when page table address is updated
    tlb_clear <= '0';

    -- if apbi.paddr(7) = '0' then
      sample(addr) <= apbi.psel(pindex) and apbi.penable and apbi.pwrite;
      if addr = PT_ADDRESS_REG then
        tlb_clear <= '1';
      end if;
    -- end if;
    bankin(addr) <= apbi.pwdata;
    readdata <= bankreg(addr);
  end process;

  -- Status register
  cmd_status: process (clk, rst)
  begin  -- process cmd_status
    if clk'event and clk = '1' then  -- rising clock edge
      if rst = '0' then                   -- asynchronous reset (active low)
        bankreg(STATUS_REG) <= (others => '0');
      elsif sample_status = '1' then
        bankreg(STATUS_REG) <= status;
      end if;
    end if;
  end process cmd_status;

  -- Other registers
  registers: for i in 0 to MAXREGNUM - 1 generate
    written_from_noc: if i /= STATUS_REG and available_reg_mask(i) = '1' generate
      process (clk)
      begin  -- process
        if clk'event and clk = '1' then  -- rising clock edge
          if rst = '0' then                   -- synchronous reset (active low)
            bankreg(i) <= bankdef(i);
          elsif i = YX_REG then
            bankreg(i)(2 * YX_WIDTH - 1 downto 0) <= local_y & local_x;
            if sample(i) = '1' then
              bankreg(i)(31 downto 2  * YX_WIDTH) <= bankin(i)(31 downto 2 * YX_WIDTH);
            end if;
          elsif sample(i) = '1' and rdonly_reg_mask(i) = '0' then
            bankreg(i) <= bankin(i);
          end if;
        end if;
      end process;
    end generate written_from_noc;
  end generate registers;

  unused_registers: for i in 0 to MAXREGNUM - 1 generate
    not_available: if available_reg_mask(i) = '0' generate
      bankreg(i) <= (others => '0');
    end generate not_available;
  end generate unused_registers;

  mon_dvfs.clk <= clk;
  mon_dvfs.vf <= "1000";
  mon_dvfs.transient <= '0';

  noc_delay <= dma_snd_delay or dma_rcv_delay or (producer_busy and p2p_rsp_snd_full);
  acc_idle <= '1' when dma_state = idle and bankreg(CMD_REG)(CMD_BIT_START) = '0' else '0';
  mon_dvfs.acc_idle <= acc_idle;
  mon_dvfs.traffic <= noc_delay;
  mon_dvfs.burst <= burst or producer_busy;

  -----------------------------------------------------------------------------
  -- Direct acc access
  -----------------------------------------------------------------------------

  acc_activity <= bankreg(STATUS_REG)(STATUS_BIT_RUN);

end rtl;
