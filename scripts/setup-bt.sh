#!/usr/bin/env bash
# Installs a pinned, checksum-verified bt and optionally writes tracing wrappers.
#
# All configuration arrives through INPUT_* environment variables. Input values are
# written to data files and never become shell script text.
set -euo pipefail

ACTION_PATH="${SETUP_BT_ACTION_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
CHECKSUMS_FILE="${SETUP_BT_CHECKSUMS_FILE:-$ACTION_PATH/checksums.json}"
RELEASE_BASE_URL="${SETUP_BT_RELEASE_BASE_URL:-https://github.com/braintrustdata/bt/releases/download}"

fail() {
  echo "::error title=setup-bt::$*" >&2
  exit 1
}

warn() {
  echo "::warning title=setup-bt::$*" >&2
}

set_output() {
  if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf '%s=%s\n' "$1" "$2" >>"$GITHUB_OUTPUT"
  else
    printf '%s=%s\n' "$1" "$2"
  fi
}

add_path() {
  if [[ -n "${GITHUB_PATH:-}" ]]; then
    printf '%s\n' "$1" >>"$GITHUB_PATH"
  fi
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

# checksums.json is kept in canonical `jq --indent 2 -S` form (CI enforces this), so
# it can be read with awk and the action needs no jq, node or python on the runner.
default_version() {
  awk -F'"' '/^  "default": "/ { print $4; exit }' "$CHECKSUMS_FILE"
}

lookup_checksum() {
  local version="$1" target="$2"
  awk -F'"' -v version="$version" -v target="$target" '
    /^    "[^"]+": \{$/ { in_version = ($2 == version); next }
    /^    \}/ { in_version = 0; next }
    in_version && /^      "[^"]+": "[0-9a-f]{64}",?$/ && $2 == target { print $4; exit }
  ' "$CHECKSUMS_FILE"
}

resolve_version() {
  local version file line
  version="$(trim "${INPUT_VERSION:-}")"
  if [[ -z "$version" && -n "${INPUT_VERSION_FILE:-}" ]]; then
    file="$INPUT_VERSION_FILE"
    [[ -f "$file" ]] || fail "version-file not found: $file"
    if [[ "$(basename "$file")" == ".tool-versions" ]]; then
      line="$(grep -E '^[[:space:]]*bt[[:space:]]+' "$file" | head -n 1 || true)"
      [[ -n "$line" ]] || fail "no 'bt <version>' line in $file"
      version="$(trim "$(awk '{ print $2 }' <<<"$line")")"
    else
      version="$(trim "$(head -n 1 "$file")")"
    fi
  fi
  if [[ -z "$version" ]]; then
    version="$(default_version)"
    [[ -n "$version" ]] || fail "could not read the default version from $CHECKSUMS_FILE"
  fi
  version="${version#v}"
  if [[ ! "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    fail "unsupported bt version '$version'. Use a stable release such as 0.36.0; canary builds are not supported."
  fi
  printf '%s' "$version"
}

is_musl() {
  [[ -f /etc/alpine-release ]] && return 0
  grep -qi musl < <(ldd --version 2>&1 || true)
}

resolve_target() {
  local os="${RUNNER_OS:-}" arch="${RUNNER_ARCH:-}"
  if [[ -z "$os" ]]; then
    case "$(uname -s)" in
      Linux) os=Linux ;;
      Darwin) os=macOS ;;
      MINGW* | MSYS* | CYGWIN*) os=Windows ;;
      *) fail "unsupported OS: $(uname -s)" ;;
    esac
  fi
  if [[ -z "$arch" ]]; then
    case "$(uname -m)" in
      x86_64 | amd64) arch=X64 ;;
      arm64 | aarch64) arch=ARM64 ;;
      *) fail "unsupported CPU: $(uname -m)" ;;
    esac
  fi
  case "$os/$arch" in
    Linux/X64)
      if is_musl; then echo x86_64-unknown-linux-musl; else echo x86_64-unknown-linux-gnu; fi
      ;;
    Linux/ARM64)
      is_musl && fail "bt does not publish a Linux arm64 musl build"
      echo aarch64-unknown-linux-gnu
      ;;
    macOS/X64) echo x86_64-apple-darwin ;;
    macOS/ARM64) echo aarch64-apple-darwin ;;
    Windows/X64) echo x86_64-pc-windows-msvc ;;
    Windows/ARM64) echo aarch64-pc-windows-msvc ;;
    *) fail "unsupported runner: $os $arch" ;;
  esac
}

sha256_of() {
  # Read from stdin: given a path containing backslashes (Windows), GNU sha256sum
  # prefixes its output with "\".
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum <"$1" | awk '{ print $1 }'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 <"$1" | awk '{ print $1 }'
  else
    fail "neither sha256sum nor shasum is available"
  fi
}

write_setting() {
  # write_setting <dir> <name> <value>: stores a value as a data file. Empty values are skipped.
  [[ -n "$3" ]] || return 0
  printf '%s' "$3" >"$1/$2"
}

setup_trace() {
  local root="$1" agent="$2" target="$3" settings tags metadata wrapper wrapper_path wrapper_dir bash_path
  settings="$root/settings"
  mkdir -p "$settings" "$root/lib"
  cp "$ACTION_PATH/wrappers/trace-common.sh" "$root/lib/trace-common.sh"

  # Tags: accept newline- or comma-separated values; bt reads comma-separated tags.
  tags="$(printf '%s' "${INPUT_TAGS:-}" | tr '\r\n' ',,' | awk -v RS=, '
    { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); if (length) { out = out (n++ ? "," : "") $0 } }
    END { printf "%s", out }')"

  metadata="$(trim "${INPUT_METADATA:-}")"
  if [[ -n "$metadata" ]]; then
    if command -v jq >/dev/null 2>&1; then
      jq -e 'type == "object"' >/dev/null 2>&1 <<<"$metadata" || fail "metadata must be a JSON object"
    elif [[ "$metadata" != \{* ]]; then
      fail "metadata must be a JSON object"
    fi
  fi

  if [[ -n "${INPUT_ROOT_NAME:-}" ]]; then
    warn "root-name sets BRAINTRUST_ROOT_SPAN_NAME, which bt ignores until it supports root span names (0.36.0 does not)."
  fi

  write_setting "$settings" project "${INPUT_PROJECT:-}"
  write_setting "$settings" root-name "${INPUT_ROOT_NAME:-}"
  write_setting "$settings" tags "$tags"
  write_setting "$settings" metadata "$metadata"
  write_setting "$settings" parent "$(trim "${INPUT_PARENT:-}")"

  case "$agent" in
    claude) wrapper=bt-claude ;;
    codex) wrapper=codex ;;
  esac
  wrapper_dir="$root/$agent"
  mkdir -p "$wrapper_dir"
  wrapper_path="$wrapper_dir/$wrapper"
  cp "$ACTION_PATH/wrappers/$wrapper" "$wrapper_path"
  chmod +x "$wrapper_path"

  if [[ "$target" == *windows* ]]; then
    command -v cygpath >/dev/null 2>&1 || fail "Windows tracing requires Git Bash"
    bash_path="$(command -v bash)"
    write_setting "$settings" bash "$(cygpath -w "${bash_path%.exe}.exe")"
    # A native launcher lets PowerShell and the Claude Agent SDK invoke the same
    # Bash wrapper directly, with the argument vector preserved.
    SETUP_BT_LAUNCHER_SOURCE="$(cygpath -w "$ACTION_PATH/wrappers/windows-launcher.cs")" \
      SETUP_BT_LAUNCHER_PATH="$(cygpath -w "$wrapper_path.exe")" \
      powershell.exe -NoProfile -NonInteractive -Command \
      '$ErrorActionPreference = "Stop"; Add-Type -LiteralPath $env:SETUP_BT_LAUNCHER_SOURCE -OutputAssembly $env:SETUP_BT_LAUNCHER_PATH -OutputType ConsoleApplication' \
      </dev/null || fail "could not compile the Windows tracing launcher"
    wrapper_path="$(cygpath -w "$wrapper_path.exe")"
    wrapper_dir="$(cygpath -w "$wrapper_dir")"
  fi

  case "$agent" in
    claude) set_output claude-executable "$wrapper_path" ;;
    codex)
      add_path "$wrapper_dir"
      set_output codex-shim "$wrapper_path"
      ;;
  esac
}

main() {
  local trace version target ext expected supplied url tmp archive actual root bin_dir bt_path

  trace="$(trim "${INPUT_TRACE:-}")"
  case "$trace" in
    "" | claude | codex) ;;
    *) fail "unsupported trace value '$trace'. Supported values: claude, codex" ;;
  esac

  version="$(resolve_version)"
  target="$(resolve_target)"
  case "$target" in
    *windows*) ext=zip ;;
    *) ext=tar.gz ;;
  esac
  if [[ "$trace" == codex && "$target" == *windows* ]]; then
    fail "bt trace run codex hooks currently fail on Windows. Use a Linux or macOS runner for Codex tracing."
  fi

  expected="$(lookup_checksum "$version" "$target")"
  supplied="$(trim "${INPUT_CHECKSUM:-}" | tr '[:upper:]' '[:lower:]')"
  supplied="${supplied#sha256:}"
  if [[ -n "$supplied" && ! "$supplied" =~ ^[0-9a-f]{64}$ ]]; then
    fail "checksum must be a 64-character hex SHA-256"
  fi
  if [[ -z "$expected" ]]; then
    [[ -n "$supplied" ]] || fail "bt $version ($target) is not in this setup-bt release's checksum table. Upgrade setup-bt, or pass the archive's SHA-256 as the checksum input."
    expected="$supplied"
  elif [[ -n "$supplied" && "$supplied" != "$expected" ]]; then
    fail "the checksum input does not match the built-in checksum for bt $version ($target)"
  fi

  url="$RELEASE_BASE_URL/v$version/bt-$target.$ext"
  tmp="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-bt-download.XXXXXX")"
  archive="$tmp/bt-$target.$ext"
  echo "Downloading $url"
  curl --fail --silent --show-error --location --retry 3 --retry-all-errors \
    --proto '=https' --tlsv1.2 --output "$archive" "$url" ||
    fail "failed to download $url"

  actual="$(sha256_of "$archive")"
  if [[ "$actual" != "$expected" ]]; then
    fail "checksum mismatch for bt-$target.$ext: expected $expected, got $actual"
  fi
  echo "Verified SHA-256 $actual"

  root="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/setup-bt.XXXXXX")"
  bin_dir="$root/bin"
  mkdir -p "$bin_dir"
  if [[ "$ext" == zip ]]; then
    if command -v unzip >/dev/null 2>&1; then
      unzip -q -o "$archive" -d "$tmp/extract"
    else
      SETUP_BT_ARCHIVE="$(cygpath -w "$archive")" SETUP_BT_DEST="$(cygpath -w "$tmp/extract")" \
        powershell.exe -NoProfile -NonInteractive -Command \
        'Expand-Archive -LiteralPath $env:SETUP_BT_ARCHIVE -DestinationPath $env:SETUP_BT_DEST -Force' \
        </dev/null || fail "failed to extract $archive"
    fi
    cp "$tmp/extract/bt.exe" "$bin_dir/bt.exe"
    bt_path="$bin_dir/bt.exe"
  else
    mkdir -p "$tmp/extract"
    tar -xzf "$archive" -C "$tmp/extract"
    cp "$tmp/extract/bt-$target/bt" "$bin_dir/bt"
    chmod +x "$bin_dir/bt"
    bt_path="$bin_dir/bt"
  fi
  rm -rf "$tmp"

  "$bt_path" --version || fail "the installed bt failed to run"

  if [[ "$target" == *windows* ]] && command -v cygpath >/dev/null 2>&1; then
    add_path "$(cygpath -w "$bin_dir")"
    set_output bt-path "$(cygpath -w "$bt_path")"
  else
    add_path "$bin_dir"
    set_output bt-path "$bt_path"
  fi
  set_output version "$version"

  if [[ -n "$trace" ]]; then
    setup_trace "$root" "$trace" "$target"
  fi
}

main "$@"
