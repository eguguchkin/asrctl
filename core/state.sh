# shellcheck shell=bash
# ── machine state: the active profile's canon (.env = systemd EnvironmentFile) ──
# The canon — .env at the clone root (the clone = the stack). It is BOTH our
# state (canon_get) and the systemd unit's EnvironmentFile, so the service
# and asrctl always see the same variables. `stop` disables the unit — a
# reboot brings nothing up until an explicit `start` re-enables it.

# Purpose: write the active stack's canon (a full overwrite). All app env
#   lives here: the service reads it wholesale.
#
# Side effects: writes $CANON_ENV (KEY=VALUE line by line); mkdir -p $DATA_DIR.
#
# @param 1: string   # ASRCTL_PROFILE
# @param 2: string   # ASRCTL_PORT
# @param 3: string   # ASRCTL_BIND
canon_write() {
  mkdir -p "$DATA_DIR"
  local app_env="" k
  for k in $APP_ENV_KEYS; do
    [ -n "${!k:-}" ] && app_env="$app_env$k=${!k}
"
  done
  cat >"$CANON_ENV" <<EOF
ASRCTL_PROFILE=$1
ASRCTL_PORT=$2
ASRCTL_BIND=$3
# ── GigaAMGUI app env (the server process reads these) ──
GIGAAM_DATA_DIR=$DATA_DIR
GIGAAM_CONFIG_DIR=$DATA_DIR/config
HF_HOME=$DATA_DIR/huggingface
API_KEYS_FILE=$API_KEYS_FILE
STATS_FILE=$DATA_DIR/processing_stats.json
API_HOST=$3
API_PORT=$2
${ASRCTL_HF_TOKEN:+HF_TOKEN=$ASRCTL_HF_TOKEN}
$app_env
EOF
}

# Purpose: read a canon field ('' = no canon / no field).
#
# @param 1: string    # field name (ASRCTL_PROFILE|ASRCTL_PORT|ASRCTL_BIND)
# @stdout string
# @returns integer   # always 0
canon_get() {
  [ -f "$CANON_ENV" ] || return 0
  local line
  line=$(grep -m1 "^$1=" "$CANON_ENV" 2>/dev/null) || return 0
  printf '%s\n' "${line#*=}"
}

# Purpose: does a canon exist at all (was there ever a start)?
#
# @returns integer   # 0 = canon file present
canon_exists() { [ -f "$CANON_ENV" ]; }
