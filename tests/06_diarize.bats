#!/usr/bin/env bats
# 06 — diarize prewarm: markers, token handling, the locked C/E branch
# (network is faked via DIARIZE_HF_STATUS — real HF is never touched).

load 'helpers'

faux_community() { # complete env + models (faux dirs)
  mkdir -p "$DATA_DIR/runtimes/community-1/bin" \
    "$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc"
  printf '#!/bin/sh\n' >"$DATA_DIR/runtimes/community-1/bin/python"
  chmod +x "$DATA_DIR/runtimes/community-1/bin/python"
  : >"$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc/config.yaml"
  : >"$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc/pytorch_model.bin"
}

@test "diarize_runtime_python: absent → rc 1; flat layout → path" {
  setup_core
  run diarize_runtime_python
  [ "$status" -eq 1 ]
  mkdir -p "$DATA_DIR/runtimes/community-1/bin"
  printf '#!/bin/sh\n' >"$DATA_DIR/runtimes/community-1/bin/python"
  chmod +x "$DATA_DIR/runtimes/community-1/bin/python"
  out=$(diarize_runtime_python)
  [[ "$out" == *"/runtimes/community-1/bin/python" ]]
}

@test "diarize_models_present: needs config.yaml AND pytorch_model.bin" {
  setup_core
  mkdir -p "$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc"
  ! diarize_models_present
  : >"$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc/config.yaml"
  ! diarize_models_present
  : >"$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc/pytorch_model.bin"
  diarize_models_present
}

@test "diarize_ensure: no token, nothing installed → info line, rc 0" {
  setup_core
  run diarize_ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"нет HF-токена"* ]]
}

@test "diarize_ensure: installed without token → ✓" {
  setup_core
  faux_community
  run diarize_ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"Community-1 ✓"* ]]
}

@test "diarize_ensure: token + locked (non-tty) → license URL, continues" {
  setup_core
  DIARIZE_HF_STATUS="locked"
  ASRCTL_HF_TOKEN="hf_fake_token_123456"
  run diarize_ensure
  [ "$status" -eq 0 ]
  [[ "$output" == *"https://huggingface.co/pyannote/speaker-diarization-community-1"* ]]
  [[ "$output" == *"без Community-1"* ]]
}

@test "hf_gated_check: override hook and empty token" {
  setup_core
  DIARIZE_HF_STATUS="ok"
  [ "$(hf_gated_check "")" = "ok" ]
  DIARIZE_HF_STATUS=""
  [ "$(hf_gated_check "")" = "fail" ]
}
