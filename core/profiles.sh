# shellcheck shell=bash
# ── profiles: <id>.sh with ASRCTL_* variables (genctl pattern) ───────────────
# A profile = model + backend + the torch stack it needs. GPU profiles
# (ASRCTL_TORCH_INDEX set) install ROCm wheels; the app itself falls back to
# CPU if the accelerator is not usable.

# Purpose: source profiles/<id>.sh into the current shell and verify its id.
#
# @param 1: string    # profile id
# @returns never     # missing/broken profile → die rc 1
profile_load() {
  local f="$PROFILES_DIR/$1.sh"
  [ -f "$f" ] || die "unknown profile '$1' — list: asrctl profiles"
  # shellcheck disable=SC1090
  source "$f"
  [ "${ASRCTL_PROFILE_ID:-}" = "$1" ] ||
    die2 "profile file $f does not define ASRCTL_PROFILE_ID=$1"
}

# Purpose: the profile ids (sorted, one per line). A pure function.
#
# @stdout string[]
# @returns integer   # always 0
profile_list() {
  local f
  for f in "$PROFILES_DIR"/*.sh; do
    [ -e "$f" ] || continue
    basename "$f" .sh
  done
}
