"""Directed and constrained-random coherence tests."""
import json
import os
import random
from collections import Counter

import cocotb

from env import COVER_BINS, Env, load, store

SEED = int(os.environ.get("SEED", "1"))
OPS = int(os.environ.get("OPS", "1500"))           # per core and random test
COV = Counter()
STATS = Counter()

A = 0x100


async def new_env(dut):
    env = Env(dut, COV)
    await env.start()
    return env


async def finish(env, addrs=()):
    """Drain, then read everything back from every core."""
    await env.drain()
    env.gap = lambda core: False
    for a in sorted(set(addrs) | set(env.golden)):
        for c in range(env.n):
            env.push(c, load(a))
    await env.drain()
    STATS["accesses"] += env.checked
    STATS["cycles"] += env.cycle
    STATS["max_latency"] = max(STATS["max_latency"], env.max_latency)


# ------------------------------------------------------------------- directed
@cocotb.test()
async def directed_state_transitions(dut):
    env = await new_env(dut)
    states = lambda a=A: env.state(0, a) + env.state(1, a)

    async def expect(core, op, want):
        await env.do(core, op)
        await env.step()
        assert states() == want, f"{op} on core {core}: got {states()}, expected {want}"

    await expect(0, load(A), "EI")
    await expect(0, store(A, 0x11), "MI")          # silent upgrade
    await expect(1, load(A), "SS")                 # M -> S with data transfer
    assert env.results[1][-1] == 0x11
    await expect(1, store(A, 0x22), "IM")          # upgrade invalidates core 0
    await expect(0, store(A + 4, 0x33), "MI")      # ownership transfer
    await expect(1, load(A), "SS")
    assert env.results[1][-1] == 0x22              # earlier word survived
    await expect(1, load(A + 0x80), "SI")          # same set: silent S eviction
    await finish(env)


@cocotb.test()
async def directed_exclusive_snoops(dut):
    env = await new_env(dut)
    await env.do(0, load(A))
    await env.do(1, load(A))                       # E -> S
    await env.step()
    assert env.state(0, A) + env.state(1, A) == "SS"
    await env.do(0, load(0x200))
    await env.do(1, store(0x200, 5))               # E -> I
    await env.step()
    assert env.state(0, 0x200) + env.state(1, 0x200) == "IM"
    await finish(env)


@cocotb.test()
async def directed_writeback_reaches_memory(dut):
    env = await new_env(dut)
    await env.do(0, store(A, 0xCAFE))
    await env.do(1, load(A))                       # M -> S must also update memory
    for c in range(2):
        await env.do(c, load(A + 0x80))            # evict both clean copies
    assert await env.do(0, load(A)) == 0xCAFE
    await finish(env)


@cocotb.test()
async def directed_upgrade_race(dut):
    """All cores share a line, then store to it at the same time."""
    env = await new_env(dut)
    for i in range(20):
        for c in range(env.n):
            await env.do(c, load(A))
        for c in range(env.n):
            env.push(c, store(A + 4 * (c % 4), i << 8 | c))
        await env.drain()
    await finish(env)
    assert COV["race.upgrade_became_rdx"] > 0


# --------------------------------------------------------------------- random
async def random_traffic(dut, addr_fn, store_pct, gap_pct, tag):
    env = await new_env(dut)
    rng = random.Random(f"{SEED}-{tag}")
    env.gap = lambda core: rng.randrange(100) < gap_pct
    for c in range(env.n):
        for _ in range(OPS):
            a = addr_fn(rng, c)
            if rng.randrange(100) < store_pct:
                strb = 0xF if rng.random() < 0.6 else rng.randrange(1, 16)
                env.push(c, store(a, rng.getrandbits(32), strb))
            else:
                env.push(c, load(a))
    await finish(env)


@cocotb.test()
async def random_high_contention(dut):
    # 2 lines shared by everybody
    await random_traffic(dut, lambda r, c: A + 4 * r.randrange(8), 50, 0, "contention")


@cocotb.test()
async def random_false_sharing(dut):
    # each core owns one word, all words sit in the same lines
    await random_traffic(dut, lambda r, c: A + 16 * r.randrange(4) + 4 * (c % 4), 60, 10, "false")


@cocotb.test()
async def random_evictions(dut):
    # 4 tags fighting for 2 sets
    await random_traffic(
        dut, lambda r, c: 0x80 * r.randrange(4) + 16 * r.randrange(2) + 4 * r.randrange(4),
        50, 10, "evict")


@cocotb.test()
async def random_wide(dut):
    await random_traffic(dut, lambda r, c: 4 * r.randrange(512), 40, 30, "wide")


@cocotb.test()
async def zz_report(dut):
    """Write merged coverage and statistics for run.py."""
    await new_env(dut)
    with open(os.environ["REPORT"], "w") as f:
        json.dump({"coverage": {b: COV[b] for b in COVER_BINS}, "stats": STATS}, f)
