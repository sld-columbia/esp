#!/usr/bin/env python3

# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

from tkinter import *
from tkinter import messagebox
import io
import os.path
import glob
import sys
import re
import NoCConfiguration as ncfg

TOOLS_ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
VORTEX_TOOLS = os.path.join(TOOLS_ROOT, "vortex")
if VORTEX_TOOLS not in sys.path:
    sys.path.append(VORTEX_TOOLS)

import gt_vortex_config as gtv


def get_immediate_subdirectories(a_dir):
    return [name for name in os.listdir(a_dir)
            if os.path.isdir(os.path.join(a_dir, name))]


class Components():

    def __init__(self, TECH, DMA_WIDTH, CPU_ARCH):
        self.EMPTY = [
            "empty",
        ]
        self.PROCESSORS = [
            "cpu",
        ]
        self.MISC = [
            "IO",
        ]
        self.MEM = [
            "mem",
        ]
        self.SLM = [
            "slm",
        ]
        self.ACCELERATORS = [
        ]

        self.POINTS = {}
        self.VENDOR = {}

        tech_dir = TECH
        ESP_ROOT = os.path.realpath(
            os.path.dirname(
                os.path.realpath(__file__)) +
            "/../../")
        acc_dir = ESP_ROOT + "/tech/" + tech_dir + "/acc"
        dirs = get_immediate_subdirectories(acc_dir)
        dirs = sorted(dirs, key=str.upper)
        for acc in dirs:
            self.POINTS[acc.upper()] = []
            self.VENDOR[acc.upper()] = "sld"
            acc_dp = get_immediate_subdirectories(acc_dir + '/' + acc)
            for dp_str in acc_dp:
                dp = dp_str.replace(acc + "_", "")
                dp_info = dp.split("_")
                skip = False
                for item in dp_info:
                    if re.match(r'dma[1-9]+', item, re.M | re.I):
                        dp_dma_width = int(item.replace("dma", ""))
                        # if dp_dma_width != DMA_WIDTH:
                        #  skip = True
                        #  break;
                if skip:
                    continue
                self.POINTS[acc.upper()].append(dp)
            if len(self.POINTS[acc.upper()]) != 0:
                self.ACCELERATORS.append(acc.upper())

        acc_dir = ESP_ROOT + "/accelerators/third-party"
        dirs = get_immediate_subdirectories(acc_dir)
        dirs = sorted(dirs, key=str.upper)
        for acc in dirs:
            dma_support = False
            with open(acc_dir + "/" + acc + "/" + acc + ".dma_widths") as f:
                for line in f:
                    if line.find(str(DMA_WIDTH)) != -1:
                        dma_support = True

            if dma_support:
                self.POINTS[acc.upper()] = []
                with open(acc_dir + "/" + acc + "/vendor") as f:
                    vendor = f.readline().strip()
                self.VENDOR[acc.upper()] = vendor
                dp = ""
                self.POINTS[acc.upper()].append(dp)
                self.ACCELERATORS.append(acc.upper())


# board configuration
class SoC_Config():
    LEON3_HAS_FPU = "0"
    HAS_ETH = False
    HAS_SG = False
    HAS_SGMII = True
    IP_ADDR = ""
    TECH = "virtex7"
    FPGA_BOARD = "xilinx-vc707-xc7vx485t"
    ARCH_BITS = 32
    GT_VORTEX_DEFAULT_CORES = gtv.GT_VORTEX_DEFAULT_CORES
    GT_VORTEX_DEFAULT_WARPS = gtv.GT_VORTEX_DEFAULT_WARPS
    GT_VORTEX_DEFAULT_THREADS = gtv.GT_VORTEX_DEFAULT_THREADS
    GT_VORTEX_DEFAULT_L2_ENABLED = gtv.GT_VORTEX_DEFAULT_L2_ENABLED
    GT_VORTEX_DEFAULT_L3_ENABLED = gtv.GT_VORTEX_DEFAULT_L3_ENABLED
    GT_VORTEX_MAX_TID_WIDTH = gtv.GT_VORTEX_MAX_TID_WIDTH

    def changed(self, *args):
        if self.cache_impl.get() == "ESP RTL":
            self.acc_l2_ways.set(self.l2_ways.get())
            self.acc_l2_sets.set(self.l2_sets.get())
            self.cache_rtl.set(1)
            self.cache_spandex.set(0)
        elif self.cache_impl.get() == "ESP HLS":
            self.cache_rtl.set(0)
            self.cache_spandex.set(0)
        else:
            self.cache_rtl.set(0)
            self.cache_spandex.set(1)
        if self.clk_str.get() == 2:
            self.sync_en.set(0)
        else:
            self.sync_en.set(1)

    def update_list_of_ips(self):
        self.list_of_ips = tuple(self.IPs.EMPTY) + tuple(self.IPs.PROCESSORS) + tuple(
            self.IPs.MISC) + tuple(self.IPs.MEM) + tuple(self.IPs.SLM) + tuple(self.IPs.ACCELERATORS)

    def parse_config_int(self, line, fallback):
        item = line.split()
        if len(item) < 3:
            return fallback
        try:
            return int(item[2])
        except Exception:
            return fallback

    def gt_vortex_xlen_bits(self):
        return gtv.gt_vortex_xlen_bits(self.CPU_ARCH.get())

    def gt_vortex_tid_width(
            self,
            num_cores=None,
            num_warps=None,
            num_threads=None,
            l2_enabled=None,
            l3_enabled=None):
        if num_cores is None:
            num_cores = self.gt_vortex_num_cores.get()
        if num_warps is None:
            num_warps = self.gt_vortex_num_warps.get()
        if num_threads is None:
            num_threads = self.gt_vortex_num_threads.get()
        if l2_enabled is None:
            l2_enabled = self.gt_vortex_l2_enabled.get()
        if l3_enabled is None:
            l3_enabled = self.gt_vortex_l3_enabled.get()
        return gtv.gt_vortex_tid_width(
            num_cores,
            num_warps,
            num_threads,
            self.gt_vortex_xlen_bits(),
            l2_enabled=l2_enabled,
            l3_enabled=l3_enabled)

    def gt_vortex_warp_choices(self):
        return gtv.gt_vortex_warp_candidates()

    def gt_vortex_compatible_core_choices(self, num_threads=None):
        if num_threads is None:
            num_threads = self.gt_vortex_num_threads.get()
        return gtv.gt_vortex_compatible_core_choices(
            self.gt_vortex_num_warps.get(),
            num_threads,
            self.gt_vortex_xlen_bits(),
            self.GT_VORTEX_MAX_TID_WIDTH,
            l2_enabled=self.gt_vortex_l2_enabled.get(),
            l3_enabled=self.gt_vortex_l3_enabled.get())

    def gt_vortex_compatible_thread_choices(self, num_cores=None):
        if num_cores is None:
            num_cores = self.gt_vortex_num_cores.get()
        return gtv.gt_vortex_compatible_thread_choices(
            num_cores,
            self.gt_vortex_num_warps.get(),
            self.gt_vortex_xlen_bits(),
            self.GT_VORTEX_MAX_TID_WIDTH,
            l2_enabled=self.gt_vortex_l2_enabled.get(),
            l3_enabled=self.gt_vortex_l3_enabled.get())

    def gt_vortex_is_compatible(self, num_cores=None, num_warps=None, num_threads=None):
        if num_cores is None:
            num_cores = self.gt_vortex_num_cores.get()
        if num_warps is None:
            num_warps = self.gt_vortex_num_warps.get()
        if num_threads is None:
            num_threads = self.gt_vortex_num_threads.get()
        return gtv.gt_vortex_is_compatible(
            num_cores,
            num_warps,
            num_threads,
            self.gt_vortex_xlen_bits(),
            self.GT_VORTEX_MAX_TID_WIDTH,
            l2_enabled=self.gt_vortex_l2_enabled.get(),
            l3_enabled=self.gt_vortex_l3_enabled.get())

    def _nearest_choice(self, current, choices, fallback):
        if current in choices:
            return current
        if len(choices) == 0:
            return fallback
        return min(choices, key=lambda value: (abs(value - current), abs(value - fallback), value))

    def sanitize_gt_vortex_config(self):
        warp_choices = self.gt_vortex_warp_choices()
        self.gt_vortex_num_warps.set(
            self._nearest_choice(
                self.gt_vortex_num_warps.get(),
                warp_choices,
                self.GT_VORTEX_DEFAULT_WARPS))

        compatible_pairs = gtv.gt_vortex_compatible_pairs(
            self.gt_vortex_num_warps.get(),
            self.gt_vortex_xlen_bits(),
            self.GT_VORTEX_MAX_TID_WIDTH,
            l2_enabled=self.gt_vortex_l2_enabled.get(),
            l3_enabled=self.gt_vortex_l3_enabled.get())
        if len(compatible_pairs) == 0:
            self.gt_vortex_num_cores.set(self.GT_VORTEX_DEFAULT_CORES)
            self.gt_vortex_num_threads.set(self.GT_VORTEX_DEFAULT_THREADS)
            return

        current_core = self.gt_vortex_num_cores.get()
        current_thread = self.gt_vortex_num_threads.get()
        default_pair = (
            self.GT_VORTEX_DEFAULT_CORES,
            self.GT_VORTEX_DEFAULT_THREADS)
        best_core, best_thread = min(
            compatible_pairs,
            key=lambda pair: (
                abs(pair[0] - current_core) + abs(pair[1] - current_thread),
                abs(pair[1] - current_thread),
                abs(pair[0] - current_core),
                abs(pair[0] - default_pair[0]) + abs(pair[1] - default_pair[1]),
                pair[0],
                pair[1]))
        self.gt_vortex_num_cores.set(best_core)
        self.gt_vortex_num_threads.set(best_thread)

    def read_config(self, temporary):
        filename = ".esp_config"
        warning = False
        if temporary:
            filename = ".esp_config.bak"
            warning = True
            if os.path.isfile(filename) == False:
                filename = ".esp_config"
                warning = False
                if os.path.isfile(filename) == False:
                    return -1
        if os.path.isfile(filename) == False:
            print("Configuration file is not available")
            return -1
        if warning:
            first = True
            if os.path.isfile(".esp_config"):
                orig = open(".esp_config", 'r')
                with open(".esp_config.bak") as bak:
                    for line_bak in bak:
                        line_orig = orig.readline()
                        if line_bak != line_orig:
                            if first:
                                print(
                                    "WARNING: temporary configuration. Modifications are not reported into 'socmap.vhd' yet")
                                first = False
                            print(
                                "SAVED: " +
                                line_orig.replace(
                                    "\n",
                                    "") +
                                " -- TEMP: " +
                                line_bak.replace(
                                    "\n",
                                    ""))
        # The legacy fields are positional. Extract the optional named width so
        # configurations may place it alongside the CPU or memory settings.
        self.phys_addr_bits.set(32)
        positional = []
        seen_width = False
        seen_fence = False
        self.dma_fence.set(1)
        with open(filename) as config:
            for setting in config:
                if setting.strip() == "#CONFIG_PHYS_ADDR_BITS is not set":
                    continue
                key, separator, value = setting.partition("=")
                if key.strip() == "CONFIG_DMA_FENCE" or setting.strip() == "#CONFIG_DMA_FENCE is not set":
                    enabled = value.strip() if separator else "n"
                    if seen_fence or enabled not in ("y", "n"):
                        raise SystemExit("CONFIG_DMA_FENCE must be specified once as y or n")
                    self.dma_fence.set(int(enabled == "y"))
                    seen_fence = True
                elif key.strip() == "CONFIG_PHYS_ADDR_BITS":
                    if seen_width or not separator or value.strip() not in ("32", "48"):
                        raise SystemExit("CONFIG_PHYS_ADDR_BITS must be specified once as 32 or 48")
                    self.phys_addr_bits.set(int(value))
                    seen_width = True
                else:
                    positional.append(setting)
        fp = io.StringIO("".join(positional))
        # CPU architecture
        line = fp.readline()
        item = line.split()
        self.CPU_ARCH.set(item[2])
        if item[2] in ("ariane", "cva6"):
            self.ARCH_BITS = 64
        else:
            self.ARCH_BITS = 32
        # CPU count (skip this info while rebuilding SoC config)
        line = fp.readline()
        # Scatter-gather
        line = fp.readline()
        if line.find("CONFIG_HAS_SG = y") != -1:
            self.transfers.set("Scatter/Gather")
            self.HAS_SG = True
        else:
            self.transfers.set("Big physical area")
        # Topology
        line = fp.readline()
        item = line.split()
        rows = int(item[2])
        line = fp.readline()
        item = line.split()
        cols = int(item[2])
        line = fp.readline()
        item = line.split()
        self.noc.coh_noc_width.set(int(item[2]))
        line = fp.readline()
        item = line.split()
        self.noc.dma_noc_width.set(int(item[2]))
        self.noc.create_topology(self.noc.top, rows, cols)
        # CONFIG_CPU_CACHES = L2_SETS L2_WAYS LLC_SETS LLC_WAYS
        line = fp.readline()
        if line.find("CONFIG_MULTICAST_NOC_EN = y") != -1:
            self.noc.multicast_en.set(1)
        else:
            self.noc.multicast_en.set(0)
        line = fp.readline()
        item = line.split()
        self.noc.max_mcast_dests.set(int(item[2]))
        line = fp.readline()
        if line.find("CONFIG_QUEUE_SIZE =") != -1:
            item = line.split()
            self.noc.queue_size.set(int(item[2]))
            line = fp.readline()
        else:
            # Older defconfigs did not store the router FIFO depth explicitly.
            # Keep the long-standing default and continue parsing the current line.
            self.noc.queue_size.set(4)
        if line.find("CONFIG_CACHE_EN = y") != -1:
            self.cache_en.set(1)
        else:
            self.cache_en.set(0)
        line = fp.readline()
        if line.find("CONFIG_CACHE_RTL = y") != -1:
            self.cache_spandex.set(0)
            self.cache_rtl.set(1)
            self.cache_impl.set("ESP RTL")
            line = fp.readline()
            if line.find("CONFIG_CACHE_SPANDEX = y") != -1:
                print(
                    "WARNING: Spandex RTL implementation is not available yet. Reverting to ESP RTL caches")
        else:
            self.cache_rtl.set(0)
            line = fp.readline()
            if line.find("CONFIG_CACHE_SPANDEX = y") != -1:
                self.cache_spandex.set(1)
                self.cache_impl.set("SPANDEX HLS")
            else:
                self.cache_spandex.set(0)
                self.cache_impl.set("ESP HLS")
        line = fp.readline()
        item = line.split()
        self.l2_sets.set(int(item[2]))
        self.l2_ways.set(int(item[3]))
        self.llc_sets.set(int(item[4]))
        self.llc_ways.set(int(item[5]))
        # CONFIG_ACC_CACHES = ACC_L2_SETS ACC_L2_WAYS
        line = fp.readline()
        item = line.split()
        self.acc_l2_sets.set(int(item[2]))
        self.acc_l2_ways.set(int(item[3]))
        # CONFIG_CACHE_LINE_SIZE = CACHE_LINE_BITS
        line = fp.readline()
        item = line.split()
        self.cache_line_size.set(int(item[2]))
        # CONFIG_SLM_KBYTES
        line = fp.readline()
        item = line.split()
        self.slm_kbytes.set(int(item[2]))
        line = fp.readline()
        item = line.split()
        self.dram_size_mb.set(int(item[2]))
        # JTAG (test)
        line = fp.readline()
        if line.find("CONFIG_JTAG_EN = y") != -1:
            self.jtag_en.set(1)
        else:
            self.jtag_en.set(0)
        # Ethernet
        line = fp.readline()
        if line.find("CONFIG_ETH_EN = y") != -1:
            self.eth_en.set(1)
        else:
            self.eth_en.set(0)
        # IO Link
        line = fp.readline()
        if line.find("CONFIG_IOLINK_EN = y") != -1:
            self.iolink_en.set(1)
        else:
            self.iolink_en.set(0)
        line = fp.readline()
        item = line.split()
        self.iolink_width.set(int(item[2]))
        # Mem Link
        line = fp.readline()
        item = line.split()
        self.mem_link_width.set(int(item[2]))
        # SVGA
        line = fp.readline()
        if line.find("CONFIG_SVGA_EN = y") != -1:
            self.svga_en.set(1)
        else:
            self.svga_en.set(0)
        # Debug Link
        line = fp.readline()
        item = line.split()
        self.dsu_ip = item[2]
        line = fp.readline()
        item = line.split()
        self.dsu_eth = item[2]
        # Advanced config
        line = fp.readline()
        item = line.split()
        self.clk_str.set(int(item[2]))
        if self.clk_str.get() == 2:
            self.sync_en.set(0)
        else:
            self.sync_en.set(1)
        # Optional GT_VORTEX tuning knobs (older .esp_config files may not
        # include these keys).
        self.gt_vortex_l2_enabled.set(self.GT_VORTEX_DEFAULT_L2_ENABLED)
        self.gt_vortex_l3_enabled.set(self.GT_VORTEX_DEFAULT_L3_ENABLED)
        line = fp.readline()
        while line.find("CONFIG_GT_VORTEX_") != -1:
            if line.find("CONFIG_GT_VORTEX_NUM_CORES") != -1:
                self.gt_vortex_num_cores.set(self.parse_config_int(
                    line, self.GT_VORTEX_DEFAULT_CORES))
            elif line.find("CONFIG_GT_VORTEX_NUM_WARPS") != -1:
                self.gt_vortex_num_warps.set(self.parse_config_int(
                    line, self.GT_VORTEX_DEFAULT_WARPS))
            elif line.find("CONFIG_GT_VORTEX_NUM_THREADS") != -1:
                self.gt_vortex_num_threads.set(self.parse_config_int(
                    line, self.GT_VORTEX_DEFAULT_THREADS))
            elif line.find("CONFIG_GT_VORTEX_L2_EN = y") != -1:
                self.gt_vortex_l2_enabled.set(1)
            elif line.find("CONFIG_GT_VORTEX_L2_EN") != -1:
                self.gt_vortex_l2_enabled.set(0)
            elif line.find("CONFIG_GT_VORTEX_L3_EN = y") != -1:
                self.gt_vortex_l3_enabled.set(1)
            elif line.find("CONFIG_GT_VORTEX_L3_EN") != -1:
                self.gt_vortex_l3_enabled.set(0)
            line = fp.readline()
        self.sanitize_gt_vortex_config()
        # Monitors
        if line.find("CONFIG_MON_DDR = y") != -1:
            self.noc.monitor_ddr.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_MEM = y") != -1:
            self.noc.monitor_mem.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_INJ = y") != -1:
            self.noc.monitor_inj.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_ROUTERS = y") != -1:
            self.noc.monitor_routers.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_ACCELERATORS = y") != -1:
            self.noc.monitor_accelerators.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_L2 = y") != -1:
            self.noc.monitor_l2.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_LLC = y") != -1:
            self.noc.monitor_llc.set(1)
        line = fp.readline()
        if line.find("CONFIG_MON_DVFS = y") != -1:
            self.noc.monitor_dvfs.set(1)
        # Tiles configuration
        for y in range(0, self.noc.rows):
            for x in range(0, self.noc.cols):
                line = fp.readline().replace("\n", "")
                print(line)
                tile = self.noc.topology[y][x]
                tokens = line.split(' ')
                if len(tokens) > 1:
                    tile.ip_type.set(tokens[4])
                    if tokens[3] == "cpu" and self.cache_en.get() == 1:
                        tile.has_l2.set(1)
                    if tokens[3] == "slm":
                        tile.has_ddr.set(tokens[5])
                    if tokens[3] == "acc":
                        tile.point.set(tokens[5])
                        tile.has_l2.set(tokens[6])
                        tile.has_tdvfs.set(tokens[7])
                        tile.vendor = tokens[8]
        # DVFS (skip whether it has it or not; we know that already)
        line = fp.readline()
        line = fp.readline()
        item = line.split()
        # Optional trailing knobs (absent in older configuration files):
        # multiple outstanding DMA reads at the memory-tile AXI proxy.
        # Defaults to 0 (the memory tile serves DMA reads one at a time) when
        # the line is missing, so existing .esp_config files are unaffected.
        # NOTE: the DVFS skip above may already have consumed the first
        # trailing line into `line`, so scan starting from it rather than from
        # the next readline.
        self.dma_multi_ot_en.set(0)
        while line:
            if line.find("CONFIG_DMA_MULTI_OT_EN = y") != -1:
                self.dma_multi_ot_en.set(1)
            line = fp.readline()
        return 0

    def write_config(self, dsu_ip, dsu_eth):
        print("Writing backup configuration: \".esp_config.bak\"")
        fp = open('.esp_config.bak', 'w')
        has_dvfs = False
        fp.write("CPU_ARCH = " + self.CPU_ARCH.get() + "\n")
        fp.write("NCPU_TILE = " + str(self.noc.get_cpu_num(self)) + "\n")
        if self.transfers.get() == "Scatter/Gather":
            fp.write("CONFIG_HAS_SG = y\n")
        else:
            fp.write("#CONFIG_HAS_SG is not set\n")
        fp.write("CONFIG_NOC_ROWS = " + str(self.noc.rows) + "\n")
        fp.write("CONFIG_NOC_COLS = " + str(self.noc.cols) + "\n")
        fp.write("CONFIG_COH_NOC_WIDTH = " +
                 str(self.noc.coh_noc_width.get()) + "\n")
        fp.write("CONFIG_DMA_NOC_WIDTH = " +
                 str(self.noc.dma_noc_width.get()) + "\n")
        if self.noc.multicast_en.get() == 1:
            fp.write("CONFIG_MULTICAST_NOC_EN = y\n")
        else:
            fp.write("#CONFIG_MULTICAST_NOC_EN is not set\n")
        fp.write("CONFIG_MAX_MCAST_DESTS = " +
                 str(self.noc.max_mcast_dests.get()) + "\n")
        fp.write("CONFIG_QUEUE_SIZE = " +
                 str(self.noc.queue_size.get()) + "\n")
        if self.cache_en.get() == 1:
            fp.write("CONFIG_CACHE_EN = y\n")
        else:
            fp.write("#CONFIG_CACHE_EN is not set\n")
        if self.cache_rtl.get() == 1:
            fp.write("CONFIG_CACHE_RTL = y\n")
        else:
            fp.write("#CONFIG_CACHE_RTL is not set\n")
        if self.cache_spandex.get() == 1:
            fp.write("CONFIG_CACHE_SPANDEX = y\n")
        else:
            fp.write("#CONFIG_CACHE_SPANDEX is not set\n")
        fp.write("CONFIG_CPU_CACHES = " +
                 str(self.l2_sets.get()) +
                 " " +
                 str(self.l2_ways.get()) +
                 " " +
                 str(self.llc_sets.get()) +
                 " " +
                 str(self.llc_ways.get()) +
                 "\n")
        fp.write("CONFIG_ACC_CACHES = " + str(self.acc_l2_sets.get()
                                              ) + " " + str(self.acc_l2_ways.get()) + "\n")
        fp.write("CONFIG_CACHE_LINE_SIZE = " +
                 str(self.cache_line_size.get()) + "\n")
        fp.write("CONFIG_SLM_KBYTES = " + str(self.slm_kbytes.get()) + "\n")
        fp.write("CONFIG_DRAM_SIZE_MB = " + str(self.dram_size_mb.get()) + "\n")
        if self.jtag_en.get() == 1:
            fp.write("CONFIG_JTAG_EN = y\n")
        else:
            fp.write("#CONFIG_JTAG_EN is not set\n")
        if self.eth_en.get() == 1:
            fp.write("CONFIG_ETH_EN = y\n")
        else:
            fp.write("#CONFIG_ETH_EN is not set\n")
        if self.iolink_en.get() == 1:
            fp.write("CONFIG_IOLINK_EN = y\n")
        else:
            fp.write("#CONFIG_IOLINK_EN is not set\n")
        fp.write("CONFIG_IOLINK_WIDTH = " +
                 str(self.iolink_width.get()) + "\n")
        fp.write("CONFIG_MEM_LINK_WIDTH = " +
                 str(self.mem_link_width.get()) + "\n")
        if self.svga_en.get() == 1:
            fp.write("CONFIG_SVGA_EN = y\n")
        else:
            fp.write("#CONFIG_SVGA_EN is not set\n")
        if len(dsu_ip) == 8 and len(dsu_eth) == 12:
            self.dsu_ip = dsu_ip
            self.dsu_eth = dsu_eth
        fp.write("CONFIG_DSU_IP = " + self.dsu_ip + "\n")
        fp.write("CONFIG_DSU_ETH = " + self.dsu_eth + "\n")
        fp.write("CONFIG_CLK_STR = " + str(self.clk_str.get()) + "\n")
        self.sanitize_gt_vortex_config()
        fp.write("CONFIG_GT_VORTEX_NUM_CORES = " +
                 str(self.gt_vortex_num_cores.get()) + "\n")
        fp.write("CONFIG_GT_VORTEX_NUM_WARPS = " +
                 str(self.gt_vortex_num_warps.get()) + "\n")
        fp.write("CONFIG_GT_VORTEX_NUM_THREADS = " +
                 str(self.gt_vortex_num_threads.get()) + "\n")
        if self.gt_vortex_l2_enabled.get() == 1:
            fp.write("CONFIG_GT_VORTEX_L2_EN = y\n")
        else:
            fp.write("#CONFIG_GT_VORTEX_L2_EN is not set\n")
        if self.gt_vortex_l3_enabled.get() == 1:
            fp.write("CONFIG_GT_VORTEX_L3_EN = y\n")
        else:
            fp.write("#CONFIG_GT_VORTEX_L3_EN is not set\n")
        if self.noc.monitor_ddr.get() == 1:
            fp.write("CONFIG_MON_DDR = y\n")
        else:
            fp.write("#CONFIG_MON_DDR is not set\n")
        if self.noc.monitor_mem.get() == 1:
            fp.write("CONFIG_MON_MEM = y\n")
        else:
            fp.write("#CONFIG_MON_MEM is not set\n")
        if self.noc.monitor_inj.get() == 1:
            fp.write("CONFIG_MON_INJ = y\n")
        else:
            fp.write("#CONFIG_MON_INJ is not set\n")
        if self.noc.monitor_routers.get() == 1:
            fp.write("CONFIG_MON_ROUTERS = y\n")
        else:
            fp.write("#CONFIG_MON_ROUTERS is not set\n")
        if self.noc.monitor_accelerators.get() == 1:
            fp.write("CONFIG_MON_ACCELERATORS = y\n")
        else:
            fp.write("#CONFIG_MON_ACCELERATORS is not set\n")
        if self.noc.monitor_l2.get() == 1:
            fp.write("CONFIG_MON_L2 = y\n")
        else:
            fp.write("#CONFIG_MON_L2 is not set\n")
        if self.noc.monitor_llc.get() == 1:
            fp.write("CONFIG_MON_LLC = y\n")
        else:
            fp.write("#CONFIG_MON_LLC is not set\n")
        if self.noc.monitor_dvfs.get() == 1:
            fp.write("CONFIG_MON_DVFS = y\n")
        else:
            fp.write("#CONFIG_MON_DVFS is not set\n")
        i = 0
        for y in range(0, self.noc.rows):
            for x in range(0, self.noc.cols):
                tile = self.noc.topology[y][x]
                selection = tile.ip_type.get()
                is_cpu = False
                is_accelerator = False
                is_slm = False
                fp.write("TILE_" + str(y) + "_" + str(x) + " = ")
                # Tile number
                fp.write(str(i) + " ")
                # Tile type
                if self.IPs.PROCESSORS.count(selection):
                    is_cpu = True
                    fp.write("cpu")
                elif self.IPs.MISC.count(selection):
                    fp.write("misc")
                elif self.IPs.MEM.count(selection):
                    fp.write("mem")
                elif self.IPs.SLM.count(selection):
                    is_slm = True
                    fp.write("slm")
                elif self.IPs.ACCELERATORS.count(selection):
                    is_accelerator = True
                    fp.write("acc")
                else:
                    fp.write("empty")
                # Selected accelerator or tile type repeated
                fp.write(" " + selection)
                # SLM tile configuration
                if is_slm:
                    fp.write(" " + str(tile.has_ddr.get()))
                # Acceleator tile configuration
                if is_accelerator:
                    fp.write(" " + str(tile.point.get()))
                    fp.write(" " + str(tile.has_l2.get()))
                    fp.write(" " + str(tile.has_tdvfs.get()))
                    if tile.has_tdvfs.get():
                        has_dvfs = True
                    fp.write(" " + str(tile.vendor))
                fp.write("\n")
                i += 1
        if has_dvfs:
            fp.write("CONFIG_HAS_DVFS = y\n")
        else:
            fp.write("#CONFIG_HAS_DVFS is not set\n")
        if not self.dma_fence.get():
            fp.write("CONFIG_DMA_FENCE = n\n")
        if self.phys_addr_bits.get() != 32:
            fp.write(f"CONFIG_PHYS_ADDR_BITS = {self.phys_addr_bits.get()}\n")
        # Trailing optional knobs. These must stay after every positional
        # entry: read_config parses the file positionally and scans only the
        # tail for them.
        if self.dma_multi_ot_en.get() == 1:
            fp.write("CONFIG_DMA_MULTI_OT_EN = y\n")
        else:
            fp.write("#CONFIG_DMA_MULTI_OT_EN is not set\n")

    def check_cfg(self, line, token, end):
        line = line[line.find(token) + len(token):]
        line = line[:line.find(end)]
        line = line.strip()
        return line

    def set_IP(self):
        self.IP_ADDR = str(int('0x' + self.dsu_ip[:2],
                               16)) + "." + str(int('0x' + self.dsu_ip[2:4],
                                                    16)) + "." + str(int('0x' + self.dsu_ip[4:6],
                                                                         16)) + "." + str(int('0x' + self.dsu_ip[6:],
                                                                                              16))

    def __init__(
            self,
            ARCH_BITS,
            TECH_TYPE,
            TECH,
            LINUX_MAC,
            LEON3_STACK,
            FPGA_BOARD,
            EMU_TECH,
            EMU_FREQ,
            temporary,
            tk_master=None):
        self.ARCH_BITS = ARCH_BITS
        self.TECH_TYPE = TECH_TYPE
        self.TECH = TECH
        self.LINUX_MAC = LINUX_MAC
        self.LEON3_STACK = LEON3_STACK
        self.FPGA_BOARD = FPGA_BOARD
        self.ESP_EMU_TECH = EMU_TECH
        self.ESP_EMU_FREQ = EMU_FREQ
        self.transfers = StringVar(master=tk_master)
        # CPU architecture
        self.CPU_ARCH = StringVar(master=tk_master)
        # Cache hierarchy
        self.cache_en = IntVar(master=tk_master)
        self.cache_rtl = IntVar(master=tk_master)
        self.cache_spandex = IntVar(master=tk_master)
        self.cache_impl = StringVar(master=tk_master)
        self.l2_sets = IntVar(master=tk_master)
        self.l2_ways = IntVar(master=tk_master)
        self.llc_sets = IntVar(master=tk_master)
        self.llc_ways = IntVar(master=tk_master)
        self.acc_l2_sets = IntVar(master=tk_master)
        self.acc_l2_ways = IntVar(master=tk_master)
        self.cache_line_size = IntVar(master=tk_master)
        # Multiple outstanding DMA reads at the memory-tile AXI proxy
        # (0 = the memory tile serves DMA reads one at a time, 1 = enabled)
        self.dma_multi_ot_en = IntVar(master=tk_master)
        # SLM
        self.phys_addr_bits = IntVar(master=tk_master, value=32)
        self.dma_fence = IntVar(master=tk_master, value=1)
        self.slm_kbytes = IntVar(master=tk_master)
        self.dram_size_mb = IntVar(master=tk_master, value=1024)
        # Peripherals
        self.jtag_en = IntVar(master=tk_master)
        self.eth_en = IntVar(master=tk_master)
        self.iolink_en = IntVar(master=tk_master)
        self.iolink_width = IntVar(master=tk_master)
        self.mem_link_width = IntVar(master=tk_master)
        self.svga_en = IntVar(master=tk_master)
        # Debug Link
        self.dsu_ip = ""
        self.dsu_eth = ""
        # Advanced Configuration
        self.clk_str = IntVar(master=tk_master)
        self.sync_en = IntVar(master=tk_master)
        # GT_VORTEX (GUI choices are filtered to configurations whose derived
        # AXI ID width stays within ESP's third-party accelerator limit)
        self.gt_vortex_num_cores = IntVar(master=tk_master)
        self.gt_vortex_num_warps = IntVar(master=tk_master)
        self.gt_vortex_num_threads = IntVar(master=tk_master)
        self.gt_vortex_l2_enabled = IntVar(master=tk_master)
        self.gt_vortex_l3_enabled = IntVar(master=tk_master)
        self.gt_vortex_num_cores.set(self.GT_VORTEX_DEFAULT_CORES)
        self.gt_vortex_num_warps.set(self.GT_VORTEX_DEFAULT_WARPS)
        self.gt_vortex_num_threads.set(self.GT_VORTEX_DEFAULT_THREADS)
        self.gt_vortex_l2_enabled.set(self.GT_VORTEX_DEFAULT_L2_ENABLED)
        self.gt_vortex_l3_enabled.set(self.GT_VORTEX_DEFAULT_L3_ENABLED)

        # Define whether SGMII has to be used or not: it is not used for
        # ProFPGA boards
        if self.FPGA_BOARD.find("profpga") != -1:
            self.HAS_SGMII = False

        # Define maximum number of memory tiles
        self.nmem_max = 1
        if self.FPGA_BOARD == "profpga-xc7v2000t" or self.FPGA_BOARD == "xilinx-vcu118-xcvu9p":
            self.nmem_max = 2
        elif self.FPGA_BOARD == "profpga-xcvu440":
            self.nmem_max = 4
        elif self.FPGA_BOARD == "profpga-xcvu19p":
            self.nmem_max = 7

        # Read GRLIB configurations
        with open("../grlib/grlib_config.vhd") as fp:
            for line in fp:
                # Check if Leon3 is configured to use the FPU
                if line.find("CFG_FPU : integer") != -1:
                    self.LEON3_HAS_FPU = self.check_cfg(
                        line, "integer := ", " ")

        # Read ESP configuration
        self.noc = ncfg.NoC(tk_master)
        self.read_config(temporary)
        self.set_IP()

        # Discover components
        self.IPs = Components(
            self.TECH,
            self.noc.dma_noc_width.get(),
            self.CPU_ARCH.get())
        self.update_list_of_ips()
