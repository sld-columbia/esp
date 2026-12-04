"""Replay the RV64, DMA64 SG regression with a generated VCU118 map.

Pass esp_global.vhd, the directory of generated socket VHDL packages, and a new
private scratch directory. The PA48 fixture must map the bit-47 VCU118 window.
"""
import argparse
import re
from pathlib import Path
import subprocess

root = Path(__file__).resolve().parents[3]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("globals", type=Path)
parser.add_argument("socket_packages", type=Path)
parser.add_argument("output", type=Path)
parser.add_argument("--vivado-bin", type=Path, default=Path("/opt/xilinx/Vivado/2023.2/bin"))
parser.add_argument("--coherence", type=int, choices=range(4), default=0,
                    help="ESP DMA mode (0 none, 1 LLC, 2 recall, 3 fully coherent)")
parser.add_argument("--adjacent-regions", action="store_true",
                    help="move 4 KiB from each of two PA48 windows to either side of 4 GiB")
parser.add_argument("--memory-proxy", action="store_true",
                    help="connect the memory-tile proxy and DDR adapter to sparse AXI backing")
parser.add_argument("--enable-fence", action="store_true", help="enable the marker protocol on a homogeneous control fixture")
parser.add_argument("--check-write-drain", choices=("done", "error", "bresp", "clear", "clear-bresp"),
                    help="require the terminal status and IRQ to wait for the final AXI W and B",
                    )
parser.add_argument("--controller", type=Path, default=root / "rtl/sockets/bus/axi_ddr_address.vhd",
                    help="controller address package for --memory-proxy")
parser.add_argument("--ahb-fence", choices=("native", "ethernet"),
                    help="test the AHB DMA responder with held data/error and NoC backpressure")
args = parser.parse_args()
if args.check_write_drain:
    args.memory_proxy = True
if args.memory_proxy and (args.coherence or args.adjacent_regions):
    parser.error("the joint proxy test uses the cacheless, single-memory PA48 configuration")
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)
pkg = args.socket_packages.resolve()
global_pkg = args.globals.resolve()
if args.adjacent_regions:
    # Relocate the last page of each physical backing to adjacent system
    # addresses. Only the DMA socket consumes this directed two-home map.
    text = global_pkg.read_text()
    region_table = re.compile(r"(constant DRAM_REGIONS : dram_region_array)\(0 to 1\) := \(\s*(.*?)\);", re.S)
    table = region_table.search(text)
    if not table:
        parser.error("--adjacent-regions needs the generated two-memory PA48 board package")
    fields = re.findall(r'\d+ => \(x"([a-fA-F0-9]{12})", x"([a-fA-F0-9]{12})", x"([a-fA-F0-9]{12})", (\d+)\)', table[2] + ")")
    if len(fields) != 2 or [f[3] for f in fields] != ["0", "1"]:
        parser.error("unexpected two-memory PA48 region layout")
    regions = []
    crossing = []
    for system, end, local, home in fields:
        base, last, backing = (int(value, 16) for value in (system, end, local))
        if max(base, 0xfffff000) <= min(last, 0x100000fff) or last - base < 8191:
            parser.error("the directed 4 GiB test needs two free pages and two >=8 KiB windows")
        target = 0xfffff000 + int(home) * 4096
        regions.append((base, last - 4096, backing, home))
        crossing.append((target, target + 4095, backing + last - base - 4095, home))
    rows = [f'    {i} => (x"{base:012x}", x"{last:012x}", x"{local:012x}", {home})'
            for i, (base, last, local, home) in enumerate(regions + crossing)]
    global_pkg = work / "esp_global.vhd"
    global_pkg.write_text(text[:table.start()] + table[1] + "(0 to 3) := (\n" +
                          ",\n".join(rows) + ");" + text[table.end():])
sources = [
    global_pkg,
    root / "rtl/misc/stdlib/version.vhd", root / "rtl/misc/stdlib/stdlib.vhd",
    root / "rtl/misc/stdlib/config_types.vhd", root / "rtl/misc/stdlib/config.vhd",
    root / "rtl/techmap/maps/gencomp.vhd", pkg / "sld_devices.vhd",
    root / "rtl/sockets/bus/amba.vhd", root / "rtl/sockets/bus/devices.vhd",
    pkg / "genacc.vhd", pkg / "allcaches.vhd", root / "rtl/cores/leon3/coretypes.vhd",
    root / "rtl/sockets/proxy/esp_acc_regmap.vhd", root / "rtl/sockets/monitor/monitor_pkg.vhd",
    root / "rtl/sockets/csr/esp_noc_csr_pkg.vhd", root / "rtl/noc/nocpackage.vhd",
    root / "rtl/misc/misc.vhd", root / "rtl/caches/cachepackage.vhd", root / "rtl/sockets/proxy/tile.vhd",
    root / "rtl/techmap/maps/allmem.vhd", root / "rtl/techmap/inferred/memory_inferred.vhd",
    root / "rtl/techmap/maps/syncram.vhd", root / "rtl/sockets/proxy/esp_acc_tlb.vhd",
    root / "rtl/sockets/proxy/esp_acc_dma.vhd", Path(__file__).with_name("sg_dma_tb.vhd"),
]
commands = []
elab = ["-mt", "off", "-generic_top", f"MODE={args.coherence}"]
if args.enable_fence:
    elab.extend(["-generic_top", "FENCE_ENABLE=1"])
if args.memory_proxy:
    sources.extend([args.controller.resolve(), Path(__file__).with_name("sg_controller_address.vhd")])
    if args.check_write_drain:
        drain_mode = {"done": 1, "error": 2, "bresp": 3, "clear": 4, "clear-bresp": 5}[args.check_write_drain]
        elab.extend(["-generic_top", f"CHECK_WRITE_DRAIN={drain_mode}"])
    commands.append(("xvlog", ["-sv", args.globals.with_name("esp_global_sv.sv").resolve(),
                                root / "rtl/sockets/proxy/noc2aximst-pkg.sv",
                                root / "rtl/sockets/proxy/noc2aximst.sv",
                                Path(__file__).with_name("sg_proxy_memory.sv")]))
    elab.extend(["-timescale", "1ns/1ps", "-generic_top", "MEMORY_PROXY=true"])
if args.ahb_fence:
    sources.extend([root / "rtl/sockets/proxy/noc2ahbmst.vhd", Path(__file__).with_name("ahb_dma_fence_tb.vhd")])
    top = "work.ahb_dma_fence_tb"
    elab = ["-mt", "off", "-generic_top", f"ETH_WORD={int(args.ahb_fence == 'ethernet')}"]
else:
    top = "work.sg_dma_tb"
commands.extend([("xvhdl", sources), ("xelab", [*elab, top, "-s", "sg"]),
                 ("xsim", ["sg", "-runall"])])
for tool, options in commands:
    with (work / (tool + ".out")).open("w") as log:
        subprocess.run([args.vivado_bin / tool, *options], cwd=work, check=True,
                       stdout=log, stderr=subprocess.STDOUT)
transcript = (work / "xsim.out").read_text()
expected = "Note: PASS AHB DMA" if args.ahb_fence else "Note: PASS SG DMA PA"
if expected not in transcript or "Failure:" in transcript or "Error:" in transcript or "Fatal:" in transcript:
    raise SystemExit("SG DMA assertions failed; inspect " + str(work / "xsim.out"))
if args.memory_proxy and "PASS sparse backing" not in transcript:
    raise SystemExit("joint memory-proxy backing check did not execute")
if args.adjacent_regions and "PASS adjacent 4 GiB" not in transcript:
    raise SystemExit("the adjacent-region coverage case did not execute")
ordered_full = not args.ahb_fence and args.coherence == 3 and (
    args.enable_fence or re.search(r"constant\s+CFG_CACHE_DMA_FENCE\s*:\s*integer\s*:=\s*1\s*;",
                                   global_pkg.read_text(), re.IGNORECASE))
if ordered_full and "PASS FULL early clear and clear during the DONE flush" not in transcript:
    raise SystemExit("FULL command-clear coverage did not execute")
for line in transcript.splitlines():
    if "Note: PASS" in line or "PASS sparse backing" in line:
        print(line)
