"""Reference model of the level-2 order book (docs/spec_order_book.md).

This is the spec of truth for every test: the RTL must publish exactly what
this model computes, event by event.
"""
from dataclasses import dataclass
import random

ADD, MOD, CXL, TRD = 0, 1, 2, 3
BID, ASK = 0, 1
MSG_NAMES = {ADD: "ADD", MOD: "MOD", CXL: "CXL", TRD: "TRD"}


@dataclass(frozen=True)
class Event:
    msg_type: int
    side: int
    price_idx: int
    qty: int
    order_id: int = 0

    def pack(self, price_bits=11, qty_bits=32):
        """Pack as order_book_pkg::event_t, msg_type in the top bits."""
        v = self.msg_type
        v = (v << 1) | self.side
        v = (v << price_bits) | self.price_idx
        v = (v << qty_bits) | self.qty
        v = (v << 32) | self.order_id
        return v

    def __str__(self):
        return f"{MSG_NAMES[self.msg_type]} {'BID' if self.side == BID else 'ASK'} px={self.price_idx} qty={self.qty}"


class OrderBook:
    def __init__(self, levels=2048, qty_bits=32):
        self.levels = levels
        self.qmax = (1 << qty_bits) - 1
        self.reset()

    def reset(self):
        self.qty = [[0] * self.levels, [0] * self.levels]
        self.overflow = False

    def apply(self, ev):
        """Apply one event; return the published (bid_px, bid_qty, ask_px, ask_qty)."""
        book = self.qty[ev.side]
        old = book[ev.price_idx]
        if ev.msg_type == ADD:
            new = old + ev.qty
            if new > self.qmax:
                new = self.qmax
                self.overflow = True
        elif ev.msg_type == MOD:
            new = ev.qty
        else:  # CXL, TRD
            new = max(old - ev.qty, 0)
        book[ev.price_idx] = new
        return self.top()

    def best(self, side):
        book = self.qty[side]
        rng = range(self.levels - 1, -1, -1) if side == BID else range(self.levels)
        for px in rng:
            if book[px]:
                return px, book[px]
        return 0, 0  # empty side

    def top(self):
        return self.best(BID) + self.best(ASK)


def random_stream(n, rng=None, levels=2048, lo=0, hi=None, qty_max=0xFFF,
                  weights=(4, 2, 2, 2)):
    """n random events with prices in [lo, hi]. A narrow band forces collisions."""
    rng = rng or random.Random()
    hi = levels - 1 if hi is None else hi
    out = []
    for _ in range(n):
        t = rng.choices((ADD, MOD, CXL, TRD), weights=weights)[0]
        out.append(Event(t, rng.randint(0, 1), rng.randint(lo, hi), rng.randint(1, qty_max)))
    return out
