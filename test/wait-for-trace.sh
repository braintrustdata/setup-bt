#!/usr/bin/env bash
# wait-for-trace.sh <project> <run id> <case> [jq filter]
# Polls Braintrust with the real bt until a root span tagged with this run and case
# appears and matches the optional jq filter. Uses BT (default: bt on PATH).
set -uo pipefail

project="$1" run_id="$2" case="$3" filter="${4:-true}"
bt="${BT:-bt}"
raw=""

for _ in $(seq 1 18); do
  if raw="$("$bt" sql --non-interactive --json -p "$project" "
    SELECT span_attributes.name AS name, tags, metadata
    FROM logs
    WHERE created > NOW() - INTERVAL 1 HOUR
      AND is_root
      AND metadata.setup_bt_run = '$run_id'
      AND metadata.setup_bt_case = '$case'
    LIMIT 5" 2>&1)" &&
    jq -e --arg run "$run_id" ".data | length > 0 and (.[0] | $filter)" >/dev/null 2>&1 <<<"$raw"; then
    echo "found trace for $case: $(jq -c '.data[0] | {name, tags}' <<<"$raw")"
    exit 0
  fi
  # Retrying can't fix a key that can't see the project, which bt reports the same
  # way as a missing project. Only bt's error field is checked, so IDs in a
  # successful response can't look like an auth error.
  error="$(jq -r '.error.message // empty' 2>/dev/null <<<"$raw" || true)"
  if grep -q -i -E 'requires a project|unauthorized|forbidden|permission' <<<"$error"; then
    echo "bt sql failed for $case; check the key's access to project '$project':" >&2
    echo "$raw" >&2
    exit 1
  fi
  sleep 10
done

echo "no matching trace for $case (run $run_id). Last bt sql output:" >&2
echo "$raw" >&2
exit 1
