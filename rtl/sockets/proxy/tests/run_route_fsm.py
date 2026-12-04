"""Run the PA48 two-DDR CPU/third-party route and error-response regressions."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("socgen", type=Path, help="directory containing generated esp_global.vhd and esp_global_sv.sv")
parser.add_argument("socketgen", type=Path, help="directory containing generated allcaches, sld_devices and genacc")
parser.add_argument("output", type=Path, help="new output directory")
parser.add_argument("--vivado", type=Path, required=True)
here = Path(__file__).resolve().parent
parser.add_argument("--root", type=Path, default=here.parents[3], help="candidate ESP checkout")
args = parser.parse_args()
root = args.root.resolve()
soc = args.socgen.resolve()
socket = args.socketgen.resolve()
out = args.output.resolve()
out.mkdir(parents=True, exist_ok=False)


def run(tool, flags, logname):
    log = out / (logname + ".console.log")
    with log.open("w") as stream:
        status = subprocess.run([args.vivado.resolve() / "bin" / tool, *flags], cwd=out,
                                stdout=stream, stderr=subprocess.STDOUT, timeout=120)
    text = log.read_text()
    if status.returncode or re.search(r"^(Error|ERROR|Fatal|Failure):", text, re.M):
        raise SystemExit(f"{tool} failed. See {log}")
    return text


files = [soc / "esp_global.vhd"]
for name in """rtl/misc/stdlib/version.vhd rtl/misc/stdlib/stdlib.vhd rtl/misc/stdlib/config_types.vhd
    rtl/misc/stdlib/config.vhd rtl/techmap/maps/gencomp.vhd @sld_devices rtl/sockets/bus/amba.vhd
    rtl/sockets/bus/devices.vhd @genacc @allcaches rtl/cores/leon3/coretypes.vhd rtl/sockets/proxy/esp_acc_regmap.vhd
    rtl/sockets/monitor/monitor_pkg.vhd rtl/sockets/csr/esp_noc_csr_pkg.vhd rtl/noc/nocpackage.vhd rtl/misc/misc.vhd
    rtl/caches/cachepackage.vhd rtl/sockets/proxy/axislv2noc.vhd rtl/sockets/proxy/tp_axislv2noc.vhd""".split():
    files.append(socket / (name[1:] + ".vhd") if name.startswith("@") else root / name)
run("xvhdl", files, "vhdl")
run("xvhdl", ["--2008", here / "axi_route_fsm_tb.vhd", here / "tp_narrow_window_tb.vhd"], "bench")
proxy = root / "rtl/sockets/proxy"
run("xvlog", ["-sv", soc / "esp_global_sv.sv", proxy / "noc2aximst-pkg.sv",
              proxy / "noc2aximst.sv", here / "route_probe_endpoint.sv"], "sv")
for top, generic, snap, marker in [
        ("axi_route_fsm_tb", ["-generic_top", "TP=0"], "cpu", "PASS PA48 route FSM TP=0"),
        ("axi_route_fsm_tb", ["-generic_top", "TP=1"], "thirdparty", "PASS PA48 route FSM TP=1"),
        ("tp_narrow_window_tb", [], "narrow", "PASS mixed third-party narrow reads")]:
    run("xelab", ["-mt", "off", "-timescale", "1ns/1ps", *generic, "work." + top, "-s", snap], snap + "-elab")
    transcript = run("xsim", [snap, "-runall"], snap)
    passed = re.search("^Note: " + marker + ".*$", transcript, re.M)
    if not passed:
        raise SystemExit(f"Missing {snap} scoreboard marker in {out}")
    print(passed[0], flush=True)
