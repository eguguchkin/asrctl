# AGENTS.md — asrctl: контракт работы агента

Читать перед любой работой в репо. Язык ответов пользователю: русский.

## Что это за проект

**asrctl** — пульт управления GigaAM ASR API-сервером (апстрим
[GigaAMGUI](https://github.com/dubr1k/GigaAMGUI), запуск `api.py`) на машине
AMD Strix Halo: ROCm gfx1151, единой памяти 60–64 GiB, обычный юзер.
Сестринский по подходу проект — genctl (same layout, same conventions).

Границы: asrctl управляет ТОЛЬКО своим юнитом (`asrctl.service`) и своим
`.data/`; другие сервисы машины (llmctl/gufo и прочие) не трогает никогда —
исключительность машины решает пользователь.

## Инварианты

- **И1** bare-Ubuntu → работающий сервер в одну команду
  (`./asrctl start <profile>`); sudo — точечно и только при отсутствии
  компонента (ffmpeg).
- **И2** приёмка сценария без ручных правок: после `start` сервер отвечает на
  `/health` и проходит smoke-транскрипцию.
- **И3** деплой/запуск на машине — только из git (клон → pull).
- **И4** апстрим GigaAMGUI запинен на точный коммит
  (`ASRCTL_UPSTREAM_COMMIT`); апгрейд = явный бамп + `asrctl update`.
- **И5** состояния машины — только внутри `.data/`; в системе — только юзерский
  юнит и linger, всё снимается `asrctl uninstall`.

## Разработка

- Bash core (`core/`, POSIX style, `set -euo pipefail`) + python3-stdlib
  (`core/py/watch.py`); профили — `profiles/<id>.sh` с `ASRCTL_*`
  переменными (модель, бэкенд, torch-стек).
- Полный гейт: `tests/run_checks.sh` = shfmt -i 2 + shellcheck + bats.
  Bats-факты: `run` — сабшелл (глобальные проверяй прямым вызовом функций),
  `die` пишет в stderr (bats кладёт в `$output`), helpers — `load 'helpers'`
  ПОСЛЕ шапки-комментария.
- Тесты изолируют машину: фолс-пути `ASRCTL_DATA_DIR`, `ASRCTL_CANON`,
  `ASRCTL_UNIT_DIR`, `ASRCTL_VENV`, `ASRCTL_UPSTREAM_DIR`,
  `ASRCTL_API_KEYS_FILE`, `ASRCTL_MEMINFO`; реальный uv/systemd/ffmpeg из
  PATH в тестах не вызывается.
- Динамический скоупинг: модульные глобальные — UPPER_SNAKE, профили —
  `ASRCTL_*`; добавляя функцию библиотеки, грепай её присваивания.
- Ошибки: `die` rc 1 (юзерская, всегда с рецептом), `die2` rc 2 (внутренняя).
- Живые эксперименты на целевой машине — только по GO пользователя; результаты
  — вне публичного репо.

## Ключевые факты об апстриме (проверено 2026-12-01, GigaAMGUI @ d6ac4a2d)

- Модель грузится в FastAPI-lifespan ДО открытия порта: `/health` 200 =
  модель загружена; `asr.loader_loaded/device/active_backend` — поля статуса.
- Пин requirements `torch>=2.6,<2.9`; официальных ROCm-колёс на этом пине нет
  (ветки начинаются с 2.10.0+rocm7.0, cp312 есть) — семейство torch ставится
  мимо requirements (фильтр `reqs_filter`).
- **Живой факт (evo, 2026-12-01)**: официальные колёса 2.10.0+rocm7.0 с
  pytorch.org проходят `torch.cuda.is_available()`, но **сегфолтят на первой
  же GPU-операции** на gfx1151. Рабочий стек — **стабильный канал AMD**
  `https://stable.repo.amd.com/rocm/whl-next/` (рекомендация доки ROCm
  10.2.0 для Ryzen AI Max): `torch[device-gfx1151]==2.13.0+rocm10.2.0` +
  `torchvision[device-gfx1151]==0.28.0` + `torchaudio==2.11.0.2` — приёмка
  на evo: matmul/conv2d/SDPA, загрузка v4 на cuda, «Аэрофлот.» верно
  (до этого работал ночной TheRock-пин `rocm.nightlies.amd.com/v2/gfx1151/`
  `2.10.0+rocm7.13.0a20260513` — тоже рабочий, но ночной). Бамп версии
  torch = правка `ASRCTL_TORCH_SPEC` в профилях.
- uv-особенности: `-e git+…` не поддерживается (развёрнуто в `reqs_filter`);
  при двух индексах нужен `--index-strategy unsafe-best-match`, иначе
  PyPI «затеняет» профильный индекс (first-index стратегия).
- API-ключи: `.api_keys` — по sha256-hex на строку, 600; plaintext ключа
  хранится у нас в `.data/api_key`, хэш пишет `engine_key`.
- `.env` апстрима НЕ нужен: конфиг — переменные окружения процесса
  (systemd `EnvironmentFile` = наш канон `.env`; env процесса сильнее файлов).
- HF-токен нужен только pyannote-диаризации **и pyannote-VAD** pytorch-бэкенда:
  без токена VAD уходит в резервное разбиение по тихим точкам (проверено:
  короткая реальная речь распознаётся верно и без токена; ONNX-путь и
  ONNX-диаризация — без токена полностью).
- **Живой факт (2026-12-01): demand-докачка Community-1 требует РЕАЛЬНУЮ
  распознаваемую речь.** Апстрим пропускает стадию диаризации при пустом
  ASR-результате (`diarization_stage.py:84`, `if not utterances`) — запрос
  возвращает `200 + segments:[]` за доли секунды, ДО вызова pyannote:
  синус 440 Гц и роботизированный espeak-TTS GigaAM не распознаёт (проверено
  оба), шумная радиозапись 1969 г. (Armstrong, Wikimedia) — тоже; чистая
  студийная речь распознаётся и стадия запускается. Поэтому demand-сигнал —
  бандлед-ассет `core/assets/diarize-probe.wav` (чтение Чехова, LibriVox,
  Public Domain Mark 1.0, archive.org/details/chelovek_2103_librivox;
  проверен на evo: текст + спикер A, докачка 33 с). «Флейк xet-загрузки»
  из ранних фикс-прогонов был именно этим — сигнал не был речью; маркер-
  верификация после запроса при этом остаётся обязательной: ответ 200+JSON
  не доказывает Community-1 (тихий onnx-fallback при сбое загрузки).
- **Живой факт (2026-12-01): рантайм Community-1 — GPU-ускорение на gfx1151.**
  Апстримовский `install_community_runtime.py` ставит torch **cu128
  (NVIDIA)** — на AMD `torch.cuda.is_available()==False`, worker Community-1
  молча живёт на CPU. Фикс на машине (рантайм — `.data/runtimes/community-1`,
  вне git; после пересоздания рантайма применить заново):
  `uv pip uninstall --python <RT>/bin/python torchcodec` (жёсткий пин
  torch==2.8 блокирует резолвер; в нашем пути не нужен — waveform передаётся
  в память), затем `uv pip install --python <RT>/bin/python --reinstall
  "torch[device-gfx1151]==2.13.0+rocm10.2.0" "torchaudio==2.11.0.2+rocm10.2.0"
  --index-url https://stable.repo.amd.com/rocm/whl-next/ --extra-index-url
  https://pypi.org/simple --index-strategy unsafe-best-match`.
  Проверено на evo: `cuda: True, AMD Radeon 8060S`, pyannote.audio 4.0.7
  импортируется, lightning 2.5.6 совместим. Замер (300 с аудио, прогон
  worker'а тёплый): CPU 99–103 с → **ROCm 47–48.5 с** (холодный первый
  прогон 84 с — компиляция HIP/MIOpen, кэшируется); разметка стабильна
  {A:11,B:11,C:6}, фолбэков нет. Линейный член диаризации ~0.23 → ~0.05 с/с;
  константная часть (~26 с: спавн worker'а + init пайплайна на каждый
  запрос) не изменилась — рычаг следующий: тёплый worker (изменение
  апстрима). На FAEX рантайм пока cu128 (сервис остановлен) — применить
  тот же рецепт при включении.
- Синтетический голос espeak-ng модель не распознаёт (пустой текст при 200 OK)
  — вне акустического домена; smoke это учитывает (проверяет 200+JSON,
  не непустой текст).
