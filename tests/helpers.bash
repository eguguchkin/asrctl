# tests/helpers.bash — the shared bats harness (a faux machine)
# Reproduces the dispatcher's env layout on temp paths; real uv/systemd/
# ffmpeg/the machine are never touched (isolation — the AGENTS convention).
# shellcheck disable=SC2034,SC1091  # globals — for the sourced modules

setup_core() {
  TEST_TMP="$(mktemp -d "${TMPDIR:-/tmp}/asrctl-test.XXXXXX")"
  export ASRCTL_DATA_DIR="$TEST_TMP/data"
  export ASRCTL_CANON="$TEST_TMP/canon.env"
  export ASRCTL_MEMINFO="$TEST_TMP/meminfo"
  export ASRCTL_UNIT_DIR="$TEST_TMP/units"
  export ASRCTL_VENV="$TEST_TMP/data/venv"
  export ASRCTL_UPSTREAM_DIR="$TEST_TMP/data/upstream/GigaAMGUI"
  export ASRCTL_API_KEYS_FILE="$TEST_TMP/data/api_keys"
  STACK_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  CORE_DIR="$STACK_DIR/core"
  PROFILES_DIR="$STACK_DIR/profiles"
  DATA_DIR="$ASRCTL_DATA_DIR"
  VENV_DIR="$ASRCTL_VENV"
  UPSTREAM_DIR="$ASRCTL_UPSTREAM_DIR"
  LOG_DIR="$DATA_DIR/logs"
  CANON_ENV="$ASRCTL_CANON"
  KEY_FILE="$DATA_DIR/api_key"
  API_KEYS_FILE="$ASRCTL_API_KEYS_FILE"
  UNIT_DIR="$ASRCTL_UNIT_DIR"
  UNIT_NAME="asrctl"
  ASRCTL_PROFILE_ID=""
  ASRCTL_HF_TOKEN=""
  APP_ENV_KEYS="ASR_MODEL ASR_BACKEND DIARIZATION_BACKEND ONNX_PROVIDER ONNX_QUANTIZATION AUDIO_PREPROCESSING_MODE"
  # shellcheck source=../core/common.sh
  source "$CORE_DIR/common.sh"
  # shellcheck source=../core/state.sh
  source "$CORE_DIR/state.sh"
  # shellcheck source=../core/profiles.sh
  source "$CORE_DIR/profiles.sh"
  # shellcheck source=../core/engine.sh
  source "$CORE_DIR/engine.sh"
  # shellcheck source=../core/health.sh
  source "$CORE_DIR/health.sh"
  # shellcheck source=../core/units.sh
  source "$CORE_DIR/units.sh"
  # shellcheck source=../core/commands.sh
  source "$CORE_DIR/commands.sh"
}

teardown_core() { rm -rf "$TEST_TMP"; }
