#!/usr/bin/env bats
# 02 — state: the canon (write/read, app env lines, HF token) and its absence.

load 'helpers'

@test "canon_write writes the triplet and the app env, canon_get reads it" {
  setup_core
  profile_load v4
  canon_write v4 8091 0.0.0.0
  [ "$(canon_get ASRCTL_PROFILE)" = "v4" ]
  [ "$(canon_get ASRCTL_PORT)" = "8091" ]
  [ "$(canon_get ASRCTL_BIND)" = "0.0.0.0" ]
  grep -q "^ASR_MODEL=v4_rnnt$" "$CANON_ENV"
  grep -q "^ASR_BACKEND=pytorch$" "$CANON_ENV"
  grep -q "^API_PORT=8091$" "$CANON_ENV"
  grep -q "^GIGAAM_DATA_DIR=$DATA_DIR$" "$CANON_ENV"
}

@test "canon_write keeps empty app env keys out of the file" {
  setup_core
  profile_load v4
  # v4 does not define ONNX_* — the lines must not appear at all
  ! grep -q "^ONNX_PROVIDER=" "$CANON_ENV"
  ! grep -q "^HF_TOKEN=" "$CANON_ENV"
}

@test "canon_write includes HF_TOKEN when set" {
  setup_core
  profile_load v4
  ASRCTL_HF_TOKEN="hf_test"
  canon_write v4 8091 0.0.0.0
  grep -q "^HF_TOKEN=hf_test$" "$CANON_ENV"
}

@test "canon_get on a missing canon is empty, rc 0" {
  setup_core
  run canon_get ASRCTL_PROFILE
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "canon_exists distinguishes no-canon from canon" {
  setup_core
  ! canon_exists
  profile_load v4
  canon_write v4 8091 0.0.0.0
  canon_exists
}
