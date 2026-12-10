# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

### ZYNQ Targets

ZYNQ = $(ESP_ROOT)/utils/zynq
ZYNQ_BOARD = $(shell echo $(BOARD) | cut -d "-" -f 2)

check-bitstream:
	@if ! test -e vivado/$(DESIGN).runs/impl_1/$(TOP).bit; then \
		echo $(SPACES)"ERROR: bistream not found; run 'make vivado-syn'"; \
		exit 1; \
	fi;

zynq-sdk: check-bitstream
	ZYNQ_ROOT=$(ZYNQ) BOARD=$(ZYNQ_BOARD) TOP=$(TOP) DESIGN=$(DESIGN) OUT=$(DESIGN_PATH)/zynq VIVADO_BUILD=$(DESIGN_PATH)/vivado $(MAKE) -C $(ZYNQ) sdk

zynq-u-boot:
	ZYNQ_ROOT=$(ZYNQ) BOARD=$(ZYNQ_BOARD) TOP=$(TOP) DESIGN=$(DESIGN) OUT=$(DESIGN_PATH)/zynq VIVADO_BUILD=$(DESIGN_PATH)/vivado $(MAKE) -C $(ZYNQ) u-boot

zynq-linux:
	ZYNQ_ROOT=$(ZYNQ) BOARD=$(ZYNQ_BOARD) TOP=$(TOP) DESIGN=$(DESIGN) OUT=$(DESIGN_PATH)/zynq VIVADO_BUILD=$(DESIGN_PATH)/vivado $(MAKE) -C $(ZYNQ) linux

zynq: check-bitstream
	ZYNQ_ROOT=$(ZYNQ) BOARD=$(ZYNQ_BOARD) TOP=$(TOP) DESIGN=$(DESIGN) OUT=$(DESIGN_PATH)/zynq VIVADO_BUILD=$(DESIGN_PATH)/vivado $(MAKE) -C $(ZYNQ) sd-card


zynq-jtag-boot: check-bitstream
	$(QUIET_RUN)
	@xsct $(ZYNQ)/scripts/xsct_jtagboot_zynqmp.tcl $(FPGA_HOST) $(XIL_HW_SERVER_PORT) $(DESIGN_PATH)/zynq/$(ZYNQ_BOARD)/images $(DESIGN_PATH)/zynq/$(ZYNQ_BOARD)/sdk vivado/$(DESIGN).runs/impl_1/$(TOP).bit

## Bare-metal ESP over JTAG (no Linux/FSBL/Ethernet): xsdb runs psu_init, programs
## the bitstream and loads prom.bin + a program into ESP through the PS.
##   make zynq-fpga-run                      -> runs systest.bin
##   make zynq-fpga-run APP=<baremetal app>  -> runs soft-build/<cpu>/baremetal/<app>.bin
##   make zynq-fpga-run BIN=<path/to/x.bin>  -> runs any binary
##   ZYNQ_WORD_ORDER=le                      -> try if ESP does not boot (default be)
ZYNQ_PSU_INIT = $(firstword $(wildcard vivado/$(DESIGN).gen/sources_1/bd/zynqmpsoc/ip/*zynq_ultra_ps_e*/psu_init.tcl))
ZYNQ_WORD_ORDER ?= be
## Tile IDs (row * cols + col) of the CPU and memory tile; the loader resets the
## CPU through its tile CSR. Defaults match socgen/esp/.esp_config (2x2 grid).
ZYNQ_CPU_TILE ?= 1
ZYNQ_MEM_TILE ?= 0
ifneq ($(APP),)
BIN ?= $(SOFT_BUILD)/baremetal/$(APP).bin
endif
BIN ?= $(SOFT_BUILD)/systest.bin

zynq-fpga-run: check-bitstream soft
	@test -n "$(ZYNQ_PSU_INIT)" || { echo $(SPACES)"ERROR: psu_init.tcl not found; run 'make vivado-syn'"; exit 1; }
	@test -r $(BIN) || { echo $(SPACES)"ERROR: program not found: $(BIN) (build it, e.g. make $(APP)-baremetal)"; exit 1; }
	xsdb $(ESP_ROOT)/tools/zynq/xsdb_esp_baremetal_zynqmp.tcl $(FPGA_HOST) $(XIL_HW_SERVER_PORT) \
		vivado/$(DESIGN).runs/impl_1/$(TOP).bit $(ZYNQ_PSU_INIT) \
		$(SOFT_BUILD)/prom.bin $(BIN) $(ZYNQ_WORD_ORDER) $(ZYNQ_CPU_TILE) $(ZYNQ_MEM_TILE) \
		$$($(CROSS_COMPILE_ELF)nm $(BIN:.bin=.exe) 2>/dev/null | awk '$$3 == "_end" { print "0x" $$1 }' | grep . || echo none)

zynq-clean:


zynq-distclean: zynq-clean
	$(QUIET_CLEAN) $(RM) zynq



.PHONY: check-bitstream zynq-clean zynq-distclean zynq-sdk zynq-u-boot zynq-linux zynq zynq-jtag-boot zynq-fpga-run
