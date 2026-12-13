Задачи ниже — модели B и A (design.md, D1–D19). Все решения приняты: Q1–Q7 — решение пользователя 2026-12-12, модель B и Q8–Q14 — решение пользователя 2026-12-13; открытых вопросов нет.

Порядок (решение пользователя 2026-12-13, Q12): 0 → 1 (итерация 1, модель B, отдельный PR) → 2 (итерация 2, модель A, отдельный PR; может быть отложена) → 3. Итерации независимы. Внутри групп — пары «красный тест → реализация» со ссылкой на сценарий спецификации. TDD — `codelab_agent_core/AGENTS.md` §2: красный тест каждой пары коммитится отдельно до кода, и только по явной просьбе пользователя. Все команды — через `fvm`. Интеграционные тесты — только на Dart VM (`AGENTS.md` §21).

Метки:
- `[agent]` — `codelab_agent_core`, `codelab_agent_acp`, `codelab_embedded`;
- `[protocol]` — фикстуры `codelab_acp_testing`;
- `[client]` — `codelab_client_acp`, `codelab_client_core`, `codelab_client_io`, `apps/codelab_cli`;
- `[desktop]` — `apps/codelab_desktop`, `packages/flutter/codelab_ui`.

Задач `[site]` нет.

## 0. Решения, предусловия, документы до кода

- [x] 0.1 Ответы пользователя на Q1–Q7 записаны в design.md, раздел «Решения по открытым вопросам» (2026-12-12); пересмотр 2026-12-13 (модель B) записан там же с пометками.
- [x] 0.1a Решения пользователя 2026-12-13 по Q8–Q14 (снятие прежней итерации 2 Г, карточка `exec`, без SGR, без CLI, без `pid`, порядок B → A, один метод остановки с доской, без маскирования) записаны в design.md, раздел «Решения по открытым вопросам».
- [x] 0.2 Предусловие П1: итерация 3 `add-background-jobs` влита в `develop`, change `add-background-jobs` архивирован. Ветка — `feature/<change-id>` от актуального `develop`.
- [x] 0.3 `[agent]` Документы ядра (`codelab_agent_core/AGENTS.md`, «сначала документ»):
  - [x] резерв пространств `_codelab/terminal/*` (клиент → агент) и `_codelab/background/*`, ключей `terminalEvents`, `background` и поля `_meta.codelab.background` в §13.12 `agent-core/13-acp-adapter.md` (записан архитектором 2026-12-13);
  - [x] `agent-core/13-acp-adapter.md` §13.12 — полное описание обоих расширений (ключи, `_meta`, уведомления, `offset`, догон, `_codelab/background/kill` и коды ошибок); согласование с доской (D19, Q14): строка резерва отмечает, что `add-subagent-board` при создании убирает `_codelab/jobs/kill` и останавливает задачи через `_codelab/background/kill` (сам change доски этот change не правит);
  - [x] `agent-core/17-9-background-commands.md` — §17.9.2.1 (`outputSource`), §17.9.2.2 (`SessionBackgroundJobs`, `JobKillReason.user`), §17.9.8 (модели A и B, поток вместо опроса, опрос как запасной путь), §17.9.11 (проекция `_meta.codelab.background`, поток), раздел «Реализация в change», шапка статуса.
- [x] 0.4 `[agent]` `[client]` Документы границы:
  - [x] `docs/architecture/acp-boundary.md` — где разбираются `terminalEvents` и `background` на обеих сторонах;
  - [x] `docs/architecture/streaming.md` §8, §10, §12–§14 — смещения обоих потоков (дубли, перекрытие, пропуск, поздние события), догон после `session/load`, курсор по кольцу вместо очереди, клиентский буфер 1 МиБ;
  - [x] `docs/architecture/observability.md` — `acp.terminal.event_dropped`, `acp.terminal.stream_gap`, `acp.background.kill`; правило «без текста вывода».

## 1. Итерация 1 — модель B: вывод процесса агента в UI (`background`)

Задачи прежней итерации 2 варианта Г (встроенный агент на терминал клиента, ворота П2/П3/Q6) сняты — решение пользователя 2026-12-13 (Q8, D16).

### Ядро агента

- [ ] 1.1 `[agent]` Красные тесты `codelab_agent_core` (`test/jobs/job_manager_test.dart`, `test/jobs/job_notice_test.dart`, `test/runtime/…`) — сценарии `agent-runtime` «Без фонового режима», «Срез и сигнал вывода», «Срез вытесненной позиции», «Остановка пользователем».
- [ ] 1.2 `[agent]` Реализация 1.1: `JobKillReason.user` и текст уведомления (`job_notice_text.dart`); `JobManager.slice`, `outputChanged`; `SessionBackgroundJobs` и `AgentSession.backgroundJobs`; экспорт из бареля. Doc-комментарии по-русски (почему / для чего / как).
- [ ] 1.3 `[agent]` Красные тесты `codelab_agent_core` (`test/session/job_journal_test.dart`) — сценарий `agent-sessions` «Остановка пользователем в журнале»; проверка, что запись с `killedBy: "user"` открывается разборщиком без потери (`unknown`-устойчивость, design.md «Migration Plan»).
- [ ] 1.4 `[agent]` Реализация 1.3: `killedBy: "user"` в `JobKillReasonWire`, `ownerPid` итоговой записи при остановке пользователем.

### ACP-сервер агента

- [ ] 1.5 `[agent]` Красные тесты `codelab_agent_acp` (`server_harness`, `ClientChannel`, `FakeClock`) — сценарии `agent-acp-server` «Согласование background», «Вывод локальной задачи клиенту», «Объединение и предел», «Медленное соединение и вытеснение кольца», «Без согласования», «Остановка пользователем», «Остановка задачи терминала клиента», «Повторная остановка и гонка с job_kill», «Чужая сессия и неизвестная задача».
- [ ] 1.6 `[agent]` Реализация 1.5: согласование ключа `background` в `initialize`; `_meta.codelab.background` в финальном `tool_call_update` по `JobStarted`; отправитель потока на сессию (курсор по `slice`, объединение по `Clock`, `exit` по `JobSettled`, сброс при `detach`); обработчик `_codelab/background/kill` с кодами ошибок и логом `acp.background.kill`.
- [ ] 1.7 `[agent]` Красные тесты `codelab_agent_acp` — сценарии `agent-acp-server` «Догон после session/load» и `agent-sessions` «Метка задачи при реплее».
- [ ] 1.8 `[agent]` Реализация 1.7: `_meta.codelab.background` со `state` в `tool_call` реплея из записей `job`; догон после ответа на `session/load`.
- [ ] 1.9 `[agent]` Красные тесты `codelab_embedded` (Dart VM, настоящий `LocalExecutionEnv`) — сценарии `embedded-agent` «Вывод фоновой задачи встроенного агента», «Остановка из клиента встроенного агента», «Закрытие клиентского конца». Код `codelab_embedded` не меняется, если тесты зелёные после 1.6 и 1.8.

### Клиент

- [ ] 1.10 `[client]` Красные тесты `codelab_client_acp` — сценарии `acp-protocol-client` «Объявление по флагу хоста», «Уведомления без согласования», «Остановка задачи».
- [ ] 1.11 `[client]` Реализация 1.10: ключ `background` в `codelab_extensions.dart` по флагу хоста; маршрутизация `_codelab/background/output|exit` сырыми `params` с поколением соединения; `_meta.codelab.background` в записи вызова; use case остановки.
- [ ] 1.12 `[client]` Красные тесты `codelab_client_core` — сценарии `acp-client-kit` «Вывод локальной задачи», «Дубль, перекрытие и пропуск», «Догон после переподключения», «Поздний и чужой вывод», «Терминал клиента», «Агент без background», «Управляющие символы и секреты без маскирования».
- [ ] 1.13 `[client]` Реализация 1.12: представление вывода фоновой задачи в `codelab_client_core` (выбор источника, буфер 1 МиБ, элемент «вывод пропущен», очистка управляющих символов без маскирования (Q13), действие остановки). Источник «свой терминал клиента» читает поток байт порта итерации 2 (модель A); до неё источник для `kind: terminal` и блока `terminal` не делается, остальное делается. CLI ключ `background` не объявляет (решение пользователя 2026-12-13, Q10).

### Фикстуры и драйвер

- [ ] 1.14 `[protocol]` Красная фикстура `acp/tool-exec-background-local-stream` (D8); список в `codelab_acp_testing/test/fixtures_load_test.dart` дополняется. `acp/tool-exec-background-local` не меняется.
- [ ] 1.15 `[agent]` `[client]` Реализация 1.14 для `conformance:agent` (`_FixtureBackgroundEnv` с заданными чанками, `FakeClock`, `SequentialIdGenerator`) и `conformance:client` (`_stateChecks` представления вывода).
- [ ] 1.16 `[client]` Красный тест `apps/codelab_cli/test/scenario/agent_connector_skip_test.dart` — сценарий `cli-scenario-driver` «Фоновая фикстура с потоком background»; затем правило пропуска в `lib/src/scenario/agent_connector.dart`.

### Desktop

- [ ] 1.17 `[desktop]` Карточка вызова `exec` с живым выводом фоновой задачи (D17, решение пользователя 2026-12-13, Q9): сначала красные виджет-тесты — карточка, связанная по `_meta.codelab.background.jobId`, показывает приходящий вывод простым текстом, элемент «вывод пропущен» и состояние выхода; кнопка «Остановить» видна только при доступном действии и вызывает остановку из клиентского ядра, после `exit` скрыта; карточка без метки и без блока `terminal` живого вывода не показывает. Затем реализация в карточке; цвета SGR не показываются — простой текст (решение пользователя 2026-12-13, Q9a); флаг хоста, включающий объявление `background`, ставится в composition root app вместе с UI. Тексты UI — через ARB (`l10n:check`).
- [ ] 1.18 Прогон `protocol-conformance`, `conformance:agent`, `conformance:client`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent` — зелёный.

## 2. Итерация 2 — модель A: расширение потока терминала (может быть отложена, Q12)

### Клиент

- [ ] 2.1 `[client]` Красные тесты `codelab_client_acp`: `CodelabExtensions.parse` и `codelabClientExtensionsMeta` — сценарии `acp-protocol-client` «Объявление клиента с терминалом», «Клиент без терминала», «Ответ агента не той версии».
- [ ] 2.2 `[client]` Реализация 2.1: ключ `terminalEvents` в `codelab_extensions.dart`, только при `terminal`.
- [ ] 2.3 `[client]` Красные тесты `codelab_client_acp` на фейковом терминале — сценарии `acp-terminal-client` «Терминал с потоком», «Многобайтный символ на границе чанков», «Терминал без запроса потока», «Поток не согласован», «Release до выхода»; объединение 50 мс и 64 КиБ — с часами теста.
- [ ] 2.4 `[client]` Реализация 2.3: порт `TerminalProcessHandle` (`domain/terminal_access.dart`) — поток байт вывода; отправка уведомлений, перенос UTF-8, порядок «ответ → `output` → `exit`» в `AcpClientApplication`. Doc-комментарии по-русски.
- [ ] 2.5 `[client]` Красный интеграционный тест `codelab_client_io` (настоящий процесс): поток байт без потерь и `exit` после дочитывания.
- [ ] 2.6 `[client]` Реализация 2.5: `IoTerminalProcessRunner`.

### Агент

- [ ] 2.7 `[agent]` Красные тесты `codelab_agent_core` (`test/jobs/job_manager_stream_terminal_test.dart`): терминальный процесс с `outputSource: stream` идёт путём локальной задачи — без таймера и внеочередного опроса; выход до `job_kill` даёт `exited`; остановка — `kill`, ожидание `exited` в `killTimeout`, один `release`, финального `snapshot()` нет; `lost` при разрыве (D6).
- [ ] 2.8 `[agent]` Реализация 2.7: `BackgroundOutputSource` в `env/background_shell.dart` (у `LocalExecutionEnv` и тестовых фейков — `stream`), выбор пути в `JobManager`, экспорт константы текста заметки о потере.
- [ ] 2.9 `[agent]` Красные тесты `codelab_agent_acp` (`server_harness`, `ClientChannel`) — сценарии `agent-acp-server` «Согласование», «Фоновая задача с потоком», «Дубль и перекрытие», «Пропуск смещения», «Поздние и чужие уведомления», «Уведомление раньше продолжения ответа», «Остановка с потоком», «Разрыв соединения», «pid клиента не используется», «Клиент без расширения».
- [ ] 2.10 `[agent]` Реализация 2.9: согласование ключа в `initialize`; `_meta.codelab.terminalEvents.stream` в `terminal/create` фона; реестр потоков в `ClientRequests` (очистка при `disconnected`); `_codelab/terminal/*` в `_onNotification`; `_AcpTerminalProcess` с `outputSource`, проверкой `offset` и логами `acp.terminal.*`.
- [ ] 2.10a `[agent]` Красный (характеризационный) тест `codelab_agent_acp` рядом с `test/background_jobs_test.dart` — сценарий `agent-acp-server` «Удалённый агент с локальным исполнением по WebSocket» (D12): сервер с `localEnv` и `detachGrace` = 0, оба соединения объявляют `terminal` и `terminalEvents`; ни одного `terminal/*`, `kind: local`, задача переживает закрытие A и видна B `running`, `shutdown` её останавливает. До 2.10 тест ожидаемо зелёный; после 2.10 он ловит утечку фона `serve --local-exec` на машину клиента.
- [ ] 2.10b `[agent]` Реализация 2.10a: код не меняется, если тест зелёный после 2.10. Если красный — исправление в ветке `localEnv` `_Connection._wire` (`agent_server.dart`) без изменения требований; иначе остановиться и вернуть вопрос архитектору.

### Фикстуры

- [ ] 2.11 `[protocol]` Красные фикстуры: `acp/tool-exec-background-terminal-stream` (D8) и ключ `terminalEvents` в `acp/initialize-codelab-extensions` (роль `client`).
- [ ] 2.12 `[agent]` Реализация 2.11 для `conformance:agent` (`codelab_agent_acp/test/conformance_test.dart`).
- [ ] 2.13 `[client]` Реализация 2.11 для `conformance:client`: фейковый терминал, `_stateChecks` новой фикстуры.
- [ ] 2.14 Прогон `protocol-conformance`, `conformance:agent`, `conformance:client`, `conformance:embedded`, `test:e2e:cli:dart-agent` — зелёный; `acp/tool-exec-background-terminal` (запасной путь) не изменилась.

## 3. Документация и закрытие

- [ ] 3.1 `[agent]` `[client]` `[desktop]` (`docs-writer`) Документация пакетов по `.claude/skills/codelab-docs/SKILL.md`, в PR итерации, которая меняет описанное:
  - `codelab_agent_acp` (`terminalEvents`, `background`);
  - `codelab_agent_core` (`AgentSession.backgroundJobs`, остановка пользователем);
  - `codelab_client_acp`, `codelab_client_core` и `codelab_client_io` (поток терминала, представление вывода фоновой задачи);
  - `codelab_embedded` (README, `doc/`: вывод фоновых задач клиенту);
  - `docs/user/` — где описаны фоновые команды (вывод в app, остановка; вывод не маскируется — как в обычном терминале);
  - режимы фона и удалённый агент (D12): `apps/codelab_agent/doc/operations.md` («Фоновые команды»), `apps/codelab_agent/doc/troubleshooting.md` (`lost`, `acp.background.kill`), `apps/codelab_agent/doc/user/00-overview.md`, `packages/dart/codelab_agent_acp/README.md`, `doc/02-session-bridge.md`, `doc/03-projection-and-client-requests.md`, `packages/dart/codelab_agent_core/doc/algorithms/execution-sides.md`, `docs/user/configuration.md` (раздел `jobs`).

  Строки про сам `--local-exec` пишет change `add-agent-remote-exec` (его задачи 9.1–9.2); этот change дополняет их моделями A и B. Кто вливается вторым, сверяет оба описания.
- [ ] 3.2 `[agent]` Сверка шапки статуса `agent-core/17-9-background-commands.md` с кодом после каждой итерации (ядро `AGENTS.md` §3 (е)).
- [ ] 3.3 Проверки затронутого (`AGENTS.md` §21):
  - `format`, `analyze` и тесты изменённых пакетов и их потребителей (изменён публичный API `codelab_agent_core`, `codelab_agent_acp`, `codelab_client_acp`, `codelab_client_core`);
  - `guard`, `protocol-conformance`, `conformance:agent`, `conformance:client`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`, `l10n:check` (при задаче 1.17).
- [x] 3.4a `[agent]` Перед архивацией: `add-background-jobs` уже архивирован (П1), требования `agent-sessions` «Записи job фоновых команд» и `cli-scenario-driver` «Команда test-scenario» есть в `openspec/specs/`. Текст MODIFIED этой дельты сверен с ними: изменены только `killedBy: "user"`, `ownerPid` при остановке пользователем, правило реплея `_meta.codelab.background` и пункт пропуска потока `background`. Если при архивации `add-background-jobs` текст изменился — MODIFIED обновляется до архивации этого change.
- [ ] 3.4 `openspec validate <change-id> --strict` зелёный после любых правок спецификаций. Архивирование — только после `add-background-jobs` и только по явной просьбе пользователя.
