#!/usr/bin/env bash
# repro: does the watch ingest a failure line written mid-capture?
set -uo pipefail
cd ~/asr-calib
KEY=$(cat ~/asrctl/.data/api_key)
URL=http://127.0.0.1:8091/v1/audio/transcriptions
rm -f repro.log
nohup ~/asrctl/asrctl watch --interval 2 > repro.log 2>&1 &
WPID=$!
sleep 4
printf 'not audio two\n' > fake2.wav
curl -sS --max-time 120 -H "Authorization: Bearer $KEY" \
  -F "file=@fake2.wav" -F "model=whisper-1" "$URL" -o /dev/null
echo "sent at $(date +%H:%M:%S)"
sleep 10
kill $WPID
sleep 1
echo "--- последние 3 кадра:"
tail -3 repro.log | grep -o "Обработано:[^|]*" 
tail -3 repro.log | grep -o "В работе:[^|]*"
echo "--- переходы Обработано:"
grep -o "Обработано:[^|]*" repro.log | uniq -c
