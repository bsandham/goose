import circular_buffer;
import os;
import std;

extern fn ring_read_sample(first: const i64&, second: const i64&,
                           third: const i64&, fourth: const i64&, index: i64) -> i64;

inline fn checked_get(b: const circular_buffer::Buffer<i64>&, i: i64) -> i64 {
    let value, ok = b.get(i);
    assert(ok);
    return value;
}

inline fn sum_spans(b: const circular_buffer::Buffer<i64>&) -> i64 {
    let first, second = b.read_spans();
    var sum = 0;
    for item in first { sum += item; }
    for item in second { sum += item; }
    return sum;
}

inline fn stream_batch(b: circular_buffer::Buffer<i64>&, source: const i64[:]) -> i64 {
    let readable, wrapped = b.read_spans();
    let first = min(readable.len, source.len);
    var sum = 0;
    for item in readable[..first] { sum += item; }
    for item in wrapped[..source.len - first] { sum += item; }
    assert(b.discard_front(source.len));

    let writable, more = b.write_spans();
    let chunk = min(writable.len, source.len);
    writable[..chunk].move_from(source[..chunk]);
    if chunk < source.len { more[..source.len - chunk].move_from(source[chunk..]); }
    assert(b.commit_write(source.len));
    return sum;
}

fn measure(mode: i64, capacity: i64, steps: i64) -> i64, i64 {
    var checksum = 0;
    if mode == 4 {
        let start = clock_ns();
        for i in steps {
            var b = circular_buffer::make<i64>(capacity);
            for j in 4 { b.push_back(i + j); }
            let values, _ = b.read_spans();
            checksum += ring_read_sample(values[0], values[1], values[2], values[3], i);
        }
        return clock_ns() - start, checksum;
    }
    if mode == 5 {
        let start = clock_ns();
        for i in steps {
            var history = circular_buffer::make_history<i64>(capacity);
            for j in 4 { history.push_back(i + j); }
            let values, _ = history.read_spans();
            checksum += ring_read_sample(values[0], values[1], values[2], values[3], i);
        }
        return clock_ns() - start, checksum;
    }

    var b = circular_buffer::make<i64>(capacity);
    let initial = if mode == 1 || mode == 6 { capacity / 2 } else { capacity };
    for i in initial { b.push_back(i); }
    var inputs: i64[512] = [0; 512];
    if mode == 6 { for i in inputs.len { inputs[i] = i * 7; } }
    let start = clock_ns();
    if mode == 0 {
        for i in steps {
            b.push_back(i + capacity);
            if (i & 255) == 0 { checksum += checked_get(b, i % capacity); }
        }
    } else if mode == 1 {
        for i in steps {
            let value, ok = b.pop_front();
            assert(ok);
            checksum += value;
            b.push_back(i + initial);
        }
    } else if mode == 6 {
        for i in steps {
            let begin = i & 255;
            checksum += stream_batch(b, inputs[begin..begin + 256]);
        }
    } else {
        for i in steps {
            b.push_back(i + capacity);
            if mode == 2 {
                for j in b.len() { checksum += checked_get(b, j); }
            } else {
                checksum += sum_spans(b);
            }
        }
    }
    let elapsed = clock_ns() - start;
    for i in b.len() { checksum += checked_get(b, i) * (i + 1); }
    return elapsed, checksum;
}

fn main() {
    let argv = args();
    assert(argv.len == 4);
    let mode, mode_ok = parse_int(argv[1]);
    let capacity, capacity_ok = parse_int(argv[2]);
    let steps, steps_ok = parse_int(argv[3]);
    assert(mode_ok && capacity_ok && steps_ok);
    assert(mode >= 0 && mode <= 6 && capacity >= 4 && steps > 0);
    assert(mode != 6 || capacity >= 512);
    let elapsed, checksum = measure(mode, capacity, steps);
    print(elapsed, " ", checksum);
}
