# Order Book Spec (Level-2, Fixed-Latency)

## Scope

- Single-symbol level-2 order book
- One accepted event per cycle
- Fixed latency from accept to published outputs
- Best bid and best ask published after each accepted event
- `order_id` reserved for future level-3 extensions and ignored for now

## Event Format

`event_t = { msg_type, side, price_idx, qty, order_id }`

- `msg_type[1:0]`
  - `ADD = 2'b00`
  - `MOD = 2'b01`
  - `CXL = 2'b10`
  - `TRD = 2'b11`
- `side[0]`
  - `BID = 1'b0`
  - `ASK = 1'b1`
- `price_idx`
  - Valid range: `0 .. LEVELS-1`
- `qty`
  - Unsigned quantity field
- `order_id`
  - Unused in the level-2 core

## Event Semantics

- `ADD`
  - `new_qty = saturate(old_qty + qty)`
- `MOD`
  - `new_qty = qty`
- `CXL`
  - `new_qty = max(old_qty - qty, 0)`
- `TRD`
  - `new_qty = max(old_qty - qty, 0)`

## Interface

- Input
  - `in_valid`
  - `in_event`
  - `in_ready`
- Output
  - `out_valid`
  - `best_bid_px`
  - `best_bid_qty`
  - `best_ask_px`
  - `best_ask_qty`

## Timing

- `in_ready` remains high in this core version
- An event is accepted on `in_valid && in_ready`
- Throughput target is one accepted event every clock cycle
- `PIPE_CYCLES = 5`: an event accepted at clock edge N has `out_valid` and its
  outputs after edge N+5, whether or not other events follow it back to back
- `out_valid` pulses once for each accepted event
- When `out_valid` is high, best bid and best ask correspond to the post-update state for that event

## Arithmetic And Status Rules

- Underflow clamps to zero
- Overflow saturates to all ones for the quantity width
- Overflow should also raise an internal status/error indication in RTL for future CSR integration
- Empty side output defaults to `(px=0, qty=0)`

## Price Ladder Rules

- `LEVELS = 2048` for the current implementation target
- Best bid is the highest non-zero bid level
- Best ask is the lowest non-zero ask level

## Implementation Direction

- BRAM-backed quantity storage per side
- Forwarding/bypass for back-to-back updates to the same side and price
- Best tracking must remain correct at the published output point for every accepted event
- Directed and randomized testing are both part of the verification plan
