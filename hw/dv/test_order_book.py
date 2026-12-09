"""cocotb tests for order_book: every out_valid is checked against
model/orderbook_model.py, with events driven at full rate (one per cycle)."""
import os
import random
import sys
from collections import deque

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ReadOnly, RisingEdge, FallingEdge

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "model"))
from orderbook_model import ADD, MOD, CXL, TRD, BID, ASK, Event, OrderBook, random_stream  # noqa: E402

PIPE_CYCLES = 5
LEVELS = 2048
QMAX = (1 << 32) - 1
SEED = int(os.environ.get("SEED", "1"))
N_EVENTS = int(os.environ.get("N_EVENTS", "4000"))


class Env:
    def __init__(self, dut):
        self.dut = dut
        self.model = OrderBook(LEVELS)
        self.expected = deque()     # (cycle the output is due, event, expected top)
        self.cycle = 0
        self.checked = 0
        self.errors = []
        self.stats = {"lost_best": 0, "same_px_b2b": 0}
        self.prev = None

    async def start(self):
        cocotb.start_soon(Clock(self.dut.clk, 10, units="ns").start())
        cocotb.start_soon(self._monitor())
        await self.reset()

    async def reset(self):
        d = self.dut
        d.in_valid.value = 0
        d.in_event.value = 0
        d.rst_n.value = 0
        for _ in range(3):
            await RisingEdge(d.clk)
        d.rst_n.value = 1
        self.model.reset()
        self.expected.clear()
        self.prev = None
        # wait out the post-reset BRAM flush
        while True:
            await RisingEdge(d.clk)
            await ReadOnly()
            if d.in_ready.value == 1:
                break
        await FallingEdge(d.clk)

    async def _monitor(self):
        d = self.dut
        while True:
            await RisingEdge(d.clk)
            await ReadOnly()
            self.cycle += 1
            if d.rst_n.value != 1:
                continue
            ov = int(d.out_valid.value)
            due = self.expected and self.expected[0][0] == self.cycle
            if ov and not due:
                self.errors.append(f"cycle {self.cycle}: out_valid with nothing expected")
            elif due and not ov:
                _, ev, _ = self.expected.popleft()
                self.errors.append(f"cycle {self.cycle}: missing out_valid for {ev}")
            elif due:
                _, ev, exp = self.expected.popleft()
                got = (int(d.best_bid_px.value), int(d.best_bid_qty.value),
                       int(d.best_ask_px.value), int(d.best_ask_qty.value))
                self.checked += 1
                if got != exp:
                    self.errors.append(
                        f"cycle {self.cycle}: after {ev}: expected bid {exp[0]}/{exp[1]} ask {exp[2]}/{exp[3]}, "
                        f"got bid {got[0]}/{got[1]} ask {got[2]}/{got[3]}")
            if len(self.errors) >= 10:
                break

    async def send(self, events, gap_prob=0.0, rng=None):
        """Drive events, one per cycle, with optional random idle cycles."""
        d = self.dut
        rng = rng or random.Random(SEED)
        for ev in events:
            while gap_prob and rng.random() < gap_prob:
                d.in_valid.value = 0
                self.prev = None
                await FallingEdge(d.clk)
            before = self.model.best(ev.side)
            exp = self.model.apply(ev)
            after = self.model.best(ev.side)
            if before[1] and before[0] == ev.price_idx and after[0] != before[0]:
                self.stats["lost_best"] += 1
            if self.prev and (self.prev.side, self.prev.price_idx) == (ev.side, ev.price_idx):
                self.stats["same_px_b2b"] += 1
            self.prev = ev
            d.in_event.value = ev.pack()
            d.in_valid.value = 1
            # accepted at the next rising edge (cycle + 1); out_valid PIPE_CYCLES later
            self.expected.append((self.cycle + 1 + PIPE_CYCLES, ev, exp))
            await FallingEdge(d.clk)
        d.in_valid.value = 0
        self.prev = None

    async def finish(self, name):
        for _ in range(PIPE_CYCLES + 3):
            await FallingEdge(self.dut.clk)
        if self.expected and not self.errors:
            self.errors.append(f"{len(self.expected)} outputs never arrived")
        self.dut._log.info(f"{name}: {self.checked} outputs checked, {self.stats}")
        assert not self.errors, f"{name}: " + "\n".join(self.errors[:10])


def ev(t, side, px, qty):
    return Event(t, side, px, qty)


@cocotb.test()
async def directed_basics(dut):
    """Empty book, each message type, both sides, boundaries, saturation."""
    e = Env(dut)
    await e.start()
    await e.send([
        ev(CXL, BID, 5, 10),            # cancel on an empty book stays empty
        ev(TRD, ASK, 5, 10),
        ev(ADD, BID, 100, 50), ev(ADD, ASK, 110, 40),
        ev(ADD, BID, 101, 5), ev(ADD, ASK, 109, 7),
        ev(MOD, BID, 101, 9), ev(MOD, ASK, 109, 3),
        ev(CXL, BID, 101, 4), ev(TRD, ASK, 109, 1),
        ev(TRD, BID, 101, 100),         # clamps to zero, best falls back to 100
        ev(CXL, ASK, 109, 100),         # best ask falls back to 110
        ev(ADD, BID, 0, 1), ev(ADD, ASK, LEVELS - 1, 1),
        ev(ADD, BID, LEVELS - 1, 2), ev(ADD, ASK, 0, 2),
        ev(MOD, BID, LEVELS - 1, 0), ev(MOD, ASK, 0, 0),
        ev(ADD, BID, 200, QMAX - 5), ev(ADD, BID, 200, 10),   # saturates
        ev(ADD, BID, 200, 1), ev(CXL, BID, 200, QMAX),        # back to empty level
    ])
    # drain the book completely, both sides
    await e.send([ev(MOD, s, p, 0) for s in (BID, ASK) for p in (0, 100, 110, LEVELS - 1)])
    await e.finish("directed_basics")
    assert e.model.overflow


@cocotb.test()
async def same_price_back_to_back(dut):
    """Runs of events on one (side, price): exercises both forwarding paths."""
    e = Env(dut)
    await e.start()
    rng = random.Random(SEED)
    for gap in (0.0, 0.3):
        evs = []
        for _ in range(200):
            px = rng.choice((10, 11))
            evs.append(ev(rng.choice((ADD, ADD, MOD, CXL, TRD)), rng.randint(0, 1), px, rng.randint(1, 50)))
        await e.send(evs, gap_prob=gap, rng=rng)
    await e.finish("same_price_back_to_back")


@cocotb.test()
async def lost_best_under_load(dut):
    """Clear the best level while other events for that side follow right behind."""
    e = Env(dut)
    await e.start()
    rng = random.Random(SEED)
    # a ladder of levels on each side
    await e.send([ev(ADD, BID, p, 10 + p) for p in range(100, 140, 3)] +
                 [ev(ADD, ASK, p, 10 + p) for p in range(150, 190, 3)])
    for _ in range(300):
        side = rng.randint(0, 1)
        bpx, _ = e.model.best(side)
        burst = [ev(MOD, side, bpx, 0)]
        for _ in range(rng.randint(0, 3)):
            burst.append(ev(rng.choice((ADD, MOD, CXL)), side,
                            rng.randint(95, 195), rng.randint(1, 60)))
        # refill so the book doesn't run dry
        burst.append(ev(ADD, side, rng.randint(95, 195), rng.randint(1, 60)))
        await e.send(burst, gap_prob=rng.choice((0.0, 0.0, 0.5)), rng=rng)
    await e.finish("lost_best_under_load")


@cocotb.test()
async def random_narrow_full_rate(dut):
    """Random events, every cycle, prices in a narrow band (lots of collisions)."""
    e = Env(dut)
    await e.start()
    await e.send(random_stream(N_EVENTS, random.Random(SEED), lo=500, hi=531))
    await e.finish("random_narrow_full_rate")


@cocotb.test()
async def random_wide_with_gaps(dut):
    """Random events over the whole ladder with random idle cycles."""
    e = Env(dut)
    await e.start()
    rng = random.Random(SEED + 1)
    await e.send(random_stream(N_EVENTS, rng), gap_prob=0.3, rng=rng)
    await e.finish("random_wide_with_gaps")


@cocotb.test()
async def reset_mid_stream(dut):
    """Reset while events are in flight; the book must come back empty."""
    e = Env(dut)
    await e.start()
    await e.send(random_stream(50, random.Random(SEED), lo=0, hi=63))
    await e.reset()     # outputs of in-flight events are dropped with the reset
    await e.send([ev(ADD, BID, 3, 1), ev(ADD, ASK, 60, 1)] +
                 random_stream(200, random.Random(SEED + 2), lo=0, hi=63))
    await e.finish("reset_mid_stream")
