# Устройство пакета

Глава описывает, из чего состоит `codelab_agent_acp`, как живёт одно соединение и какой обработчик отвечает на каждый метод ACP. Сквозной путь запроса до модели — в [главе ядра](../../codelab_agent_core/doc/03-request-flow.md); здесь внутренности пакета.

## Публичное API

Барель `lib/codelab_agent_acp.dart` экспортирует четыре типа. Всё остальное в `lib/src/` — внутренности. Тесты пакета импортируют их напрямую (`package:codelab_agent_acp/src/...`), хосты — нет.

| Тип | Что делает |
|---|---|
| `AcpAgentServer` | Принимает соединения. `serve(transport)` обслуживает один транспорт, пока он не закроется; `shutdown({grace})` отменяет ходы, закрывает сессии и транспорты |
| `AcpServerConfig` | Настройки хоста: `agentInfo`, `detachGrace`, `timeouts`, `localListing`, `localEnv`, `workspaceRoots`, `hostPaths` (стиль путей хоста: `HostPaths.windows` или `HostPaths.posix`, по умолчанию POSIX; хост передаёт тот же экземпляр, что окружению сессии) |
| `AcpTimeouts` | Таймауты запросов агента к клиенту |
| `WorkspaceRoot` | Разрешённый корень в формате путей ядра. `path` — нормализованный путь, `resolved` — путь после раскрытия ссылок |

Как хост создаёт сервер — [в README пакета](../README.md#как-использовать) и [в главе ядра о хостах](../../codelab_agent_core/doc/02-assembly-and-hosts.md). Конструктор проверяет согласованность: если профиль включил `fileListing`, нужен `localListing` или `localEnv`, который сам реализует `DirectoryListing`; иначе — `HostWiringException` с текстом `capability fileListing requires AcpServerConfig.localListing: ls and search have nowhere to go without it` (или `… requires the env from AcpServerConfig.localEnv to implement DirectoryListing: …`).

## Карта `lib/src/`

| Файл | Ответственность | Строк |
|---|---|---|
| `agent_server.dart` | `AcpAgentServer`, `AcpServerConfig`, `WorkspaceRoot`, закрытый `_Connection`: все обработчики методов | 1761 |
| `acp_timeouts.dart` | `AcpTimeouts`: таймауты запросов агента к клиенту | 26 |
| `session_bridge.dart` | `SessionBridge`: состояние одной ACP-сессии над `AgentSession` | 1486 |
| `event_projection.dart` | `projectEvent`, `projectionTable`, `turnResponse`: чистые функции без состояния | 604 |
| `replay.dart` | `replayUpdates`: история сессии для `session/load` | 163 |
| `acp_permission_gate.dart` | `AcpPermissionGate`: `PermissionGate` ядра поверх `session/request_permission` | 238 |
| `acp_client_env.dart` | `AcpClientExecutionEnv`: `ExecutionEnv` ядра поверх `fs/*` и `terminal/*`; `AcpClientBackgroundEnv` (порт `BackgroundShell`, фон в терминале клиента) и закрытый `_AcpTerminalProcess` | 866 |
| `session_paths.dart` | `SessionPaths`: исходящий путь сессии (путь ядра → путь хоста для клиента), буква диска `cwd` запроса | 97 |
| `config_options.dart` | режимы и `configOptions` сессии | 163 |
| `prompt_content.dart` | блоки `prompt` ACP в блоки ядра | 56 |
| `subagent_chain.dart` | цепочки `toolCallId` вызовов потомков, согласие клиента | 65 |
| `usage_accounting.dart` | расширение CodeLab `_codelab/session/usage` и `_codelab/session/usage/ledger` | 938 |
| `session_actions.dart` | имена методов `_codelab/session/rename`, `archive`, `delete`, согласие клиента `sessionActionsConsent` | 36 |
| `terminal_events.dart` | расширение CodeLab `terminalEvents`: имена `_codelab/terminal/output` и `exit`, `terminalEventsConsent`, `TerminalStreams` (реестр потоков соединения), `TerminalOutputStream` (приёмник одного потока) | 327 |
| `background_extension.dart` | расширение CodeLab `background`: имена `_codelab/background/output`, `exit`, `kill`, `backgroundConsent`, `backgroundLabel`, `withBackgroundMeta`, `BackgroundOutputSender` | 356 |
| `connection/inbound_router.dart` | `InboundRouter`: чтение кадров, ответы на запросы | 160 |
| `connection/outbound_queue.dart` | `OutboundQueue`: единая очередь исходящих кадров | 104 |
| `connection/pending_requests.dart` | `PendingRequests`: ожидание ответов клиента, учёт брошенных `terminal/create` | 130 |
| `connection/client_requests.dart` | `ClientRequests` (с реестром потоков `streams`), `ClientLink`, виды отказа клиента | 328 |
| `connection/acp_error.dart` | `AcpRequestError`: ошибка обработчика с кодом JSON-RPC | 41 |

Зависимости между файлами идут в одну сторону: `agent_server.dart` собирает всё остальное; мост использует проекцию, реплей и учёт usage; шлюз и окружение используют `ClientLink` и `ClientRequests` и ничего не знают о мосте, кроме функций, которые им передают (`announced`, `terminalShown`, `terminalCreated`, `waitForReconnect`).

## Одно соединение

`AcpAgentServer.serve(transport)` создаёт для транспорта закрытый объект `_Connection` и вызывает его `run`. Транспорт приходит от хоста: stdio, WebSocket или пара в памяти. Пакет сам транспорты не создаёт и не импортирует `dart:io`.

```mermaid
flowchart TD
  transport["AcpTransport"]
  router["InboundRouter"]
  conn["_Connection: обработчики методов"]
  queue["OutboundQueue"]
  pending["PendingRequests"]
  requests["ClientRequests"]
  bridge["SessionBridge"]
  gate["AcpPermissionGate"]
  env["AcpClientExecutionEnv / AcpClientBackgroundEnv"]
  transport -->|"входящие кадры"| router
  router -->|"запрос или уведомление"| conn
  router -->|"ответ клиента"| pending
  conn --> bridge
  bridge -->|"session/update"| queue
  conn -->|"ответы"| queue
  gate --> requests
  env --> requests
  requests -->|"запрос агента"| queue
  requests --> pending
  queue -->|"исходящие кадры"| transport
```

Что делает каждая часть:

- **`InboundRouter`** слушает `transport.inbound`. Запрос он выполняет в отдельной задаче (`_answer`) и сразу идёт читать следующий кадр: во время хода соединение должно принимать `session/cancel` и ответы клиента на запросы агента. Ответ клиента (`JsonRpcResponse`) уходит в `PendingRequests`; если id никто не ждёт (поздний или чужой ответ), пишется `acp.frame.bad {reason: unknown response id, id: …}`. Исключение — брошенный `terminal/create`: его поздний ответ освобождает терминал ([глава 3](03-projection-and-client-requests.md#поздний-ответ-на-terminalcreate)). Ошибка потока входящих кадров пишется как `acp.inbound.error` и соединение не закрывает. Задачи запросов хранятся в `_inFlight`; `drained` ждёт их все.
- **`OutboundQueue`** — единственная очередь исходящих кадров. Ответы, уведомления моста и запросы агента встают в одну очередь, поэтому порядок задаёт конструкция, а не дисциплина обработчиков. Один цикл `_drain` отправляет кадры по одному; сбой `transport.send` пишется как `acp.send.failed`, очередь не останавливает. У очереди есть необязательный `onSendFailed`, но `_Connection` его не задаёт (см. [«Заметки о коде»](05-extending-and-troubleshooting.md#заметки-о-коде)). Почему не цепочка `then`: реплей ставит тысячи кадров синхронно, а цепочка такой длины под `--chain-stack-traces` работала за O(N²) (комментарий к классу: 8000 кадров за 28,6 с вместо 12 мс; тест `outbound_queue_test.dart`).
- **`PendingRequests`** выдаёт id запросов агента вида `perm-1`, `fs-2`, `term-3` (префикс и общий счётчик соединения; строки не пересекаются с id клиента) и хранит ожидающих. `fail` прекращает ожидание и забывает id, `abandon` прекращает, но помнит id до позднего ответа: не больше 64 записей на соединение, при переполнении вытесняется самая старая. `failAll` при разрыве завершает всех ошибкой, очищает учёт брошенных и закрывает реестр: новый запрос в закрытое соединение сразу получает ошибку, а не ждёт таймаута. Тот же момент завершает сигнал `closed`: через `ClientRequests.disconnected` на него подписана фоновая задача в терминале клиента ([глава 2](02-session-bridge.md#фоновые-задачи-и-отсоединение)).
- **`ClientRequests`** ставит запрос агента в очередь, регистрирует ожидание, запускает таймер таймаута и ждёт ответ. `createTerminal` — единственный путь `terminal/create`: он освобождает терминал, если ответ пришёл после отмены или таймаута. Подробно — [глава 3](03-projection-and-client-requests.md#ожидание-ответа-клиента).
- **`SessionBridge`** держит состояние ACP-сессии; сервер хранит мосты в `_sessions` по `sessionId`, общем для всех соединений сервера. Подробно — [глава 2](02-session-bridge.md).

### Жизненный цикл

`_Connection.run`: `transport.start()`, затем `router.run()` — до конца входного потока. После этого `pending.failAll(ClientDisconnected)` будит всех ожидающих ответа клиента, а `AcpAgentServer._detach` отсоединяет сессии этого соединения от него (мост перестаёт слать кадры, ход получает окно `detachGrace`; [глава 2](02-session-bridge.md#отсоединение-и-переподключение)).

Потом `serve` вызывает `close`: ждёт ответы на уже принятые запросы (`router.drained`), отправку очереди (`outbound.idle`) и закрывает транспорт. Поэтому `echo '{…}' | codelab-agent serve --stdio` успевает ответить после EOF stdin. Повторный `close` — та же операция (`_closing`), потому что его вызывают и `serve`, и `shutdown`.

`shutdown({grace})` ставит флаг `_shuttingDown` (новые запросы получают `-32603 shutting down`), отменяет ходы всех мостов, ждёт их `idle` не дольше `grace` (по умолчанию 5 с), закрывает мосты и затем соединения. Сбой закрытия одной сессии или соединения не мешает закрыть остальные; первую ошибку `shutdown` бросает в конце, поэтому хост вызывает `runtime.dispose()` и после ошибки.

## Какой обработчик отвечает на метод

Метод выбирает `_Connection._onRequest` (`agent_server.dart`). Сначала проверяется остановка сервера, затем — `initialize`, затем правило «любой `session/*` до `initialize` — `-32600 initialize required`». Уведомления (`_onNotification`) разбирают только `session/cancel`; остальные пишутся как `acp.notification.unknown {method}` и игнорируются.

| Метод ACP | Обработчик | Что вызывает в ядре |
|---|---|---|
| `initialize` | `_initialize` | ничего сессионного: читает план профиля (`BuiltAgentCore.plan.profile`) и геттер `AgentRuntime.subagents` |
| `session/new` | `_sessionNew` | `_checkCwd`, `_mapMcpServers`, `_wire`, затем `AgentRuntime.createSession(SessionSpec)`; `SessionBridge.attach`; после ответа — `available_commands_update` |
| `session/load` | `_sessionLoad` | открытая сессия: `SessionBridge.reattach` и `AgentSession.setMcpServers`; закрытая: `AgentRuntime.loadSession(id, ports, cwd:, mcpServers:, admitJournalCwd:)` и `SessionBridge.seedUsage`; затем `replayInto`; после ответа — снимок usage и `resume` |
| `session/list` | `_sessionList` | `AgentRuntime.listSessions(cwd:, cursor:)` |
| `session/prompt` | `_sessionPrompt` | `promptContent`, `SessionBridge.prompt` → `AgentSession.prompt(content, cancel:)` |
| `session/cancel` (уведомление) | `_onNotification` → `_cancel` | `SessionBridge.cancel` → `AgentSession.cancel()` |
| `_codelab/terminal/output`, `_codelab/terminal/exit` (уведомления) | `_onNotification` | `ClientRequests.streams.deliver` → `TerminalOutputStream` фоновой задачи ([глава 3](03-projection-and-client-requests.md#расширение-terminalevents-поток-вывода-терминала-клиента)) |
| `session/cancel` (пришёл запросом) | `_cancelRequest` | то же, затем ответ `null` |
| `session/set_mode` | `_setMode` | `SessionBridge.setMode` → `AgentSession.setMode` |
| `session/set_config_option` | `_setConfigOption` | `setMode`, `setModel`, `setEffort` или `setAgent` моста — по `configId` |
| `_codelab/session/usage/ledger` | `_usageLedger` | `SessionBridge.usageLedgerResult` → `AgentSession.usageLedger(rebuild:)` |
| `_codelab/background/kill` | `_backgroundKill` | `SessionBridge.stopBackgroundJob` → `SessionBackgroundJobs.stopByUser` (`JobKillReason.user`) |
| `_codelab/session/rename`, `_codelab/session/archive`, `_codelab/session/delete` | `_sessionAction` | `AgentRuntime.renameSession` / `archiveSession` / `deleteSession` по id, без моста сессии; после `delete` — `SessionBridge.release` |
| любой другой | — | `-32601 Method not found: <метод>` |

Ответ обработчика — `Reply(result, after:)`. `result` уже закодирован кодеком метода (`acp.acpSessionNew.encodeResult(…)`). `after` — действие, которое маршрутизатор выполняет сразу после постановки ответа в очередь. Оно нужно там, где уведомления обязаны идти после ответа: `available_commands_update` после `session/new` (до ответа клиент не знает `sessionId`, ACP-8) и снимок usage с возобновлением хода после `session/load`.

Параметры любого метода декодирует `acp.<метод>.decodeParams`. Если кодек отверг параметры (`JsonRpcProtocolException`), маршрутизатор отвечает `-32602 Invalid params: <причина>`.

Если хост задал `AcpServerConfig.workspaceRoots`, ему нужны непустой список корней и фабрика `localEnv`, которая возвращает окружение с `PathResolver`. Нарушение этих условий при создании сервера даёт `HostWiringException`. При `workspaceRoots: null` сервер не ограничивает выбор папки корнями.

### `session/new` по шагам

1. `_checkCwd`: `cwd` запроса переводится в путь ядра через `AcpServerConfig.hostPaths` (`HostPaths.toCore`) до любого обращения к диску. На POSIX-хосте путь абсолютный, если начинается с `/`; на Windows-хосте принимается `C:\proj` и отклоняются UNC, `\?\…`, `C:proj`, `\proj` и сегменты, которые Win32 читает иначе. Дальше пакет работает с путём ядра: в рантайм, в `localEnv`/`localListing` и в проверку каталога уходит он, а не строка клиента. При локальном листинге (`localEnv`, иначе `localListing`) каталог должен существовать. Если окружение умеет `realpath` (`PathResolver`), проверяется разрешённый путь: рабочая папка может быть ссылкой (`/tmp` на macOS). Если корни не заданы, `realpath` не удался, а `stat` каталога прошёл (junction на UNC), сессия не открывается: `-32602 cwd is not supported: cannot resolve real path`. Без листинга (WebSocket) проверить каталог нечем: в ACP нет `stat`. Шаг запоминает и букву диска `cwd` запроса (`SessionPaths.letterOf`): исходящие пути сессии идут с этой буквой в её регистре ([глава 3](03-projection-and-client-requests.md#пути-для-клиента)).
2. `_mapMcpServers`: серверы запроса в `McpServerConfig`. Транспорт `sse` и неизвестный `type` пропускаются, `http` с неразбираемым адресом — тоже; в лог идёт `mcp.server.skipped {session_id, server, transport, reason}` (имена обрезаны до 64 рун). Остальные правила (возможность `mcp`, дубликаты имён) применяет ядро.
3. `_wire(cwd)` создаёт `ClientLink`, `SessionBridge`, окружение и шлюз сессии ([глава 3](03-projection-and-client-requests.md#что-получает-ядро-при-создании-сессии)).
4. `createSession`. Ошибка конфигурации папки (`ProjectConfigException`) — `-32603` с `data.codelab.reason: "projectConfigInvalid"`, в лог `acp.session.project_config_invalid {cwd, issues}` (только число проблем: тексты могут содержать секреты).
5. `wiring.link.sessionId = id`, `bridge.attach(session)`, регистрация в `_sessions`; ответ — `sessionId`, `modes`, `configOptions`.

## `initialize` и возможности агента

`_initialize` отвечает один раз за соединение; повторный вызов — `-32600 already initialized`. Если в параметрах нет `clientCapabilities`, пишется `acp.client_capabilities.absent` (иначе пропажа инструментов выглядит как поведение модели). Возможности клиента сохраняются в `_client`; позже их читают окружение (`fs.readTextFile`, `fs.writeTextFile`, `terminal`) и мост (согласия на расширения).

Фактический ответ на `initialize` с `clientCapabilities._meta.codelab: {}` (сценарная модель, `codelab-agent serve --stdio --llm-script`; кадр целиком получен запуском):

```json
{"jsonrpc":"2.0","id":2,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":false,"mcpCapabilities":{"http":true,"sse":false},"promptCapabilities":{"audio":false,"embeddedContext":true,"image":true},"sessionCapabilities":{},"_meta":{"codelab":{"subagents":{"version":1,"maxDepth":3},"subagentToolCalls":{"version":1},"tasks":{"version":1},"usage":{"version":1},"usageLedger":{"version":1}}}},"agentInfo":{"name":"codelab-agent","version":"0.1.0","title":"CodeLab Agent"},"authMethods":[]}}
```

Откуда каждое поле (`agent_server.dart`, `_initialize`):

| Поле | Источник |
|---|---|
| `protocolVersion` | всегда `1` |
| `loadSession`, `sessionCapabilities.list` | `core.plan.profile.isOn(HostCapability.sessionPersistence)`; на сценарии выключено |
| `promptCapabilities` | `image` и `embeddedContext` — всегда `true`; `audio` — `false` (блок `audio` в `prompt` даёт `-32602 audio content is not supported`) |
| `mcpCapabilities.http` | в плане профиля возможность `mcp` допускает транспорт `http`; `sse` не объявляется никогда |
| `agentInfo` | `AcpServerConfig.agentInfo` |
| `authMethods` | пусто: методов аутентификации у агента нет, `authenticate` получает `-32601` (`robustness/bad_frames_test.dart`) |
| `_meta.codelab` | см. ниже |

Блок `_meta.codelab` (`_codelabExtensions`) уходит, только если клиент прислал объект `clientCapabilities._meta.codelab` (пусть пустой): сторонний клиент получает ровно поля стандарта (ACP-2). В блоке: `tasks`, `usage` и `usageLedger` — всегда; `sessionActions` — только если клиент объявил его с `version: 1` и у агента включено `sessionPersistence`; `background` — только если клиент объявил его с `version: 1`; `terminalEvents` — только если клиент объявил `terminal: true` и ключ с `version: 1`; `subagents` (с `maxDepth`) и `subagentToolCalls` — только если ядро включило субагентов (`AgentRuntime.subagents != null`). Геттер читается в момент `initialize`, поэтому перезагрузка конфигурации меняет блок для следующих соединений.

Согласие клиента — отдельное правило. `codelabKeyAgreed(meta, key)` (`usage_accounting.dart`) считает ключ согласованным, только если значение — объект с целым `version: 1`; `2`, `'1'`, `1.5` и не-объект — согласия нет. Мост читает согласие из `ClientLink.capabilities` в момент каждого события, а не при создании: после переподключения объявление клиента может смениться. Какие ключи согласованы, видно в логе `acp.extensions.negotiated {keys: […]}` (уровень debug; проверяются `subagents`, `subagentToolCalls`, `tasks`, `usage`, `sessionActions`, `background`, `terminalEvents`).

## Остальные методы

При заданных корнях `session/new` и `session/load` проверяют папку запроса даже перед повторной привязкой. До обращения к диску нормализованный `cwd` должен лежать внутри `path` или `resolved` одного из корней. Затем сервер проверяет, что `realpath` вернул путь к каталогу внутри одного из `resolved`. Ошибка раскрытия пути даёт `-32602 cwd does not exist: <cwd>`. При выходе за корни клиент получает `-32602` с `data.codelab.reason` равным `cwdOutsideWorkspaceRoots`, без списка корней.

**`session/load`** различает два случая. Сессия уже открыта в сервере (`_sessions[id]`): если ход идёт и соединение не отсоединено — `-32602 the session is busy in another connection` с `data.codelab.reason: "sessionBusy"`; иначе мост переходит к новому владельцу (`reattach`), а набор MCP-серверов заменяется (`setMcpServers`; сбой пишется `mcp.servers.replace_failed`, `session/load` не падает). Сессия закрыта: `AgentRuntime.loadSession`, неизвестный id — `-32002 Session not found: <id>`. Дальше общая часть: `replayInto` ставит кадры истории, ответ несёт `modes` и `configOptions`, а в `after` уходят снимок usage (`sendLoadSnapshot`) и, при переподключении идущего хода, `resume`. Идущий ход и чужая сессия не достаются соединению, которое закрылось до `reattach` (`acp.session.load_abandoned`); если реплей упал, мост снова ждёт переподключения (`loadFailed`). Подробно — [глава 2](02-session-bridge.md#реплей-при-sessionload).

Если сервер открывает журнал при заданных корнях, он передаёт ядру `admitJournalCwd` и проверяет также исходную папку через `SessionStore.readHeader` до открытия и ремонта журнала. Если `realpath` вернул `notFound`, достаточно проверки самого пути. Любая другая ошибка раскрытия или выход за корни даёт `cwdOutsideWorkspaceRoots` до реплея.

**`session/list`**: `cwd` (если задан) — абсолютный путь, `cursor` — как выдало хранилище; неверный курсор — `-32602 invalid cursor`. Ответ — `SessionInfo` с `sessionId`, `cwd`, `title`, `updatedAt` и `nextCursor`; клиенту с согласием `sessionActions` каждый элемент несёт ещё `_meta.codelab.archived` (булево), остальным ответ прежний. Метод не проверяет `sessionCapabilities.list`: без хранилища (как на сценарии) он отвечает `{"sessions":[]}`. При заданных корнях сервер фильтрует каждую страницу по пути без обращения к файловой системе. Курсор хранилища сохраняется. Даже после пустой страницы запрашивайте следующую, если ответ содержит `nextCursor`.

**`session/prompt`**: `promptContent` переводит блоки ACP в блоки ядра (`prompt_content.dart`): `text` и `image` — как есть, встроенный текстовый ресурс — `<resource uri="…">текст</resource>`, бинарный — пометка `Binary resource <uri>, <N> bytes, not passed`, ссылка — `Resource link <uri> (<name>)`. Пустой список — `-32602 prompt must not be empty`; `audio` — `-32602`. Если ход уже идёт, ответ `-32602 a turn is already running` с `data.codelab.reason: "turnActive"` и запись `acp.prompt.rejected`. Дальше — `SessionBridge.prompt`.

**`session/set_config_option`**: сначала мост сессии (неизвестный id — `-32002`), затем ветка по `configId`:

| `configId` | Условие | Вызов |
|---|---|---|
| `mode` | значение разбирает `ModeId.tryParse` (с синонимами) | `bridge.setMode` |
| `model` | значение — id модели из `session.models.models` | `bridge.setModel` |
| `effort` | у текущей модели `supportsReasoning`; значение — `low`, `medium` или `high` | `bridge.setEffort` |
| `agent` | значение — имя из `session.agents` или `default`, если определения есть | `bridge.setAgent` |

Ответ — полный список `configOptions` после смены. Недопустимое значение `model` или `agent` — `-32602 unknown value: <значение>`; неизвестный `configId` (включая `effort` у модели без рассуждения) — `-32602 unknown config option: <configId>`; неизвестный режим — `-32602 unknown mode: <значение>`. `config_option_update` в ответ на запрос клиента не дублируется (ACP-11, [глава 2](02-session-bridge.md#смена-настроек-без-дубля-config_option_update)). Опции строит `sessionConfigOptions` ([`config_options.dart`](../lib/src/config_options.dart)) в порядке `mode`, `model`, `effort`, `agent`; режимов пять (`modeInfos`: `plan`, `ask`, `standard`, `accept-edits`, `bypass`).

**`_codelab/session/rename`, `_codelab/session/archive`, `_codelab/session/delete`** — расширения CodeLab «действия над сессией» (change `add-session-management-actions`, D2, D3, D5). Параметры — сырой объект: `{sessionId, cwd, title}`, `{sessionId, cwd, archived}`, `{sessionId, cwd}`. Метод существует, только если клиент объявил `clientCapabilities._meta.codelab.sessionActions` с целым `version: 1` и у агента включено `sessionPersistence`; тогда агент эхом отвечает `agentCapabilities._meta.codelab.sessionActions: {version: 1}`. Иначе (в том числе до `initialize`) — `-32601`. Сессия ищется по `sessionId`, мост сессии не нужен. Без корней достаточно абсолютного пути `cwd`. С заданными `workspaceRoots` сервер проверяет папку запроса, а ядро перед каждым действием передаёт в `admitJournalCwd` исходную папку журнала, даже для открытой сессии. Выход любой из папок за корни даёт `-32602` с причиной `cwdOutsideWorkspaceRoots` до изменения журнала и закрытия сессии. Успех всех трёх — пустой результат; `delete` неизвестной сессии тоже успех. Ошибки: не строка, не ULID, не абсолютный `cwd`, пустой `title`, не булево `archived` — `-32602`; нет сессии у `rename`/`archive` — `-32002`; `delete` занятой сессии — `-32602` с `data.codelab.reason: "sessionBusy"`; отказ хранилища — `-32603 Internal error`. После `delete` мост сессии снимается с реестра сервера, иначе `session/load` переподключился бы к удалённой сессии.

**`_codelab/session/usage/ledger`** — расширение CodeLab (имя с `_`, `15-Extensibility.md`): запрос журнала usage сессии. Параметры `sessionId` (строка) и необязательный `rebuild` (булево) проверяются вручную, потому что кодека в протоколе нет. Сбой построения — `-32603 usage ledger failed` с `data.codelab.reason: "usageLedgerFailed"` и записью `acp.usage.ledger_failed`.

**`_codelab/background/kill`** — расширение CodeLab «вывод и остановка фоновых задач» (change `stream-background-job-output`, D13, D14). Параметры — сырой объект `{sessionId, jobId}`; ответ `{state}` (имя состояния задачи на проводе). Полное описание — [глава 3](03-projection-and-client-requests.md#расширение-background-вывод-и-остановка-фоновых-задач).

## Коды ошибок JSON-RPC

Обработчик бросает `AcpRequestError(code, message, data:)`; `InboundRouter._answer` превращает его в ответ. Свои коды в диапазоне `-32000…-32099` пакет не вводит: причину уточняет `data.codelab.reason`. Константы кодов — в `codelab_acp_protocol` (`json_rpc/protocol_error.dart`).

| Код | Когда | Текст и `data` из кода |
|---|---|---|
| `-32700`, `-32600` (кадр) | неразбираемый JSON, не JSON-RPC 2.0: отвечает серверный транспорт, а не пакет | `codelab_acp_transports`, `io/server_frames.dart`; ни одна из этих ошибок не закрывает соединение (ACP-4) |
| `-32600` | `session/*` до `initialize` | `initialize required` |
| `-32600` | повторный `initialize` | `already initialized` |
| `-32601` | неизвестный метод запроса, в том числе `authenticate` | `Method not found: <метод>` |
| `-32602` | параметры не декодируются | `Invalid params: <причина кодека>` |
| `-32602` | относительный `cwd`, пустой промпт, `audio`, неизвестный режим или значение опции, неверный курсор | тексты — в таблицах выше |
| `-32602` | ход уже идёт | `a turn is already running`, `data.codelab.reason: "turnActive"` |
| `-32602` | сессия занята другим соединением | `the session is busy in another connection`, `reason: "sessionBusy"` |
| `-32601` | `_codelab/background/kill` без согласия клиента на `background` | `Method not found: _codelab/background/kill` |
| `-32602` | `_codelab/background/kill`: `sessionId` или `jobId` не строка; `jobId` не из задач сессии | `sessionId must be a string`, `jobId must be a string`; `unknown background job` с `data.codelab.reason: "unknownJob"` |
| `-32602` | `_codelab/session/delete` занятой сессии | `the session is busy: cancel the turn first`, `reason: "sessionBusy"` |
| `-32602` | `cwd` не существует (при локальном листинге) | `cwd does not exist: <путь>` |
| `-32602` | `cwd` не переводится в путь ядра на этом хосте | `cwd is not supported: UNC and device paths` или `cwd is not supported: invalid Windows path segment`; не абсолютный путь — `cwd must be an absolute path`; событие `acp.cwd.rejected` |
| `-32602` | `cwd` существует, но `realpath` не удался | `cwd is not supported: cannot resolve real path`, событие `acp.cwd.rejected` с `reason: realpath` |
| `-32002` | неизвестный `sessionId` (для `_codelab/background/kill` — и сессия другого соединения); сессию удалили, пока `session/prompt` ждал начала хода | `Session not found: <id>` |
| `-32603` | сервер останавливается | `shutting down` |
| `-32603` | ход завершился причиной `failed` | `Turn failed: <сообщение>`, `data.codelab: {errorClass, message, retryable}` |
| `-32603` | ошибка конфигурации папки | сообщение `ProjectConfigException`, `reason: "projectConfigInvalid"` |
| `-32603` | сбой журнала usage | `usage ledger failed`, `reason: "usageLedgerFailed"` |
| `-32603` | любое другое исключение обработчика | `Internal error`, без `data`; детали в логе `acp.handler.failed {method}` со стеком |

Реальные ответы (сценарная модель, `serve --stdio`):

```text
{"jsonrpc":"2.0","id":1,"error":{"code":-32600,"message":"initialize required"}}
{"jsonrpc":"2.0","id":3,"error":{"code":-32600,"message":"already initialized"}}
{"jsonrpc":"2.0","id":4,"error":{"code":-32601,"message":"Method not found: foo/bar"}}
{"jsonrpc":"2.0","id":5,"error":{"code":-32602,"message":"cwd must be an absolute path"}}
{"jsonrpc":"2.0","id":6,"error":{"code":-32002,"message":"Session not found: nope"}}
{"jsonrpc":"2.0","id":8,"error":{"code":-32602,"message":"prompt must not be empty"}}
{"jsonrpc":"2.0","id":10,"error":{"code":-32602,"message":"unknown mode: nope"}}
```

Запросы агента к клиенту (`fs/*`, `terminal/*`, `session/request_permission`) тоже получают ошибки, но другие: это не коды сервера, а отказы клиента; их разбирает [глава 3](03-projection-and-client-requests.md#отказы-и-таймауты).

## Нормы и спецификации

| Что | Где |
|---|---|
| соединение, методы, проекция, реплей, отсоединение | [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md) |
| отмена хода | [`agent-cancellation`](../../../../openspec/specs/agent-cancellation/spec.md) |
| локальное окружение встроенного агента | [`embedded-agent`](../../../../openspec/specs/embedded-agent/spec.md) |
| правила пакета: границы, расширения только через OpenSpec | [`AGENTS.md`](../AGENTS.md) |
| граница ACP в клиентах и агентах | [`docs/architecture/acp-boundary.md`](../../../../docs/architecture/acp-boundary.md) |

Дальше: [мост сессии](02-session-bridge.md).
