// A fixed-capacity circular buffer with inline storage (docs/stdlib.md).
namespace circular_buffer;

struct Buffer<T> {
    head:  i64 = 0,
    count: i64 = 0,
    slots: T[..],
}

// Before the first overwrite, the backing array contains only the values
// that have arrived. After it fills, head is the oldest physical slot.
struct History<T> {
    head:  i64 = 0,
    slots: T[..],
}

fn make<T>(capacity: i64) -> Buffer<T> {
    const assert !holds_linear<T>, "circular_buffer.make: elements must be copyable";
    var buffer = Buffer<T> { slots: [..capacity], .. };
    buffer.slots.resize(buffer.slots.cap, default<T>());
    return buffer;
}

fn make_history<T>(capacity: i64) -> History<T> {
    const assert !holds_linear<T>, "circular_buffer.make_history: elements cannot hold linear values";
    return History<T> { slots: [..capacity], .. };
}

fn len<T>(buffer: const Buffer<T>&) -> i64 { buffer.count }
fn capacity<T>(buffer: const Buffer<T>&) -> i64 { buffer.slots.cap }
fn len<T>(history: const History<T>&) -> i64 { history.slots.len }
fn capacity<T>(history: const History<T>&) -> i64 { history.slots.cap }

// For an offset at most one capacity from head.
inline fn slot(head: i64, offset: i64, capacity: i64) -> i64 {
    // Both operands fit in u32, so the sum and the wrapped index fit in i64.
    let index = (head as! u64) + (offset as! u64);
    let cap = capacity as! u64;
    return (if index < cap { index } else { index - cap }) as! i64;
}

inline fn next_slot(index: i64, capacity: i64) -> i64 {
    let after = ((index as! u64) + 1) as! i64;
    return if after == capacity { 0 } else { after };
}

// Index zero is the front. The bool is false when the index is out of range.
fn get<T>(buffer: const Buffer<T>&, index: i64) -> T, bool {
    if index < 0 || index >= buffer.count { return default<T>(), false; }
    return buffer.slots[slot(buffer.head, index, buffer.slots.cap)], true;
}

fn get<T>(history: const History<T>&, index: i64) -> T, bool {
    if index < 0 || index >= history.slots.len { return default<T>(), false; }
    return history.slots[slot(history.head, index, history.slots.cap)], true;
}

inline fn push_back<T>(buffer: Buffer<T>&, value: T) {
    let cap = buffer.slots.cap;
    if cap == 0 { return; }
    if buffer.count == cap {
        let head = buffer.head;
        buffer.slots[head] .= value;
        buffer.head = next_slot(head, cap);
    } else {
        buffer.slots[slot(buffer.head, buffer.count, cap)] .= value;
        buffer.count++;
    }
}

inline fn push_back<T>(history: History<T>&, value: T) {
    let cap = history.slots.cap;
    if history.slots.len < cap {
        history.slots.push(value);
    } else if cap > 0 {
        let head = history.head;
        history.slots[head] .= value;
        history.head = next_slot(head, cap);
    }
}

fn push_front<T>(buffer: Buffer<T>&, value: T) {
    let cap = buffer.slots.cap;
    if cap == 0 { return; }
    buffer.head = if buffer.head == 0 { cap - 1 } else { buffer.head - 1 };
    buffer.slots[buffer.head] .= value;
    if buffer.count < cap { buffer.count++; }
}

inline fn pop_front<T>(buffer: Buffer<T>&) -> T, bool {
    if buffer.count == 0 { return default<T>(), false; }
    let index = buffer.head;
    buffer.head = next_slot(index, buffer.slots.cap);
    buffer.count--;
    return buffer.slots[index], true;
}

fn pop_back<T>(buffer: Buffer<T>&) -> T, bool {
    if buffer.count == 0 { return default<T>(), false; }
    buffer.count--;
    return buffer.slots[slot(buffer.head, buffer.count, buffer.slots.cap)], true;
}

fn clear<T>(buffer: Buffer<T>&) {
    buffer.head = 0;
    buffer.count = 0;
}

fn clear<T>(history: History<T>&) {
    history.slots.clear();
    history.head = 0;
}

inline fn first_span_len(start: i64, count: i64, end: i64) -> i64 {
    let remaining = end - start;
    return if count < remaining { count } else { remaining };
}

inline fn read_spans_at<T>(slots: const T[:], head: i64, count: i64) -> const T[:], const T[:] {
    let first = first_span_len(head, count, slots.len);
    return slots[head..head + first], slots[..count - first];
}

inline fn read_spans<T>(buffer: const Buffer<T>&) -> const T[:], const T[:] {
    return read_spans_at(buffer.slots, buffer.head, buffer.count);
}

inline fn read_spans<T>(history: const History<T>&) -> const T[:], const T[:] {
    return read_spans_at(history.slots, history.head, history.slots.len);
}

// Views of initialized but unused slots, in the order they will be queued.
inline fn write_spans<T>(buffer: Buffer<T>&) -> T[:], T[:] {
    let cap = buffer.slots.cap;
    let count = cap - buffer.count;
    let start = slot(buffer.head, buffer.count, cap);
    let first = first_span_len(start, count, cap);
    return buffer.slots[start..start + first], buffer.slots[..count - first];
}

// Enqueue the first count slots from write_spans, with no overwrite.
inline fn commit_write<T>(buffer: Buffer<T>&, count: i64) -> bool {
    if count < 0 || count > buffer.slots.cap - buffer.count { return false; }
    buffer.count += count;
    return true;
}

inline fn discard_front<T>(buffer: Buffer<T>&, count: i64) -> bool {
    if count < 0 || count > buffer.count { return false; }
    buffer.head = slot(buffer.head, count, buffer.slots.cap);
    buffer.count -= count;
    return true;
}
