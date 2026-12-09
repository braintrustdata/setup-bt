#!/usr/bin/env bash
# wait-for-trace.sh <project> <run id> <case> [jq filter]
# Polls Braintrust with the real bt until a root span tagged with this run and case
# appears and matches the optional jq filter. Uses BT (default: bt on PATH).
set -euo pipefail

project="$1" run_id="$2" case="$3" filter="${4:-true}"
bt="${BT:-bt}"
rows="[]"

for _ in $(seq 1 18); do
  rows="$("$bt" sql --non-interactive --json -p "$project" "
    SELECT span_attributes.name AS name, tags, metadata
    FROM logs
    WHERE created > NOW() - INTERVAL 1 HOUR
      AND is_root
      AND metadata.setup_bt_run = '$run_id'
      AND metadata.setup_bt_case = '$case'
    LIMIT 5" | jq -c '.data')"
  if jq -e --arg run "$run_id" "length > 0 and (.[0] | $filter)" >/dev/null <<<"$rows"; then
    echo "found trace for $case: $(jq -c '.[0] | {name, tags}' <<<"$rows")"
    exit 0
  fi
  sleep 10
done

echo "no matching trace for $case (run $run_id). Last result: $rows" >&2
exit 1
