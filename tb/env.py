"""Verification environment: driver, scoreboard and coverage."""
from collections import Counter, deque
from dataclasses import dataclass

from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, Timer

SETS = 8
TAG_W = 25
STATES = "ISEM"
WORD = 0xFFFFFFFF
BUS = ("RD", "RDX", "UPGR", "WB")

COVER_BINS = (
    [f"fill.I>{s}" for s in "SEM"]
    + ["local.E>M", "local.S>M"]
    + [f"snoop.{t}" for t in ("M>S", "E>S", "M>I", "E>I", "S>I")]
    + [f"evict.{s}" for s in "SE"]
    + [f"bus.{b}" for b in BUS]
    + ["bus.cache_to_cache"]
    + ["race.upgrade_became_rdx", "race.writeback_cancelled", "race.all_cores_waiting"]
)


@dataclass
class Op:
    we: bool
    addr: int
    wdata: int = 0
    wstrb: int = 0xF


def load(addr):
    return Op(False, addr)


def store(addr, data, strb=0xF):
    return Op(True, addr, data, strb)


class Env:
    """Drives all cores and collects every answer."""

    def __init__(self, dut, coverage=None):
        self.dut = dut
        self.n = len(dut.req_valid)
        self.queues = [deque() for _ in range(self.n)]
        self.offered = [None] * self.n       # driven, not yet accepted
        self.inflight = [None] * self.n      # accepted, not yet answered
        self.started = [0] * self.n
        self.results = [[] for _ in range(self.n)]
        self.golden = {}
        self.cov = coverage if coverage is not None else Counter()
        self.prev_lines = None
        self.prev_cmd = [None] * self.n
        self.cycle = self.checked = self.max_latency = 0
        self.gap = lambda core: False        # return True to insert an idle cycle

    async def start(self):
        d = self.dut
        self.clock = Clock(d.clk, 10, unit="ns")
        self.clock.start()
        d.rst_n.value = 0
        for s in (d.req_valid, d.req_we, d.req_addr, d.req_wdata, d.req_wstrb):
            s.value = 0
        for _ in range(3):
            await FallingEdge(d.clk)
        d.rst_n.value = 1

    # ---------------------------------------------------------- driver
    def push(self, core, *ops):
        self.queues[core].extend(ops)

    async def do(self, core, op):
        """Run one access and return its data."""
        self.push(core, op)
        await self.drain()
        return self.results[core][-1]

    async def drain(self):
        while any(self.queues) or any(self.offered) or any(self.inflight):
            await self.step()

    def _drive(self):
        valid = we = addr = wdata = wstrb = 0
        for c in range(self.n):
            if self.offered[c] is None and self.queues[c] and not self.gap(c):
                self.offered[c] = self.queues[c].popleft()
            op = self.offered[c]
            if op:
                valid |= 1 << c
                we |= op.we << c
                addr |= op.addr << (32 * c)
                wdata |= op.wdata << (32 * c)
                wstrb |= op.wstrb << (4 * c)
        d = self.dut
        d.req_valid.value, d.req_we.value = valid, we
        d.req_addr.value, d.req_wdata.value, d.req_wstrb.value = addr, wdata, wstrb

    async def step(self):
        """Run one clock cycle."""
        await FallingEdge(self.dut.clk)
        self._drive()
        await Timer(4, unit="ns")
        self._check_invariants()
        self._check_commits()
        self._sample_coverage()
        ready = self.dut.req_ready.value.to_unsigned()
        for c in range(self.n):
            if self.offered[c] and ready >> c & 1:
                assert self.inflight[c] is None, f"core {c}: two accesses in flight"
                self.inflight[c], self.offered[c] = self.offered[c], None
                self.started[c] = self.cycle
            elif self.inflight[c]:
                assert self.cycle - self.started[c] < 500, f"core {c}: deadlock or starvation"
        self.cycle += 1

    # ---------------------------------------------------------- checks
    def _check_invariants(self):
        assert not int(self.dut.swmr_violation.value), "SWMR invariant broken"
        assert not int(self.dut.upgr_violation.value), "upgrade without a Shared copy"

    def _check_commits(self):
        valid = self.dut.resp_valid.value.to_unsigned()
        if not valid:
            return
        rdata = self.dut.resp_rdata.value.to_unsigned()
        done = [c for c in range(self.n) if valid >> c & 1]
        for c in done:
            assert self.inflight[c], f"core {c}: response without a request"
        # Loads see the values from before this cycle's stores
        for c in sorted(done, key=lambda c: self.inflight[c].we):
            op = self.inflight[c]
            old = self.golden.get(op.addr, 0)
            if op.we:
                mask = sum(0xFF << 8 * b for b in range(4) if op.wstrb >> b & 1)
                self.golden[op.addr] = (old & ~mask & WORD) | (op.wdata & mask)
                self.results[c].append(None)
            else:
                got = rdata >> (32 * c) & WORD
                assert got == old, (f"cycle {self.cycle} core {c} load {op.addr:#x}: "
                                    f"got {got:#010x}, expected {old:#010x}")
                self.results[c].append(got)
            self.max_latency = max(self.max_latency, self.cycle - self.started[c])
            self.inflight[c] = None
            self.checked += 1

    # ------------------------------------------------------------- coverage
    def lines(self):
        """[core][set] -> (state letter, tag)"""
        st = self.dut.dbg_state.value.to_unsigned()
        tg = self.dut.dbg_tag.value.to_unsigned()
        return [[(STATES[st >> 2 * (SETS * c + s) & 3],
                  tg >> TAG_W * (SETS * c + s) & ((1 << TAG_W) - 1))
                 for s in range(SETS)] for c in range(self.n)]

    def state(self, core, addr):
        state, tag = self.lines()[core][addr >> 4 & (SETS - 1)]
        return state if tag == addr >> 7 else "I"

    def _sample_coverage(self):
        d, cov = self.dut, self.cov
        req = d.dbg_bus_req.value.to_unsigned()
        cmds = d.dbg_bus_cmd.value.to_unsigned()
        done = d.dbg_bus_done.value.to_unsigned()
        if d.dbg_snp_hit.value.to_unsigned():
            cov["bus.cache_to_cache"] += 1
        if req == (1 << self.n) - 1:
            cov["race.all_cores_waiting"] += 1
        for c in range(self.n):
            cmd = BUS[cmds >> 2 * c & 3] if req >> c & 1 else None
            if done >> c & 1:
                cov[f"bus.{cmd}"] += 1
                cmd = None                         # next command is a new request
            elif self.prev_cmd[c] == "UPGR" and cmd == "RDX":
                cov["race.upgrade_became_rdx"] += 1
            elif self.prev_cmd[c] == "WB" and cmd in ("RD", "RDX"):
                cov["race.writeback_cancelled"] += 1
            self.prev_cmd[c] = cmd

        raw = (int(d.dbg_state.value), int(d.dbg_tag.value))
        if self.prev_lines and raw != self.prev_lines[0]:
            new = self.lines()
            for c in range(self.n):
                for s in range(SETS):
                    self._transition(self.prev_lines[1][c][s], new[c][s])
            self.prev_lines = (raw, new)
        elif not self.prev_lines:
            self.prev_lines = (raw, self.lines())

    def _transition(self, old, new):
        (o, otag), (n, ntag) = old, new
        if old == new:
            return
        if o != "I" and otag != ntag:              # replaced by another line
            # A Modified line must be written back (M>I) before it is replaced
            assert o != "M", "dirty line replaced without a write-back"
            self.cov[f"evict.{o}"] += 1
            o = "I"
        if o == n:
            return
        name = f"{o}>{n}"
        if o == "I":
            self.cov[f"fill.{name}"] += 1
        elif name in ("E>M", "S>M"):
            self.cov[f"local.{name}"] += 1
        elif name in ("M>S", "E>S", "M>I", "E>I", "S>I"):
            # M>I is a snoop or the first half of a write-back
            self.cov[f"snoop.{name}"] += 1
        else:
            raise AssertionError(f"illegal MESI transition {name}")
