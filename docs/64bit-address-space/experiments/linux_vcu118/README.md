# Replay coherent PA48 Linux on VCU118

The `esp_xilinx-vcu118-xcvu9p_pa48_vecadd_defconfig` profile selects one Ariane, one RTL vector-add accelerator with a private cache, one shared LLC home and two independently backed DDR windows. The existing `pa48_defconfig` remains available for the cacheless CPU test. The coherent profile uses the repository's standard VCU118 Ethernet settings. Set the board's assigned ESPLink IP and MAC in the local configuration when routing an image for a shared lab.

Use an isolated checkout with the project's pinned submodules and normal FPGA tool setup. The qualified flow used Vivado 2023.2, RISC-V GNU Linux GCC 8.3.0 and device-tree compiler 1.6.1. Use the matching RISC-V bare-metal compiler for the boot ROM. Begin with a new board build directory. From the ESP project root in Bash:

```bash
esp_root=$(pwd -P)
replay_out=$(mktemp -d)
board_build="$replay_out/board"
mkdir "$board_build"
cp "$esp_root"/socs/xilinx-vcu118-xcvu9p/{Makefile,top.vhd,testbench.vhd,systest.c} "$board_build/"
profile="$esp_root/socs/defconfig/esp_xilinx-vcu118-xcvu9p_pa48_vecadd_defconfig"
make -C "$board_build" -j1 ESP_ROOT="$esp_root" DESIGN_PATH="$board_build" vecadd_rtl-hls
make -C "$board_build" -j1 ESP_ROOT="$esp_root" DESIGN_PATH="$board_build" \
  ESP_DEFCONFIG="$profile" LINUX_MAC=020000000001 esp-config
```

The RTL install target places the vecadd design points in this checkout's technology tree. Use the generated board configuration for a VCU118 FPGA build. An existing coherent bitstream can be reused when the RTL, generated hardware and constraints match. The page-table placement changes below affect firmware only.

Build the two firmware images from the same checkout. The firmware builder uses private Linux, module, boot ROM and OpenSBI build outputs. Supply `--tools` if the RISC-V toolchains are installed outside `/opt/riscv/bin`.

```bash
fixture="$esp_root/docs/64bit-address-space/experiments/linux_vcu118"
for placement in low high; do
  python3 "$fixture/linux_image.py" --project "$esp_root" \
    --config "$board_build/socgen/esp" --workload vecadd --sg-table "$placement" \
    --output "$replay_out/firmware-$placement" --jobs 2
done
```

Use the normal ESPLink boot sequence on a reserved board with both DDR controllers calibrated. For each variant load its `prom.bin` as the boot ROM and its `linux.bin` as the DRAM payload, reset and capture the 38400-baud console. Each boot ROM embeds the corresponding device tree. Keep the hashes in each image's `firmware.json` with the results.

The test reserves a 64 KiB slot at the end of each DDR window, at `0xbfff0000` and `0x8000bfff0000`. Linux exposes the selected slot to one device as a coherent DMA pool. On the pinned kernel the first allocation in this fresh pool starts at its base. The guest requires this actual allocator witness before using the other slot as its own guard. It writes a valid opposite-bank buffer address into the guard before each ioctl, reads back the device-owned PTE and guard after a cache flush, and restores the original guard word. The guest checks its live device tree and independently checks the driver's publication of the DMA address and first entry through dynamic debug. Two single-chunk data pools supply `0xa2000000` and `0x8000a2000000`. Every submission checks both banks and the neighboring words, reads them again after the public cache-flush ioctl and restores the reserved scratch data.

For **each** placement require all three terminal lines: `ESP_LINUX_PA48_PASS`, `ESP_LINUX_PA48_VECADD_PASS` and `ESP_LINUX_PA48_IOCTL_PASS`. Require eight successful public ioctl records (both data banks in NONE, LLC, RECALL and FULL), each with its driver table witness and independent `VEC48 PTE` readback of both slots. The direct register test includes a low-address alias control. A failed or stalled run is incomplete. Omit `--sg-table` for a comparison with the ordinary allocator and earlier PA48 driver; that run checks both data placements and does not score table placement. Omit `--workload vecadd` for the original cacheless CPU image.
