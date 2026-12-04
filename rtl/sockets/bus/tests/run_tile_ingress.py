#!/usr/bin/env python3
"""Replay the supported VCU118 memory-tile ingress ports with real RTL and XSim."""

import argparse
import os
from pathlib import Path
import re
import subprocess
import tempfile
import sys

tests = Path(__file__).resolve().parent
root = tests.parents[3]
sys.dont_write_bytecode = True
sys.path.insert(0, str(root / "rtl/cores/tests"))
from run_cpu_decode import fabric_sources


def execute(command, job, step, env=None):
    log = job / (step + ".log")
    with log.open("w") as stream:
        result = subprocess.run(command, cwd=job, stdout=stream, stderr=subprocess.STDOUT,
                                timeout=120, env=env)
    output = log.read_text()
    if result.returncode or re.search(r"^(?:ERROR|Error|Fatal|FATAL|Failure):", output, re.MULTILINE):
        raise SystemExit(f"{step} failed. See {log}")
    return output


def package_sources(pkg, socket):
    rtl = root / "rtl"
    sources = [pkg / "esp_global.vhd", socket / "sld_devices.vhd", socket / "genacc.vhd", socket / "allcaches.vhd"]
    for entry in (root / "utils/flist/vhdl_pkgs.flist").read_text().splitlines():
        if entry == "techmap/maps/allclkgen.vhd":
            sources.append(pkg.parent / "grlib/grlib_config.vhd")
        if entry:
            sources.append(rtl / entry)
    sources += [socket / "sldacc.vhd", pkg / "socmap.vhd"]
    return sources


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("packages", type=Path, help="generated socgen/esp directory")
    parser.add_argument("socket_packages", type=Path, help="generated socketgen VHDL directory")
    parser.add_argument("--vivado", type=Path, required=True)
    parser.add_argument("--vendor", type=Path, help="pinned Ariane vendor checkout")
    parser.add_argument("--high-home", choices=(0, 1), type=int, default=0)
    parser.add_argument("--output", type=Path, help="new private output directory")
    args = parser.parse_args()
    pkg = args.packages.resolve()
    socket = args.socket_packages.resolve()
    tools = args.vivado.resolve() / "bin"
    vendor = args.vendor.resolve() if args.vendor else root / "rtl/cores/ariane/ariane"
    if args.output:
        job = args.output.resolve()
        job.mkdir(parents=True, exist_ok=False)
    else:
        job = Path(tempfile.mkdtemp(prefix="esp-tile-ingress-"))
    print(f"Results: {job}", flush=True)
    rtl = root / "rtl"
    globals_vhd = (pkg / "esp_global.vhd").read_text()
    def constant(name):
        match = re.search(rf"constant\s+{name}\s*:\s*integer\s*:=\s*(\d+)", globals_vhd, re.IGNORECASE)
        if not match:
            raise SystemExit(f"Missing {name} in generated package")
        return int(match.group(1))
    width = constant("GLOB_PHYS_ADDR_BITS")
    cached = constant("CFG_LLC_ENABLE")
    if re.search(r"GLOB_CPU_ARCH\s*:\s*cpu_arch_type\s*:=\s*cva6", globals_vhd, re.IGNORECASE):
        raise SystemExit("This XSim memory-tile replay uses the Ariane memory crossbar")
    sources = package_sources(pkg, socket) + [rtl / "tiles/tile_mem.vhd"]
    execute([tools / "xvhdl", "--relax", *sources], job, "tile-compile")
    packages, fabric, includes, _, _ = fabric_sources(root, "ariane", vendor)
    flags = ["-sv", "-d", "WT_DCACHE=1", "-d", "VERILATOR", "-d", "XSIM"]
    for entry in includes:
        flags.extend(["-i", vendor / entry])
    execute([tools / "xvlog", *flags, *packages, *fabric, rtl / "sockets/bus/crossbar_wrap.sv"], job, "fabric")
    # The proxy inputs are the stimulus boundary. Other unused tile components
    # can remain unbound; the memory crossbar must bind to its production RTL.
    output = execute([tools / "xelab", "--relax", "-mt", "off", "--debug", "all", "-timescale",
                      "1ns/1ps", "work.tile_mem", "-s", "tile"], job, "elab")
    if "Compiling module work.crossbar_wrap" not in output:
        raise SystemExit("Production memory crossbar did not bind")
    for home in range(args.high_home + 1):
        env = dict(os.environ, ESP_TEST_HOME=str(home), ESP_TEST_WIDTH=str(width),
                   ESP_TEST_HIGH_HOME=str(args.high_home), ESP_TEST_MASTERS="0 1 2" if cached else "0 1")
        output = execute([tools / "xsim", "tile", "-tclbatch", tests / "tile_ingress.tcl"],
                         job, f"tile-home-{home}", env)
        passed = re.search(r"^PASS production tile_mem.*", output, re.MULTILINE)
        if not passed:
            raise SystemExit(f"AXI test failed on tile {home}. See {job}")
        print(passed.group(), flush=True)


if __name__ == "__main__":
    main()
