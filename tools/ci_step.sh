#!/usr/bin/env bash
# Runs one CI step (`tools/ci_step.sh NAME COMMAND...`) with its output shown
# as usual. When it fails, the last lines of the output also go into an error
# annotation: annotations can be read without signing in to GitHub
# (GET /repos/OWNER/REPO/check-runs/JOB_ID/annotations); job logs cannot.
name=$1
shift
log=$(mktemp)
"$@" 2>&1 | tee "$log"
status=${PIPESTATUS[0]}
if [ "$status" -ne 0 ]; then
	# One annotation, without the long list a crashed test leaves; newlines and percent signs encoded as GitHub expects.
	grep -av '+++ leak' "$log" | tail -n 60 | sed 's/%/%25/g; s/\r/%0D/g' | awk -v name="$name" -v status="$status" '
		{ body = body $0 "%0A" }
		END { printf "::error title=%s failed (exit %s)::%s\n", name, status, body }'
fi
rm -f "$log"
exit "$status"
