## Why

Реальный случай 2026-12-10 (встроенный агент в `codelab_desktop`, журнал сессии `TMP-first_app-…/01M9FBKSZ42AQ6G2BYDHHX8TSC`, записи 42–46). На просьбу «запусти проект» модель вызвала `exec` с командой `flutter run -d chrome 2>&1` и `timeout: 180`. Обнаружились два дефекта.

1. **Долгоживущей команде нет места.** `flutter run` не завершается сам: он ждёт команд `r`, `R`, `q`. `exec` держал ход 180 с, затем вернул `[Command timed out after 180.1 s and was terminated]` с outcome `failed` и убил дерево процессов. Всё это время ход стоял, а приложение в браузере осталось без debug service. Так же ломаются dev-серверы (`npm run dev`), watcher'ы (`build_runner watch`), `tail -f`. Фоновые команды описаны и приняты в архитектуре ядра (`agent-core/17-9-background-commands.md`, цель T-10), но не реализованы: параметра `run_in_background`, инструментов `job_output` и `job_kill` нет, раздел конфигурации `jobs` и capability `background_jobs` распознаются без применения.
2. **Ложный отчёт об успехе.** После таймаута модель ответила: «Приложение успешно запустилось в Chrome… это нормально, само приложение уже работает». Текст результата формально верен: команда «terminated». Но он стоит после хвоста вывода, где есть `Debug service listening…`, и модель прочитала его как успех. Результат таймаута должен прямо сказать: команда не завершилась, её процессы остановлены, считать её успешной или работающей нельзя. И подсказать фоновый режим, если он доступен.

## What Changes

Change реализует T-10 по `agent-core/17-9-background-commands.md` (Status: Accepted) в сокращённом объёме. Три итерации, каждая — отдельный PR.

**Итерация 1 — фоновые команды во встроенном режиме и честный таймаут.** Закрывает наблюдаемый случай.
- **Честный результат таймаута `exec`** во всех режимах, в том числе без фоновых команд: `[Command timed out after <t> s and was terminated. It did not finish: do not report it as successful or as still running.]`. Если у сессии есть фоновый режим, добавляется подсказка про `run_in_background`. Правка `prompts/tools/exec.md` и описания `exec` (`prompts:check`).
- **Порт ядра `BackgroundShell`** — опциональная возможность `ExecutionEnv`, проверяется через `is`. Метод `spawn` возвращается сразу после запуска процесса. `LocalExecutionEnv` (`codelab_agent_io`) её реализует. Обёртки `BoundedEnv` и `ListingOverlayEnv` реализуют её, только если её реализует внутренний env (ENV-4); `BoundedEnv` проверяет `cwd` фонового запуска так же, как у `exec` (ENV-2). `MemoryExecutionEnv` её не реализует.
- **`JobManager` сессии** (ядро, `lib/src/jobs/`) — единственный владелец фоновых процессов сессии. Ведёт явную машину состояний задачи `running → exited | killed | timedOut`, лимит одновременных задач, срок жизни, кольцевой буфер вывода, курсор чтения модели и очередь уведомлений.
- **`exec` с `run_in_background: true`** запускает команду и сразу возвращает `job_…`. Ход продолжается. Разрешение то же, что у обычного `exec`: уровень `exec`, тот же шаблон «разрешить всегда», те же критические шаблоны, запрет в `plan`. Заголовок вызова — `Run in background: <команда>`.
- **Инструменты `job_output`** (список задач; вывод по `offset`, `tail`; ожидание до `wait_seconds`) **и `job_kill`** — уровень `read`. Они действуют только на задачи своей сессии.
- **Уведомление о завершении.** Если процесс вышел сам или сработал срок жизни, модель получает сообщение `origin: "job_notice"` с хвостом вывода. Внутри хода оно приходит через `steer`, вне хода — перед словами пользователя следующего `session/prompt`. Агент сам ход не начинает (SUB-13). Остановка через `job_kill` и закрытие сессии уведомления не дают: при закрытии доставлять некому, доставка при следующем открытии — итерация 2 (D8).
- **Жизненный цикл.** Задача не переживает сессию. `AgentSession.close`, удаление открытой сессии, `AgentRuntime.dispose`, `dispose` встроенного агента и выход из app останавливают дерево процессов каждой задачи, параллельно и не дольше 5 с на задачу (ENV-5). `session/cancel` хода фоновые задачи не трогает. Отсоединение клиента `serve --ws` отменяет ход, но не закрывает сессию, поэтому задачи продолжают работать (раздел «Режимы агента»). У субагентов фонового режима нет (JOB-10).
- **Вывод не маскируется — как у обычного `exec`.** Модель получает вывод задачи как есть: в кольцо, в ответ `job_output` и в уведомление идёт исходный текст. Позиции `offset` — байты UTF-8 исходного потока. Так требует решение R8-1: до 1.0 вывод инструментов не редактируется (`agent-parity-goals.md`, P-10). Маскирование вывода — отдельный change вместе с редактором §12.4 (P-10).
- **Конфигурация.** Ключи `jobs.enabled`, `jobs.max_running`, `jobs.max_duration`, `jobs.buffer_bytes` применяются. Проектный слой только ужесточает. Capability `backgroundJobs` профилей: `embedded-*` — `local`; `agent-serve` — `local`, включается только с `--local-exec`.
- **Наблюдаемость.** События `job.start`, `job.end`, `job.kill_timeout` с корреляцией `session_id`, `job_id`, `tool_call_id`. Текст команды, `cwd` и вывод в логи не пишутся. Это правило логирования (`AGENTS.md` §16: секреты не попадают в логи), а не маскирование того, что видит модель.

**Итерация 2 — журнал и восстановление.**
- Запись журнала `job` (`running` и итоговая, `durable`). Запись `running` пишется раньше результата `exec` (JOB-2). Команда и `cwd` в ней хранятся как есть, так же как журнал уже хранит аргументы обычного `exec` (design.md, D13).
- Восстановление после сбоя: процесс-сирота завершается, только если совпали `host`, `pid` и время старта процесса. Иначе процесс не трогается, а модель узнаёт `pid`. На Windows проверки нет: сирота не трогается, модель узнаёт `pid` (решение Q6). Задачи не перезапускаются (JOB-7).
- Уведомление доставляется ровно один раз и после сбоя (JOB-4).

**Итерация 3 — внешний режим (`serve` без `--local-exec`).**
- Фоновые команды исполняет терминал клиента существующими методами ACP: `terminal/create` без `terminal/wait_for_exit`, опрос `terminal/output` (вывод и `exitStatus`), остановка `terminal/kill` → `terminal/output` → `terminal/release` ровно один раз (JOB-8). Ключ `jobs.poll_interval`. Capability `agent-serve` получает транспорт `acp-terminal`.
- Фоновый режим появляется, только если клиент объявил `clientCapabilities.terminal: true` в `initialize`. Иначе ACP запрещает агенту вызывать `terminal/*` (`10-Terminal.md`, «Checking Support»), и у сессии нет ни параметра `run_in_background`, ни инструментов `job_*`.
- Терминалы задач принадлежат соединению клиента. Клиент завершает их при отключении (acp-terminal-client, «Завершение активных процессов при disconnect/dispose»). Поэтому при отсоединении такие задачи переходят в `lost`.

### Режимы агента

| Режим | Где исполняется фоновый процесс | Итерация | Что при отключении клиента |
|---|---|---|---|
| Встроенный агент: `embedded-cli` (CLI), `embedded-app-desktop` (app) | процесс клиента, `LocalExecutionEnv` | 1 | закрытие клиентского конца → `dispose` агента → закрытие сессий → задачи остановлены. Reconnect создаёт нового агента, задачи не возвращаются |
| `codelab-agent serve --stdio --local-exec` | процесс агента, `LocalExecutionEnv` | 1 (флаг `--local-exec` вводит `add-agent-remote-exec`) | конец stdin → завершение процесса → закрытие сессий → задачи остановлены |
| `codelab-agent serve --ws --local-exec` | процесс агента, `LocalExecutionEnv` | 1 (флаг — `add-agent-remote-exec`) | ход отменяется (`detachGrace` = 0), **сессия остаётся открытой в сервере, задачи продолжают работать**. `session/load` нового соединения возвращает ту же сессию с её задачами. Задачи останавливаются при остановке процесса агента, удалении сессии или по сроку жизни (design.md, D5, Q8) |
| `serve --stdio` без `--local-exec`, клиент объявил `terminal` | терминал клиента | 3 | stdio: процесс агента завершается, клиент завершает терминалы |
| `serve --ws` без `--local-exec`, клиент объявил `terminal` | терминал клиента | 3 | клиент завершает терминалы, задачи переходят в `lost`, уведомление — в следующем ходе после `session/load` |
| `serve` без `--local-exec`, клиент **не** объявил `terminal` | — | — | фонового режима нет: фоновый режим сессии выключен с причиной в логе `acp.session.background_off` (`client_terminal_not_declared`); параметра `run_in_background` и инструментов `job_*` нет; текст таймаута без подсказки |

До итерации 3 у `serve` без `--local-exec` фонового режима нет при любом клиенте (лог `job.session_off`, `env_unsupported`). Честный текст таймаута `exec` (итерация 1) действует во всех режимах.

**ACP не меняется.** Новых методов, полей и состояний нет. Таймаут передаётся существующими средствами: `tool_call_update` со `status: "failed"` и текстом. Структурного признака таймаута в `_meta` нет (design.md, D11). Расширение `_codelab/jobs/*` в этот change не входит.

**BREAKING**: нет. Меняется текст результата таймаута `exec` — это текст для модели, а не контракт. Golden-тесты обновляются.

## Не входит

- **Доска задач:** расширение `_codelab/jobs/*`, `_meta.codelab.job`, панель Agents в app, вид `tasks` в CLI (§17.9.11). По решению пользователя (Q3) доска входит в change `add-subagent-board` (этап 5): одна доска на оба вида фоновой работы.
- **Команда агента `/tasks`.** Она общая для субагентов и задач (§17.3.8). По решению пользователя (Q4) она делается вместе с доской, после архивации `add-interrupted-turn-resume`, который меняет список встроенных команд.
- **Headless drain** (`--drain-timeout`, H-05, §17.3.9). `codelab -p` при выходе закрывает сессию, и задачи останавливаются по общему правилу.
- **`notice` `job_settled` в stream-json.**
- **Мягкая уступка долгого `exec` в фон** (C-03, §17.9.7, `steering.yield_long_tools`).
- **Журнал вывода в каталоге выноса** (§17.4 не реализован). Ключ `jobs.log_max_bytes` остаётся с `applied: false`. Вывод хранится только в кольце, потерянная середина помечается.
- **Маскирование секретов в выводе задач** и полный редактор §12.4 (P-10). По решению пользователя (Q2) вывод задач ведёт себя как вывод обычного `exec` и не маскируется (R8-1). Маскирование — отдельный change вместе с редактором §12.4.
- Общий лимит задач на процесс агента (Q5): лимит только на сессию, `jobs.max_running`.
- Ввод в фоновый процесс: `stdin` закрыт, как у `exec` (T-11 — Won't).
- Фоновые команды у субагентов. Перенос задач между процессами агента. Fork сессии с задачами.
- T-32 (переменные сессии в окружении), T-33 (защита диска), T-34 (подсказка id).
- Изменения в `codelab_acp_protocol`, `codelab_acp_transports`, `codelab_client_*`, `apps/codelab_cli`, `apps/codelab_desktop`.
- Песочница записи ОС для фоновых процессов. Её добавит `add-exec-os-write-sandbox` или этот change, смотря что вольётся первым (design.md, «Пересечения», D14).

## Capabilities

### New Capabilities

Нет. Фоновые команды — часть существующих capabilities агента.

### Modified Capabilities

- `agent-tools`: честный текст таймаута `exec`; параметр `run_in_background`; инструменты `job_output`, `job_kill`.
- `agent-execution-env`: порт `BackgroundShell`; фоновый запуск в `LocalExecutionEnv`; проброс через `BoundedEnv` и `ListingOverlayEnv`.
- `agent-runtime`: capability `backgroundJobs`; `JobManager` сессии, его жизненный цикл и доставка уведомлений.
- `agent-permissions`: разрешения фоновых команд и инструментов задач.
- `agent-configuration`: раздел `jobs`.
- `agent-sessions`: записи `job`, восстановление после сбоя, уведомление ровно один раз (итерация 2).
- `agent-acp-server`: проекция фоновой команды; фоновые команды через терминал клиента (итерация 3).
- `agent-prompts`: секция `tools/exec_background`, описания `job_output`, `job_kill`, правка `tools/exec`.
- `embedded-agent`: `dispose` встроенного агента останавливает процессы фоновых задач.

## Impact

- `codelab_agent_core` `[agent]`:
  - `lib/src/env/execution_env.dart` (или новый `background_shell.dart`) — порт;
  - `bounded_env.dart`, `listing_overlay_env.dart` — проброс;
  - новый `lib/src/jobs/` — `JobManager`, модель задачи, кольцо, приём вывода;
  - `tools/builtin/exec.dart` — фоновый режим и текст таймаута;
  - новые `tools/builtin/job_output.dart`, `job_kill.dart`;
  - `tools/agent_tool.dart` — поле `ToolServices.jobs`;
  - `host/host_profile.dart`, `host/build_agent_core.dart` — capability `backgroundJobs`;
  - `runtime/agent_runtime.dart` — владелец `JobManager`, закрытие, доставка уведомлений;
  - `config/schema.dart`, `resolve.dart`, `settings_registry.dart` — раздел `jobs`;
  - `session/` — запись `job` (итерация 2);
  - `prompts/` — тексты.

  Зависимости не меняются (PKG-2), `dart:io` не появляется (PKG-1), пакет остаётся web-безопасным.
- `codelab_agent_io` `[agent]`: `LocalExecutionEnv` реализует `BackgroundShell`; проверка процесса для восстановления (`pid`, время старта; итерация 2).
- `codelab_agent_acp` `[agent]`: проекция заголовка и уведомлений; фоновый запуск через терминал клиента, только при `clientCapabilities.terminal: true` (итерация 3).
- `codelab_embedded`, `apps/codelab_agent` `[agent]`: проверка, что `dispose` и выход останавливают задачи. Новой проводки нет: `LocalExecutionEnv` уже передаётся как `localEnv`.
- `codelab_acp_testing` `[protocol]`: golden-фикстуры `acp/tool-exec-background-local` (итерация 1) и `acp/tool-exec-background-terminal` (итерация 3).
- Клиенты, `codelab_ui`, `codelab_acp_protocol`, `codelab_acp_transports` не меняются: клиент видит обычные `tool_call`.
- Сторож, `pubspec.yaml`, граф пакетов в `README.md` не меняются.
- Документы до кода: `agent-core/17-9-background-commands.md` (статус и отклонения этого change), `04-execution-env.md`, `06-tools.md` (§6.4, текст таймаута), `10-core-assembly-and-profiles.md`, `15-configuration.md`; `docs/architecture/proposals/delivery-roadmap.md` — перенос T-10 вперёд и доска задач в `add-subagent-board` (решения Q1, Q3).
