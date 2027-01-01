# Журнал диагностики и ошибки

Глава про два сквозных механизма ядра: как оно пишет диагностику (порт `Logger`) и как обращается с ошибками (`Result`, события, исключения). Читать её удобно после [04-turn-loop.md](04-turn-loop.md) и [03-request-flow.md](03-request-flow.md): путь ошибки идёт через цикл хода и адаптер ACP.

Требования — в спецификациях [`agent-loop`](../../../../openspec/specs/agent-loop/spec.md), [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md) и [`agent-runtime`](../../../../openspec/specs/agent-runtime/spec.md). Правила для всего репозитория — [`docs/architecture/observability.md`](../../../../docs/architecture/observability.md) и [`docs/architecture/error-handling.md`](../../../../docs/architecture/error-handling.md). Спека [`structured-logging`](../../../../openspec/specs/structured-logging/spec.md) описывает журнал клиентов на `structured_log`: у агента свой порт `Logger`, и связывает их только то, что клиент маскирует записи встроенного агента на своей стороне (см. раздел про маскирование).

## Журнал диагностики

### Порт `Logger`

`lib/src/util/logger.dart`. Ядро пишет только сюда и не решает, куда пойдут записи: это дело хоста.

```dart
abstract interface class Logger {
  bool isEnabled(LogLevel level);
  void log(LogLevel level, String event,
      {Map<String, Object?> fields = const {}, Object? error, StackTrace? stack});
}
```

Договорённости:

- Уровни `LogLevel`: `trace`, `debug`, `info`, `warning`, `error`. Уровня `critical`, как у клиентов, нет.
- `event` — стабильное имя вида `<область>.<действие>` или `<область>.<объект>.<действие>`: `llm.retry`, `permission.denied`, `session.append.failed`. На имя опираются тесты и фильтры, поэтому оно не меняется без причины.
- Ключи `fields` — `snake_case`. Значения — простые типы и списки.
- Тексты сообщений и аргументы инструментов на уровнях `info` и выше не пишутся. Полный текст — только в `debug`.
- `stdout` не пишется никогда: в режиме `serve --stdio` по нему идёт ACP. Это правило хоста, но ядро его не нарушает, потому что вообще не знает про stdout.

`LogRecord` — то, что получает приёмник хоста: время, уровень, событие, поля, текст ошибки и стек. `Logger.log` принимает `Object? error` и `StackTrace? stack`; в запись они попадают строками.

`BoundLogger` — обёртка с постоянными полями: `BoundLogger(logger, {'session_id': id.value})`. Ядро использует её там, где код не знает сессию (журнал ребёнка-субагента, транспорт MCP). Поля вызова `log` перекрывают связанные при совпадении ключей. В остальных местах `session_id` ядро добавляет в `fields` явно. Подменить логгер на одну сессию можно через `SessionHostPorts.logger` (`lib/src/runtime/agent_session.dart`); иначе берётся `AgentCoreServices.logger`.

Для тестов есть `RecordingLogger` (`lib/src/testing/recording_logger.dart`): копит записи в памяти, `eventsOf(event)` возвращает записи по имени. Тест на журнал выглядит как проверка события по имени и полей, а не строки текста.

### Куда идут записи

```mermaid
flowchart LR
    core["Ядро: Logger.log"] --> host["Логгер хоста"]
    host --> stderr["stderr"]
    host --> file["Файл JSON Lines"]
    host --> client["Журнал клиента: app, CLI"]
```

Реализации логгера живут в хостах:

| Хост | Реализация | Куда пишет |
|---|---|---|
| `codelab-agent` | `HostLogger` (`apps/codelab_agent/lib/src/log/host_logger.dart`) | `StderrLogSink` всегда; `FileLogSink` (JSON Lines) при `--log-file`, `CODELAB_LOG_FILE` или `logging.file` |
| встроенный агент в `codelab` | `CliEmbeddedLogger` (`apps/codelab_cli/lib/src/embedded_logger.dart`) | stderr только с `--verbose`; исключения — `secrets.lookup` при `--debug-secrets` и `llm.provider_error*` при `--debug-llm-errors`: они пишутся и без `--verbose` (фильтр `CliEmbeddedLogger.onlyEvents`) |
| встроенный агент в app | `CodeLabEmbeddedLogger` (`apps/codelab_desktop/lib/app/embedded_logger.dart`) | журнал приложения |
| тесты | `RecordingLogger`; `SilentLogger` в `codelab_agent_io` | память; никуда |

`HostLogger` фильтрует по уровню (`--log-level`, `CODELAB_LOG_LEVEL`, `logging.level`; по умолчанию `info`) и раздаёт запись всем приёмникам. Сбой приёмника не должен ронять агента: если файл не пишется, он отключается до конца процесса, а в основной приёмник уходит одна запись `log.file.write_failed`. Файл создаётся с правами `0600`, ротации нет. Пути к stdout отклоняются кодом выхода `64`. Подробности для эксплуатации — в [`apps/codelab_agent/doc/operations.md`](../../../../apps/codelab_agent/doc/operations.md#логи-и-диагностика).

### Что пишет ядро

События сгруппированы по областям. Таблица — по коду; в проекте [`proposals/agent-core/12-observability-and-errors.md`](../../../../docs/architecture/proposals/agent-core/12-observability-and-errors.md) перечень шире, о расхождениях — ниже.

| Область | События | Где пишутся |
|---|---|---|
| `host` | `host.plan` | `lib/src/host/build_agent_core.dart`: профиль, инструменты, что выключено и почему |
| `session` | `session.append.failed`, `session.leaf.healed`, `session.cycle`, `session.broken_link`, `session.compaction.lost_anchor`, `session.origin.unknown`, `session.model.selected`, `session.model.not_restored`, `session.close.failed` | `lib/src/session/`, `lib/src/runtime/` |
| `compaction` | `compaction.done`, `compaction.skipped`, `compaction.cancelled`, `compaction.failed`, `compaction.anchor` | `lib/src/compaction/`, `lib/src/runtime/session_compaction.dart` |
| `llm` | `llm.retry`, `llm.provider_error`, `llm.provider_error.body`, `llm.provider_error.body_enabled`, `llm.stream.failed`, `llm.finish_reason.unknown`, `llm.stream.event_ignored`, `llm.catalog.default_used` | `lib/src/llm/` (`llm.provider_error*` — `providers/provider_error_log.dart`; `body_enabled` — хосты) |
| `loop`, `tool` | `loop.empty_response`, `loop.empty_response.stopped`, `tool.validate.error`, `tool.present.error`, `tool.misuse.warned`, `tool.misuse.blocked`, `tool.lock.wait` (`debug`), `tool.lock.cancelled`, `tool.abandon.error` | `lib/src/loop/`, `lib/src/tools/executor.dart` |
| `permission` | `permission.asked` (`debug`), `permission.decided` (`debug`), `permission.denied` (`info`) | `lib/src/permissions/policy.dart` |
| `config` | `config.reload.applied`, `config.reload.noop`, `config.reload.failed`, `config.reload.restart_required`, `config.key.not_applied`, `config.project.untrusted_key`, `config.secret.in_file`, `config.provider.key_missing`, `config.session.*` | `lib/src/config/`, `lib/src/runtime/config_reloader.dart`, `lib/src/runtime/session_config_resolver.dart` |
| `secrets` | `secrets.lookup`, `secrets.backend.unavailable` | `lib/src/secrets/secret_resolver.dart` |
| проект | `project_context.loaded`, `project_files.diagnostic`, `commands.loaded`, `command.expanded`, `command.builtin`, `command.unknown`, `agents.loaded`, `agent.selected`, `agent.mode.restored`, `skills.loaded`, `skill.activated` | `lib/src/runtime/session_extensions_loader.dart`, `lib/src/runtime/session_builtin_turn.dart`, `lib/src/runtime/session_prompt_expander.dart`, `lib/src/runtime/session_options.dart`, `lib/src/tools/builtin/skill.dart` |
| `subagent` | `subagent.spawn`, `subagent.start`, `subagent.end`, `subagent.failed`, `subagent.heal_failed`, `subagent.replay_failed`, `subagent.slot.*` | `lib/src/subagents/`, `lib/src/session/replay_tree.dart`; `subagent.heal_failed` — `lib/src/runtime/session_recovery.dart` |
| `job` | `job.start` (`info`), `job.end` (`info`), `job.output_compacted` (`info`), `job.forgotten` (`info`), `job.kill_timeout`, `job.kill_failed`, `job.exit_unknown`, `job.output_error`, `job.release_failed`, `job.output_gap`, `job.emit_failed`, `job.record_skipped` (все `warning`), `job.session_off`, `job.recovery` (`info`), `job.recovery_skipped` (`warning`) | `lib/src/jobs/job_manager.dart`; `job.output_compacted` и `job.forgotten` — `lib/src/jobs/job_store.dart`; `job.output_gap` — `lib/src/jobs/terminal_poller.dart`; `job.kill_timeout`, `job.kill_failed` и `job.release_failed` — `lib/src/jobs/job_stopper.dart`; `job.session_off` — `lib/src/runtime/session_jobs.dart`; `job.recovery`, `job.kill_failed` при восстановлении — `lib/src/runtime/session_recovery.dart`, `lib/src/jobs/job_recovery.dart`; `job.record_skipped` — `lib/src/session/session_writer.dart` |
| `usage` | `usage.ledger.write_failed`, `usage.ledger.rebuild` | `lib/src/usage/` |
| `acp` | `acp.turn.failed`, `acp.handler.failed`, `acp.frame.bad`, `acp.connection.close_failed`, `acp.cancel.no_turn`, `acp.prompt.rejected`, `acp.usage.*`, `acp.session.*` | `packages/dart/codelab_agent_acp/lib/src/` |
| `mcp` | `mcp.server.connect`, `mcp.server.failed`, `mcp.server.skipped`, `mcp.tools.changed`, `mcp.call.timeout` и другие | `packages/dart/codelab_agent_mcp/lib/src/` |
| env, stdio MCP | `exec.tree_walk_failed`, `mcp.server.tree_walk_failed` (оба `warning`) | `codelab_agent_io`: `lib/src/env/local_execution_env.dart`, `lib/src/mcp/stdio_process_transport.dart`; ошибка снимка дерева процессов при остановке: корень остановлен, потомки не обойдены. У первого полей нет, у второго `server`. Подробнее — [`codelab_agent_io`, глава 02](../../codelab_agent_io/doc/02-environment-and-processes.md#пределы-пробы-и-дерева-процессов) |
| `serve` | `serve.stdio.start`, `serve.ws.listening`, `serve.stop`, `serve.shutdown.failed`, `serve.config.invalid` | `apps/codelab_agent/lib/src/` |

События `job.*` описывают фоновые команды ([глава 06](./06-tools.md#фоновые-команды)). Менеджер пишет их связанным логгером, поэтому в каждой записи есть `session_id`. Команда, `cwd` и вывод процесса в записи не попадают: они могут нести секреты, а корреляции хватает идентификатора задачи.

| Событие | Когда | Поля |
|---|---|---|
| `job.start` | задача зарегистрирована | `job_id`, `tool_call_id`, `pid` (у терминала клиента его нет), `kind` (`local` или `terminal`), `max_duration_s` |
| `job.end` | задача перешла в терминальное состояние | `job_id`, `state` (`exited`, `killed`, `timedOut`, `lost`), `exit_code` или `signal`, `killed_by` (`model`, `sessionClose`, `timeout`), `duration_ms`, `output_bytes` |
| `job.kill_timeout` | процесс не остановился за 5 с | `job_id`; состояние задачи всё равно `killed`. При отказе `start` (процесс уже создан, а слота нет) вместо `job_id` — `tool_call_id` |
| `job.kill_failed` | `kill()` процесса бросил ошибку; при восстановлении — перепроверка после завершения опознанной сироты (срок 7 с) нашла процесс с тем же временем старта или не смогла его проверить (исход записи `left` с `pid`). Для процесса, который опознать не удалось (нет `ps`, Windows, время не совпало), события нет: исход `left` без `pid` наступает до завершения. Цели, которую проба назвала защищённой (сам агент, его предок, init), события нет: исход `unknown`, сигналов не было. У фоновой задачи на системе без `ps` из списка путей — корень остановлен, дерево процессов не обойдено ([`codelab_agent_io`, глава 02](../../codelab_agent_io/doc/02-environment-and-processes.md#пределы-пробы-и-дерева-процессов)) | `job_id` (или `tool_call_id` при отказе `start`); задача `killed`, но слот занят до фактического выхода процесса (сигнал мог не уйти); при `job.kill_timeout` слот освобождается сразу; текста ошибки нет |
| `job.exit_unknown` | `exited` процесса завершился ошибкой | `job_id`; задача считается `exited` без кода |
| `job.output_error` | ошибка потока вывода процесса | `job_id`; текста ошибки нет: он может нести вывод |
| `job.output_gap` | терминал клиента отбросил или мог отбросить начало вывода между двумя опросами (`terminal/output` усечён); на месте потери в выводе заметка (`warning`). Не чаще одного раза на задачу для каждой причины | `job_id`, `cause`: `anchor_missing` (якоря в окне нет, потеря установлена) или `anchor_ambiguous` (якорь встречается несколько раз, вывод взят после последнего вхождения, потеря возможна); вывода нет |
| `job.emit_failed` | подписчик события задачи (`running` или итог) бросил ошибку — проекция ACP, хост, но не писатель журнала | `job_id`; текста ошибки нет. Задача работает дальше. Сбой записи в журнал — это `session.append.failed` и `AgentError(storage)`, а не это событие |
| `job.record_skipped` | писатель журнала пропустил запись `running` или итога задачи: ход уже сбойный после `session.append.failed` и до его конца писатель молчит | `session_id`, `job_id`; без команды и `cwd`. Задача работает, но восстановление её записи не увидит |
| `job.recovery` | при открытии сессии разобрана задача, оставшаяся `running` после сбоя | `session_id`, `job_id`, `action`: `killed` (процесс опознан и завершён), `left` (процесс оставлен: время старта не подтверждено, и тогда уведомление без pid, либо процесс опознан, но не завершился, и тогда уведомление с pid и рядом `job.kill_failed`), `gone` (процесса нет), `unknown` (проверить нельзя: нет пробы (веб, сценарный открыватель без `localProcessProbe`), другая машина, терминал клиента, `pid` записи не больше 1 или равен pid агента), `owner_alive` (владелец жив, задача не тронута, записи нет). Команды, `cwd` и pid в записи нет. `unknown` — и у записи, чей pid уже был у более ранней записи этого открытия, и у цели, названной пробой защищённой |
| `job.recovery_skipped` | записей `running` больше предела восстановления (64) либо чей владелец за пределом проверки (16 разных `ownerPid`): лишние за это открытие не обработаны, остаются `running` и достанутся следующим открытиям | `session_id`, `skipped` (сколько записей пропущено), `limit` (64), `owner_limit` (16, предел разных `ownerPid` за открытие). `skipped` — записи, не тронутые из-за любого из пределов. Одна строка на открытие; `job_id` и поля записей не пишутся: журнал недоверенный, а тысяча строк была бы вторым отказом в обслуживании |
| `job.release_failed` | `release()` процесса бросил ошибку, в том числе позже срока `killTimeout`, который `release()` ждётся после остановки или выхода терминальной задачи | `job_id` (или `tool_call_id`); задача уже терминальна |
| `job.session_off` | у корневой сессии нет фонового режима, хотя профиль его допускает | `session_id`, `reason`: `config_disabled` (`jobs.enabled: false`), `env_unsupported` (env сессии не умеет фон, например `serve` с клиентом без `terminal`), `exec_replaced` (хост подменил `exec`) |

Если фон выключен профилем (`profile.<name>.background_jobs: off`) или нет `shellExec`, `job.session_off` не пишется: сессия и не должна была его получить.

Новое событие нужно называть по этой схеме, поля брать из имён, которые уже есть (`session_id`, `tool_call_id`, `tool`, `provider`, `model`, `trigger`), и не писать в поля значения секретов, тексты промптов и аргументы вызовов.

### Ошибки провайдера: запись и режим диагностики

На ответ провайдера с ошибкой ядро пишет события, по которым можно установить причину (`lib/src/llm/providers/provider_error_log.dart`; требования — [`proposals/agent-core/12-observability-and-errors.md`](../../../../docs/architecture/proposals/agent-core/12-observability-and-errors.md) §12.3, §12.4.2).

Почему: шлюз вроде OpenRouter отвечает `400 Provider returned error`, а настоящая причина лежит в `error.metadata.raw`. Без записи ошибку нельзя было диагностировать по логу.

| Событие | Уровень | Когда | Поля |
|---|---|---|---|
| `llm.provider_error` | `warning` | всегда, на каждый ответ с ошибкой: статус не `200`, `200` без `text/event-stream`, событие или чанк `error` внутри потока; на каждую попытку, в том числе перед повтором (`llm.retry` идёт следом) | `source` (`http` или `stream`), `provider`, `model`, `http_status`, `error_class`, `content_type`, `body_chars`, `body_truncated`, `provider_error_code`, `provider_error_type`, `upstream_provider`, `provider_request_id`, а также `session_id` и `step` из `LlmContext.logFields` |
| `llm.provider_error.body` | `info` | только при `CoreLlmServices.logProviderErrorBodies` | `source`, `provider`, `model`, `http_status`, корреляция, `body` — тело после маскирования, до 2000 символов, `body_truncated` |
| `llm.provider_error.body_enabled` | `warning` | один раз при старте хоста с включённым режимом; пишет хост (`codelab-agent`, `localEmbeddedAgentOpener`), не адаптер | нет |

Текстовых полей в `llm.provider_error` нет: код, тип и имя вышестоящего провайдера проходят проверку формата идентификатора, а `provider_request_id` — формата `[A-Za-z0-9._:-]{1,128}`; значение другого вида опускается. Поэтому запись безопасна на `info` и выше и есть в release. Форма тела (`error.code`, `error.metadata`) не входит в контракт CodeLab, поэтому все поля — best effort.

Тело ответа пишется только по явному согласию пользователя. `CoreLlmServices.logProviderErrorBodies` (`bool`, по умолчанию `false`) один на процесс, потому что сервисы LLM одни на процесс; хост включает его флагом `--debug-llm-errors` или переменной `CODELAB_DEBUG_LLM_ERRORS=1`. Режим не меняет уровень лога: запись идёт на `info`, а не на `debug`, потому что в app и у внешнего агента клиента `debug` включён по умолчанию, и тело попало бы в release-логи без согласия. Режим один, без уровней маскирования: `maskProviderErrorBody` всегда применяет полное маскирование (подробности — в разделе «Маскирование» ниже). Тело может содержать фрагменты запроса, потому что провайдеры цитируют запрос в ошибке; полного тела нет в журнале сессии ни в каком режиме.

`LlmContext.logFields` (`lib/src/llm/stream_function.dart`) несёт поля корреляции адаптеру, который сам не знает сессии: цикл заполняет `{'session_id': …, 'step': …}`, суммаризатор сжатия — `{'session_id': …}`. Адаптер добавляет их к обеим записям (поля самой записи важнее), а в тело запроса к провайдеру `logFields` не попадает. Идентификатор запроса JSON-RPC ядру не известен: связь с кадрами ACP идёт по `session_id` и времени.

В видимый текст ошибки (`AssistantMessage.errorMessage`, а через него журнал сессии, `data.codelab.message` ACP и лента клиента) идёт не тело, а короткая причина. `describeHttpError` строит `<провайдер> <статус>: <message>[ (upstream: <имя>)][: <причина>]`: `<message>` — `error.message`, `<имя>` — `error.metadata.provider_name` проверенного формата, `<причина>` — сообщение из `error.metadata.raw` (поля `error.message`, `message` или строка `error`; у не-JSON `raw` — первая строка до 200 символов), замаскированное и сведённое в одну строку, до 500 символов. Для `200` без потока и ошибок внутри потока `streamErrorText` строит ту же форму без статуса. Статус остаётся в начале, поэтому `isContextOverflow` работает как прежде; `isPairingError` теперь видит причину вышестоящего провайдера. Класс ошибки (`errorClass`) от причины не зависит.

Где искать записи в каждом хосте:

| Хост | `llm.provider_error` | `llm.provider_error.body` | Как включить режим |
|---|---|---|---|
| `codelab-agent serve` | stderr; файл при `--log-file`, `CODELAB_LOG_FILE` или `logging.file` | там же | `--debug-llm-errors` или `CODELAB_DEBUG_LLM_ERRORS=1` |
| внешний `codelab-agent` для app | stderr агента → журнал приложения (`application.log` release, окно журнала) | там же | переменная в окружении app или флаг в профиле агента |
| app, встроенный агент | `application.log` release, консоль debug-сборки, окно журнала | там же | `CODELAB_DEBUG_LLM_ERRORS=1` при запуске app из терминала; переключателя нет |
| `codelab`, встроенный агент | stderr, только с `--verbose` | stderr: с `--verbose` или `--debug-llm-errors` без `--verbose`; в файл — `2> файл` | `--debug-llm-errors` или `CODELAB_DEBUG_LLM_ERRORS=1` |

Для эксплуатации то же описано в [переменных окружения](../../../../docs/ops/environment.md#ошибки-провайдера-модели-где-искать-записи).

### Корреляция

Связывают записи поля `session_id`, `tool_call_id` и, у вызовов инструментов, `tool`. Запросы `request_id` и номер поколения соединения `connection_generation` живут на стороне клиента ([`docs/architecture/observability.md`](../../../../docs/architecture/observability.md)): у агента один запрос идёт в одном соединении, и ход определяется `session_id`. Записи о вызове инструмента (`permission.*`, `tool.*`) несут `tool_call_id`; вызов потомка получает составной id с префиксом цепочки (`<префикс>/<id>`), по нему видно, чей вызов.

### Пример: журнал одного хода

Ниже — записи, которые пишет хост `codelab-agent` на одном ходе: модель сначала отвечает ошибкой сервера, цикл повторяет запрос, затем модель зовёт `edit`, политика спрашивает разрешение, шлюз разрешает. Записи получил временный тест: он собирает ядро через `buildAgentCore` (профиль `embedded-cli`, сценарная модель `ScriptedStreamFunction` под `withTransientRetry`) и подставляет настоящий `HostLogger` с уровнем `debug`, `StderrLogSink` и `FileLogSink` из `apps/codelab_agent/lib/src/log/`. Это тот же код, что пишет лог бинаря; запись ведёт не процесс `codelab-agent`, а тест. Запись `host.plan` опущена, идентификатор сессии заменён на `<session-id>`, остальное записано как есть.

Основной приёмник — stderr, одна строка на запись:

```text
2026-11-24T14:04:11.896580Z info session.model.selected {session_id: <session-id>, model: test/model-1, source: config}
2026-11-24T14:04:11.931694Z info llm.retry {attempt: 1, class: server, delay_ms: 789, provider: test, model: model-1}
2026-11-24T14:04:12.747704Z debug permission.asked {tool_call_id: c1, tool: edit, tier: write, critical: false}
2026-11-24T14:04:12.748424Z debug permission.decided {tool_call_id: c1, decision: allowOnce}
2026-11-24T14:04:12.748621Z debug tool.lock.wait {tool: edit, tool_call_id: c1}
```

Те же записи в файле `--log-file` (JSON Lines; `ts`, `level`, `event` и поля записи на одном уровне):

```jsonl
{"ts":"2026-11-24T14:04:11.896580Z","level":"info","event":"session.model.selected","session_id":"<session-id>","model":"test/model-1","source":"config"}
{"ts":"2026-11-24T14:04:11.931694Z","level":"info","event":"llm.retry","attempt":1,"class":"server","delay_ms":789,"provider":"test","model":"model-1"}
{"ts":"2026-11-24T14:04:12.747704Z","level":"debug","event":"permission.asked","tool_call_id":"c1","tool":"edit","tier":"write","critical":false}
{"ts":"2026-11-24T14:04:12.748424Z","level":"debug","event":"permission.decided","tool_call_id":"c1","decision":"allowOnce"}
{"ts":"2026-11-24T14:04:12.748621Z","level":"debug","event":"tool.lock.wait","tool":"edit","tool_call_id":"c1"}
```

Что здесь видно:

- Событие `llm.*` в этом ходе одно: `llm.retry` с номером попытки, классом ошибки (`server`), задержкой и моделью. Записи об успешном запросе к модели ядро не пишет: ход и шаги видны в событиях `AgentEvent`, а не в логе.
- `permission.asked` и `permission.decided` — события `debug`: при уровне `info` по умолчанию их нет. Они связаны полем `tool_call_id`; в `asked` — уровень вызова (`tier`) и признак критичной команды (`critical`), в `decided` — решение (`allowOnce`).
- `tool.lock.wait` (`debug`) — вызов дошёл до захвата пути; та же пара `tool` и `tool_call_id` позволяет связать запись с `permission.*` и с `tool_call` в ACP. Путь в поля не пишется.
- Поле `session_id` есть не у каждой записи: его несут события сессии (`session.model.selected`), а `llm.retry`, `permission.*` и `tool.*` связываются с вызовом через `tool_call_id`. `llm.retry` принадлежит запросу к модели, а не вызову, поэтому корреляционных идентификаторов у него нет: его связывает с ходом только время.

### Маскирование

Самое важное, что нужно знать при добавлении записи: **логгер ядра не маскирует ничего**. `HostLogger` пишет поля как есть. Защита — дисциплина вызывающего кода:

- значения секретов, ключи API и заголовки авторизации не пишутся ни в одно поле и на любом уровне; в лог идут имена секретов, источники и пути ключей, а не значения (`secrets.lookup` называет секрет, назначение и источник и никогда не значение, в том числе при `--debug-secrets`);
- тексты сообщений и аргументы инструментов — только `debug`;
- текст исключения из внешней библиотеки в поля не кладут: пишут `runtimeType` (так делают, например, `acp.usage.seed_failed` и `subagent.replay_failed`) или очищенное сообщение;
- `ConfigIssue` и отчёты перезагрузки несут пути ключей, но не значения.

Маскирование на стороне ядра касается только ошибок провайдера:

- `redactSecrets` (`lib/src/llm/providers/provider_http_exception.dart`) заменяет каждое значение из `ProviderConfig.secrets` на `[REDACTED]` во всём тексте HTTP-ошибки;
- `maskProviderErrorBody` и `maskReasonText` (`provider_error_log.dart`) маскируют тело в `llm.provider_error.body` и причину в `errorMessage`. Порядок для тела: сначала управляющие символы (C0 кроме `\n` и `\t`, U+007F, C1) заменяются пробелом, чтобы шаблоны вроде `Bearer <токен>` не обходились вставкой `\u0000`; затем маскирование; затем обрезка. JSON маскируется по дереву: значения под секретными ключами (`isSecretLikeName`) заменяются на `<redacted>`, имена ключей проходят текстовые шаги, строка `metadata.raw` с вложенным JSON обходится как дерево, остальные строки проходят текстовые шаги. Не-JSON тело целиком проходит текстовые шаги: точные секреты провайдера; адреса через `maskUrl` (логин и пароль, секретные параметры); литеральные секреты по таблице §12.4 (`maskInlineSecretSpans` в `inline_secrets.dart`), в том числе пары JSON с секретным именем; `${…}` считается обычным текстом. В текстовом теле `\n` затем экранируется литералом, чтобы тело не подделывало строки лога. Причина в `errorMessage`: нормализация (управляющие символы и переводы строк — пробел, пробелы сводятся) → маскирование → обрезка до 500 символов с `…` или, у причины из текстового `raw`, строго до 200 без суффикса. Маскирование идёт до обрезки, чтобы секрет на границе не остался разрезанным. Шаблоны секретов в других местах не заводятся: распознавание живёт только в `inline_secrets.dart`. Остаточный риск — секрет без известного формата, не из `ProviderConfig.secrets`: его маскирование не найдёт.

Универсального редактора (ключи `redact.*`) пока нет. Схема принимает раздел `redact`, `RedactSettings` его читает, но потребителя нет: явно заданный ключ даёт предупреждение `config.key.not_applied`. То же с `logging.trace` и `logging.trace_payload`: протокольной трассы агента нет. Пользователю это объяснено в [`docs/user/configuration.md`](../../../../docs/user/configuration.md#что-попадает-в-логи-и-журналы): до выпуска 1.0 тексты промптов и вывод инструментов в журналах сессий и логах не редактируются.

Клиенты встроенного агента маскируют записи сами: `CliEmbeddedLogger` прогоняет поля через `SecretRedactor` клиента и чистит управляющие символы терминала; `CodeLabEmbeddedLogger` ничего не добавляет: журнал приложения маскирует процессор `secretRedactionProcessor`, а от ошибки адаптер берёт только `error_class`, без текста и стека. Журнал `codelab-agent` такой защиты не имеет, поэтому его нельзя публиковать без просмотра.

Сторона агента целиком, с примерами и пределами, — в [алгоритме маскирования секретов](algorithms/redaction.md); сторона клиента — в [`codelab_client_acp/doc/redaction.md`](../../codelab_client_acp/doc/redaction.md).

## Ошибки

### Три класса

Ядро различает три вида сбоев; у каждого своя форма и свой путь к пользователю.

| Класс | Источник | Форма | Что видит пользователь |
|---|---|---|---|
| ожидаемый сбой работы | провайдер модели, сеть, инструмент, сжатие, запись журнала | события: `AgentError`, `ToolCallFinished(failed)`, `TurnEnded(failed)` | ошибку в клиенте; ход завершён штатно |
| ожидаемый сбой окружения | файл, процесс, `fs/*` и `terminal/*` клиента | значение `Result.Err(FileError \| ExecError)` | вызов инструмента со статусом `failed` и текстом причины |
| ошибка программиста или конфигурации | неверный профиль, нет сервиса, нарушение контракта, неверный конфиг | исключение: `HostWiringException`, `ConfigException`, `StateError`, `ArgumentError` | ошибку запуска или ответа API |

Правила, которые из этого следуют:

1. Ожидаемые сбои не бросаются через публичный API ядра (OBS-1). `AgentSession.prompt()` возвращает `TurnResult`, а не бросает исключение, когда провайдер недоступен: ход завершается с `reason: failed`.
2. Исключение внутри инструмента, хука или подписчика ловится в одной точке и становится ожидаемым сбоем работы (TOOL-3, LOOP-1).
3. Ошибки конфигурации проявляются при старте: конфигурация проверяется до создания рантайма, а `buildAgentCore` проверяет связку сервисов.
4. Текст, который видит модель, — фиксированная английская строка из кода ядра. Локализуется только то, что видит человек, и делает это клиент.

### `Result`

`Result<T, E>` (`lib/src/util/result.dart`) — собственный запечатанный тип ядра с вариантами `Ok(value)` и `Err(error)`. Ядро не зависит от `fpdart`, которым пользуются клиенты (`docs/architecture/error-handling.md`), чтобы остаться на чистом Dart с минимумом зависимостей.

```dart
final text = switch (await env.readText(path)) {
  Ok(:final value) => value,
  Err(:final error) => handle(error),
};
```

Где применяется. Порты окружения возвращают `Result` вместо исключений (ENV-1): `ExecutionEnv.readText`, `writeText`, `stat` и `DirectoryListing.listDir` — `Result<_, FileError>`, `exec` — `Result<ExecResult, ExecError>` (`lib/src/env/execution_env.dart`). Валидатор аргументов инструмента (`lib/src/tools/validator.dart`) тоже. Причины — перечисления `FileErrorCode` (`notFound`, `permissionDenied`, `isDirectory`, `outsideWorkspace`, `tooLarge`, `notText`, `io`…) и `ExecErrorCode` (`aborted`, `timeout`, `shellUnavailable`, `spawnFailed`, `outsideWorkspace`…). Инструмент превращает `Err` в результат-ошибку с понятным моделью текстом (`File not found: lib/x.dart`), и ход продолжается.

Выход за рабочую папку — тоже `Err`, а не исключение: `BoundedEnv` отвечает `FileErrorCode.outsideWorkspace` или `ExecErrorCode.outsideWorkspace` до выполнения операции.

Зачем не исключения: отсутствие файла или код возврата `exec` — штатный исход, который инструмент обязан обработать явно, и компилятор должен проверять, что `Err` не забыт.

### Типизированные исключения

Исключения остаются для ошибок программиста и конфигурации, а также для границ, где значение вернуть нельзя. Основные типы в `lib/src/`:

| Тип | Файл | Когда |
|---|---|---|
| `HostWiringException` | `host/host_profile.dart` | хост собрал ядро неверно; бросается при `buildAgentCore`, агент не стартует |
| `ConfigException`, `ConfigInlineSecretException` | `config/config_issue.dart` | `ConfigLoadResult.orThrow()`; ошибка конфигурации при старте |
| `ProjectConfigException` | `config/project_config.dart` | конфигурация папки сессии невалидна |
| `ConfigConflictException` | `config/config_edit.dart` | правка конфига устарела |
| `SessionOpenException`, `SessionNotFound`, `InvalidCursor` | `session/` | журнал нельзя открыть, нет сессии, плохой курсор |
| `SecretStoreUnavailableException` | `secrets/secret_store.dart` | хранилище секретов недоступно; текст без значения |
| `CompactionFailure` | `compaction/summarizer.dart` | суммаризатор не дал резюме |
| `McpTransportException`, `McpSecretsException` | `mcp/` | сбой MCP-транспорта или разрешения секретов |
| `CancelledException` | `cancel/cancel_token.dart` | отмена как поток управления: не ошибка, а штатный выход |
| `UsageLedgerStoreException` | `usage/usage_ledger_store.dart` | сбой файла журнала расхода |

Правила: не бросать `String` и общий `Exception`; тип исключения называет причину; текст не содержит значений секретов (поле `reason` у `SecretStoreUnavailableException` — «наш текст на английском, без значения и без stderr внешних утилит»).

`StorageFailure` (`lib/src/cancel/cancel_token.dart`) — не исключение, а причина отмены: писатель журнала не может бросить из подписчика (цикл принял бы это за ошибку хука), поэтому сообщает отменой с этой причиной, и ход завершается `failed`, а не `cancelled`.

### Путь ошибки модели

Сбой запроса к модели — самый частый ожидаемый сбой. Класс ошибки задаётся один раз на границе адаптера, и дальше решения принимаются только по нему, а не по тексту сообщения (`LlmErrorClass`, `lib/src/llm/errors.dart`: `network`, `timeout`, `rateLimited`, `overflow`, `auth`, `badRequest`, `server`, `terminalFinish`, `aborted`, `unknown`).

```mermaid
sequenceDiagram
    participant p as Адаптер провайдера
    participant d as Декораторы потока
    participant l as Цикл хода
    participant a as Адаптер ACP
    participant c as Клиент
    p->>d: ErrorEvent с errorClass
    d->>d: retry: повтор по классу
    d->>l: ErrorEvent, если не помогло
    l->>l: AgentError, cls provider
    l->>a: TurnEnded, reason failed
    a->>c: JSON-RPC error -32603
```

Звенья:

1. **Адаптер провайдера** (`lib/src/llm/providers/`) превращает HTTP-статус и тело в `LlmErrorClass`: `classifyHttpError` (429 — `rateLimited`; переполнение окна — `overflow`; тип ошибки Anthropic в теле перекрывает статус; иначе 408 — `timeout`, 401 и 403 — `auth`, 501 и 505 — `badRequest`, остальные 5xx — `server`, остальные 4xx — `badRequest`). Сообщение чистится от значений секретов (`redactSecrets`) и укорачивается. Поток завершается событием `ErrorEvent` с `errorClass`, а не исключением.
2. **Повторы** (`withTransientRetry`, `decorators/retry.dart`). По классу решает, повторять ли запрос, и сколько ждать; `auth`, `badRequest`, `overflow`, `aborted`, `terminalFinish` не повторяются. Каждый повтор пишет `llm.retry` с попыткой, классом и задержкой. Пользователь видит только паузу.
3. **Запасные модели** (`withFallback`, `decorators/fallback.dart`) умеют переключаться на следующую модель цепочки при `rateLimited`, `server`, `network`, `timeout`, `auth`, `unknown`. Но `provider_factory.dart` всегда собирает цепочку из одной модели (`withFallback([model], …)`, `onNotice: (_) {}`), а ключ конфигурации `fallback` не применяется: переключения моделей сейчас нет, ошибка идёт дальше.
4. **Сторож** (`decorators/watchdog.dart`) превращает зависание в `ErrorEvent` класса `timeout`. Отмена пользователем остаётся `aborted`.
5. **Цикл** (`lib/src/loop/agent_loop.dart`): ответ с `StopReason.error` даёт `AgentError(cls: provider, errorClass, message)`, затем завершается шаг и ход — `TurnEnded(reason: failed)`. Остановка по `aborted` события `AgentError` не создаёт.
6. **Адаптер ACP** (`packages/dart/codelab_agent_acp/lib/src/event_projection.dart`, `turnResponse`) запоминает последний окончательный `AgentError` хода и при `TurnEndReason.failed` бросает `AcpRequestError` кода `-32603` (internal error) с текстом `Turn failed: <сообщение>` и данными:

   ```json
   {"codelab": {"errorClass": "auth", "message": "…", "retryable": false}}
   ```

   Поле `retryable` истинно для `network`, `timeout`, `rateLimited`, `server`. Если ход отменил клиент (`session/cancel`), ответ всегда `cancelled`, даже когда отмена вызвала ошибки (ACP-5). Сбой хода — ошибка JSON-RPC, а не `end_turn` (ACP-7). События `AgentError` отдельным кадром клиенту не уходят: `event_projection.dart` явно помечает их «not sent: the turn result carries the failure».

Диспетчер запросов (`connection/inbound_router.dart`) различает три вида ошибок ответа: `AcpRequestError` с кодом и данными (неверные параметры `-32602`, неизвестная сессия `-32002`, метод не найден `-32601`), `JsonRpcProtocolException` от декодера (`-32602`, `Invalid params: …`) и любое иное исключение. Последнее пишет `acp.handler.failed` на уровне `error` со стеком и отвечает клиенту безликим `Internal error`: детали остаются в журнале, а не уходят по проводу. Ошибка конфигурации папки сессии при `session/new` и `session/load` отвечает `-32603` с `data.codelab.reason: "projectConfigInvalid"`.

Во встроенном режиме тот же путь проходит через `InProcessAcpLink` ([03-request-flow.md](03-request-flow.md)): клиент видит те же ошибки JSON-RPC.

### Путь ошибки инструмента

Ошибка инструмента не прерывает ход: она становится результатом вызова, который видит модель. `ToolCallExecutor` (`lib/src/tools/executor.dart`) оборачивает все фазы вызова:

| Что случилось | Результат модели | `ToolOutcome` |
|---|---|---|
| неверные аргументы | текст с описанием проблемы схемы, учитывается в счётчике злоупотреблений | `failed` |
| исключение валидатора схемы (например, MCP-сервера) | текст исключения без префиксов Dart | `failed`, в счётчик не идёт (TOOL-3) |
| хук `beforeToolCall` заблокировал | причина из хука | `failed` или `rejected` |
| исключение хука или `execute` | `errorText(error)` | `failed` |
| ход отменён | фиксированный текст об отмене | `cancelled` |
| `Err` порта окружения | сообщение, сформированное инструментом | `failed` |

`errorText` убирает служебные префиксы Dart (`Exception: `, `Bad state: `, `Invalid argument(s): `), а стек уходит только в лог (`tool.validate.error`, `tool.present.error` на `debug`). Сбой отката при отмене пишется `tool.abandon.error`. Повторяющиеся неверные вызовы ограничивает `MisuseBreaker`: предупреждение `tool.misuse.warned`, затем блокировка `tool.misuse.blocked`.

Исключение подписчика события (журнал, хост) цикл не пропускает наружу: ход всё равно завершается `TurnEnded` (LOOP-1), а цикл эмитит `AgentError(cls: hook)`.

### Классы `AgentError`

| `cls` | Когда эмитится |
|---|---|
| `provider` | сбой запроса к модели в цикле |
| `hook` | исключение в цикле, хуке или подписчике |
| `compaction` | сбой сжатия (компактор или фоновое `afterTurn`) |
| `storage` | сбой записи журнала (`StorageFailure`) |
| `fallback` | объявлен, но в коде `lib/` не создаётся |

Поле `retrying` у `AgentError` тоже объявлено, но не используется: повторы запросов к модели видны только в логе `llm.retry`. Проект предполагал событие `AgentError(retrying: true)` для каждого повтора; код его не создаёт. Клиент, которому нужна индикация повторов, пока может опираться лишь на задержку ответа.

### Ошибки конфигурации

Невалидная конфигурация — ошибка программиста или пользователя, не работы. `ConfigLoadResult.issues` — список `ConfigIssue` с видом (`syntax`, `profile`, `unknownKey`, `type`, `value`, `inlineSecret`, `semantic`), путём ключа и позицией `источник:строка:столбец`. Хост получает их либо списком (для `codelab config check`: показать все сразу), либо исключением `ConfigException` (для `serve`: stderr и код выхода `64` до старта транспорта). Предупреждения идут отдельным списком `warnings` и в лог по `ConfigIssue.event`. При перезагрузке на лету невалидный файл не ломает агента: прежний снимок цел, итог `ConfigReloadOutcome.failed` (CFG-15) — [09-config-prompts-commands.md](09-config-prompts-commands.md).

## Расхождения с проектом

Это не дефекты документа, а места, где [проект](../../../../docs/architecture/proposals/agent-core/12-observability-and-errors.md) описывает больше, чем есть в коде:

| В проекте | В коде |
|---|---|
| события `turn.start`, `turn.end`, `llm.request.start`, `llm.request.end`, `llm.fallback`, `tool.start`, `tool.end`, `session.create`, `session.open`, `session.repair` | не пишутся; ход виден по событиям `AgentEvent` и по `TurnEnded` |
| `permission.request`, `permission.decision` | пишутся как `permission.asked`, `permission.decided` |
| протокольная трасса ACP, `acp.frame.in`, `acp.frame.out` | нет; из `acp.frame.*` есть только `acp.frame.bad`; ключи `logging.trace*` не применяются |
| универсальная редакция секретов (`redact.*`) | нет; действует только дисциплина вызывающего кода и `redactSecrets` для ошибок провайдера |
| `AgentError(retrying: true)` и `AgentError(cls: fallback)` | не создаются |

Если вы добавляете недостающее, это изменение поведения: нужен OpenSpec change, а не правка документа.

## Что запомнить

- Ядро пишет только в `Logger`; куда — решает хост; stdout не трогает.
- Логгер ничего не маскирует. Значения секретов в записи не попадают по соглашению, и это проверяется на ревью.
- Ожидаемый сбой — значение (`Result.Err`, событие), а не исключение. Исключение — для ошибки программиста и конфигурации.
- Ошибка модели доходит до клиента как JSON-RPC `-32603` с `data.codelab.errorClass` и `retryable`; ошибка инструмента — как результат вызова, который читает модель.
- Новое событие лога — имя `<область>.<действие>`, поля `snake_case`, никаких значений секретов; рецепт — в [11-extending.md](11-extending.md).

## Смотрите также

- [03-request-flow.md](03-request-flow.md) — путь `session/prompt`, встроенный режим.
- [04-turn-loop.md](04-turn-loop.md) — `AgentEvent`, `TurnEnded`, обработка ошибок цикла.
- [05-llm.md](05-llm.md) — провайдеры, декораторы повтора и запасных моделей.
- [algorithms/usage.md](algorithms/usage.md) — события `usage.ledger.*` и `acp.usage.*` в потоке учёта usage.
- [06-tools.md](06-tools.md) — исполнитель инструментов и окружение.
- [08-sessions-and-compaction.md](08-sessions-and-compaction.md) — сбой записи журнала и ремонт.
- [`docs/architecture/observability.md`](../../../../docs/architecture/observability.md), [`docs/architecture/error-handling.md`](../../../../docs/architecture/error-handling.md) — правила для клиентов и агента.
