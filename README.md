# Kestrel

Kestrel is a high-frequency trading research stack I'm building from scratch in C++20. The end goal: replay a full day of Nasdaq TotalView-ITCH 5.0 market data, rebuild the order-by-order (L3) limit order book from it, and run market-making strategies against a deterministic simulated exchange that models feed latency, order latency and exact queue position.

I want it to report two things with the same level of rigour:

1. **How fast the system is**: the latency distribution of each component (p50, p99, p99.9, max), not just an average.
2. **How good the strategies are**: P&L under several fill models, with confidence intervals, not a single lucky number.

> **Status: early development.** What exists today is the build and test setup, the benchmark environment tooling, five design decision records, and a small "legacy" order book that I wrote before starting Kestrel properly. None of the ITCH decoder, the new book, the simulator or the strategies are written yet. This README only describes what's actually in the repo; results get added as each piece is built and measured.

---

## Contents

- [The big picture (planned)](#the-big-picture-planned)
- [What's built so far](#whats-built-so-far)
- [The legacy order book](#the-legacy-order-book)
- [Design decisions](#design-decisions)
- [Build, test and benchmark setup](#build-test-and-benchmark-setup)
- [Repository layout](#repository-layout)
- [Known gaps and limitations](#known-gaps-and-limitations)
- [What's next](#whats-next)

---

## The big picture (planned)

This is where the project is headed. Nothing in this diagram exists as code yet except the parts marked in the next section, but the design decisions in [`docs/decisions/`](docs/decisions/) are written against it, so it's worth showing up front.

```mermaid
flowchart LR
    ITCH[("ITCH 5.0<br/>day file")] --> DEC["ITCH decoder<br/>(M1)"]
    DEC -->|"32-byte events"| BOOK["L3 order book"]
    DEC -->|"32-byte events"| STORE[("Event store<br/>(mmap'd files)")]

    subgraph RUNTIME["Runtime (one thread, simulated time)"]
        direction LR
        BOOK -->|"after feed latency"| STRAT["Strategy<br/>on_market_event / on_order_update / on_timer"]
        STRAT -->|"place / cancel"| RISK["Risk gate<br/>(M8)"]
        RISK -->|"after order latency"| VENUE["Simulated venue<br/>(M5)<br/>queue position + fill model"]
        VENUE -->|"acks, fills, cancels"| STRAT
    end

    VENUE --> OUT["Output events<br/>(acks, fills, P&L marks)"]
    OUT --> HASH["Determinism hash<br/>(FNV-1a)"]
    OUT --> REPORT["P&L report<br/>+ confidence intervals"]
    RUNTIME -.->|"per-component timings"| LAT["Latency histograms<br/>p50 → p99.9"]
```

A few ideas hold the whole thing together:

- **One event record everywhere.** The decoder, book, venue, strategies, event store and logger all read and write the same fixed 32-byte record, so there are no converters between modules ([0001](docs/decisions/0001-event-record.md)).
- **Deterministic by construction.** Same data + same seed + same config gives byte-identical output, checked by hashing every output event ([0002](docs/decisions/0002-determinism.md)).
- **One strategy interface for every runtime.** The same strategy code runs in backtest (M5), in a generative simulator (M6) and in a live pipeline (M9). It only ever reacts to callbacks and can't reach out to clocks, files or sockets ([0003](docs/decisions/0003-strategy-interface.md)).

The milestone numbers (M1, M5, M6, M8, M9...) are the ones referenced in the decision records. Module-by-module plans will land in this README as each one starts.

---

## What's built so far

```mermaid
flowchart TB
    subgraph DONE["In the repo today"]
        LB["legacy_book<br/>(header-only library)"]
        T1["legacy_main_test<br/>(MatchingEngine smoke test)"]
        T2["price_level_test<br/>(5 GoogleTest cases)"]
        CM["CMake + presets<br/>debug / release / profile"]
        ENV["bench/env.sh + bench/mode.sh<br/>machine-state capture"]
        ADR["Decision records 0001–0005"]
    end
    subgraph TODO["Designed, not written"]
        D["ITCH decoder"]
        B["L3 book (kestrel::book)"]
        V["Simulated venue"]
        S["Strategy runtime"]
        R["Risk gate"]
        BR["bench/run_all.sh"]
    end
    LB --> T1
    LB --> T2
    CM --> T1
    CM --> T2
    ADR -.->|"specifies"| TODO
```

| Piece | Where | State |
|---|---|---|
| Legacy order book (types, matching engine, price level, event history) | `src/legacy_book/` | Working, but partial (see below) |
| Tests for it | `tests/legacy_book/`, `src/legacy_book/src/main.cpp` | 6 tests, all passing in Debug with ASan + UBSan |
| Build system | `CMakeLists.txt`, `CMakePresets.json` | Done |
| Benchmark environment capture | `bench/env.sh`, `bench/mode.sh`, `bench/ENVIRONMENT.md` | Done |
| Design decisions | `docs/decisions/0001`–`0005` | Accepted |
| Placeholders for future modules | `include/`, `src/`, `tests/`, `python/`, `experiments/`, `docs/postmortems/` | Empty (`.gitkeep`) |

---

## The legacy order book

Before Kestrel had a plan, I wrote a small order book to learn the basics. It's pulled into this repo with `git subtree` under `src/legacy_book/`, and it's the only real trading code here right now. It lives in namespace `OrderBook` and keeps its original style; new code will follow the conventions in [0004](docs/decisions/0004-language-and-tooling.md).

It's not the book Kestrel will use. It uses `std::chrono::system_clock`, unsigned 64-bit prices and a `std::variant` event type, all of which the decision records move away from. I've kept it because it's tested, it's a useful baseline, and it shows where the new design came from.

### How the pieces relate

```mermaid
classDiagram
    class MatchingEngine {
        -unordered_set~OrderId~ attempted_order_ids
        -uint64 next_sequence_number
        -EventHistory event_history
        +SubmitOrder(OrderRequest) SubmissionResult
        +GetEventHistory() EventHistory
        -CreateEventMetadata() EventMetadata
        -RecordAcceptedSubmission(OrderRequest)
        -RecordRejectedSubmission(OrderRequest, RejectionReason)
    }
    class EventHistory {
        -vector~Event~ events
        +Append(Event)
        +GetEvents() vector~Event~
    }
    class PriceLevel {
        -orders : vector of optional Order
        -size_t head_index
        -size_t active_order_count
        +AppendOrder(Order) size_t
        +GetOldestOrder() optional~RestingOrderSnapshot~
        +ApplyFillToOldestOrder(Quantity) FillResult
    }
    class Order {
        -OrderId order_id
        -Price price
        -Quantity initial_quantity
        -Quantity remaining_quantity
        -Side side
        +ApplyFill(Quantity) bool
    }
    class OrderRequest {
        +OrderId order_id
        +Side side
        +Price price
        +Quantity requested_quantity
    }
    class EventMetadata {
        -time_point event_timestamp
        -uint64 event_sequence_number
    }
    class Event {
        <<variant>>
        AcceptedSubmissionEvent
        RejectedSubmissionEvent
        TradeExecutionEvent
        CancellationEvent
    }

    MatchingEngine *-- EventHistory
    MatchingEngine ..> OrderRequest : validates
    EventHistory o-- Event
    Event ..> EventMetadata : each carries
    PriceLevel o-- Order : FIFO queue
```

`MatchingEngine` and `PriceLevel` don't talk to each other yet. The engine validates and records submissions; the price level manages a FIFO queue of resting orders and applies fills. Wiring them together (an actual book with bid and ask sides) is the part that never got written, and that's the job the new Kestrel book will take over.

### Core types (`types.hpp`)

- `OrderId`, `Price`, `Quantity` are all `std::uint64_t`.
- `Side` is `Buy` or `Sell`.
- `Order` holds its initial and remaining quantity. `ApplyFill(q)` succeeds only if `0 < q <= remaining`, and otherwise leaves the order untouched and returns `false`.
- Every recorded event carries `EventMetadata`: a wall-clock timestamp and a sequence number that starts at 1 and goes up by one per event.
- `Event` is a `std::variant` of four event structs. Only the accepted and rejected submission events are produced today; `TradeExecutionEvent` and `CancellationEvent` are defined but nothing emits them yet.

### Submitting an order (`matching_engine.hpp`)

`SubmitOrder` runs the request through four checks, in this order, and stops at the first failure. Every outcome, good or bad, is appended to the event history.

```mermaid
flowchart TD
    A(["SubmitOrder(request)"]) --> B{"Has this order ID<br/>ever been attempted?"}
    B -- Yes --> R1["Record rejection:<br/>DuplicateOrderId"] --> X1(["return DuplicateOrderId"])
    B -- No --> C["Reserve the ID permanently<br/>(even if a later check fails)"]
    C --> D{"price == 0?"}
    D -- Yes --> R2["Record rejection:<br/>InvalidPrice"] --> X2(["return InvalidPrice"])
    D -- No --> E{"quantity == 0?"}
    E -- Yes --> R3["Record rejection:<br/>InvalidQuantity"] --> X3(["return InvalidQuantity"])
    E -- No --> F{"side is Buy or Sell?"}
    F -- No --> R4["Record rejection:<br/>InvalidSide"] --> X4(["return InvalidSide"])
    F -- Yes --> G["Record AcceptedSubmissionEvent"] --> OK(["return Accepted"])

    style X1 stroke:#d33
    style X2 stroke:#d33
    style X3 stroke:#d33
    style X4 stroke:#d33
    style OK stroke:#2a2
```

The detail worth noticing is that the order ID is reserved *before* the other checks. So if order 102 is rejected for a zero price, a corrected resubmission of 102 is rejected as a duplicate. That's deliberate, and the smoke test in `main.cpp` checks exactly this case: four requests come back as `Accepted`, `InvalidPrice`, `DuplicateOrderId`, `DuplicateOrderId`, with four events recorded and sequence numbers 1 to 4.

(The original hand-drawn version of this chart is in [`src/legacy_book/resources/SubmitOrderFlow.png`](src/legacy_book/resources/SubmitOrderFlow.png).)

### Resting orders and fills (`price_level.hpp`)

A `PriceLevel` is the queue of orders sitting at one price. Orders go in at the back and fills come off the front, so it's strict price-time (FIFO) priority within the level.

Internally it's a `std::vector<std::optional<Order>>` plus a `head_index`. When an order is fully filled its slot is reset to empty rather than erased, and `GetOldestOrder()` walks `head_index` forward past empty slots. That keeps each fill cheap (no shifting the vector) and keeps the index returned by `AppendOrder` stable.

```mermaid
flowchart TD
    A(["ApplyFillToOldestOrder(q)"]) --> B["GetOldestOrder():<br/>skip empty slots from head_index"]
    B --> C{"Any active order?"}
    C -- No --> N(["NoActiveOrder"])
    C -- Yes --> D["order.ApplyFill(q)"]
    D --> E{"0 < q ≤ remaining?"}
    E -- No --> I(["InvalidFill<br/>(order unchanged)"])
    E -- Yes --> F{"remaining == 0 now?"}
    F -- No --> P(["PartiallyFilled"])
    F -- Yes --> G["Reset slot to empty,<br/>active_order_count − 1"] --> FF(["FullyFilled + order id"])
```

Here's what a fill looks like over time, using two orders at the same price:

```mermaid
sequenceDiagram
    participant C as Caller
    participant L as PriceLevel
    participant O1 as Order 1 (5 shares)
    participant O2 as Order 2 (5 shares)

    C->>L: AppendOrder(Order 1)
    C->>L: AppendOrder(Order 2)
    C->>L: ApplyFillToOldestOrder(5)
    L->>L: head_index → slot 0
    L->>O1: ApplyFill(5)
    O1-->>L: true, remaining = 0
    L->>L: reset slot 0, active count = 1
    L-->>C: FullyFilled, id = 1
    C->>L: GetOldestOrder()
    L->>L: slot 0 empty → head_index = 1
    L-->>C: {id 2, remaining 5}
```

### What the tests cover

| Test | What it checks |
|---|---|
| `legacy_main_test` | Validation order in `SubmitOrder`, ID reservation on rejection, event count, event types, rejection reason, sequence numbers |
| `PriceLevelTest.FillSequence` | 10 shares filled 4 then 6: partial, then full with the right id, then the level is empty and further fills report `NoActiveOrder` |
| `PriceLevelTest.FifoOrder` | The first order in is the first one filled; the second becomes the oldest afterwards |
| `PriceLevelTest.ZeroFill` | A fill of 0 is rejected and the order is unchanged |
| `PriceLevelTest.OverFill` | A fill bigger than the remaining quantity is rejected and the order is unchanged |
| `PriceLevelTest.NoFill` | Filling an empty level reports `NoActiveOrder` |

---

## Design decisions

The decisions that shape the real system are written up as short records in [`docs/decisions/`](docs/decisions/). Each one says what was decided, why, and what was rejected. Here's the short version.

### 0001: One 32-byte event record for all modules

Every module reads and writes the same fixed record. Two of them fit in one 64-byte cache line, and since it's trivially copyable it can be pushed through queues, `mmap`'d and hashed byte-for-byte.

```
 byte  0                8                16       20       24     26  27  28          32
       ┌────────────────┬────────────────┬────────┬────────┬──────┬───┬───┬───────────┐
       │   timestamp    │    order_id    │ price  │ shares │locate│typ│sid│ reserved  │
       │    uint64      │    uint64      │ int32  │ uint32 │uint16│ u8│ u8│ 4 × u8 = 0│
       └────────────────┴────────────────┴────────┴────────┴──────┴───┴───┴───────────┘
         ns since         ITCH order       1/10000   quantity  ITCH  Add/  Buy/  always
         midnight         reference        dollar             stock  Exec/ Sell  zeroed
                                                               id    Del..
```

The choices I care most about:

- **Prices are signed integers in ITCH units**, never floats. Floats can't store most decimals exactly, so two "equal" prices could compare unequal and create ghost price levels.
- **Padding is explicit and always zero**, because leftover junk in padding would make identical events hash differently and break the determinism check.
- **An ITCH Replace (`U`) becomes Delete(old id) + Add(new id).** That's what really happens at the exchange (the order loses its queue spot), and it keeps the record at 32 bytes instead of 36. The decoder fills in the side for the new Add from its own order-id → side map, so every event can be read on its own.

```mermaid
flowchart LR
    U["ITCH Replace (U)<br/>old_id → new_id,<br/>new price, new shares"] --> DEC{"Decoder"}
    MAP[("order_id → side<br/>map")] <--> DEC
    DEC --> D1["Event: Delete<br/>order_id = old_id"]
    DEC --> A1["Event: Add<br/>order_id = new_id<br/>side = looked up"]
```

### 0002: Determinism by construction

Same data + same seed + same config must give byte-identical output. The rules that make that true:

- Simulation code never reads a real clock. Time comes only from event timestamps plus modelled latencies.
- All pending events sit in one queue ordered by `(timestamp, sequence number)`.
- On a timestamp tie, exchange events go before our own orders. That's the pessimistic choice: we never jump ahead of real flow.
- One `master_seed`; each component gets its own `std::mt19937_64` seeded from `(master_seed, component name)`, so a new random draw in one place doesn't shift anyone else's numbers. Distributions are hand-written because `std::uniform_*_distribution` can differ between libstdc++ and libc++.
- Nothing depends on pointer values, and unordered containers are never iterated to make a decision.
- One thread per run. Parallelism only across independent runs.
- Money is `int64` in ITCH price units × shares. `-ffast-math` is banned.
- Every output event goes into an FNV-1a hash. CI runs the same config twice and compares hashes, plus a saved "golden" hash.

```mermaid
flowchart TD
    Q[("Event queue<br/>ordered by (timestamp, seq)")] --> POP["Pop next event"]
    POP --> TIE{"Same timestamp as<br/>another pending event?"}
    TIE -- "Yes" --> RULE["Exchange (ITCH) event first,<br/>then our own order arrivals"]
    TIE -- "No" --> PROC
    RULE --> PROC["Process event<br/>(sim clock = event timestamp)"]
    PROC --> SCHED["Schedule follow-ups<br/>at now + modelled latency,<br/>next seq number"]
    SCHED --> Q
    PROC --> OUT["Output event"] --> H["FNV-1a hash"]
    H --> CMP{"Run 1 hash ==<br/>Run 2 hash ==<br/>golden?"}
```

### 0003: One strategy interface, every runtime

A strategy is a class with exactly three callbacks, called by the runtime on a single thread:

| Callback | Called when | Gets |
|---|---|---|
| `on_market_event` | A market event becomes visible (after feed latency) | The event + a read-only view of the book |
| `on_order_update` | One of our orders is acked, rejected, filled (partly) or cancelled | The update record |
| `on_timer` | A timer the strategy asked for fires | The current time |

Everything the strategy can *do* goes through a context object: read the time, place an order, cancel an order, set a timer. Every order passes through the risk gate inside that context, in every runtime. No allocation inside callbacks once a run has started. Because the strategy only ever sees what the runtime hands it, look-ahead bias is impossible by construction.

```mermaid
sequenceDiagram
    participant RT as Runtime (backtest / sim / live)
    participant S as Strategy
    participant CTX as Context
    participant RG as Risk gate
    participant V as Venue

    RT->>S: on_market_event(event, book view)
    S->>CTX: place_order(...)
    CTX->>RG: check limits
    RG-->>CTX: ok
    CTX->>V: order (after order latency)
    V-->>RT: ack / fill
    RT->>S: on_order_update(fill)
    S->>CTX: set_timer(t)
    RT->>S: on_timer(now)
```

### 0004: Language split and tooling

- C++20 for everything on the hot path. Python 3 only for research and RL, calling C++ through pybind11. No Rust.
- CMake + Ninja with presets. clang is the main compiler; gcc must build too. Both with `-Wall -Wextra -Werror`.
- GoogleTest for tests, Google Benchmark for micro-benchmarks, HdrHistogram for latency distributions.
- clang-format (LLVM base, 4-space indent). Namespace `kestrel::<module>`, PascalCase types, snake_case functions and variables, private members end in `_`.
- ThreadSanitizer on all concurrency tests from M4 onwards.

### 0005: A module isn't done until it has tests, a benchmark and a README section

Every module `<m>` needs code in `src/<m>/` and `include/kestrel/<m>/`, tests in `tests/<m>/` passing in Debug (sanitizers on) and Release, a benchmark in `bench/<m>/` that writes raw results to `bench/results/<m>/`, and a section in this README with a results table (p50/p99/p99.9/max, sample count, environment id). Numbers in the README are only ever copied from `bench/results/`, never typed by hand.

```mermaid
flowchart LR
    C["Code<br/>src/m, include/kestrel/m"] --> T["Tests<br/>tests/m<br/>Debug + Release"]
    T --> BM["Benchmark<br/>bench/m"]
    BM --> RA["bench/run_all.sh"]
    RA --> RES[("bench/results/m")]
    RES --> RM["README section<br/>p50 / p99 / p99.9 / max<br/>+ env id"]
    RM --> DONE(["Module done"])
```

---

## Build, test and benchmark setup

### Requirements

- CMake ≥ 3.25 and Ninja
- clang++ (the presets use clang; gcc is expected to build too)
- GoogleTest, installed so that `find_package(GTest)` finds it

### Build and run the tests

```bash
cmake --preset debug          # configure into build/debug
cmake --build --preset debug  # build
ctest --preset debug          # run all tests, output shown on failure
```

Swap `debug` for `release` or `profile` as needed. `compile_commands.json` is written for clangd.

| Preset | Build dir | What it sets |
|---|---|---|
| `debug` | `build/debug` | `CMAKE_BUILD_TYPE=Debug`, `-fsanitize=address,undefined -fno-omit-frame-pointer` |
| `release` | `build/release` | `CMAKE_BUILD_TYPE=Release`, `-march=native` |
| `profile` | `build/profile` | `CMAKE_BUILD_TYPE=Profile`, `-fno-omit-frame-pointer` |

How the CMake targets fit together:

```mermaid
flowchart TB
    W["kestrel_warnings<br/>(INTERFACE)<br/>-Wall -Wextra -Werror"]
    LB["legacy_book<br/>(INTERFACE, header-only)<br/>src/legacy_book/include"]
    GT["GTest::gtest_main"]
    M["legacy_main_test<br/>(executable)"]
    P["price_level_test<br/>(executable)"]
    CT{{"CTest"}}

    LB --> M
    W --> M
    LB --> P
    W --> P
    GT --> P
    M -->|"add_test"| CT
    P -->|"gtest_discover_tests"| CT
```

### Benchmark environment

Latency numbers mean nothing without knowing the machine state they came from, so there are two small scripts for that.

- **`bench/mode.sh`** puts the machine into a steady state for benchmarking: `performance` CPU governor, turbo off, `performance` power profile, and `perf_event_paranoid=1` so `perf` works without root. It needs `sudo`. Run it with `bash bench/mode.sh`.
- **`bench/env.sh`** records the current state (CPU, microcode, kernel, governor, turbo, SMT, power profile, perf paranoia, clang and gcc versions, Release flags) into [`bench/ENVIRONMENT.md`](bench/ENVIRONMENT.md). It hashes that table into a short **environment id**, and also notes the git commit and whether the tree had uncommitted changes. Every future results table will quote this id, so you can tell which numbers are comparable.

```mermaid
flowchart LR
    MODE["bench/mode.sh<br/>(sudo)"] -->|"governor, turbo,<br/>power profile, perf"| MACHINE[("Machine state")]
    MACHINE --> ENV["bench/env.sh"]
    CACHE[("build/release/<br/>CMakeCache.txt")] -->|"Release flags"| ENV
    GIT[("git HEAD<br/>+ dirty?")] --> ENV
    ENV --> SHA["sha256 of the table<br/>→ 8-char env id"]
    SHA --> MD["bench/ENVIRONMENT.md"]
```

The current environment is id **97c03cc5**: an Intel Core i5-13420H on a CachyOS kernel, turbo off, performance governor, clang 23 and gcc 16. The full table is in [`bench/ENVIRONMENT.md`](bench/ENVIRONMENT.md). There are no benchmarks to run against it yet; `bench/run_all.sh`, which will tie all of this together, comes with the first real module.

---

## Repository layout

```
kestrel/
├── CMakeLists.txt             build targets and tests
├── CMakePresets.json          debug / release / profile presets
├── README.md
├── bench/
│   ├── ENVIRONMENT.md         generated: machine state + environment id
│   ├── env.sh                 writes ENVIRONMENT.md
│   └── mode.sh                puts the machine into benchmark mode (sudo)
├── docs/
│   ├── decisions/             design decision records 0001–0005
│   └── postmortems/           (empty for now)
├── experiments/               (empty for now)
├── include/                   (empty: future public headers, include/kestrel/<m>/)
├── python/                    (empty: future research / RL code)
├── src/
│   └── legacy_book/           the pre-Kestrel order book (git subtree)
│       ├── include/           types, matching engine, price level, event history
│       ├── resources/         original flow diagrams (PNG)
│       └── src/main.cpp       MatchingEngine smoke test
└── tests/
    └── legacy_book/
        └── price_level_test.cpp
```

---

## Known gaps and limitations

I'd rather list these openly than have someone find them.

- **There's no order book yet, only pieces.** `MatchingEngine` validates and records orders but never builds an `Order` or puts it on a `PriceLevel`, and there's no bid/ask structure or crossing logic. `TradeExecutionEvent` and `CancellationEvent` are defined but never produced.
- **`PriceLevel` never reclaims space.** Filled orders leave empty slots behind and the vector only grows. There's also no way to cancel an order in the middle of the queue yet.
- **The `InvalidSide` check can't really fire** through normal code, since `Side` is an `enum class` with only `Buy` and `Sell`. It'd take a cast to hit it.
- **The legacy code breaks some of the new rules on purpose:** it stamps events with `system_clock` (banned in simulation by 0002), uses unsigned prices (0001 says signed), and uses `std::variant` events instead of the 32-byte record. The new modules will be written to the decision records from the start.
- **No benchmarks exist yet**, so there are no latency or P&L numbers anywhere in this README. That's intentional (see 0005).

---

## What's next

The next step is **M1, the ITCH 5.0 decoder**: parse a full day file into the 32-byte event record from 0001, including the Replace → Delete + Add split and the order-id → side map, and measure what that map costs. After that comes the new L3 book under `kestrel::book`, built to the determinism rules, with its own tests, benchmark and section here.
