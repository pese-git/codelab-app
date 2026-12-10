Порядок: 0 → 1 → 2 → 3 → 4. Итерация 1 — задачи 1.x (встроенный режим и честный таймаут), итерация 2 — 2.x (журнал и восстановление), итерация 3 — 3.x (терминал клиента). Каждая итерация — отдельный PR в `develop`.

Внутри групп — пары «красный тест → реализация» со ссылкой на сценарий спецификации. TDD — `codelab_agent_core/AGENTS.md` §2: красный тест каждой пары коммитится отдельно до кода, и только по явной просьбе пользователя. Все команды — через `fvm`. Интеграционные тесты — только на Dart VM (`AGENTS.md` §21).

Метки:
- `[agent]` — `codelab_agent_core`, `codelab_agent_io`, `codelab_agent_acp`, `codelab_embedded`, `apps/codelab_agent`;
- `[protocol]` — фикстуры `codelab_acp_testing`.

Задач `[client]`, `[desktop]` и `[site]` нет: клиенты видят обычные `tool_call`, ACP и UI не меняются (design.md, D16, D18). Документацию пакетов пишет `docs-writer` (группа 4).

Вопросы Q1–Q8 решены пользователем (design.md, «Решения по открытым вопросам»).

## 0. Документы до кода

- [x] 0.1 `[agent]` Документ ядра (`codelab_agent_core/AGENTS.md`, «сначала документ»):
  - `agent-core/17-9-background-commands.md` — статус реализации: итерации change; таблица отклонений D1 (кольцо без журнала вывода, очередь в `JobManager`, конкретный класс, `job_kill` kind `other`, вывод без маскирования — как у обычного `exec` по R8-1, разрыв соединения терминала → `lost` вместо опроса после переподключения §17.9.8); поведение задач при отсоединении `serve --ws` (D5); тексты без фраз журнала вывода;
  - `04-execution-env.md` — `BackgroundShell` в сокращённом составе D3, правило обёрток;
  - `06-tools.md` §6.4 — новый текст таймаута и подсказка (D10);
  - `10-core-assembly-and-profiles.md` — `backgroundJobs`: `agent-serve` `{local}` до итерации 3; условие `clientCapabilities.terminal` во внешнем режиме; лог `job.session_off` (D12, D19);
  - `15-configuration.md` — ключи итерации 1, `log_max_bytes` без применения.
- [x] 0.2 `[agent]` `docs/architecture/proposals/delivery-roadmap.md` §6.4, §10 — T-10 перенесён вперёд (решение Q1), доска задач и `/tasks` — в `add-subagent-board` (решения Q3, Q4).

## 1. Итерация 1 — встроенный режим и честный таймаут

### Честный таймаут (не зависит от фона, может идти первым PR)

- [ ] 1.1 `[agent]` Красные тесты: `test/tools/exec_timeout_text_test.dart` — сценарии `agent-tools` «Таймаут exec без фонового режима» и «Таймаут exec с фоновым режимом» (второй — через флаг конструктора `ExecTool`); golden инструментов обновляется.
- [ ] 1.2 `[agent]` Реализация 1.1: `tools/builtin/exec.dart` `_failure` — текст D10; doc-комментарий `ExecTool` переводится и дополняется ссылкой на D10.
- [ ] 1.3 `[agent]` Красные тесты промптов: golden `test/prompts/golden/*` с новым `tools/exec`; `prompts_sync_test.dart` (`agent-prompts` «Синхронизация промптов»).
- [ ] 1.4 `[agent]` Реализация 1.3: `prompts/tools/exec.md`, `prompts/tool_descriptions/exec.md` — тексты пишутся заново (`AGENTS.md` §5); `fvm dart run tool/gen_prompts.dart`.

### Порт и локальный env

- [ ] 1.5 `[agent]` Красные тесты порта (`agent-execution-env` «Порт BackgroundShell»): `test/env/bounded_env_test.dart` — «Обёртка проверяет cwd», «Внутренний env без возможности» (`is BackgroundShell` — `false`, прочие возможности как прежде); `listing_overlay_env_test.dart` — «Проброс через ListingOverlayEnv», «ListingOverlayEnv над env без возможности» (основной env без порта, env листинга с портом → обёртка порт не реализует, `DirectoryListing` реализует). Фейковый `BackgroundShell` с управляемыми чанками и выходом — в `test/support/`.
- [ ] 1.6 `[agent]` Реализация 1.5: `BackgroundShell`, `BackgroundExecOptions`, `BackgroundProcess`, `ExecExit` (`env/background_shell.dart`); правило обёрток D3 (ENV-4): `BoundedEnv.wrap` выбирает вариант и по `inner is BackgroundShell` — `base mixin _Background on _Bounded` с проверкой `cwd` и объявления вариантов `_Bounded*` с ним без своего кода; `ListingOverlayEnv` — фабричный конструктор с прежней сигнатурой, закрытый подкласс с `BackgroundShell` только при `primary is BackgroundShell`; экспорт из бареля. Doc-комментарии — по-русски, «почему / для чего / как».
- [ ] 1.7 `[agent]` Красные тесты `codelab_agent_io` (`agent-execution-env` «Фоновый запуск в LocalExecutionEnv»): `test/env/local_background_shell_test.dart` — «spawn возвращается до выхода», «kill завершает внука», «stdin закрыт», несуществующий `cwd` → `spawnFailed`.
- [ ] 1.8 `[agent]` Реализация 1.7: `LocalExecutionEnv implements BackgroundShell`; общий с `exec` код запуска (shell, окружение, перевод путей) — без дублирования.

### Задачи сессии и инструменты

- [ ] 1.9 `[agent]` Красные тесты `JobManager` (`agent-runtime` «Фоновые команды сессии»): `test/jobs/job_manager_test.dart` — машина состояний и гонки D4 (выход ↔ `kill`, выход ↔ срок жизни, `kill` ↔ закрытие, поздние чанки), лимит, срок жизни через `Clock` теста, id от `IdGenerator`; `test/jobs/job_output_sink_test.dart` — сборка строк, сброс по 4096 байт и 250 мс, вывод без маскирования (сценарий «Вывод без маскирования, логи без команды»), байтовые позиции исходного потока, вытеснение кольца.
- [ ] 1.10 `[agent]` Реализация 1.9: `lib/src/jobs/` — `JobManager` (конкретный класс, D4), `JobSnapshot`, `JobNotice`, кольцо и приём вывода; поле `ToolServices.jobs`.
- [ ] 1.11 `[agent]` Красные тесты инструментов (`agent-tools` «Фоновые команды: exec с run_in_background», «Инструменты job_output и job_kill»): `test/tools/exec_background_test.dart`, `test/tools/job_output_test.dart`, `test/tools/job_kill_test.dart` — все сценарии этих требований; `test/tools/exec_background_schema_test.dart` — «Схема без фонового режима».
- [ ] 1.12 `[agent]` Реализация 1.11: `exec.dart` (параметр, рендер `timeout`, ветка запуска), `job_output.dart`, `job_kill.dart`; тексты результатов §17.9.2.3; `preflight` для `offset` + `tail`.
- [ ] 1.13 `[agent]` Красные тесты разрешений (`agent-permissions` «Разрешения фоновых команд»): `test/permissions/exec_background_permission_test.dart` — все четыре сценария.
- [ ] 1.14 `[agent]` Реализация 1.13: `present()` и `permissionPattern` `exec` без учёта `run_in_background`; уровни `job_*`. **Если `add-exec-os-write-sandbox` уже влит** — `BackgroundExecOptions.writeProtection` от `ExecWriteGuard` на `toolCallId` запуска, запуск через песочницу в `LocalExecutionEnv.spawn`, тест «фоновый процесс под защитой» (D14). Если не влит — пометка в PR и в D13 того change.

### Capability, конфигурация, сессия

- [ ] 1.15 `[agent]` Красные тесты конфигурации (`agent-configuration` «Раздел jobs»): `test/config/config_jobs_test.dart` — все сценарии; `settings_registry_complete_test.dart` — дескрипторы `jobs.*`.
- [ ] 1.16 `[agent]` Реализация 1.15: `schema.dart` (ключи итерации 1, `log_max_bytes` с `applied: false`, `jobs` убран из `afterMvpSections`), `resolve.dart`, `settings_registry.dart`.
- [ ] 1.17 `[agent]` Красные тесты capability (`agent-runtime` «Capability backgroundJobs»): `test/host/host_profile_test.dart` и golden-матрицы профилей — «Встроенный агент», «serve без локального исполнения до итерации 3» (с логом `job.session_off`), «Выключено профилем»; `config_disabled` для `jobs.enabled: false`; дочерняя сессия лог не пишет.
- [ ] 1.18 `[agent]` Реализация 1.17: `HostCapability.backgroundJobs`, состояния профилей, `background_jobs` убран из `_afterMvpCapabilities`, решение о фоновом режиме сессии (D3, D12), регистрация `job_*` вместе с `exec`, лог `job.session_off`.
- [ ] 1.19 `[agent]` Красные тесты сессии (`agent-runtime` «Фоновые команды сессии»): `test/runtime/job_session_close_test.dart` — «Закрытие сессии останавливает задачи», «Отмена хода не трогает задачу», «Гонка spawn и закрытия», «Удаление открытой сессии с задачей»; `test/runtime/job_notice_test.dart` — «Уведомление во время хода», «Уведомление вне хода», «job_kill не даёт уведомления», уведомление после конца хода остаётся в очереди; дочерняя сессия без фонового режима (JOB-10).
- [ ] 1.20 `[agent]` Реализация 1.19: `_Session` создаёт и закрывает `JobManager` (после `closeAll` субагентов), доставка уведомлений через `steer` и перед `prompt()`, запись `message` с `origin: "job_notice"` и `jobId` (`JobNoticeOrigin`, `recordOriginOf`), логи `job.start`, `job.end`, `job.kill_timeout` без команды, `cwd` и вывода (сценарий «Вывод без маскирования, логи без команды»).
- [ ] 1.21 `[agent]` Красные тесты промптов фона (`agent-prompts` «Секция фона только с инструментами»): golden `embedded-cli-standard` с секцией и без неё.
- [ ] 1.22 `[agent]` Реализация 1.21: `prompts/tools/exec_background.md`, `tool_descriptions/job_output.md`, `job_kill.md` — тексты пишутся заново; порядок секций в `composeSystemPrompt`.

### ACP и встроенный агент

- [ ] 1.23 `[protocol]` Красная фикстура `codelab_acp_testing/fixtures/acp/tool-exec-background-local.json` (`agent-acp-server` «Фоновый запуск во встроенном режиме»): `tool_call` с `Run in background: …`, `completed` до выхода процесса, ни одного `terminal/*`.
- [ ] 1.24 `[agent]` Красный тест `codelab_agent_acp` на `server_harness` с `localEnv` и `detachGrace` = 0 (`agent-acp-server` «Отключение WebSocket не останавливает локальные задачи»; режим `serve --ws --local-exec`, design.md D5, D19, Q8): после закрытия соединения A процесс жив, `session/load` соединения B видит задачу `running`, `shutdown` её останавливает. Второй тест — режим `serve --stdio` без `--local-exec` (`agent-runtime` «serve без локального исполнения до итерации 3»; design.md D3): сервер с `localListing` над локальным env с `BackgroundShell` и без `localEnv` — схема `exec` без `run_in_background`, нет `job_output` и `job_kill`, лог `job.session_off` с `reason: env_unsupported`.
- [ ] 1.25 `[agent]` Реализация 1.23–1.24 и «Реплей без уведомления» в `codelab_agent_acp`: заголовки `job_*`, отсутствие `user_message_chunk` для `job_notice` при реплее (тест `replay_test.dart`); ожидается, что для 1.24 новой проводки не нужно (D5); `conformance:agent` и `conformance:embedded` зелёные.
- [ ] 1.26 `[agent]` Режим `serve --local-exec` в бинаре (D19). **Если `add-agent-remote-exec` уже влит** — сквозной тест `apps/codelab_agent` на Dart VM: `serve --stdio --local-exec` со сценарием модели запускает фоновую задачу, конец stdin останавливает её процесс. **Если не влит** — тест и пункт уходят в задачи `add-agent-remote-exec`, об этом пишется в PR итерации 1.
- [ ] 1.27 `[agent]` Красный тест `codelab_embedded` (`embedded-agent` «dispose при работающей задаче»): настоящий процесс `sh -c 'sleep 300'`, после `dispose()` процесс и потомки не живы; второй вариант — закрытие клиентского конца вместо `dispose()` (так делает Reconnect клиента).
- [ ] 1.28 `[agent]` Реализация 1.27, если тест красный: порядок остановки в `EmbeddedAgent.dispose` (ожидается, что новой проводки не нужно, D5).

### Проверки итерации 1 (`AGENTS.md` §21)

- [ ] 1.29 `[agent]` `fvm dart format --set-exit-if-changed` изменённых файлов; `fvm dart analyze` в `codelab_agent_core`, `codelab_agent_io`, `codelab_agent_acp`, `codelab_embedded`, `apps/codelab_agent`; тесты этих пакетов; `melos run prompts:check`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`, `guard`.
- [ ] 1.30 `[agent]` Ручная проверка на macOS в app по сценарию из proposal: «запусти проект» в Flutter-проекте → `exec` с `run_in_background`, ход продолжается, `job_output` показывает `Debug service listening`, `job_kill` останавливает; выход из app не оставляет процесса `flutter`. Итог — в описание PR.

## 2. Итерация 2 — журнал и восстановление

- [ ] 2.1 `[agent]` Красные тесты записей (`agent-sessions` «Записи job фоновых команд»): `test/session/job_journal_test.dart` — «Запись running раньше результата» (с `command` как есть, как в аргументах `exec`, D13), «Итоговая запись», «Старое ядро» (разбор `job` как неизвестной записи без потерь).
- [ ] 2.2 `[agent]` Реализация 2.1: `JobRecord` в `records.dart` и разборщике; `SessionWriter` пишет `JobStarted` и `JobSettled` (`durable`); `JobStarted` дожидается записи до результата `exec`.
- [ ] 2.3 `[agent]` Красные тесты восстановления (`agent-sessions` «Восстановление фоновых задач после сбоя»): `test/runtime/job_recovery_test.dart` с фейковым `ProcessProbe` — «Сирота завершается», «Чужой pid не трогается», `terminal` → фраза `state is unknown`, «Уведомление ровно один раз»; задачи не перезапускаются.
- [ ] 2.4 `[agent]` Реализация 2.3: порт `ProcessProbe` в ядре; восстановление после лечения хода; вычисление ожидающих уведомлений по всем веткам; `job.recovery` (`action: killed | left | gone`).
- [ ] 2.5 `[agent]` Красные тесты `codelab_agent_io`: `test/env/process_probe_test.dart` — время старта живого процесса, мёртвый `pid`, `terminateTree(pid)` (Dart VM; на Windows — проба недоступна, Q6).
- [ ] 2.6 `[agent]` Реализация 2.5: `LocalProcessProbe` (`ps -o lstart= -p`), `procStart` и `host` в `BackgroundProcess` локального env; проводка в `codelab_embedded/io.dart` и хост `apps/codelab_agent`.
- [ ] 2.7 `[agent]` Проверки §21 для затронутых пакетов, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`.

## 3. Итерация 3 — терминал клиента

- [ ] 3.1 `[protocol]` Красная фикстура `acp/tool-exec-background-terminal.json` (`agent-acp-server` «Внешний режим»): `terminal/create` с `outputByteLimit`, `completed` с блоком терминала, опрос `terminal/output`, без `wait_for_exit`, `kill` → `output` → один `release`.
- [ ] 3.2 `[agent]` Красные тесты `codelab_agent_acp`: `test/acp_client_env_background_test.dart` — «Выход через exitStatus», «Потерянный вывод клиента», ошибка опроса без разрыва не меняет состояние, `release` ровно один раз при ошибке и закрытии, `lost` при закрытии без соединения.
- [ ] 3.3 `[agent]` Красные тесты `codelab_agent_acp` на `server_harness` (`agent-acp-server` «Клиент без terminal», «Разрыв соединения с терминальной задачей»; design.md D15): клиент без поля `terminal` и с `terminal: false`, в том числе с `localListing` (env сессии — `ListingOverlayEnv`, D3), — схемы шага без `run_in_background` и `job_*`, ни одного `terminal/*`, лог `acp.session.background_off`; разрыв соединения → `lost`, ни одного `terminal/*` с этим `terminalId` после разрыва, уведомление в ходе нового соединения; соединение без `terminal`, подхватившее сессию с фоновым режимом, — `shellUnavailable` без запросов.
- [ ] 3.4 `[agent]` Реализация 3.1–3.3: env клиента ACP с `BackgroundShell` выбирается при `session/new` и `session/load` только при `clientCapabilities.terminal: true`, иначе — прежний `AcpClientExecutionEnv` и лог `acp.session.background_off`; зеркало терминала с якорем, таймер опроса от `Clock`; процесс задачи помнит запросы соединения, создавшего терминал, и при `ClientDisconnected` переходит в `lost`; ключ `jobs.poll_interval` (схема, реестр, тест диапазона); состояние `lost`; `agent-serve` — transport `{acp-terminal, local}`.
- [ ] 3.5 `[agent]` Проверки §21: `codelab_agent_acp`, `codelab_agent_core`, `apps/codelab_agent`; `protocol-conformance`, `conformance:agent`, `conformance:client`, `test:e2e:cli:dart-agent`.

## 4. Документация и закрытие

- [ ] 4.1 `[agent]` (`docs-writer`) Документация пакетов по стандарту `.claude/skills/codelab-docs/SKILL.md`, в PR итерации, которая меняет описанное:
  - `codelab_agent_core/doc/06-tools.md` (`exec`, `job_output`, `job_kill`, текст таймаута), `07-permissions.md`, `09-config-prompts-commands.md` (раздел `jobs`), `10-observability-and-errors.md` (`job.*`), `08-sessions-and-compaction.md` (записи `job`, итерация 2), `algorithms/execution-sides.md` (фон во встроенном и внешнем режиме), `13-troubleshooting.md` («команда остановлена по таймауту», «процесс остался после сбоя»);
  - `codelab_agent_io/doc/` — фоновый запуск и проба процессов;
  - `codelab_agent_acp/doc/03-projection-and-client-requests.md` — проекция и терминал задачи, клиент без `terminal` (итерация 3); `02-session-bridge.md` — задачи при отсоединении;
  - `apps/codelab_agent/doc/operations.md`, `troubleshooting.md` — фоновые задачи в `serve --ws --local-exec` после отключения клиента и в `serve` без `--local-exec`;
  - `docs/user/configuration.md` — раздел `jobs`.
- [ ] 4.2 `[agent]` Сверка документов ядра и кода после каждой итерации (`AGENTS.md` ядра §3 (е)): статус в шапке `17-9-background-commands.md`.
- [ ] 4.3 `openspec validate add-background-jobs --strict` зелёный после любых правок спецификаций; архивирование — только по явной просьбе пользователя.
