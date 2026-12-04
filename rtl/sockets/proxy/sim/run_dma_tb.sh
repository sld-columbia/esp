#!/bin/bash
set -euo pipefail
# Run the esp_acc_dma directed TB inside an existing SoC modelsim workspace
# (ESP packages and the AXI memory-tile proxy compiled into work).
#
#   put Questa/ModelSim on PATH, then
#   ./run_dma_tb.sh [path-to-soc-modelsim-dir] [--coherent]
# --coherent adds the production L2/LLC hierarchy and its ownership tests.
# Use a 64-bit cache-enabled workspace with 128-bit lines and work.glbl.
#
# Default workspace: socs/xilinx-vc707-xc7vx485t/modelsim

ESP_ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
WS="${1:-$ESP_ROOT/socs/xilinx-vc707-xc7vx485t/modelsim}"
TB_SRC="$ESP_ROOT/rtl/sockets/proxy/sim/esp_acc_dma_tb.vhd"

[ -f "$WS/modelsim.ini" ] || { echo "ERROR: $WS is not a compiled SoC modelsim workspace" >&2; exit 1; }

cd "$WS"
vcom -quiet -93 -work work "$TB_SRC"
vlog -quiet -sv "$ESP_ROOT/rtl/sockets/proxy/sim/dma_axi_test_memory.sv"
if [[ ${2:-} == --coherent ]]; then
  vlog -quiet -sv "$ESP_ROOT/rtl/sockets/proxy/sim/dma_cache_backing.sv"
  vcom -quiet -93 "$ESP_ROOT/rtl/sockets/proxy/sim/dma_cache_test_memory.vhd"
  vcom -quiet -93 "$ESP_ROOT/rtl/sockets/proxy/sim/dma_cache_subword_tb.vhd"
  # Questa 2024.1 needs reduced optimization for the generated Spandex RTL.
  vsim -c -quiet -t 1ps -voptargs=-O0 work.dma_cache_subword_tb work.glbl -do "run -all; quit -f" | tee dma_cache_subword.log
  grep -q "DMA SUBWORD TB PASSED" dma_cache_subword.log
fi
run_case() {
  local sg="$1" mode="$2" proxy="$3" coh="${4:-0}" private="${5:-true}" packet="${6:-false}" pipe="${7:-false}"
  local -a tops=(work.esp_acc_dma_tb) sim_opts=()
  local log="dma_tb_sg${sg}_disjoint_${mode}_axi${proxy}.log"
  if [[ "$mode" == false && "$proxy" == -1 ]]; then
    log="dma_tb_transcript_sg${sg}.log"
  fi
  if [[ "$coh" != 0 ]]; then
    log="dma_tb_sg${sg}_disjoint_${mode}_coh${coh}_l2_${private}.log"
    tops+=(work.glbl)
    sim_opts+=(-voptargs=-O0)
  fi
  if [[ "$packet" == true ]]; then log="dma_tb_routing_coh${coh}.log"; fi
  if [[ "$pipe" == true ]]; then log="dma_tb_sg${sg}_pipelined_axi${proxy}.log"; fi
  vsim -c -quiet -t 1ps -gAXI_PIPE="$pipe" -gPACKET_LLC="$packet" "${sim_opts[@]}" -gWRITE_DEPTH="${DISJOINT_WRITE_DEPTH:-1}" -gREAD_DEPTH="${DISJOINT_READ_DEPTH:-1}" -gSPLIT_ISSUE="${SPLIT_DMA_ISSUE:-false}" -gSG="$sg" -gDISJOINT="$mode" -gAXI_OT="$proxy" -gCOH_MODE="$coh" -gPRIVATE_L2="$private" "${tops[@]}" -do "run -all; quit -f" | tee "$log"
  grep -q "TB PASSED" "$log"
}
for sg in 1 0; do
  run_case "$sg" false -1
  run_case "$sg" true -1
  run_case "$sg" false 1
  run_case "$sg" true 0
  run_case "$sg" true 1
  if [[ ${2:-} == --coherent ]]; then
    for mode in true false; do
      for coh in 1 2 3; do run_case "$sg" "$mode" -1 "$coh"; done
      run_case "$sg" "$mode" -1 3 false
    done
  else
    for proxy in 0 1; do run_case "$sg" true "$proxy" 0 true false true; done
  fi
done
if [[ ${2:-} == --coherent ]]; then
  run_case 1 true -1 1 true true
fi

# Producer rendezvous on each physical queue, including full without a private L2.
for sg in 1 0; do
  peer_paths=("0 true")
  if [[ ${2:-} == --coherent ]]; then peer_paths=("1 true" "2 true" "3 true" "3 false"); fi
  for path in "${peer_paths[@]}"; do
    read -r coh private <<< "$path"
    opts=(); tops=(work.esp_acc_dma_tb)
    if [[ $coh != 0 ]]; then opts+=(-voptargs=-O0); tops+=(work.glbl); fi
    log="dma_peer_sg${sg}_coh${coh}_l2_${private}.log"
    vsim -c -quiet -t 1ps "${opts[@]}" -gPEER_TEST=true -gSG="$sg" -gDISJOINT=true \
      -gSPLIT_ISSUE="${SPLIT_DMA_ISSUE:-false}" -gREAD_DEPTH="${DISJOINT_READ_DEPTH:-1}" \
      -gWRITE_DEPTH="${DISJOINT_WRITE_DEPTH:-1}" -gCOH_MODE="$coh" -gPRIVATE_L2="$private" \
      "${tops[@]}" -do 'run -all; quit -f' | tee "$log"
    grep -q 'P2P PRODUCER TB PASSED' "$log"
  done
done
