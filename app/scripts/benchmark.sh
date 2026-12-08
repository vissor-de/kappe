#!/bin/zsh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Performance benchmark (Phase 13, docs/02-architecture.md "Performance results").
# Runs a Debug build of Kappe, compiled with Release optimisation, against a synthetic library of 10,000
# captures in a temporary folder. The benchmark exists only in Debug builds (#if DEBUG): a Release build
# has no benchmark code and ignores the benchmark's launch arguments. The script builds that Debug app into
# ~/Library/Caches/kappe-build/bench first (set KAPPE_BENCH_APP to use another build and skip this).
# Nothing touches your own captures, index, caches or settings: the app keeps everything inside the
# benchmark folder (launch argument -KappeBenchmarkRoot) and its settings in the suite
# pro.kappe.Kappe.benchmark, which is removed at the end.
#
#   scripts/benchmark.sh [label] [--idle] [--keep]
#     label   names results-<label>.json (default: run)
#     --idle  also measures idle CPU and memory: 10 minutes after launch, sampled for 60 s
#     --keep  keeps the benchmark folder (set KAPPE_BENCH_ROOT to reuse one)
#
# Runs next to your own Kappe and stays out of the way: its windows are transparent and click-through,
# it never activates or takes focus, copies to a private pasteboard and registers no global shortcuts.
# Needs the Screen Recording permission for the overlay and capture measurements (the same signed app
# as your own build has it).

set -euo pipefail

LABEL="run"; IDLE=0; KEEP=0
for arg in "$@"; do
  case "$arg" in
    --idle) IDLE=1 ;;
    --keep) KEEP=1 ;;
    *) LABEL="$arg" ;;
  esac
done

HERE="${0:A:h}"
if [[ -z "${KAPPE_BENCH_APP:-}" ]]; then
  echo "Building Kappe (Debug, optimised) ..."
  DD="$HOME/Library/Caches/kappe-build/bench"
  ( cd "$HERE/.." && xcodegen generate -q && xcodebuild -project Kappe.xcodeproj -scheme Kappe -configuration Debug \
      -derivedDataPath "$DD" -destination "generic/platform=macOS" -quiet \
      SWIFT_OPTIMIZATION_LEVEL=-O SWIFT_COMPILATION_MODE=wholemodule GCC_OPTIMIZATION_LEVEL=s build )
  APP="$DD/Build/Products/Debug/Kappe.app"
else
  APP="$KAPPE_BENCH_APP"
fi
ROOT="${KAPPE_BENCH_ROOT:-$(mktemp -d -t kappe-bench)}"
SUITE="pro.kappe.Kappe.benchmark"
[[ -d "$APP" ]] || { echo "No Debug build at $APP"; exit 1; }

launch() {   # mode, extra args...
  open -W -n "$APP" --args -KappeBenchmarkRoot "$ROOT" -KappeBenchmark "$@"
}

if [[ ! -f "$ROOT/Support/index.sqlite" ]]; then
  echo "Generating 10,000 captures in $ROOT ..."
  launch generate
fi

echo "Measuring ($LABEL) ..."
ONLY=()
[[ -n "${KAPPE_BENCH_ONLY:-}" ]] && ONLY=(-KappeBenchmarkOnly "$KAPPE_BENCH_ONLY")   # e.g. overlay,search
echo "Load average: $(sysctl -n vm.loadavg)"
launch run -KappeBenchmarkLabel "$LABEL" "${ONLY[@]}"
echo "Results: $ROOT/results-$LABEL.json"

if (( IDLE )); then
  echo "Idle: launching, then waiting 10 minutes ..."
  open -n "$APP" --args -KappeBenchmarkRoot "$ROOT" -KappeBenchmark idle
  sleep 5
  PID=$(pgrep -n -f "MacOS/Kappe -KappeBenchmarkRoot")
  sleep 595
  cpu_seconds() {   # cumulative CPU time of $PID in seconds
    ps -o time= -p "$PID" | awk -F'[:.]' '{ if (NF==3) print $1*60+$2+$3/100; else print $1*3600+$2*60+$3+$4/100 }'
  }
  C1=$(cpu_seconds); sleep 60; C2=$(cpu_seconds)
  MEM=$(footprint -p "$PID" 2>/dev/null | awk '/Footprint:/ { for (i = 1; i < NF; i++) if ($i == "Footprint:") { print $(i+1), $(i+2); exit } }')
  WAKES=$(top -l 2 -s 10 -pid "$PID" -stats pid,cpu,idlew 2>/dev/null | tail -1 | awk '{ print $3 }')
  CPU=$(echo "$C1 $C2" | awk '{ printf "%.3f", ($2-$1)/60*100 }')
  printf '{\n  "idle_cpu_percent": %s,\n  "idle_footprint": "%s",\n  "idle_wakeups_per_10s": "%s"\n}\n' "$CPU" "$MEM" "$WAKES" > "$ROOT/idle-$LABEL.json"
  cat "$ROOT/idle-$LABEL.json"
  kill "$PID" 2>/dev/null || true
  sleep 1
fi

defaults delete "$SUITE" >/dev/null 2>&1 || true
rm -f "$HOME/Library/Preferences/$SUITE.plist"
if (( KEEP )); then
  echo "Kept $ROOT"
else
  cp "$ROOT"/results-*.json "$ROOT"/idle-*.json "${TMPDIR:-/tmp}/" 2>/dev/null || true
  rm -rf "$ROOT"
  echo "Removed the synthetic library; results copied to ${TMPDIR:-/tmp}/"
fi
