"""Run the FPGA socket, two native private caches and native LLC over bounded packet links."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("socgen", type=Path)
parser.add_argument("socketgen", type=Path)
parser.add_argument("output", type=Path)
parser.add_argument("--vivado", type=Path, default=Path("/opt/xilinx/Vivado/2023.2"))
parser.add_argument("--questa", action="store_true", help="use licensed vcom/vlog/vsim from PATH and the Vivado primitive sources")
parser.add_argument("--spandex-fence", action="store_true",
                    help="test the PA32 accelerator wrapper with a controlled generated Spandex fence sink")
parser.add_argument("--spandex-packets", action="store_true", help="qualify PA32 Spandex LLC DMA pins on both bus wrappers")
args = parser.parse_args()
if args.spandex_fence and args.spandex_packets:
    parser.error("choose a single Spandex scenario")
gen = args.socgen.resolve()
sockets = args.socketgen.resolve()
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)
here = Path(__file__).resolve().parent
root = here.parents[2]
rtl = root / "rtl"
cache = rtl / "caches/esp-caches"
vivado = args.vivado.resolve()


def run(tool, flags, phase):
    executable = tool if args.questa else vivado / "bin" / tool
    log = work / f"{phase}.log"
    with log.open("w") as stream:
        result = subprocess.run([executable, *flags], cwd=work,
                                stdout=stream, stderr=subprocess.STDOUT, timeout=600)
    text = log.read_text()
    if result.returncode or re.search(r"^(?:# )?(?:\*\* )?(?:Fatal|Failure|Error|FATAL|ERROR):", text, re.M):
        raise SystemExit(f"{tool} failed. See {log}")
    return text


packages = [gen / "esp/esp_global.vhd", *(sockets / (name + ".vhd")
            for name in ("sld_devices", "genacc", "allcaches"))]
for path in (root / "utils/flist/vhdl_pkgs.flist").read_text().splitlines():
    if path == "techmap/maps/allclkgen.vhd":
        packages.append(gen / "grlib/grlib_config.vhd")
    if path.strip():
        packages.append(rtl / path)
packages += [gen / "esp/socmap.vhd", sockets / "caches.vhd"]
sources = [rtl / name for name in
           ("techmap/inferred/memory_inferred.vhd", "techmap/maps/syncram.vhd", "sockets/proxy/esp_acc_tlb.vhd",
            "sockets/proxy/esp_acc_dma.vhd", "caches/fifo_custom.vhd", "caches/l2_wrapper.vhd",
            "caches/l2_acc_wrapper.vhd", "caches/llc_wrapper_axi.vhd")]
if args.spandex_fence:
    benches = [here / "spandex_fence_tb.vhd"]
elif args.spandex_packets:
    sources.append(rtl / "caches/llc_wrapper.vhd")
    benches = [here / "spandex_packet_tb.vhd", here / "llc_dma_packet_tb.vhd"]
else:
    benches = [here / "cache_link.vhd", here / "connected_socket_tb.vhd"]
if args.questa:
    run("vlib", ["work"], "library")
    run("vcom", ["-93", *packages, *sources], "vhdl")
    run("vcom", ["-2008", *benches], "bench")
else:
    run("xvhdl", [*packages, *sources], "vhdl")
    run("xvhdl", ["--2008", *benches], "bench")
if args.spandex_fence:
    top = "work.spandex_fence_tb"
    if args.questa:
        result = run("vsim", ["-c", "-t", "1ps", "-onfinish", "exit", top,
                              "-do", "run -all; quit -f"], "scoreboard")
    else:
        run("xelab", ["-mt", "off", top, "-s", "fence"], "elaboration")
        result = run("xsim", ["fence", "-runall"], "scoreboard")
    marker = re.search(r"PASS PA32 Spandex accelerator wrapper .+", result)
    if not marker:
        raise SystemExit(f"missing Spandex fence completion in {work / 'scoreboard.log'}")
    print(marker[0])
    raise SystemExit(0)

if args.spandex_packets:
    top = "work.llc_dma_packet_tb"
    for ahb in (0, 1):
        if args.questa:
            result = run("vsim", ["-c", "-t", "1ps", "-onfinish", "exit", "-gWIDTH=32",
                                  "-gSPANDEX_PACKET=true", f"-gAHB={ahb}", top, "-do", "run -all; quit -f"],
                         f"packet-{ahb}")
        else:
            run("xelab", ["-mt", "off", "-generic_top", "WIDTH=32", "-generic_top", "SPANDEX_PACKET=true",
                          "-generic_top", f"AHB={ahb}", top, "-s", f"packet{ahb}"], f"elaboration-{ahb}")
            result = run("xsim", [f"packet{ahb}", "-runall"], f"packet-{ahb}")
        marker = re.search(rf"PASS PA32 Spandex LLC packet AHB={ahb} .+", result)
        if not marker:
            raise SystemExit(f"missing Spandex packet completion in {work}")
        print(marker[0])
    raise SystemExit(0)

sv = [vivado / "data/verilog/src/glbl.v"]
for kind in ("2048x8", "16384x1", "8192x2", "4096x4", "1024x16"):
    sv.append(rtl / "techmap/unisim/mem" / f"BRAM_{kind}.v")
sv.append(cache / "common/rtl/interface_controller.sv")
for name in ("l2", "llc"):
    directory = cache / name / "rtl"
    interface = directory / f"{name}_interface_defs.sv"
    sv += [interface, *sorted(p for p in directory.glob("*.sv") if p != interface and "_asic" not in p.name)]
if args.questa:
    vendor = vivado / "data/verilog/src"
    primitives = [vendor / "unisims/RAMB18E1.v", *(vendor / "retarget" / f"RAMB16_S{n}_S{n}.v"
                  for n in (1, 2, 4, 9, 18))]
    run("vlog", ["-sv", "-mfcu", "+define+FPGA_CACHE_MEM", "+define+STATS_ENABLE", f"+incdir+{gen / 'esp'}",
                 f"+incdir+{cache / 'common/defs'}", *primitives, *sv], "sv")
    result = run("vsim", ["-c", "-t", "1ps", "-onfinish", "exit", "work.connected_socket_tb", "work.glbl",
                          "-do", "run -all; quit -f"], "scoreboard")
else:
    run("xvlog", ["-sv", "-d", "FPGA_CACHE_MEM", "-d", "STATS_ENABLE", "-i", gen / "esp",
                  "-i", cache / "common/defs", *sv], "sv")
    run("xelab", ["-L", "unisims_ver", "-mt", "off", "-timescale", "1ns/1ps",
                  "work.connected_socket_tb", "work.glbl", "-s", "joint"], "elaboration")
    result = run("xsim", ["joint", "-runall"], "scoreboard")
for mode in (1, 2, 3):
    marker = re.search(r"PASS connected DMA PA(32|48) mode " + str(mode) + r" .*", result)
    if not marker:
        raise SystemExit(f"missing mode {mode} completion in {work / 'scoreboard.log'}")
    print(marker[0])
