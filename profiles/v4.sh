# ── profile: v4 (default) — GigaAM v4 RNNT, PyTorch на ROCm ─────────────────
# Fields: ASRCTL_PROFILE_ID/DESC/MODEL_GB — table; ASRCTL_TORCH_* — the wheel
# stack; ASR_MODEL/ASR_BACKEND/… — the app env (goes into the canon verbatim).
# The app itself falls back to CPU if the accelerator is not usable.
ASRCTL_PROFILE_ID=v4
ASRCTL_PROFILE_DESC="GigaAM v4 RNNT (ru+en) — PyTorch/ROCm (gfx1151), авто-фолбэк CPU"
ASRCTL_MODEL_GB=1
# torch 2.10.0+rocm7.0 — единственная ветка официальных ROCm-колёс с gfx1151;
# пин requirements (>=2.6,<2.9) на ROCm-индексах не существует — семейство
# torch/torchaudio/torchvision ставится отдельно, строки фильтруются.
# Живой факт (2026-12-01, evo): официальные колёса 2.10.0+rocm7.0 с pytorch.org
# сегфолтят на первой же операции GPU на gfx1151 (is_available проходит).
# Стабильный канал AMD (рекомендация доки ROCm 10.2.0 для Ryzen AI Max) —
# рабочий путь, приёмка на evo: probes + транскрипция реальной речи.
ASRCTL_TORCH_INDEX="https://stable.repo.amd.com/rocm/whl-next/"
ASRCTL_TORCH_EXTRA_INDEX="https://pypi.org/simple"
ASRCTL_TORCH_SPEC="torch[device-gfx1151]==2.13.0+rocm10.2.0 torchvision[device-gfx1151]==0.28.0+rocm10.2.0 torchaudio==2.11.0.2+rocm10.2.0"
ASR_MODEL=v4_rnnt
ASR_BACKEND=pytorch
DIARIZATION_BACKEND=pyannote-community
AUDIO_PREPROCESSING_MODE=auto
