# ── profile: v4-cpu — GigaAM v4 RNNT int8, ONNX Runtime на CPU ──────────────
# Гарантированный профиль: без ROCm-torch, без HF-токена, лёгкий (~250 МБ).
ASRCTL_PROFILE_ID=v4-cpu
ASRCTL_PROFILE_DESC="GigaAM v4 RNNT int8 — ONNX Runtime, CPU (гарантированный)"
ASRCTL_MODEL_GB=1
# +cpu колёса: без NVIDIA CUDA-библиотек (~800 МБ экономии) и в пине
# requirements (2.8.0+cpu удовлетворяет >=2.6,<2.9).
ASRCTL_TORCH_INDEX="https://download.pytorch.org/whl/cpu"
ASRCTL_TORCH_SPEC="torch==2.8.0+cpu torchaudio==2.8.0+cpu torchvision==0.23.0+cpu"
ASR_MODEL=v4_rnnt
ASR_BACKEND=onnx
ONNX_PROVIDER=cpu
ONNX_QUANTIZATION=int8
DIARIZATION_BACKEND=pyannote-community
AUDIO_PREPROCESSING_MODE=auto
