#!/usr/bin/env bash
set -euo pipefail

base="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
runner="$base/run_scan.sh"
p="${P:-12000}"
c="${C:-1500}"
chunk_lines="${CHUNK_LINES:-300000}"
log="$base/logs/watchdog.log"
queue="$base/queue.txt"

mkdir -p "$base/logs"
touch "$queue"
exec 9>"$base/.watchdog.lock"
flock -n 9 || exit 0

stamp() { date -u +%Y-%m-%dT%H:%M:%SZ; }
done_count() { test -d "$1/done" && find "$1/done" -maxdepth 1 -type f -name 'targets_*.done' 2>/dev/null | wc -l || echo 0; }
expected_count() { awk -F= '$1 == "estimated_chunks" {print $2}' "$1/plan.txt" 2>/dev/null || true; }
is_complete() {
  local run="$1" expected done
  [[ -f "$run/complete" ]] && return 0
  expected="$(expected_count "$run")"
  done="$(done_count "$run")"
  if [[ "${expected:-0}" -gt 0 && "$done" -ge "$expected" ]]; then
    touch "$run/complete"
    return 0
  fi
  return 1
}
is_active() { pgrep -f "run_scan.sh $1" >/dev/null || pgrep -f "turn_scan .*${1}/chunks" >/dev/null; }

echo "$(stamp) watchdog_started pid=$$" >> "$log"
last_state=""
while true; do
  all_done=1
  state="idle"
  while IFS= read -r name || [[ -n "$name" ]]; do
    name="${name%%#*}"
    name="${name#"${name%%[![:space:]]*}"}"
    name="${name%"${name##*[![:space:]]}"}"
    [[ -z "$name" ]] && continue
    run="$base/runs/$name"
    if [[ ! -d "$run" ]]; then
      state="missing:$name"
      all_done=0
      continue
    fi
    if ! is_complete "$run"; then
      all_done=0
      state="running:$name"
      is_active "$run" || {
        echo "$(stamp) starting scan run=$run p=$p c=$c chunk_lines=$chunk_lines" >> "$log"
        setsid env TARGETS="$run/targets.txt" P="$p" C="$c" CHUNK_LINES="$chunk_lines" "$runner" "$run" >> "$run/watchdog_runner.log" 2>&1 < /dev/null &
      }
      break
    fi
  done < "$queue"
  if [[ "$state" != "$last_state" ]]; then
    if [[ "$all_done" -eq 1 ]]; then
      echo "$(stamp) queue_idle" >> "$log"
    elif [[ "$state" == missing:* ]]; then
      echo "$(stamp) queue_task_missing name=${state#missing:}" >> "$log"
    fi
    last_state="$state"
  fi
  sleep 60
done
