"""Compare the Goose ring, Boost, a bounded std::deque and a std::vector ring.

Run with Boost headers on the include path or pass --boost-include. Each
binary times its own workload in nanoseconds. The steady-state cases prefill
the ring outside the timed region. The bulk scan uses the two physical spans
for contiguous rings and native iterator traversal for the deque. Raw times
and a common checksum for each case are written to results.json under --out.
The sparse history uses Goose's lazy inline History API. Streaming exchanges
256 elements per batch and uses the Buffer read, discard, write and commit API.
"""

import argparse
import json
import os
import platform
import statistics
import subprocess
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
WORKLOADS = (
    ("overwrite", "push", ((1_000, 20_000_000), (65_536, 20_000_000))),
    ("fifo", "cycle", ((1_000, 20_000_000), (65_536, 20_000_000))),
    ("indexed scan", "element", ((1_000, 20_000), (65_536, 305))),
    ("bulk scan", "element", ((1_000, 20_000), (65_536, 305))),
    ("sparse construction", "lifetime", ((65_536, 20_000),)),
    ("sparse history", "lifetime", ((65_536, 50_000),)),
    ("streaming FIFO", "batch", ((1_000, 78_125), (65_536, 78_125))),
)


def output(argv):
    return subprocess.check_output(argv, text=True, timeout=120).strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, default=ROOT / "build/goose")
    parser.add_argument("--cc", default="clang")
    parser.add_argument("--cxx", default="clang++")
    parser.add_argument("--boost-include", type=Path, help="directory containing boost/")
    parser.add_argument("--reps", type=int, default=9)
    parser.add_argument("--warmups", type=int, default=2)
    parser.add_argument("--out", type=Path, default=ROOT / "build/circular-buffer-bench")
    args = parser.parse_args()
    if args.reps < 1 or args.warmups < 0:
        parser.error("--reps must be positive and --warmups must be nonnegative")

    args.out.mkdir(parents=True, exist_ok=True)
    exe = args.exe.resolve()
    goose = args.out.resolve() / "ring-goose"
    cpp = args.out.resolve() / "ring-cpp"
    goose_build = [str(exe), "build", "-O2", "--cc", args.cc, "--stdlib", str(ROOT / "stdlib"),
                   "-o", str(goose), str(ROOT / "bench/goose/circular_buffer_bench.goose")]
    cpp_build = [args.cxx, "-std=c++20", "-O2", "-DNDEBUG"]
    if args.boost_include:
        cpp_build += ["-I", str(args.boost_include.resolve())]
    cpp_build += [str(ROOT / "bench/cpp/circular_buffer_bench.cpp"), "-o", str(cpp)]
    for command in (goose_build, cpp_build):
        subprocess.run(command, check=True, timeout=120)

    results = {
        "platform": platform.platform(),
        "cpu_affinity": sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else None,
        "versions": {"goose": output([exe, "--version"]), "cc": output([args.cc, "--version"]).splitlines()[0],
                     "cxx": output([args.cxx, "--version"]).splitlines()[0],
                     "boost": output([cpp, "--boost-version"]).replace("_", ".")},
        "build_commands": [goose_build, cpp_build],
        "reps": args.reps,
        "warmups": args.warmups,
        "cases": [],
    }
    binaries = {"goose": [goose], "boost": [cpp, "boost"], "deque": [cpp, "deque"], "vector": [cpp, "vector"]}
    cases = ((mode, case, unit, capacity, steps)
             for mode, (case, unit, sizes) in enumerate(WORKLOADS)
             for capacity, steps in sizes)
    print(f"{'workload':<20} {'capacity':>8} {'unit':>10}   {'Goose':>10} {'Boost':>10} {'deque':>10} {'vector':>10}")
    for mode, case, unit, capacity, steps in cases:
        work = steps * capacity if unit == "element" else steps
        samples = {name: [] for name in binaries}
        check = None
        for trial in range(args.warmups + args.reps):
            # Move each implementation through the run order across trials.
            order = list(binaries)
            first = trial % len(order)
            for name in order[first:] + order[:first]:
                elapsed, checksum = map(int, output([*binaries[name], str(mode), str(capacity), str(steps)]).split())
                if check is None:
                    check = checksum
                if checksum != check or elapsed <= 0:
                    raise RuntimeError(f"{name}, {case}, capacity {capacity}: got {checksum=} and {elapsed=}; expected {check}")
                if trial >= args.warmups:
                    samples[name].append(elapsed)
        medians = {name: statistics.median(times) / work for name, times in samples.items()}
        results["cases"].append(dict(case=case, capacity=capacity, steps=steps, unit=unit, work=work,
                                     checksum=check, median_ns_per_unit=medians, elapsed_ns=samples))
        values = " ".join(f"{time:10.3f}" for time in medians.values())
        print(f"{case:<20} {capacity:8,d} {unit:>10}   {values}", flush=True)

    (args.out / "results.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
