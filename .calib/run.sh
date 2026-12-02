#!/usr/bin/env bash
# asr-calib runner: client-side job measurements (curl timings + response
# fields) while `asrctl watch` samples in the background. Results: JSONL.
set -euo pipefail
cd ~/asr-calib
KEY=$(cat ~/asrctl/.data/api_key)
URL=http://127.0.0.1:8091/v1/audio/transcriptions
RES=results.jsonl
: > "$RES"

parse() { # name file http_code time_total size_upload body_json
  python3 - "$@" <<'PYEOF'
import json, sys
name, file, code, tt, sz, body = sys.argv[1:7]
try:
    j = json.loads(body)
except Exception:
    j = {}
err = (j.get("error") or {}).get("message") if isinstance(j.get("error"), dict) else None
spk = None
if isinstance(j.get("segments"), list):
    spk = sorted({s.get("speaker") for s in j["segments"] if s.get("speaker")})
row = {"job": name, "file": file, "http": code, "client_s": round(float(tt), 2),
       "upload_mb": round(int(sz) / 1048576, 1),
       "srv_duration": j.get("duration"), "text_len": len(j.get("text") or ""),
       "n_segments": len(j.get("segments") or []), "speakers": spk, "err": err}
print(json.dumps(row, ensure_ascii=False))
PYEOF
}

job() { # name file [extra curl forms...]
  local name="$1" file="$2"; shift 2
  local meta body code tt sz
  meta=$(curl -sS --max-time 2400 -w '\n%{http_code} %{time_total} %{size_upload}' \
    -H "Authorization: Bearer $KEY" -F "file=@$file" -F "model=whisper-1" \
    -F "response_format=verbose_json" "$@" "$URL")
  body=$(printf '%s' "$meta" | sed '$d')
  read -r code tt sz <<< "$(printf '%s' "$meta" | tail -1)"
  parse "$name" "$file" "$code" "$tt" "$sz" "$body" | tee -a "$RES"
}

echo "== baseline: 6 s idle (watch captures empty ticks)"
sleep 6

echo "== J1 probe (6 s speech)"
job J1-probe "$HOME/asrctl/core/assets/diarize-probe.wav"
sleep 3

echo "== J2 long.wav (900 s)"
job J2-long-wav long.wav
sleep 3

echo "== J3 long.mp3 (900 s, compressed)"
job J3-long-mp3 long.mp3
sleep 3

echo "== J4 noise (30 s, expect empty text)"
job J4-noise noise.wav
sleep 3

echo "== J5 armstrong (noisy 1969 radio)"
job J5-armstrong armstrong.oga
sleep 3

echo "== J6 corrupt (truncated wav, expect failure)"
job J6-corrupt corrupt.wav
sleep 3

echo "== J7 diarize probe (pyannote-community)"
job J7-diarize "$HOME/asrctl/core/assets/diarize-probe.wav" \
  -F "diarize=true" -F "diarization_backend=pyannote-community" \
  -F "response_format=diarized_json"
sleep 3

echo "== J8 concurrency: long.mp3 + probe x3 (semaphore 3)"
curl -sS --max-time 2400 -H "Authorization: Bearer $KEY" \
  -F "file=@long.mp3" -F "model=whisper-1" -F "response_format=verbose_json" \
  "$URL" -o j8a.json -w '%{http_code} %{time_total} %{size_upload}\n' > j8a.meta & p1=$!
curl -sS --max-time 2400 -H "Authorization: Bearer $KEY" \
  -F "file=@$HOME/asrctl/core/assets/diarize-probe.wav" -F "model=whisper-1" \
  -F "response_format=verbose_json" "$URL" -o j8b.json \
  -w '%{http_code} %{time_total} %{size_upload}\n' > j8b.meta & p2=$!
curl -sS --max-time 2400 -H "Authorization: Bearer $KEY" \
  -F "file=@$HOME/asrctl/core/assets/diarize-probe.wav" -F "model=whisper-1" \
  -F "response_format=verbose_json" "$URL" -o j8c.json \
  -w '%{http_code} %{time_total} %{size_upload}\n' > j8c.meta & p3=$!
curl -sS --max-time 2400 -H "Authorization: Bearer $KEY" \
  -F "file=@$HOME/asrctl/core/assets/diarize-probe.wav" -F "model=whisper-1" \
  -F "response_format=verbose_json" "$URL" -o j8d.json \
  -w '%{http_code} %{time_total} %{size_upload}\n' > j8d.meta & p4=$!
wait $p1 $p2 $p3 $p4
for x in a b c d; do
  read -r code tt sz < "j8$x.meta"
  case $x in a) f=long.mp3 ;; *) f=probe.wav ;; esac
  parse "J8-$x-par" "$f" "$code" "$tt" "$sz" "$(cat "j8$x.json")" | tee -a "$RES"
done
sleep 4
echo "== done"
