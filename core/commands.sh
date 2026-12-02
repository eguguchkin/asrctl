# shellcheck shell=bash
# ── commands: install/start/stop/status/profiles/pull/transcribe/logs/
#    watch/doctor/update/uninstall ────────────────────────────────────────────
# Contracts: start is the whole cycle (preflight → install-if-needed →
# pull-if-needed → canon → unit → health → smoke); transcribe/pull never
# start the server themselves (refusal with a recipe).

# Purpose: the install core shared by cmd_install and cmd_start — idempotent
#   (each step prints "present" and costs a probe when done).
#
# @returns never
ensure_install() {
  preflight_deps
  engine_venv
  engine_upstream
  engine_torch
  engine_reqs
  engine_key
}

# Purpose: cmd install [profile] [--yes] — the bare-machine bootstrap.
#
# @param 1: string    # optional profile id (default v4; the torch stack
#                     # depends on it)
# @flags --yes
# @returns never
cmd_install() {
  local usage="usage: asrctl install [profile] [--yes]"
  local profile=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --yes)
      # shellcheck disable=SC2034  # read by ask() from common.sh
      ASSUME_YES=1
      shift
      ;;
    -*) die "install: unknown flag '$1' — $usage" ;;
    *)
      [ -z "$profile" ] || die "$usage"
      profile="$1"
      shift
      ;;
    esac
  done
  [ -n "$profile" ] || profile="v4"
  profile_load "$profile"
  preflight_gpu
  ensure_install
  echo
  log "Install done — next: asrctl start $ASRCTL_PROFILE_ID"
}

# Purpose: cmd start [profile] [flags] — the full cycle (see the header).
#   A repeated start with a live service is refused (explicitness; profile
#   switching goes through stop + start).
#
# @param 1: string     # optional profile id (default: the canon profile or v4)
# @flags --port N --bind A --no-autostart --yes --hf-token T
# @returns never
cmd_start() {
  local usage="usage: asrctl start [profile] [--port N] [--bind A] [--no-autostart] [--yes] [--hf-token T]"
  local profile="" port="${ASRCTL_PORT_DEFAULT}" bind="${ASRCTL_BIND_DEFAULT}" no_autostart=0 hf_token_arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --port)
      [ $# -ge 2 ] || die "$usage"
      port="$2"
      isint "$port" || die "start: --port is not a number: $port"
      shift 2
      ;;
    --bind)
      [ $# -ge 2 ] || die "$usage"
      bind="$2"
      shift 2
      ;;
    --no-autostart)
      no_autostart=1
      shift
      ;;
    --yes)
      # shellcheck disable=SC2034  # read by ask() from common.sh
      ASSUME_YES=1
      shift
      ;;
    --hf-token)
      [ $# -ge 2 ] || die "$usage"
      hf_token_arg="$2"
      shift 2
      ;;
    --hf-token=*)
      hf_token_arg="${1#*=}"
      shift
      ;;
    -*) die "start: unknown flag '$1' — $usage" ;;
    *)
      [ -z "$profile" ] || die "$usage"
      profile="$1"
      shift
      ;;
    esac
  done
  [ -n "$profile" ] || profile=$(canon_get ASRCTL_PROFILE)
  [ -n "$profile" ] || profile="v4"
  profile_load "$profile"

  preflight_port "$port"
  preflight_gpu
  ensure_install

  if [ -n "$hf_token_arg" ]; then
    hf_token_save "$hf_token_arg"
  fi
  hf_token_load

  local state
  state=$(unit_state)
  if [ "$state" = "active" ]; then
    die "$UNIT_NAME.service is already running — to switch profiles: asrctl stop && asrctl start <another>"
  fi

  if ! models_present; then
    engine_pull
  else
    echo "model present (marker: $DATA_DIR/.models-$ASRCTL_PROFILE_ID)"
  fi

  canon_write "$ASRCTL_PROFILE_ID" "$port" "$bind"
  if [ "$no_autostart" = 1 ]; then
    # a manual run with the same env, without binding the machine to the unit
    log "Starting without autostart (--no-autostart): the canon is written; run via systemd? asrctl start (without the flag)"
    units_remove
    (
      set -a
      # shellcheck disable=SC1090,SC1091
      source "$CANON_ENV"
      set +a
      cd "$UPSTREAM_DIR" || exit 1
      exec "$VENV_DIR/bin/python" api.py
    ) &
    echo "server pid: $!"
  else
    units_install
    echo "autostart: $UNIT_NAME.service enabled (asrctl stop clears it)"
  fi

  wait_health "$port"
  smoke "$port"
  diarize_ensure          # demand-установка Community-1: сервер уже живой
  diarize_runtime_gpu_fix # ROCm-торч в рантайм диаризации (идемпотентно)

  echo
  log "Ready: $ASRCTL_PROFILE_DESC"
  echo "  API:   http://localhost:$port/v1/audio/transcriptions"
  echo "  key:   $KEY_FILE"
  echo "  transcribe: asrctl transcribe file.mp3; shutdown: asrctl stop"
}

# Purpose: the HF token file (600). Read by hf_token_load; written by
#   --hf-token on start/pull. Needed only for pyannote diarization.
#
# @param 1: string  # the token
# @returns never
hf_token_save() {
  [ -n "$1" ] || die "empty token — create a read token: https://huggingface.co/settings/tokens"
  mkdir -p "$DATA_DIR"
  (
    umask 077
    printf '%s\n' "$1" >"$DATA_DIR/hf-token"
  )
  echo "token saved: $DATA_DIR/hf-token"
}

# Purpose: pick up the token from the file into ASRCTL_HF_TOKEN (canon/pull).
#
# @returns integer   # always 0
hf_token_load() {
  if [ -z "${ASRCTL_HF_TOKEN:-}" ] && [ -s "$DATA_DIR/hf-token" ]; then
    ASRCTL_HF_TOKEN=$(head -n1 "$DATA_DIR/hf-token")
  fi
  return 0
}

# Purpose: cmd stop — stop + disable the unit. Nothing running — "not
#   running", rc 0.
#
# @returns integer
cmd_stop() {
  if [ "$(unit_state)" = "inactive" ] && ! unit_enabled; then
    echo "not running"
    return 0
  fi
  log "Stopping $UNIT_NAME.service"
  units_remove
  echo "stopped; autostart off — asrctl start re-enables it"
  return 0
}

# Purpose: cmd status [--json] — the unit, the canon, /health.
#
# @flags --json
# @returns integer
cmd_status() {
  local json=0
  case "${1:-}" in
  "") ;;
  --json) json=1 ;;
  *) die "usage: asrctl status [--json]" ;;
  esac
  canon_exists || die "stack never started — asrctl start <profile>"
  local profile port state health="" summary=""
  profile=$(canon_get ASRCTL_PROFILE)
  port=$(canon_get ASRCTL_PORT)
  [ -n "$port" ] || port="$ASRCTL_PORT_DEFAULT"
  state=$(unit_state)
  if [ "$state" = "active" ]; then
    health=$(curl -fsS --max-time 3 "http://127.0.0.1:$port/health" 2>/dev/null || echo "")
  fi
  [ -n "$health" ] && summary=$(parse_health "$health")
  if [ "$json" = 1 ]; then
    printf '{"profile":"%s","port":"%s","state":"%s","enabled":%s,"health":{%s}}\n' \
      "$profile" "$port" "$state" \
      "$(unit_enabled && echo true || echo false)" \
      "$(printf '%s' "$health" | python3 -c '
import json, sys
try:
    a = json.load(sys.stdin).get("asr") or {}
except Exception:
    a = {}
keys = ("model", "active_backend", "device", "loader_loaded", "fallback_reason")
print(", ".join(f"\"{k}\": {json.dumps(a.get(k))}" for k in keys))
')" 2>/dev/null || printf '{"profile":"%s","port":"%s","state":"%s"}\n' "$profile" "$port" "$state"
    return 0
  fi
  echo "profile:   ${profile:-—}   port: $port   state: $state   autostart: $(unit_enabled && echo on || echo off)"
  [ -n "$summary" ] && echo "health:    $summary"
  return 0
}

# Purpose: cmd profiles — the profile list (a broken profile does not kill
#   the list). A pure function.
#
# @returns integer
cmd_profiles() {
  local id f
  printf '%-18s %9s  %s\n' "PROFILE" "WEIGHTS" "DESCRIPTION"
  for f in "$PROFILES_DIR"/*.sh; do
    [ -e "$f" ] || continue
    id=$(basename "$f" .sh)
    (
      # shellcheck disable=SC1090
      source "$f" 2>/dev/null || exit 1
      [ "${ASRCTL_PROFILE_ID:-}" = "$id" ] || exit 1
      printf '%-18s %4s GB  %s\n' \
        "$id" "${ASRCTL_MODEL_GB:-?}" "${ASRCTL_PROFILE_DESC:-?}"
    ) || printf '%-18s  (broken profile — details: asrctl pull %s)\n' "$id" "$id"
  done
}

# Purpose: cmd pull [profile] [--hf-token T] — prefetch the model without
#   starting (idempotent; the app's own loader = the serving code path).
#
# @param 1: string
# @returns never
cmd_pull() {
  local usage='usage: asrctl pull [profile] [--hf-token T]'
  local profile="" hf_token_arg=""
  while [ $# -gt 0 ]; do
    case "$1" in
    --hf-token)
      [ $# -ge 2 ] || die "$usage"
      hf_token_arg="$2"
      shift 2
      ;;
    --hf-token=*)
      hf_token_arg="${1#*=}"
      shift
      ;;
    -*) die "pull: unknown flag '$1' — $usage" ;;
    *)
      [ -z "$profile" ] || die "$usage"
      profile="$1"
      shift
      ;;
    esac
  done
  [ -n "$profile" ] || profile=$(canon_get ASRCTL_PROFILE)
  [ -n "$profile" ] || profile="v4"
  profile_load "$profile"
  [ -n "$hf_token_arg" ] && hf_token_save "$hf_token_arg"
  hf_token_load
  ensure_install
  engine_pull
  echo "done (marker: $DATA_DIR/.models-$ASRCTL_PROFILE_ID)"
}

# Purpose: cmd transcribe <file…> [--json] — through the LIVE server only
#   (refusal with a recipe when down).
#
# @param 1..N: string  # media files
# @flags --json
# @returns integer
cmd_transcribe() {
  local usage='usage: asrctl transcribe <file…> [--json]'
  local json=0
  local files=()
  while [ $# -gt 0 ]; do
    case "$1" in
    --json)
      json=1
      shift
      ;;
    -*) die "transcribe: unknown flag '$1' — $usage" ;;
    *)
      files+=("$1")
      shift
      ;;
    esac
  done
  [ "${#files[@]}" -gt 0 ] || die "$usage"
  local f
  for f in "${files[@]}"; do
    [ -f "$f" ] || die "transcribe: file missing: '$f'"
  done
  local port
  canon_exists || die "stack never started — asrctl start <profile>"
  port=$(canon_get ASRCTL_PORT)
  [ -n "$port" ] || port="$ASRCTL_PORT_DEFAULT"
  curl -fsS --max-time 3 "http://127.0.0.1:$port/health" >/dev/null 2>&1 ||
    die "server is down — start it explicitly: asrctl start $(canon_get ASRCTL_PROFILE)"
  local key body
  key=$(cat "$KEY_FILE" 2>/dev/null) || die "no API key — asrctl install"
  for f in "${files[@]}"; do
    body=$(curl -fsS --max-time "${ASRCTL_TRANSCRIBE_TIMEOUT:-1800}" \
      -H "Authorization: Bearer $key" \
      -F "file=@$f" -F "model=whisper-1" \
      "http://127.0.0.1:$port/v1/audio/transcriptions") ||
      die "transcription failed for '$f' — asrctl logs -n 30"
    if [ "$json" = 1 ]; then
      printf '%s\n' "$body"
    else
      printf '==> %s\n%s\n' "$f" "$(json_field "$body" text)"
    fi
  done
  return 0
}

# Purpose: cmd logs [-f] [-n N] — the service log (the unit appends it to
#   $LOG_DIR/service.log). Flags pass through to tail.
cmd_logs() {
  [ -f "$LOG_DIR/service.log" ] || die "no service log yet — asrctl start <profile>"
  # shellcheck disable=SC2086
  tail "$@" "$LOG_DIR/service.log"
}

# Purpose: cmd watch [--interval N] — the dashboard (python3 stdlib).
cmd_watch() {
  local usage="usage: asrctl watch [--interval N]" interval=2
  while [ $# -gt 0 ]; do
    case "$1" in
    --interval=*) interval="${1#*=}" ;;
    --interval)
      [ $# -ge 2 ] || die "$usage"
      interval="$2"
      shift
      ;;
    *) die "watch: unknown argument '$1' — $usage" ;;
    esac
    shift
  done
  isint "$interval" || die "watch: interval must be an integer number of seconds, got '$interval'"
  [ "$interval" -ge 1 ] || die "watch: interval must be >= 1s"
  canon_exists || die "stack never started — asrctl start <profile>"
  ASRCTL_WATCH_PORT="$(canon_get ASRCTL_PORT)" ASRCTL_WATCH_INTERVAL="$interval" \
  ASRCTL_WATCH_PROFILE="$(canon_get ASRCTL_PROFILE)" \
  ASRCTL_WATCH_UNIT="$UNIT_NAME" ASRCTL_WATCH_LOG="$LOG_DIR/service.log" \
  ASRCTL_WATCH_APPLOG_DIR="$DATA_DIR/config/logs" ASRCTL_WATCH_DATA_DIR="$DATA_DIR" \
    exec python3 "$CORE_DIR/py/watch.py"
}

# Purpose: cmd doctor — the environment: deps/venv/torch+GPU/disk/stack/units.
#   rc 1 = at least one hard FAIL.
#
# @returns integer
cmd_doctor() {
  local fails=0
  chk() { # <ok|FAIL|WARN> <text>
    if [ "$1" = FAIL ]; then
      fails=$((fails + 1))
      printf '  ✗ %s\n' "$2"
    elif [ "$1" = WARN ]; then
      printf '  ! %s\n' "$2"
    else printf '  ✓ %s\n' "$2"; fi
  }
  echo "asrctl doctor"
  echo "— deps —"
  if command -v python3 >/dev/null; then
    chk OK "python3: $(python3 --version 2>&1)"
  else
    chk FAIL "no python3"
  fi
  if command -v git >/dev/null; then
    chk OK "git: $(git --version)"
  else
    chk FAIL "no git"
  fi
  if command -v ffmpeg >/dev/null; then
    chk OK "ffmpeg: $(ffmpeg -version 2>/dev/null | head -1)"
  else
    chk FAIL "no ffmpeg — asrctl install (or: sudo apt-get install ffmpeg)"
  fi
  if command -v uv >/dev/null || [ -x "$HOME/.local/bin/uv" ]; then
    chk OK "uv: $("$HOME/.local/bin/uv" --version 2>/dev/null || uv --version)"
  else
    chk WARN "no uv (arrives at install)"
  fi
  echo "— GPU —"
  if [ -e /dev/kfd ]; then
    local gfx
    gfx=$(rocminfo 2>/dev/null | grep -m1 -oE 'gfx[0-9]+' || true)
    chk OK "/dev/kfd present (${gfx:-?})"
    if [ -w /dev/kfd ]; then
      chk OK "write access to /dev/kfd ok"
    else
      chk WARN "no write access to /dev/kfd — GPU profiles fall back to CPU
    (recipe: sudo usermod -aG \"\$(stat -c %g /dev/kfd)\" \"\$(id -un)\" + re-login)"
    fi
  else
    chk WARN "no /dev/kfd — GPU profiles will run on CPU"
  fi
  echo "— stack —"
  if [ -x "$VENV_DIR/bin/python" ]; then
    chk OK "venv: $VENV_DIR"
    local torch_info
    torch_info=$("$VENV_DIR/bin/python" -c '
try:
    import torch
    gpu = torch.cuda.is_available()
    name = torch.cuda.get_device_name(0) if gpu else "-"
    print(f"torch {torch.__version__} cuda={gpu} {name}")
except Exception as e:
    print(f"torch probe failed: {e}")
' 2>/dev/null || echo "torch not installed")
    case "$torch_info" in
    torch\ *cuda=True*) chk OK "$torch_info" ;;
    torch*) chk WARN "$torch_info" ;;
    *) chk FAIL "$torch_info" ;;
    esac
  else
    chk WARN "no venv yet (arrives at install/start)"
  fi
  if [ -d "$UPSTREAM_DIR/.git" ]; then
    chk OK "upstream: ${ASRCTL_UPSTREAM_COMMIT:0:12} ($(git -C "$UPSTREAM_DIR" rev-parse HEAD 2>/dev/null | cut -c1-12))"
  else
    chk WARN "upstream not cloned yet (arrives at install/start)"
  fi
  chk OK "disk at $DATA_DIR: $(df -h "$DATA_DIR" 2>/dev/null | awk 'NR==2{print $4" free"}')"
  echo "— units —"
  if unit_enabled; then
    chk OK "autostart enabled ($UNIT_NAME.service)"
  else
    chk WARN "autostart disabled (start enables it)"
  fi
  if loginctl show-user "$(id -un)" --property=Linger 2>/dev/null | grep -q yes; then
    chk OK "linger enabled"
  else
    chk WARN "linger disabled (start enables it)"
  fi
  echo
  if [ "$fails" -eq 0 ]; then echo "FAIL: 0"; else
    echo "FAIL: $fails"
    return 1
  fi
  return 0
}

# Purpose: cmd update — the upstream to the pinned commit + deps rebuild
#   (the pin bump itself = edit ASRCTL_UPSTREAM_COMMIT in asrctl).
#
# @returns never
cmd_update() {
  [ -d "$UPSTREAM_DIR/.git" ] || die "upstream not cloned — asrctl install"
  log "Updating upstream to the pinned commit ${ASRCTL_UPSTREAM_COMMIT:0:12}"
  engine_upstream
  engine_reqs
  [ "$(unit_state)" = "active" ] &&
    warn "service is running on the old code — apply: asrctl stop && asrctl start"
  echo "update done"
}

# Purpose: cmd uninstall [--purge-models] [--purge-venv] [--yes] — remove the
#   machine bindings (unit, canon). The clone and .data stay unless purged.
#
# @returns integer
cmd_uninstall() {
  local purge_models=0 purge_venv=0
  while [ $# -gt 0 ]; do
    case "$1" in
    --purge-models)
      purge_models=1
      shift
      ;;
    --purge-venv)
      purge_venv=1
      shift
      ;;
    --yes)
      # shellcheck disable=SC2034  # read by ask() from common.sh
      ASSUME_YES=1
      shift
      ;;
    *) die "unknown uninstall flag: '$1' (available: --purge-models --purge-venv --yes)" ;;
    esac
  done
  if ! ask "Unbinding asrctl from the machine (unit, canon). Continue?"; then
    echo "canceled"
    return 0
  fi
  cmd_stop || true
  rm -f "$UNIT_DIR/$UNIT_NAME.service"
  systemctl --user daemon-reload 2>/dev/null || true
  if [ "$purge_models" = 1 ]; then
    rm -rf "$DATA_DIR/huggingface" "$DATA_DIR"/.models-*
    echo "models removed: $DATA_DIR/huggingface"
  fi
  if [ "$purge_venv" = 1 ]; then
    rm -rf "$VENV_DIR"
    echo "venv removed: $VENV_DIR"
  fi
  rm -f "$CANON_ENV"
  echo "uninstall DONE (clone and the rest of .data untouched)"
  return 0
}
