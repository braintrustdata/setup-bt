#!/usr/bin/env bash
# Install and input-validation tests for setup-bt. They need no Braintrust credentials.
# Installs download the real bt release. Tracing is covered by test/e2e.sh.
set -euo pipefail

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-bt-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT
failures=0

pass() { echo "ok   - $1"; }
bad() { echo "FAIL - $1" >&2; failures=$((failures + 1)); }

# run_action <name> [VAR=value ...]: runs setup-bt.sh in a clean env, capturing outputs.
run_action() {
  local name="$1"
  shift
  local dir="$work/$name"
  mkdir -p "$dir/tmp"
  : >"$dir/output"
  : >"$dir/path"
  env -i HOME="$HOME" PATH="$PATH" RUNNER_TEMP="$dir/tmp" \
    GITHUB_OUTPUT="$dir/output" GITHUB_PATH="$dir/path" \
    SETUP_BT_ACTION_PATH="$repo" "$@" \
    bash "$repo/scripts/setup-bt.sh" >"$dir/log" 2>&1
}

output_of() { sed -n "s/^$2=//p" "$work/$1/output"; }

# --- install ---------------------------------------------------------------

if run_action default; then
  bt_path="$(output_of default bt-path)"
  if [[ "$("$bt_path" --version)" == "bt $(output_of default version)" ]]; then
    pass "installs the default version"
  else
    bad "installed bt reports the wrong version"
  fi
  grep -qx "$(dirname "$bt_path")" "$work/default/path" && pass "adds bt to PATH" || bad "bt dir not added to PATH"
else
  bad "default install failed: $(cat "$work/default/log")"
fi

printf 'nodejs 22.0.0\nbt 0.36.0\n' >"$work/.tool-versions"
if run_action version-file INPUT_VERSION_FILE="$work/.tool-versions" && [[ "$(output_of version-file version)" == 0.36.0 ]]; then
  pass "reads .tool-versions"
else
  bad "version-file failed: $(cat "$work/version-file/log")"
fi

printf 'nodejs 22.0.0\r\nbt 0.36.0\r\n' >"$work/crlf.tool-versions"
mkdir -p "$work/crlf" && mv "$work/crlf.tool-versions" "$work/crlf/.tool-versions"
if run_action version-file-crlf INPUT_VERSION_FILE="$work/crlf/.tool-versions" && [[ "$(output_of version-file-crlf version)" == 0.36.0 ]]; then
  pass "reads a .tool-versions file with CRLF line endings"
else
  bad "CRLF version-file failed: $(cat "$work/version-file-crlf/log")"
fi

if ! run_action unknown INPUT_VERSION=0.1.0 && grep -q "not in this setup-bt release's checksum table" "$work/unknown/log"; then
  pass "rejects a version missing from the table without a checksum"
else
  bad "unknown version was not rejected"
fi

if ! run_action canary INPUT_VERSION=canary && grep -q "canary builds are not supported" "$work/canary/log"; then
  pass "rejects canary"
else
  bad "canary was not rejected"
fi

if ! run_action wrong-input-checksum INPUT_CHECKSUM="$(printf '0%.0s' {1..64})" &&
  grep -q "does not match the built-in checksum" "$work/wrong-input-checksum/log"; then
  pass "rejects a checksum input that disagrees with the table"
else
  bad "conflicting checksum input was not rejected"
fi

sed -E 's/"[0-9a-f]{64}"/"0000000000000000000000000000000000000000000000000000000000000000"/' \
  "$repo/checksums.json" >"$work/bad-checksums.json"
if ! run_action tampered SETUP_BT_CHECKSUMS_FILE="$work/bad-checksums.json" &&
  grep -q "checksum mismatch" "$work/tampered/log"; then
  pass "fails when the download does not match the table"
else
  bad "checksum mismatch was not detected"
fi

if ! run_action bad-trace INPUT_TRACE=cursor && grep -q "unsupported trace value" "$work/bad-trace/log"; then
  pass "rejects unsupported trace values"
else
  bad "unsupported trace value was not rejected"
fi

if ! run_action bad-metadata INPUT_TRACE=claude INPUT_METADATA='[1]' && grep -q "must be a JSON object" "$work/bad-metadata/log"; then
  pass "rejects non-object metadata"
else
  bad "non-object metadata was not rejected"
fi

if ((failures)); then
  echo "$failures test(s) failed" >&2
  exit 1
fi
echo "all tests passed"
