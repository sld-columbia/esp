#!/usr/bin/env bash
# Copyright (c) 2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0
set -eu
if [ "$#" -ne 2 ]; then
    echo "usage: $0 <generated RV64 socgen/esp directory> <new output directory>" >&2
    exit 2
fi
fixture=$(cd "$(dirname "$0")" && pwd)
project=$(git -C "$fixture" rev-parse --show-toplevel)
gen=$(cd "$1" && pwd)
mkdir -- "$2"
out=$(cd "$2" && pwd)
cc=${CC:-riscv64-unknown-linux-gnu-gcc}
emu=${QEMU_RISCV64:-qemu-riscv64}
soft=${ESP_ARIANE_SOFT:-"$project/soft/ariane"}
drivers="$project/soft/common/drivers"
includes=(-I"$gen" -I"$drivers/baremetal/include" -I"$drivers/common/include"
          -I"$soft/riscv-tests/env" -I"$soft/riscv-tests/benchmarks/common"
          -I"$soft/bootrom" -I"$soft/riscv-pk/machine")
"$cc" -O2 -ffunction-sections -fdata-sections -DCACHELINE_WIDTH=128 "${includes[@]}" \
    -c "$drivers/baremetal/probe/probe.c" -o "$out/probe.o"
"$cc" -static -O2 -Wl,--gc-sections "${includes[@]}" "$fixture/rv64_baremetal_pt.c" \
    "$out/probe.o" -o "$out/rv64_baremetal_pt"
"$emu" "$out/rv64_baremetal_pt"
