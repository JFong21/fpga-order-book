# FPGA Order Book

This repository contains an early SystemVerilog prototype for a fixed-latency level-2 order book intended for FPGA implementation.

The design target is simple:
- accept one market data event per cycle,
- update the affected bid or ask price level,
- emit the best bid and best ask after an exact pipeline delay.

The current repository includes the architecture sketch, BRAM primitive, and a basic testbench scaffold. It is not yet a complete or build-clean implementation.

## Repository Layout

- `docs/spec_order_book.md`: compact functional specification for the level-2 book.
- `hw/src/rtl/order_book_pkg.sv`: shared message types and default parameters.
- `hw/src/rtl/order_book.sv`: main order book RTL under active development.
- `hw/src/rtl/order_book_top.sv`: top-level wrapper stub for integration signals.
- `hw/src/rtl/util/bram_2p.sv`: simple behavioral dual-port BRAM model.
- `hw/src/tb/tb_order_book.sv`: testbench scaffold for direct `order_book` simulation.
- `hw/model/`: Python reference model.
- `hw/dv/`: cocotb tests and the mutation script.
- `Makefile`: `make test`.

## Event Format

Events are defined in `hw/src/rtl/order_book_pkg.sv` and consist of:
- `msg_type`: `ADD`, `MOD`, `CXL`, or `TRD`
- `side`: `BID` or `ASK`
- `price_idx`: price ladder index
- `qty`: quantity or quantity delta, depending on message type
- `order_id`: reserved for future L3-style extensions

Default package parameters:
- `LEVELS = 2048`
- `PRICE_BITS = $clog2(2048)` which is 11 bits
- `QTY_BITS = 32`
- `PIPE_CYCLES = 5`

## Intended Architecture

The core idea in `order_book.sv` is a dual-port BRAM-backed book, split by side:
- one BRAM for bid quantities by price index,
- one BRAM for ask quantities by price index.

The comments in the RTL describe a fixed pipeline:
1. `S0`: accept and register the incoming event.
2. `S1`: read the current quantity at the requested price level from BRAM.
3. `S2`: compute the new quantity, write it back, then update published best bid/ask state.

Forwarding logic is also planned so back-to-back updates to the same `(side, price)` do not read stale BRAM data.

## What Is Implemented Today

- Message encodings and event struct are defined.
- A behavioral dual-port BRAM model exists.
- `order_book.sv` contains partial pipeline and arithmetic logic for `ADD`, `MOD`, `CXL`, and `TRD`.
- A top-level shell exists for future symbol, timestamp, sequence, CSR, and telemetry integration.
- A simple testbench can drive repeated `ADD` events.

## Current Gaps

The checked-in RTL is still a prototype. Important missing or broken pieces:
- `order_book.sv` mixes multiple unfinished implementations in the same file.
- Several signals are referenced but never declared.
- The best bid / best ask tracking logic is mostly commented out.
- `order_book_top.sv` is an interface stub only and does not instantiate the core.
- The simulation flow assumes `make`, but that tool is not available in the current environment.

As a result, treat this repository as a design sketch plus partial implementation, not a finished order book.

## Design Review Summary

High-level behavior:
- The spec targets a fixed-latency L2 book with one accepted event per cycle.
- The package and comments align with that target.
- The implementation does not yet satisfy the spec end-to-end.

Main risks in the current RTL:
- mismatched signal names inside `order_book.sv`,
- contradictory generate blocks and error messages,
- missing best-price maintenance,
- incomplete test coverage.

## Running the tests

Needs Verilator 5.020+ and Python with `cocotb==1.9.2` (`pip install -r hw/dv/requirements.txt`).

```sh
make test        # SystemVerilog testbench (132 checks), then the cocotb tests
make dv SEED=7 N_EVENTS=20000
make mutate      # inject 13 known bugs into the RTL, check every one is caught
```

`hw/model/orderbook_model.py` is the reference model. The cocotb tests in `hw/dv/` drive
events at full rate (one per clock, plus runs with random idle cycles) and check every
`out_valid` against it: directed cases, same-price runs that exercise forwarding,
clearing the best level with more events right behind, random streams over a narrow
and the full price range, and reset mid-stream.

## Windows Vivado Flow

For a Windows desktop with Vivado 2023.2, use the XSim-based flow instead of Icarus Verilog and GTKWave.

Primary entry points:
- `hw/scripts/run_xsim.ps1`
- `hw/scripts/filelist_order_book.f`
- `docs/vivado_xsim_user_guide.md`

Example:

```powershell
powershell -ExecutionPolicy Bypass -File .\hw\scripts\run_xsim.ps1 -Gui -VivadoBin C:\Xilinx\Vivado\2023.2\bin
```

This flow compiles with `xvlog`, elaborates with `xelab`, and opens waves with `xsim --gui`.

## Recommended Next Steps

1. Reduce `order_book.sv` to a single coherent pipeline implementation.
2. Decide whether `PIPE_CYCLES` is 2 or 3 and align comments, generate blocks, and testbench expectations.
3. Implement explicit best bid / best ask tracking, likely with side bitmaps or priority encoders.
4. Add compile-clean simulation with either `iverilog` directly or a Windows-friendly script.
5. Expand the testbench to cover `MOD`, `CXL`, `TRD`, same-address forwarding, and empty-book edge cases.
