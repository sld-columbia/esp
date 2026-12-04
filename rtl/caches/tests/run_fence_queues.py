"""Check terminal marker arbitration in the FPGA's SLM and I/O tile FIFOs using Questa."""
import argparse
import os
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("socgen", type=Path)
parser.add_argument("socketgen", type=Path)
parser.add_argument("output", type=Path)
args = parser.parse_args()
here = Path(__file__).resolve().parent
root = here.parents[2]
gen = args.socgen.resolve()
sockets = args.socketgen.resolve()
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)


def run(tool, arguments, label, env=None):
    with (work / (label + ".log")).open("w") as stream:
        subprocess.run([tool, *map(str, arguments)], cwd=work, env=env,
                       stdout=stream, stderr=subprocess.STDOUT, timeout=150, check=True)
    return (work / (label + ".log")).read_text()


global_pkg = gen / "esp/esp_global.vhd"
src = [global_pkg, *(sockets / name for name in ("sld_devices.vhd", "genacc.vhd", "allcaches.vhd"))]
for line in (root / "utils/flist/vhdl_pkgs.flist").read_text().splitlines():
    if line == "techmap/maps/allclkgen.vhd":
        src.append(gen / "grlib/grlib_config.vhd")
    if line.strip():
        src.append(root / "rtl" / line)
entities = ("slm_tile_q", "misc_tile_q")
src += [root / "rtl/noc" / name for name in ("fifo.vhd", "fifo1.vhd", "fifo2.vhd", "fifo3.vhd")]
src += [root / "rtl/sockets/queues" / (name + ".vhd") for name in entities]
run("vlib", ["work"], "library")
run("vcom", ["-93", *src], "compile")
pkg = global_pkg.read_text()
env = os.environ.copy()
for key, constant in (("QUEUE_DATA_BITS", "DMA_NOC_WIDTH"), ("QUEUE_YX_BITS", "GLOB_YX_WIDTH")):
    env[key] = re.search(r"constant\s+" + constant + r"\s*:.*?:=\s*(\d+)", pkg, re.I)[1]
for entity in entities:
    env["QUEUE_ENTITY"] = entity
    marker = "PASS " + entity
    log = run("vsim", ["-c", "-voptargs=+acc", "work." + entity, "-do", here / "fence_queues.do"],
              entity, env)
    if marker not in log:
        raise SystemExit("Missing scoreboard completion in " + str(work / (entity + ".log")))
    print(next(line for line in log.splitlines() if marker in line))
