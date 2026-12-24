#!/usr/bin/env bash
# Runs one CI step (`tools/ci_step.sh NAME COMMAND...`) with its output shown
# as usual, for at most CI_STEP_LIMIT seconds (1200). When it fails, the last
# lines of the output also go into an error annotation: annotations can be
# read without signing in to GitHub
# (GET /repos/OWNER/REPO/check-runs/JOB_ID/annotations); job logs cannot.
name=$1
shift
log=$(mktemp)
"$@" >"$log" 2>&1 &
command=$!
tail -n +1 -f "$log" &
show=$!
SECONDS=0
while kill -0 "$command" 2>/dev/null && [ "$SECONDS" -lt "${CI_STEP_LIMIT:-1200}" ]; do sleep 1; done
if kill -0 "$command" 2>/dev/null; then
	echo "still running after $SECONDS s: stopped" >>"$log"
	kill "$command"
	status=124
else
	wait "$command"
	status=$?
fi
sleep 1 # the last lines reach `tail`
kill "$show"
if [ "$status" -ne 0 ]; then
	# An annotation holds about 4 KB: the last 12 KB in up to four of them.
	# Left out: a crashed test's leaks, and the tests that ended (of `make test
	# TEST_LOG=1`, so what ran last is listed). Newlines and percent signs are
	# encoded as GitHub expects.
	awk '
		/\+\+\+ leak/ { next }
		match($0, /Test #[0-9]+ /) {
			test = substr($0, RSTART, RLENGTH)
			if (/changed state to Running/) { running[test] = $0; next }
			if (/changed state to/) { delete running[test]; next }
		}
		{ print }
		END { for (test in running) print "unfinished: " running[test] }' "$log" |
		cut -c1-400 | tail -c 12000 | sed 's/%/%25/g; s/\r/%0D/g' | awk -v name="$name" -v status="$status" '
		function flush() { if (body != "") printf "::error title=%s failed (exit %s)::%s\n", name, status, body; body = "" }
		{ if (length(body) + length($0) > 3500) flush(); body = body $0 "%0A" }
		END { flush() }'
fi
rm -f "$log"
exit "$status"
