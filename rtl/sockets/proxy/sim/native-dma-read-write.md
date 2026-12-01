# Concurrent reads and writes in the ESP native DMA socket

Stage 1 allows one read and one independent write per accelerator in each native DMA coherence mode. The functional milestone is a write packet making progress while read data is outstanding, including a cycle in which the accelerator transfers both payloads. ESP already has separate FIFOs for outgoing DMA requests on NoC6 and incoming replies on NoC4. Read requests and write packets still share one outgoing FIFO. [Accelerator tile queues](https://github.com/sld-columbia/esp/blob/927ae88a5ab7f14b90c113ddefc277803adaaae5/rtl/sockets/queues/acc_tile_q.vhd#L318-L370)

## Stage 1 implementation and results

For a native accelerator that guarantees disjoint physical read and write ranges during overlap, set `disjoint_dma="1"` on its accelerator XML element and regenerate the socket. The attribute defaults to false. The opt-in applies to every invocation of that accelerator. It adds no software register or accelerator port. P2P and page-table loading use their existing paths. Software selects coherence for each invocation through the existing register. The generator was exercised with the stock vecadd RTL metadata both with and without the attribute.

The socket can grant one read and one write descriptor on the same edge. Each retains its address cursor, remaining length and transfer size. They share the original TLB RAM, translator and outgoing packet builder. Arbitration alternates eligible directions at packet boundaries, with a maximum of 256 data flits per packet (16 for LLC/recall reads) and additional fragmentation at scatter-gather boundaries. An open write packet must be allowed to finish before another read header can use that FIFO. Independent return logic delivers read data under backpressure and can retire on the same edge as the write tail. The write slot retires when its final payload enters the outgoing FIFO or the private L2 accepts the final store. Software reset and DONE wait for the socket to drain the accepted work. A posted write may still be in flight at the memory target.

| Programmed mode | Read and write paths |
| --- | --- |
| None | Read replies and outgoing writes use the uncached DMA planes. |
| LLC and recall | The shared LLC DMA request queue carries read headers and write packets. A 16-flit socket buffer can absorb an entire read fragment even if the accelerator stops accepting data. This lets the LLC finish its reply and service a waiting write. Coherent write packets carry their length implicitly in the tail. |
| Full with private L2 | The socket issues commands to the private cache. Read data arrives without a NoC header. The L2 bridge retains an independent store address and arbitrates cache requests with line reads. It can write while a fetched line waits for the accelerator. DONE waits for the existing cache flush or fence acknowledgement. |
| Full without private L2 | ESP maps full to recall and uses the LLC DMA path. When the SoC has no LLC, ESP maps every programmed mode to none. |

The disjoint guarantee applies to physical byte ranges, including addresses reached through scatter-gather translation. Disjoint words may share a cache line. An invocation uses its selected coherence mode until it drains. The opt-in permits concurrent transfers and preserves each mode's existing software cache maintenance and visibility rules.

The following are **simultaneous accelerator payload handshakes** for a 64-flit input and 64-flit output followed by output readback. The released AXI proxy drove a stateful AXI target through the test fixture. The fixture connected the socket and proxy with bounded FIFOs. The memory and accelerator shared a clock.

| Memory endpoint | Addressing | Serialized socket | Disjoint socket |
| --- | --- | ---: | ---: |
| AXI proxy, multi-outstanding enabled | Scatter-gather | 0 cycles | 60 cycles |
| AXI proxy, multi-outstanding enabled | Direct | 0 cycles | 55 cycles |

The 22 Questa runs comprised two TLB runs and twenty native-socket runs, using both generated read depths (1 and 2), the two addressing modes, a directed packet responder, and the actual `noc2aximst` proxy. Coverage includes output readback with the memory switch off, same-cycle descriptor acceptance and retirement, stable last/tag/data under stalls, a writer finishing while its reader is stalled, early DONE, reset/restart with an open write packet, and service of a later read between packets of a 600-flit write. The disjoint path allows one outstanding read fragment at either configured depth. These were 64-bit CPU and DMA tests with 32-bit physical addresses. The fixture measures socket-level overlap. Application speedup, full-SoC routing and FPGA operation need separate measurements.

To repeat the regressions, build the VC707 simulation work library from this branch, run `run_tlb_tb.sh <modelsim-directory>` and `run_dma_tb.sh <modelsim-directory>` from this directory, then repeat with the other value of `CONFIG_DMA_MAX_READS`. The AXI fixture selects the memory-proxy setting independently in each simulation.

### Cache-enabled regression

Run `rtl/sockets/proxy/sim/run_dma_tb.sh <modelsim-workspace> --coherent` against a compiled cache-enabled 64-bit ESP workspace with 128-bit lines, a 64-bit external memory link, the cache RTL and vendor memory models. The fixture instantiates the production private-L2 bridge, memory-tile LLC wrapper and cache controllers, connects them with eight-flit FIFOs, and models external RAM. An external-link elaboration fix gives the LLC AXI write-response ready signal one driver per interface selection.

The tests exercise both addressing modes, disjoint DMA enabled and disabled, all four register settings and the full-to-recall fallback. They check readback, stable data under stalls, completion with a blocked reader, a writer finishing while read data is held, page and cache-line boundaries, and an ownership handoff between the private cache and the LLC DMA port. The MESI LLC-only handoff flushes the private producer. The MESI recall test reads an unflushed private owner. A Spandex producer finishes its release fence so stores can leave the private combining buffer. Both hierarchies then overwrite the data over LLC DMA and read it back through private L2. An additional test updates one word after a private read and checks both words in the line. The memory fixture checks that forwards reach private cache ID 1. A separate packet-level test writes two 32-bit subwords and reads the whole line from native DMA device ID 193, checking its destination and the two untouched subwords. The test drives the cache interfaces directly. CPU software and FPGA timing are outside this fixture.

On ESP's MESI RTL, LLC and recall each transferred both payloads on three cycles of the 64-read/64-write case with either addressing mode. With a private L2, reads and writes interleaved but the cold-cache run had zero same-cycle beats. A separate test held a valid read beat, issued an independent write, and observed both payload handshakes on the same cycle. These observations characterize functional concurrency. Application speedup needs a separate benchmark.

### Spandex cache configuration

For the Stratus Spandex implementation, initialize the cache submodules and the Stratus accelerator headers, run `make l2_spandex-hls llc_spandex-hls` in the configured SoC directory, then regenerate SocketGen and compile the simulation workspace. The tested configuration uses a four-way, 512-set private L2 and an eight-way, 1,024-set LLC, a 128-bit line and 64-bit architecture, DMA and external memory interfaces. ESP requires the private accelerator cache's DMA width to match the architecture width. The fixture uses the default Spandex request policy (`SPANDEX_REG = 0`).

The companion Spandex revision uses 32-bit units for DMA lengths, offsets and counts. Directory ownership masks remain in processor words. During DMA recall the LLC reads owner IDs from the resident line, retains its data while waiting for sharer acknowledgments, and admits a new DMA line when directory transactions have drained. The ESP port declarations match the synthesized cache interfaces. Regenerate the LLC RTL from the companion revision when switching from older generated hardware.

### Verification totals

All 134 Questa runs passed on ESP `8cd731442` with `esp-caches@18c1088f4` and `spandex-caches@0eb176cc9`. Each configuration was compiled at read depths one and two.

| Configuration | Native socket | Mixed-width DMA readback | TLB | Total |
| --- | ---: | ---: | ---: | ---: |
| Cache-disabled ESP | 20 | — | 2 | 22 |
| MESI RTL | 52 | 2 | 2 | 56 |
| Stratus-generated Spandex | 52 | 2 | 2 | 56 |

For the 64-read/64-write case, Spandex LLC and recall each transferred both payloads on three cycles with scatter-gather and one cycle with direct addressing. The full-coherence cold-cache run interleaved transfers and had zero same-cycle beats. At both depths and for both cache families, the directed test produced simultaneous payload handshakes in each coherent mode. A second test let a 96-beat write finish with a 128-beat read pending and its receiver stalled. CPU workloads, optional Spandex request policies, whole-SoC simulation and FPGA measurements remain separate from this matrix.

## Incremental hardware cost

Run `vivado -mode batch -source <path-to-this-directory>/synth_dma_area.tcl -tclargs <vc707-build-directory> <output-directory>` with the generated SoCGen and SocketGen packages. The fixture exposes the native socket I/O, uses two fixed memory-tile destinations, 16 TLB entries, scatter-gather and a 10 ns clock. The comparison uses VC707 part `xc7vx485tffg1761-2`, a 64-bit DMA NoC and read depth one.

Vivado 2023.2 reported the following for the original non-coherent-only revision `e672028b1` with the LLC disabled.

| Resource | Disjoint DMA off | Disjoint DMA on | Increment |
| --- | ---: | ---: | ---: |
| Slice LUTs | 7,068 | 7,550 | +482 (+6.8%) |
| Slice registers | 4,926 | 5,068 | +142 (+2.9%) |
| Block RAM tiles | 0 | 0 | 0 |
| DSPs | 0 | 0 | 0 |

Estimated setup slack at 10 ns went from +5.492 ns to +5.349 ns. The fixture exposes all socket ports and uses the default register masks. These are pre-placement figures for this configuration. Board-level frequency and application performance require implementation and workload measurements.

With the LLC enabled at depth one, the current socket uses 7,493 slice LUTs and 4,926 registers with disjoint DMA off, and 8,006 LUTs and 5,069 registers with it on. The increment is 513 LUTs (6.8%) and 143 registers (2.9%). Both runs used zero BRAM and DSPs. Estimated setup slack was +5.991 ns and +6.023 ns respectively. The synthesis top includes the socket and its TLB. The private-L2 bridge and the memory tile sit outside this measurement.

## Split request issue at one descriptor per direction

The checkpoint `native-dma/split-issue` uses RTL commit `c4256cf3a`. Set both `disjoint_dma="1"` and `split_dma_issue="1"` on the native accelerator XML element and regenerate the socket. Omitting the second attribute selects the stage 1 shared issue controller. No software changes are required.

The read and write issue FSMs arbitrate for one translator. Once the socket captures the current fragment in its packet registers, it releases the translator. The other FSM can translate its descriptor while the first transmits or waits for the FIFO, private cache or accelerator. The next result waits in the translator until the outgoing packet registers are free. A packet retains the output through its last flit. Read retirement still follows the final accepted return beat. Write retirement still follows the last accepted write beat. Overlapping physical ranges require the ordered path.

D6 opens a 64-flit write packet, stalls its producer, submits a disjoint read and then releases the writer. The test checks packet order, payload delivery and the edge-to-edge interval from the accepted write tail to the accepted read header. With scatter-gather that interval fell from 9 cycles to 2. With direct addressing it fell from 4 to 2. Both read-depth builds passed.

D1 submits 64 input and 64 output flits and then reads back the output. The cycle window begins before request acceptance and ends when the scoreboard observes both streams complete. It excludes the subsequent readback. Write completion for this window is measured at the AXI write-data interface on the AXI fixture and at the socket data handshake on the cache fixtures. All pairs below use the same backend, seed, workload and harness.

| D1 endpoint, depth 1 | Addressing | Shared issue cycles | Split issue cycles |
| --- | --- | ---: | ---: |
| Uncached AXI proxy, multi-outstanding enabled | Scatter-gather | 90 | 89 |
| Uncached AXI proxy, multi-outstanding enabled | Direct | 86 | 85 |
| MESI LLC or recall | Scatter-gather | 557 | 554 |
| MESI full with private L2 | Direct | 1,130 | 1,131 |
| Spandex LLC or recall | Scatter-gather | 718 | 718 |
| Spandex full with private L2 | Scatter-gather | 1,302 | 1,292 |

The local kit includes the complete cycle and overlap tables. Each variant passed 134 Questa runs across both configured read depths, direct and scatter-gather addressing, all four coherence settings, MESI, Spandex and the full-to-recall fallback. The three variants were the original stage 1 RTL, the new revision with the split disabled and the new revision with it enabled. The historical bench adapter removes the extra generic association from the DUT instantiation. The same stimuli and scoreboards apply to all three. The four native XML combinations were also exercised through SocketGen.

The VC707 socket-plus-TLB synthesis uses Vivado 2023.2, read depth one, scatter-gather and a 10 ns clock. All rows below enable disjoint DMA. The historical RTL and the shared controller on the new revision have different synthesis mappings. Use the within-revision delta to estimate the incremental split and the historical columns to recover the change a user would see between tags.

| Configuration | Stage 1 LUT / FF | New revision, shared LUT / FF | New revision, split LUT / FF | Split increment on new revision | Estimated WNS, shared → split |
| --- | ---: | ---: | ---: | ---: | ---: |
| LLC disabled | 7,293 / 5,058 | 7,474 / 5,058 | 7,829 / 5,065 | +355 LUT, +7 FF | +5.325 → +5.642 ns |
| LLC enabled | 8,006 / 5,069 | 7,558 / 5,069 | 7,626 / 5,076 | +68 LUT, +7 FF | +6.037 → +6.085 ns |

Every row used zero BRAM and DSPs. These are pre-placement estimates at socket scope. The targeted handoff improves in both addressing modes. The balanced transfer shows smaller gains that depend on the downstream endpoint, including a one-cycle regression on MESI full/direct. Leave split issue selectable for the queued-read comparison. Hold its setting fixed when varying queue depth.

## Stage 2a. Two disjoint reads alongside one write

The checkpoint `native-dma/stage2a` uses RTL commit `0ac4a40eb`. Set `disjoint_dma="1" disjoint_read_depth="2"` on the accelerator XML element and regenerate its socket. The depth defaults to one. Either setting works with shared or split issue. `CFG_DMA_MAX_READS` independently controls the older socket path. The accelerator must guarantee disjoint physical ranges for concurrent operations.

The socket can issue two reads before either reply finishes and deliver their data to the accelerator in descriptor order. Each read slot reserves storage for one complete fragment of up to 256 flits. Only the final fragment of a descriptor may overlap its successor. Uncached replies carry the slot ID. LLC and recall replies carry the origin coordinates, with FIFO ordering for replies from one LLC. The private L2 accepts one command behind its active read and returns each untagged stream in order. Write credit still returns at final write injection or private-store acceptance.

The regression recorded 584 passing testbench runs in 24 configurations covering both read depths, both issue controllers, both legacy depths, direct and scatter-gather addressing, and the no-cache, MESI and Spandex fixtures. The latter two exercised none, LLC, recall, full with a private L2 and the full-without-L2 fallback. Directed cases include reversed tagged replies, reversed untagged replies from two modeled LLC origins, a stalled read sink with a full fragment, forward write progress, same-edge read retirement and slot reuse, early DONE, and software reset with two live reads followed by restart. A separate 73 runs used the preceding split-issue RTL. All 38 matched depth-one workload configurations reproduced the predecessor's measured cycles.

The Q1 workload sends eight independent 16-beat reads and one independent eight-beat write on a 64-bit socket. The table fixes split issue, scatter-gather, and legacy read depth one. Cycles cover request submission through observed completion of all nine transfers. Each depth-two result reached two issued reads at the socket's memory-packet or private-L2 command interface. Only the AXI measurement separately counts accepted bursts at the memory endpoint between AR and RLAST.

| Endpoint | One read, cycles | Two reads, cycles |
| --- | ---: | ---: |
| Uncached multi-outstanding AXI, target accepts two bursts | 328 | 189 |
| Uncached multi-outstanding AXI, target accepts one burst | 328 | 245 |
| MESI LLC or recall | 764 | 686 |
| MESI full, private L2 | 1,413 | 1,415 |
| Spandex LLC or recall | 971 | 881 |
| Spandex full, private L2 | 1,884 | 1,839 |

The first row reduces elapsed cycles by 42.4% (1.74× speedup). The simulator observed two uncompleted AXI bursts. Accelerator-ready cycles spent waiting for read data fell from 192 to 60. An enabled queue also incurred a two-cycle regression on MESI full in this trace. These results measure the specified RTL workload. Application speedup and board timing require separate measurements.

Vivado 2023.2 synthesized both depths for VC707 at 10 ns. The socket includes its TLB. The separate bridge measurements expose the private L2 interface and black-box its unchanged cache core. All four pairs used zero DSPs.

| Scope | LUTs, 1 → 2 | Registers, 1 → 2 | BRAM tiles, 1 → 2 | Pre-placement WNS in ns, 1 → 2 |
| --- | ---: | ---: | ---: | ---: |
| Socket, LLC disabled | 7,537 → 7,935 | 5,065 → 5,242 | 0 → 1 | +6.029 → +4.849 |
| Socket, LLC enabled | 8,047 → 8,414 | 5,076 → 5,257 | 0 → 1 | +6.029 → +4.528 |
| MESI private L2 bridge | 774 → 878 | 717 → 782 | 0 → 0 | +7.207 → +6.617 |
| Spandex private L2 bridge | 999 → 1,037 | 1,018 → 1,083 | 0 → 0 | +7.265 → +6.625 |

### Ordinary arbitration and a P2P producer waiting for its consumer

With a write held pending and 24 consecutive disjoint reads offered, all 24 read headers preceded the write on both the historical read-only checkpoint and the current fallback path. With disjoint DMA enabled, exactly one read header preceded the write at either read depth and with either issue controller. The preference changes when the socket captures a fragment. Packet size and downstream backpressure still affect elapsed time.

Dynamic P2P writes take the legacy sequencer even with split issue enabled. An accepted producer write can park that sequencer in `wait_req_p2p`. In five uncached configurations, a continuously asserted ordinary memory read received no grant during all 128 cycles the consumer was absent, although NoC6 was ready throughout. Neither outgoing FIFO received a flit during the wait. Supplying the consumer request released the sequencer and both eight-beat payloads passed their scoreboards. The producer response uses the opposite outgoing queue from ordinary memory requests. The FIFO mapping reverses in LLC and recall. The evidence is a socket-level simulation of dynamic P2P in uncached mode.

An independently recoverable P2P change can retain the producer descriptor and peer request state on the write side, including multicast destinations and remaining consumer length. The memory-read issuer must remain available while the consumer is absent. Acquire resources shared with the read issuer only when there is a packet ready to start, and preserve ownership of an open packet through its tail. Use the same stimulus with the consumer withheld until the ordinary read completes to verify the fix.

The sibling recovery kit `esp-native-dma-checkpoints/stage2a` contains the tagged sources, replay inputs, arbitration and P2P traces, raw Vivado reports and paired measurements in `cycles.csv` and `area.csv`.

## Stage 2b. Two disjoint writes

RTL commit `ab61b0207` adds one optional pending write descriptor. Select `disjoint_dma="1" disjoint_write_depth="2"` in the native accelerator XML. The independent read-depth, issue-controller and legacy settings retain their defaults. The accelerator may change its descriptor fields immediately after a grant and must supply the untagged write data in descriptor order. The physical address sets of concurrent transfers must be disjoint.

The write head retains its address, remaining length and size through stalls and across all fragments. Its credit is released when its final data beat enters the outgoing DMA FIFO or is accepted by the private L2. A new descriptor can take the released slot on that same edge, including when a second descriptor is already waiting. Only the head uses the translator and packet registers for writes. An open write packet owns its output through the tail. Read/write preference still changes at fragment capture. Software reset and DONE account for both write slots and the existing read slots. The completion boundary for a posted write is unchanged.

### Functional evidence and observed concurrency

W1 issues eight independent eight-beat writes and two independent eight-beat reads. A stateful readback checks the 64 written words. W2 holds the producer and sink, fills both write slots (and both read slots when enabled), then offers a third write while the oldest crosses a fragment boundary. The bench checks that the 257th accepted write beat releases the credit, that the next slot is granted on precisely that edge, and that early DONE drains the remaining work. W3 holds two writes through a software reset request, then checks drain and restart. Existing mode, cache ownership, partial-store, two-LLC routing, AXI proxy and TLB tests also run.

| Interface | What the simulation establishes |
| --- | --- |
| Accelerator | At write depth two the IP receives two grants before the first descriptor's final data beat. At depth one it receives one. |
| Uncached packet output | One packet at a time owns the output FIFO. Both write depths reach two accepted AXI AWs before a B response with the delayed-response target. The socket has no B input. |
| LLC and recall | The fixture counts from socket header injection through consumption of the tail by the LLC wrapper. W1 reaches two packets in this interval with either write depth. Readback verifies the final data. |
| Full with private L2 | The bridge accepts one store stream at a time, from command handshake through final accepted data beat. The additional descriptor waits in the socket. The normal completion sequence retains its flush/fence. Full without a private L2 takes the recall path. |

Across 48 configurations, 1,168 testbench runs passed on the 64-bit no-cache, MESI and Spandex fixtures. Each tuple of read depth, write depth, issue controller, cache backend and legacy depth uses an independent work library. Six Stage 2a controls contributed another 146 runs with the same Stage 2b stimulus. All 76 paired depth-one-write measurements reproduced the predecessor. The comparison includes direct and scatter-gather addressing and all runtime coherence modes.

### Matched performance and synthesis

W1 times the interval from the initial simultaneous read/write submission through observed completion of both data streams. It excludes later drain, readback and DONE. These pairs use scatter-gather, split issue, two disjoint read slots and legacy read depth one. AXI completion in the timed window uses the W handshake at the slave. Cache-mode timing uses the socket data handshake. The AXI target can hold two writes and releases B 48 clocks after each WLAST.

| Endpoint | One write, cycles | Two writes, cycles |
| --- | ---: | ---: |
| Uncached multi-outstanding AXI | 233 | 260 |
| MESI LLC or recall | 260 | 260 |
| MESI full with private L2 | 990 | 918 |
| Spandex LLC or recall | 330 | 330 |
| Spandex full with private L2 | 764 | 722 |

The result depends on the request sequence. On the same uncached AXI fixture, removing both reads gave 209 cycles at depth one and 208 at depth two. With the reads present the deeper queue allowed the driver to submit its second read earlier. Its header preceded the fourth write at depth two and followed the fourth write at depth one. The measured mixed workload took longer with the deeper queue. These measurements use the fixture's bounded request FIFO and delayed AXI B channel. Board workloads and integrated timing require separate evaluation.

Vivado 2023.2 synthesized the socket and TLB out of context for VC707 at 10 ns. Each pair fixes the read depth and compares one write slot with two. The existing private cache bridge and memory tile require no Stage 2b production changes.

| LLC | Read slots | LUTs, 1 → 2 writes | FFs, 1 → 2 writes | BRAM tiles, 1 → 2 writes | Estimated WNS in ns, 1 → 2 writes |
| --- | ---: | ---: | ---: | ---: | ---: |
| off | 1 | 7,455 → 7,390 | 5,065 → 5,127 | 0 → 0 | +6.010 → +5.851 |
| off | 2 | 8,121 → 7,685 | 5,243 → 5,304 | 1 → 1 | +4.861 → +4.877 |
| on | 1 | 8,064 → 7,854 | 5,076 → 5,138 | 0 → 0 | +6.035 → +5.831 |
| on | 2 | 7,887 → 7,971 | 5,259 → 5,320 | 1 → 1 | +4.580 → +4.387 |

Every row used zero DSPs. The write queue adds 61–62 flip-flops, with no additional BRAM in these builds. LUT deltas include changes in synthesis mapping. At two read slots and one write, the preceding Stage 2a tag used 7,935 LUTs and 5,242 FFs without an LLC, and 8,414 LUTs and 5,257 FFs with an LLC. At one read and one write the predecessor used 7,537 LUTs and 5,065 FFs without an LLC, and 8,047 LUTs and 5,076 FFs with an LLC. The paired regression above checked the default write-depth behavior independently of these changes in mapped area. Integrated tile resources and routed timing require separate builds.

The sibling kit `esp-native-dma-checkpoints/stage2b` contains both tagged source trees and all three pinned submodule bundles, plus the generated inputs, reports, comparison CSVs and scripts to replay the tests. The separate P2P change follows this checkpoint. Preserve each historical tag when creating and verifying its P2P variant.

## Independent P2P producer

A native P2P write can wait for its consumer while the accelerator issues an ordinary memory read. The producer keeps its descriptor, consumer lengths and multicast destinations in the socket. It consumes consumer requests from the existing P2P request FIFO and sends replies on the P2P response FIFO. It injects a response header when it can also accept the first accelerator data beat. An open response can stall under NoC backpressure while ordinary reads continue on their own queue. No memory-tile change is required.

Native accelerator XML enables this producer by default. Use `independent_p2p_write="0"` to synthesize the previous producer on the same stage. The ordinary memory packet arbitration policy belongs to that stage. Memory writes and P2P writes still consume one untagged accelerator write stream in grant order. DONE and software reset drain an accepted producer descriptor. A peer that never supplies the promised credit can therefore delay job completion.

The local tag family `native-dma/p2p-<stage>` pairs each of nine historical designs with its producer fix. The sibling kit `esp-native-dma-checkpoints/p2p` contains the exact parents, sources, generated inputs, build instructions and raw Questa/Vivado reports. Its progress trace delays a single consumer by 128 cycles while the Stage 2b socket with split issue, two read slots and two write slots reads eight uncached beats. Enabling the producer changes the read grant from cycle 141 to cycle 1, read completion from 160 to 20, and completion of both transfers from 160 to 141. These measurements cover one directed 64-bit workload.

The four producer coherence modes were tested with a protocol-driven peer. A separate Stage 2b probe exposes an existing issue in the fully coherent receiving socket with a private L2. An accelerator-issued P2P read asserts the cache write command for both direct and scatter/gather addressing. This affects end-to-end transfers using that receiver and requires a separate consumer-side change.

## Recoverable implementations and comparison protocol

Use one cumulative feature branch per implementation step. Cut each branch from the preceding accepted checkpoint. Give every accepted RTL revision an annotated tag. Keep tags at their original commits and pin dependent repositories through their ESP gitlinks. Use a separate commit for measurements so a report edit does not change the hardware reference. The stage 1 checkpoint includes its report, and its RTL matches `8cd731442`.

| Existing checkpoint | ESP revision | Capability |
| --- | --- | --- |
| `2026.2.0` | `927ae88a5` | Public release baseline |
| `native-dma/base-dev` | `e742c5e24` | Development base used for the port |
| `native-dma/read-only` | `5f99c82e7` | Collaborator's port, including two outstanding noncoherent reads with scatter-gather at depth two |
| `native-dma/duplex-none` | `e672028b1` | One disjoint read and one write on the uncached path |
| `native-dma/duplex-mesi` | `3b2ffd1da` | One read and one write across the four runtime modes with MESI |
| `native-dma/stage1` | `4f64639c9` | Verified stage 1 with MESI and Spandex, pinning companion `0eb176cc9` |
| `native-dma/split-issue` | RTL `c4256cf3a` | Independent read and write issue FSMs, one disjoint descriptor per direction |
| `native-dma/stage2a` | RTL `0ac4a40eb` | Two disjoint reads and one write, ordered delivery across the supported coherence modes |
| `native-dma/stage2b` | RTL `ab61b0207` | Independently selectable depths of one or two for disjoint reads and writes |

The local recovery kit is in the sibling directory `esp-native-dma-checkpoints/stage1`. It contains Git bundles for ESP, both cache repositories and the Stratus headers, a full-SHA checkpoint manifest, generated simulation inputs and the Spandex RTL used in validation, logs and the two socket area report pairs. Run its `restore.sh <tag> <new-directory>` to recover a version with the matching cache sources. Run its `replay.sh` to rebuild the native regressions from that checkout. Each run gets its own output directory. The split checkpoint has its own offline kit in `esp-native-dma-checkpoints/split-issue`, with both tagged source trees, the matched test harness, the raw reports and the paired measurements. The queued-read branch starts at `native-dma/split-issue` and retains both issue controllers.

### Isolating each hardware change

| Checkpoint | New behavior | Controlled comparison |
| --- | --- | --- |
| Stage 2a (verified) | Two disjoint reads and one write across the supported modes. | Read depths 1 and 2 on the same revision, with write depth 1. Historical control uses the preceding fixed-depth split-issue checkpoint. |
| Stage 2b (verified) | Two disjoint write descriptors with per-path completion measurements. | Synthesize and run (read, write) depths (1,1), (Q,1), (1,Q), and (Q,Q). Record accepted descriptors, in-flight downstream requests and observed completions separately. Report the effective depth on paths that serialize downstream. |
| Stage 3a | Establish correct ordering for intersecting physical ranges using conservative serialization and the appropriate completion or read-capture event. | Run the disjoint corpus on both stages. Run dependent traces on implementations that support their ordering contract. Check RAW, WAR, WAW, scatter-gather aliases and partial writes. |
| Stage 3b | Allow independent work past a pending dependency using physical-range tracking. | At equal queue depths and completion semantics, compare conservative ordering and range tracking on identical disjoint, partial-overlap and full-overlap traces. |

Q is a chosen synthesis depth, initially 2. Compile-time controls allow individual queues or hazard logic to be removed for the area comparison. Check the synthesized structure and record the feature-off result on each revision. Also compare that result against the predecessor to expose any cost introduced by shared control logic. Use a separate prerequisite commit for changes such as cache fixes or tool compatibility, and use the same prerequisite on both sides of a paired experiment. Where an earlier checkpoint lacks a cache interface or workload contract, mark the cell unavailable. A compatibility backport gets its own revision and result row.

### Recording a comparable run

- **Freeze the experiment separately from the RTL.** Record the DUT and submodule SHAs, harness SHA, accelerator and software versions, workload, generated configuration, build commands, tool versions, target part, requested clock, timing constraints, seeds and implementation directives. Use one version of the driver, scoreboard and measurement window for an entire comparison. If a port changed, version a thin adapter and compile the DUT from the selected checkout. Historical testbench pass counts establish functionality for a checkpoint. Throughput comparisons need the same workload and instrumentation across checkpoints.
- **Hold the platform fixed within a pair.** Match the cache hierarchy, runtime coherence mode, DMA and NoC widths, memory-proxy setting, addresses, addressing mode, transfer sizes, stalls and memory mapping. Sweep balanced reads and writes on independent targets first, then shared-target contention, directional imbalance, short transfers and backpressure. Keep Bambu–SODA as a separate application-level comparison once the native hardware is accepted.
- **Measure time and hardware at consistent boundaries.** Report verified end-to-end cycles, useful bytes per cycle by direction, simultaneous handshakes, stalls and peak in-flight counts. For the balanced workload also report the fraction of the isolated read/write overlap opportunity recovered. Compare LUTs, FFs, BRAM and DSPs at socket scope and at integrated accelerator and memory tile scope, including private-L2 and LLC changes. A common SoC top captures total system cost. Report synthesis estimates separately from routed utilization and timing. Compare absolute values, adjacent-stage deltas and cumulative deltas from a named baseline.
- **Archive each accepted checkpoint.** Keep the tag, source bundles for local-only commits, manifest, generated inputs, raw measurements and checksums together. Copy accepted archives to a second storage location for machine-loss recovery. Restore into a clean checkout and run the applicable regression before using the point in the comparison. Record the variant settings and paths to raw logs/reports with each result row. Existing stage 1 area figures are out-of-context socket-plus-TLB estimates. The campaign still needs integrated area, routed timing and application measurements.

### Ordering and completion requirements

| Stage | Contract and implementation | Evidence to collect before moving on |
| --- | --- | --- |
| 2. Multiple disjoint transactions | Add bounded descriptor queues and per-mode completion credits. Non-coherent responses can use the native transaction ID. For LLC/recall, establish how to match responses from different memory tiles. For the private L2, track command order on its untagged return stream. Preserve per-direction ordering and define when a posted write releases its credit. | Fill and wrap every queue, stall one direction, return tagged reads in reverse order and combine same-cycle completion and allocation. Show that deeper queues increase measured in-flight transactions; compare useful bytes per cycle and area against stage 1 with the same clock and configuration. |
| 3. Overlapping physical ranges | Define ordering at descriptor acceptance, including a tie-break for simultaneous commands. Preserve the order of conflicting translated fragments at the socket. Enforce RAW, WAR and WAW through the relevant observation point for each path. The AXI proxy, LLC and private L2 have different write-completion and read-capture interfaces. Start with conservative stalls and evaluate a physical-range scoreboard if false dependencies cost throughput. | Check partial overlaps, scatter-gather aliases, delayed AXI B responses, delayed read data and the final bytes in RAM. At equal queue depth, compare disjoint-only, conservative ordering and range tracking for LUTs, registers, BRAM, timing and throughput. Include separate results for disjoint, partially overlapping and fully overlapping streams. |

## Release and development baseline

| Revision inspected on 2026-11-30 | Role |
| --- | --- |
| Local `heep-main` at `f3dba6e2a` | Diverges from public main at `009a3f5ba` (2025.1.0). There are 180 commits unique to the local side and 132 unique to main. The working tree also has local modifications. |
| Upstream `main` at `927ae88a5` | Exactly tag `2026.2.0`. Use as the released reference for experiments. |
| Upstream `dev` at `e742c5e24` | One commit beyond the release, fixing SLM device indexing in SoCGen. The local branch named `dev` has its own divergent history. |
| Eugenio Muscinelli’s `multiot-socket` at `30e37ef7b` | One commit based directly on the release. Ported with author attribution to local `feature/native-dma-rw` at `5f99c82e7` on top of upstream dev. The port differs from Eugenio’s tree only by the upstream SLM fix. |

Develop and review on the feature branch and target upstream `dev` when ready. PR #348 followed that path and shipped in the release. It provides the transaction-ID protocol and memory-tile AXI read contexts. Eugenio’s later native-socket commit uses those facilities. The base release also includes Bambu HLS via PR #343, which gives the subsequent Bambu–SODA integration a shared starting point. [Release PR #350](https://github.com/sld-columbia/esp/pull/350) · [AXI DMA PR #348](https://github.com/sld-columbia/esp/pull/348) · [Native socket commit](https://github.com/EugenioMuscinelli/esp/commit/30e37ef7b09dc091576a988b132ac314227beed1) · [Bambu PR #343](https://github.com/sld-columbia/esp/pull/343)

## Findings on the original multiot socket

The native socket has grant-time request latches, a separate read-response state machine, a FIFO for read issue order and a 256-flit reorder buffer for one early fragment. With scatter-gather and `CONFIG_DMA_MAX_READS = 2`, two ordinary non-coherent read fragments can be outstanding and data returns to the accelerator in issue order. Existing configuration files select depth one. The direct-address path uses ID zero and serializes reads. The optional accelerator XML attribute `multiot` adds read tag and last-beat ports. An existing accelerator can use ordered data without those ports. [Socket](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_dma.vhd#L319-L355) · [TLB](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_tlb.vhd#L205-L223)

I ran the supplied benches in clean Questa 2024.1_2 work libraries with VC707 configuration packages generated from the feature branch, 64-bit CPU and DMA widths, and 32-bit physical addresses.

| Directed bench | Read depth 1 | Read depth 2 |
| --- | --- | --- |
| TLB fragment dispatch and size limits | Pass | Pass |
| DMA with scatter-gather | Pass | Pass |
| DMA with direct addressing | Pass | Pass |

All six simulations reported zero errors. Questa emitted numeric conversion warnings at initialization. The DMA bench checks payloads, tags, fragment boundaries, reordered replies, reset, and randomized backpressure. Its memory model generates read data from the address and checks writes against a pattern. It cannot catch stale data from an earlier write to the same bytes. The T7 mixed-traffic case can also pass with fully serialized service. [Directed bench](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/sim/esp_acc_dma_tb.vhd)

Two additional socket-level simulations isolate the behavior that matters for this port. The measurements use the bench’s memory model.

| Stimulus | Read depth 1 | Read depth 2 |
| --- | --- | --- |
| Scatter-gather, read 64 flits at index 0, request a 64-flit write at index 512 immediately after the read grant, memory-model response latency 80 cycles, no injected stalls | Read grant 1, final read beat 154, write grant 157. Zero cycles transferring both payloads. | Same cycle counts and zero overlap. |
| One-beat tagged read, hold read-ready low until valid, then release it. Observe `last` on the offered beat and again on acceptance. | `last` was 1 at both observations. | `last` was 0 while stalled and 1 on acceptance. |

The second observation exposes a ready/valid issue on the optional tagged interface. Both the pass-through and reorder-buffer drain paths qualify the last marker with ready. Drive the marker from the offered beat and use the handshake to advance state. The existing scoreboard samples the marker only on acceptance. [Read response paths](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_dma.vhd#L1488-L1551)

## Original design assessment

1. **Define admission and ordering.** Make simultaneous control requests legal and define the tie-break. Preserve order within each direction. For the first increment, opt in accelerators that can promise disjoint physical source and destination ranges for concurrent work. Keep dependent and in-place operations on ordered service. Transparent overlap for arbitrary accelerators would require enforcing hazards after translation, including aliases across scatter-gather entries. Document the ordering available to an accelerator with no tag ports.
2. **Separate request state by direction.** The current arbiter checks `pending_dma_write` before a read and both `pending_dma_read` and `ot_read_count` before a write. The packet builder infers direction from `pending_dma_write`. The TLB has one fragment cursor and a shared outstanding count. Capture each accepted descriptor, size, address, remaining length and direction explicitly. A single translation RAM can serve both directions under fair arbitration. Hold each outbound packet’s owner through its tail, then arbitrate again. Bound service under sustained reads and long writes. [Admission logic](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_dma.vhd#L1052-L1115) · [TLB state](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_tlb.vhd#L400-L479)
3. **Allow both tails to retire on one edge.** The write tail and read-response tail both assign `dma_tran_done`. The read path executes later in the same combinational process and can overwrite the completion ID. Use independent read-retired and write-tail-accepted events, or a lossless two-event queue. Account for simultaneous allocation and retirement, prohibit live read ID reuse and assert that every accepted descriptor retires exactly once. Distinguish write injection into NoC6 from write visibility at the memory target. [Write retirement](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_dma.vhd#L1336-L1372) · [Read retirement](https://github.com/EugenioMuscinelli/esp/blob/30e37ef7b09dc091576a988b132ac314227beed1/rtl/sockets/proxy/esp_acc_dma.vhd#L1467-L1503)
4. **Preserve mode and lifecycle behavior.** Make read/write overlap independently selectable from the read depth and the memory tile’s `CONFIG_DMA_MULTI_OT_EN`. Start with ordinary non-coherent DMA. Use the existing ordered path for boot-time page-table fetch, LLC/recall, full coherence and P2P. Drain accepted work before DONE/IRQ or software reset, preserve existing flush behavior, and define progress when an accelerator stalls its read sink while waiting for a write grant. Audit size/endian conversion, tag and last stability, TLB invalidation and the existing write-fragment clamp. Verify the default path with existing generated accelerator wrappers.
5. **Exercise real memory ordering.** With multi-outstanding enabled, the AXI proxy can process writes while read contexts remain live. New DMA read addresses wait for earlier posted writes to receive AXI B responses. With the switch off, the classic read path blocks while it sends its reply. Preserve the posted-write ordering rule and test both settings. Also exercise the AHB/SLM path on a supported configuration. Independent banks or memory tiles are the natural first demonstration. [Memory-tile request admission](https://github.com/sld-columbia/esp/blob/927ae88a5ab7f14b90c113ddefc277803adaaae5/rtl/sockets/proxy/noc2aximst.sv#L338-L355) · [AXI read issue](https://github.com/sld-columbia/esp/blob/927ae88a5ab7f14b90c113ddefc277803adaaae5/rtl/sockets/proxy/noc2aximst.sv#L625-L668)

## Wider functional coverage

- Extend the bench with independent request drivers and stateful backing memory. Require a write header to leave before the outstanding read returns, a read to make progress with a queued write at a legal packet boundary, and simultaneous accepted read and write payload beats. Force coincident tails and assert packet integrity, exact byte counts, per-direction ordering and stable data, tag and last under stalls.
- Cover simultaneous request arrival, continuous traffic in either direction, independent backpressure, single-beat transfers, 255/256/257-flit limits, chunk crossings, reordered reads from two targets, ID wrap and mismatched read/write sizes. Include software reset and early accelerator DONE with each direction stalled, then run a second job with a distinct data pattern.
- Exercise scatter-gather and direct addressing, depth one and two, tagged and ordinary wrappers, and representative supported NoC widths. Include an in-place dependency on the ordered path and check the returned bytes. Run a generated native accelerator through an actual memory-tile proxy in SoC RTL simulation, then synthesize the socket to check storage inference, utilization and timing.

## Performance question after functional acceptance

Use a double-buffered native accelerator with equal, long, independent input and output streams and little compute. Put the buffers on independently serviceable targets for the favorable case, then repeat on a shared target to expose contention. Compare released ESP, the port with read-only concurrency, and the duplex implementation, holding clock, NoC width, mapping, bytes, burst size and memory-proxy settings fixed across runs. Compare overlap on/off at the same read depth to isolate the new feature.

For isolated transfer times R and W, the ideal transfer-only speedup from overlap is (R + W) / max(R, W), approaching 2× for balanced streams. Packet overhead, shared bandwidth and fill/drain time reduce that opportunity. Record useful bytes per cycle in each direction, cycles with both payload handshakes, end-to-end cycles for verified output, and the measurements and configuration needed to reproduce them. For comparable serial and duplex runs, (T_serial − T_duplex) / min(R, W) estimates the fraction of the ideal overlap opportunity recovered. Keep Bambu–SODA integration as the next consumer once the native socket meets the functional criteria.
