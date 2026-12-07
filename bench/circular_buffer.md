# circular_buffer versus C++ rings

The [standard-library circular buffers](../docs/stdlib.md#circular_buffer)
store their elements inline. `Buffer<T>` supports both ends and exposes free
slots as writable spans. `History<T>` fills slots as values arrive and
overwrites the oldest value once full.

## Workloads

- **Overwrite** starts full and appends one value at a time. It reads a
  checked index every 256 pushes.
- **FIFO** keeps the queue half full. One cycle reads and removes the front
  element, then appends one element.
- **Indexed scan** and **bulk scan** append one value to a full ring before
  each scan. The indexed loop uses checked indexing. The bulk loop traverses
  the ring's two contiguous spans, or iterates the deque. The reported cost
  per element includes the append.
- **Sparse construction** and **sparse history** create a ring, append four
  values, sample one, and drop the ring. Each implementation passes references
  to all four stored values to the same reader in a separately compiled C
  file. The Goose rows use `make` and `make_history`, respectively.
- **Streaming FIFO** starts half full. Each batch sums and discards 256
  elements, then enqueues 256 values from an existing array. Goose uses
  `read_spans`, `discard_front`, `write_spans` and `commit_write`. Boost reads
  its spans, erases the prefix and inserts a range. The bounded `std::deque`
  uses iterators and range operations. The `std::vector` baseline is a
  handwritten ring that copies its input into up to two contiguous ranges.

The Boost column uses `boost::circular_buffer`. The sparse cases also measure
`boost::circular_buffer_space_optimized`, which grows its allocation as
values arrive. See the [Boost 1.83 circular-buffer documentation](https://www.boost.org/doc/libs/1_83_0/doc/html/circular_buffer.html).

## Current measurements

Measured 2026-12-07 on x86-64 Linux under WSL2, Intel Core i5-13420H, pinned to
logical CPU 4. Goose `807fe26a` emitted C at `-O2`. Clang 18.1.3 or GCC 14.2.0
compiled the generated C and the corresponding C++20 baseline at `-O2`.
The C++ builds use `-DNDEBUG`. Boost is 1.83.0. Each cell is the median of
nine samples after two warmups, in nanoseconds per stated unit. Each cell
lists **Clang / GCC**. The runner rotates process order between samples.

The executables time the workload with monotonic clocks. In steady-state
cases the initial fill, input preparation and final ordered checksum are
outside the timed region. The sparse rows include construction, the four
inserts, the call to the reader and scope exit. Each reported checksum must
match an independent model for that case.

| Workload | Capacity | Unit | Goose | Boost | `std::deque` | `std::vector` ring |
|---|---:|---|---:|---:|---:|---:|
| overwrite | 1,000 | push | 0.830 / 0.877 | 0.604 / 0.612 | 2.230 / 1.826 | 0.860 / 0.765 |
| overwrite | 65,536 | push | 1.125 / 0.907 | 0.684 / 0.616 | 2.215 / 1.723 | 0.875 / 0.762 |
| FIFO | 1,000 | cycle | 1.240 / 1.810 | 0.680 / 0.510 | 2.417 / 1.461 | 1.112 / 0.773 |
| FIFO | 65,536 | cycle | 1.333 / 1.829 | 1.061 / 0.532 | 2.276 / 1.458 | 1.139 / 0.781 |
| indexed scan | 1,000 | element | 0.468 / 0.343 | 0.315 / 0.280 | 0.722 / 0.680 | 0.364 / 0.277 |
| indexed scan | 65,536 | element | 0.474 / 0.344 | 0.317 / 0.272 | 0.695 / 0.687 | 0.356 / 0.276 |
| bulk scan | 1,000 | element | 0.077 / 0.223 | 0.092 / 0.228 | 0.339 / 0.327 | 0.078 / 0.226 |
| bulk scan | 65,536 | element | 0.091 / 0.231 | 0.092 / 0.230 | 0.336 / 0.330 | 0.095 / 0.237 |
| streaming FIFO | 1,000 | batch | 38.3 / 73.3 | 101.9 / 183.9 | 149.7 / 189.6 | 36.4 / 79.6 |
| streaming FIFO | 65,536 | batch | 47.9 / 78.2 | 105.6 / 190.0 | 128.6 / 151.3 | 44.2 / 82.6 |

| Sparse workload at capacity 65,536 | Goose | Boost | Boost space-optimized | `std::deque` | `std::vector` ring |
|---|---:|---:|---:|---:|---:|
| construction (`Buffer`) | 7,200.5 / 7,262.8 | 20.0 / 21.5 | 27.3 / 27.0 | 26.6 / 22.0 | 7,232.4 / 7,254.5 |
| history (`History`) | 2.45 / 4.84 | 20.63 / 22.65 | 27.28 / 25.66 | 24.79 / 22.21 | 7,275.4 / 7,234.0 |

Boost was faster than Goose on scalar overwrite, FIFO and checked indexing
in both builds. The two-span scans were close across the three contiguous
rings. Streaming FIFO was 2.2–2.7× as fast as Boost's range-based path. The
vector ring led streaming FIFO with Clang and Goose led with GCC.

Sparse `Buffer` construction and the vector ring initialize all 65,536 slots
(512 KiB for 64-bit values). `History` initializes the four slots it uses.
Its sparse lifetime was 8.4× as fast as ordinary Boost with Clang and 4.7×
with GCC. These are warm, repeated lifetimes in one process.

## Reproduce

Build the Goose compiler and use a C and C++ compiler from the same toolchain.
Pass the directory containing `boost/` if the headers are outside the
compiler's include path. The commands below use Linux CPU affinity.

```sh
taskset -c 4 python bench/circular_buffer.py --boost-include /path/to/boost-root --out build/ring-clang
taskset -c 4 python bench/circular_buffer.py --boost-include /path/to/boost-root --cc gcc --cxx g++ --out build/ring-gcc
```

Use an available CPU and omit `taskset` to run without pinning. `--exe` selects
an alternate Goose build. The runner saves compiler versions, affinity,
build commands, source hashes, checksums and all timed samples in
`results.json` under `--out`.
