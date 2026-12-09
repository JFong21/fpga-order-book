"""Inject known bugs into the RTL, one at a time, and check that the cocotb
tests catch every one. Run from the repo root: python3 hw/dv/mutate.py"""
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

HW = pathlib.Path(__file__).resolve().parent.parent
RTL = HW / "src" / "rtl"

# (file, original text, mutated text, description)
MUTANTS = [
    ("order_book.sv", "s1_old_qty <= s1_new_qty;", "s1_old_qty <= bid_a_rdata;", "no S1->S1 forwarding"),
    ("order_book.sv", "s1_old_qty <= last_new_qty;", "s1_old_qty <= bid_a_rdata;", "no last-commit forwarding"),
    ("order_book.sv", "(s0_event.side == s1_event.side) &&", "", "forwarding ignores side"),
    ("order_book.sv", "MSG_TRD: apply_event = clamp_sub(old_qty, evt.qty);",
     "MSG_TRD: apply_event = old_qty - evt.qty;", "TRD doesn't clamp at zero"),
    ("order_book.sv", "s = {1'b0,lhs} + {1'b0,rhs}; sat_add = s[QTY_BITS_P] ? '1 : s[QTY_BITS_P-1:0];",
     "s = {1'b0,lhs} + {1'b0,rhs}; sat_add = s[QTY_BITS_P-1:0];", "ADD wraps instead of saturating"),
    ("order_book.sv", "MSG_MOD: apply_event = evt.qty;", "MSG_MOD: apply_event = sat_add(old_qty, evt.qty);", "MOD adds"),
    ("order_book.sv", "out_valid    = out_pipe[TRACK_LAT-1]", "out_valid    = out_pipe[TRACK_LAT-2]", "out_valid a cycle early"),
    ("best_tracker.sv", ".b_we    (wr_v[1]),", ".b_we    (wr_v[0]),", "mirror write a cycle early"),
    ("best_tracker.sv", "if (d[b]) idx = BIT_AW'(b);", "if (d[b] && b != SEG_W-1) idx = BIT_AW'(b);", "segment encoder skips top bit"),
    ("best_tracker.sv", "s >= 0; s--)      if (seg_nz[s]) seg_sel", "s >= 1; s--)      if (seg_nz[s]) seg_sel",
     "ask segment select skips segment 0"),
    ("best_tracker.sv", "s < SEG_CNT; s++)         if (seg_nz[s]) seg_sel", "s < SEG_CNT-1; s++)         if (seg_nz[s]) seg_sel",
     "bid segment select skips the top segment"),
    ("best_tracker.sv", "bitmap[commit_px[AW-1:0]] <= (commit_qty != '0);", "bitmap[commit_px[AW-1:0]] <= 1'b1;", "bitmap never clears"),
    ("best_tracker.sv", "assign best_qty = found_q ? mirror_rdata : '0;", "assign best_qty = mirror_rdata;", "empty side shows stale qty"),
]


def main():
    ok = True
    for fname, orig, mut, desc in MUTANTS:
        with tempfile.TemporaryDirectory() as tmp:
            hw = pathlib.Path(tmp) / "hw"
            shutil.copytree(HW, hw, ignore=shutil.ignore_patterns("sim_build", "build", "__pycache__"))
            f = hw / "src" / "rtl" / fname
            src = f.read_text()
            if src.count(orig) < 1:
                print(f"STALE   {desc}: text not found in {fname}")
                ok = False
                continue
            f.write_text(src.replace(orig, mut, 1))
            r = subprocess.run(["make", "-C", str(hw / "dv"), "N_EVENTS=1500"],
                               capture_output=True, text=True)
            m = re.search(r"TESTS=(\d+) PASS=(\d+) FAIL=(\d+)", r.stdout)
            caught = (m is None) or int(m.group(3)) > 0
            print(f"{'caught ' if caught else 'MISSED '} {desc}" + (f" ({m.group(3)} tests fail)" if m else " (build fails)"))
            ok &= caught
    print("all mutants caught" if ok else "SOME MUTANTS MISSED")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
