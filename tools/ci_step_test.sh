#!/usr/bin/env bash
# tools/ci_step.sh stops all that a hung step started, and its annotation has
# the output as it was.
step=$(dirname "$0")/ci_step.sh
pids=$(mktemp)
out=$(CI_STEP_LIMIT=1 bash "$step" hang bash -c "bash -c 'echo \$\$ >$pids; sleep 60; true' & wait")
status=$?
[ "$status" -eq 124 ] || { echo "a hung step exits $status, not 124"; exit 1; }
if kill -0 "$(cat "$pids")" 2>/dev/null; then echo "the hung step's program is still running"; exit 1; fi
rm -f "$pids"
out=$(bash "$step" fails sh -c 'printf "error: 5%%\r\n"; exit 3')
case $out in
*'::error title=fails failed (exit 3)::error: 5%25%0D%0A'*) echo "ci_step: ok" ;;
*) echo "wrong annotation: $out"; exit 1 ;;
esac
