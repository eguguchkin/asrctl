#!/usr/bin/env python3
"""asrctl watch — the dashboard (python3-stdlib, genctl watch pattern).

Panels: ASR (service + /health), Hardware (CPU/RAM/GPU via sysfs), Logs
(the service log tail). Keys: q — quit, p — pause. In a pipe — a plain
one-line stream.

Env: ASRCTL_WATCH_PORT, ASRCTL_WATCH_INTERVAL, ASRCTL_WATCH_PROFILE,
ASRCTL_WATCH_UNIT, ASRCTL_WATCH_LOG.
"""

import json
import os
import subprocess
import sys
import time
import urllib.request

PORT = os.environ.get("ASRCTL_WATCH_PORT", "8091")
INTERVAL = max(1, int(os.environ.get("ASRCTL_WATCH_INTERVAL", "2")))
PROFILE = os.environ.get("ASRCTL_WATCH_PROFILE", "-")
UNIT = os.environ.get("ASRCTL_WATCH_UNIT", "asrctl")
LOG = os.environ.get("ASRCTL_WATCH_LOG", "")

HEALTH_URL = f"http://127.0.0.1:{PORT}/health"


def sh(*args):
    """Run a command, stdout (or '' on any failure)."""
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        return ""


def unit_state():
    return sh("systemctl", "--user", "is-active", f"{UNIT}.service") or "unknown"


def unit_enabled():
    return sh("systemctl", "--user", "is-enabled", f"{UNIT}.service") == "enabled"


def health():
    try:
        with urllib.request.urlopen(HEALTH_URL, timeout=3) as r:
            return json.load(r).get("asr") or {}
    except Exception:
        return {}


def cpu_pct(state={"t": None, "idle": None}):
    """CPU busy % since the previous call (the first call primes)."""
    fields = sh("awk", "/^cpu /{print $2+$3+$4+$6+$7+$8, $5}", "/proc/stat").split()
    if len(fields) != 2:
        return None
    busy, idle = int(fields[0]), int(fields[1])
    if state["t"] is None:
        state.update(t=busy, idle=idle)
        return None
    dt, di = busy - state["t"], idle - state["idle"]
    state.update(t=busy, idle=idle)
    return round(100 * dt / (dt + di)) if (dt + di) > 0 else None


def mem_gib():
    fields = sh("awk", "/MemTotal|^MemAvailable/{printf \"%s \", $2}", "/proc/meminfo").split()
    if len(fields) != 2:
        return None, None
    total, avail = int(fields[0]) // 2**20, int(fields[1]) // 2**20
    return total - avail, total


def gpu_sysfs():
    """First amdgpu card: busy %, temp °C, GTT used GiB (unified memory)."""
    base = None
    for cand in sorted(__import__("glob").glob("/sys/class/drm/card*/device")):
        if os.path.exists(os.path.join(cand, "gpu_busy_percent")):
            base = cand
            break
    if base is None:
        return None, None, None
    busy = (lambda p: (open(p).read().strip() if os.path.exists(p) else None))(f"{base}/gpu_busy_percent")
    temp = None
    for hm in sorted(__import__("glob").glob(f"{base}/hwmon/hwmon*/temp1_input")):
        try:
            temp = round(int(open(hm).read()) / 1000)
        except Exception:
            pass
    gtt = None
    for mem in (f"{base}/mem_info_gtt_used", f"{base}/mem_info_vram_used"):
        try:
            gtt = round(int(open(mem).read()) / 2**30, 1)
        except Exception:
            continue
    return busy, temp, gtt


def log_tail(n=8):
    if not LOG or not os.path.exists(LOG):
        return ["(no log yet)"]
    try:
        with open(LOG, "rb") as f:
            f.seek(0, 2)
            size = f.tell()
            f.seek(max(0, size - 16384))
            lines = f.read().decode("utf-8", "replace").splitlines()
        return lines[-n:] or ["(empty)"]
    except Exception as e:
        return [f"(log read failed: {e})"]


def asr_lines():
    st = unit_state()
    h = health()
    lines = [
        f"service:  {st}   autostart: {'on' if unit_enabled() else 'off'}   profile: {PROFILE}   port: {PORT}",
    ]
    if h:
        fb = h.get("fallback_reason")
        lines.append(f"model:    {h.get('model') or '-'}   backend: {h.get('active_backend') or '-'}"
                     f"   device: {h.get('device') or '-'}   loaded: {h.get('loader_loaded')}")
        if fb:
            lines.append(f"fallback: {fb}")
    else:
        lines.append("model:    (server does not answer — loading or down)")
    err = h.get("error")
    if err:
        lines.append(f"error:    {err}")
    return lines


def hw_lines():
    m_used, m_total = mem_gib()
    busy, temp, gtt = gpu_sysfs()
    cpu = cpu_pct()
    return [
        f"cpu:      {cpu if cpu is not None else '-'}%"
        f"   ram: {m_used if m_used is not None else '-'}/{m_total or '-'} GiB",
        f"gpu:      busy {busy if busy is not None else '-'}%"
        f"   temp {temp if temp is not None else '-'}°C"
        f"   gtt/vram {gtt if gtt is not None else '-'} GiB",
    ]


def frame_text():
    ts = time.strftime("%H:%M:%S")
    bar = "─" * 76
    parts = [f"asrctl watch — {ts}", bar]
    parts += ["| " + l for l in asr_lines()]
    parts.append(bar)
    parts += ["| " + l for l in hw_lines()]
    parts.append(bar + "  logs:")
    parts += ["| " + l for l in log_tail()]
    return "\n".join(parts), bar


def main():
    paused = False
    if not sys.stdout.isatty():  # pipe mode: a plain stream
        while True:
            text, _ = frame_text()
            print(text, flush=True)
            print("", flush=True)
            time.sleep(INTERVAL)
    import curses

    stdscr = curses.initscr()
    curses.noecho()
    curses.cbreak()
    stdscr.keypad(True)
    try:
        while True:
            text, bar = frame_text()
            stdscr.erase()
            height, width = stdscr.getmaxyx()
            for i, line in enumerate(text.splitlines()):
                if i >= height:
                    break
                try:
                    stdscr.addnstr(i, 0, line, width - 1)
                except curses.error:
                    pass
            stdscr.addnstr(
                min(height - 1, len(text.splitlines()) + 1), 0,
                f"{bar}  q quit, p pause"[: width - 1], width - 1)
            stdscr.refresh()
            deadline = time.time() + INTERVAL
            while time.time() < deadline:
                stdscr.timeout(max(100, int((deadline - time.time()) * 1000)))
                key = stdscr.getch()
                if key == ord("q"):
                    return 0
                if key == ord("p"):
                    paused = not paused
                    deadline = time.time() + INTERVAL if not paused else deadline + 3600
    finally:
        curses.nocbreak()
        curses.echo()
        curses.endwin()


if __name__ == "__main__":
    sys.exit(main())
