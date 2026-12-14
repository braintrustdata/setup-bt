#!/usr/bin/env bash
# End-to-end tracing tests: the real bt installed by setup-bt, real Claude Code and
# Codex (Linux and macOS), and real traces read back from Braintrust. No mocks.
#
# Requires:
#   - claude on PATH and able to authenticate (ANTHROPIC_API_KEY or a local login)
#   - on Linux and macOS, codex on PATH and able to authenticate (OPENAI_API_KEY or a local login)
#   - Braintrust auth: BRAINTRUST_API_KEY, or a saved bt login profile
#   - BRAINTRUST_ORG_NAME and SETUP_BT_TEST_PROJECT
# Each agent call is a one-line prompt, so a run costs a few cents.
set -euo pipefail

: "${BRAINTRUST_ORG_NAME:?set BRAINTRUST_ORG_NAME}"
: "${SETUP_BT_TEST_PROJECT:?set SETUP_BT_TEST_PROJECT to a Braintrust project for test traces}"
export BRAINTRUST_ORG_NAME

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-bt-e2e.XXXXXX")"
trap 'rm -rf "$work"' EXIT
[[ "${RUNNER_OS:-}" != Windows ]] || work="$(cygpath -u "$work")"
run_id="setup-bt-e2e-$(date +%s)-$RANDOM"
system_path="$PATH"
failures=0

pass() { echo "ok   - $1"; }
bad() { echo "FAIL - $1" >&2; failures=$((failures + 1)); }

agents=(claude)
[[ "${RUNNER_OS:-}" == Windows ]] || agents+=(codex)
for agent in "${agents[@]}"; do
  command -v "$agent" >/dev/null || { echo "$agent is not on PATH" >&2; exit 1; }
done

# run_action <name> [VAR=value ...]: runs setup-bt.sh like the composite action does.
run_action() {
  local name="$1"
  shift
  local dir="$work/$name"
  mkdir -p "$dir/tmp"
  : >"$dir/output"
  : >"$dir/path"
  env RUNNER_TEMP="$dir/tmp" GITHUB_OUTPUT="$dir/output" GITHUB_PATH="$dir/path" \
    SETUP_BT_ACTION_PATH="$repo" "$@" bash "$repo/scripts/setup-bt.sh" >"$dir/log" 2>&1 || {
    cat "$dir/log" >&2
    return 1
  }
}

output_of() {
  local value
  value="$(sed -n "s/^$2=//p" "$work/$1/output")"
  if [[ "${RUNNER_OS:-}" == Windows && "$2" != version ]]; then
    cygpath -u "$value"
  else
    printf '%s\n' "$value"
  fi
}

# PATH as a runner builds it: later GITHUB_PATH entries come first.
path_after() {
  local name prefix=""
  for name in "$@"; do
    while IFS= read -r line; do prefix="$line:$prefix"; done <"$work/$name/path"
  done
  printf '%s%s' "$prefix" "$system_path"
}

# wait_for_root <case> <jq filter>: polls Braintrust for this run's root span.
wait_for_root() {
  BT="$(output_of install-claude bt-path)" bash "$repo/test/wait-for-trace.sh" \
    "$SETUP_BT_TEST_PROJECT" "$run_id" "$1" "$2"
}

# An input that would run commands if it ever became script text.
canary="$work/pwned"
injection='$(touch '"$canary"')`touch '"$canary"'`;touch '"$canary"
metadata() { printf '{"setup_bt_run":"%s","setup_bt_case":"%s","note":%s}' "$run_id" "$1" "$(jq -Rn --arg v "$injection" '$v')"; }

# --- claude --------------------------------------------------------------------

run_action install-claude INPUT_TRACE=claude INPUT_PROJECT="$SETUP_BT_TEST_PROJECT" \
  INPUT_TAGS=$'setup-bt-e2e,\n'"$run_id" INPUT_METADATA="$(metadata claude)"
wrapper="$(output_of install-claude claude-executable)"
wrapper_dir="$(dirname "$wrapper")"

# claude-code-action prepends the executable's directory to PATH, so do the same.
out="$(cd "$work" && PATH="$wrapper_dir:$system_path" "$wrapper" -p "Reply with exactly: ok" --max-turns 1 </dev/null)"
[[ "$out" == *ok* ]] && pass "claude wrapper runs real claude" || bad "claude output: $out"

if wait_for_root claude '(.tags | index("setup-bt-e2e")) and (.tags | index($run)) and (.name | startswith("Claude Code"))'; then
  pass "claude trace reached Braintrust with tags and metadata"
else
  bad "claude trace not found"
fi

# Per-step env vars override the action inputs.
(cd "$work" && BRAINTRUST_TAGS="setup-bt-e2e-override" BRAINTRUST_ADDITIONAL_METADATA="$(metadata claude-override)" \
  PATH="$wrapper_dir:$system_path" "$wrapper" -p "Reply with exactly: ok" --max-turns 1 </dev/null >/dev/null)
if wait_for_root claude-override '.tags == ["setup-bt-e2e-override"]'; then
  pass "step env vars override inputs"
else
  bad "override trace not found"
fi

# An empty env var clears the input instead of falling back to it.
(cd "$work" && BRAINTRUST_TAGS="" BRAINTRUST_ADDITIONAL_METADATA="$(metadata claude-cleared)" \
  PATH="$wrapper_dir:$system_path" "$wrapper" -p "Reply with exactly: ok" --max-turns 1 </dev/null >/dev/null)
if wait_for_root claude-cleared '((.tags // []) | index("setup-bt-e2e") | not)'; then
  pass "an empty env var clears the input"
else
  bad "cleared-tags trace not found, or it still has the input's tags"
fi

# The wrapper keeps claude's exit code.
set +e
claude --setup-bt-not-a-flag >/dev/null 2>&1
direct=$?
(cd "$work" && PATH="$wrapper_dir:$system_path" "$wrapper" --setup-bt-not-a-flag >/dev/null 2>&1)
wrapped=$?
set -e
[[ "$direct" != 0 && "$wrapped" == "$direct" ]] && pass "keeps claude's exit code ($wrapped)" || bad "exit codes: direct=$direct wrapped=$wrapped"

set +e
missing="$(PATH="/usr/bin:/bin" "$wrapper" -p hi 2>&1)"
code=$?
set -e
[[ "$code" == 127 && "$missing" == *"could not find 'claude'"* ]] && pass "explains a missing claude" || bad "missing claude: $code $missing"

if [[ "${RUNNER_OS:-}" == Windows ]]; then
  if run_action install-codex INPUT_TRACE=codex ||
    ! grep -q 'bt trace run codex hooks currently fail on Windows' "$work/install-codex/log"; then
    bad "Codex tracing should report its Windows limitation"
  else
    pass "explains why Codex tracing is unavailable on Windows"
  fi
else
  # --- codex ---------------------------------------------------------------------

  run_action install-codex INPUT_TRACE=codex INPUT_PROJECT="$SETUP_BT_TEST_PROJECT" \
    INPUT_TAGS="setup-bt-e2e,$run_id" INPUT_METADATA="$(metadata codex-first)"
  # A second setup-bt step in the same job: its shim is found first and must skip the
  # other shim rather than recursing.
  run_action install-codex-2 INPUT_TRACE=codex INPUT_PROJECT="$SETUP_BT_TEST_PROJECT" \
    INPUT_TAGS="setup-bt-e2e,$run_id" INPUT_METADATA="$(metadata codex)"
  codex_path="$(path_after install-codex install-codex-2)"
  [[ "$(PATH="$codex_path" command -v codex)" == "$(output_of install-codex-2 codex-shim)" ]] &&
    pass "codex shim is first on PATH" || bad "codex on PATH is $(PATH="$codex_path" command -v codex)"

  # CODEX_BIN=codex names the shim itself; the shim must resolve past it, not loop.
  out="$(cd "$work" && CODEX_BIN=codex PATH="$codex_path" codex exec --skip-git-repo-check "Reply with exactly: ok" </dev/null 2>/dev/null)"
  [[ "$out" == *ok* ]] && pass "codex shim runs real codex, with CODEX_BIN=codex" || bad "codex output: $out"
  if wait_for_root codex '(.tags | index($run)) and (.name | startswith("codex"))'; then
    pass "codex trace reached Braintrust"
  else
    bad "codex trace not found"
  fi

  # An explicit executable that can't be found is an error, not a silent fallback.
  set +e
  missing="$(cd "$work" && CODEX_BIN=setup-bt-no-such-codex PATH="$codex_path" codex exec hi </dev/null 2>&1)"
  code=$?
  set -e
  [[ "$code" == 127 && "$missing" == *"CODEX_BIN=setup-bt-no-such-codex was not found"* ]] &&
    pass "fails when CODEX_BIN names a missing executable" || bad "missing CODEX_BIN: $code $missing"
fi

[[ ! -e "$canary" ]] && pass "input values are never executed" || bad "an input value was executed"

if ((failures)); then
  echo "$failures e2e test(s) failed" >&2
  exit 1
fi
echo "all e2e tests passed (run id $run_id)"
