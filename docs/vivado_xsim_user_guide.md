# Vivado/XSim User Guide

Running the testbench on Windows with Vivado 2023.2 and XSim.

## Prerequisites

You need Vivado 2023.2 installed on Windows.

One of these must be true:
- `xvlog`, `xelab`, and `xsim` are already on your `PATH`
- or you pass the Vivado `bin` directory to the script with `-VivadoBin`

For example:

```powershell
J:\Xilinx\Vivado\2023.2\bin
```

## Quick Start

From the repository root:

```powershell
powershell -ExecutionPolicy Bypass -File .\hw\scripts\run_xsim.ps1 -VivadoBin J:\Xilinx\Vivado\2023.2\bin
```

That runs the simulation in batch mode and writes build products under `hw/build/xsim`.

To open the GUI waveform viewer:

```powershell
powershell -ExecutionPolicy Bypass -File .\hw\scripts\run_xsim.ps1 -Gui -VivadoBin J:\Xilinx\Vivado\2023.2\bin
```

## Common Commands

Clean previous simulation outputs and rerun:

```powershell
powershell -ExecutionPolicy Bypass -File .\hw\scripts\run_xsim.ps1 -Clean -VivadoBin J:\Xilinx\Vivado\2023.2\bin
```

Run using Vivado already on `PATH`:

```powershell
powershell -ExecutionPolicy Bypass -File .\hw\scripts\run_xsim.ps1
```

## What The Script Does

The script performs these three simulator steps:

1. `xvlog -sv -f hw/scripts/filelist_order_book.f`
2. `xelab tb_order_book -s tb_order_book_sim --debug typical`
3. `xsim tb_order_book_sim`

Batch mode uses `hw/scripts/xsim_view_all.tcl`, which:
- logs all signals recursively,
- runs the simulation to completion,
- exits automatically.

GUI mode launches XSim so you can inspect signals interactively.

## Suggested GUI Workflow

After XSim opens:

1. Open the Scope pane and select `tb_order_book`.
2. Add `dut` signals to the waveform window.
3. Focus on:
   - `in_valid`, `in_ready`, `out_valid`
   - `in_event`
   - `bid_px`, `ask_px`
   - `bid_b_we`, `ask_b_we`
   - `best_bid_px`, `best_bid_qty`
   - `best_ask_px`, `best_ask_qty`
4. Step through cycles and confirm the intended fixed-latency pipeline behavior.

## Build Output Location

Generated files go under:

```text
hw/build/xsim
```

This keeps simulator output out of the source tree.

Common files in that directory include:
- `xvlog.log`
- resolved file lists used by the launcher
- `xelab` and `xsim` outputs

## How To Extend The Flow

If you add more RTL or testbenches:

1. Update `hw/scripts/filelist_order_book.f`
2. If needed, change `-Top` and `-Snapshot` when running `run_xsim.ps1`

Example:

```powershell
powershell -ExecutionPolicy Bypass -File .\hw\scripts\run_xsim.ps1 -Top tb_order_book -Snapshot smoke_sim
```
