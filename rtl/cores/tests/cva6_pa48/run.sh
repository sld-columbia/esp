#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -e
if [ "$#" -ne 2 ]; then
    echo "usage: $0 <compiled VCU118 board directory> <new results directory>" >&2
    exit 2
fi
fixture=$(cd "$(dirname "$0")" && pwd)
board=$(cd "$1" && pwd)
global="$board/socgen/esp/esp_global.vhd"
check_constant() {
    if ! grep -Eiq "$1[[:space:]]*:[^;]*:=[[:space:]]*$2;" "$global"; then
        echo "Expected $1 = $2 in $global" >&2
        exit 2
    fi
}
check_constant GLOB_CPU_ARCH cva6
check_constant GLOB_PHYS_ADDR_BITS 48
check_constant CFG_L2_ENABLE 0
check_constant CFG_NMEM_TILE 1
check_constant CFG_NCPU_TILE 1
if [ ! -d "$board/questa/work" ]; then
    echo "Missing compiled Questa library under $board/questa" >&2
    exit 2
fi
mkdir -- "$2"
out=$(cd "$2" && pwd)
cross=${CROSS_COMPILE_ELF:-riscv64-unknown-elf-}

# Compile a passive monitor and a test-specific snapshot in the private board build.
(
    cd "$board/questa"
    vlog -quiet -sv -work work "$fixture/ddr_monitor.sv"
    vopt -quiet -timescale 1ns/1ps +acc -L unisim work.testbench work.cva6_pa48_observer \
        -o cva6_pa48_qualification > "$out/elaborate.log"
)

for mode in distinct alias; do
    case_dir="$out/$mode"
    q="$case_dir/questa"
    mkdir -p "$q" "$case_dir/soft-build/cva6"
    flags=()
    expect=()
    if [ "$mode" = alias ]; then
        flags=(-DEXPECT_ALIAS)
        expect=(--alias)
    fi
    "${cross}gcc" -static -nostdlib -nostartfiles -march=rv64g -mabi=lp64 \
        -Wl,-Ttext=0x10000,-e,_start "${flags[@]}" "$fixture/probe.S" -o "$case_dir/probe.elf"
    "${cross}objcopy" -j .text -O srec "$case_dir/probe.elf" "$q/prom.srec"
    printf '%s\n' 0000000000000000 > "$case_dir/soft-build/cva6/ram.vhx"
    cp "$board/questa/modelsim.ini" "$q/modelsim.ini"
    # Keep the generated vendor mappings. Local work/unisim/profpga mappings
    # on a source-library installation can be relative to the build directory.
    for lib in work unisim profpga; do
        if [ -d "$board/questa/$lib" ]; then ln -s "$board/questa/$lib" "$q/$lib"; fi
    done
    (
        cd "$q"
        vsim -c -t 1ps work.cva6_pa48_qualification \
            -do 'run 40 us; quit -code 0 -f' \
            > sim.log 2>&1
    )
    python3 "$fixture/check.py" "$q" "${expect[@]}"
done

# The opposite expectation must fail specifically on the recorded CPU transaction sequence.
reject_opposite() {
    local mode=$1
    shift
    local log="$out/$mode/opposite-expectation.log"
    if python3 "$fixture/check.py" "$out/$mode/questa" "$@" > "$log" 2>&1; then
        echo "The $mode trace unexpectedly passed the opposite expectation" >&2
        exit 1
    fi
    if ! grep -q '^CPU retirements mismatch' "$log"; then
        cat "$log" >&2
        exit 1
    fi
    echo "PASS $mode trace rejected under the opposite expectation (see $log)"
}
reject_opposite alias
reject_opposite distinct --alias
