# Kestrel

Kestrel is a trading research project I'm building from scratch in C++20.

The idea is simple to say and hard to do well: take a full day of real Nasdaq market data, rebuild the order book from it message by message, and then test market-making strategies against a simulated exchange that behaves like the real one, with delays and queue position included.

At the end I want two honest answers:

- **How fast is it?** Latency for each part of the system, including the slow worst cases, not just the average.
- **Does the strategy actually make money?** P&L under a few different assumptions about how orders get filled, with error bars.

**Where it stands:** very early. Right now the repo has the build setup, some benchmarking scripts, a handful of design notes, and a small order book I wrote before this project started. The real pieces (data decoder, new order book, simulator, strategies) haven't been written yet. I'll add results here as each one gets built.

---

## How it will fit together

```mermaid
flowchart LR
    A[("Nasdaq ITCH<br/>data file")] --> B["Decoder"]
    B --> C["Order book"]
    C --> D["Strategy"]
    D --> E["Risk checks"]
    E --> F["Simulated exchange"]
    F -->|"fills"| D
    F --> G["Results:<br/>P&L + latency"]
```

In words: the decoder reads the raw exchange feed, the order book keeps track of every resting order, the strategy reacts to what it sees, its orders go through risk checks, and the simulated exchange decides when (and whether) they get filled.

None of these boxes exist as code yet.

---

## What's here today

### A small starter order book

In `src/legacy_book/` there's an order book I wrote earlier to learn the basics. It isn't the one Kestrel will use, but it works and it's tested. It has two main parts that aren't connected to each other yet.

**The matching engine** checks every incoming order and keeps a log of what happened:

```mermaid
flowchart TD
    A(["New order"]) --> B{"Seen this ID before?"}
    B -- Yes --> X1["Reject: duplicate ID"]
    B -- No --> C{"Price is zero?"}
    C -- Yes --> X2["Reject: bad price"]
    C -- No --> D{"Quantity is zero?"}
    D -- Yes --> X3["Reject: bad quantity"]
    D -- No --> OK["Accept"]
```

One thing to note: an order ID gets used up even if the order is rejected. So if order 102 is rejected for a bad price, sending 102 again gets rejected as a duplicate. That's on purpose.

**The price level** is the queue of orders waiting at one price. First in, first filled. A fill can partly or completely use up the order at the front, and once an order is fully filled, the next one in line moves up.

### Tests

There are 6 tests, and they all pass. One checks the matching engine's accept/reject logic. The other five check the price level: partial fills, full fills, first-in-first-out order, and bad fills (zero, too big, or on an empty queue).

### Design notes

Before writing the real system I wrote down the big decisions in [`docs/decisions/`](docs/decisions/). The short version:

1. **One shared message format.** Every part of the system passes around the same small, fixed-size record (32 bytes), so nothing needs converting between parts. Prices are whole numbers, never decimals, so they always compare correctly.
2. **Same input, same output, every time.** The simulator never reads the real clock, randomness comes from a fixed seed, and everything runs on one thread. A test runs the same setup twice and checks the output matches exactly.
3. **Strategies only react.** A strategy gets told about market updates, its own fills, and timers, and that's it. It can't peek at future data, and the same strategy code will run in backtests and live.
4. **Tools:** C++ for anything speed-critical, Python only for research. CMake, clang, GoogleTest.
5. **A part isn't finished until it has tests, a benchmark, and a section in this README** with real numbers.

---

## Building and running

You'll need CMake 3.25+, Ninja, clang, and GoogleTest.

```bash
cmake --preset debug
cmake --build --preset debug
ctest --preset debug
```

The `debug` preset turns on memory and undefined-behaviour checks. There are also `release` and `profile` presets.

### Benchmark setup

Speed numbers only mean something if you know what machine they came from, so there are two scripts in `bench/`:

- `bash bench/mode.sh` puts the machine in a steady state for benchmarking (fixed CPU speed, turbo off). It needs sudo.
- `./bench/env.sh` writes down the machine's details in [`bench/ENVIRONMENT.md`](bench/ENVIRONMENT.md) and gives that setup a short ID, so results from different setups don't get mixed up.

---

## Folder guide

```
bench/            benchmark scripts and machine info
docs/decisions/   design notes
src/legacy_book/  the starter order book
tests/            tests
```

The other folders (`include/`, `python/`, `experiments/`) are empty placeholders for now.

---

## What's next

Next up is the decoder: reading a full day of Nasdaq data into the shared message format. After that comes the new order book.
