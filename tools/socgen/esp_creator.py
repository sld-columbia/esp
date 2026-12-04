#!/usr/bin/env python3

# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

###############################################################################
#
# Graphic User Interface for ESP SoC-map
#
###############################################################################

import customtkinter as ctk
import math

import os.path
import shutil
from subprocess import Popen, PIPE

from NoCConfiguration import *
from soc import *
from socmap_gen import *
from mmi64_gen import *


def print_usage():
    print("Usage                    : ./esp_creator.py <arch_bits> <tech_type> <tech> <linux_mac> <leon3_stack> <fpga_board> <emu_tech> <emu_freq>")
    print("")
    print("")
    print("      <arch_bits>        : Word size for CPU architecture (32 for Leon3/Ibex, 64 for Ariane/CVA6)")
    print("      <tech_type>        : Technology type (fpga or asic)")
    print("      <tech>             : Target technology (e.g. virtex7, virtexu, virtexup, ...)")
    print("      <linux_mac>        : MAC Address for Linux network interface")
    print("      <leon3_stack>      : Stack Pointer for LEON3")
    print("      <fpga_board>       : Target FPGA board")
    print("      <emu_tech>         : Target technology override for FPGA emulation of ASIC design")
    print("      <emu_freq>         : Ethernet MDC scaler override for FPGA emulation of ASIC design")
    print("")


class StyledComponents:
    @staticmethod
    def Panel(frame, fg_color="#ebebeb"):
        """Styled panel."""
        return ctk.CTkFrame(frame, fg_color=fg_color)

    @staticmethod
    def Header(frame, text, row, column, font=("Arial", 12, "bold")):
        """Styled header."""
        label = ctk.CTkLabel(frame, text=text, font=font, pady=15)
        label.grid(row=row, column=column, columnspan=2)
        return label

    @staticmethod
    def KeyLabel(frame, text, row, column, font=("Arial", 10)):
        """Styled label for the key columns."""
        label = ctk.CTkLabel(frame, text=text, font=font)
        label.grid(row=row, column=column, sticky="w", pady=5, padx=20)
        return label

    @staticmethod
    def ValueLabel(frame, text, width=200, font=("Arial", 10, "bold")):
        """Styled label for the value columns."""
        label = ctk.CTkLabel(frame, text=text, width=width, font=font)
        label.pack(anchor="w", padx=3, pady=3)
        return label

    @staticmethod
    def ValueFrame(frame, row, column):
        """Styled label for the value columns."""
        frame = ctk.CTkFrame(frame)
        frame.grid(row=row, column=column, pady=5, padx=15)
        return frame

    @staticmethod
    def OptionMenu(
            parent,
            variable,
            values,
            width=200,
            command=None,
            anchor="center"):
        """Create a styled option menu."""
        menu = ctk.CTkOptionMenu(
            parent,
            variable=variable,
            values=values,
            fg_color="white",
            bg_color="#e8e8e8",
            button_color="#e8e8e8",
            width=width,
            text_color="black",
            font=(
                "Arial",
                10),
            button_hover_color="lightgrey",
            anchor=anchor,
            dropdown_fg_color="white",
            dropdown_font=(
                "Arial",
                10),
            dropdown_hover_color="#e8e8e8",
            command=command)
        menu.pack(anchor="w", padx=3, pady=3)
        return menu

    @staticmethod
    def CheckBoxWithLabel(
            frame,
            variable,
            text,
            state,
            row,
            column,
            command=None):
        """Create a styled checkbox with label."""
        check_frame = ctk.CTkFrame(frame, fg_color="transparent")
        check_frame.grid(row=row, column=column, padx=(20, 10))
        label = ctk.CTkLabel(
            check_frame, text=text, font=(
                "Arial", 11), width=140, anchor="w")
        label.pack(side="right", pady=10)
        checkbox = ctk.CTkCheckBox(
            check_frame,
            variable=variable,
            text="",
            state=state,
            command=command,
            fg_color="green",
            border_color="grey",
            corner_radius=0,
            width=0,
            checkbox_width=18,
            checkbox_height=18,
            onvalue=1,
            offvalue=0,
            hover=False)
        checkbox.pack(side="left", anchor="e")
        return label, checkbox

    @staticmethod
    def Entry(frame, placeholder_text):
        entry = ctk.CTkEntry(
            frame,
            placeholder_text=placeholder_text,
            width=200,
            font=(
                "Arial",
                10),
            placeholder_text_color="black",
            border_width=0)
        entry.pack(anchor="center", padx=3, pady=3)
        return entry


class SocConfigFrame:
    def set_cpu_specific_labels(self, soc):
        if soc.CPU_ARCH.get() in ("ariane", "cva6"):
            self.fpu_value.configure(text="ETH FPnew")
        elif soc.CPU_ARCH.get() == "leon3" and soc.LEON3_HAS_FPU == "7":
            self.fpu_value.configure(text="SLD FPU")
        elif soc.CPU_ARCH.get() == "leon3" and soc.LEON3_HAS_FPU == "(1+0)":
            self.fpu_value.configure(text="GRFPU")
        else:
            self.fpu_value.configure(text="None")

    def __init__(self, soc, left_panel, main_frame):
        self.soc = soc
        self.left_panel = left_panel
        self.main_frame = main_frame

        self.soc_config_frame = ctk.CTkFrame(self.left_panel)
        self.soc_config_frame.pack(fill="x", padx=(8, 3), pady=10)
        self.soc_config_label = StyledComponents.Header(
            self.soc_config_frame, "SoC Configuration", 0, 0)

        # Target Technology
        self.tech_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "Target Technology", 1, 0)
        self.tech_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.tech_value_frame.grid(row=1, column=1, pady=5, padx=15)
        self.tech_value = StyledComponents.ValueLabel(
            self.tech_value_frame, self.soc.TECH)

        # FPGA Board
        self.fpga_board_text = self.soc.FPGA_BOARD[:22] + \
            (self.soc.FPGA_BOARD[22:] and ' ..')
        self.fpga_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "FPGA Board", 2, 0)
        self.fpga_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.fpga_value_frame.grid(row=2, column=1, pady=5, padx=15)
        self.fpga_value = StyledComponents.ValueLabel(
            self.fpga_value_frame, self.fpga_board_text)

        # CPU Architecture
        self.cpu_choices = ["leon3", "ariane", "cva6", "ibex"]
        self.cpu_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "CPU Architecture", 3, 0)
        self.cpu_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.cpu_value_frame.grid(row=3, column=1, pady=5, padx=15)
        self.cpu_value_menu = StyledComponents.OptionMenu(
            self.cpu_value_frame,
            self.soc.CPU_ARCH,
            self.cpu_choices,
            command=main_frame.update_noc_config)

        # FPU
        self.fpu_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "Floating-Point Unit", 4, 0)
        self.fpu_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.fpu_value_frame.grid(row=4, column=1, pady=5, padx=15)
        self.fpu_value = StyledComponents.ValueLabel(
            self.fpu_value_frame, "None")
        self.set_cpu_specific_labels(self.soc)

        # Data Allocation Strategy
        self.das_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "Data Allocation Strategy", 5, 0)
        self.das_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.das_value_frame.grid(row=5, column=1, pady=5, padx=15)
        self.das_value_menu = StyledComponents.OptionMenu(
            self.das_value_frame, self.soc.transfers, [
                "Big physical area", "Scatter/Gather"])

        # SLM KB per Tile
        self.slm_kbytes_choices = [
            "64", "128", "256", "512", "1024", "2048", "4096"]
        self.slm_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "SLM KB Per Tile", 6, 0)
        self.slm_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.slm_value_frame.grid(row=6, column=1, pady=(5, 20), padx=15)
        self.slm_value_menu = StyledComponents.OptionMenu(
            self.slm_value_frame,
            self.soc.slm_kbytes,
            self.slm_kbytes_choices,
            command=main_frame.update_noc_config)

        # Multiple outstanding DMA reads at the memory-tile AXI proxy.
        # Off by default: clearing it makes the memory tile serve DMA reads
        # one at a time, as before.
        self.dma_multi_ot_label, self.dma_multi_ot_checkbox = \
            StyledComponents.CheckBoxWithLabel(
                self.soc_config_frame,
                self.soc.dma_multi_ot_en,
                "Multi-outstanding DMA",
                "normal", 7, 0,
                command=main_frame.update_noc_config)

        # DRAM Size
        self.dram_size_choices = [
            "1024", "2048"]
        self.dram_size_label = StyledComponents.KeyLabel(
            self.soc_config_frame, "DDR Size (MB)", 8, 0)
        self.dram_size_value_frame = ctk.CTkFrame(self.soc_config_frame)
        self.dram_size_value_frame.grid(row=8, column=1, pady=(5, 20), padx=15)
        self.dram_size_value_menu = StyledComponents.OptionMenu(
            self.dram_size_value_frame,
            self.soc.dram_size_mb,
            self.dram_size_choices,
            command=main_frame.update_noc_config)

        if self.soc.FPGA_BOARD == "xilinx-vcu118-xcvu9p":
            StyledComponents.KeyLabel(self.soc_config_frame, "Physical address bits", 9, 0)
            width_frame = ctk.CTkFrame(self.soc_config_frame)
            width_frame.grid(row=9, column=1, pady=(5, 20), padx=15)
            self.phys_addr_bits_menu = StyledComponents.OptionMenu(
                width_frame, self.soc.phys_addr_bits, ["32", "48"],
                command=main_frame.update_noc_config)


class PeripheralsConfigFrame:
    def __init__(self, soc, left_panel, main_frame):
        self.soc = soc
        self.left_panel = left_panel
        self.main_frame = main_frame

        self.peripherals_frame = StyledComponents.Panel(
            self.left_panel, fg_color="#ebebeb")
        self.peripherals_frame.pack(fill="x", padx=(8, 3), pady=(0, 10))
        self.peripherals_label = StyledComponents.Header(
            self.peripherals_frame, "Peripherals", 0, 0)

        # UART
        self.uart_label, self.uart_checkbox = StyledComponents.CheckBoxWithLabel(
            self.peripherals_frame, None, "UART", "disabled", 1, 0)
        self.uart_checkbox.select()

        # JTAGssh
        self.jtag_label, self.jtag_checkbox = StyledComponents.CheckBoxWithLabel(
            self.peripherals_frame, self.soc.jtag_en, "SoCProbe", "normal", 1, 1, command=main_frame.update_noc_config)
        if soc.TECH_TYPE == "asic" or soc.TECH == "inferred" or soc.ESP_EMU_TECH != "none":
            self.jtag_checkbox.configure(state="normal")
            self.jtag_label.configure(text_color="black")
        else:
            self.jtag_checkbox.configure(state="disabled")
            self.jtag_label.configure(text_color="grey")

        # Ethernet
        self.eth_label, self.eth_checkbox = StyledComponents.CheckBoxWithLabel(
            self.peripherals_frame, self.soc.eth_en, "Ethernet", "normal", 2, 0, command=main_frame.update_noc_config)
        if not (soc.TECH_TYPE == "asic" or soc.TECH ==
                "inferred" or soc.ESP_EMU_TECH != "none"):
            self.eth_checkbox.select()
            self.eth_checkbox.configure(state="disabled")

        # Custom IO Link
        iolink_width_choices = ["8", "16", "32"]
        self.custom_io_label, self.custom_io_checkbox = StyledComponents.CheckBoxWithLabel(
            self.peripherals_frame, self.soc.iolink_en, "Custom IO Link", "normal", 4, 0, command=main_frame.update_noc_config)
        if soc.TECH_TYPE == "asic" or soc.TECH == "inferred" or soc.ESP_EMU_TECH != "none":
            self.menu_frame = ctk.CTkFrame(
                self.peripherals_frame, fg_color="transparent")
            self.menu_frame.grid(row=4, column=1, padx=(20, 10))
            self.custom_io_menu = ctk.CTkOptionMenu(
                self.menu_frame,
                values=iolink_width_choices,
                variable=self.soc.iolink_width,
                fg_color="white",
                bg_color="#e8e8e8",
                button_color="#e8e8e8",
                width=200,
                text_color="black",
                font=(
                    "Arial",
                    10),
                button_hover_color="lightgrey",
                anchor="center",
                dropdown_fg_color="white",
                dropdown_font=(
                    "Arial",
                    10),
                dropdown_hover_color="#e8e8e8",
                command=main_frame.update_noc_config)
            self.custom_io_menu.pack()
        else:
            self.custom_io_checkbox.configure(state="disabled")
            self.custom_io_label.configure(text_color="grey")

        # FPGA Memory Link:
        mem_link_width_choices = ["32", "64", "128", "256", "512"]
        self.fpga_mem_label = StyledComponents.KeyLabel(
            self.peripherals_frame, "FPGA Memory Link", 3, 0, font=("Arial", 11))
        if soc.TECH_TYPE == "asic" or soc.TECH == "inferred" or soc.ESP_EMU_TECH != "none":
            self.mem_menu_frame = ctk.CTkFrame(
                self.peripherals_frame, fg_color="transparent")
            self.mem_menu_frame.grid(row=3, column=1, padx=(20, 10))
            self.fpga_mem_menu = ctk.CTkOptionMenu(
                self.mem_menu_frame,
                values=mem_link_width_choices,
                variable=self.soc.mem_link_width,
                fg_color="white",
                bg_color="#e8e8e8",
                button_color="#e8e8e8",
                width=200,
                text_color="black",
                font=(
                    "Arial",
                    10),
                button_hover_color="lightgrey",
                anchor="center",
                dropdown_fg_color="white",
                dropdown_font=(
                    "Arial",
                    10),
                dropdown_hover_color="#e8e8e8",
                command=main_frame.update_noc_config)
            self.fpga_mem_menu.pack()
        else:
            self.fpga_mem_label.configure(text_color="grey")

        # SVGA
        self.svga_label, self.svga_checkbox = StyledComponents.CheckBoxWithLabel(
            self.peripherals_frame, self.soc.svga_en, "SVGA", "normal", 2, 1, command=main_frame.update_noc_config)
        if not (soc.FPGA_BOARD.find("profpga") != -
                1 and (soc.TECH == "virtex7" or soc.TECH == "virtexu")):
            self.svga_checkbox.configure(state="disabled")
            self.svga_label.configure(text_color="grey")


class DebugLinkConfigFrame:
    def __init__(self, soc, left_panel):
        self.soc = soc
        self.left_panel = left_panel

        self.debug_link_frame = ctk.CTkFrame(
            self.left_panel, fg_color="#ebebeb")
        self.debug_link_frame.pack(fill="x", padx=(8, 3), pady=10)
        self.debug_link_label = StyledComponents.Header(
            self.debug_link_frame, "Debug Link", 0, 0)

        # IP Address (dec)
        self.ip_addr_label = StyledComponents.KeyLabel(
            self.debug_link_frame, "IP Address (dec)", 1, 0)
        self.ip_addr_value_frame = ctk.CTkFrame(self.debug_link_frame)
        self.ip_addr_value_frame.grid(row=1, column=1, pady=5, padx=15)
        self.ip_addr_value = StyledComponents.ValueLabel(
            self.ip_addr_value_frame, self.soc.IP_ADDR)

        # IP Address (hex)
        self.ip_addr_label = StyledComponents.KeyLabel(
            self.debug_link_frame, "IP Address (hex)", 2, 0)
        self.ip_addr_value_frame = ctk.CTkFrame(self.debug_link_frame)
        self.ip_addr_value_frame.grid(row=2, column=1, pady=5, padx=15)
        self.ip_addr_value = StyledComponents.Entry(
            self.ip_addr_value_frame, "")

        # MAC Address (hex)
        self.mac_addr_label = StyledComponents.KeyLabel(
            self.debug_link_frame, "MAC Address (hex)", 3, 0)
        self.mac_addr_value_frame = ctk.CTkFrame(self.debug_link_frame)
        self.mac_addr_value_frame.grid(row=3, column=1, pady=5, padx=15)
        self.mac_addr_value = StyledComponents.Entry(
            self.mac_addr_value_frame, "")

    def update_frame(self):
        if len(self.soc.dsu_ip) == 8 and len(self.soc.dsu_eth) == 12:
            self.ip_addr_value.insert(0, self.soc.dsu_ip)
            self.mac_addr_value.insert(0, self.soc.dsu_eth)


class CachesConfigFrame:
    def __init__(self, soc, left_panel, main_frame):
        self.soc = soc
        self.left_panel = left_panel
        self.main_frame = main_frame

        self.sets_choices = [
            "32",
            "64",
            "128",
            "256",
            "512",
            "1024",
            "2048",
            "4096",
            "8192"]
        self.l2_ways_choices = ["2", "4", "8"]
        self.llc_ways_choices = ["4", "8", "16"]
        self.cache_choices = ["ESP RTL", "SPANDEX HLS", "ESP HLS"]
        self.cache_line_choices = ["128", "256", "512"]

        self.caches_frame = ctk.CTkFrame(self.left_panel, fg_color="#ebebeb")
        self.caches_frame.pack(padx=(8, 3), pady=(10, 20), fill="x")
        self.title_label = StyledComponents.Header(
            self.caches_frame, "Caches Configuration", 0, 0)

        self.enable_caches_cb = ctk.CTkCheckBox(
            self.caches_frame,
            variable=self.soc.cache_en,
            text="Enable Caches",
            fg_color="green",
            border_color="grey",
            width=0,
            corner_radius=0,
            checkbox_width=18,
            checkbox_height=18,
            onvalue=1,
            offvalue=0,
            font=(
                "Arial",
                10),
            hover=False,
            command=main_frame.update_noc_config)
        self.enable_caches_cb.grid(
            row=1, column=0, sticky="w", padx=20, pady=20)

        self.l2_label = ctk.CTkLabel(
            self.caches_frame,
            text="Implementation",
            font=(
                "Arial",
                10))
        self.l2_label.grid(row=2, column=0, padx=20, pady=(10, 5), sticky="w")

        self.esp_rtl_frame = ctk.CTkFrame(self.caches_frame)
        self.esp_rtl_frame.grid(row=2, column=1, padx=20, pady=5)
        self.esp_rtl_dd = StyledComponents.OptionMenu(
            self.esp_rtl_frame,
            self.soc.cache_impl,
            self.cache_choices,
            width=160,
            command=main_frame.update_noc_config)

        self.l2_label = ctk.CTkLabel(
            self.caches_frame,
            text="Cache Line Size",
            font=(
                "Arial",
                10))
        self.l2_label.grid(row=3, column=0, padx=20, pady=(10, 5), sticky="w")

        self.cache_line_frame = ctk.CTkFrame(self.caches_frame)
        self.cache_line_frame.grid(row=3, column=1, padx=20, pady=5)
        self.cache_line_dd = StyledComponents.OptionMenu(
            self.cache_line_frame,
            self.soc.cache_line_size,
            self.cache_line_choices,
            width=160,
            command=main_frame.update_noc_config)

        self.l2_label = ctk.CTkLabel(
            self.caches_frame,
            text="L2 Sets, Ways",
            font=(
                "Arial",
                10))
        self.llc_label = ctk.CTkLabel(
            self.caches_frame,
            text="LLC Sets, Ways",
            font=(
                "Arial",
                10))
        self.acc_l2_label = ctk.CTkLabel(
            self.caches_frame,
            text="Acc L2 Sets, Ways",
            font=(
                "Arial",
                10))

        self.l2_label.grid(row=4, column=0, padx=20, pady=(10, 5), sticky="w")
        self.llc_label.grid(row=4, column=1, padx=20, pady=(10, 5), sticky="w")
        self.acc_l2_label.grid(
            row=7, column=0, padx=20, pady=(
                10, 5), sticky="w")

        self.l2_sets_frame = ctk.CTkFrame(self.caches_frame)
        self.l2_sets_frame.grid(row=5, column=0, padx=20, pady=5)
        self.l2_sets_dd = StyledComponents.OptionMenu(
            self.l2_sets_frame,
            self.soc.l2_sets,
            self.sets_choices,
            width=165,
            command=main_frame.update_noc_config)

        self.l2_ways_frame = ctk.CTkFrame(self.caches_frame)
        self.l2_ways_frame.grid(row=6, column=0, padx=20, pady=5)
        self.l2_ways_dd = StyledComponents.OptionMenu(
            self.l2_ways_frame,
            self.soc.l2_ways,
            self.l2_ways_choices,
            width=165,
            command=main_frame.update_noc_config)

        self.llc_sets_frame = ctk.CTkFrame(self.caches_frame)
        self.llc_sets_frame.grid(row=5, column=1, padx=20, pady=5)
        self.llc_sets_dd = StyledComponents.OptionMenu(
            self.llc_sets_frame,
            self.soc.llc_sets,
            self.sets_choices,
            width=165,
            command=main_frame.update_noc_config)
       
        self.llc_ways_frame = ctk.CTkFrame(self.caches_frame)
        self.llc_ways_frame.grid(row=6, column=1, padx=20, pady=5)
        self.llc_ways_dd = StyledComponents.OptionMenu(
            self.llc_ways_frame,
            self.soc.llc_ways,
            self.llc_ways_choices,
            width=165,
            command=main_frame.update_noc_config)

        self.acc_l2_sets_frame = ctk.CTkFrame(self.caches_frame)
        self.acc_l2_sets_frame.grid(row=8, column=0, padx=20, pady=5)
        self.acc_l2_sets_dd = StyledComponents.OptionMenu(
            self.acc_l2_sets_frame,
            self.soc.acc_l2_sets,
            self.sets_choices,
            width=165,
            command=main_frame.update_noc_config)

        self.acc_l2_ways_frame = ctk.CTkFrame(self.caches_frame)
        self.acc_l2_ways_frame.grid(row=9, column=0, padx=20, pady=5)
        self.acc_l2_ways_dd = StyledComponents.OptionMenu(
            self.acc_l2_ways_frame,
            self.soc.acc_l2_ways,
            self.l2_ways_choices,
            width=165,
            command=main_frame.update_noc_config)

class AdvancedConfigFrame:
    def on_clock_strategy_change(self, selected_label):
        # Map GUI label -> numeric config value expected by soc.py/socmap_gen.py
        self.soc.clk_str.set(self.clk_strategy_to_id.get(selected_label, 0))
        self.main_frame.update_noc_config()

    def __init__(self, soc, left_panel, main_frame):
        self.soc = soc
        self.left_panel = left_panel
        self.main_frame = main_frame

        self.adv_frame = ctk.CTkFrame(self.left_panel, fg_color="#ebebeb")
        self.adv_frame.pack(padx=(8, 3), pady=(10, 20), fill="x")
        self.title_label = StyledComponents.Header(
            self.adv_frame, "Advanced Settings", 0, 0)

        self.clk_label = ctk.CTkLabel(
            self.adv_frame,
            text="Clock Strategy",
            font=("Arial", 10))
        self.clk_label.grid(row=1, column=0, sticky="w", pady=5, padx=(20, 40))
        self.clk_value_frame = ctk.CTkFrame(self.adv_frame)
        self.clk_value_frame.grid(row=1, column=1, pady=5, padx=20)

        self.clk_strategy_labels = ["Dual external", "Multi DCO", "Single DCO"]
        self.clk_strategy_to_id = {
            "Dual external": 0,
            "Multi DCO": 1,
            "Single DCO": 2
        }

        # Initialize menu label from existing numeric config value.
        current_id = self.soc.clk_str.get()
        if current_id < 0 or current_id >= len(self.clk_strategy_labels):
            current_id = 0
        self.clk_str_label = StringVar(value=self.clk_strategy_labels[current_id])

        if soc.TECH_TYPE == "asic" or soc.TECH == "inferred" or soc.ESP_EMU_TECH != "none":
            self.clk_value_menu = ctk.CTkOptionMenu(
                self.clk_value_frame,
                variable=self.clk_str_label,
                values=self.clk_strategy_labels,
                fg_color="white",
                bg_color="#e8e8e8",
                button_color="#e8e8e8",
                width=200,
                text_color="black",
                font=("Arial", 10),
                button_hover_color="lightgrey",
                anchor="center",
                dropdown_fg_color="white",
                dropdown_font=("Arial", 10),
                dropdown_hover_color="#e8e8e8",
                command=self.on_clock_strategy_change)
            self.clk_value_menu.pack(anchor="center", padx=3, pady=3)
        else:
            self.clk_value = ctk.CTkLabel(
                self.clk_value_frame,
                text="Dual external",
                width=200,
                font=("Arial", 10, "bold"))
            self.clk_value.pack(anchor="center", padx=3, pady=3)


class VortexConfigFrame:
    def __init__(self, soc, left_panel, main_frame):
        self.soc = soc
        self.left_panel = left_panel
        self.main_frame = main_frame

        self.vortex_frame = ctk.CTkFrame(self.left_panel, fg_color="#ebebeb")
        self.vortex_frame.pack(padx=(8, 3), pady=(10, 20), fill="x")
        self.title_label = StyledComponents.Header(
            self.vortex_frame, "Vortex Configuration", 0, 0)


        self.cores_label = ctk.CTkLabel(
            self.vortex_frame,
            text="Cores",
            font=("Arial", 10))
        self.cores_label.grid(row=2, column=0, padx=20, pady=5, sticky="w")
        self.cores_frame = ctk.CTkFrame(self.vortex_frame)
        self.cores_frame.grid(row=2, column=1, padx=20, pady=5)
        self.cores_dd = StyledComponents.OptionMenu(
            self.cores_frame,
            self.soc.gt_vortex_num_cores,
            self._as_strings(self.soc.gt_vortex_compatible_core_choices()),
            width=160,
            command=main_frame.update_noc_config)

        self.warps_label = ctk.CTkLabel(
            self.vortex_frame,
            text="Warps",
            font=("Arial", 10))
        self.warps_label.grid(row=3, column=0, padx=20, pady=5, sticky="w")
        self.warps_frame = ctk.CTkFrame(self.vortex_frame)
        self.warps_frame.grid(row=3, column=1, padx=20, pady=5)
        self.warps_dd = StyledComponents.OptionMenu(
            self.warps_frame,
            self.soc.gt_vortex_num_warps,
            self._as_strings(self.soc.gt_vortex_warp_choices()),
            width=160,
            command=main_frame.update_noc_config)

        self.threads_label = ctk.CTkLabel(
            self.vortex_frame,
            text="Threads",
            font=("Arial", 10))
        self.threads_label.grid(row=4, column=0, padx=20, pady=5, sticky="w")
        self.threads_frame = ctk.CTkFrame(self.vortex_frame)
        self.threads_frame.grid(row=4, column=1, padx=20, pady=5)
        self.threads_dd = StyledComponents.OptionMenu(
            self.threads_frame,
            self.soc.gt_vortex_num_threads,
            self._as_strings(self.soc.gt_vortex_compatible_thread_choices()),
            width=160,
            command=main_frame.update_noc_config)

        self.l2_label, self.l2_checkbox = StyledComponents.CheckBoxWithLabel(
            self.vortex_frame,
            self.soc.gt_vortex_l2_enabled,
            "L2 Cache",
            "normal",
            5,
            0,
            command=main_frame.update_noc_config)
        self.l3_label, self.l3_checkbox = StyledComponents.CheckBoxWithLabel(
            self.vortex_frame,
            self.soc.gt_vortex_l3_enabled,
            "L3 Cache",
            "normal",
            5,
            1,
            command=main_frame.update_noc_config)
        self.refresh()

    def _as_strings(self, values):
        return [str(value) for value in values]

    def refresh(self):
        self.soc.sanitize_gt_vortex_config()
        self.cores_dd.configure(
            values=self._as_strings(self.soc.gt_vortex_compatible_core_choices()))
        self.warps_dd.configure(
            values=self._as_strings(self.soc.gt_vortex_warp_choices()))
        self.threads_dd.configure(
            values=self._as_strings(self.soc.gt_vortex_compatible_thread_choices()))



class EspCreator:
    def __init__(self, root, _soc):
        self.soc = _soc
        self.noc = self.soc.noc
        self.root = root

        # Scrollable main frame
        self.main_frame = ctk.CTkFrame(self.root)
        self.main_frame.pack(padx=10, pady=10, fill="both", expand=True)

        self.main_frame.grid_rowconfigure(0, weight=1)  # Allow rows to expand
        self.main_frame.grid_columnconfigure(
            0, weight=0)  # Fixed width for left panel
        self.main_frame.grid_columnconfigure(
            1, weight=1)  # Expandable for right panel

        # Scrollable left panel
        self.left_panel = ctk.CTkScrollableFrame(
            self.main_frame, width=525, height=680)
        self.left_panel.grid(row=0, column=0, sticky="ns", padx=10, pady=10)

        # Canvas for right panel with both horizontal and vertical scrolling
        self.right_canvas = Canvas(self.main_frame)
        self.right_canvas.grid(
            row=0,
            column=1,
            sticky="nsew",
            padx=10,
            pady=10)

        # Horizontal scrollbar
        self.h_scrollbar = ctk.CTkScrollbar(
            self.main_frame,
            orientation="horizontal",
            command=self.right_canvas.xview)
        self.h_scrollbar.grid(row=1, column=1, sticky="ew")

        # Vertical scrollbar
        self.v_scrollbar = ctk.CTkScrollbar(
            self.main_frame,
            orientation="vertical",
            command=self.right_canvas.yview)
        self.v_scrollbar.grid(row=0, column=2, sticky="ns")

        # Configure the canvas to use the scrollbars
        self.right_canvas.configure(
            xscrollcommand=self.h_scrollbar.set,
            yscrollcommand=self.v_scrollbar.set)

        # Embed a frame within the canvas
        self.right_panel_frame = ctk.CTkFrame(self.right_canvas)
        self.right_canvas.create_window(
            (0, 0), window=self.right_panel_frame, anchor="nw")

        # Configure the scroll region
        def configure_canvas(event):
            self.right_canvas.configure(
                scrollregion=self.right_canvas.bbox("all"))

        self.right_panel_frame.bind("<Configure>", configure_canvas)

        # Static configuration frames
        self.soc_config_frame = SocConfigFrame(self.soc, self.left_panel, self)
        self.peripherals_config_frame = PeripheralsConfigFrame(
            self.soc, self.left_panel, self)
        self.debug_link_config_frame = DebugLinkConfigFrame(
            self.soc, self.left_panel)
        self.debug_link_config_frame.update_frame()
        self.adv_config_frame = AdvancedConfigFrame(
            self.soc, self.left_panel, self)
        self.vortex_config_frame = VortexConfigFrame(
            self.soc, self.left_panel, self)
        self.caches_config_frame = CachesConfigFrame(
            self.soc, self.left_panel, self)
        self.noc_config_frame = NoCConfigFrame(
            self.soc, self.left_panel, self.right_panel_frame)

        self.message_frame = ctk.CTkFrame(self.left_panel, fg_color="#ebebeb")
        self.message_frame.pack(padx=(8, 3), pady=(10, 20), fill="x")
        self.title_label = ctk.CTkLabel(
            self.message_frame, text="Messages", font=(
                "Arial", 10, "bold"))
        self.title_label.pack(fill="x", expand=True, pady=10)
        self.message = ctk.CTkTextbox(
            self.message_frame, height=150, wrap=WORD)
        self.message.pack(fill="x", expand=True)

        self.gen_soc_config = ctk.CTkButton(
            self.left_panel, text="Generate SoC Configuration", font=(
                "Arial", 12), height=40, command=self.generate_files)
        self.gen_soc_config.pack(fill="x", pady=15)
        self.gen_soc_config.configure(state="disabled")

        self.noc_config_frame.set_message(
            self.message, self.soc_config_frame, self.gen_soc_config)
        #self.noc_config_frame.create_noc()
        self.noc_config_frame.update_frame()

    def update_noc_config(self, *args):
        if soc.CPU_ARCH.get() in ("ariane", "cva6"):
            self.soc.ARCH_BITS = 64
        else:
            self.soc.ARCH_BITS = 32
        self.soc.IPs = Components(
            self.soc.TECH,
            self.noc.dma_noc_width.get(),
            soc.CPU_ARCH.get())
        self.soc.update_list_of_ips()
        self.soc.changed()
        self.vortex_config_frame.refresh()
        self.noc_config_frame.changed()

    def generate_files(self):
        self.noc_config_frame.changed()
        try:
            self.generate_socmap()
        except AddressConfigError as error:
            messagebox.showerror("ESP configuration", str(error))
            return
        self.generate_mmi64_regs()
        if os.path.isfile(".esp_config.bak"):
            shutil.move(".esp_config.bak", ".esp_config")

    def generate_socmap(self):
        esp_config = soc_config(self.soc)
        create_socmap(esp_config, self.soc)
        self.soc.write_config(
            self.debug_link_config_frame.ip_addr_value.get(),
            self.debug_link_config_frame.mac_addr_value.get())

    def generate_mmi64_regs(self):
        create_mmi64_regs(self.soc)


ARCH_BITS = int(sys.argv[1])
TECH_TYPE = sys.argv[2]
TECH = sys.argv[3]
LINUX_MAC = sys.argv[4]
LEON3_STACK = sys.argv[5]
FPGA_BOARD = sys.argv[6]
EMU_TECH = sys.argv[7]
EMU_FREQ = sys.argv[8]

ctk.set_appearance_mode("light")
ctk.set_default_color_theme("dark-blue")

root = ctk.CTk()
root.title("ESP SoC Generator")
soc = SoC_Config(
    ARCH_BITS,
    TECH_TYPE,
    TECH,
    LINUX_MAC,
    LEON3_STACK,
    FPGA_BOARD,
    EMU_TECH,
    EMU_FREQ,
    True)
root.geometry("1300x800")
# w, h = root.winfo_screenwidth(), root.winfo_screenheight()
# root.geometry("%dx%d+0+0" % (w, h))
app = EspCreator(root, soc)


def on_closing():
    if messagebox.askokcancel("Quit", "Do you want to quit?"):
        soc.write_config(
            app.debug_link_config_frame.ip_addr_value.get(),
            app.debug_link_config_frame.mac_addr_value.get())
        root.destroy()


root.protocol("WM_DELETE_WINDOW", on_closing)
root.mainloop()
