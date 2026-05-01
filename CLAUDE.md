# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

Early SystemVerilog prototype of a fixed-latency level-2 order book for FPGA. Accepts one market data event per cycle, updates bid/ask price levels in BRAM, and emits best bid/ask after an exact pipeline delay. This is a learning/prototype project — not production-ready.

## Simulation Commands

### Vivado XSim (primary flow on Windows)

```powershell
# From hw/scripts/ — batch mode
.\run_xsim.ps1

# GUI mode (opens waveform viewer)
.\run_xsim.ps1 -Gui

# Clean rebuild
.\run_xsim.ps1 -Clean

# Specify Vivado installation path explicitly
.\run_xsim.ps1 -VivadoBin "C:\Xilinx\Vivado\2023.2\bin"
```

Build artifacts land in `hw/build/xsim/`. The script runs three stages: `xvlog` (compile) → `xelab` (elaborate) → `xsim` (simulate).

### Icarus Verilog (alternative, requires `make`)

```bash
# From hw/scripts/
make sim       # compile only
make run       # compile + run
make waves     # open GTKWave
make clean
```

Wave viewer config is at `hw/sim/waves/order_book.gtkw`.

## Architecture

### Module Hierarchy

```
order_book_top.sv   ← top-level stub (not yet wired up)
└── order_book.sv   ← core pipeline logic
    ├── bram_2p.sv  ← dual-port BRAM (bid quantities)
    └── bram_2p.sv  ← dual-port BRAM (ask quantities)
```

All shared types live in `order_book_pkg.sv` and must be imported (`import order_book_pkg::*;`) before use.

### Source File Compilation Order

Defined in `hw/scripts/filelist_order_book.f`:
1. `order_book_pkg.sv`
2. `util/bram_2p.sv`
3. `order_book.sv`
4. `tb/tb_order_book.sv`

### Key Parameters (`order_book_pkg.sv`)

| Parameter | Value | Meaning |
|---|---|---|
| `PRICE_BITS` | 11 | Address bits → 2048 price levels |
| `QTY_BITS` | 32 | Quantity field width |
| `LEVELS` | 2048 | Number of price levels per side |
| `PIPE_CYCLES` | 2 | Fixed pipeline latency (only 2 is supported) |

### Pipeline Stages (`order_book.sv`)

The core is a 3-stage pipeline:
- **S0**: Latch incoming event; drive BRAM read address
- **S1**: Capture event registers; receive BRAM read data (or forwarded value from S2 to avoid stale read)
- **S2**: Compute new quantity via `apply_event()`; write back to BRAM; update best bid/ask state

Forwarding logic (`bid_qty_after_update` / `ask_qty_after_update`) handles the case where back-to-back events target the same price level before the BRAM write completes.

### Event Encoding

```
msg_type[1:0] | side[0] | price_idx[15:0] | qty[31:0] | order_id[31:0]
```

Message types: `MSG_ADD`, `MSG_MOD`, `MSG_CXL`, `MSG_TRD` (from `order_book_pkg.sv`).  
Side: `BID = 1'b0`, `ASK = 1'b1`.

### Known Incomplete Areas

- `order_book_top.sv` is a stub — it does not instantiate `order_book`
- Best bid/ask tracking (shadow arrays + linear search) is partially commented out or broken
- Only `PIPE_CYCLES=2` is supported; no parameterization flexibility
- Testbench only exercises ADD events on the BID side; MOD/CXL/ASK cases are commented out
- `bram_2p.sv` has a TODO noting it needs verification

## Key Files

| File | Purpose |
|---|---|
| `hw/src/rtl/order_book_pkg.sv` | Types, parameters, event struct |
| `hw/src/rtl/order_book.sv` | Core pipeline (292 lines) |
| `hw/src/rtl/order_book_top.sv` | Top-level integration stub |
| `hw/src/rtl/util/bram_2p.sv` | Behavioral dual-port BRAM |
| `hw/src/tb/tb_order_book.sv` | Testbench scaffold |
| `hw/scripts/run_xsim.ps1` | Windows/Vivado simulation runner |
| `docs/spec_order_book.md` | Interface and timing spec |
