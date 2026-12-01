# ── profile: multilingual-v2 — GigaAM Multilingual v2 RNNT (21 язык) ────────
# Самая тяжёлая из моделей проекта (~1,5 ГБ весов, 776M параметров).
ASRCTL_PROFILE_ID=multilingual-v2
ASRCTL_PROFILE_DESC="GigaAM Multilingual v2 RNNT (21 язык) — PyTorch/ROCm (gfx1151)"
ASRCTL_MODEL_GB=2
ASRCTL_TORCH_INDEX="https://download.pytorch.org/whl/rocm7.0"
ASRCTL_TORCH_SPEC="torch==2.10.0+rocm7.0 torchaudio==2.10.0+rocm7.0 torchvision==0.25.0+rocm7.0"
ASR_MODEL=multilingual_v2_rnnt
ASR_BACKEND=pytorch
DIARIZATION_BACKEND=onnx
AUDIO_PREPROCESSING_MODE=auto
