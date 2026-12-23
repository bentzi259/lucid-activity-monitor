#!/bin/zsh
# Soak test: runs the installed app for HOURS (default 24) with sampling forced on, even while the
# screen is locked, and logs the app's and the helper's cost every 5 minutes to soak/soak-<start>.csv.
# A release build removes every LUCID_* variable unless LUCID_DIAGNOSTICS=1, so this script sets it.
# Closing the app window quits the app and ends the test early (the log then says alive=no).
set -u
cd "${0:A:h}/.."
HOURS=${HOURS:-24}
A=${LUCID_APP:-/Applications/Lucid.app/Contents/MacOS/Lucid}
STAMP=$(date +%Y%m%d-%H%M)
LOG=soak/soak-$STAMP.csv
mkdir -p soak
LUCID_DIAGNOSTICS=1 LUCID_ALWAYS_SAMPLE=1 "$A" > soak/app-$STAMP.log 2>&1 &
PID=$!
# Starting with LUCID_DIAGNOSTICS=1 is what keeps LUCID_ALWAYS_SAMPLE in the app's environment (see Diagnostics.swift).
sleep 5
if ! kill -0 $PID 2>/dev/null; then echo "ERROR: the app exited at start (see soak/app-$STAMP.log)" >&2; exit 1; fi
echo "time,app_elapsed,app_rss_kb,app_cpu_time,app_threads,helper_pid,helper_rss_kb,helper_cpu_time" > "$LOG"
end=$(( $(date +%s) + HOURS * 3600 ))
while kill -0 $PID 2>/dev/null && (( $(date +%s) < end )); do
  a=$(ps -o etime=,rss=,time= -p $PID | awk '{print $1","$2","$3}')
  th=$(( $(ps -M -p $PID | wc -l) - 1 ))
  hp=$(pgrep -x LucidHelper | head -1)
  h=$( [[ -n "$hp" ]] && ps -o rss=,time= -p $hp | awk '{print $1","$2}' || echo ",")
  echo "$(date +%FT%T),$a,$th,${hp:-},$h" >> "$LOG"
  sleep 300
done
alive=$(kill -0 $PID 2>/dev/null && echo yes || echo no)
echo "# end $(date +%FT%T) app_alive=$alive" >> "$LOG"
[[ $alive == yes ]] && kill $PID
