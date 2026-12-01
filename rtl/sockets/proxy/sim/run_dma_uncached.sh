#!/usr/bin/env bash
# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

# Generate the uncached VC707 packages and run the native DMA regressions.
set -euo pipefail
if [[ $# != 1 ]]; then
    echo "Usage: $0 <new simulation directory>" >&2
    exit 2
fi
: "${XILINX_VIVADO:?Set XILINX_VIVADO to the Vivado installation}"
sim=$(cd -- "$(dirname -- "$0")" && pwd)
repo=$(cd -- "$sim/../../../.." && pwd)
rtl=$repo/rtl
board=xilinx-vc707-xc7vx485t

mkdir -- "$1"
cd -- "$1"
socgen=$PWD/board/socgen/esp
socketgen=$PWD/socketgen
mkdir -p "$socgen" "$socketgen" tech/acc tech/sccs axi
cp "$repo/socs/$board/"{Makefile,top.vhd} board/
cp "$repo/socs/defconfig/esp_${board}_defconfig" "$socgen/.esp_config"
echo 'CONFIG_DMA_MAX_READS = 2' >> "$socgen/.esp_config"
(cd board && make ESP_ROOT="$repo" SCCS= esp-config)
python3 "$repo/tools/socketgen/socketgen.py" 64 ariane 128 64 tech axi \
    "$repo/tools/socketgen/templates" "$socketgen"

vmap -c >/dev/null
vlib work
vlib unisim
vmap unisim unisim
vcom -quiet -93 -work unisim "$XILINX_VIVADO/data/vhdl/src/unisims/unisim_retarget_VCOMP.vhd"
vcom -quiet -93 "$socgen/esp_global.vhd" "$rtl"/misc/stdlib/{version,stdlib,config_types,config}.vhd \
    "$rtl/techmap/maps/gencomp.vhd" "$socketgen"/{sld_devices,genacc,allcaches}.vhd \
    "$rtl"/sockets/bus/{amba,devices}.vhd "$rtl/cores/leon3/coretypes.vhd" \
    "$rtl/sockets/proxy/esp_acc_regmap.vhd" "$rtl/sockets/monitor/monitor_pkg.vhd" \
    "$rtl/noc/nocpackage.vhd" "$rtl/misc/misc.vhd" "$rtl/caches/cachepackage.vhd" \
    "$rtl/sockets/csr/esp_noc_csr_pkg.vhd" "$rtl/sockets/proxy/tile.vhd"
vcom -quiet -93 "$rtl/techmap/maps/allmem.vhd" "$rtl/techmap/inferred/memory_inferred.vhd" \
    "$rtl/techmap/virtex7/memory_unisim.vhd" "$rtl/techmap/maps/syncram.vhd" \
    "$rtl/sockets/proxy/esp_acc_tlb.vhd" "$rtl/sockets/proxy/esp_acc_dma.vhd"
vlog -quiet -sv "$socgen/esp_global_sv.sv" "$rtl/sockets/proxy/noc2aximst-pkg.sv" "$rtl/sockets/proxy/noc2aximst.sv"
bash "$sim/run_tlb_tb.sh" "$PWD" 2>&1 | tee tlb.log
DISJOINT_READ_DEPTH=2 DISJOINT_WRITE_DEPTH=2 SPLIT_DMA_ISSUE=true \
    bash "$sim/run_dma_tb.sh" "$PWD" 2>&1 | tee matrix.log
[[ $(grep -c 'TB PASSED: esp_acc_tlb' tlb.log) == 1 ]]
[[ $(grep -c 'TB PASSED: esp_acc_dma (' matrix.log) == 14 ]]
[[ $(grep -c 'P2P PRODUCER TB PASSED' matrix.log) == 2 ]]
if grep -Eq '^# \*\* (Error|Failure|Fatal):|TB FAILED|Errors: [1-9]' tlb.log matrix.log; then exit 1; fi
echo 'PASS: 1 TLB, 14 native DMA and 2 P2P producer simulations'
