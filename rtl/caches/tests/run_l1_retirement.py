"""Run the real CPU write-through caches, ACE shim and FPGA RAMs with Questa."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("cpu", choices=("ariane", "cva6"))
parser.add_argument("esp_global", type=Path, help="generated esp_global_sv.sv")
parser.add_argument("output", type=Path, help="new private simulation directory")
args = parser.parse_args()
here = Path(__file__).resolve().parent
root = here.parents[2]
cpu = args.cpu
core = root / "rtl/cores" / cpu / cpu
generated = args.esp_global.resolve()
work = args.output.resolve()
if generated.name != "esp_global_sv.sv" or not generated.is_file():
    parser.error("supply the generated SystemVerilog global package")
work.mkdir(parents=True, exist_ok=False)


def run(tool, arguments, name):
    path = work / (name + ".log")
    with path.open("w") as log:
        result = subprocess.run([tool, *map(str, arguments)], cwd=work, stdout=log,
                                stderr=subprocess.STDOUT, timeout=180)
    content = path.read_text()
    if result.returncode or re.search(r"^(?:# )?(?:\*\* )?(?:Error|Fatal|Failure|ERROR|FATAL):", content, re.M):
        raise SystemExit(f"{tool} failed. See {path}")
    return content


def filelist(name):
    return [line.strip() for line in (root / "utils/flist" / name).read_text().splitlines()
            if line.strip() and not line.startswith("#")]


run("vlib", ["work"], "library")
flags = ["-sv", "+define+WT_DCACHE", "+define+XILINX_FPGA"]
sources = [generated]
for source in filelist("cores_vlog.flist"):
    if source.startswith(f"cores/{cpu}/") and not source.endswith("_wrap.sv"):
        sources.append(root / "rtl" / source.replace("${TARGET_CFG}", "cv64a6_imafdc_sv39"))

if cpu == "ariane":
    include = ["include", "src/common_cells/include", "src/axi/include"]
    support = {"axi_shim.sv", "fifo_v3.sv", "exp_backoff.sv", "lzc.sv", "lfsr_8bit.sv",
               "rr_arb_tree.sv", "SyncSpRamBeNx64.sv"}
    for name in ("ariane_vlog.flist", "ariane_fpga_vlog.flist"):
        for path in filelist(name):
            if (path.startswith("src/cache_subsystem/wt_") or path == "src/util/sram.sv"
                    or Path(path).name in support):
                sources.append(core / path)
else:
    flags += ["+define+ESP_CVA6", "+define+XLEN_64", "+define+TEST_CVA6"]
    include = ["core/include", "common/local/util", "vendor/pulp-platform/common_cells/include",
               "vendor/pulp-platform/axi/include", "vendor/pulp-platform/fpga-support/rtl"]
    prefixes = ("core/cache_subsystem/wt_", "core/cache_subsystem/cva6_icache.sv", "core/axi_shim",
                "core/cva6_fifo", "vendor/pulp-platform/common_cells/", "vendor/pulp-platform/fpga-support/")
    support = {"sram.sv", "sram_cache.sv", "tc_sram_fpga_wrapper.sv"}
    for name in ("cva6_vlog.flist", "cva6_fpga_vlog.flist"):
        sources += [core / path for path in filelist(name)
                    if path.startswith(prefixes) or Path(path).name in support]
    # The CVA6 top declares these local port types. Use exactly those definitions.
    header = (core / "core/cva6.sv").read_text()
    types = []
    for name in ("exception_t", "icache_areq_t", "icache_arsp_t", "icache_dreq_t", "icache_drsp_t",
                 "icache_req_t", "icache_rtrn_t", "dcache_req_i_t", "dcache_req_o_t"):
        field = re.search(r"(?:localparam|parameter) type " + name + r"\s*=\s*(struct packed \{.*?\n    \}),", header, re.S)
        if not field:
            raise ValueError(f"cannot find {name} in CVA6 port definitions")
        types.append(f"typedef {field[1]} {name};")
    (work / "core_types.svh").write_text("\n".join(types) + "\n")

flags += ["+incdir+" + str(core / path) for path in include]
flags += ["+incdir+" + str(work)]
run("vlog", [*flags, *dict.fromkeys(sources), here / "l1_retirement_tb.sv"], "compile")
result = run("vsim", ["-c", "-t", "1ps", "work.subsystem_tb", "-do", "run -all; quit -f"], "simulation")
marker = re.search(r"^# PASS PA(?:32|48) native WT .+$", result, re.M)
if not marker:
    raise SystemExit(f"missing successful completion in {work / 'simulation.log'}")
print(marker[0][2:])
