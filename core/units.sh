# shellcheck shell=bash
# ── autostart: a systemd user unit + linger ──────────────────────────────────
# Unlike genctl (a podman container outside systemd) here systemd supervises
# the python process directly: Restart=on-failure covers crashes, `enable`
# covers reboots. There is no watchdog: an explicit `stop` disables the unit,
# and a disabled unit does not survive a reboot.

# Purpose: render and install the unit; enable + restart + linger. Idempotent:
#   a repeated start rewrites the file and restarts with the fresh canon.
#
# Side effects: writes $UNIT_DIR/asrctl.service; daemon-reload; enable;
#   restart; linger.
units_install() {
  local d="$UNIT_DIR"
  mkdir -p "$d" "$LOG_DIR"
  sed -e "s|__STACK__|$STACK_DIR|g" \
    -e "s|__UPSTREAM__|$UPSTREAM_DIR|g" \
    -e "s|__VENV__|$VENV_DIR|g" \
    -e "s|__CANON__|$CANON_ENV|g" \
    -e "s|__LOGDIR__|$LOG_DIR|g" \
    -e "s|__PROFILE__|${ASRCTL_PROFILE_ID:-?}|g" \
    -e "s|__UNIT__|$UNIT_NAME|g" \
    <"$CORE_DIR/tpl/asrctl.service.tpl" >"$d/$UNIT_NAME.service"
  systemctl --user daemon-reload
  systemctl --user enable "$UNIT_NAME.service" ||
    die "systemctl enable failed — run: systemctl --user status $UNIT_NAME"
  systemctl --user restart "$UNIT_NAME.service" ||
    die "the service did not start — logs: asrctl logs -n 50"
  loginctl enable-linger "$(id -un)" 2>/dev/null ||
    warn "enable-linger failed — autostart after reboot may not work"
}

# Purpose: stop + disable (the explicit stop: a reboot stays down).
#
# Side effects: systemctl --user disable --now; daemon-reload.
units_remove() {
  systemctl --user disable --now "$UNIT_NAME.service" 2>/dev/null || true
  systemctl --user daemon-reload 2>/dev/null || true
}

# Purpose: the unit's active state ("active", "inactive", "failed", "unknown").
#
# @stdout string
# @returns integer   # always 0
unit_state() {
  systemctl --user is-active "$UNIT_NAME.service" 2>/dev/null || true
}

# Purpose: is the unit enabled for boot (autostart on)?
#
# @returns integer   # 0 = enabled
unit_enabled() {
  systemctl --user is-enabled "$UNIT_NAME.service" >/dev/null 2>&1
}
