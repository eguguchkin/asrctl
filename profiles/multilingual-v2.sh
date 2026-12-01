# ── profile: multilingual-v2 — GigaAM Multilingual v2 RNNT (21 язык) ────────
# Самая тяжёлая из моделей проекта (~1,5 ГБ весов, 776M параметров).
ASRCTL_PROFILE_ID=multilingual-v2
ASRCTL_PROFILE_DESC="GigaAM Multilingual v2 RNNT (21 язык) — PyTorch/ROCm (gfx1151)"
ASRCTL_MODEL_GB=2
# Живой факт (2026-12-01, evo): официальные колёса 2.10.0+rocm7.0 с pytorch.org
# сегфолтят на первой же операции GPU на gfx1151 (is_available проходит).
# TheRock-колёса AMD с нативными gfx1151-кернелами — рабочий путь (ночной пин).
ASRCTL_TORCH_INDEX="https://rocm.nightlies.amd.com/v2/gfx1151/"
ASRCTL_TORCH_EXTRA_INDEX="https://pypi.org/simple"
ASRCTL_TORCH_SPEC="torch==2.10.0+rocm7.13.0a20260513 torchaudio==2.10.0+rocm7.13.0a20260513 torchvision==0.25.0+rocm7.13.0a20260513"
ASR_MODEL=multilingual_v2_rnnt
ASR_BACKEND=pytorch
DIARIZATION_BACKEND=onnx
AUDIO_PREPROCESSING_MODE=auto
