# Test an uncached native DMA accelerator on Stage 2b

This checkout supports two outstanding read descriptors and two outstanding write descriptors on a native accelerator socket. A P2P producer can wait for its consumer while the accelerator issues an ordinary memory read. The following procedure exercises the socket at runtime coherence mode `ACC_COH_NONE` and provides an A/B setup for your accelerator.

## Get the tested checkout

```bash
git clone --branch native-dma/stage2b-p2p-handoff-v1 https://github.com/WilliamBaisi/esp.git esp-dma
cd esp-dma
git switch -c test/my-accelerator
git rev-parse HEAD
```

The handoff tag adds this guide and the standalone smoke runner to the tested ESP checkpoint `c22e353fa7617072937ecf16e9dfb2d53a38cc25`. The producer RTL commit is `e32390e0b`. The preceding Stage 2b checkpoint is `native-dma/stage2b` at `87f11bc4d`.

## Verify the socket

The smoke test runs on Linux with Git, GNU Make, a C compiler, Tcl/Tk, Python 3 with tkinter, licensed Questa, and the Vivado simulation sources. Load Questa on PATH and set `XILINX_VIVADO` to your Vivado installation. The verified tool versions are Questa 2024.1_2 and Vivado 2023.2. From the root of the checkout, choose a new output directory and run

```bash
bash rtl/sockets/proxy/sim/run_dma_uncached.sh ../dma-smoke
```

The script generates the 64-bit VC707 packages, compiles the socket and AXI proxy, and runs 1 TLB, 14 native DMA and 2 P2P producer simulations. All sources for this test are in the ESP checkout. The final line starts with `PASS:`. Full transcripts are in `../dma-smoke/tlb.log` and `../dma-smoke/matrix.log`.

For a full SoC build, initialize the submodules used by your board, CPU and accelerator flow. If your normal flow initializes the whole repository, the following command skips the Spandex dependency while initializing the other modules.

```bash
git submodule update --init --recursive -- . ':(exclude)rtl/caches/spandex-caches'
```

## Test your accelerator

1. Apply your accelerator and controller changes to the local test branch. Set its runtime coherence to `ACC_COH_NONE`. The physical ranges of concurrent memory operations must be disjoint. Return write data in descriptor grant order.
2. Add the following attributes to the existing native `<accelerator>` element in your accelerator XML.

   ```xml
   disjoint_dma="1" split_dma_issue="1" disjoint_read_depth="2" disjoint_write_depth="2" independent_p2p_write="1"
   ```
3. Regenerate the socket using your board's normal installation and SocketGen flow. Check the generated `noc_<accelerator>.vhd` for `disjoint_dma => true`, `split_dma_issue => true`, both descriptor depths set to 2, and `independent_p2p_write => true`. Rebuild the simulation or bitstream. The SoC settings `CONFIG_DMA_MAX_READS` and `CONFIG_DMA_MULTI_OT_EN` independently control the legacy read path and the memory tile's AXI proxy.
4. To isolate the P2P change, repeat with only `independent_p2p_write="0"` changed and regenerate and rebuild. For a workload that only uses memory DMA, report that explicitly. The P2P wait case requires a producer write, a delayed consumer request and an independent ordinary read on the producer.
5. Record the ESP and accelerator commits, generated socket settings, board and clock, input, output correctness, and cycles for both builds. On a failing simulation, include the first mismatch or stalled handshake and the transcript.

The full-coherence P2P receiver with a private L2 has a known routing issue. The scope of this handoff is uncached operation. Details of the other coherence modes, the DMA ordering contract and the prior synthesis measurements are in the [native DMA implementation notes](native-dma-read-write.md).
