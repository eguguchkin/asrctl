#!/usr/bin/env bats
# 05 — dispatcher: the bare invocation prints usage, an unknown command fails.

@test "bare asrctl prints the usage block" {
  STACK_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  run "$STACK_DIR/asrctl"
  [ "$status" -eq 0 ]
  [[ "$output" == *"asrctl — управление GigaAM ASR API-сервером"* ]]
  [[ "$output" == *"start [profile]"* ]]
}

@test "an unknown command fails with rc 1 and the command list" {
  STACK_DIR="$(cd "$BATS_TEST_DIRNAME/.." && pwd)"
  run "$STACK_DIR/asrctl" bogus-command
  [ "$status" -eq 1 ]
  [[ "$output" == *"unknown command"* ]]
}
