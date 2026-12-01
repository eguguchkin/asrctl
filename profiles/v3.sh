# ── profile: v3 — GigaAM v3 e2e RNNT, PyTorch на ROCm ───────────────────────
# Классическая v3 (базовая модель проекта SaluteDevices), ~250 МБ весов.
ASRCTL_PROFILE_ID=v3
ASRCTL_PROFILE_DESC="GigaAM v3 e2e RNNT (ru) — PyTorch/ROCm (gfx1151)"
ASRCTL_MODEL_GB=1
# Живой факт (2026-12-01, evo): официальные колёса 2.10.0+rocm7.0 с pytorch.org
# сегфолтят на первой же операции GPU на gfx1151 (is_available проходит).
# TheRock-колёса AMD с нативными gfx1151-кернелами — рабочий путь (ночной пин).
ASRCTL_TORCH_INDEX="https://rocm.nightlies.amd.com/v2/gfx1151/"
ASRCTL_TORCH_EXTRA_INDEX="https://pypi.org/simple"
ASRCTL_TORCH_SPEC="torch==2.10.0+rocm7.13.0a20260513 torchaudio==2.10.0+rocm7.13.0a20260513 torchvision==0.25.0+rocm7.13.0a20260513"
ASR_MODEL=v3_e2e_rnnt
ASR_BACKEND=pytorch
DIARIZATION_BACKEND=onnx
AUDIO_PREPROCESSING_MODE=auto
