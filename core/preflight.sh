# shellcheck shell=bash
# ── preflight: dependencies (bare machine, targeted sudo) + port ────────────

# Purpose: raise the missing dependencies of a bare Ubuntu (idempotent):
#   python3/git/curl are assumed (Ubuntu base; git/curl checked honestly),
#   ffmpeg via apt when missing (sudo — targeted), uv into ~/.local/bin
#   (no sudo, the official installer).
#
# @returns never
preflight_deps() {
  command -v python3 >/dev/null || die "python3 not found — asrctl needs it (preinstalled on Ubuntu)"
  command -v git >/dev/null || die "git not found — sudo apt-get install git"
  command -v curl >/dev/null || die "curl not found — sudo apt-get install curl"
  if ! command -v ffmpeg >/dev/null; then
    log "ffmpeg not found — installing (sudo apt-get, targeted)"
    if ! { sudo apt-get update -qq && sudo apt-get install -y ffmpeg; }; then
      die "ffmpeg install failed — install manually: sudo apt-get install ffmpeg"
    fi
  fi
  preflight_uv
}

# Purpose: uv present? If not — the official installer (no sudo; lands in
#   ~/.local/bin). PATH for the current shell gets a patch on the spot.
#
# @returns never
preflight_uv() {
  if ! command -v uv >/dev/null && [ ! -x "$HOME/.local/bin/uv" ]; then
    log "uv not found — installing into ~/.local/bin (no sudo)"
    curl -LsSf https://astral.sh/uv/install.sh | sh ||
      die "uv install failed — see https://docs.astral.sh/uv/"
  fi
  if ! command -v uv >/dev/null; then
    PATH="$HOME/.local/bin:$PATH"
    command -v uv >/dev/null || die "uv is not on PATH after install — open a new shell and retry"
  fi
}

# Purpose: GPU readiness for GPU profiles — an honest gate: /dev/kfd writable
#   → OK; readable-but-not-writable → a recipe (groups); no /dev/kfd → the
#   profile will run on CPU (a warning, not a refusal: the app falls back).
#
# @returns never
preflight_gpu() {
  if [ ! -e /dev/kfd ]; then
    warn "no /dev/kfd — not a ROCm machine; '$ASRCTL_PROFILE_ID' will run on CPU"
    return 0
  fi
  if [ ! -w /dev/kfd ]; then
    warn "no write access to /dev/kfd — the GPU will be skipped (CPU fallback).
    Recipe: sudo usermod -aG \"\$(stat -c %g /dev/kfd)\" \"\$(id -un)\" + re-login"
  fi
}

# Purpose: is the port free? If something already answers on bind:port —
#   refuse with a recipe (possibly our own live stack — then asrctl stop).
#
# @param 1: string   # the port
# @returns never
preflight_port() {
  if curl -fsS --max-time 2 "http://127.0.0.1:$1/" >/dev/null 2>&1; then
    die "port $1 already answers — if it is the asrctl stack: asrctl stop; otherwise free the port (asrctl start --port N)"
  fi
}
