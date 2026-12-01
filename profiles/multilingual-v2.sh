# ── profile: multilingual-v2 — GigaAM Multilingual v2 RNNT (21 язык) ────────
# Самая тяжёлая из моделей проекта (~1,5 ГБ весов, 776M параметров).
ASRCTL_PROFILE_ID=multilingual-v2
ASRCTL_PROFILE_DESC="GigaAM Multilingual v2 RNNT (21 язык) — PyTorch/ROCm (gfx1151)"
ASRCTL_MODEL_GB=2
# Живой факт (2026-12-01, evo): официальные колёса 2.10.0+rocm7.0 с pytorch.org
# сегфолтят на первой же операции GPU на gfx1151 (is_available проходит).
# Стабильный канал AMD (рекомендация доки ROCm 10.2.0 для Ryzen AI Max) —
# рабочий путь, приёмка на evo: probes + транскрипция реальной речи.
ASRCTL_TORCH_INDEX="https://stable.repo.amd.com/rocm/whl-next/"
ASRCTL_TORCH_EXTRA_INDEX="https://pypi.org/simple"
ASRCTL_TORCH_SPEC="torch[device-gfx1151]==2.13.0+rocm10.2.0 torchvision[device-gfx1151]==0.28.0+rocm10.2.0 torchaudio==2.11.0.2+rocm10.2.0"
ASR_MODEL=multilingual_v2_rnnt
ASR_BACKEND=pytorch
DIARIZATION_BACKEND=pyannote-community
AUDIO_PREPROCESSING_MODE=auto
