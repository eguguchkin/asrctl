#!/usr/bin/env bats
# 07 — watch: the dashboard battery (the panel's own --selfcheck covers the
# tracker, the FileStream, the sysfs seams via ASRCTL_* faux trees and the
# frame; here only the launch contract is checked — real systemd/HTTP/du are
# never touched, like everything in this suite).

load 'helpers'

@test "watch.py --selfcheck: rc 0, SELFCHECK: OK" {
  run python3 "$(cd "$BATS_TEST_DIRNAME/.." && pwd)/core/py/watch.py" --selfcheck
  [ "$status" -eq 0 ]
  [[ "$output" == *"SELFCHECK: OK"* ]]
}

@test "watch: unknown argument dies with usage" {
  setup_core
  canon_write v4 8091 0.0.0.0
  run cmd_watch --bogus
  [ "$status" -eq 1 ]
  [[ "$output" == *"usage: asrctl watch"* ]]
}

@test "watch: non-integer interval dies with usage" {
  setup_core
  canon_write v4 8091 0.0.0.0
  run cmd_watch --interval xx
  [ "$status" -eq 1 ]
  [[ "$output" == *"must be an integer number of seconds"* ]]
}

@test "watch: no canon → refusal with recipe" {
  setup_core
  run cmd_watch
  [ "$status" -eq 1 ]
  [[ "$output" == *"asrctl start"* ]]
}
