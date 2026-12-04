"""Compare the VCU118 memory proxy across implemented physical address widths.

Run from the dedicated project worktree. Pass a stock generated RV64 global
package and a fresh output directory. Each job uses its own private copy.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("globals", type=Path)
parser.add_argument("output", type=Path)
parser.add_argument("--vivado", default="vivado")
parser.add_argument("--sim", action="store_true", help="run the latency probe instead of synthesis")
parser.add_argument("--probe", type=Path, default=Path("docs/64bit-address-space/experiments/proxy_probe.sv"))
args = parser.parse_args()
root = Path.cwd().resolve()
branch = subprocess.check_output(["git", "branch", "--show-current"], text=True).strip()
if branch != "feature/64bit-address-space":
    parser.error("run from the dedicated feature/64bit-address-space worktree")
tcl = root / "docs/64bit-address-space/experiments/proxy.tcl"
source = args.globals.read_bytes()
out = args.output.resolve()
if not (out.is_relative_to(Path("/tmp").resolve()) or out.is_relative_to(root / "tmp")):
    parser.error("select a fresh output directory under /tmp or the dedicated worktree's tmp")
out.mkdir(parents=True, exist_ok=False)
decl = rb"(?m)^([ \t]*localparam integer GLOB_PHYS_ADDR_BITS[ \t]*=[ \t]*)32([ \t]*;[ \t]*)$"
if len(re.findall(decl, source)) != 1:
    parser.error("expected one stock PA32 width declaration")
proxy_package = root / "rtl/sockets/proxy/noc2aximst-pkg.sv"
proxy_rtl = root / "rtl/sockets/proxy/noc2aximst.sv"
inputs = [args.globals, tcl, proxy_package, proxy_rtl]
if args.sim:
    inputs.append(args.probe)
manifest = {"commit": subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip(),
            "files": {str(p): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}}
(out / "inputs.json").write_text(json.dumps(manifest, indent=2) + "\n")

for width in (32, 40, 48, 56, 64):
    job = out / f"pa{width}"
    job.mkdir()
    package = job / "esp_global_sv.sv"
    package.write_bytes(re.sub(decl, lambda m: m[1] + str(width).encode() + m[2], source))
    if args.sim:
        print(f"Simulating PA{width}", flush=True)
        tool_dir = Path(args.vivado).parent
        def invoke(tool, options):
            exe = str(tool_dir / tool)
            with (job / f"{tool}.console.log").open("w") as log:
                subprocess.run([exe, *options], cwd=job, stdout=log, stderr=subprocess.STDOUT, check=True)

        invoke("xvlog", ["-sv", str(package), str(proxy_package), str(proxy_rtl), str(args.probe.resolve())])
        invoke("xelab", ["-timescale", "1ns/1ps", "-mt", "off", "-generic_top", "AXITRAN=1",
                         "work.proxy_probe", "-s", "probe"])
        invoke("xsim", ["probe", "-runall"])
        transcript = (job / "xsim.console.log").read_text()
        marker = f"PASS proxy PA{width} addr={(1 << width) - 8:x} len=1 data=asymmetric ID=a multi=0"
        timing = re.search(r"LATENCY request_flits=3 header_to_ar=\d+ header_to_response_tail=\d+", transcript)
        if marker not in transcript or timing is None or re.search(r"^(?:Fatal|Error):", transcript, re.M):
            raise ValueError(f"unexpected simulation transcript in {job}")
        print(f"{marker}\n{timing[0]}", flush=True)
        continue
    print(f"Synthesizing PA{width}", flush=True)
    with (job / "console.log").open("w") as log:
        subprocess.run([args.vivado, "-mode", "batch", "-source", str(tcl),
                        "-tclargs", str(root), str(package)], cwd=job,
                       stdout=log, stderr=subprocess.STDOUT, check=True)
    lines = (job / "utilization.rpt").read_text().splitlines()
    counts = {}
    for line in lines:
        cols = [col.strip() for col in line.split("|")]
        if len(cols) >= 3 and cols[1] in ("CLB LUTs*", "CLB Registers", "Block RAM Tile", "DSPs"):
            counts[cols[1]] = int(cols[2])
    if len(counts) != 4 or not (job / "timing.rpt").is_file():
        raise ValueError(f"missing report fields for {job}")
    print(f"PA{width} {counts}", flush=True)
