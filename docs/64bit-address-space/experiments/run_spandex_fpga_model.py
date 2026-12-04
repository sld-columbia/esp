"""Run the stock PA32 Spandex FPGA SystemC bench against the actual Cadence channel and memory models."""
import argparse
from pathlib import Path
import os
import re
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cache", choices=["l2_spandex", "llc_spandex"])
parser.add_argument("output", type=Path, help="new, private output directory")
parser.add_argument("--stratus", type=Path, default=os.environ.get("STRATUS_HOME"), required="STRATUS_HOME" not in os.environ)
parser.add_argument("--systemc", type=Path, required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parents[3]
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)
mod = root / "rtl/caches/spandex-caches" / args.cache
cad = args.stratus.resolve()
sc = args.systemc.resolve()


def run(argv, label, timeout):
    log = work / (label + ".log")
    with log.open("a") as stream:
        status = subprocess.run(list(map(str, argv)), cwd=work, stdout=stream, stderr=subprocess.STDOUT, timeout=timeout)
    if status.returncode:
        raise SystemExit(f"{label} failed. See {log}")


run([sys.executable, root/"tools/plmgen/plmgen.py", root/"rtl/techmap/virtexup/mem",
     mod/"memlist.txt", work/"rtl-memory"], "memory", 120)
run([cad/"bin/bdw_memgen", *sorted((work/"memlib").glob("*.bdm"))], "memory", 240)
# The Stratus behavioral wrapper selects the C++ implementation before RTL generation.
(work / (args.cache + "_wrap.h")).write_text(
    '#include "' + args.cache + '.hpp"\nusing ' + args.cache + '_wrapper = ' + args.cache + ';\n')
inc = root/"accelerators/stratus_hls/common/inc"
includes = [mod/"src", mod/"tb", mod.parent/"utils", root/"rtl/caches/esp-caches/systemc/common/caches", work,
            work/"memlib", work/"memlib/c_parts", inc, inc/"utils", cad/"share/stratus/include", sc/"include"]
defs = ["ADDR_BITS=32", "BYTE_BITS=3", "WORD_BITS=1", "L2_SETS=512", "L2_WAYS=4", "LLC_SETS=1024",
        "LLC_WAYS=8", "CLOCK_PERIOD=6.4", "ENDIAN_LITTLE_ENDIAN", "SC_INCLUDE_DYNAMIC_PROCESSES",
        "SC_DISABLE_API_VERSION_CHECK", "SC_FIXED_POINT"]
cxx = os.environ.get("CXX", "g++")
sources = [mod/"src"/(args.cache+".cpp"), *sorted((mod/"tb").glob("*.cpp"))]
geometry = "512sets_4ways" if args.cache == "l2_spandex" else "1024sets_8ways"
models = sorted((work/"memlib/c_parts").glob("*" + geometry + "*.cc"))
if not models:
    raise SystemExit("Missing FPGA memory models for " + geometry)
objects = []
for source in [*sources, *models]:
    obj = work / (source.stem + ".o")
    run([cxx, "-std=gnu++17", "-O0", "-w", *["-D"+x for x in defs], *["-I"+str(x) for x in includes],
         "-c", source, "-o", obj], "compile", 240)
    objects.append(obj)
lib = sc/"lib"
exe = work/"bench"
run([cxx, *objects, "-L"+str(lib), "-Wl,-rpath,"+str(lib), "-lsystemc", "-o", exe], "link", 120)
run([exe], "simulation", 120)
log = (work/"simulation.log").read_text()
marker = ("PASS FULL fence on buffered store" if args.cache == "l2_spandex" else
          "PASS queued CPU read after DMA owner recall")
if marker not in log or not re.search(r"\[SPANDEX\] Error count\s*:\s*0\b", log):
    raise SystemExit("Incomplete or failing scoreboard. See " + str(work/"simulation.log"))
print(args.cache, marker, "with zero errors")
