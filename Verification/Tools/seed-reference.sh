#!/bin/sh
set -eu
# Both inputs must refer to a disposable synthetic iPhone simulator. No phone or cloud access.
device=$1
root=$(xcrun simctl get_app_container "$device" com.eastonplace.noop data)
case "$root" in */CoreSimulator/Devices/"$device"/data/Containers/Data/Application/*) ;; *) exit 2;; esac
directory="$root/Library/Application Support"
test ! -e "$directory/Reference204"
reference=$(find "$directory/OpenWhoop" -name 'whoop-demo-v5-????????.sqlite' -type f -print | sort | tail -1)
test -n "$reference"
mkdir -p "$directory/Reference204/OpenWhoop"
sqlite3 -readonly "$reference" ".backup '$directory/Reference204/OpenWhoop/whoop.sqlite'"
score=$(sqlite3 -readonly "$reference" "SELECT CAST(round(recovery) AS INTEGER) FROM dailyMetric WHERE deviceId='my-whoop' ORDER BY day DESC LIMIT 1")
test -n "$score"
echo "Prepared simulator reference from $(basename "$reference")"
echo "Run both measurements with NOOP_REFERENCE_RECOVERY=$score"
