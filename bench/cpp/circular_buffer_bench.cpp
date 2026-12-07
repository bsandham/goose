#include <boost/circular_buffer.hpp>
#include <boost/version.hpp>

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdint>
#include <deque>
#include <iostream>
#include <numeric>
#include <stdexcept>
#include <string>
#include <string_view>
#include <vector>

using Value = std::int64_t;
extern "C" Value ring_read_sample(const Value* first, const Value* second,
                                  const Value* third, const Value* fourth, Value index);

class BoundedDeque {
    std::deque<Value> items;
    std::size_t capacity;

public:
    explicit BoundedDeque(std::size_t capacity) : capacity(capacity) {}

    void push_back(Value value) {
        if (items.size() == capacity) items.pop_front();
        items.push_back(value);
    }
    Value front() const { return items.front(); }
    void pop_front() { items.pop_front(); }
    std::size_t size() const { return items.size(); }
    const Value& at(std::size_t index) const { return items.at(index); }
    Value sum() const { return std::accumulate(items.begin(), items.end(), Value{0}); }
    Value stream_batch(const Value* source, std::size_t n) {
        auto end = items.begin() + n;
        auto consumed = std::accumulate(items.begin(), end, Value{0});
        items.erase(items.begin(), end);
        items.insert(items.end(), source, source + n);
        return consumed;
    }
};

class VectorRing {
    std::vector<Value> items;
    std::size_t head = 0;
    std::size_t count = 0;

    std::size_t slot(std::size_t offset) const {
        auto index = head + offset;
        return index < items.size() ? index : index - items.size();
    }

public:
    explicit VectorRing(std::size_t capacity) : items(capacity) {}

    void push_back(Value value) {
        items[slot(count)] = value;
        if (count == items.size()) head = slot(1);
        else ++count;
    }
    Value front() const { return items[head]; }
    void pop_front() {
        head = slot(1);
        --count;
    }
    std::size_t size() const { return count; }
    const Value& at(std::size_t index) const {
        if (index >= count) throw std::out_of_range("ring index");
        return items[slot(index)];
    }
    Value sum_prefix(std::size_t n) const {
        auto first = std::min(n, items.size() - head);
        auto sum = std::accumulate(items.data() + head, items.data() + head + first, Value{0});
        return std::accumulate(items.data(), items.data() + (n - first), sum);
    }
    Value sum() const { return sum_prefix(count); }
    Value stream_batch(const Value* source, std::size_t n) {
        auto consumed = sum_prefix(n);
        auto tail = slot(count);
        head = slot(n);
        auto first = std::min(n, items.size() - tail);
        std::copy_n(source, first, items.data() + tail);
        if (first < n) std::copy_n(source + first, n - first, items.data());
        return consumed;
    }
};

struct BoostRing : boost::circular_buffer<Value> {
    using boost::circular_buffer<Value>::circular_buffer;

    Value sum_prefix(std::size_t n) const {
        auto [left, left_size] = array_one();
        auto first = std::min(n, left_size);
        auto sum = std::accumulate(left, left + first, Value{0});
        if (first == n) return sum;
        auto right = array_two().first;
        return std::accumulate(right, right + (n - first), sum);
    }
    Value sum() const { return sum_prefix(size()); }
    Value stream_batch(const Value* source, std::size_t n) {
        auto consumed = sum_prefix(n);
        erase_begin(n);
        insert(end(), source, source + n);
        return consumed;
    }
};

using Clock = std::chrono::steady_clock;

Value elapsed_ns(Clock::time_point start) {
    return std::chrono::duration_cast<std::chrono::nanoseconds>(Clock::now() - start).count();
}

template <class Ring>
void measure_sparse(std::size_t capacity, Value steps) {
    Value checksum = 0;
    auto start = Clock::now();
    for (Value i = 0; i < steps; ++i) {
        Ring ring(capacity);
        for (Value j = 0; j < 4; ++j) ring.push_back(i + j);
        checksum += ring_read_sample(&ring.at(0), &ring.at(1), &ring.at(2), &ring.at(3), i);
    }
    auto elapsed = elapsed_ns(start);
    std::cout << elapsed << ' ' << checksum << '\n';
}

template <class Ring>
void measure(int mode, std::size_t capacity, Value steps) {
    if (mode == 4 || mode == 5) {
        measure_sparse<Ring>(capacity, steps);
        return;
    }

    Value checksum = 0;
    Ring ring(capacity);
    auto initial = mode == 1 || mode == 6 ? capacity / 2 : capacity;
    for (std::size_t i = 0; i < initial; ++i) ring.push_back(i);
    std::array<Value, 512> inputs{};
    if (mode == 6) {
        for (std::size_t i = 0; i < inputs.size(); ++i) inputs[i] = i * 7;
    }
    auto start = Clock::now();
    if (mode == 0) {
        for (Value i = 0; i < steps; ++i) {
            ring.push_back(i + capacity);
            if ((i & 255) == 0) checksum += ring.at(i % capacity);
        }
    } else if (mode == 1) {
        for (Value i = 0; i < steps; ++i) {
            checksum += ring.front();
            ring.pop_front();
            ring.push_back(i + initial);
        }
    } else if (mode == 6) {
        for (Value i = 0; i < steps; ++i) checksum += ring.stream_batch(inputs.data() + (i & 255), 256);
    } else {
        for (Value i = 0; i < steps; ++i) {
            ring.push_back(i + capacity);
            if (mode == 2) {
                for (std::size_t j = 0; j < ring.size(); ++j) checksum += ring.at(j);
            } else {
                checksum += ring.sum();
            }
        }
    }
    auto elapsed = elapsed_ns(start);
    for (std::size_t i = 0; i < ring.size(); ++i) checksum += ring.at(i) * (i + 1);
    std::cout << elapsed << ' ' << checksum << '\n';
}

int main(int argc, const char* argv[]) {
    if (argc == 2 && std::string_view(argv[1]) == "--boost-version") {
        std::cout << BOOST_VERSION / 100000 << '.' << BOOST_VERSION / 100 % 1000
                  << '.' << BOOST_VERSION % 100 << '\n';
        return 0;
    }
    if (argc != 5) return 2;
    auto implementation = std::string_view(argv[1]);
    auto mode = std::stoi(argv[2]);
    auto capacity = std::stoll(argv[3]);
    auto steps = std::stoll(argv[4]);
    if (mode < 0 || mode > 6 || capacity < 4 || steps < 1 || (mode == 6 && capacity < 512)) return 2;
    if (implementation == "boost") measure<BoostRing>(mode, capacity, steps);
    else if (implementation == "deque") measure<BoundedDeque>(mode, capacity, steps);
    else if (implementation == "vector") measure<VectorRing>(mode, capacity, steps);
    else if (implementation == "boost-space" && (mode == 4 || mode == 5))
        measure_sparse<boost::circular_buffer_space_optimized<Value>>(capacity, steps);
    else return 2;
}
