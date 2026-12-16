#!/bin/zsh
# Runs the app's development self-tests against a throwaway library, then prints what failed.
# Usage: Tools/dev/run_selftests.sh [SUITE ...]   (default: BUGFIX, the main regression suite). LIMIT=<seconds> stops a suite that runs longer (300).
# Each suite opens a debug copy of the app with every screen's output off, writes a JSON report and quits.
set -e
cd "${0:A:h}/../.."
swift build
BIN=$(swift build --show-bin-path)/CueScreens
WORK=$(mktemp -d -t screens-selftests)
suites=(${@:-BUGFIX})
fail=0
for s in $suites; do
  lib="$WORK/$s-library"; out="$WORK/$s.json"; mkdir -p "$lib"
  env CUESCREENS_LIBRARY="$lib" "CUESCREENS_${s}TEST=$out" "$BIN" >"$WORK/$s.log" 2>&1 &
  pid=$!
  for i in {1..${LIMIT:-300}}; do kill -0 $pid 2>/dev/null || break; sleep 1; done
  if kill -0 $pid 2>/dev/null; then kill $pid; echo "$s: still running after ${LIMIT:-300} s, stopped"; fail=1; continue; fi
  if [[ ! -f "$out" ]]; then echo "$s: no report (log: $WORK/$s.log)"; fail=1; continue; fi
  python3 - "$s" "$out" <<'PY' || fail=1
import json, sys
name, path = sys.argv[1], sys.argv[2]
r = json.load(open(path))
checks = {k: v for k, v in r.items() if isinstance(v, bool)}
failed = r.get("failed") or [k for k, v in checks.items() if v is False]
print(f"{name}: {len(checks) - len(failed)} of {len(checks)} passed" + (f"; failed: {', '.join(failed)}" if failed else ""))
sys.exit(1 if failed else 0)
PY
done
echo "Reports and logs: $WORK"
exit $fail
