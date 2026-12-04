#!/usr/bin/env python3
"""Exercise the FPGA cache tag RAMs with Icarus or the Xilinx UNISIM models."""

import argparse
from pathlib import Path
import subprocess
import tempfile


def run(job, program, *args):
    log = job / (Path(program).name + ".log.txt")
    with log.open("w") as output:
        result = subprocess.run([program, *args], cwd=job, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f"{program} failed in {job}. See {log}")
    return log


def simulate(job, root, vivado, width, l2_sets, llc_sets, l2_ways, llc_ways):
    config = dict(ADDR_BITS=width, BYTE_BITS=3, WORD_BITS=1,
                  L2_SETS=l2_sets, L2_WAYS=l2_ways, LLC_SETS=llc_sets, LLC_WAYS=llc_ways)
    (job / "cache_cfg.svh").write_text("".join(f"`define {k} {v}\n" for k, v in config.items()))
    cache = root / "rtl/caches/esp-caches"
    include = cache / "common/defs"
    sources = [cache / "l2/rtl/l2_localmem.sv", cache / "llc/rtl/llc_localmem.sv",
               Path(__file__).with_name("cache_tag_ram_tb.sv").resolve()]
    if vivado:
        # Use the project's actual Xilinx wrappers and Vivado's precompiled primitive models.
        xilinx = root / "rtl/techmap/unisim/mem"
        memory = [xilinx / f"BRAM_{kind}.v" for kind in ("2048x8","16384x1","8192x2","4096x4","1024x16")]
        run(job, vivado / "bin/xvlog", "-sv", "-i", ".", "-i", include,
            vivado / "data/verilog/src/glbl.v", *memory, *sources)
        run(job, vivado / "bin/xelab", "-L", "unisims_ver", "-mt", "off",
            "work.cache_tag_ram_tb", "work.glbl", "-s", "tags")
        log = run(job, vivado / "bin/xsim", "tags", "-runall")
    else:
        run(job, "iverilog", "-g2012", "-I", ".", "-I", include, "-s", "cache_tag_ram_tb",
            "-o", "tags.vvp", root / "tech/stratix10/mem/esp_cache_bram.sv", *sources)
        log = run(job, "vvp", "tags.vvp")
    marker = f"PASS cache tag RAM PA{width} L2 {l2_sets} sets x {l2_ways} ways, LLC {llc_sets} sets x {llc_ways} ways"
    for line in log.read_text().splitlines():
        if line.startswith(marker):
            print(line, flush=True)
            return
    raise SystemExit(f"Test did not reach expected completion. See {log}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--vivado", type=Path, help="Vivado installation to use instead of Icarus")
    parser.add_argument("--output", type=Path, help="new output directory (default: a fresh temporary directory)")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[3]
    if args.output:
        out = args.output.resolve()
        out.mkdir(parents=True, exist_ok=False)
    else:
        out = Path(tempfile.mkdtemp(prefix="esp-cache-tags-"))
    print(f"Simulation results: {out}", flush=True)
    for width in (32, 48):
        # VCU118 geometry and a multi-bank geometry with an exact whole-byte tag.
        for geometry in ((512, 1024, 4, 16), (4096, 4096, 4, 4)):
            job = out / f"pa{width}-l2sets{geometry[0]}"
            job.mkdir()
            simulate(job, root, args.vivado.resolve() if args.vivado else None, width, *geometry)
