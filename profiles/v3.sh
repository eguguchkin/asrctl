# ── profile: v3 — GigaAM v3 e2e RNNT, PyTorch на ROCm ───────────────────────
# Классическая v3 (базовая модель проекта SaluteDevices), ~250 МБ весов.
ASRCTL_PROFILE_ID=v3
ASRCTL_PROFILE_DESC="GigaAM v3 e2e RNNT (ru) — PyTorch/ROCm (gfx1151)"
ASRCTL_MODEL_GB=1
ASRCTL_TORCH_INDEX="https://download.pytorch.org/whl/rocm7.0"
ASRCTL_TORCH_SPEC="torch==2.10.0+rocm7.0 torchaudio==2.10.0+rocm7.0 torchvision==0.25.0+rocm7.0"
ASR_MODEL=v3_e2e_rnnt
ASR_BACKEND=pytorch
DIARIZATION_BACKEND=onnx
AUDIO_PREPROCESSING_MODE=auto
