#!/usr/bin/env python3

# Copyright (c) 2011-2026 Columbia University, System Level Design Group
# SPDX-License-Identifier: Apache-2.0

###############################################################################
#
# Check that the DMA control structure of the Vivado HLS and hls4ml sources
# matches the wrappers that socketgen generates for them. Vivado HLS packs the
# structure into the load_ctrl and store_ctrl ports, first field in the least
# significant bits. No CAD tools are required.
#
# Usage: python3 tools/socketgen/tests/test_hls_dma_ctrl.py
#
###############################################################################

import os
import re
import subprocess
import sys
import tempfile
import unittest

ESP_ROOT = os.path.realpath(
    os.path.join(os.path.dirname(__file__), "..", "..", ".."))
SOCKETGEN = os.path.join(ESP_ROOT, "tools", "socketgen", "socketgen.py")
TEMPLATES = os.path.join(ESP_ROOT, "tools", "socketgen", "templates")

# Directories holding inc/espacc.h and src/espacc.cc
SOURCE_DIRS = [
    "tools/accgen/templates/vivado_hls",
    "tools/accgen/templates/hls4ml",
    "accelerators/vivado_hls/adder_vivado/hw",
    "accelerators/vivado_hls/svd_vivado/hw",
]

ACC_XML = """<?xml version="1.0" encoding="UTF-8"?>
<sld>
  <accelerator name="{name}" desc="Test" data_size="4" device_id="075"
               hls_tool="{tool}">
    <param name="nbursts" desc="nbursts" />
  </accelerator>
</sld>
"""


def read(path):
    with open(path) as f:
        return f.read()


def read_source(source, *path):
    """Read a C++ source without its comments"""
    code = read(os.path.join(ESP_ROOT, source, *path))
    return re.sub(r"//[^\n]*|/\*.*?\*/", "", code, flags=re.DOTALL)


def generate_wrappers(hls_tool, dma_width):
    """Run socketgen on one accelerator, return the two generated VHDL files"""
    name = "test_" + hls_tool
    with tempfile.TemporaryDirectory() as tmp:
        acc_dir = os.path.join(tmp, "tech", "acc", name)
        os.makedirs(
            os.path.join(acc_dir, "{}_dma{}_w16".format(name, dma_width)))
        for d in ("tech/sccs", "third-party", "out"):
            os.makedirs(os.path.join(tmp, d))
        with open(os.path.join(acc_dir, name + ".xml"), "w") as f:
            f.write(ACC_XML.format(name=name, tool=hls_tool))

        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        subprocess.check_output(
            [sys.executable, SOCKETGEN, "64", "ariane", "128", str(dma_width),
             os.path.join(tmp, "tech"), os.path.join(tmp, "third-party"),
             TEMPLATES, os.path.join(tmp, "out")],
            env=env)

        return (read(os.path.join(tmp, "out", "allacc.vhd")),
                read(os.path.join(tmp, "out", "accelerators.vhd")))


def dma_info_fields(header):
    """Return the (name, width) of each dma_info_t member, in order"""
    body = re.search(r"typedef struct dma_info \{(.*?)\} dma_info_t;",
                     header, re.DOTALL).group(1)
    fields = re.findall(r"ap_uint<(\d+)>\s+(\w+);", body)
    if len(fields) != body.count(";"):
        raise ValueError("unsupported member type in dma_info_t:" + body)
    return [(name, int(width)) for width, name in fields]


class HlsDmaCtrlTest(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.wrappers = {}
        for hls_tool in ("vivado_hls", "hls4ml"):
            for dma_width in (32, 64):
                cls.wrappers[hls_tool, dma_width] = generate_wrappers(
                    hls_tool, dma_width)

    def fields(self, source):
        return dma_info_fields(read_source(source, "inc", "espacc.h"))

    def wrappers_for(self, source):
        hls_tool = "hls4ml" if source.endswith("hls4ml") else "vivado_hls"
        for dma_width in (32, 64):
            yield dma_width, self.wrappers[hls_tool, dma_width]

    def test_port_width(self):
        for source in SOURCE_DIRS:
            struct_width = sum(width for _, width in self.fields(source))
            for dma_width, (allacc, _) in self.wrappers_for(source):
                with self.subTest(source=source, dma_width=dma_width):
                    ports = re.findall(
                        r"\b(load_ctrl|store_ctrl)\s*:\s*out\s+"
                        r"std_logic_vector \((\d+) downto 0\)", allacc)
                    self.assertEqual(
                        {(port, int(msb) + 1) for port, msb in ports},
                        {("load_ctrl", struct_width),
                         ("store_ctrl", struct_width)})

    def test_field_position(self):
        for source in SOURCE_DIRS:
            position = {}
            offset = 0
            for name, width in self.fields(source):
                position[name] = (offset, width)
                offset += width

            for dma_width, (_, accelerators) in self.wrappers_for(source):
                slices = re.findall(
                    r"dma_(read|write)_ctrl_data_(\w+)\s*<=\s*"
                    r"dma_\1_ctrl_data\((\d+) downto\s+(\d+)\);", accelerators)
                self.assertTrue(slices)
                for channel, name, msb, lsb in slices:
                    with self.subTest(source=source, dma_width=dma_width,
                                      channel=channel, field=name):
                        self.assertIn(name, position)
                        start, width = position[name]
                        self.assertEqual(int(lsb), start)
                        self.assertLess(int(msb), start + width)

    def test_every_field_is_assigned(self):
        # An unassigned field leaves its bits of the port undriven
        for source in SOURCE_DIRS:
            code = read_source(source, "src", "espacc.cc")
            expected = {name for name, _ in self.fields(source)}
            for ctrl in ("load_ctrl", "store_ctrl"):
                with self.subTest(source=source, ctrl=ctrl):
                    assigned = set(re.findall(
                        r"\b" + ctrl + r"\.(\w+)\s*=(?!=)", code))
                    self.assertEqual(assigned, expected)


if __name__ == "__main__":
    unittest.main()
