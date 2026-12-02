#!/usr/bin/env bash
# asr-calib: prepare test assets on the target machine
set -euo pipefail
cd ~/asr-calib
P="$HOME/asrctl/core/assets/diarize-probe.wav"
N=150
: > list.txt
i=0
while [ $i -lt $N ]; do printf "file '%s'\n" "$P" >> list.txt; i=$((i+1)); done
rm -f long.wav long.mp3 noise.wav corrupt.wav
ffmpeg -y -loglevel error -f concat -safe 0 -i list.txt -c copy long.wav
ffmpeg -y -loglevel error -i long.wav -b:a 96k long.mp3
ffmpeg -y -loglevel error -f lavfi -i "anoisesrc=color=white:duration=30" -ar 16000 -ac 1 noise.wav
head -c 300000 long.wav > corrupt.wav
for f in long.wav long.mp3 noise.wav corrupt.wav; do
  printf '%s: %s s, %s\n' "$f" "$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$f" 2>/dev/null || echo UNREADABLE)" "$(du -h "$f" | cut -f1)"
done
