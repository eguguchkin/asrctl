#!/usr/bin/env bats
# 01 — profiles: loading, fields, listing, the broken-profile path.
# bats facts: run is a subshell (check globals by calling functions directly),
# die writes to stderr (bats puts it into $output), load helpers AFTER the
# header comment.

load 'helpers'

@test "profile_load v4 sets id/model/backend and a ROCm torch stack" {
  setup_core
  profile_load v4
  [ "$ASRCTL_PROFILE_ID" = "v4" ]
  [ "$ASR_MODEL" = "v4_rnnt" ]
  [ "$ASR_BACKEND" = "pytorch" ]
  [[ "$ASRCTL_TORCH_SPEC" == *"torch[device-gfx1151]==2.13.0+rocm10.2.0"* ]]
  [[ "$ASRCTL_TORCH_INDEX" == *"stable.repo.amd.com"* ]]
  [ -n "${ASRCTL_TORCH_EXTRA_INDEX:-}" ]
}

@test "profile_load v4-cpu selects the onnx backend with int8 on cpu" {
  setup_core
  profile_load v4-cpu
  [ "$ASR_BACKEND" = "onnx" ]
  [ "$ONNX_PROVIDER" = "cpu" ]
  [ "$ONNX_QUANTIZATION" = "int8" ]
  [[ "$ASRCTL_TORCH_SPEC" == *"+cpu"* ]]
}

@test "profile_load of an unknown profile dies with rc 1" {
  setup_core
  run profile_load no-such-profile
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown profile"* ]]
}

@test "profile_list lists all four profiles" {
  setup_core
  run profile_list
  [ "$status" -eq 0 ]
  [ "${#lines[@]}" -eq 4 ]
}

@test "cmd_profiles renders a row per profile" {
  setup_core
  run cmd_profiles
  [ "$status" -eq 0 ]
  [[ "$output" == *"v4-cpu"* ]]
  [[ "$output" == *"GB"* ]]
}
