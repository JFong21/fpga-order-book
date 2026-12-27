# FPGA order book

A level-2 order book in SystemVerilog. It takes one market data event per clock, updates that
price level, and gives the best bid and ask 5 cycles later, every time, with events back to back.

- 2048 price levels per side, 32-bit quantities, one symbol
- quantities live in dual-port block RAM, with forwarding for events that hit the same level
  in consecutive cycles
- when the best level empties, the next best comes from a bitmap of occupied levels, through
  the same fixed pipeline as any other update

## Pipeline

An event accepted on `in_valid && in_ready` has its result on `out_valid` 5 cycles later
(`PIPE_CYCLES`).

| step | where | |
|---|---|---|
| S0 | `order_book.sv` | latch the event, read the old quantity from BRAM |
| S1 | `order_book.sv` | pick BRAM or forwarded data, compute the new quantity, write it back |
| 4 cycles | `best_tracker.sv` | update the bitmap, find the best bit in each 64-level segment, pick the best segment, read that level's quantity |

There used to be a fast path for a new best and a slow path for a lost one. At full rate the fast
one overwrote its own result before `out_valid`, so now every update takes the same route.

After reset, `in_ready` stays low for 2048 cycles while the BRAMs are cleared.

## Events

| `msg_type` | new quantity |
|---|---|
| `ADD` | old + qty, saturating |
| `MOD` | qty |
| `CXL`, `TRD` | old - qty, stops at 0 |

The full interface is in [docs/spec_order_book.md](docs/spec_order_book.md).

## Tests

Needs Verilator 5.020+ and `pip install -r hw/dv/requirements.txt`.

```sh
make test                      # SystemVerilog testbench, then cocotb against the Python model
make dv SEED=7 N_EVENTS=20000  # longer random run
make mutate                    # put 13 known bugs in the RTL, check each one is caught
```

The cocotb tests drive an event every clock and compare every `out_valid` with
`hw/model/orderbook_model.py`: same-price runs, losing the best level under load, random streams
and reset mid-stream.

On Windows, `hw/scripts/run_xsim.ps1 -VivadoBin <path to Vivado bin>` runs the SystemVerilog
testbench in XSim. Add `-Gui` for waves. More in
[docs/vivado_xsim_user_guide.md](docs/vivado_xsim_user_guide.md).

## Not done

- No timing numbers yet for the current 5-cycle version
- `order_book_top.sv` (symbol, timestamps, CSRs) is only a port list, and `async_fifo.sv` is unfinished
- One symbol, level 2 only. `order_id` is carried but not used
