# Order Book Spec (Level-2, Fixed-Latency)
Event: {msg_type(2b): ADD=00, MOD=01, CXL=10, TRD=11, side(1b): BID=0/ASK=1, price_idx(16b), qty(32b), order_id(32b reserved)}
Interface:
- in_valid, in_event, in_ready
- out_valid, best_bid_px/qty, best_ask_px/qty
Timing: PIPE_CYCLES exact from accept→out_valid, 1 event/cycle throughput.
