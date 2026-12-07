import circular_buffer;

struct Sample { tick: i64, reading: f64 }
struct Event { source: i64& }

fn expect(buffer: const circular_buffer::Buffer<i64>&, values: const i64[:]) {
    assert(buffer.len() == values.len);
    for value, i in values {
        let item, found = buffer.get(i);
        assert(found && item == value);
    }
    let _, before = buffer.get(-1);
    let _, after = buffer.get(values.len);
    assert(!before && !after);
}

fn optional_references() {
    var a = 17;
    var b = 23;
    let first:  i64? .= a;
    let second: i64? .= b;
    var buffer = circular_buffer::make<i64?>(1);
    buffer.push_back(first);
    let old, found = buffer.get(0);
    assert(found);
    buffer.push_front(second);
    if old { assert(old == 17); } else { abort("missing saved reference"); }

    let last, popped_back = buffer.pop_back();
    assert(popped_back);
    if last { assert(last == 23); } else { abort("missing back reference"); }
    buffer.push_front(first);
    let front, popped_front = buffer.pop_front();
    assert(popped_front);
    if front { assert(front == 17); } else { abort("missing front reference"); }
}

fn rolling_history() {
    var notes = circular_buffer::make_history<i64>(3);
    let empty_first, empty_second = notes.read_spans();
    assert(notes.len() == 0 && notes.capacity() == 3);
    assert(empty_first.len == 0 && empty_second.len == 0);

    notes.push_back(1);
    notes.push_back(2);
    let partial, rest = notes.read_spans();
    assert(partial == [1, 2] && rest.len == 0);
    notes.push_back(3);
    notes.push_back(4);
    notes.push_back(5);
    let first, second = notes.read_spans();
    assert(first == [3] && second == [4, 5]);
    let item, found = notes.get(1);
    let _, before = notes.get(-1);
    let _, after = notes.get(3);
    assert(found && item == 4 && !before && !after);

    notes.clear();
    assert(notes.len() == 0 && notes.capacity() == 3);
    notes.push_back(6);
    let reused, tail = notes.read_spans();
    assert(reused == [6] && tail.len == 0);

    var disabled = circular_buffer::make_history<i64>(0);
    disabled.push_back(1);
    let _, stored = disabled.get(0);
    assert(disabled.len() == 0 && !stored);

    var one = circular_buffer::make_history<i64>(1);
    one.push_back(1);
    one.push_back(2);
    let newest, valid = one.get(0);
    assert(valid && newest == 2 && one.len() == 1);
}

fn history_without_default() {
    var a = 17;
    var b = 23;
    var recent = circular_buffer::make_history<Event>(1);
    recent.push_back(Event { source: a });
    recent.push_back(Event { source: b });
    let first, second = recent.read_spans();
    assert(first.len == 1 && first[0].source == 23 && second.len == 0);
    recent.clear();
    assert(recent.len() == 0);
}

fn streaming_queue() {
    var queue = circular_buffer::make<u8>(5);
    let left, right = queue.write_spans();
    assert(left.len == 5 && right.len == 0);
    left[..4].move_from("abcd");
    assert(queue.len() == 0);
    assert(queue.commit_write(4));
    assert(queue.discard_front(3));

    let end, start = queue.write_spans();
    assert(end.len == 1 && start.len == 3);
    end.move_from("e");
    start[..2].move_from("fg");
    assert(queue.commit_write(3));
    assert(!queue.commit_write(2));
    assert(!queue.commit_write(-1));
    assert(!queue.discard_front(5));
    assert(!queue.discard_front(-1));
    let first, second = queue.read_spans();
    assert(first == "de" && second == "fg");

    assert(queue.discard_front(3));
    let tail, none = queue.read_spans();
    assert(tail == "g" && none.len == 0);

    queue.push_back('h');
    queue.push_back('i');
    queue.push_back('j');
    queue.push_back('k');
    let full_first, full_second = queue.write_spans();
    assert(full_first.len == 0 && full_second.len == 0);
    assert(queue.discard_front(5));
    assert(queue.len() == 0);

    var disabled = circular_buffer::make<u8>(0);
    let writable, more = disabled.write_spans();
    let readable, remaining = disabled.read_spans();
    assert(writable.len == 0 && more.len == 0 && readable.len == 0 && remaining.len == 0);
    assert(disabled.commit_write(0) && disabled.discard_front(0));
    assert(!disabled.commit_write(1) && !disabled.discard_front(1));
}

fn main() {
    var buffer = circular_buffer::make<i64>(3);
    assert(buffer.capacity() == 3);
    expect(buffer, []);
    buffer.push_back(1);
    buffer.push_back(2);
    buffer.push_back(3);
    buffer.push_back(4);
    expect(buffer, [2, 3, 4]);
    buffer.push_front(5);
    expect(buffer, [5, 2, 3]);

    let front, have_front = buffer.pop_front();
    let back, have_back = buffer.pop_back();
    assert(have_front && front == 5 && have_back && back == 3);
    buffer.push_back(6);
    buffer.push_back(7);
    expect(buffer, [2, 6, 7]);
    buffer.clear();
    expect(buffer, []);
    assert(buffer.capacity() == 3);
    let _, empty_front = buffer.pop_front();
    let _, empty_back = buffer.pop_back();
    assert(!empty_front && !empty_back);
    buffer.push_front(8);
    expect(buffer, [8]);

    var zero = circular_buffer::make<i64>(0);
    zero.push_front(1);
    zero.push_back(2);
    expect(zero, []);
    assert(zero.capacity() == 0);

    var single = circular_buffer::make<i64>(1);
    single.push_back(1);
    single.push_back(2);
    expect(single, [2]);
    single.push_front(3);
    let only, present = single.pop_back();
    assert(present && only == 3);
    expect(single, []);

    var samples = circular_buffer::make<Sample>(1);
    samples.push_back(Sample { tick: 7, reading: 1.5 });
    let sample, found = samples.get(0);
    samples.push_back(Sample { tick: 8, reading: 2.5 });
    assert(found && sample.tick == 7 && sample.reading == 1.5);

    optional_references();
    rolling_history();
    history_without_default();
    streaming_queue();
    print("circular buffer ok");
}
