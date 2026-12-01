# shellcheck shell=bash
# ── engine: venv + torch + pinned upstream + app deps + API key + pull ──────
# Everything is idempotent: `install` and `start` can call it repeatedly —
# a done step costs one probe, not a re-download.

# The app env keys a profile may set (canon + pull pass them to the server).
APP_ENV_KEYS="ASR_MODEL ASR_BACKEND DIARIZATION_BACKEND ONNX_PROVIDER ONNX_QUANTIZATION AUDIO_PREPROCESSING_MODE"

# Purpose: export the loaded profile's app env into the current process (pull
#   and any venv python run before the canon exists).
#
# @returns integer   # always 0
app_env_export() {
  local k
  for k in $APP_ENV_KEYS; do
    eval "export $k=\"\${$k:-}\""
  done
  export GIGAAM_DATA_DIR="$DATA_DIR" HF_HOME="$DATA_DIR/huggingface" \
    GIGAAM_CONFIG_DIR="$DATA_DIR/config" STATS_FILE="$DATA_DIR/processing_stats.json"
  return 0
}

# Purpose: uv-managed python venv at $VENV_DIR (python $ASRCTL_PYTHON).
#
# Side effects: ~/.local/bin/uv (preflight), uv python install, $VENV_DIR.
#
# @returns never
engine_venv() {
  if [ -x "$VENV_DIR/bin/python" ]; then
    echo "venv present: $VENV_DIR"
    return 0
  fi
  log "Creating venv (python $ASRCTL_PYTHON via uv)"
  uv python install "$ASRCTL_PYTHON" || die "uv could not provision python $ASRCTL_PYTHON"
  uv venv --python "$ASRCTL_PYTHON" "$VENV_DIR" || die "venv creation failed — retry: asrctl install"
}

# Purpose: the pinned upstream clone at $UPSTREAM_DIR (I4: an exact commit;
#   a bump = edit ASRCTL_UPSTREAM_COMMIT in asrctl, then asrctl update).
#
# Side effects: git clone/fetch/checkout into $DATA_DIR/upstream.
#
# @returns never
engine_upstream() {
  if [ ! -d "$UPSTREAM_DIR/.git" ]; then
    log "Cloning upstream $ASRCTL_UPSTREAM_REPO"
    git clone "$ASRCTL_UPSTREAM_REPO" "$UPSTREAM_DIR" ||
      die "upstream clone failed — check network and ASRCTL_UPSTREAM_REPO"
  fi
  local current
  current=$(git -C "$UPSTREAM_DIR" rev-parse HEAD 2>/dev/null || echo "")
  if [ "$current" != "$ASRCTL_UPSTREAM_COMMIT" ]; then
    log "Checking out pinned upstream commit ${ASRCTL_UPSTREAM_COMMIT:0:12}"
    git -C "$UPSTREAM_DIR" fetch --all --quiet ||
      warn "git fetch failed (offline?) — using the local clone as is"
    git -C "$UPSTREAM_DIR" checkout --detach --quiet "$ASRCTL_UPSTREAM_COMMIT" ||
      die "cannot checkout pinned commit $ASRCTL_UPSTREAM_COMMIT — update the clone: asrctl update"
  else
    echo "upstream pinned: ${current:0:12}"
  fi
}

# Purpose: torch from the profile's stack (ASRCTL_TORCH_INDEX + specs), only
#   when the installed torch version differs from the spec (an upgrade or a
#   stack switch re-installs). The spec may carry extras (torch[device-…]).
#   An extra PyPI index can be given via ASRCTL_TORCH_EXTRA_INDEX (vendor
#   indexes do not carry all deps).
#
# Side effects: uv pip install into $VENV_DIR (~1–4 GB on the first run).
#
# @returns never
engine_torch() {
  local expected installed
  expected=$(printf '%s' "$ASRCTL_TORCH_SPEC" | grep -oE '^torch(\[[^]]*\])?==[^ ]+' | sed -E 's/^torch(\[[^]]*\])?==//')
  installed=$("$VENV_DIR/bin/python" -c '
try:
    import torch
    print(torch.__version__)
except Exception:
    print("")
' 2>/dev/null || echo "")
  if [ -n "$installed" ] && [ "$installed" = "$expected" ]; then
    echo "torch present: $installed"
    return 0
  fi
  if [ -n "$installed" ]; then
    log "Switching torch $installed → $expected"
  else
    log "Installing torch: $ASRCTL_TORCH_SPEC (index $ASRCTL_TORCH_INDEX)"
  fi
  # shellcheck disable=SC2086  # word splitting of the spec list is intended
  # unsafe-best-match: the extra PyPI index must not shadow the pinned
  # wheels on the profile index (uv's first-index strategy would drop them)
  uv pip install --python "$VENV_DIR/bin/python" $ASRCTL_TORCH_SPEC \
    --index-url "$ASRCTL_TORCH_INDEX" ${ASRCTL_TORCH_EXTRA_INDEX:+--extra-index-url "$ASRCTL_TORCH_EXTRA_INDEX"} \
    --index-strategy unsafe-best-match ||
    die "torch install failed — check the index/network; override: ASRCTL_TORCH_INDEX / ASRCTL_TORCH_SPEC (profile $ASRCTL_PROFILE_ID)"
}

# Purpose: requirements.txt of the upstream, with pip-only index flags and
#   the torch-family pins removed (our torch comes from the profile's stack;
#   the pinned versions do not exist on ROCm indexes). Editable git deps
#   (-e git+…) become plain git deps: uv does not build editable ones.
#   Pure file filter — tested.
#
# @param 1: string    # requirements.txt path
# @param 2: string    # the filtered output path
# @returns never
reqs_filter() {
  grep -vE '^(--index-url|--extra-index-url|torch==|torch>=|torch<|torchaudio|torchvision)' "$1" |
    sed -e 's/^-e \(git+\)/\1/' >"$2"
}

# Purpose: the app's pinned dependencies into the venv. Idempotent: uv skips
#   what is already right (fast when warm).
#
# Side effects: $DATA_DIR/reqs.txt (filtered); uv pip install.
#
# @returns never
engine_reqs() {
  log "Installing app dependencies (pinned requirements)"
  reqs_filter "$UPSTREAM_DIR/requirements.txt" "$DATA_DIR/reqs.txt"
  uv pip install --python "$VENV_DIR/bin/python" -r "$DATA_DIR/reqs.txt" ||
    die "app dependencies failed — the pinned requirements may be newer than python $ASRCTL_PYTHON wheels: asrctl doctor"
}

# Purpose: the API key. The plaintext lives at $KEY_FILE (600); api.py gets
#   only the sha256 hex ($API_KEYS_FILE — the KeyStore format). A pre-created
#   key keeps a headless systemd start from losing the once-printed gam_ key.
#
# Side effects: writes $KEY_FILE + $API_KEYS_FILE (both 600).
#
# @returns never
engine_key() {
  if [ -s "$KEY_FILE" ]; then
    return 0
  fi
  local key
  key="asr_$(openssl rand -hex 24 2>/dev/null || "$VENV_DIR/bin/python" -c 'import secrets; print(secrets.token_hex(24))')"
  local sha
  sha=$(printf '%s' "$key" | python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())')
  mkdir -p "$DATA_DIR"
  (
    umask 077
    printf '%s\n' "$key" >"$KEY_FILE"
    printf '%s\n' "$sha" >"$API_KEYS_FILE"
  )
  echo "API key created: $KEY_FILE (in the key file only a sha256 hash)"
}

# Purpose: is the profile's model already pulled? The marker is touched by a
#   successful pull; `start` runs pull when it is absent.
#
# @returns integer   # 0 = present
models_present() { [ -f "$DATA_DIR/.models-$ASRCTL_PROFILE_ID" ]; }

# Purpose: preload the profile's model through the app's own loader (the
#   same code path as serving → the download cannot land in a wrong place).
#   HF hub skips what is already cached — idempotent.
#
# Side effects: downloads into $DATA_DIR/huggingface (HF_HOME); touches the
#   marker $DATA_DIR/.models-$ASRCTL_PROFILE_ID.
#
# @returns never
engine_pull() {
  mkdir -p "$LOG_DIR"
  app_env_export
  log "Fetching model for '$ASRCTL_PROFILE_ID' (first run downloads; repeated — a cache check)"
  (
    cd "$UPSTREAM_DIR"
    "$VENV_DIR/bin/python" -c '
from src.core.model_loader import ModelLoader
loader = ModelLoader()
ok = loader.load_model()
raise SystemExit(0 if ok else 1)
' 2>&1 | tee "$LOG_DIR/pull-$ASRCTL_PROFILE_ID.log"
  ) || die "model pull failed — details: $LOG_DIR/pull-$ASRCTL_PROFILE_ID.log"
  : >"$DATA_DIR/.models-$ASRCTL_PROFILE_ID"
}
