"""Run the memory-proxy address scoreboard on one generated VCU118 RV64 package."""
import argparse
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("globals", type=Path, help="generated esp_global_sv.sv")
parser.add_argument("width", type=int, choices=(32, 48))
parser.add_argument("output", type=Path, help="fresh directory for all simulator outputs")
parser.add_argument("--tool-dir", type=Path, help="directory containing xvlog, xelab, xsim")
cases = {"core": 0, "dma-read-boundary": 1, "dma-write-boundary": 2, "burst-lengths": None, "terminal-fence": None}
parser.add_argument("--case", choices=("all", *cases), default="all",
                    help="select one scenario or run the complete set")
args = parser.parse_args()
here = Path(__file__).resolve().parent
proxy = here.parents[2] / "rtl/sockets/proxy"
work = args.output.resolve()
work.mkdir(parents=True, exist_ok=False)


def run(name, options, log_name):
    executable = str(args.tool_dir / name) if args.tool_dir else name
    log = work / log_name
    with log.open("w") as output:
        result = subprocess.run([executable, *options], cwd=work, stdout=output,
                                stderr=subprocess.STDOUT, timeout=180)
    text = log.read_text()
    if result.returncode or re.search(r"^(?:Fatal|Error|ERROR|FATAL):", text, re.MULTILINE):
        raise RuntimeError(f"{name} failed. See {log}")
    return text


run("xvlog", ["-sv", str(args.globals.resolve()), str(proxy / "noc2aximst-pkg.sv"),
              str(proxy / "noc2aximst.sv"), str(here / "proxy_address_tb.sv"),
              str(here / "proxy_burst_tb.sv"), str(here / "proxy_fence_tb.sv")], "compile.log")
failures = []
for name, boundary in cases.items():
    if args.case != "all" and args.case != name:
        continue
    for multi in (0, 1):
        image = f"proxy_{name.replace('-', '_')}_{multi}"
        top = {"burst-lengths": "proxy_burst_tb", "terminal-fence": "proxy_fence_tb"}.get(name, "proxy_address_tb")
        if name == "terminal-fence" and not re.search(r"\bDMA_NOC_WIDTH\s*=\s*64;", args.globals.read_text()):
            if args.case == name:
                parser.error("the terminal-fence fixture needs a 64-bit DMA NoC")
            print("Skipping terminal-fence scoreboard on non-64-bit DMA NoC", flush=True)
            break
        # XSim 2023.2 crashes optimizing the stalled-burst scoreboard at its default level.
        extra = ["--O0"] if boundary is None else ["-generic_top", f"DMA_BOUNDARY={boundary}"]
        try:
            run("xelab", ["-timescale", "1ns/1ps", "-mt", "off", "-generic_top",
                          f"WIDTH={args.width}", "-generic_top", f"MULTI={multi}",
                          *extra, f"work.{top}", "-s", image], f"{image}.elab.log")
            transcript = run("xsim", [image, "-runall"], f"{image}.sim.log")
            marker = rf"^PASS memory-proxy PA{args.width} multi={multi} boundary={boundary} .+$"
            if name == "terminal-fence":
                marker = rf"^PASS terminal-fence PA{args.width} multi={multi} .+$"
            elif boundary is None:
                marker = rf"^PASS proxy-bursts PA{args.width} multi={multi} DMA.+$"
            result = re.search(marker, transcript, re.MULTILINE)
            if result is None:
                raise RuntimeError(f"{image} did not reach the terminal scoreboard check in {work}")
            print(result[0], flush=True)
        except (RuntimeError, subprocess.TimeoutExpired) as error:
            failures.append(f"{name}, multi={multi}: {error}")
if failures:
    raise SystemExit("\n".join(failures))
