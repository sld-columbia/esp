#!/usr/bin/env python3
"""Replay the AHB decoder, CPU completion and GRETH address wiring with XSim."""

import argparse
import os
from pathlib import Path
import re
import sys
import tempfile

sys.dont_write_bytecode = True
from run_tile_ingress import execute, package_sources


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packages", type=Path, help="generated socgen/esp directory")
    parser.add_argument("socket_packages", type=Path, help="generated socketgen directory")
    parser.add_argument("--vivado", type=Path, required=True)
    parser.add_argument("--output", type=Path, help="new directory for test results")
    args = parser.parse_args()
    tests = Path(__file__).resolve().parent
    rtl = tests.parents[2]
    pkg = args.packages.resolve()
    tools = args.vivado.resolve() / "bin"

    if args.output:
        job = args.output.resolve()
        job.mkdir(parents=True, exist_ok=False)
    else:
        job = Path(tempfile.mkdtemp(prefix="esp-legacy-ahb-"))
    print(f"Results: {job}", flush=True)
    globals_vhd = (pkg / "esp_global.vhd").read_text()
    width = re.search(r"constant\s+GLOB_PHYS_ADDR_BITS\s*:\s*integer\s*:=\s*(\d+)",
                      globals_vhd, re.IGNORECASE)
    if not width:
        raise SystemExit("Expected GLOB_PHYS_ADDR_BITS in generated ESP globals")
    env = dict(os.environ, ESP_TEST_WIDTH=width.group(1))

    sources = package_sources(pkg, args.socket_packages.resolve())
    sources += [rtl / "sockets/bus/ahbctrl.vhd", rtl / "tiles/tile_cpu.vhd",
                rtl / "tiles/tile_io.vhd"]
    sources += [rtl / "peripherals/ethernet" / (module + ".vhd") for module in
                ("eth_ahb_mst", "eth_edcl_ahb_mst", "grethc", "greth")]
    execute([tools / "xvhdl", "--relax", *sources, tests / "legacy_ahb_tb.vhd"], job, "compile")
    for mode in range(4):
        name = f"ahb{mode}"
        execute([tools / "xelab", "--relax", "-mt", "off", "-generic_top", f"mode={mode}",
                 "work.legacy_ahb_tb", "-s", name], job, name + "-elab")
        result = execute([tools / "xsim", name, "-runall"], job, name + "-sim")
        if not re.search(rf"^Note: PASS AHB legacy/DDR decode PA{width.group(1)} mode {mode}$",
                         result, re.MULTILINE):
            raise SystemExit(f"Missing AHB completion marker for mode {mode}. See {job}")
        print(f"PASS legacy_ahb_tb PA{width.group(1)} mode {mode}", flush=True)

    for unit, tcl, options, marker in (
        ("tile_cpu", "completion.tcl", [], "PASS full-address CPU completion"),
        ("greth", "greth_address.tcl", ["-generic_top", "edcl=1", "-generic_top",
                                         "edclsepahbg=1"], "PASS MAC and EDCL"),
    ):
        execute([tools / "xelab", "--relax", "-mt", "off", "--debug", "all",
                 *options, f"work.{unit}", "-s", unit], job, unit + "-elab")
        result = execute([tools / "xsim", unit, "-tclbatch", tests / tcl], job, unit + "-sim", env)
        if not re.search("^" + marker, result, re.MULTILINE):
            raise SystemExit(f"Missing {unit} completion marker. See {job}")
        print(f"{marker} PA{width.group(1)}", flush=True)


if __name__ == "__main__":
    main()
