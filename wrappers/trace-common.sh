# shellcheck shell=bash
# Shared logic for the setup-bt tracing wrappers. This file is static: it reads settings
# from data files next to it at runtime, so input values never become script text.
#
# Layout written by setup-bt.sh:
#   <root>/bin/bt
#   <root>/lib/trace-common.sh
#   <root>/settings/{project,root-name,tags,metadata,parent}
#   <root>/claude/bt-claude  or  <root>/codex/codex

SETUP_BT_MARKER="setup-bt-trace-wrapper"

_setup_bt_read() {
  # Prints a setting's value, or nothing if it is unset.
  local file="$SETUP_BT_ROOT/settings/$1"
  [[ -f "$file" ]] && cat "$file"
  return 0
}

_setup_bt_default_env() {
  # Exports <var> from the settings file unless the step set it, so per-step env vars
  # override the action inputs. A variable set to an empty value clears the setting;
  # it is unset because bt rejects some empty values (for example an empty tag).
  local var="$1" setting="$2" value
  if [[ -n "${!var+set}" ]]; then
    [[ -z "${!var}" ]] && unset "$var"
    return 0
  fi
  value="$(_setup_bt_read "$setting")"
  [[ -n "$value" ]] && export "$var=$value"
  return 0
}

_setup_bt_is_wrapper() {
  local file="$1"
  # The Windows executable sits beside the Bash wrapper it launches.
  if [[ -f "$SETUP_BT_ROOT/settings/bash" && "$file" == *.[eE][xX][eE] ]]; then
    file="${file%.*}"
  fi
  head -c 512 "$file" 2>/dev/null | grep -q "$SETUP_BT_MARKER"
}

_setup_bt_find_agent() {
  # Finds the real agent on PATH, skipping this wrapper's directory and any other
  # setup-bt wrapper (for example from a second setup-bt step in the same job).
  local name="$1" self_dir="$2" dir resolved candidate IFS=:
  local candidates=("$name")
  local windows=false
  if [[ -f "$SETUP_BT_ROOT/settings/bash" ]]; then
    windows=true
    case "$name" in
      *.[eE][xX][eE] | *.[cC][mM][dD] | *.[bB][aA][tT]) ;;
      *) candidates=("$name.exe" "$name.cmd" "$name.bat") ;;
    esac
  fi
  for dir in $PATH; do
    [[ -n "$dir" ]] || continue
    resolved="$(cd "$dir" 2>/dev/null && pwd -P)" || continue
    [[ "$resolved" == "$self_dir" ]] && continue
    for candidate in "${candidates[@]}"; do
      if [[ -f "$resolved/$candidate" ]] && { $windows || [[ -x "$resolved/$candidate" ]]; } &&
        ! _setup_bt_is_wrapper "$resolved/$candidate"; then
        printf '%s\n' "$resolved/$candidate"
        return 0
      fi
    done
  done
  return 1
}

setup_bt_run_traced() {
  # setup_bt_run_traced <agent> <bin-env-var> <self-dir> [agent args...]
  local agent="$1" bin_var="$2" self_dir="$3" real parent
  shift 3
  local bt="$SETUP_BT_ROOT/bin/bt"
  local windows=false
  if [[ -f "$SETUP_BT_ROOT/settings/bash" ]]; then
    windows=true
    bt="$bt.exe"
  fi

  real="${!bin_var:-}"
  if $windows && [[ -n "$real" ]]; then
    real="$(cygpath -u -- "$real")"
  fi
  # A bare name such as CODEX_BIN=codex is resolved on PATH, where it may be this
  # wrapper. A name that resolves to a setup-bt wrapper falls back to the PATH
  # search below; a name that resolves to nothing is an error, so a job never
  # silently runs a different agent than the one it chose.
  if [[ -n "$real" && "$real" != */* ]]; then
    local name="$real"
    if $windows; then
      real="$(_setup_bt_find_agent "$name" "$self_dir")" || real=""
    else
      real="$(command -v -- "$name")" || real=""
    fi
    if [[ -z "$real" ]]; then
      echo "setup-bt: $bin_var=$name was not found on PATH." >&2
      exit 127
    fi
  fi
  if [[ -n "$real" ]] && _setup_bt_is_wrapper "$real"; then
    real=""
  fi
  if [[ -z "$real" ]]; then
    real="$(_setup_bt_find_agent "$agent" "$self_dir")" || {
      echo "setup-bt: could not find '$agent' on PATH. Install it before this step, or set $bin_var." >&2
      exit 127
    }
  fi

  # An agent started inside a traced run (for example a nested codex) runs untraced
  # rather than starting a second managed run.
  if [[ -n "${SETUP_BT_TRACE_ACTIVE:-}" ]]; then
    exec "$real" "$@"
  fi
  export SETUP_BT_TRACE_ACTIVE=1
  if $windows; then
    real="$(cygpath -w -- "$real")"
    # Git Bash otherwise rewrites path-like strings in arguments and settings.
    export MSYS2_ARG_CONV_EXCL='*'
    export MSYS2_ENV_CONV_EXCL="${MSYS2_ENV_CONV_EXCL:+$MSYS2_ENV_CONV_EXCL;}$bin_var;BRAINTRUST_DEFAULT_PROJECT;BRAINTRUST_TAGS;BRAINTRUST_ADDITIONAL_METADATA;BRAINTRUST_ROOT_SPAN_NAME"
  fi
  export "$bin_var=$real"

  _setup_bt_default_env BRAINTRUST_DEFAULT_PROJECT project
  _setup_bt_default_env BRAINTRUST_TAGS tags
  _setup_bt_default_env BRAINTRUST_ADDITIONAL_METADATA metadata
  _setup_bt_default_env BRAINTRUST_ROOT_SPAN_NAME root-name

  if [[ -n "${SETUP_BT_PARENT+set}" ]]; then
    parent="$SETUP_BT_PARENT"
  else
    parent="$(_setup_bt_read parent)"
  fi
  if [[ -n "$parent" ]]; then
    exec "$bt" trace run --parent "$parent" "$agent" -- "$@"
  fi
  exec "$bt" trace run "$agent" -- "$@"
}
