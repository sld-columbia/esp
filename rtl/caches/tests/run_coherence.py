"""Exercise two FPGA L2 controllers and the LLC with a generated cache_cfg.svh."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("config", type=Path)
parser.add_argument("width", type=int, choices=(32, 48))
parser.add_argument("output", type=Path)
parser.add_argument("--vivado", type=Path, required=True)
parser.add_argument("--packet-wrapper", type=Path, metavar="SOCKET_DIR",
                    help="exercise the VHDL LLC packet wrapper using generated socket files")
parser.add_argument("--ahb", action="store_true", help="exercise the AHB packet wrapper instead of AXI")
parser.add_argument("--amba", type=Path, help="optional integrated amba.vhd for a task-branch replay")
parser.add_argument("--trace", action="store_true")
parser.add_argument("--forward-stall", action="store_true",
                    help="stall an ownership forward ahead of a real PUTACK and backpressure its replacement")
parser.add_argument("--owner-order", choices=("clean-gets","clean-getm","dirty-gets","dirty-getm"),
                    help="delay a home ownership forward across private eviction and a partial DMA write")
parser.add_argument("--shared-fence", action="store_true",
                    help="hold two clean sharers and require visibility before DMA fence completion")
parser.add_argument("--directory-evict", action="store_true",
                    help="use four LLC ways and retain an ordinary victim until both sharers retire")
parser.add_argument("--subline-bits", type=int, choices=(256, 512),
                    help="exercise every 128-bit private invalidation in a wider native cache line")
args = parser.parse_args()
if (args.ahb or args.amba) and not args.packet_wrapper:
    parser.error("--ahb and --amba require --packet-wrapper")
if sum(map(bool, (args.shared_fence, args.directory_evict, args.subline_bits, args.packet_wrapper, args.owner_order, args.forward_stall))) > 1:
    parser.error("choose one cache-core scenario or packet-wrapper mode")
here = Path(__file__).resolve().parent
root = here.parents[2]
cache = root / "rtl/caches/esp-caches"
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)
vivado = args.vivado.resolve()


def run(tool, flags, phase=None):
    log = work / f"{phase or tool}.console.log"
    with log.open("w") as output:
        result = subprocess.run([vivado / "bin" / tool, *flags], cwd=work, stdout=output,
                                stderr=subprocess.STDOUT, timeout=600)
    text = log.read_text()
    if result.returncode or re.search(r"^(Fatal|Failure|Error|FATAL|ERROR):", text, re.M):
        raise SystemExit(f"{tool} failed. See {log}")
    return text


cfg = args.config.resolve()
if cfg.name != "cache_cfg.svh" or not cfg.is_file():
    parser.error("supply the generator's cache_cfg.svh")
if args.directory_evict:
    text, count = re.subn(r"(?m)^(`define\s+LLC_WAYS\s+)\d+", r"\g<1>4", cfg.read_text())
    if count != 1:
        parser.error("directory eviction needs a generated LLC_WAYS definition")
    cfg = work / "cache_cfg.svh"
    cfg.write_text(text)
if args.subline_bits:
    # A generated RV64 word is 64 bits. WORD_BITS indexes words in a line.
    words_bits = (args.subline_bits // 64).bit_length() - 1
    text, count = re.subn(r"(?m)^(`define\s+WORD_BITS\s+)\d+",
                          lambda match: match[1] + str(words_bits), cfg.read_text())
    if count != 1:
        parser.error("subline test needs generated RV64 WORD_BITS")
    cfg = work / "cache_cfg.svh"
    cfg.write_text(text)
src = [vivado / "data/verilog/src/glbl.v"]
mem = root / "rtl/techmap/unisim/mem"
src += [mem / f"BRAM_{kind}.v" for kind in ("2048x8", "16384x1", "8192x2", "4096x4", "1024x16")]
src += [cache / "common/rtl/interface_controller.sv"]
for unit in ("l2", "llc"):
    directory = cache / unit / "rtl"
    interfaces = directory / f"{unit}_interface_defs.sv"
    src += [interfaces] + sorted(p for p in directory.glob("*.sv")
                                 if p != interfaces and "_asic" not in p.name)
if args.packet_wrapper:
    sockets = args.packet_wrapper.resolve()
    vhdl = [cfg.parent / "esp_global.vhd"]
    for rel in """rtl/misc/stdlib/version.vhd rtl/misc/stdlib/stdlib.vhd
        rtl/misc/stdlib/config_types.vhd rtl/misc/stdlib/config.vhd rtl/techmap/maps/gencomp.vhd
        @sld_devices rtl/sockets/bus/amba.vhd rtl/sockets/bus/devices.vhd @genacc @allcaches
        rtl/cores/leon3/coretypes.vhd rtl/sockets/proxy/esp_acc_regmap.vhd
        rtl/sockets/monitor/monitor_pkg.vhd rtl/sockets/csr/esp_noc_csr_pkg.vhd rtl/noc/nocpackage.vhd
        rtl/misc/misc.vhd rtl/caches/cachepackage.vhd rtl/caches/gencaches.vhd @caches
        rtl/caches/llc_wrapper.vhd rtl/caches/llc_wrapper_axi.vhd rtl/caches/tests/llc_dma_packet_tb.vhd""".split():
        if rel == "rtl/sockets/bus/amba.vhd" and args.amba:
            vhdl.append(args.amba.resolve())
        else:
            vhdl.append(sockets / (rel[1:] + ".vhd") if rel.startswith("@") else root / rel)
    run("xvhdl", vhdl[:-1])
    run("xvhdl", ["--2008", vhdl[-1]], "xvhdl-bench")
    top = "llc_dma_packet_tb"
    pattern = rf"PASS LLC packet wrapper PA{args.width} "
else:
    src.append(here / "coherent_cache_tb.sv")
    top = "coherent_cache_tb"
    pattern = rf"^PASS coherent RTL PA{args.width} "
run("xvlog", ["-sv", "-d", "FPGA_CACHE_MEM", "-d", "STATS_ENABLE", "-i", str(cfg.parent),
              "-i", str(cache / "common/defs"), *src])
run("xelab", ["-L", "unisims_ver", "-mt", "off", "-timescale", "1ns/1ps", "-generic_top",
              f"WIDTH={args.width}", *(["-generic_top", "AHB=1"] if args.ahb else []),
              "work." + top, "work.glbl", "-s", "coherence"])
log = run("xsim", ["coherence", "-runall", *(["-testplusarg", "trace"] if args.trace else []),
                   *(["-testplusarg", "shared-fence"] if args.shared_fence else []),
                   *(["-testplusarg", "directory-evict"] if args.directory_evict else []),
                   *(["-testplusarg", "sublines"] if args.subline_bits else []),
                   *(["-testplusarg", "owner-order"] if args.owner_order else []),
                   *(["-testplusarg", "forward-stall"] if args.forward_stall else []),
                   *(["-testplusarg", "clean-owner"] if args.owner_order and args.owner_order.startswith("clean") else []),
                   *(["-testplusarg", "getm"] if args.owner_order and args.owner_order.endswith("getm") else [])])
marker = re.search(pattern + r".+$", log, re.M)
if not marker:
    raise SystemExit(f"missing terminal cache scoreboard marker in {work}")
print(marker[0])
