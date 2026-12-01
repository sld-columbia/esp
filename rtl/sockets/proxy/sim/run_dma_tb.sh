#!/bin/bash
set -euo pipefail
# Run the esp_acc_dma directed TB inside an existing SoC modelsim workspace
# (ESP packages and the AXI memory-tile proxy compiled into work).
#
#   put Questa/ModelSim on PATH, then
#   ./run_dma_tb.sh [path-to-soc-modelsim-dir]
#
# Default workspace: socs/xilinx-vc707-xc7vx485t/modelsim

ESP_ROOT="$(cd "$(dirname "$0")/../../../.." && pwd)"
WS="${1:-$ESP_ROOT/socs/xilinx-vc707-xc7vx485t/modelsim}"
TB_SRC="$ESP_ROOT/rtl/sockets/proxy/sim/esp_acc_dma_tb.vhd"

[ -f "$WS/modelsim.ini" ] || { echo "ERROR: $WS is not a compiled SoC modelsim workspace" >&2; exit 1; }

cd "$WS"
vcom -quiet -93 -work work "$TB_SRC"
vlog -quiet -sv "$ESP_ROOT/rtl/sockets/proxy/sim/dma_axi_test_memory.sv"
run_case() {
  local sg="$1" mode="$2" proxy="$3"
  local log="dma_tb_sg${sg}_disjoint_${mode}_axi${proxy}.log"
  if [[ "$mode" == false && "$proxy" == -1 ]]; then
    log="dma_tb_transcript_sg${sg}.log"
  fi
  vsim -c -quiet -t 1ps -gSG="$sg" -gDISJOINT="$mode" -gAXI_OT="$proxy" work.esp_acc_dma_tb -do "run -all; quit -f" | tee "$log"
  grep -q "TB PASSED" "$log"
}
for sg in 1 0; do
  run_case "$sg" false -1
  run_case "$sg" true -1
  run_case "$sg" false 1
  run_case "$sg" true 0
  run_case "$sg" true 1
done
