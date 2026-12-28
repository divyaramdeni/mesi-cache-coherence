# MESI Cache Coherence Controller: RTL Design and Verification

Memory is slow, so each core keeps copies of data in its own fast cache. If core 0 changes its copy of X from 5 to 9, core 1 may still see 5. Our hardware must prevent that. This is called cache coherence, and MESI is the set of rules we use.

**MESI** is a coherence protocol that gives every cache line one of four states:

| State | Only copy? | Matches memory? | Meaning |
|---|---|---|---|
| **M** Modified | Yes | No | This cache changed the line |
| **E** Exclusive | Yes | Yes | Only this cache has the line |
| **S** Shared | Maybe not | Yes | Other caches may have it too |
| **I** Invalid | - | - | No usable copy |

## About this project

This started as a team project. I rebuilt it step by step in this repository,
using the team's code as a reference.

## How it was built, stage by stage

### Stage 1: Tools

| Tool | Its job |
|---|---|
| Icarus Verilog | Runs our hardware code on the computer, without a real chip |
| cocotb | Lets Python send inputs to the hardware and read its outputs |
| git | Saves a snapshot after each stage |

### Stage 2: The names (mesi_pkg.sv)

Hardware only understands numbers, so this file gives them names.

| State | No. | Meaning |
|---|---|---|
| I | 0 | I don't have a usable copy |
| S | 1 | I have it, and others may too |
| E | 2 | Only I have it, and it matches memory |
| M | 3 | Only I have it, and I changed it |

| Command | No. | Meaning |
|---|---|---|
| RD | 0 | I want to read this line |
| RDX | 1 | I want to write it, but I don't have it |
| UPGR | 2 | I have it in S and want to write, so drop your copies |
| WB | 3 | Save my modified line to memory |

### Stage 3: The cache (mesi_l1.sv)

Think of the cache as 8 lockers. Each one holds a 16-byte line, a label (tag) and a state.

Finding data. The address says where to look:

| Address | Tag (label) | Set (locker) | Word |
|---|---|---|---|
| 100 | 2 | 0 | 0 |
| 104 | 2 | 0 | 1 |
| 180 | 3 | 0 | 0 |

100 and 180 need the same locker, so only one of them can stay.

Handling a request. The cache moves through three steps:

1. IDLE: wait for the core to ask for something.
2. LOOKUP: open the locker, then check the label and state.
3. MISS: if it can't finish alone, ask the bus and wait.

What it decides:

| Request | Our line | Result |
|---|---|---|
| Load | S, E or M | Hit: answer immediately |
| Store | E or M | Hit: write it, and the state becomes M |
| Store | S | Ask for UPGR |
| Load | Not here | Ask for RD |
| Store | Not here | Ask for RDX |
| Either | Locker holds a different M line | WB first, then RD or RDX |

When the bus replies, the new line is saved as M for a store. For a load, it's S if another cache has it, or E if nobody does.

Snooping. The cache also listens to the other cores:

| Another core wants to | Our line becomes |
|---|---|
| Read it | S |
| Write it | I |

### Stage 4: The bus (mesi_bus.sv)

The bus is one shared road, so only one request can travel at a time.

Whose turn? It uses round robin: core 0, 1, 2, 3, then 0 again. Cores that aren't asking are skipped.

What happens to a request:

1. Pick a core and remember its request.
2. Ask the other caches, "do you have this line?"
3. If one does, it sends the data. If none do, read memory.
4. If a modified line is now being shared, save it to memory too.
5. Tell the core "done".

UPGR skips steps 3 and 4 because the core already has the data. WB goes straight to memory.

### Stage 5: Connecting it (mesi_top.sv)

This file is only wiring. It makes one cache per core and joins them to the bus. Here's the whole design working:

| Action | Core 0 | Core 1 | What happened |
|---|---|---|---|
| Core 0 loads X | E | I | RD: nobody has it, so it comes from memory |
| Core 0 stores 11 | M | I | Hit in E, so the bus isn't needed |
| Core 1 loads X | S | S | RD: core 0 sends 11, and memory is updated |
| Core 1 stores 22 | I | M | UPGR: core 0 drops its old copy |
| Core 0 loads X | S | S | RD: core 1 sends 22 |

The design is finished here. The remaining stages prove that it's correct.

### Stage 6: Memory and rule checkers (tb_top.sv)

| Part | Its job |
|---|---|
| Memory model | Pretends to be main memory, 6 cycles per access |
| SWMR checker | If one cache has a line in M or E, no other cache may have it |
| Upgrade checker | An UPGR may only finish if that core still has the line in S |

SWMR means Single Writer, Multiple Readers. It's the most important rule in the project.

### Stage 7: The Python environment (env.py)

Driver: acts like the cores. It sends loads and stores, then waits for answers.

Scoreboard: keeps its own simple, correct memory:

1. Core 0 stores 11, so the scoreboard writes down 11.
2. Core 1 loads and gets 11. It matches, so that's fine.
3. If core 1 had got 5, the test would fail and show both values.

Coverage: a checklist of 20 situations. Our first 2,000 accesses passed but reached only 15 of them, and no write-back was ever tested. We added more traffic and reached 20.

### Stage 8: The tests (test_mesi.py)

| Directed test (exact steps) | What it checks |
|---|---|
| State transitions | Correct states after every step |
| Exclusive snoops | E becomes S or I correctly |
| Write-back | Changed data isn't lost |
| Upgrade race | Two stores at the same time both survive |

| Random test | What it stresses |
|---|---|
| High contention | Everyone uses the same 2 lines |
| False sharing | Different words in the same line |
| Evictions | Lines keep replacing each other |
| Wide | Many addresses, with pauses |

The upgrade race, step by step: both cores have S and ask for UPGR. Core 0 wins, so core 1's copy becomes I while it waits. Core 1's request then changes to RDX, so it gets the new data before writing.

### Stage 9: Regression (run.py)

One command runs all the tests with 5 different random seeds, on 2 cores and on 4 cores. Result: 10/10 runs passed, with 197,964 accesses checked.

### Stage 10: Planting bugs

We broke the design on purpose to see if the tests would notice:

| Bug | What we broke | How it was first caught |
|---|---|---|
| 1 | Owner keeps M or E after another core reads | SWMR checker |
| 2 | Upgrade doesn't remove other copies | SWMR checker |
| 3 | Memory isn't updated when M becomes S | Scoreboard |
| 4 | Cache takes E when others have the line | SWMR checker |
| 5 | Upgrade race protection removed | Upgrade checker |
| 6 | Hit doesn't wait for a snoop | SWMR checker |
| 7 | Modified line thrown away | State change check |
| 8 | Old memory data used | Scoreboard |

Result: 8/8 caught.

## Features

**Design**
- Private L1 data cache for each core: direct-mapped, write-back, 16-byte lines
- Full MESI protocol with four bus commands: RD, RDX, UPGR and WB
- Atomic snooping bus with round-robin arbitration
- Cache-to-cache transfer, which avoids slow memory reads
- Safe handling of the upgrade race and cancelled write-backs
- Byte-level stores

**Verification**
- Scoreboard with a golden memory that checks every load
- Checkers for SWMR, upgrades, illegal state changes and deadlock
- 4 directed and 4 constrained-random tests
- 20 functional coverage bins
- Fault injection with 8 planted bugs
- One-command regression on 2 and 4 cores

## System architecture

```
   +--------+      +--------+            +--------+
   | Core 0 |      | Core 1 |    ...     | Core N |     driven by cocotb
   +---+----+      +---+----+            +---+----+
       |               |                     |
   +---+----+      +---+----+            +---+----+
   |   L1   |      |   L1   |            |   L1   |     mesi_l1.sv
   |  MESI  |      |  MESI  |            |  MESI  |
   +---+----+      +---+----+            +---+----+
       |               |                     |
   ====+===============+=====================+=====    mesi_bus.sv
          Snooping bus, round-robin arbiter
   ========================+=======================
                           |
                    +------+------+
                    |   Memory    |                    model in tb_top.sv
                    +-------------+
```

### Bus commands

| Command | Sent when | What other caches do |
|---|---|---|
| RD | Load miss | M or E becomes S, and an M line also updates memory |
| RDX | Store miss | Drop their copies (I) |
| UPGR | Store to a Shared line | Drop their copies (I), no data is moved |
| WB | A Modified line is replaced | Nothing |

### Address format (8 sets)

| Bits | 31-7 | 6-4 | 3-2 | 1-0 |
|---|---|---|---|---|
| Field | Tag | Set | Word | Byte |

## Verification architecture

```
  Tests --> Driver --> Design (caches + bus) --> Scoreboard (golden memory)
                             |
                             +--> SWMR and upgrade checkers
                             +--> Functional coverage
```

**SWMR** (Single Writer, Multiple Readers) is the main coherence rule: if one
cache holds a line in M or E, no other cache may hold it. It is checked in every
clock cycle.

## Configuration

### Hardware parameters

| Parameter | Default | Meaning |
|---|---|---|
| `N` | 2 | Number of cores (tested with 2 and 4) |
| `SETS` | 8 | Lines in each cache (the testbench expects 8) |
| `LINE_W` | 128 | Line size in bits (fixed) |
| `MEM_LAT` | 6 | Memory delay in cycles |


## Scenario coverage

### Tests

| Test | Scenario |
|---|---|
| `directed_state_transitions` | Correct MESI state after each step |
| `directed_exclusive_snoops` | E to S, and E to I |
| `directed_writeback_reaches_memory` | Modified data survives after eviction |
| `directed_upgrade_race` | All cores store to one Shared line together |
| `random_high_contention` | All cores share 2 lines, 50% stores |
| `random_false_sharing` | Each core uses its own word in the same lines |
| `random_evictions` | 4 tags compete for each of 2 sets |
| `random_wide` | 512 words, with idle gaps |

### Functional coverage (seed 1, 2 cores)

| Bin | Hits | Bin | Hits |
|---|---|---|---|
| Fill I to S | 1,531 | Evict S | 853 |
| Fill I to E | 2,599 | Evict E | 2,038 |
| Fill I to M | 3,668 | Bus RD | 4,132 |
| Local E to M | 150 | Bus RDX | 3,668 |
| Local S to M | 1,082 | Bus UPGR | 1,082 |
| M to S | 1,236 | Bus WB | 2,143 |
| E to S | 281 | Another cache had the line | 4,258 |
| M to I | 3,664 | Upgrade became RDX | 47 |
| E to I | 130 | Write-back cancelled | 1 |
| S to I | 1,074 | All cores waiting (cycles) | 50,993 |

## Results

| Metric | 2 cores | 4 cores |
|---|---|---|
| Regression runs passed | 5/5 | 5/5 |
| Slowest access | 36 cycles | 70 cycles |

| Overall | Result |
|---|---|
| Accesses checked | 197,964 |
| Functional coverage | 20/20 bins |
| Planted bugs caught | 8/8 |

## Project structure

```
rtl/mesi_pkg.sv     State and bus command names
rtl/mesi_l1.sv      L1 cache and MESI logic
rtl/mesi_bus.sv     Arbiter and bus sequence
rtl/mesi_top.sv     Connects the caches and the bus
tb/tb_top.sv        Memory model and rule checkers
tb/env.py           Driver, scoreboard and coverage
tb/test_mesi.py     Directed and random tests
run.py              Simulation, regression and fault injection
```

## How to run

Tested on Ubuntu 24.04 with Icarus Verilog 12.0 and cocotb 2.1.0.

```bash
sudo apt install iverilog gtkwave python3-venv
python3 -m venv .venv && source .venv/bin/activate
pip install cocotb==2.1.0

python3 run.py sim             # all tests once, 2 cores
python3 run.py sim --cores 4   # 4 cores
python3 run.py sim --waves     # also write mesi.fst
python3 run.py regress         # 2 and 4 cores, 5 seeds each
python3 run.py bugs            # fault injection
```

## Limitations and future work

- Each core has one access at a time, and the bus handles one request at a time
- No L2 cache and no atomic instructions
- Every miss goes to all caches, so larger systems would need a directory
- Possible next step: add the Owned state (MOESI)
