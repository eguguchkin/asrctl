#!/usr/bin/env bats
# 06 — diarize: markers, token handling, the locked C/E branch
# (network is faked via DIARIZE_HF_STATUS — real HF is never touched;
# the demand-install request itself is live-verified on the machine, not
# in bats — like all networked paths in this suite).

load 'helpers'

faux_community_models() {
  mkdir -p "$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc"
  : >"$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc/config.yaml"
  : >"$DATA_DIR/huggingface/hub/models--pyannote--speaker-diarization-community-1/snapshots/abc/pytorch_model.bin"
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

@test "diarize_ensure: models cached without token → ✓" {
  setup_core
  faux_community_models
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

@test "demand probe asset: bundled real-speech wav present" {
  # demand-install sends this file; without it the gate cannot install
  setup_core # sets STACK_DIR to the real repo root
  [ -f "$STACK_DIR/core/assets/diarize-probe.wav" ]
}
