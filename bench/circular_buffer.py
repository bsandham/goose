"""Compare the Goose ring, Boost, a bounded std::deque and a std::vector ring.

Run with Boost headers on the include path or pass --boost-include. Each
binary times its own workload in nanoseconds. The steady-state cases prefill
the ring outside the timed region. The bulk scan uses the two physical spans
for contiguous rings and native iterator traversal for the deque. Raw times
and a common checksum for each case are written to results.json under --out.
The sparse history uses Goose's lazy inline History API. Both sparse workloads
also measure Boost's space-optimized ring. Streaming exchanges 256 elements
per batch and uses the Buffer read, discard, write and commit API.
"""

import argparse
import hashlib
import json
import os
import platform
import statistics
import subprocess
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
import toolchain as tc

GOOSE_SOURCE = ROOT / "bench/goose/circular_buffer_bench.goose"
CPP_SOURCE = ROOT / "bench/cpp/circular_buffer_bench.cpp"
READER_SOURCE = GOOSE_SOURCE.with_name("circular_buffer_bench_reader.c")
STREAM_WIDTH = 256
WORKLOADS = (
    ("overwrite", "push", ((1_000, 20_000_000), (65_536, 20_000_000))),
    ("fifo", "cycle", ((1_000, 20_000_000), (65_536, 20_000_000))),
    ("indexed scan", "element", ((1_000, 20_000), (65_536, 305))),
    ("bulk scan", "element", ((1_000, 20_000), (65_536, 305))),
    ("sparse construction", "lifetime", ((65_536, 20_000),)),
    ("sparse history", "lifetime", ((65_536, 20_000),)),
    ("streaming FIFO", "batch", ((1_000, 78_125), (65_536, 78_125))),
)


def output(argv):
    return subprocess.check_output(argv, text=True, timeout=120).strip()


def stream_checksum(initial, batches):
    # Model one stream consisting of the initial items followed by all inputs.
    # The queue consumes a prefix and retains the next `initial` items.
    def item(index):
        if index < initial:
            return index
        batch, offset = divmod(index - initial, STREAM_WIDTH)
        return 7 * ((batch & 255) + offset)

    consumed = batches * STREAM_WIDTH
    initial_reads = min(initial, consumed)
    whole_batches, tail = divmod(consumed - initial_reads, STREAM_WIDTH)
    width_sum = STREAM_WIDTH * (STREAM_WIDTH - 1) // 2
    total = initial_reads * (initial_reads - 1) // 2
    total += sum(7 * ((batch & 255) * STREAM_WIDTH + width_sum) for batch in range(whole_batches))
    total += sum(item(consumed - tail + offset) for offset in range(tail))
    return total + sum(item(consumed + i) * (i + 1) for i in range(initial))


def expected_checksum(case, capacity, steps):
    if case in ("sparse construction", "sparse history"):
        return sum(i + i % 4 for i in range(steps))
    if case == "streaming FIFO":
        return stream_checksum(capacity // 2, steps)

    initial = capacity // 2 if case == "fifo" else capacity
    # At the end, the retained values start at `steps` in logical order.
    total = sum((steps + i) * (i + 1) for i in range(initial))
    if case == "overwrite":
        return total + sum(i + 1 + i % capacity for i in range(0, steps, 256))
    if case == "fifo":
        return total + steps * (steps - 1) // 2
    if case in ("indexed scan", "bulk scan"):
        return total + capacity * steps * (steps + capacity) // 2
    raise ValueError(f"unknown workload: {case}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--exe", type=Path, help="Goose compiler (defaults to the repo build)")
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
    exe = tc.find_goose(args.exe)
    goose = args.out.resolve() / ("ring-goose" + tc.EXE_SUFFIX)
    cpp = args.out.resolve() / ("ring-cpp" + tc.EXE_SUFFIX)
    reader = args.out.resolve() / "ring-reader.o"
    goose_build = [str(exe), "build", "-O2", "--cc", args.cc, "--stdlib", str(ROOT / "stdlib"),
                   "-o", str(goose), str(GOOSE_SOURCE)]
    reader_build = [args.cc, "-O2", "-c", str(READER_SOURCE), "-o", str(reader)]
    cpp_build = [args.cxx, "-std=c++20", "-O2", "-DNDEBUG"]
    if args.boost_include:
        cpp_build += ["-I", str(args.boost_include.resolve())]
    cpp_build += [str(CPP_SOURCE), str(reader), "-o", str(cpp)]
    build_commands = [goose_build, reader_build, cpp_build]
    for command in build_commands:
        subprocess.run(command, check=True, timeout=120)

    results = {
        "platform": platform.platform(),
        "cpu_affinity": sorted(os.sched_getaffinity(0)) if hasattr(os, "sched_getaffinity") else None,
        "versions": {"goose": output([exe, "--version"]), "cc": output([args.cc, "--version"]).splitlines()[0],
                     "cxx": output([args.cxx, "--version"]).splitlines()[0],
                     "boost": output([cpp, "--boost-version"])},
        "build_commands": build_commands,
        "source_sha256": {path.relative_to(ROOT).as_posix(): hashlib.sha256(path.read_bytes()).hexdigest()
                          for path in (Path(__file__).resolve(), GOOSE_SOURCE, GOOSE_SOURCE.with_suffix(".build"),
                                       READER_SOURCE, CPP_SOURCE, ROOT / "stdlib/circular_buffer.goose")},
        "reps": args.reps,
        "warmups": args.warmups,
        "cases": [],
    }
    binaries = {"goose": [goose], "boost": [cpp, "boost"], "deque": [cpp, "deque"], "vector": [cpp, "vector"]}
    cases = ((mode, case, unit, capacity, steps)
             for mode, (case, unit, sizes) in enumerate(WORKLOADS)
             for capacity, steps in sizes)
    headings = ("workload", "capacity", "unit", "Goose", "Boost", "deque", "vector", "Boost SO")
    print(f"{headings[0]:<20} {headings[1]:>8} {headings[2]:>10}   "
          + " ".join(f"{name:>10}" for name in headings[3:]))
    for mode, case, unit, capacity, steps in cases:
        work = steps * capacity if unit == "element" else steps
        case_binaries = dict(binaries)
        if unit == "lifetime":
            case_binaries["boost-space"] = [cpp, "boost-space"]
        samples = {name: [] for name in case_binaries}
        expected = expected_checksum(case, capacity, steps)
        for trial in range(args.warmups + args.reps):
            # Move each implementation through the run order across trials.
            order = list(case_binaries)
            first = trial % len(order)
            for name in order[first:] + order[:first]:
                elapsed, checksum = map(int, output([*case_binaries[name], str(mode), str(capacity), str(steps)]).split())
                if checksum != expected or elapsed <= 0:
                    raise RuntimeError(f"{name}, {case}, capacity {capacity}: got {checksum=} and {elapsed=}; "
                                       f"expected checksum {expected} and positive elapsed time")
                if trial >= args.warmups:
                    samples[name].append(elapsed)
        medians = {name: statistics.median(times) / work for name, times in samples.items()}
        results["cases"].append(dict(case=case, capacity=capacity, steps=steps, unit=unit, work=work,
                                     checksum=expected, median_ns_per_unit=medians, elapsed_ns=samples))
        values = " ".join(f"{time:10.3f}" for time in medians.values())
        print(f"{case:<20} {capacity:8,d} {unit:>10}   {values}", flush=True)

    (args.out / "results.json").write_text(json.dumps(results, indent=2) + "\n", encoding="utf-8")


if __name__ == "__main__":
    main()
