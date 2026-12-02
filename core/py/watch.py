#!/usr/bin/env python3
# Purpose: the `asrctl watch` frame (the genctl watch pattern, 5 panels:
#   header · Engine + Hardware · Metrics · Logs; an ANSI TUI with an
#   in-place steady-tick redraw, a plain stream in a pipe, --selfcheck for
#   the battery; keys q/p in a tty only).
#
#   Data: GET /health (public: model/backend/quantization/device/fallback),
#   systemd --user show (state/autostart/uptime), du of the weights and the
#   diarization runtime, and the SERVER'S DEBUG FILE LOG
#   ($GIGAAM_CONFIG_DIR/logs/dd-mm-yyyy/HH-MM-SS/app.log — an unbuffered
#   FileHandler, one dir per server start). The API path logs per request
#   there: «Файл N из M: name» (start), «Длительность записи: M:SS»,
#   «Распознавание завершено: фрагментов — N», «Объём текста: K символов»,
#   «Говорящих найдено: N», «Готово за T (подготовка звука Y с,
#   распознавание Z с)». There is no /jobs and no token machinery — the
#   llmctl token family (Prefill/Кэш/Спекуляция/TTFT) does not exist here.
#   The Logs panel tails THE SAME app.log: service.log mixes three formats
#   (plain logging, a rich handler without stamps that wraps long lines,
#   the uvicorn access log) — a live fact of the 2026-12-02 calibration.
#
#   Metrics (sources): Обработка — «Готово за» (warm avg over the last 20;
#   the first request of a server session is cold — MIOpen/HIP compile —
#   and excluded); RTF — обработка / длительность аудио (the main ASR speed
#   metric); Стадии — звук/распознавание of the last request; В работе —
#   starts without a completion (display-only hint: with concurrent
#   out-of-order completions the name can mismatch); Обработано — session
#   counters (app.log = one server session, so the panel sees the whole run
#   after a restart — bootstrap reads it from the beginning); Последний —
#   audio duration → fragments/chars; Диаризация — last backend + speakers.
#
# Side effects: read-only (HTTP/systemctl/du/files); never touches the stack.
# Limitations/assumptions: stdlib only, 3.8+; a missing field/source → "—"
#   (never "?"); log stamps are HH:MM:SS (a request straddling midnight
#   mis-sizes its duration — accepted, display-only); an old/foreign server
#   — degrade, do not crash.
import glob
import json
import os
import re
import select
import shutil
import signal
import socket
import subprocess
import sys
import termios
import time
import tty
import urllib.request
from collections import deque
from datetime import datetime

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import watch_hw  # noqa: E402

# ── env (set by cmd_watch) ──────────────────────────────────────────────────
PORT = os.environ.get("ASRCTL_WATCH_PORT", "8091")
INTERVAL = int(os.environ.get("ASRCTL_WATCH_INTERVAL", "2"))
UNIT = os.environ.get("ASRCTL_WATCH_UNIT", "asrctl")
PROFILE = os.environ.get("ASRCTL_WATCH_PROFILE", "")
APPLOG_DIR = os.environ.get("ASRCTL_WATCH_APPLOG_DIR", "")  # $DATA_DIR/config/logs
DATA_DIR = os.environ.get("ASRCTL_WATCH_DATA_DIR", "")

HEALTH_EVERY = 10  # /health every N ticks (every tick = noise in the access log)
BAR_W = 8          # the RAM bar width
LABEL_W = 15       # the label column: "CPU температура: " is the widest
PENDING_MAX_AGE_S = 1800  # «В работе» hides entries older than this: a missed
#   completion line must not hang on the screen forever (the 2026-12-02
#   calibration remark)


def http_get(path):
    # @param 1: string      # the API path ("/health")
    # @returns dict|None    # None = the server does not answer
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{PORT}{path}", timeout=3) as r:
            return json.loads(r.read().decode("utf-8", "replace"))
    except Exception:
        return None


def sh(args):
    # @param 1: string[]    # argv
    # @returns string       # stdout, '' on error
    try:
        return subprocess.run(args, capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        return ""


def du_gb(path):
    # @param 1: string   # directory
    # @returns string    # «12.3» GiB | «—»
    out = sh(["du", "-s", path])
    if not out:
        return "—"
    try:
        return f"{int(out.split()[0]) / 1048576:.1f}"
    except (ValueError, IndexError):
        return "—"


def unit_info():
    # @returns dict  # ActiveState/UnitFileState/ExecMainStartTimestamp ('' = missing)
    out = sh(["systemctl", "--user", "show", f"{UNIT}.service",
              "-p", "ActiveState", "-p", "UnitFileState", "-p", "ExecMainStartTimestamp"])
    d = {}
    for line in out.splitlines():
        k, _, v = line.partition("=")
        if v:
            d[k.strip()] = v
    return d


def parse_start_ts(raw):
    # @param 1: string  # systemd: «Tue 2026-12-01 22:14:07 MSK» (a local format)
    # @returns datetime|None
    try:
        return datetime.strptime(" ".join(raw.split()[1:3]), "%Y-%m-%d %H:%M:%S")
    except Exception:
        return None


def uptime_str(started):
    # @returns string  # «6 ч 12 мин» / «52 мин» / «—»
    if started is None:
        return "—"
    s = int((datetime.now() - started).total_seconds())
    if s < 0:
        return "—"
    h, m = s // 3600, s % 3600 // 60
    return f"{h} ч {m} мин" if h else f"{m} мин"


def applog_path():
    # @returns string|None  # the newest app.log = the current server session
    #   (a new dir per start). By mtime, NOT by name: «02-12-2026» sorts
    #   before «30-11-2026» lexicographically.
    if not APPLOG_DIR:
        return None
    best, best_t = None, -1.0
    for p in glob.glob(os.path.join(APPLOG_DIR, "*", "*", "app.log")):
        try:
            t = os.path.getmtime(p)
        except OSError:
            continue
        if t > best_t:
            best, best_t = p, t
    return best


class FileStream:
    """An incremental tail of a plain file: the byte offset persists between
    ticks; a session change (a new app.log dir) or truncation reopens from
    the beginning. `whole` = the FIRST open reads the entire file (app.log
    is one server session — small; this doubles as the bootstrap)."""

    def __init__(self, src, ingest, whole=False):
        # @param 1: callable|string  # the path (or a resolver → the current path)
        # @param 2: callable         # ingest(line_str)
        # @param 3: boolean          # first open from byte 0
        self.src, self.ingest, self.whole = src, ingest, whole
        self.path, self.pos, self.f = None, None, None

    def poll(self):
        # @returns void  # ingest the newly appeared COMPLETE lines (a partial
        #   tail stays for the next tick); any failure — silent (a glitch of a
        #   source is no reason to kill the panel)
        p = self.src() if callable(self.src) else self.src
        if p != self.path:  # first open / the server session changed
            if self.f is not None:
                self.f.close()
            self.f, self.path, self.pos = None, p, None
        if not p:
            return
        try:
            size = os.path.getsize(p)
        except OSError:
            return
        if self.f is None:
            if self.pos is None:
                self.pos = 0 if self.whole else max(0, size - 16384)
            try:
                self.f = open(p, "rb")
            except OSError:
                return
        if size < self.pos:  # truncated → reread from the beginning
            self.pos = 0
            try:
                self.f.close()
                self.f = open(p, "rb")
            except OSError:
                self.f = None
                return
        if size == self.pos:
            return
        self.f.seek(self.pos)
        data = self.f.read(size - self.pos)
        nl = data.rfind(b"\n")
        if nl < 0:
            return  # no complete line yet
        chunk = data[:nl + 1]
        for raw in chunk[:-1].split(b"\n"):
            self.ingest(raw.decode("utf-8", "replace")[:500])
        self.pos += len(chunk)


# ── the app.log metrics tracker ─────────────────────────────────────────────
_LINE_RE = re.compile(r"^\[(\d{2}:\d{2}:\d{2})\] [A-Z]+\s+\| (.*)$")
_RE_DONE = re.compile(r"^Готово за (?:(\d+) ч )?(?:(\d+) мин )?(?:(\d+) сек )?"
                      r"\(подготовка звука ([\d.]+) с, распознавание ([\d.]+) с\)$")
_RE_FRAGS = re.compile(r"^Распознавание завершено: фрагментов текста — (\d+)$")
_RE_CHARS = re.compile(r"^Объём текста: (\d+) символов$")
_RE_SPEAKERS = re.compile(r"^Говорящих найдено: (\d+)$")
_RE_DIAR_BK = re.compile(r"^Определяем, кто говорит \(([\w.-]+)\)")
_RE_LIMIT = re.compile(r"макс\. (\d+) запросов")


def _stamp_sec(s):
    # @returns integer  # "22:14:07" → seconds since midnight
    h, m, sec = s.split(":")
    return int(h) * 3600 + int(m) * 60 + int(sec)


def _pending_fresh(pending, now_sec):
    # @param 1: list      # [{'name','at'}] — the tracker's pending entries
    # @param 2: integer   # the current wall-clock seconds since midnight
    # @returns list       # entries younger than PENDING_MAX_AGE_S. A stamp is
    #   HH:MM:SS (no date): a midnight wrap makes the age negative — an entry
    #   then counts as fresh (conservative: shown rather than hidden)
    fresh = []
    for p in pending:
        age = now_sec - _stamp_sec(p["at"])
        if age <= PENDING_MAX_AGE_S:  # a negative age = a midnight wrap → fresh
            fresh.append(p)
    return fresh


def _clock_sec(v):
    # @returns float|None  # "3:24" → 204; «неизвестна» (ffprobe failed) → None
    try:
        m, s = v.split(":")
        return int(m) * 60 + int(s)
    except Exception:
        return None


class AsrStats:
    """Counters from the app.log stream. The app.log = one server session, so
    «Обработано» covers the whole server run even before the panel opened
    (the FileStream bootstrap feeds the file from the beginning). The first
    completion of a session is cold (MIOpen/HIP compile) — excluded from the
    averages (the genctl warm_done rule)."""

    def __init__(self):
        self.seen_limit = None            # «макс. N запросов одновременно»
        self.pending = []                 # [{'name','at'}] — started, not finished
        self.warm_done = 0
        self.durations = deque(maxlen=20)  # warm с/запрос
        self.rtfs = deque(maxlen=20)
        self.last_duration = self.last_rtf = None
        self.last_conv = self.last_trans = None
        self.last_media = None            # сек аудио последнего запроса
        self.last_frags = self.last_chars = None
        self.last_speakers = None
        self.diar_backend = None
        self.done = self.errors = 0
        self.audio_sec = 0.0
        self.cur_media = None             # «Длительность записи» текущего запроса

    def feed(self, line):
        # @param 1: string  # an app.log line («[HH:MM:SS] LEVEL | body»);
        #   unparseable lines are ignored (foreign formats — degrade)
        m = _LINE_RE.match(line)
        if not m:
            return
        stamp, body = m.group(1), m.group(2).strip()
        if body.startswith("[transcribe] "):
            body = body[len("[transcribe] "):]
        else:
            lim = _RE_LIMIT.search(body)
            if lim:
                self.seen_limit = int(lim.group(1))
            return
        # отказные префиксы ПЕРВЫМИ: «Файл пропущен: …» имеет общий префикс
        # «Файл » со строкой старта и без этого уходит в старт-ветку
        # (живой факт калибровки 2026-12-02: pending копился, ошибки = 0)
        if body.startswith(("Файл пропущен:", "Не удалось обработать",
                            "Ошибка при распознавании")):
            self.errors += 1
            if self.pending:  # a display-only hint: FIFO pop is an approximation
                self.pending.pop(0)
        elif body.startswith("Файл ") and " из " in body:
            self.pending.append({"name": body.split(": ", 1)[1], "at": stamp})
            self.cur_media = None
        elif body.startswith("Длительность записи: "):
            self.cur_media = _clock_sec(body[len("Длительность записи: "):])
        elif body.startswith("Готово за "):
            m = _RE_DONE.match(body)
            if m:
                total = int(m.group(1) or 0) * 3600 + int(m.group(2) or 0) * 60 + int(m.group(3) or 0)
                self._finish(total, float(m.group(4)), float(m.group(5)))
        elif body.startswith("Внимание: распознанный текст пуст"):
            self.last_chars = 0
        else:
            m = _RE_FRAGS.match(body)
            if m:
                self.last_frags = int(m.group(1))
                return
            m = _RE_CHARS.match(body)
            if m:
                self.last_chars = int(m.group(1))
                return
            m = _RE_SPEAKERS.match(body)
            if m:
                self.last_speakers = int(m.group(1))
                return
            m = _RE_DIAR_BK.match(body)
            if m:
                self.diar_backend = m.group(1)

    def _finish(self, total, conv, trans):
        # @param 1: number  # the request total («Готово за»)
        # @param 2: number  # звук-подготовка (ffmpeg), с
        # @param 3: number  # распознавание (inference), с
        if self.pending:
            self.pending.pop(0)
        self.done += 1
        self.last_duration, self.last_conv, self.last_trans = total, conv, trans
        self.warm_done += 1
        if self.warm_done > 1:  # the first request of a session = cold
            self.durations.append(total)
        media = self.cur_media
        self.last_media = media
        if media and media > 0:
            self.audio_sec += media
            rtf = total / media
            self.last_rtf = rtf
            if self.warm_done > 1:
                self.rtfs.append(rtf)
        self.cur_media = None

    def rows(self):
        # @returns dict  # averages or None → "—" in the render
        avg = sum(self.durations) / len(self.durations) if self.durations else None
        ravg = sum(self.rtfs) / len(self.rtfs) if self.rtfs else None
        return {"avg": avg, "last": self.last_duration,
                "rtf_avg": ravg, "rtf_last": self.last_rtf}


# ── render helpers ──────────────────────────────────────────────────────────
def fmt(v, unit="", nd=1):
    # @returns string  # "8.2 с" | "—"
    if v is None:
        return "—"
    return f"{round(v, nd) if nd else int(v)}{unit}"


def ram_bar(used_frac, width=BAR_W):
    # @param 1: float|None  # used/total (0..1+)
    # @returns string       # "██░░░░░░"; no data → "—"
    if used_frac is None:
        return "—"
    f = int(min(max(used_frac, 0), 1) * width)
    return "█" * f + "░" * (width - f)


_USE_COLOR = sys.stdout.isatty()


def c(text, code):
    # @param 1: string  # text
    # @param 2: string  # '31' red | '33' yellow
    # @returns string   # with the ANSI code in a tty, without — otherwise
    return f"\033[{code}m{text}\033[0m" if _USE_COLOR else text


def temp_col(v):
    # @returns string  # the colored "86.2°C" (>=90 red, >=80 yellow)
    s = fmt(v, "°C", 1)
    if v is None:
        return s
    return c(s, "31" if v >= 90 else "33" if v >= 80 else "")


def log_noise(line):
    # @returns boolean  # True = a noise line of OUR OWN polling (the access
    #   log of GET /health); the Logs panel hides it, everything stays in the
    #   log file
    return '"GET /health' in line


def log_col(line):
    # @returns string  # a colored line: ERROR/Traceback→red, WARNING→yellow
    if "ERROR" in line or "Traceback" in line:
        return c(line, "31")
    if "WARNING" in line or "WARN" in line:
        return c(line, "33")
    return line


# ── data gathering ──────────────────────────────────────────────────────────
_health = None
_tick_n = 0
stats = AsrStats()
logs = deque(maxlen=500)  # the app.log ring (the Logs panel)


def _log_ingest(line):
    line = line.rstrip()
    if line.strip() and not log_noise(line):
        logs.append(line)


_log_stream = FileStream(applog_path, _log_ingest, whole=True)
_applog_stream = FileStream(applog_path, stats.feed, whole=True)


def gather():
    # @returns dict  # a snapshot of the Engine panel's data for one tick.
    #   /health runs every HEALTH_EVERY ticks: polling it every tick litters
    #   the access log; between polls the model/backend live in the cache —
    #   static facts of a live server.
    global _health, _tick_n
    _tick_n += 1
    if _tick_n % HEALTH_EVERY == 1 or _health is None:
        _health = http_get("/health") or None
    asr = (_health or {}).get("asr") or {}
    return {"unit": unit_info(), "health_ok": bool(_health), "asr": asr,
            "limit": stats.seen_limit,
            "weights_du": du_gb(os.path.join(DATA_DIR, "huggingface")) if DATA_DIR else "—",
            "runtimes_du": du_gb(os.path.join(DATA_DIR, "runtimes")) if DATA_DIR else "—"}


def hw_snapshot():
    # @returns dict  # a per-tick Hardware snapshot (sysfs can blink a field → None)
    mem = watch_hw.read_mem()
    gpu = watch_hw.read_gpu()
    total, avail = (mem or {}).get("total_gib"), (mem or {}).get("available_gib")
    used = round(total - avail, 1) if total is not None and avail is not None else None
    return {"cpu_temp": watch_hw.read_cpu_temp(), "gpu": gpu,
            "ram_used": used, "ram_total": total}


# ── panel contents: list[(plain, colored)] ──────────────────────────────────
def _kv(label, value_plain, value_col=None):
    # @returns (string, string)  # a "Metric: value" line; plain — for width
    #   math, colored — for output (escapes do not change width)
    plain = f"{label + ':':<{LABEL_W}} {value_plain}"
    col = f"{label + ':':<{LABEL_W}} {value_col if value_col is not None else value_plain}"
    return plain, col


def engine_panel(d):
    # @returns list[(plain, colored)]  # the Engine panel (flat rows)
    u, asr = d["unit"], d["asr"]
    auto = "on" if u.get("UnitFileState") == "enabled" else "off"
    bk = [asr.get("active_backend") or "—"]
    if asr.get("quantization"):
        bk.append(str(asr["quantization"]))
    if asr.get("device") and asr["device"] != "N/A":
        bk.append(str(asr["device"]))
    lim = f"{d['limit']} запр (лимит)" if d.get("limit") else "—"
    return [
        _kv("Аптайм", uptime_str(parse_start_ts(u.get("ExecMainStartTimestamp", "")))),
        _kv("Сервис", f"{u.get('ActiveState') or '—'} · автостарт {auto}"),
        _kv("Модель", str(asr.get("model") or "—")),
        _kv("Бэкенд", " · ".join(bk)),
        _kv("Фолбэк", str(asr.get("fallback_reason") or "—")),
        _kv("Параллелизм", lim),
        _kv("Веса моделей", f"{d['weights_du']} GiB"),
        _kv("Рантайм диар.", f"{d['runtimes_du']} GiB"),
    ]


def hw_panel(hw):
    # @returns list[(plain, colored)]  # the Hardware panel — the llmctl
    #   «Железо» block unchanged (Russian rows, RAM colored by the ABSOLUTE
    #   free: <3 GiB red, 3–5.9 yellow — fix:w41, ratified 2026-11-25)
    gpu = hw["gpu"] or {}
    g = lambda k: gpu.get(k)  # noqa: E731  # None → "—" by the render
    used, total = hw["ram_used"], hw["ram_total"]
    frac = used / total if used is not None and total else None
    ram_plain = f"{ram_bar(frac)} {fmt(used)}/{fmt(total, ' GiB')}" if used is not None else "—"
    free = total - used if used is not None and total is not None else None
    ram_col = ram_plain if free is None else (
        f"{c(ram_bar(frac), '31' if free < 3 else '33' if free < 6 else '')}"
        f" {fmt(used)}/{fmt(total, ' GiB')}")
    return [
        _kv("CPU температура", fmt(hw["cpu_temp"], "°C", 1), temp_col(hw["cpu_temp"])),
        _kv("GPU температура", fmt(g("temp_c"), "°C", 1), temp_col(g("temp_c"))),
        _kv("GPU частота", fmt(g("sclk_mhz"), " МГц", 0)),
        _kv("GPU загрузка", fmt(g("busy_pct"), " %", 0)),
        _kv("GPU мощность", fmt(g("power_w"), " W", 0)),
        _kv("RAM", ram_plain, ram_col),
    ]


def metrics_panel(d, st):
    # @returns list[(plain, colored)]  # the ONLY panel with its own specifics:
    #   audio instead of tokens/images
    r = st.rows()
    now = time.localtime()
    pend = _pending_fresh(st.pending, now.tm_hour * 3600 + now.tm_min * 60 + now.tm_sec)
    work = "—"
    if pend:
        p = pend[-1]  # the newest start is the one most likely running
        work = f"{len(pend)}/{st.seen_limit or '—'} · {p['name']} (с {p['at']})"
    stages = "—" if st.last_conv is None else \
        f"звук {fmt(st.last_conv, ' с', 1)} · распозн {fmt(st.last_trans, ' с', 1)}"
    mins = int(st.audio_sec // 60)
    total = f"{st.done} запр · {st.errors} ошиб · {mins} мин аудио"
    last = "—"
    if st.last_duration is not None:
        mm = f"{int(st.last_media // 60)}:{int(st.last_media % 60):02d}" \
            if st.last_media else "—"
        fr = st.last_frags if st.last_frags is not None else "—"
        ch = st.last_chars if st.last_chars is not None else "—"
        last = f"{mm} аудио · {fr} фраг · {ch} симв"
    diar = "—"
    if st.diar_backend or st.last_speakers is not None:
        sp = f"{st.last_speakers} спик" if st.last_speakers is not None else "—"
        diar = f"{st.diar_backend or '—'} · {sp} (посл)"
    return [
        _kv("Обработка", f"{fmt(r['avg'], ' с')} (avg) · {fmt(r['last'], ' с')} (last)"),
        _kv("RTF", f"{fmt(r['rtf_avg'], '×', 2)} (avg) · {fmt(r['rtf_last'], '×', 2)} (last)"),
        _kv("Стадии", stages),
        _kv("В работе", work),
        _kv("Обработано", total),
        _kv("Последний", last),
        _kv("Диаризация", diar),
    ]


# ── frame rendering ─────────────────────────────────────────────────────────
def _prow(row, inner):
    # @returns string  # a panel row's body: clip by the PLAIN length (escapes
    #   do not change width); the colored variant may break on clipping — a
    #   rare case, fine
    plain, col = row
    if len(plain) > inner:
        return plain[:inner]
    return col + " " * (inner - len(plain))


def _panel(title, rows, width):
    # @returns string[]  # the "┌─ title ─…┐" border; height = len(rows) + 2
    inner = width - 4
    out = ["┌─ " + title + " " + "─" * max(width - 5 - len(title), 1) + "┐"]
    for i in range(max(len(rows), 1)):
        out.append("│ " + _prow(rows[i] if i < len(rows) else ("", ""), inner) + " │")
    return out + ["└" + "─" * (width - 2) + "┘"]


def build_frame(d, st, hw, log_rows, paused, W=None, H=None):
    # @returns string  # the frame: header + Engine|Hardware + Metrics +
    #   Logs; fits H lines (logs take the rest, min 3). The full width W —
    #   main_loop disables wrapping (\033[?7l).
    term = shutil.get_terminal_size((100, 30))
    W, H = W or term.columns, H or term.lines

    # header: an indent + the server-state bullet (green/yellow/red) + the title
    ok = d.get("health_ok") and (d.get("asr") or {}).get("loader_loaded")
    maybe = ((d.get("asr") or {}).get("loader_loaded") is not None and not ok) or \
        (not d.get("health_ok") and d["unit"].get("ActiveState") == "active")
    bullet = c("●", "32" if ok else "33" if maybe else "31")
    left_vis = f" ● asrctl watch | {socket.gethostname()} · 127.0.0.1:{PORT} · {PROFILE or '—'}"
    right = ("PAUSED · p — resume" if paused else "logs: live, pause: p") + " | q — quit"
    mid = f"interval {INTERVAL} s"
    pad = max(W - len(left_vis) - len(right) - len(mid) - 4, 1)
    header = (left_vis + " " * pad + mid + "  " + right)[:W]
    if _USE_COLOR:
        header = header.replace(" ● ", f" {bullet} ", 1)

    eng, hwp = engine_panel(d), hw_panel(hw)
    met = metrics_panel(d, st)
    w1 = min(max(int(W * 0.52), 30), max(W - 34, 30))
    w2 = W - w1 - 1
    n_top = max(len(eng), len(hwp))
    t_l = _panel("Движок", eng + [("", "")] * (n_top - len(eng)), w1)
    t_r = _panel("Железо", hwp + [("", "")] * (n_top - len(hwp)), w2)

    lines = [header] + [l + " " + r for l, r in zip(t_l, t_r)]
    lines += _panel("Метрики", met, W)
    h_logs = max(3, H - len(lines))
    inner = W - 4
    rows = [(ln[:inner], log_col(ln[:inner])) for ln in log_rows[-(h_logs - 2):]]
    rows += [("", "")] * (h_logs - 2 - len(rows))
    if not d.get("health_ok", True) and all(not p for p, _cl in rows):
        hint = "server is down or loading — asrctl start"
        rows[0] = (hint, c(hint, "33"))
    lines += _panel("Логи", rows, W)
    return "\n".join(lines[:H])


def render_plain(d, st, hw, log_tail):
    # @returns string  # a segment per panel, " | " — in a pipe
    parts = [" | ".join(p for p, _cl in engine_panel(d)),
             " | ".join(p for p, _cl in hw_panel(hw)),
             " | ".join(p for p, _cl in metrics_panel(d, st)),
             (log_tail or ["—"])[-1]]
    return " | ".join(parts)


def render_tui(d, st, hw, paused):
    # @returns string  # an ANSI frame. FIRST frame (and after a resize or a
    #   failed tick): 2J+H+J; a STEADY tick: just ESC[H and an in-place
    #   overwrite of the whole W×H rectangle (no flicker; the erase is never
    #   at the TAIL — without a trailing \n the cursor rests ON the last
    #   cell, and a tail \033[J would wipe the border corner). The genctl
    #   field notes of 2026-11-27/29.
    term = shutil.get_terminal_size((100, 30))
    size = (term.columns, term.lines)
    full = (not getattr(render_tui, "_drawn", False)
            or getattr(render_tui, "_size", None) != size)
    render_tui._drawn = True
    render_tui._size = size
    head = "\033[2J\033[H\033[J" if full else "\033[H"
    log_rows = list(logs)
    frame = build_frame(d, st, hw, log_rows, paused)
    return f"{head}\033[?25l{frame}"


def _tick(st, is_tty):
    # @param 1: AsrStats     # the app.log tracker
    # @param 2: boolean       # tty mode (a TUI frame) or a pipe (plain)
    # @returns void           # one update tick; ANY tick failure — a "tick
    #   failed: …" line and the panel lives on (never a traceback)
    try:
        _log_stream.poll()
        _applog_stream.poll()
        d = gather()
        d["hw"] = hw_snapshot()
        if is_tty:
            sys.stdout.write(render_tui(d, st, d["hw"], False))
            sys.stdout.flush()
        else:
            print(render_plain(d, st, d["hw"], list(logs)), flush=True)
        return d
    except BrokenPipeError:
        raise
    except Exception as e:  # noqa: BLE001  a glitch of a source is no reason to kill the panel
        render_tui._drawn = False  # the next successful frame does a full redraw
        print(f"tick failed: {type(e).__name__}: {e}", flush=True)


def _catch_exit_signals():
    # @returns void  # SIGTERM/SIGHUP (an ssh window closed, a kill) raise
    #   SystemExit so main_loop's finally restores the terminal
    def _raise(*_a):
        raise SystemExit(1)
    for sig in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, _raise)


def main_loop():
    _catch_exit_signals()
    is_tty = sys.stdout.isatty()
    paused = False
    last_d = last_hw = None
    fd = None
    old_attrs = None
    if is_tty:
        fd = sys.stdin.fileno()
        old_attrs = termios.tcgetattr(fd)
        tty.setcbreak(fd)
        # wrapping is off: a line exactly as wide as the terminal does not wrap —
        # the border draws its corner in the last column, the screen does not scroll
        sys.stdout.write("\033[?7l")
        sys.stdout.flush()
    try:
        while True:
            if not paused:
                out = _tick(stats, is_tty)
                if out:
                    last_d, last_hw = out, out["hw"]
            if not is_tty:
                time.sleep(INTERVAL)
                continue
            r, _w, _x = select.select([sys.stdin], [], [], INTERVAL)
            if r:
                key = os.read(fd, 1).lower()
                if key == b"q":
                    break
                if key == b"p":
                    paused = not paused
                    render_tui._drawn = False  # after a pause — a full frame
                    if last_d:
                        sys.stdout.write(render_tui(last_d, stats, last_hw, paused))
                        sys.stdout.flush()
    except BrokenPipeError:
        try:
            sys.stdout.close()
        except Exception:
            pass
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stderr.fileno())
    except KeyboardInterrupt:
        pass
    finally:
        if is_tty:
            termios.tcsetattr(fd, termios.TCSADRAIN, old_attrs)
            sys.stdout.write("\033[?7h\033[?25h\033[0m")
            sys.stdout.flush()


# ── selfcheck (the battery: rc 0 = the panel is alive) ──────────────────────
def selfcheck():
    # @returns never   # an assert chain; prints "SELFCHECK: OK", rc 0
    import tempfile

    st = AsrStats()

    def ln(body, t="22:14:07", lvl="DEBUG"):
        return f"[{t}] {lvl:<8}| {body}"

    # the tracker: the limit line, a full request lifecycle
    st.feed(ln("API готов к работе (макс. 3 запросов одновременно)", lvl="INFO"))
    assert st.seen_limit == 3, "параллелизм из строки старта"
    st.feed(ln("[transcribe] Файл 1 из 1: a.wav", t="22:00:10"))
    assert len(st.pending) == 1 and st.pending[0]["name"] == "a.wav"
    st.feed(ln("[transcribe] Длительность записи: 1:00"))
    st.feed(ln("[transcribe] Распознавание завершено: фрагментов текста — 4"))
    st.feed(ln("[transcribe] Объём текста: 300 символов"))
    st.feed(ln("[transcribe] Готово за 1 мин 30 сек (подготовка звука 1.2 с, распознавание 87.0 с)",
               t="22:01:40"))
    assert st.done == 1 and st.errors == 0, "первый запрос засчитан"
    assert st.last_duration == 90 and st.last_conv == 1.2 and st.last_trans == 87.0, "стадии"
    assert st.last_rtf == 1.5 and st.audio_sec == 60, "RTF по «Длительности записи»"
    assert len(st.durations) == 0, "первый запрос сессии холодный — из avg исключён"
    assert st.last_frags == 4 and st.last_chars == 300, "фрагменты/символы"

    # второй (тёплый) запрос: «0 мин 5 сек» форма, «неизвестна» длительность
    st.feed(ln("[transcribe] Файл 1 из 1: b.wav", t="22:02:00"))
    st.feed(ln("[transcribe] Длительность записи: неизвестна"))
    st.feed(ln("[transcribe] Готово за 0 мин 5 сек (подготовка звука 0.5 с, распознавание 4.0 с)",
               t="22:02:05"))
    assert st.done == 2 and len(st.durations) == 1 and st.durations[0] == 5, "тёплый в avg"
    assert st.last_rtf == 1.5, "нет длительности аудио → RTF держит последнее (hold)"
    assert st.audio_sec == 60, "неизвестная длительность не попадает в мин аудио"
    assert st.rtfs == deque() and st.last_media is None, "cold-RTF не в avg-deque"

    # ошибка + диаризация + пустой текст
    st.feed(ln("[transcribe] Определяем, кто говорит (pyannote-community)…"))
    st.feed(ln("[transcribe] Говорящих найдено: 2"))
    st.feed(ln("[transcribe] Файл 1 из 1: c.wav", t="22:03:00"))
    st.feed(ln("[transcribe] Ошибка при распознавании речи: boom"))
    assert st.errors == 1 and not st.pending, "ошибка снимает «В работе»"
    # «Файл пропущен» имеет префикс «Файл » — не должен считаться стартом
    # (калибровка 2026-12-02: ветка старта заслоняла отказ, pending рос)
    st.feed(ln("[transcribe] Файл 1 из 1: fake.wav", t="22:03:10"))
    st.feed(ln("[transcribe] Файл пропущен: fake.wav"))
    assert st.errors == 2 and not st.pending, "пропуск не старт и считается ошибкой"
    st.feed(ln("[transcribe] Внимание: распознанный текст пуст"))
    assert st.last_chars == 0, "пустой текст — это 0, а не «—»"
    assert st.diar_backend == "pyannote-community" and st.last_speakers == 2, "диаризация"

    # «… ч … мин» форма total
    st.feed(ln("[transcribe] Файл 1 из 1: long.ogg", t="22:04:00"))
    st.feed(ln("[transcribe] Длительность записи: 10:00"))
    st.feed(ln("[transcribe] Готово за 1 ч 2 мин (подготовка звука 1.0 с, распознавание 2.0 с)"))
    assert st.last_duration == 3720, "часы в «Готово за»"
    assert st.audio_sec == 660 and st.last_rtf == 6.2, "RTF 3720/600"

    r = st.rows()
    assert r["avg"] == (5 + 3720) / 2 and r["rtf_avg"] == 6.2, "avg по тёплым"
    assert st.rows() == st.rows(), "rows без износа"

    # «В работе»: age-cap — пропущенное завершение не висит вечно
    fresh = _pending_fresh([{"name": "a", "at": "22:14:07"}], 22 * 3600 + 15 * 60)
    assert len(fresh) == 1, "свежая запись видна"
    assert _pending_fresh([{"name": "a", "at": "22:14:07"}], 22 * 3600 + 45 * 60) == [], \
        "старше получаса — спрятана"
    assert len(_pending_fresh([{"name": "a", "at": "23:59:00"}], 60)) == 1, \
        "переход через полночь — консервативно видна"

    # FileStream: инкрементальный хвост, склейка частичной строки, усечение
    tmp = tempfile.mkdtemp()
    fp = os.path.join(tmp, "log")
    sink = []
    open(fp, "w").write("line1\nline2\n")
    fs = FileStream(fp, sink.append)
    fs.poll()
    assert sink == ["line1", "line2"], "первое чтение"
    fs.poll()
    assert sink == ["line1", "line2"], "без нового — без повторов"
    with open(fp, "a") as f:
        f.write("line3\npar")
    fs.poll()
    assert sink == ["line1", "line2", "line3"], "частичная строка ждёт хвост"
    with open(fp, "a") as f:
        f.write("tial\n")
    fs.poll()
    assert sink[-1] == "partial", "хвост склеен целиком"
    open(fp, "w").write("fresh\n")
    fs.poll()
    assert sink[-1] == "fresh", "усечение → перечитано с начала"

    # смена сессии (резолвер вернул другой путь) → новое чтение с нуля
    fp2 = os.path.join(tmp, "log2")
    open(fp2, "w").write("new session\n")
    fs2 = FileStream(lambda: fp2, sink.append, whole=True)
    fs2.poll()
    assert sink[-1] == "new session", "новая сессия app.log"

    # RAM bar + sysfs: фейковые деревья через ASRCTL_* seam
    assert ram_bar(0.5) == "████░░░░" and ram_bar(None) == "—", "RAM bar"
    drm = os.path.join(tmp, "drm", "card0", "device")
    hwm = os.path.join(drm, "hwmon", "hwmon0")
    os.makedirs(hwm)
    open(os.path.join(drm, "vendor"), "w").write("0x1002")
    open(os.path.join(drm, "gpu_busy_percent"), "w").write("87")
    for name, val in (("temp1_input", "87000"), ("freq1_input", "2750000000"),
                      ("power1_input", "120000000")):
        open(os.path.join(hwm, name), "w").write(val)
    k10 = os.path.join(tmp, "hwmon", "hwmon1")
    os.makedirs(k10)
    open(os.path.join(k10, "name"), "w").write("k10temp")
    open(os.path.join(k10, "temp1_input"), "w").write("86200")
    memf = os.path.join(tmp, "meminfo")
    open(memf, "w").write("MemTotal:       65000000 kB\nMemAvailable:    25000000 kB\n")
    os.environ["ASRCTL_SYSFS_DRM"] = os.path.join(tmp, "drm")
    os.environ["ASRCTL_SYSFS_HWMON"] = os.path.join(tmp, "hwmon")
    os.environ["ASRCTL_PROC_MEMINFO"] = memf
    try:
        gpu = watch_hw.read_gpu()
        assert gpu and gpu["temp_c"] == 87.0 and gpu["busy_pct"] == 87.0, "gpu sysfs"
        assert gpu["sclk_mhz"] == 2750.0 and gpu["power_w"] == 120.0, "freq/power scales"
        assert watch_hw.read_cpu_temp() == 86.2, "k10temp"
        mem = watch_hw.read_mem()
        assert mem == {"available_gib": 23.8, "total_gib": 62.0}, "meminfo"
        hw = hw_snapshot()
        assert hw["ram_used"] == 38.2 and hw["gpu"]["temp_c"] == 87.0, "hardware slice"
        # пустое дерево → None в своих полях, панели печатают «—»
        os.environ["ASRCTL_SYSFS_DRM"] = os.path.join(tmp, "empty")
        os.environ["ASRCTL_SYSFS_HWMON"] = os.path.join(tmp, "empty")
        os.environ["ASRCTL_PROC_MEMINFO"] = os.path.join(tmp, "nope")
        assert watch_hw.read_gpu() is None and watch_hw.read_cpu_temp() is None, "no card → None"
        hw_rows = hw_panel(hw_snapshot())
        assert all("—" in p for p, _cl in hw_rows), "hardware degrades to em-dash"
    finally:
        for k in ("ASRCTL_SYSFS_DRM", "ASRCTL_SYSFS_HWMON", "ASRCTL_PROC_MEMINFO"):
            os.environ.pop(k, None)

    # unit-info: парсер systemd-вывода + аптайм
    u = {}
    for line in ("ActiveState=active", "UnitFileState=enabled",
                 "ExecMainStartTimestamp=Tue 2026-12-01 22:14:07 MSK"):
        k, _, v = line.partition("=")
        u[k] = v
    assert u["ActiveState"] == "active" and u["UnitFileState"] == "enabled", "unit fields"
    assert parse_start_ts(u["ExecMainStartTimestamp"]) is not None, "systemd stamp"
    assert parse_start_ts("garbage") is None and uptime_str(None) == "—", "uptime degrades"
    assert uptime_str(datetime.now()) == "0 мин", "uptime just started"

    # frame: все блоки на месте, высота — ровно экран
    d = {"unit": u, "health_ok": True, "limit": 3,
         "asr": {"model": "v4_rnnt", "active_backend": "pytorch", "device": "cuda:0",
                 "quantization": None, "fallback_reason": None, "loader_loaded": True},
         "weights_du": "2.1", "runtimes_du": "4.7",
         "hw": hw_snapshot()}
    st2 = AsrStats()
    st2.feed(ln("[transcribe] Файл 1 из 1: armstrong.oga", t="22:30:00"))
    st2.feed(ln("[transcribe] Длительность записи: 3:24"))
    st2.feed(ln("[transcribe] Готово за 20 сек (подготовка звука 1.5 с, распознавание 18.0 с)",
                t="22:30:20"))
    log_src = [f"[22:30:{i:02d}] INFO     | line {i}" + (" WARNING x" if i % 5 == 0 else "")
               for i in range(40)]
    frame = build_frame(d, st2, d["hw"], log_src, paused=False, W=100, H=30)
    assert len(frame.splitlines()) == 30, "frame fills the screen exactly"
    assert all(len(l) <= 100 for l in frame.splitlines()), "lines within full width (?7l)"
    assert "┘" in frame.splitlines()[-1][-3:], "corner in the last column"
    for token in ("asrctl watch", "●", "Движок", "Железо", "Метрики", "Логи",
                  "Аптайм", "Сервис", "Модель", "v4_rnnt", "Бэкенд", "pytorch · cuda:0",
                  "Фолбэк", "Параллелизм", "3 запр (лимит)", "Веса моделей", "Рантайм диар.",
                  "CPU температура", "GPU температура", "GPU частота", "GPU загрузка",
                  "GPU мощность", "RAM", "Обработка", "RTF", "Стадии",
                  "звук 1.5 с · распозн 18.0 с", "В работе", "—", "Обработано",
                  "1 запр · 0 ошиб · 3 мин аудио", "Последний", "3:24 аудио",
                  "interval 2 s", "q — quit"):
        assert token in frame, f"{token!r} missing from frame"
    assert "PAUSED" in build_frame(d, st2, d["hw"], log_src, paused=True, W=100, H=30), "paused"

    # наш шум поллинга не доходит до Логи
    assert log_noise('INFO:     1.2.3.4:5 - "GET /health HTTP/1.1" 200 OK'), "/health noise"
    assert not log_noise('INFO:     1.2.3.4:5 - "POST /v1/audio/transcriptions" 200 OK'), \
        "POST-строки остаются"

    print("SELFCHECK: OK")
    raise SystemExit(0)


def main():
    if "--selfcheck" in sys.argv[1:]:
        selfcheck()
    if not sys.stdout.isatty():  # pipe mode: a plain stream
        while True:
            _tick(stats, False)
            time.sleep(INTERVAL)
    main_loop()
    return 0


if __name__ == "__main__":
    sys.exit(main())
