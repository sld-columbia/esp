# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

ESP_DEFCONFIG ?= $(ESP_ROOT)/socs/defconfig/esp_$(BOARD)_defconfig

EMU_FREQ = $(BASE_FREQ_MHZ)
ifneq ("$(OVR_TECHLIB)", "")
EMU_TECH = $(OVR_TECHLIB)
else
EMU_TECH = "none"
endif

$(ESP_CFG_BUILD):
	$(QUIET_MKDIR)mkdir -p $(ESP_CFG_BUILD)

$(ESP_CFG_BUILD)/.esp_config:
	$(QUIET_MKDIR)mkdir -p $(ESP_CFG_BUILD)
	$(QUIET_CP)cp $(ESP_DEFCONFIG) $@

esp-defconfig: $(ESP_DEFCONFIG) $(ESP_CFG_BUILD)
	$(QUIET_CP) \
	cd $(ESP_CFG_BUILD); \
	cp $< .esp_config
	$(QUIET_MAKE)$(MAKE) esp-config

$(ESP_CFG_BUILD)/socmap.vhd: $(ESP_CFG_BUILD)/.esp_config $(GRLIB_CFG_BUILD)/grlib_config.vhd top.vhd Makefile $(addprefix $(ESP_ROOT)/tools/socgen/,address_map.py socmap_gen.py soc.py)
	$(QUIET_DIFF)echo "checking .esp_config..."
	@cd $(ESP_CFG_BUILD); \
	/usr/bin/diff .esp_config $(ESP_DEFCONFIG) -q > /dev/null; \
	if test $$? = "0"; then \
		echo $(SPACES)"INFO Using default configuration file for ESP"; \
	else \
		echo $(SPACES)"INFO Using custom configuration found in \".esp_config\" for ESP"; \
	fi; \
	echo ""; \
	echo "Generating ESP configuration..."; \
	if command -v xvfb-run > /dev/null 2>&1; then \
		SOCGEN_RUNNER="xvfb-run -a"; \
	else \
		SOCGEN_RUNNER=""; \
	fi; \
	LD_LIBRARY_PATH="" $$SOCGEN_RUNNER python3 $(ESP_ROOT)/tools/socgen/esp_creator_batch.py $(ARCH_BITS) $(TECH_TYPE) $(TECHLIB) $(LINUX_MAC) $(LEON3_STACK) $(BOARD) $(EMU_TECH) $(EMU_FREQ)

$(ESP_CFG_BUILD)/esplink.h: $(ESP_CFG_BUILD)/socmap.vhd

ESPLINK_SRCS = $(wildcard $(ESP_ROOT)/tools/esplink/src/*.c)
ESPLINK_HDRS = $(wildcard $(ESP_ROOT)/tools/esplink/src/*.h)
esplink: $(ESP_CFG_BUILD)/esplink.h $(ESPLINK_HDRS) $(ESPLINK_SRCS)
	$(QUIET_CC) \
	cd $(ESP_CFG_BUILD); \
	gcc -O3 -Wall -Werror -fmax-errors=5 \
		-DESPLINK_IP=\"$(ESPLINK_IP)\" -DPORT=$(ESPLINK_PORT) \
		-I$(ESP_ROOT)/tools/esplink/src/ -I$(DESIGN_PATH)/$(ESP_CFG_BUILD) \
		$(ESPLINK_SRCS) -o $@

esplink-fpga-proxy: $(ESP_CFG_BUILD)/esplink.h $(ESPLINK_HDRS) $(ESPLINK_SRCS)
	$(QUIET_CC) \
	cd $(ESP_CFG_BUILD); \
	gcc -O3 -Wall -Werror -fmax-errors=5 \
		-DESPLINK_IP=\"$(FPGA_PROXY_IP)\" -DPORT=$(FPGA_PROXY_PORT) \
		-I$(ESP_ROOT)/tools/esplink/src/ -I$(DESIGN_PATH)/$(ESP_CFG_BUILD) \
		$(ESPLINK_SRCS) -o $@

esp-config: $(ESP_CFG_BUILD)/socmap.vhd

esp-xconfig: $(ESP_CFG_BUILD) $(GRLIB_CFG_BUILD)/grlib_config.vhd
	@echo ""
	@echo "Running interactive ESP configuration..."
	@cd $(ESP_CFG_BUILD); \
	LD_LIBRARY_PATH="" python3 $(ESP_ROOT)/tools/socgen/esp_creator.py $(ARCH_BITS) $(TECH_TYPE) $(TECHLIB) $(LINUX_MAC) $(LEON3_STACK) $(BOARD) $(EMU_TECH) $(EMU_FREQ)

esp-config-clean:
	$(QUIET_CLEAN)$(RM) \
		$(ESP_CFG_BUILD)/.esp_config.bak

ifneq ("$(CPU_ARCH)", "leon3")
$(ESP_CFG_BUILD)/riscv.dts: $(ESP_CFG_BUILD)/.esp_config $(GRLIB_CFG_BUILD)/grlib_config.vhd top.vhd
	$(QUIET_MAKE)$(MAKE) $(ESP_CFG_BUILD)/socmap.vhd

ifeq ("$(CPU_ARCH)", "cva6")
CVA6_RV_PLIC_REGMAP_GEN = $(ESP_ROOT)/rtl/cores/cva6/cva6/corev_apu/rv_plic/rtl/gen_plic_addrmap.py

$(ESP_CFG_BUILD)/plic_regmap.sv: $(CVA6_RV_PLIC_REGMAP_GEN) $(ESP_CFG_BUILD)/.esp_config
	$(QUIET_MAKE)$< -t $$(($(NCPU_TILE)*2)) > $@
else
ARIANE_RV_PLIC_REGMAP_GEN = $(ESP_ROOT)/rtl/cores/ariane/ariane/src/rv_plic/rtl/gen_plic_addrmap.py

$(ESP_CFG_BUILD)/plic_regmap.sv: $(ARIANE_RV_PLIC_REGMAP_GEN) $(ESP_CFG_BUILD)/.esp_config
	$(QUIET_MAKE)$< -t $$(($(NCPU_TILE)*2)) > $@
endif
endif

ifeq ("$(CPU_ARCH)", "leon3")
$(ESP_CFG_BUILD)/plic_regmap.sv:

endif

token_pm_divider_hls:
ifeq ($(CONFIG_HAS_DVFS),y)
	@if test ! -e $(ESP_ROOT)/rtl/sockets/dvfs/$@.v; then \
		make -C $(ESP_ROOT)/rtl/sockets/dvfs; \
	fi;
endif

esp-config-distclean:
	$(QUIET_CLEAN)$(RM) $(ESP_CFG_BUILD)

config-distclean:
	$(QUIET_CLEAN)$(RM) $(CFG_BUILD)

.PHONY: esplink esp-xconfig esp-defconfig esp-config-clean esp-config-distclean config-distclean
