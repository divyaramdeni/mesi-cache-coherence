#!/usr/bin/env python3
"""Build and run the MESI verification flow (Icarus Verilog + cocotb).

  python3 run.py sim [--cores 2] [--seed 1] [--waves]   all tests, one seed
  python3 run.py regress [--seeds 5]                    2 and 4 cores, many seeds
  python3 run.py bugs                                   fault injection (BUG_1..BUG_8)
  python3 run.py all                                    regress + bugs
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from collections import Counter
from pathlib import Path

from cocotb_tools.runner import get_runner

ROOT = Path(__file__).resolve().parent
SOURCES = [ROOT / p for p in ("rtl/mesi_pkg.sv", "rtl/mesi_l1.sv", "rtl/mesi_bus.sv",
                              "rtl/mesi_top.sv", "tb/tb_top.sv")]
BUGS = {
    1: "owner keeps M/E after a snooped read",
    2: "upgrade does not invalidate sharers",
    3: "M to S does not update memory",
    4: "shared response ignored on a fill",
    5: "upgrade decision frozen (lost race)",
    6: "store hit not stalled by a snoop",
    7: "dirty victim dropped",
    8: "stale memory used instead of owner",
}


def run(cores=2, seed=1, ops=1500, bug=0, waves=False, tests=None):
    """Return (failures, report). failures maps test name to its message."""
    build = ROOT / "build" / f"n{cores}_bug{bug}{'_waves' if waves else ''}"
    build.mkdir(parents=True, exist_ok=True)
    defines = {**({f"BUG_{bug}": 1} if bug else {}), **({"DUMP": 1} if waves else {})}
    log, report, results = build / "sim.log", build / "report.json", build / "results.xml"
    for f in (report, results):
        f.unlink(missing_ok=True)
    runner = get_runner("icarus")
    runner.build(sources=SOURCES, hdl_toplevel="tb_top", build_dir=build, defines=defines,
                 parameters={"N": cores}, build_args=["-g2012"], timescale=("1ns", "1ps"),
                 log_file=build / "build.log")
    try:
        runner.test(hdl_toplevel="tb_top", test_module="test_mesi", test_dir=ROOT / "tb",
                    build_dir=build, results_xml=str(results), log_file=log, testcase=tests, waves=waves,
                    extra_env={"SEED": str(seed), "OPS": str(ops), "REPORT": str(report)})
    except (SystemExit, RuntimeError, subprocess.CalledProcessError):
        pass                                        # failures are read from the XML
    if waves and (ROOT / "tb/mesi.fst").exists():
        shutil.move(ROOT / "tb/mesi.fst", ROOT / "mesi.fst")
    if not results.exists():
        sys.exit(f"simulation did not finish, see {log}")
    text, failures, count = log.read_text(), {}, 0
    for case in ET.parse(results).iter("testcase"):
        count += 1
        node = case.find("failure")
        if node is None:
            node = case.find("error")
        if node is not None:
            msg = node.get("message") or node.get("error_msg") or node.text or ""
            m = re.search(r"AssertionError: (.*)", text) if not msg.strip() else None
            failures[case.get("name")] = (m.group(1) if m else msg).strip().splitlines()[0]
    if not count:
        sys.exit(f"no tests ran, see {log}")
    return failures, json.loads(report.read_text()) if report.exists() else None


def show(cov):
    missed = [b for b, c in cov.items() if not c]
    print(f"FUNCTIONAL COVERAGE {len(cov) - len(missed)}/{len(cov)} bins", *missed)


def sim(a):
    failures, rep = run(a.cores, a.seed, a.ops, waves=a.waves)
    for name, why in failures.items():
        print(f"FAIL {name}: {why}")
    if not failures:
        print("PASS all tests", rep["stats"])
        for name, count in rep["coverage"].items():
            print(f"  {name:28s} {count}")
        show(rep["coverage"])
    return not failures


def regress(a):
    ok, accesses, cov, worst = True, 0, Counter(), Counter()
    for cores in (2, 4):
        for seed in range(1, a.seeds + 1):
            failures, rep = run(cores, seed, a.ops)
            ok &= not failures
            print(f"cores={cores} seed={seed}", failures or "PASS", flush=True)
            if rep and not failures:
                accesses += rep["stats"]["accesses"]
                worst[cores] = max(worst[cores], rep["stats"]["max_latency"])
                for b, c in rep["coverage"].items():
                    cov[b] += c
    print(f"REGRESSION {'PASS' if ok else 'FAIL'}: {accesses:,} accesses checked, "
          f"worst latency {dict(worst)} cycles")
    show(cov)
    return ok


def bugs(a):
    caught = 0
    for n, what in BUGS.items():
        failures, _ = run(2, 1, a.ops, bug=n)
        caught += bool(failures)
        first = next(iter(failures.items()), None)
        print(f"BUG_{n} {what:38s}", f"caught by {len(failures)} tests, first {first[0]}: {first[1]}"
              if first else "MISSED", flush=True)
    print(f"FAULT INJECTION {caught}/{len(BUGS)} caught")
    return caught == len(BUGS)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    p.add_argument("cmd", choices=["sim", "regress", "bugs", "all"])
    p.add_argument("--cores", type=int, default=2)
    p.add_argument("--seed", type=int, default=1)
    p.add_argument("--seeds", type=int, default=5)
    p.add_argument("--ops", type=int, default=1500, help="accesses per core per random test")
    p.add_argument("--waves", action="store_true", help="write mesi.fst")
    args = p.parse_args()
    steps = [regress, bugs] if args.cmd == "all" else [globals()[args.cmd]]
    sys.exit(0 if all([s(args) for s in steps]) else 1)
