#!/bin/bash
# Run the iOS smoke test on a booted simulator, and run it once more when
# Flutter misses the VM Service address of the app.
#
# Flutter 3.50 can start the app before it reads the simulator log. It then
# waits for the address forever (https://github.com/flutter/flutter/issues/181771).
# Only that state is retried: the app logged its address and still runs, but
# Flutter did not see the address. A test failure, an app crash or a build error
# fails the script. Remove this script when the pinned Flutter contains the fix,
# flutter/flutter#193142.
#
# Usage: run_ios_smoke_test.sh SIMULATOR_UDID
set -euo pipefail

udid=$1
bundle_id=com.andrewdongminyoo.edgeone.edgeOneIosSmoke
# Seconds that Flutter may wait for the address after it launched the app.
address_limit=${VM_SERVICE_ADDRESS_LIMIT:-180}
# Seconds for each simctl command that looks at the app.
simctl_limit=${SIMCTL_LIMIT:-120}
missed_address=75
log=$(mktemp)
trap 'rm -f "$log"' EXIT

# simctl can hang with the simulator, and macOS has no timeout command.
simctl_spawn() {
	perl -e 'alarm shift; exec @ARGV or exit 127' "$simctl_limit" xcrun simctl spawn "$udid" "$@"
}

# True when the app logged its VM Service address and is still running.
app_is_waiting() {
	local services messages
	services=$(simctl_spawn launchctl list) || return 1
	awk -v id="$bundle_id" '$1 ~ /^[0-9]+$/ && index($3, id) { found = 1 } END { exit !found }' <<<"$services" || return 1
	messages=$(simctl_spawn log show --last 5m --style compact \
		--predicate 'processImagePath ENDSWITH "/Runner" AND eventMessage CONTAINS "The Dart VM service is listening on"') || return 1
	grep -q 'listening on http' <<<"$messages"
}

run_once() {
	local pid waited=0
	: >"$log"
	flutter --verbose test integration_test/smoke_test.dart -d "$udid" --reporter expanded > >(tee "$log") 2>&1 &
	pid=$!
	while kill -0 "$pid" 2>/dev/null; do
		sleep 1
		grep -q 'Waiting for VM Service port to be available' "$log" || continue
		grep -q 'VM Service URL on device' "$log" && break
		waited=$((waited + 1))
		if [ "$waited" -ge "$address_limit" ]; then
			local result=1
			if app_is_waiting; then
				result=$missed_address
			fi
			# Flutter can find the address or end during that check.
			kill -0 "$pid" 2>/dev/null || break
			grep -q 'VM Service URL on device' "$log" && break
			if [ "$result" -ne "$missed_address" ]; then
				echo "::error::Flutter has no VM Service address after $address_limit seconds, and the simulator does not show a running app that logged one."
			fi
			kill "$pid" 2>/dev/null || true
			sleep 5
			kill -9 "$pid" 2>/dev/null || true
			wait "$pid" 2>/dev/null || true
			return "$result"
		fi
	done
	wait "$pid"
}

status=0
run_once || status=$?
if [ "$status" -eq "$missed_address" ]; then
	echo "::warning::Flutter missed the VM Service address (flutter/flutter#181771). Running the smoke test once more."
	status=0
	run_once || status=$?
fi
if [ "$status" -eq "$missed_address" ]; then
	echo "::error::Flutter missed the VM Service address in both attempts."
fi
exit "$status"
