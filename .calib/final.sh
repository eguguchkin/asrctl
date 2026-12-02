#!/usr/bin/env bash
# asr-calib: error-path job + external cross-checks + stop the watch capture
set -euo pipefail
cd ~/asr-calib
KEY=$(cat ~/asrctl/.data/api_key)
URL=http://127.0.0.1:8091/v1/audio/transcriptions

echo "== E1 fake.wav (text inside .wav: ffmpeg must fail)"
printf 'this is not audio at all, just plain text bytes for the failure path\n' > fake.wav
curl -sS --max-time 120 -w '\nHTTP %{http_code} in %{time_total}s\n' \
  -H "Authorization: Bearer $KEY" -F "file=@fake.wav" -F "model=whisper-1" \
  "$URL" | tail -3
sleep 6

echo "== external cross-checks"
systemctl --user show asrctl.service -p ActiveState -p UnitFileState -p ExecMainStartTimestamp
echo "-- du:"
du -sh ~/asrctl/.data/huggingface ~/asrctl/.data/runtimes 2>/dev/null
echo "-- RAM (free -g):"
free -g | head -2
echo "-- gpu busy samples (5 x 1s):"
for i in 1 2 3 4 5; do cat /sys/class/drm/card*/device/gpu_busy_percent 2>/dev/null | head -1; sleep 1; done
echo "-- MAX_CONCURRENT from unit env:"
grep -c "MAX_CONCURRENT" ~/asrctl/.env || echo "not in canon (api.py default 3)"

echo "== ground truth: app.log events of this session"
APPLOG=$(ls -t ~/asrctl/.data/config/logs/*/*/app.log | head -1)
echo "applog: $APPLOG"
grep -c "Файл [0-9]* из" "$APPLOG" || true
grep -c "Готово за" "$APPLOG" || true
grep -cE "Файл пропущен|Не удалось обработать|Ошибка при распознавании" "$APPLOG" || true
grep "макс\." "$APPLOG" | tail -1

kill "$(cat watch.pid)" 2>/dev/null || true
sleep 1
echo "== watch.log frames: $(grep -c 'asrctl watch' watch.log 2>/dev/null || echo 0)"
tail -2 watch.log | cut -c1-400
