#!/bin/bash
# Startup benchmark driver for docs/research/startup-contacts-load.md.
#
# Launches the app on a dedicated benchmark SIMULATOR with `--startup-bench`,
# lets it settle, terminates it, and saves that launch's app log lines.
# Simulator only: it refuses any device whose name does not start with
# "GuessWho-StartupBench".
#
#   run_startup_bench.sh <udid> <cold|warm> <runs> <out-dir> [settle-seconds] [extra-arg]
#
# extra-arg is passed to the app after --startup-bench, e.g.
# --bench-fetch-experiments (give it settle-seconds of 60 or more).
#
# cold: shut the simulator down and boot it again before every launch, so
#       contactsd and the app start from nothing (the host's file cache stays
#       warm; this is as cold as a simulator gets without a host reboot).
# warm: terminate and relaunch the app with the simulator left running (a
#       relaunch).
#
# The app's subsystem must persist info-level logs in that simulator first:
#   xcrun simctl spawn <udid> log config --subsystem com.milestonemade.guesswho \
#     --mode "level:info,persist:info"
set -euo pipefail

udid="$1"
mode="$2"
runs="$3"
out="$4"
settle="${5:-25}"
extra="${6:-}"
bundle="com.milestonemade.guesswho"

name="$(xcrun simctl list devices | grep "$udid" | sed -E 's/^ *(.*) \([0-9A-F-]{36}\).*$/\1/')"
case "$name" in
  GuessWho-StartupBench*) ;;
  *) echo "refusing: device $udid is '$name', not a GuessWho-StartupBench simulator" >&2; exit 2 ;;
esac
echo "benchmark device: $name ($udid), mode=$mode runs=$runs"

mkdir -p "$out"
for i in $(seq 1 "$runs"); do
  if [ "$mode" = "cold" ]; then
    xcrun simctl shutdown "$udid" 2>/dev/null || true
    xcrun simctl boot "$udid"
    xcrun simctl bootstatus "$udid" -b > /dev/null
    sleep 20
  else
    xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
    sleep 3
  fi
  start="$(date '+%Y-%m-%d %H:%M:%S')"
  sleep 1
  if [ -n "$extra" ]; then
    xcrun simctl launch "$udid" "$bundle" --startup-bench "$extra" > /dev/null
  else
    xcrun simctl launch "$udid" "$bundle" --startup-bench > /dev/null
  fi
  sleep "$settle"
  xcrun simctl terminate "$udid" "$bundle" 2>/dev/null || true
  xcrun simctl spawn "$udid" log show --info --style compact --start "$start" \
    --predicate "subsystem == \"$bundle\"" > "$out/$mode-$i.log" 2>/dev/null
  echo "run $i saved: $out/$mode-$i.log ($(wc -l < "$out/$mode-$i.log") lines)"
done
