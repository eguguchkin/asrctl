# asrctl — пульт управления GigaAM ASR-сервером на Strix Halo

**asrctl** оборачивает [GigaAMGUI](https://github.com/dubr1k/GigaAMGUI)
(«GigaAM v3 Transcriber» — локальная расшифровка русской речи) и превращает
деплой REST API-сервера (OpenAI Audio API-совместимого) на машину
**AMD Strix Halo (ROCm gfx1151, 60–64 GiB единой памяти)** в одну команду:
зависимости, python 3.12 (uv), ROCm-torch, апстрим на запиненном коммите,
модели, systemd-автостарт, приёмка и дашборд.

## Зачем он существует

GigaAMGUI — сильный проект, но его родная среда — десктоп (GUI, CUDA-карты
NVIDIA, Intel-маки). Ручной деплой headless API-сервера на ROCm — это цепочка:
системный python 3.14 не годится (пины не имеют колёс), torch из requirements
на ROCm-индексах не существует (пин `>=2.6,<2.9`, а ROCm-колёса начинаются с
2.10), venv, модели, API-ключ, автостарт, мониторинг. asrctl закрывает всё это
сразу:

- **Bare-Ubuntu → работающий сервер в одну команду.** Недостающее ставится
  идемпотентно и точечно: uv и python 3.12 в `~/.local` (без sudo), ffmpeg —
  `sudo apt-get` только если нет; дальше venv, ROCm-torch (колёса
  `2.10.0+rocm7.0` — единственная официальная ветка с поддержкой gfx1151),
  зависимости приложения (строки семейства torch фильтруются), API-ключ
  (хэш в хранилище сервера, plaintext — в `.data`), модель апстримовским же
  загрузчиком, systemd-юнит + linger, ожидание `/health` (модель грузится до
  открытия порта), smoke-транскрипция.
- **Прицел на Strix Halo.** GPU-профили едут через ROCm-torch (устройство
  «cuda» глазами приложения, fp16-энкодер); если ускоритель недоступен,
  приложение само падает на CPU — сервер не падает. Есть гарантированный
  CPU-профиль (ONNX int8) без ROCm вообще.
- **Запиненный апстрим.** GigaAMGUI ставится на точный коммит (аналог пина
  образа в genctl); бамп — явная правка + `asrctl update`.
- **Мониторинг из коробки.** `asrctl watch` — дашборд в 5 блоков (каркас
  genctl watch): Шапка (буллет состояния) · Движок (аптайм/сервис/модель/
  бэкенд/фолбэк/параллелизм/веса/рантайм диаризации) + Железо (CPU/GPU
  температура, GPU частота/загрузка/мощность, RAM с барам — sysfs
  amdgpu/k10temp) · Метрики ASR (обработка, RTF, стадии звук/распознавание,
  «в работе», обработано, последний запрос, диаризация — из DEBUG-файл-лога
  сервера `.data/config/logs/…/app.log`) · Логи (хвост того же app.log:
  единые штампы `[HH:MM:SS] LEVEL`; `service.log` остаётся для `asrctl logs`
  — в нём три формата вперемешку, rich-строки без штампов).
  `--selfcheck` — батарея панели; в pipe —
  плоский поток строк.

## Профили

| Профиль | Модель | Бэкенд | Вес | Описание |
|---|---|---|---|---|
| `v4` *(по умолчанию)* | GigaAM v4 RNNT | PyTorch / ROCm | ~1 ГБ | ru+en, самый быстрый путь на gfx1151, авто-фолбэк CPU |
| `v4-cpu` | GigaAM v4 RNNT int8 | ONNX Runtime / CPU | ~1 ГБ | гарантированный: без ROCm и HF-токена |
| `v3` | GigaAM v3 e2e RNNT | PyTorch / ROCm | ~1 ГБ | базовая модель проекта (ru) |
| `multilingual-v2` | GigaAM Multilingual v2 | PyTorch / ROCm | ~2 ГБ | 21 язык |

Одна модель активна за раз — переключение это явный `stop` + `start`.
Диаризация по умолчанию — ONNX (без HF-токена); pyannote Community-1 требует
`--hf-token` и принятия лицензии на странице модели.

## Установка и обновление

Нужны: Ubuntu, git, python3; ffmpeg и uv доустанавливаются сами.

```sh
git clone <repo> && cd asrctl
./asrctl install        # только зависимости и модели, без старта (опционально)
./asrctl start v4       # полный цикл: … → "Ready" + URL/key
```

**Принцип «всё в одной папке»**: клон — весь стек. Код — `asrctl`, `core/`,
`profiles/`; данные — только внутри `.data/` (venv, апстрим, модели
`huggingface/`, логи, ключ); активный профиль/порт — `.env` (он же
`EnvironmentFile` юнита). По системе не раскидано ничего, кроме неизбежного:
юзерский юнит `~/.config/systemd/user/asrctl.service` и linger — всё это
снимает `asrctl uninstall`.

**Обновление**: бампнуть `ASRCTL_UPSTREAM_COMMIT` в файле `asrctl` →
`git pull` → `asrctl update` (апстрим на пин + пересборка зависимостей).

## Использование

```sh
./asrctl start [profile] [--port N] [--bind A] [--no-autostart] [--yes] [--hf-token T]
./asrctl stop                      # стоп + disable: ребут сервер не поднимет
./asrctl status [--json]           # сервис? профиль? модель/бэкенд/устройство
./asrctl watch [--interval N]      # дашборд (q — выход, p — пауза)
./asrctl transcribe file.mp3       # через живой сервер (не стартует его)
./asrctl pull [profile]            # скачать модель без старта
./asrctl logs [-f] [-n N]          # хвост лога сервиса
./asrctl doctor                    # среда: uv/ffmpeg/venv/torch+GPU/юниты
./asrctl profiles                  # таблица профилей
./asrctl update                    # апстрим на пин + deps
./asrctl uninstall [--purge-models] [--purge-venv] [--yes]
```

Автостарт переживает ребут (юзер-юнит + linger; краши ловит `Restart=on-failure`).
Явный `stop` выключает юнит — после ребута сервер сам не поднимется, до
очередного `start`.

Сервер совместим с OpenAI Audio API — клиенты OpenAI SDK работают, сменив
`base_url` и ключ (ключ печатается в `Ready`-блоке и лежит в `.data/api_key`):

```sh
curl http://localhost:8091/v1/audio/transcriptions \
  -H "Authorization: Bearer $(cat .data/api_key)" \
  -F "file=@audio.wav" -F "model=whisper-1" -F "response_format=srt"
```

```python
from openai import OpenAI
client = OpenAI(base_url="http://evo:8091/v1", api_key="asr_…")
print(client.audio.transcriptions.create(model="whisper-1", file=open("audio.wav", "rb")).text)
```

Расширения сервера (диаризация, бэкенд на запрос, стрим, srt/vtt) —
[docs/API.md апстрима](https://github.com/dubr1k/GigaAMGUI/blob/main/docs/API.md).

## Заметки по железу

- **torch на ROCm**: пин апстрима (`torch>=2.6,<2.9`) на официальных
  ROCm-индексах не существует — семейство torch/torchaudio/torchvision
  ставится отдельно (`2.10.0+rocm7.0` / `2.8.0+cpu`), строки фильтруются из
  requirements. Заменить стек можно профилем: `ASRCTL_TORCH_INDEX` +
  `ASRCTL_TORCH_SPEC` (например, на nightly-колёса AMD
  `https://rocm.nightlies.amd.com/v2/gfx1151/`, если официальный путь
  закапризничает).
- **Единая память**: iGPU ест ту же RAM, что и система; модель ASR (~0,5–2 ГБ)
  рядом с другими сервисами машины незаметна, но тяжёлые живые сессии на GPU
  лучше не совмещать с память-ёмкими задачами.
- Смена бэкенда/модели на запрос — без рестарта: поле формы `asr_backend`
  (`onnx` запросит int8-модель и догрузит её сам).
