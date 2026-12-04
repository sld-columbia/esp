# 48-bit physical addressing on FPGA

ESP defaults to 32-bit physical addresses. The VCU118 PA48 profile carries physical byte addresses through bit 47. The profile uses RV64 scatter/gather DMA, at least 64-bit coherence and DMA NoC payloads, and native RTL caches when caches are enabled. The physical address width selects addressing logic and cache tags. Accelerator computation, accelerator-local memories and RV64 scatter/gather entry size are independent of it.

## Board configuration

The cacheless profile is `socs/defconfig/esp_xilinx-vcu118-xcvu9p_pa48_defconfig`. The coherent example is `socs/defconfig/esp_xilinx-vcu118-xcvu9p_pa48_vecadd_defconfig`. It contains an Ariane CPU, a vector-add accelerator with a private cache and one memory home. Select a profile through the normal `ESP_DEFCONFIG` make variable. Generate the socket, device tree and software configuration from the same profile. For the coherent example install the RTL vector-add design point before running the generator. [Build and Linux replay instructions](experiments/linux_vcu118/README.md).

| System byte address, inclusive | Size | Coherent example use |
|---|---|---|
| `0x000080000000` through `0x0000bfffffff` | 1 GiB | Linux boot memory and the generated low reserved regions |
| `0x800080000000` through `0x8000bfffffff` | 1 GiB | Independently backed reserved memory available to native accelerators |

The map exposes 2 GiB of DDR in two windows separated by bit 47. The single memory tile routes each window to its controller-local backing. A two-home configuration can route the upper window to the second tile. Installed DDR capacity is a separate board property. RV32 processors, direct DMA, fixed-width HLS caches and third-party masters retain their device-specific addressing limits. The generator validates combinations and keeps third-party devices on their supported memory mappings.

## Software and completion

The native RV64 accelerator node advertises `sld,dma-address-bits = <48>` and `sld,sg-entry-bytes = <8>`. The driver sets a device DMA mask, allocates a coherent page table for that device and fills each entry with a little-endian 64-bit DMA byte address. The reserved data allocator on this profile requires an identity DMA mapping. Its Linux ioctl numbers and userspace buffer layouts are preserved. A named `sg-table` DMA pool is optional and allows deterministic placement in the board replay. Keep it disjoint from Linux System RAM and the data allocator.

At idle, a wide-register client writes the upper page-table word to byte offset `0x1c`, then writes the lower word to `0x0c` to commit. A low-only publication selects the low address range. Use the provided driver or bare-metal helper for wide addresses. New native FPGA designs default to ordered DMA completion. Software may reuse a job's buffer after the terminal completion for its mode. PA48 requires matching ordered endpoints, including the private-cache flush in FULL mode. Build the system and its cache and CPU pins together.

## Qualification

The release matrix distinguishes real FPGA runs, complete processor simulations and interface-level tests. The Ariane coherent VCU118 workload exercises NONE, LLC, RECALL and FULL. A backed CPU and DMA test uses low/high address twins and checks that writes affect only the intended window. The two-image Linux test controls the kernel page-table placement separately from buffer placement and checks the actual entry plus its opposite-bank guard. Use the linked recipe and require its terminal markers on both boots.

The address generator test covers legacy and wide profiles. The SG socket tests exercise a logical transfer crossing 4 GiB and the memory-side proxy tests check AXI burst boundaries, delayed responses and outstanding reads. The FULL crossing test observes segmented addresses at the private L2 input. The connected cache tests check terminal CPU-visible data with actual native private caches and LLC.

The PA48 qualification is FPGA-specific. Direct silicon evidence is scoped to the single-hart, single-vector-accelerator, single-home Ariane VCU118 example. The CVA6 cacheless full-system test exercises reset-ROM execution and independent bit-47 DDR accesses in RTL simulation. Wider physical widths and alternate boards require separate qualification.

### Reproducing the RTL checks

From an isolated ESP checkout, set `XILINX_VIVADO` to the Vivado installation and install the RTL vecadd design points as described in the board recipe. The following commands regenerate the configurations and run the memory-side AXI checks at both widths. The native and mixed accelerator cases print an explicit skip if vecadd is missing. With the design points installed the configuration suite has 27 cases.

```sh
set -eu
run=$(mktemp -d)
fixture=docs/64bit-address-space/experiments
python3 "$fixture/address_config_test.py" "$run/config"
for width in 32 48; do
    python3 "$fixture/proxy_address_test.py" \
        "$run/config/pa$width/socgen/esp/esp_global_sv.sv" "$width" \
        "$run/proxy$width" --tool-dir "$XILINX_VIVADO/bin"
done
```

The CVA6 reset-ROM test also checks real DRAM reads and write responses with its internal data cache disabled. It includes a deliberately aliased ROM. [CVA6 full-system replay](../../rtl/cores/tests/cva6_pa48/README.md).

### Measured cost on the coherent VCU118 example

Vivado 2023.2 implemented the same single-hart Ariane, native caches, vector-add and two-bank DDR design at 78.125 MHz. The configuration files differed only in `CONFIG_PHYS_ADDR_BITS`. Both include ordered DMA completion. LUTs, registers and BRAM are from the placed design; timing is from the routed design.

| Resource or timing measurement | PA32 | PA48 | PA48 change |
|---|---:|---:|---:|
| CLB LUTs | 143,343 | 150,343 | +4.88% |
| CLB registers | 145,158 | 149,102 | +2.72% |
| BRAM tiles | 253 | 265 | +12 |
| DSPs | 33 | 33 | 0 |
| Worst setup slack | +0.492 ns | +0.339 ns | −0.153 ns |
| Worst hold slack | +0.010 ns | +0.009 ns | −0.001 ns |

Both builds met their clock constraints. The additional BRAM comprises 16 RAMB18 instances in LLC local memory, four in the CPU tile’s private cache and four in the accelerator tile’s private cache. In the connected cache tests, write grant to observed completion IRQ took 75 clocks for LLC, 75 for RECALL and 4,173 for FULL at each width. The counts include the test’s intentional backpressure and cache flush. These two builds characterize this configuration at its specified clock.
