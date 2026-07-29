#!/usr/bin/env bash
set -euo pipefail

workdir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
run_dir="${1:-"$workdir/runs/restart_$(date -u +%Y%m%d_%H%M%S)"}"
targets="${TARGETS:-"$workdir/targets.txt"}"
scanner="$workdir/turn_scan"
generator="$workdir/generate_chunk.py"

p="${P:-4000}"
c="${C:-800}"
chunk_lines="${CHUNK_LINES:-200000}"
cred_file="${CRED_FILE:-}"
cred_replace="${CRED_REPLACE:-0}"

if [[ -z "$cred_file" && -f "$workdir/credentials.txt" ]]; then
  cred_file="$workdir/credentials.txt"
fi

cred_args=()
if [[ -n "$cred_file" ]]; then
  cred_args+=("-cred-file" "$cred_file")
fi
if [[ "$cred_replace" == "1" || "$cred_replace" == "true" ]]; then
  cred_args+=("-cred-replace")
fi

mkdir -p "$run_dir"/{chunks,results,done}

exec 9>"$run_dir/runner.lock"
flock -n 9 || exit 0

complete_file="$run_dir/complete"
[[ -f "$complete_file" ]] && exit 0

rebuild_aggregate() {
  local pattern="$1" output="$2" tmp="$2.tmp"
  if find "$run_dir/results" -maxdepth 1 -type f -name "$pattern" -print -quit | grep -q .; then
    find "$run_dir/results" -maxdepth 1 -type f -name "$pattern" -print0 \
      | sort -z \
      | xargs -0 -r cat \
      | sort -u > "$tmp"
    mv "$tmp" "$output"
  else
    rm -f "$tmp" "$output"
  fi
}

config="$run_dir/config.txt"
if [[ ! -f "$config" ]]; then
  {
    echo "started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "targets=$targets"
    echo "chunk_lines=$chunk_lines"
    echo "p=$p"
    echo "c=$c"
    echo "cred_file=$cred_file"
    echo "cred_replace=$cred_replace"
  } > "$config"
fi

summary="$run_dir/summary.tsv"
if [[ ! -f "$summary" ]]; then
  printf 'chunk\tlines\tstatus\tstarted_utc\tfinished_utc\n' > "$summary"
fi

while true; do
  if ! compgen -G "$run_dir/chunks/targets_*" > /dev/null; then
    expected="$(awk -F= '$1 == "estimated_chunks" {print $2}' "$run_dir/plan.txt" 2>/dev/null || true)"
    completed="$(find "$run_dir/done" -maxdepth 1 -type f -name 'targets_*.done' | wc -l)"
    if [[ "${expected:-0}" -gt 0 && "$completed" -ge "$expected" ]]; then
      break
    fi
    if [[ -f "$run_dir/cidrs_input.txt" ]]; then
      python3 "$generator" "$run_dir" --chunk-lines "$chunk_lines" >> "$run_dir/generator.log"
    elif [[ -f "$targets" ]]; then
      split -d -a 4 -l "$chunk_lines" "$targets" "$run_dir/chunks/targets_"
    else
      echo "没有可扫描分块、CIDR 或目标文件: $run_dir" >&2
      exit 1
    fi
  fi

  chunk="$(find "$run_dir/chunks" -maxdepth 1 -type f -name 'targets_*' | sort | head -n 1)"
  if [[ -z "$chunk" ]]; then
    echo "未能生成下一个扫描分块: $run_dir" >&2
    exit 1
  fi
  name="$(basename "$chunk")"
  done_file="$run_dir/done/$name.done"
  if [[ -f "$done_file" ]]; then
    rm -f "$chunk"
    continue
  fi

  lines="$(wc -l < "$chunk")"
  started="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "$name" > "$run_dir/current_chunk.txt"
  echo "$started $name lines=$lines p=$p c=$c" >> "$run_dir/master.log"

  rm -f "$run_dir/turn_results.txt"
  rm -f "$run_dir/turn_protocol_results.txt"
  if (
    cd "$run_dir"
    "$scanner" -quiet -p "$p" -c "$c" -out "$run_dir/turn_results.txt" -proto-out "$run_dir/turn_protocol_results.txt" "${cred_args[@]}" "$chunk"
  ) >> "$run_dir/scanner_summary.log" 2> "$run_dir/last_error.log"; then
    status="ok"
    rm -f "$run_dir/last_error.log"
  else
    status="exit_$?"
  fi

  finished="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$lines" "$status" "$started" "$finished" >> "$summary"
  echo "$finished $name status=$status" >> "$run_dir/master.log"

  if [[ "$status" == "ok" ]]; then
    result_file="$run_dir/results/$name.turn_results.txt"
    proto_file="$run_dir/results/$name.turn_protocol_results.txt"
    if [[ -s "$run_dir/turn_results.txt" ]]; then
      mv "$run_dir/turn_results.txt" "$result_file"
    else
      rm -f "$run_dir/turn_results.txt" "$result_file"
    fi
    if [[ -s "$run_dir/turn_protocol_results.txt" ]]; then
      mv "$run_dir/turn_protocol_results.txt" "$proto_file"
    else
      rm -f "$run_dir/turn_protocol_results.txt" "$proto_file"
    fi
    rebuild_aggregate '*.turn_results.txt' "$run_dir/results_all.txt"
    rebuild_aggregate '*.turn_protocol_results.txt' "$run_dir/protocol_results_all.txt"
    touch "$done_file"
    rm -f "$chunk"
  else
    exit 1
  fi
done

rebuild_aggregate '*.turn_results.txt' "$run_dir/results_all.txt"
rebuild_aggregate '*.turn_protocol_results.txt' "$run_dir/protocol_results_all.txt"
rm -f "$run_dir/current_chunk.txt"
echo "finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$config"
touch "$complete_file"
