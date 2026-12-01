# shellcheck shell=bash
# ── health/smoke: readiness and a "it really transcribes" check ─────────────
# Facts (GigaAMGUI api.py): the model loads in the FastAPI lifespan BEFORE
# uvicorn opens the port — an HTTP 200 on /health means the model is loaded.
# /health is public; /v1/audio/transcriptions requires the Bearer key.

HEALTH_TIMEOUT="${ASRCTL_HEALTH_TIMEOUT:-600}"
HEALTH_STEP=5

# Purpose: a clean /health summary for status/watch. Tests: a fixture body.
#
# @param 1: string    # the /health body (JSON)
# @stdout string     # "model=… backend=… device=… loaded=true|false"
# @returns integer   # always 0
parse_health() {
  printf 'model=%s backend=%s device=%s loaded=%s\n' \
    "$(json_field "$1" asr model)" \
    "$(json_field "$1" asr active_backend)" \
    "$(json_field "$1" asr device)" \
    "$(json_field "$1" asr loader_loaded)"
  return 0
}

# Purpose: wait for /health readiness; timeout = die with log diagnostics.
#
# @param 1: string    # the port
# @stdout string     # the /health summary line
# @returns never     # timeout → die rc 1
wait_health() {
  local port="$1" waited=0 body
  log "Waiting for /health (the model loads before the port opens; ceiling ${HEALTH_TIMEOUT}s)"
  while [ "$waited" -lt "$HEALTH_TIMEOUT" ]; do
    if body=$(curl -fsS --max-time 5 "http://127.0.0.1:$port/health" 2>/dev/null); then
      printf '%s\n' "$(parse_health "$body")"
      return 0
    fi
    sleep "$HEALTH_STEP"
    waited=$((waited + HEALTH_STEP))
    printf '\r  waiting… %ds' "$waited"
  done
  printf '\n' || true
  die "health did not answer within ${HEALTH_TIMEOUT}s — see logs: asrctl logs -n 100"
}

# Purpose: smoke — a real transcription through the live server (the gate
#   before enabling autostart). A 1.5 s sine wav is enough: HTTP 200 + valid
#   JSON with a "text" field proves the whole chain (auth, upload, ffmpeg,
#   model inference). Doubles as the GPU warm-up.
#
# @param 1: string    # the port
# @stdout string     # "SMOKE: OK"
# @returns never     # not 200/JSON → die rc 1
smoke() {
  local port="$1" f out
  f="$DATA_DIR/smoke-$(ts).wav"
  mkdir -p "$DATA_DIR"
  ffmpeg -loglevel error -f lavfi -i "sine=frequency=440:duration=1.5" \
    -ar 16000 -ac 1 -y "$f" ||
    die "smoke: cannot generate the test wav — is ffmpeg on PATH?"
  out=$(curl -fsS --max-time "${ASRCTL_SMOKE_TIMEOUT:-300}" \
    -H "Authorization: Bearer $(cat "$KEY_FILE")" \
    -F "file=@$f" -F "model=whisper-1" \
    "http://127.0.0.1:$port/v1/audio/transcriptions") ||
    {
      rm -f "$f"
      die "smoke: /v1/audio/transcriptions failed — asrctl logs -n 50"
    }
  rm -f "$f"
  json_field "$out" text >/dev/null ||
    die "smoke: the response is not transcription JSON: $(printf '%s' "$out" | head -c 200)"
  echo "SMOKE: OK (text=\"$(json_field "$out" text | head -c 80)\")"
}
