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

# ── диаризация: проверка при старте + demand-установка Community-1 ──────────
# Наличие — по маркерам кэша гейтед-моделей; САМА установка всегда руками
# апстрима: нехватка триггерит настоящий diarize-запрос к живому серверу,
# и приложение само ставит окружение и докачивает модели (проверено
# 2026-12-01). asrctl не дублирует логику установки — меньше хрупкости.

DIARIZE_REPO="pyannote/speaker-diarization-community-1"
DIARIZE_LICENSE_URL="https://huggingface.co/$DIARIZE_REPO"
DIARIZE_HF_STATUS="" # test hook: force hf_gated_check verdict (ok|locked|fail)

# Purpose: are the Community-1 gated models in the local HF cache?
#   (config.yaml + at least one pytorch_model.bin; -L for blob symlinks).
#   Единственный «труднодобываемый» артефакт: окружение апстрим
#   пересоздаёт сам при первом же запросе.
#
# @returns integer   # 0 = present
diarize_models_present() {
  local hub="$DATA_DIR/huggingface/hub/models--${DIARIZE_REPO//\//--}"
  [ -d "$hub" ] || return 1
  find -L "$hub" -name config.yaml 2>/dev/null | grep -q . &&
    find -L "$hub" -name pytorch_model.bin 2>/dev/null | grep -q .
}

# Purpose: gated-access check against HF (a token without an accepted
#   license returns 401/403). ASRCTL_HF_STATUS overrides (tests).
#
# @param 1: string    # the token
# @stdout string     # ok | locked | fail
hf_gated_check() {
  [ -n "$DIARIZE_HF_STATUS" ] && {
    printf '%s\n' "$DIARIZE_HF_STATUS"
    return 0
  }
  [ -n "$1" ] || {
    printf 'fail\n'
    return 0
  }
  local code
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 \
    -H "Authorization: Bearer $1" "https://huggingface.co/api/models/$DIARIZE_REPO" 2>/dev/null) || {
    printf 'fail\n'
    return 0
  }
  case "$code" in
  200) printf 'ok\n' ;;
  401 | 403) printf 'locked\n' ;;
  *) printf 'fail\n' ;;
  esac
}

# Purpose: demand-install через живой сервер — настоящий diarize-запрос:
#   апстрим сам ставит окружение и докачивает гейтед-модели по токену из
#   канона. Ответ 200+JSON сам по себе не доказывает Community-1 (стадия
#   диаризации умеет тихо падать в onnx-fallback — живой факт 2026-12-01),
#   поэтому после запроса обязателен маркер моделей в кэше; до 3 попыток
#   ($ASRCTL_DIARIZE_ATTEMPTS, пауза 10с) покрывают transient-сбои загрузки.
#   Потолок $ASRCTL_DIARIZE_TIMEOUT на попытку.
#
# @returns never     # models marker missing после попыток → die с рецептом
diarize_demand_install() {
  local port f out attempt
  port=$(canon_get ASRCTL_PORT)
  [ -n "$port" ] || port="$ASRCTL_PORT_DEFAULT"
  # сигнал — только реальная РАСПОЗНАВАЕМАЯ речь: при пустом ASR-результате
  # апстрим пропускает стадию диаризации целиком (diarization_stage.py:84,
  # `if not utterances`), и загрузка не начинается. Синус и TTS-речь модель
  # не распознаёт (живой факт 2026-12-01). Ассет — чтение Чехова (LibriVox,
  # Public Domain Mark 1.0, archive.org/details/chelovek_2103_librivox).
  f="$STACK_DIR/core/assets/diarize-probe.wav"
  [ -f "$f" ] || die "нет probe-файла $f — в клоне не хватает ассета; обновите репозиторий asrctl"
  log "Diarization Community-1 отсутствует — demand-установка через живой сервер (первый раз — минуты)"
  for attempt in $(seq 1 "${ASRCTL_DIARIZE_ATTEMPTS:-3}"); do
    [ "$attempt" -gt 1 ] && sleep 10
    out=$(curl -sS --max-time "${ASRCTL_DIARIZE_TIMEOUT:-1500}" \
      -H "Authorization: Bearer $(cat "$KEY_FILE")" \
      -F "file=@$f" -F "model=whisper-1" \
      -F "diarize=true" -F "diarization_backend=pyannote-community" \
      -F "response_format=diarized_json" \
      "http://127.0.0.1:$port/v1/audio/transcriptions") || out=""
    if [ -n "$out" ] && json_field "$out" segments >/dev/null && diarize_models_present; then
      echo "diarization: Community-1 готова (demand-установка через апстрим ✓, попытка $attempt)"
      return 0
    fi
    [ "$attempt" -lt "${ASRCTL_DIARIZE_ATTEMPTS:-3}" ] &&
      warn "попытка $attempt: Community-1 не поднялся (тихий onnx-fallback или сбой загрузки) — повторяем"
  done
  die "Community-1 не установился (маркер моделей в кэше отсутствует) — проверьте лицензию $DIARIZE_LICENSE_URL и логи: asrctl logs -n 50 (fallback-запросы тем временем обслуживаются onnx)"
}

# Purpose: the Community-1 runtime env python (rc 1 = not installed).
#   Layouts: flat (bin/python at the root) or versions/install-* +
#   current.json (the app's mid-install layout).
#
# @stdout string     # python path
# @returns integer   # 0 = found
diarize_runtime_python() {
  local root="$DATA_DIR/runtimes/community-1" name
  [ -x "$root/bin/python" ] && {
    printf '%s\n' "$root/bin/python"
    return 0
  }
  name=$(sed -n 's/.*"directory"[[:space:]]*:[[:space:]]*"\(install-[^"]*\)".*/\1/p' "$root/current.json" 2>/dev/null)
  [ -n "$name" ] && [ -x "$root/versions/$name/bin/python" ] && {
    printf '%s\n' "$root/versions/$name/bin/python"
    return 0
  }
  return 1
}

# Purpose: does the Community-1 runtime carry a ROCm torch? (a cheap file
#   read: torch/version.py holds "…+rocm…" on AMD builds, "…+cu128…" on
#   the NVIDIA ones the upstream installer ships).
#
# @returns integer   # 0 = ROCm torch present
runtime_torch_is_rocm() {
  local rt
  rt=$(diarize_runtime_python) || return 1
  grep -qs "rocm" "$(dirname "$rt")"/../lib/python3*/site-packages/torch/version.py
}

# Purpose: the upstream runtime installer pins torch==2.8.0 from PyPI — a
#   NVIDIA-CUDA build, so on gfx1151 the Community-1 worker silently runs
#   on CPU. On hosts whose profile pins AMD wheels (ASRCTL_TORCH_SPEC
#   mentions rocm) re-install the same proven pair into the runtime venv —
#   one-time (~minutes of downloads), idempotent (checked via version.py).
#   Best-effort: any failure is a warning; diarization stays on CPU.
#
# @returns integer   # 0 (never blocks start)
diarize_runtime_gpu_fix() {
  case "${ASRCTL_TORCH_SPEC:-}" in *rocm*) ;; *) return 0 ;; esac
  runtime_torch_is_rocm && return 0
  local rt uv_bin
  rt=$(diarize_runtime_python) || return 0
  uv_bin=$(command -v uv || printf '%s' "$HOME/.local/bin/uv")
  [ -x "$uv_bin" ] || {
    warn "uv недоступен — GPU-ускорение диаризации пропущено (worker на CPU)"
    return 0
  }
  log "Диаризация: рантайм с CUDA-торчем (NVIDIA) — подменяю на ROCm-пару из профиля (однократно, ~минуты)"
  # torchcodec pins torch==2.8 exactly and is not needed on our path
  # (waveform is passed in memory); drop it or the resolver refuses.
  "$uv_bin" pip uninstall --python "$rt" torchcodec >/dev/null 2>&1
  # shellcheck disable=SC2086  # the spec is several packages — split intended
  # success = rocm torch AND pyannote still imports (a future pyannote may
  # hard-require torchcodec that we dropped — then warn, stay on CPU)
  if "$uv_bin" pip install --python "$rt" --reinstall \
    $ASRCTL_TORCH_SPEC \
    --index-url "${ASRCTL_TORCH_INDEX:-https://pypi.org/simple}" \
    --extra-index-url "${ASRCTL_TORCH_EXTRA_INDEX:-https://pypi.org/simple}" \
    --index-strategy unsafe-best-match \
    >/dev/null 2>&1 &&
    runtime_torch_is_rocm &&
    "$rt" -c "import torch, soundfile; from pyannote.audio import Pipeline" >/dev/null 2>&1; then
    echo "diarization: рантайм Community-1 на ROCm-торче ✓ (GPU)"
  else
    warn "подмена торча не удалась — worker останется на CPU"
  fi
  return 0
}

# Purpose: the start-time gate: check every start; token + absent →
#   demand-install; token без принятой лицензии → ссылка + C/E.
#
# @returns integer   # 0 = продолжаем (с Community-1 или без), die на E
diarize_ensure() {
  hf_token_load
  if [ -z "${ASRCTL_HF_TOKEN:-}" ]; then
    diarize_models_present &&
      echo "diarization: Community-1 ✓ (модели в кэше, токен не нужен)" ||
      echo "diarization: Community-1 не ставится — нет HF-токена (дефолт onnx)"
    return 0
  fi
  if diarize_models_present; then
    echo "diarization: Community-1 ✓ (модели в кэше)"
    return 0
  fi
  local verdict
  verdict=$(hf_gated_check "$ASRCTL_HF_TOKEN")
  if [ "$verdict" = "locked" ]; then
    warn "доступ к $DIARIZE_REPO запрещён — примите лицензию: $DIARIZE_LICENSE_URL"
    if [ -t 0 ]; then
      local a
      while :; do
        printf 'C — продолжить без Community-1 (onnx), E — выйти [C/E] '
        IFS= read -r a || return 0
        case "$a" in
        c | C)
          warn "продолжаем без Community-1 (onnx); после принятия лицензии — повторный start докачает"
          return 0
          ;;
        e | E) die "выход по вашему выбору — примите лицензию ($DIARIZE_LICENSE_URL) и повторите: asrctl start" ;;
        esac
      done
    fi
    warn "не-интерактивная сессия — продолжаем без Community-1 (onnx)"
    return 0
  fi
  # ok (или fail — сеть деградировала: пусть запрос покажет честную ошибку)
  diarize_demand_install
}
