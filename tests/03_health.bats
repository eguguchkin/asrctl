#!/usr/bin/env bats
# 03 — health: the /health parser and json_field (fixture bodies).

load 'helpers'

HEALTH_FIXTURE='{"status":"healthy","asr":{"requested_backend":"pytorch","active_backend":"pytorch","fallback_reason":null,"model":"v4_rnnt","device":"cuda","loader_loaded":true,"error":null},"runtime_info":{"machine":"x86_64"}}'

@test "parse_health extracts model/backend/device/loaded" {
  setup_core
  run parse_health "$HEALTH_FIXTURE"
  [ "$status" -eq 0 ]
  [[ "$output" == *"model=v4_rnnt"* ]]
  [[ "$output" == *"backend=pytorch"* ]]
  [[ "$output" == *"device=cuda"* ]]
  [[ "$output" == *"loaded=true"* ]]
}

@test "parse_health on a broken body prints dashes, rc 0" {
  setup_core
  run parse_health "not json"
  [ "$status" -eq 0 ]
  [[ "$output" == *"model="* ]]
}

@test "json_field reads flat and nested fields, empty on missing" {
  setup_core
  [ "$(json_field "$HEALTH_FIXTURE" status)" = "healthy" ]
  [ "$(json_field "$HEALTH_FIXTURE" asr device)" = "cuda" ]
  [ -z "$(json_field "$HEALTH_FIXTURE" asr no_such)" ]
  [ -z "$(json_field "garbage" asr)" ]
}

@test "json_field renders booleans as true/false" {
  setup_core
  [ "$(json_field "$HEALTH_FIXTURE" asr loader_loaded)" = "true" ]
}
