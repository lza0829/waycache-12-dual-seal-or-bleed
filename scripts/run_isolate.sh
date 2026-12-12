#!/bin/sh
set -e
ROOT="$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/data/runs"
mkdir -p "$OUT"
cd "$ROOT"
RTL="rtl/addr_decoder.v rtl/tag_array.v rtl/data_array.v rtl/repl_lru.v rtl/hit_arbiter.v rtl/wb_buffer.v rtl/refill_fsm.v rtl/maint_engine.v rtl/perf_counters.v rtl/bus_watchdog.v rtl/line_checksum.v rtl/waycache_top.v rtl/dual_bank_guard.v rtl/snoop_ledger.v"

# WC_ISO_POLICY=seal|bleed 时联检终评锚定该口径；未设置时双口径互斥对照全跑
PLUSARGS=""
case "${WC_ISO_POLICY:-}" in
  seal)  PLUSARGS="+iso_policy=0" ;;
  bleed) PLUSARGS="+iso_policy=1" ;;
esac

iverilog -g2005 -I rtl -o "$OUT/isolate.vvp" $RTL tb/tb_neighbor_isolate.v
vvp "$OUT/isolate.vvp" $PLUSARGS 2>&1 | tee "$OUT/isolate.log"
grep -q "SIM_PASS neighbor_isolate" "$OUT/isolate.log"
