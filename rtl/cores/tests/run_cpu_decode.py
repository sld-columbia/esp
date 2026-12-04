#!/usr/bin/env python3
"""Exercise the real RV64 wrapper, interconnect, PMA and DDR atomic adapter.

Use generated CPU requests in place of the pipeline, so every test can inject
a 64-bit physical address directly. Each invocation builds one FPGA profile.
"""

import argparse
from pathlib import Path
import re
import subprocess
import tempfile


def execute(command, job, step):
    log = job / (step + ".log")
    with log.open("w") as stream:
        result = subprocess.run(command, cwd=job, stdout=stream,
                                stderr=subprocess.STDOUT, timeout=300)
    if result.returncode:
        raise SystemExit(f"{step} failed. See {log}")
    return log


def fabric_sources(root, cpu, vendor):
    cpu_dir = root / "rtl/cores" / cpu
    lists = root / "utils/flist"
    cpu_prefix = "cores/" + cpu + "/"
    packages = []
    for entry in (lists / "cores_vlog.flist").read_text().splitlines():
        if not entry.startswith(cpu_prefix) or entry.endswith(("_wrap.sv", "std_cache_pkg.sv", "wt_cache_pkg.sv")):
            continue
        name = entry[len(cpu_prefix):].replace("${TARGET_CFG}", "cv64a6_imafdc_sv39")
        if name.startswith(cpu + "/"):
            packages.append(vendor / name.partition("/")[2])
        else:
            packages.append(cpu_dir / name)
    if cpu == "ariane":
        core = vendor / "src/ariane.sv"
        output_port = "axi_req_o"
        includes = ["include", "src/common_cells/include"]
        prefixes = ("include/axi_intf.sv", "src/util/axi_master_connect.sv", "src/axi/", "src/axi_node/",
                    "src/axi_riscv_atomics/", "src/common_cells/", "src/tech_cells_generic/", "fpga/src/axi")
    else:
        core = vendor / "corev_apu/src/ariane.sv"
        output_port = "noc_req_o"
        includes = ["core/include", "vendor/pulp-platform/common_cells/include",
                    "vendor/pulp-platform/common_cells/src", "vendor/pulp-platform/axi/include", "common/local/util"]
        prefixes = ("vendor/pulp-platform/", "corev_apu/fpga/src/axi")
    entries = (lists / (cpu + "_vlog.flist")).read_text().splitlines()
    fabric = [vendor / entry for entry in entries if entry.startswith(prefixes)]
    if cpu == "ariane":
        fabric.append(vendor / "src/common_cells/src/unread.sv")

    return packages, fabric, includes, core, output_port


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("cpu", choices=("ariane", "cva6"))
    parser.add_argument("width", type=int, choices=(32, 48))
    parser.add_argument("--high-cached", action="store_true", help="enable VCU118 high-window PMA for cache-enabled tiles")
    parser.add_argument("--vendor", type=Path, help="initialized pinned CPU submodule (defaults to this checkout)")
    parser.add_argument("--vivado", type=Path, help="Vivado installation for the Ariane XSim backend")
    parser.add_argument("--output", type=Path, help="new private build directory")
    args = parser.parse_args()
    if args.high_cached and args.width != 48:
        parser.error("--high-cached is only applicable to PA48")
    if args.cpu == "ariane" and not args.vivado:
        parser.error("the Ariane regression needs --vivado")
    tests = Path(__file__).resolve().parent
    root = tests.parents[2]
    cpu_dir = root / "rtl/cores" / args.cpu
    vendor = args.vendor.resolve() if args.vendor else cpu_dir / args.cpu
    if args.output:
        job = args.output.resolve()
        job.mkdir(parents=True, exist_ok=False)
    else:
        job = Path(tempfile.mkdtemp(prefix="esp-cpu-decode-"))
    print(f"Results: {job}", flush=True)

    packages, fabric, includes, core, output_port = fabric_sources(root, args.cpu, vendor)

    # Keep the pinned core's parameter and port types. Only its implementation
    # is replaced with a driver of the native physical request structure.
    source = core.read_text()
    header = re.search(r"^module ariane\b[\s\S]*?^\s*\);\s*$", source, flags=re.MULTILINE)
    if not header:
        raise SystemExit(f"Cannot find the top-level processor port declaration in {core}")
    interface = job / "processor_interface.sv"
    use_xsim = args.cpu == "ariane"
    test_scope = "cpu_decode_xsim.test_driver" if use_xsim else "cpu_decode_test"
    interface.write_text(source[:header.end()] + f"\n  assign {output_port} = {test_scope}.driver.req;\nendmodule\n")
    cached = str(int(args.high_cached))
    sources = [*packages, *fabric, interface, cpu_dir / (args.cpu + "_wrap.sv"),
               tests / "cpu_decode_tb.sv", tests / "cpu_decode_test.sv"]
    if use_xsim:
        bin_dir = args.vivado.resolve() / "bin"
        flags = ["-sv", "-d", "WT_DCACHE=1", "-d", "VERILATOR", "-d", "XSIM", "-d", "ESP_XSIM_TB"]
        for entry in includes:
            flags += ["-i", vendor / entry]
        execute([bin_dir / "xvlog", *flags, *sources], job, "compile")
        execute([bin_dir / "xelab", "-mt", "off", "-timescale", "1ns/1ps",
                 "-generic_top", f"Width={args.width}", "-generic_top", f"HighCached={cached}",
                 "work.cpu_decode_xsim", "-s", "cpu"], job, "elab")
        log = execute([bin_dir / "xsim", "cpu", "-runall"], job, "sim")
    else:
        obj = job / "obj"
        flags = ["-Wno-fatal", "-DSYNTHESIS", "-DWT_DCACHE=1", "-DESP_CVA6",
                 f"-GWidth={args.width}", f"-GHighCached={cached}"]
        flags.extend("-I" + str(vendor / entry) for entry in includes)
        execute(["verilator", "--cc", "--exe", "--top-module", "cpu_decode_test", "--Mdir", obj,
                 *flags, *sources, tests / "cpu_decode.cpp"], job, "verilate")
        execute(["make", "-s", "-j1", "-C", obj, "-f", "Vcpu_decode_test.mk", "OPT_FAST=-O0", "OPT_SLOW=-O0"], job, "build")
        log = execute([obj / "Vcpu_decode_test"], job, "sim")
    output = log.read_text()
    if not "PASS CPU" in output or re.search(r"\b(?:ERROR|Error|Fatal):", output):
        raise SystemExit(f"CPU regression failed. See {log}")
    print(next(line for line in output.splitlines() if "PASS CPU" in line), flush=True)


if __name__ == "__main__":
    main()
