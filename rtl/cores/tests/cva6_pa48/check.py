# SPDX-License-Identifier: Apache-2.0
"""Check CVA6 retirements and independently observed VCU118 RAM transfers."""
import argparse
import re
from pathlib import Path

LOW = 0x80004000
HIGH = 0x800080004000
LOCAL_HIGH = 0xC0004000
RESULT = 0x80005000
A = 0x123456789ABC5678
B = 0x76540000FEDC1234
PASS = 0x6376613650415353
FAIL = 0x637661364641494C


def retired(trace):
    # The first register value on a CVA6 ld/sd trace line belongs to the
    # destination/source register of that instruction.
    fmt = re.compile(r"\b(ld|sd)\s+(\w+),.*?\b(\w+)\s*:\s*([0-9a-fA-F]+)"
                     r"\s.*?\bPA:\s*([0-9a-fA-F]+)\s*$")
    accesses = []
    for line in trace.splitlines():
        match = fmt.search(line)
        if match:
            op, operand, register, value, address = match.groups()
            if operand != register:
                raise ValueError(f"ambiguous CPU operand in {line}")
            accesses.append((op, int(address, 16), int(value, 16)))
        elif re.search(r"\b(?:ld|sd)\s", line):
            raise ValueError(f"undecodable CPU memory access in {line}")
    return accesses


def accepted(log, tag):
    # Refuse an X/Z on an accepted channel. Failing integer conversion is
    # preferable to treating unresolved bits as zero.
    return [tuple(int(field, 16) for field in line.split(tag, 1)[1].split())
            for line in log.splitlines() if line.startswith(("# " + tag, tag))]


def check(label, actual, expected):
    if actual != expected:
        raise SystemExit(f"{label} mismatch\nexpected {expected}\nobserved {actual}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("result", type=Path, help="directory with CPU trace and sim.log")
    parser.add_argument("--alias", action="store_true", help="expect the deliberate alias")
    args = parser.parse_args()
    if args.alias:
        expected = [("sd", LOW, A), ("sd", LOW, B), ("ld", LOW, B), ("sd", RESULT, FAIL)]
    else:
        expected = [("sd", LOW, A), ("sd", HIGH, B), ("ld", LOW, A), ("ld", HIGH, B),
                    ("sd", LOW, B), ("sd", HIGH, A), ("ld", HIGH, A), ("ld", LOW, B),
                    ("sd", RESULT, PASS)]
    check("CPU retirements", retired((args.result / "trace_hart_0.log").read_text()), expected)
    stores = [(address, data) for op, address, data in expected if op == "sd"]
    log = (args.result / "sim.log").read_text()
    if re.search(r"^#?\s*\*\*\s+(?:Error|Fatal|Failure)\b|\bErrors:\s*[1-9]\d*", log, re.MULTILINE):
        raise SystemExit("Questa reported simulation errors")
    loads = [(address, value) for op, address, value in expected if op == "ld"]

    # The second 1 GiB window follows the first on this home's DDR interface.
    def addresses(transfers):
        return [(LOCAL_HIGH if addr == HIGH else addr, 0, 3) for addr, _ in transfers]

    # Native RV64 words reverse byte lanes at the RAM interface.
    def words(transfers):
        return [int.from_bytes(value.to_bytes(8, "little"), "big") for _, value in transfers]

    # Each probe load and store must also reach the RAM in program order.
    request_order = re.findall(r"^#? ?CVA6_PA48_(AR|AW) ", log, re.MULTILINE)
    check("DDR request order", request_order,
          ["AR" if op == "ld" else "AW" for op, _, _ in expected])
    check("DDR AW (address, len, size)", accepted(log, "CVA6_PA48_AW "), addresses(stores))
    check("DDR W (data, strobe, last)", accepted(log, "CVA6_PA48_W "),
          [(value, 0xff, 1) for value in words(stores)])
    responses = accepted(log, "CVA6_PA48_B ")
    check("DDR B (one OKAY response per write)", responses, [(0,)] * len(stores))
    check("DDR AR (address, len, size)", accepted(log, "CVA6_PA48_AR "), addresses(loads))
    check("DDR R (data, response, last)", accepted(log, "CVA6_PA48_R "),
          [(value, 0, 1) for value in words(loads)])
    print(f"PASS {args.result}: retired={len(expected)} DDR reads={len(loads)} "
          f"writes={len(stores)} OKAY responses={len(responses)}")


if __name__ == "__main__":
    main()
