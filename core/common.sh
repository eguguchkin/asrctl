# shellcheck shell=bash
# ── common helpers: log/errors/numbers (core, engine-independent) ───────────

# Purpose: prints "== text" with ANSI framing (a step header).
#
# @param 1..N: string[] # text (concatenated)
# @stdout string        # an "== …" line
log() { printf '\n\033[1;36m== %s\033[0m\n' "$*"; }

# Purpose: a warning to stderr (yellow).
warn() { printf '\033[1;33m!! %s\033[0m\n' "$*" >&2; }

# Purpose: a loud refusal with an action recipe; rc 1 (a user error;
#   conventions: 1 — user, >=2 — internal).
#
# @param 1..N: string[] # message + recipe
# @stderr string
# @returns never
die() {
  printf '\033[1;31m✗ %s\033[0m\n' "$*" >&2
  exit 1
}

# Purpose: an internal error (a bug, not the user) — rc 2.
die2() {
  printf '\033[1;31m✗ internal error: %s\033[0m\n' "$*" >&2
  exit 2
}

# Purpose: is the string an integer?
#
# @param 1: string
# @returns integer   # 0 = integer
isint() { case "$1" in '' | *[!0-9]*) return 1 ;; *) return 0 ;; esac }

# Purpose: a yes/no confirmation; non-TTY without ASSUME_YES — auto-no.
#
# @param 1: string   # the question
# @stdout string    # the question
# @returns integer  # 0 = yes
ask() {
  [ "${ASSUME_YES:-0}" = 1 ] && return 0
  [ -t 0 ] || return 1
  printf '%s [y/N] ' "$1"
  read -r a
  case "$a" in y | Y | yes | Yes) return 0 ;; *) return 1 ;; esac
}

# Purpose: a timestamp for file names (logs, smoke audio).
#
# @stdout string    # YYYYmmdd-HHMMSS
# @returns integer
ts() { date +%Y%m%d-%H%M%S; }

# Purpose: free RAM in whole GiB — MemAvailable (the Halo unified pool).
#
# Limitations/assumptions: the /proc/meminfo path is overridden by
#   ASRCTL_MEMINFO (tests); fractional values are floored.
#
# @stdout integer    # whole GiB
# @returns integer   # always 0 (missing file — die2)
ram_available_gib() {
  local f="${ASRCTL_MEMINFO:-/proc/meminfo}" kb
  kb=$(awk '/^MemAvailable:/ {print $2; exit}' "$f" 2>/dev/null) || true
  [ -n "$kb" ] || die2 "cannot read MemAvailable from $f"
  echo $((kb / 1048576))
}

# Purpose: JSON-escaping a string — quotes, backslash, newlines.
#
# @param 1: string
# @stdout string    # the escaped string WITHOUT outer quotes
# @returns integer
json_escape() {
  printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | awk '{printf "%s\\n", $0} END {printf ""}' | sed -e 's/\\n$//'
}

# Purpose: a JSON field of a flat object (or one-level nested path) via python3
#   stdlib — the /health body is nested JSON, grep is not enough here.
#
# @param 1: string    # the JSON body
# @param 2: string[]  # keys path, e.g. asr device
# @stdout string     # the value ('' = missing/null)
# @returns integer   # always 0 (bad JSON → '')
json_field() {
  local body="$1"
  shift
  printf '%s' "$body" | ASRCTL_KEYS="$*" python3 -c '
import json, os, sys
try:
    v = json.load(sys.stdin)
    for k in os.environ["ASRCTL_KEYS"].split():
        v = v[k]
    if isinstance(v, bool):
        print("true" if v else "false")
    elif v is None:
        print("")
    else:
        print(v)
except Exception:
    print("")
' 2>/dev/null
  return 0
}
