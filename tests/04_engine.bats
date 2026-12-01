#!/usr/bin/env bats
# 04 — engine: the requirements filter (torch family out, namesakes stay).

load 'helpers'

write_reqs() {
  cat >"$TEST_TMP/requirements.txt" <<'EOF'
--extra-index-url https://download.pytorch.org/whl/cu124
numpy==2.2.6
torch>=2.6.0,<2.9.0
torch-audiomentations==0.12.0
torch_pitch_shift==1.2.5
torchaudio>=2.6.0,<2.9.0
torchvision>=0.21.0,<0.24.0
torchmetrics==1.8.2
pytorch-lightning==2.5.6
-e git+https://example.com/GigaAM.git@559d88d#egg=gigaam
EOF
}

@test "reqs_filter drops the torch family and pip index flags" {
  setup_core
  mkdir -p "$DATA_DIR"
  write_reqs
  reqs_filter "$TEST_TMP/requirements.txt" "$DATA_DIR/reqs.txt"
  ! grep -qE '^(torch|torchaudio|torchvision)' "$DATA_DIR/reqs.txt"
  ! grep -q "extra-index-url" "$DATA_DIR/reqs.txt"
}

@test "reqs_filter unwraps editable git deps for uv" {
  setup_core
  mkdir -p "$DATA_DIR"
  write_reqs
  reqs_filter "$TEST_TMP/requirements.txt" "$DATA_DIR/reqs.txt"
  grep -q '^git+https://example.com/GigaAM.git@559d88d#egg=gigaam$' "$DATA_DIR/reqs.txt"
  ! grep -q '^-e ' "$DATA_DIR/reqs.txt"
}

@test "reqs_filter keeps torch namesakes the app needs" {
  setup_core
  mkdir -p "$DATA_DIR"
  write_reqs
  reqs_filter "$TEST_TMP/requirements.txt" "$DATA_DIR/reqs.txt"
  grep -q "^torch-audiomentations==0.12.0$" "$DATA_DIR/reqs.txt"
  grep -q "^torch_pitch_shift==1.2.5$" "$DATA_DIR/reqs.txt"
  grep -q "^torchmetrics==1.8.2$" "$DATA_DIR/reqs.txt"
  grep -q "^pytorch-lightning==2.5.6$" "$DATA_DIR/reqs.txt"
  grep -q "^numpy==2.2.6$" "$DATA_DIR/reqs.txt"
}

@test "engine_torch expected-version parser handles extras in the spec" {
  setup_core
  # the pure part of the parser: spec with extras → plain version
  expected=$(printf '%s' "torch[device-gfx1151]==2.13.0+rocm10.2.0 torchaudio==2.11.0.2+rocm10.2.0" |
    grep -oE '^torch(\[[^]]*\])?==[^ ]+' | sed -E 's/^torch(\[[^]]*\])?==//')
  [ "$expected" = "2.13.0+rocm10.2.0" ]
  expected=$(printf '%s' "torch==2.8.0+cpu torchaudio==2.8.0+cpu" |
    grep -oE '^torch(\[[^]]*\])?==[^ ]+' | sed -E 's/^torch(\[[^]]*\])?==//')
  [ "$expected" = "2.8.0+cpu" ]
}

@test "models_present follows the pull marker" {
  setup_core
  profile_load v4
  ! models_present
  mkdir -p "$DATA_DIR"
  : >"$DATA_DIR/.models-v4"
  models_present
}
