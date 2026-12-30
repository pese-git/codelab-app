# 13. ACP-адаптер

> Часть [архитектуры ядра агента CodeLab](../agent-core-architecture.md). Status: Accepted. Общие соглашения, термины и порядок чтения — в оглавлении.

← [12. Наблюдаемость и модель ошибок](12-observability-and-errors.md) · [Оглавление ядра](../agent-core-architecture.md) · [14. Формат golden ACP-фикстур](14-golden-fixtures.md) →

## 13.1. Назначение

`codelab_agent_acp` — проекция `AgentRuntime` в ACP. Адаптер принимает JSON-RPC-кадры через
`AcpTransport`, декодирует их моделями `codelab_acp_protocol`, вызывает API ядра и проецирует
`AgentEvent` в `session/update`. Методы, поля и значения перечислений берутся только из
`codelab_acp_protocol` и `docs/protocols/acp/protocol/`. Всё сверх них — поля `_meta.codelab.*` или методы
`_codelab/*`; каждое расширение вводится OpenSpec change (`AGENTS.md` §3.4) и перечислено в
§13.12.

```dart
final class AcpAgentServer {
  AcpAgentServer({required BuiltAgentCore core, required AcpServerConfig config,
                  required Logger logger, required Clock clock});   // профиль — из core.plan
  /// Обслуживает одно соединение до его закрытия. Можно вызывать для нескольких транспортов.
  Future<void> serve(AcpTransport transport);
  /// Безопасное завершение: §13.10.
  Future<void> shutdown({Duration grace = const Duration(seconds: 5)});
}
final class AcpServerConfig {
  final Implementation agentInfo; final Duration detachGrace;   // по умолчанию 30 с; бинарь MVP — 0 (§13.10)
  final AcpTimeouts timeouts;
  final ExecutionEnv Function(String cwd)? localListing;        // §10.4: stdio без --local-exec
  final ExecutionEnv Function(String cwd)? localEnv;            // §10.4: embedded-* или --local-exec
  final List<WorkspaceRoot>? workspaceRoots;                   // add-agent-remote-exec, D2
  final bool shellThroughClient;                                // только с localEnv; по умолчанию false
  final bool Function(String cwd)? requireLocalShell;           // песочница записи обязательна для cwd
  final HostPaths hostPaths;                                    // стиль путей хоста, по умолчанию posix
}
```

**Корни хоста** (`add-agent-remote-exec`, D2, D5). В целевой сборке бинаря (§15.6)
`--local-exec` на обоих транспортах задаёт `localEnv` и `workspaceRoots`, выключает
`shellThroughClient` и не передаёт `localListing`. Каждый `WorkspaceRoot` хранит
нормализованный путь `path` и раскрытый путь `resolved` в представлении ядра.
При `workspaceRoots: null` ограничение корнями не применяется. Пустой список,
отсутствие `localEnv` при заданных корнях или отсутствие `PathResolver` у
`localEnv('/')` при заданных корнях дают `HostWiringException`.

Для `session/new` и `session/load`, включая повторную привязку, сервер проверяет
абсолютный `cwd`. При заданных корнях нормализованный путь должен лежать в одном из
`path` или `resolved`. До прохождения этой проверки нет обращений к ФС. Затем
сервер раскрывает путь через `realpath`, проверяет, что это каталог, и сверяет его
с корнями `resolved`. Ошибка раскрытия или отсутствие каталога дают `-32602`
(`cwd does not exist: <cwd>`). Выход за корни даёт `-32602` с
`data.codelab.reason: "cwdOutsideWorkspaceRoots"` без списка корней.

`localEnv` также задаёт хост встроенного агента (профили `embedded-*`, этап 7). Если поле задано, env
сессии — `localEnv(cwd)`: файлы, команды и листинг исполняет хост, а `fs/*` и `terminal/*`
клиенту не отправляются, даже если клиент объявил `fs` и `terminal` (исключение для команд —
`shellThroughClient`, ниже). Возможности клиента в ACP
разрешают агенту вызывать его методы, но не обязывают к этому (`09-File System.md`,
`10-Terminal.md`), поэтому ответ `initialize` не меняется. Gate остаётся `AcpPermissionGate`:
одобрение спрашивается у клиента `session/request_permission`, containment даёт `BoundedEnv`
ядра по `cwd` сессии (ENV-2). Без `localEnv` файлы и команды идут через клиента
(`AcpClientExecutionEnv`, §13.9), а листинг — через `localListing`. Решение и альтернативы —
design.md change `add-embedded-agent-mode`, D4.

**Shell через клиента при локальных файлах** (change `show-embedded-exec-output`, D2, D10, D12, D13).
`shellThroughClient: true` действует только вместе с `localEnv`; без него конструктор сервера
бросает `HostWiringException`. При `session/new` и `session/load` не открытой сессии сервер
выбирает исполнение команд, первое сработавшее правило решает:

| # | Условие | Env сессии | `acp.session.execution` |
|---|---|---|---|
| 1 | `requireLocalShell(cwd)` вернула `true` (путь ядра) | `localEnv(cwd)` | `{exec: local, reason: sandbox_required}` |
| 2 | хост Windows (`hostPaths.isWindows`) | `localEnv(cwd)` | `{exec: local, reason: host_shell_unsupported}` |
| 3 | клиент не объявил `terminal` | `localEnv(cwd)` | `{exec: local, reason: client_no_terminal}` |
| 4 | иначе | `ClientShellOverlayEnv(local: localEnv(cwd), shell: AcpClientBackgroundEnv)` | `{exec: client}` |

Правило 2 стоит раньше правила 3: `terminal/create` несёт `command: "/bin/sh"`, а оболочки по
стилю хоста у env клиента нет, поэтому на Windows команды остаются локальными (`cmd /d /s /c`)
при любом клиенте. Стиль берётся из `hostPaths`, а не из `Platform`.

`ClientShellOverlayEnv` — закрытый класс пакета по образцу `ListingOverlayEnv`: `Shell.exec` и
`BackgroundShell.spawn` — от env клиента, файлы, листинг, `realpath` и бинарные файлы — от
локального; возможности переносятся по `is` от того env, который их реализует. `ExecSandboxShell`
обёртка не переносит. При правиле 4 `SessionHostPorts.execOnHost` — `false`: клиент ограничивает
`cwd` `terminal/create` рабочей папкой, поэтому `exec` с `cwd` в каталоге навыка отклоняется
инструментом до запроса клиенту; при правилах 1–3 — `true`, как у `localEnv` без флага.

По D10 `add-agent-remote-exec` сервер пишет одно событие
`acp.session.execution {session_id, exec, listing, reason?}` при создании моста
через `session/new` или `session/load`. При `reattach` записи нет. Без `localEnv`
и с `ClientShellOverlayEnv` сторона команд — `client`, в остальных случаях — `local`.
При `localEnv` или `localListing` поле `listing` равно `local`, иначе `none`.
Поле `reason` есть только для правил 1–3 выше. До задачи 4.2 событие пишется только
при `shellThroughClient: true` без `listing`. Решение принимается при
открытии сессии; перезагрузка конфигурации открытую сессию не переключает. `requireLocalShell`
задаёт хост; `codelab_embedded` её пока не задаёт (ключа `permissions.exec_sandbox` нет до
change `add-exec-os-write-sandbox`), и правило 1 не срабатывает.

Сырые кадры разбирает транспорт: порт `AcpTransport` отдаёт `JsonRpcMessage`, поэтому ответы
`-32700` и `-32600` на неразбираемый JSON или кадр не JSON-RPC 2.0 даёт серверный транспорт
(`StdioServerAcpTransport`, `WebSocketServerAcpTransport`), а сервер — на всё, что пришло
сообщением (§13.10).

Внутри соединения есть три компонента:

| Компонент | Ответственность |
|---|---|
| `InboundRouter` | читает `transport.inbound`, валидирует кадр, маршрутизирует запросы к обработчикам, ответы — к `PendingRequests`; плохой кадр не прерывает чтение (ACP-4) |
| `OutboundQueue` | единая очередь исходящих кадров соединения: уведомления и ответы уходят строго в порядке постановки; ответ на `session/prompt` ставится после последнего `session/update` хода (ACP-3) |
| `PendingRequests` | исходящие запросы агента к клиенту (`fs/*`, `terminal/*`, `session/request_permission`): id, таймаут, `Completer`, `CancelToken` |

Обработчик `session/prompt` не блокирует чтение: ход идёт в фоне, а ответ ставится в
`OutboundQueue` по `TurnEnded`. Поэтому во время хода соединение принимает `session/cancel`,
ответы на запросы разрешений и запросы других сессий.

## 13.2. `initialize`

Запрос клиента (пример codelab-app):

```json
{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":true,"writeTextFile":true},"terminal":true},"clientInfo":{"name":"codelab-app","version":"0.4.0"}}}
```

Ответ агента — **ровно эти** поля и значения (исключение после MVP — поля `_meta` расширений, ниже):

```json
{"jsonrpc":"2.0","id":0,"result":{"protocolVersion":1,"agentCapabilities":{"loadSession":true,"promptCapabilities":{"image":true,"audio":false,"embeddedContext":true},"mcpCapabilities":{"http":true,"sse":false},"sessionCapabilities":{"list":{}}},"agentInfo":{"name":"codelab-agent","title":"CodeLab Agent","version":"0.1.0"},"authMethods":[]}}
```

| Поле | Значение | Почему |
|---|---|---|
| `protocolVersion` | `1` | единственная поддерживаемая версия; клиент прислал больше — отвечаем `1`, меньше `1` — тоже `1` (клиент решает, закрывать ли соединение) |
| `loadSession` | `true` | журнал и реплей (§8, §13.5); в профиле без `sessionPersistence` — `false` |
| `promptCapabilities.image` | `true` | картинки хранятся в транскрипте; для модели без `image` адаптер провайдера ставит плейсхолдер (§2.5) |
| `promptCapabilities.audio` | `false` | аудио ни один адаптер провайдера MVP не передаёт |
| `promptCapabilities.embeddedContext` | `true` | `resource` с `text` превращается в текстовый блок с путём (§13.4) |
| `mcpCapabilities.http` | `true`, если в `plan.profile` capability `mcp` — `CapabilityTransport` с `http` (профили `agent-serve` по `--stdio` или с `--local-exec`, `embedded-cli`); иначе `false` — в том числе у `serve --ws` без `--local-exec`, где capability `mcp` выключена (§13.15) | MCP-клиент (change `add-agent-mcp-client`, D11) подключает streamable HTTP. Флага stdio в ACP нет: stdio обязателен для любого агента (`03-Session Setup.md`), поэтому профиль без stdio — отклонение §13.15. Ожидаемый кадр `acp/initialize-capabilities` ссылается на `02-Initialization.md#mcp-capabilities` |
| `mcpCapabilities.sse` | `false` | транспорт SSE устарел в MCP; клиент MVP умеет stdio и streamable HTTP |
| `sessionCapabilities.list` | `{}` | `session/list` (§13.5); без `sessionPersistence` — поле `list` отсутствует, `sessionCapabilities` — `{}` |
| `authMethods` | `[]`; после MVP при `services.login != null` — по методу `codelab-login-<id>` на провайдер с входом по подписке (§17.10.6) | аутентификации на уровне ACP нет (§13.3) |

После MVP `agentCapabilities._meta.codelab` объявляет расширения, введённые через OpenSpec
(§13.12). Схема объявления (change `add-subagents-and-tasks`, §17.3.7): блок отправляется, только
если клиент объявил `clientCapabilities._meta.codelab` (объект, возможно пустой); значение каждого
ключа — объект с целым `version`; нет ключа — нет расширения; неизвестные ключи игнорируются.
Change `add-subagents-and-tasks` объявляет `subagents: {"version": 1, "maxDepth": <n>}` (при
`subagents.enabled`; `enabled` и `max_depth` — из применённого конфига в момент
`initialize` через геттер `AgentRuntime.subagents`, D37 change), `subagentToolCalls: {"version": 1}` (при том же условии:
агент проецирует вызовы потомков; design.md change, D36, Т12) и
`tasks: {"version": 1}` (§17.16.5). Change `add-usage-extension` добавляет `usage: {"version": 1}` — всегда, когда агент
отвечает блоком; уведомление `_codelab/session/usage` получает только соединение, объявившее
`clientCapabilities._meta.codelab.usage` с `version`, равным целому JSON-числу `1` (правило согласования D9; §13.12). Change `add-usage-ledger` добавляет `usageLedger: {"version": 1}` — тоже всегда, когда агент отвечает блоком: агент принимает запрос `_codelab/session/usage/ledger` (§13.12); клиент этот ключ не объявляет. Change `add-session-management-actions` добавляет `sessionActions: {"version": 1}` — объявляется, **только если** клиент объявил `clientCapabilities._meta.codelab.sessionActions` с `version`, равным целому JSON-числу `1` (строгое сравнение по правилу D9: не `1.0`, не `"1"`), **и** у агента включён `sessionPersistence` (без него нет `list`/`loadSession` — by-id действовать не над чем, D3/D17); одно согласование покрывает весь набор by-id методов `_codelab/session/rename`, `_codelab/session/archive` и `_codelab/session/delete`, а также признак `archived` в `session/list`/`session_info_update` (§13.12). Дальше: `subagentBoard` (§17.3.7), `subagentWake` — агент поддерживает пробуждение
(§17.3.8), `sessionTree: {"version": 1}` — методы `_codelab/session/*`
(§17.6.10), `steering: {"maxBytes", "maxPending"}` — метод `_codelab/session/steer`, только при
`steering.enabled` (§17.7.2.2), `jobs: {"version": 1}` — методы `_codelab/jobs/*` (§17.9.11), `sessionSearch: {"version": 1, "maxLimit": 50, "scopes": ["cwd", "all"]}` — метод `_codelab/session/search`, только при `sessions.search.enabled` и `sessionPersistence`; `"all"` — только при `sessions.search.allow_all` (§17.6.17). Это единственное исключение из правила «ровно эти поля»:
стандартные поля и их значения не меняются, а клиент без поддержки `_meta` игнорирует.

Алгоритм:

1. Повторный `initialize` в том же соединении → `-32600` «already initialized».
2. Любой метод `session/*` до `initialize` → `-32600` «initialize required».
3. `clientCapabilities` сохраняются **на соединение**; сессии, созданные в нём, получают
   `AcpClientExecutionEnv` с возможностями из них (§13.9). Отсутствие поля логируется
   `acp.client_capabilities.absent` — иначе пропажа инструментов выглядит как поведение модели.
   Если хост передал серверу `localListing` (бинарь по stdio, §10.4), env сессии —
   `ListingOverlayEnv(AcpClientExecutionEnv, localListing(cwd))`: `listDir` — локальная ФС под тем
   же `BoundedEnv`, чтение, запись и `exec` — через клиента.
   После MVP вместе с ними на соединение сохраняется `clientCapabilities._meta.codelab.ask`
   (`{"version": 1}`): клиент показывает вопросы `ask`, capability `userQuestions` включается
   для сессий этого соединения (§17.11.7).

## 13.3. `authenticate`

`authMethods` пуст, поэтому клиент по спецификации не вызывает `authenticate`. Метода нет в
`codelab_acp_protocol`; вызов получает `-32601`. Защита соединения — на уровне транспорта: stdio — это
дочерний процесс пользователя; WebSocket слушает `127.0.0.1` и проверяет заголовок
`Authorization: Bearer <token>` при рукопожатии HTTP (ответ `401` до ACP). Код `-32000`
зарезервирован за будущим «Authentication required» и не используется ни для чего другого.

После MVP (§17.10.6): хост с `OAuthLoginService` объявляет методы `codelab-login-<id>` (тип
`agent`); `authenticate {methodId}` выполняет вход на машине агента и отвечает `{}`; неизвестный
`methodId` — `-32602`; невозможность открыть браузер и отказ входа — `-32000` с текстом
`Run: codelab login <id>`; `session/new` с моделью, требующей отсутствующего токена, — `-32000`.
Хост без `login` — поведение MVP (`-32601`).

## 13.4. `session/new`

```json
{"jsonrpc":"2.0","id":1,"method":"session/new","params":{"cwd":"/work/demo","mcpServers":[{"name":"github","type":"http","url":"https://api.githubcopilot.com/mcp","headers":[{"name":"Authorization","value":"Bearer gho_xxx"}]}]}}
```

Алгоритм:

1. **`cwd` — путь хоста → путь ядра** (`_checkCwd`; design.md change `unify-host-paths`, D6,
   D10). Стиль путей хоста — `AcpServerConfig.hostPaths` (по умолчанию `HostPaths.posix`: поведение
   прежнее, `C:\…` → `-32602`); сервер не угадывает стиль по виду строки (D7) и не импортирует
   `dart:io` и `package:path` (PKG-3). Шаги — до любого обращения к окружению и до создания
   сессии:
   1. `hostPaths.toCore(cwd)` (§4.4.1). Отказ → `-32602`: причины `unc` и `device` — «cwd is not
      supported: UNC and device paths», `invalidSegment` — «cwd is not supported: invalid Windows
      path segment», остальные (`empty`, `nul`, `notAbsolute`, `rootRelative`, `driveRelative`) —
      «cwd must be an absolute path». На Windows-хосте `C:\proj` принимается как `/c/proj`, а форма
      ядра `/c/proj` от клиента — `rootRelative` (решение Q2);
   2. дальше сервер передаёт только путь ядра: `SessionSpec.cwd`, фабрики `localEnv`/`localListing`,
      `stat`/`realpath` проверки каталога; поэтому `SessionHeader.cwd` и `cwdSlug` строятся от пути
      ядра;
   3. каталог не существует (`stat` через env) → `-32602` «cwd does not exist»;
   4. env проверки реализует `PathResolver`, `stat(cwd)` — каталог или ссылка (`FileType.link`:
      так выглядит junction на UNC), а `realpath(cwd)` вернул `Err`
      (на Windows так `LocalExecutionEnv` отвечает на junction или подключённый диск, ведущий на
      UNC) → `-32602` «cwd is not supported: cannot resolve real path». Сессия не открывается с
      лексическим корнем: лексический откат был бы fail-open (D6 «Ошибка `realpath`», §4.4, шаг 2);
   5. каждый отказ шагов 1, 3, 4 пишет лог `acp.cwd.rejected` (`info`) с `method`, `request_id`
      (id JSON-RPC запроса: `_onRequest` передаёт его в `_checkCwd`) и `reason` (имя
      `HostPathRejection` или `realpath`), **без пути**: это отвергнутая непроверенная строка клиента
      (имя сервера UNC, имя пользователя в `C:\Users\<имя>`, управляющие символы).

   При успехе мост сессии запоминает букву диска `cwd` запроса в регистре клиента — для исходящих
   путей сессии (§13.7; D14).
2. `mcpServers`: каждый декодируется моделью `McpServer` (`McpServerStdio`, `McpServerHttp`,
   `McpServerSse`, а для неизвестного `type` — `McpServer.unknown` с сохранением `raw`:
   совместимость вперёд, иначе весь запрос получил бы `-32602`; D11 change
   `add-agent-mcp-client`). Адаптер отображает их в `McpServerConfig` и передаёт в
   `SessionSpec.mcpServers`:
   * `McpServerStdio` → stdio-сервер (`origin: session`), `McpServerHttp` → HTTP-сервер с
     порядком заголовков; `url`, который не разбирается (`Uri.tryParse` → `null`), не
     отображается: `mcp.server.skipped {transport: http, reason: "invalid url"}`;
   * `McpServerSse` не отображается: `mcp.server.skipped {transport: sse, reason: "transport sse
     is not supported"}` (SSE объявлен устаревшим в MCP);
   * неизвестный `type` не отображается: `mcp.server.skipped {transport: <type>, reason:
     "unknown transport"}`;
   * транспорт, не разрешённый профилем (stdio в `mobile`), пропускает уже ядро по тому же
     событию.

   Пропуск не ошибка запроса: сессия создаётся. Серверы из конфига (§15) добавляются к серверам
   клиента; при совпадении `name` побеждает сервер клиента.
3. `runtime.createSession(SessionSpec(cwd, mode: config.permissions.mode ?? profile.defaultMode (§10.5), model: не передаётся — модель выбирает рантайм по §15.4 `agent`,
   env: из clientCapabilities, gate: AcpPermissionGate(connection)))`. Сессия пишет заголовок и
   `model_change`.
4. MCP-серверы подключаются параллельно, не дольше `mcpConnectTimeout` (10 с) каждый; ответ
   `session/new` ждёт подключения (уведомлений до ответа нет, ACP-8); сбой сервера — лог `mcp.server.failed`, сессия создаётся без его инструментов. С этапа 8.10 сбой не
   окончателен: сервер переходит в `failed` и переподключается с задержкой 1…30 с, пока жива
   сессия; ответ ждёт только первую попытку, инструменты появляются на границе шага после первого
   успешного подключения (§17.5.7; design.md change `add-config-writer-and-reload`, D11).
5. Ответ `NewSessionResponse(sessionId, modes, configOptions)`.
6. **После** ответа — уведомление `available_commands_update` (до ответа клиент не знает
   `sessionId`, ранние уведомления он отбросил бы). На этапе 4 встроенных команд ещё нет и
   список пуст (`availableCommands: []`). С этапа 8.7 список — команды шаблонов промптов
   `AgentSession.commands` (§17.2.2; design.md change `add-agent-project-files`, D9); встроенные команды и порядок ниже добавляет
   отдельный change встроенных команд (решение пользователя 2026-10-30, OQ1). С этапа 8.10 список
   начинается со встроенных `config` (только при `services.config != null` и
   `configCommand: true`; у `serve --ws` её нет — R0-3) и `mcp` (при включённой capability `mcp`;
   у `serve --ws` без `--local-exec` она выключена) — первыми, в порядке правила ниже, затем шаблоны (design.md change
   `add-config-writer-and-reload`, D12; OQ1 (а) того change). Встроенные команды MVP добавил change
   `add-agent-builtin-slash-commands` (D2): список — `compact` (только при включённой capability
   `compaction`), `mode`, `model`, `status`, `config`, `mcp`, `help` в порядке правила ниже, затем
   шаблоны; например, с конфигом, `compaction` и `mcp` — `compact, mode, model, status, config, mcp,
   help, review`, без них — `mode, model, status, help`. Элементы MVP — как в примере ниже (подсказка
   `model` — `provider/model`). Список не меняется до закрытия сессии, в том числе при перезагрузке
   конфига (D9). Фикстуры этапов 0 и 4 сверяют список через `$any` (§14.2); точные списки
   `acp/available-commands-no-tools`, `acp/prompt-template-command` и `acp/slash-mcp-list`
   обновлены этим change.

```json
{"jsonrpc":"2.0","id":1,"result":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","modes":{"currentModeId":"standard","availableModes":[{"id":"plan","name":"Plan","description":"Read and plan only, no changes"},{"id":"ask","name":"Ask","description":"Approve every call, including reads"},{"id":"standard","name":"Standard","description":"Reads without asking, edits and commands with approval"},{"id":"accept-edits","name":"Accept edits","description":"Reads and edits without asking, commands and network with approval"},{"id":"bypass","name":"Bypass","description":"No approval except for critical commands, agent config edits and network access"}]},"configOptions":[{"id":"mode","name":"Mode","category":"mode","type":"select","currentValue":"standard","options":[{"value":"plan","name":"Plan"},{"value":"ask","name":"Ask"},{"value":"standard","name":"Standard"},{"value":"accept-edits","name":"Accept edits"},{"value":"bypass","name":"Bypass"}]},{"id":"model","name":"Model","category":"model","type":"select","currentValue":"openai/gpt-4o","options":[{"value":"openai/gpt-4o","name":"GPT-4o"},{"value":"anthropic/claude-sonnet-4","name":"Claude Sonnet 4"}]}]}}
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"available_commands_update","availableCommands":[{"name":"compact","description":"Compact the session history","input":{"hint":"[focus]"}},{"name":"mode","description":"Switch the session mode","input":{"hint":"plan | ask | standard | accept-edits | bypass"}},{"name":"model","description":"Switch the model","input":{"hint":"provider/model"}},{"name":"status","description":"Show the model, mode, working directory and MCP servers"},{"name":"help","description":"List commands"}]}}}
```

После MVP список дополняется командами `usage` (при `sessionPersistence`, §12.6.1) и `redact`
(всегда, §12.4.3) — сразу после `status`, затем `config` (если `services.config != null`) и `mcp`
(при включённой capability `mcp`) — между ними и `help` (§17.5.6, §17.5.7), а затем командой
`rename` (всегда — внутрисессионный ярлык к `AgentRuntime.renameSession`, change
`add-session-management-actions`, agent-slash-commands «Команда /rename») и будущими командами
сессии `branches`, `branch`, `rewind`, `fork`, `label` (при `sessionPersistence`,
§17.6.10), затем `approve` (§17.12.4), `timer` (§17.12.5), `memory` (при capability `memory`,
§17.11.4), затем `tasks` (при фоновых субагентах или фоновых командах, §17.3.8, §17.9.11).

**Правило порядка** (единственное место, где оно задано; остальные разделы ссылаются сюда):
встроенные команды — `compact`, `mode`, `model`, `status`, `usage`, `redact`, `config`, `mcp`,
`rename` (всегда, change `add-session-management-actions`) и будущие команды сессии (`branches`,
`branch`, `rewind`, `fork`, `label`, при `sessionPersistence`), `approve`, `timer`,
`memory`, `tasks`, `help`; затем команды плагинов в порядке `plugins.enabled` (§17.14.3.3);
затем шаблоны и skills (§17.2.9). Отсутствующая команда просто пропускается, порядок остальных не
меняется. `/model --role` — форма команды `model`, отдельного элемента у неё нет. Пример полного
списка — §17.2.9. Элементы новых команд:

```json
{"name":"model","description":"Switch the model","input":{"hint":"provider/model | --role <role> <provider/model>"}}
{"name":"usage","description":"Show token usage and cost of the session","input":{"hint":"[rebuild]"}}
{"name":"redact","description":"Show secret redaction statistics or layers","input":{"hint":"stats | layers"}}
{"name":"approve","description":"Approve the answer held for review","input":{"hint":"[note]"}}
{"name":"timer","description":"Set, show or clear the session deadline","input":{"hint":"<duration> | until <time> | off"}}
{"name":"memory","description":"List, search, add or delete memory notes","input":{"hint":"list | search <q> | add [--user] <text> | delete <id>"}}
{"name":"tasks","description":"List, cancel or show output of background subagents and jobs","input":{"hint":"[cancel <id> | output <id>]"}}
```

Элемент `model` с подсказкой `--role` — после MVP (§17.10.5); в MVP подсказка `provider/model`. Команда `usage` реализована change `add-usage-ledger` (D5): в списке сразу после `status`, текст ответа — §12.6.1.

Контент промпта: `text` → `TextContent`; `image` → `ImageContent`; `resource` с `text` →
`TextContent` вида `<resource uri="file:///work/demo/a.dart">…</resource>`; `resource` с `blob`
→ текстовая пометка «бинарный ресурс <uri>, N байт, не передан»; `resource_link` → текст
«ссылка на ресурс <uri> (<name>)» — модель прочитает его `read`, если нужно; `audio` → `-32602`
(не объявлено).

## 13.5. `session/load` и `session/list`

**Допуск журнала** (`add-agent-remote-exec`, D2). При заданных корнях и загрузке
с диска `AgentRuntime.loadSession` читает исходный заголовок через `SessionStore.readHeader`
(§8.3) и один раз передаёт его `cwd` в `admitJournalCwd`. Проверка предшествует
`open` и ремонту журнала, сборке конфигурации, выбору модели, подключению MCP и реплею. Сервер сверяет путь с корнями лексически и для существующего каталога
также после раскрытия (§13.1). Отказ даёт `SessionCwdNotAdmitted`, который сервер
переводит в `-32602` с причиной `cwdOutsideWorkspaceRoots`. Проверка заголовка
дополняет проверку `cwd` запроса. При `reattach` журнал повторно не открывается.

`session/list` при заданных корнях исключает из страницы записи с лексически
недопустимым `cwd`, сохраняя `nextCursor` хранилища даже для пустой страницы.

```json
{"jsonrpc":"2.0","id":3,"method":"session/load","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","cwd":"/work/demo","mcpServers":[]}}
```

До шагов алгоритма `cwd` запроса проверяется и переводится в путь ядра теми же шагами, что в
`session/new` (§13.4, шаг 1): `hostPaths.toCore`, отказ при ошибке `realpath` существующего `cwd`,
тексты `-32602`, лог `acp.cwd.rejected` с `request_id`. `runtime.loadSession(cwd:)` получает путь
ядра; мост сессии запоминает букву диска `cwd` этого запроса — повтор истории и дальнейшие
исходящие пути сессии берут её (§13.7; design.md change `unify-host-paths`, D14).

Алгоритм `session/load`:

1. Файла сессии нет → `-32002` «session not found».
2. `cwd` запроса не совпадает с `cwd` заголовка → используется `cwd` запроса (так требует
   спецификация: рабочая папка задаётся клиентом), в журнал пишется `custom` с
   `customType: "codelab.cwd_changed"`; граница `BoundedEnv` — по новому `cwd`. Сравниваются пути
   ядра: `C:\proj` и `c:/proj/` на Windows-хосте — один `cwd` `/c/proj`.
3. Сессия уже открыта в этом процессе:
   a. ход не идёт → открыть заново не нужно, перейти к шагу 5 с текущим снимком; набор
      `mcpServers` запроса применяется до ответа: `AgentSession.setMcpServers(servers)`;
   b. ход идёт, его соединение в состоянии detached (§13.10) → **переподключение**: сессия
      переходит к новому соединению, шаги 5–8, затем шаг 9; `setMcpServers` вызывается сразу,
      но набор применяется после `TurnEnded`: инструменты посреди хода не меняются;
   c. ход идёт в другом живом соединении → в MVP `-32602` с `data: {"codelab": {"reason":
      "sessionBusy"}}`. После MVP (§17.6.9) соединение подключается к сессии **вторым клиентом**:
      оно добавляется в множество подключённых, получает реплей (шаги 5–7), затем буфер событий
      текущего хода (§5.6) как живые уведомления; `session/prompt` второго соединения во время
      хода → `turnActive`. Так же (без буфера) подключается соединение в случае 3a.
4. `runtime.loadSession(id, mode)`. После MVP сначала lease (§17.6.8): режим — из
   `_meta.codelab.openMode` параметров (`"write"` по умолчанию, `"readOnlyIfLocked"`,
   `"readOnly"`); lease держит другой процесс и режим `write` → `-32602` с `data: {"codelab":
   {"reason": "sessionLocked", "owner": {profile, pid, host, since}}}` (SESM-13); при
   `readOnlyIfLocked` или `readOnly` сессия открывается только для чтения (`openReadOnly`, без
   ремонта на диске, `healInterruptedTurn`, `SpillService.attach` и MCP, SESM-12), ответ несёт
   `_meta.codelab.readOnly: {owner}`. Затем `open()` с ремонтом (§8.6), `healInterruptedTurn`
   (§8.8), `SpillService.attach` (§17.4.5), подключение MCP (как в `session/new`).

   `setMcpServers` (шаги 3a и 3b) сравнивает серверы по `name` и параметрам с серверами
   `origin: session`: совпавшие остаются, исчезнувшие закрываются, новые подключаются; серверы
   конфига не трогаются. Иначе клиент, пересоздавший соединение с другим набором серверов,
   получил бы инструменты прежнего клиента (D11 change `add-agent-mcp-client`). Без хода
   `setMcpServers` завершается после применения набора; во время хода возвращается сразу, набор
   применяется после `TurnEnded` (последний вызов побеждает, следующий `session/prompt` ждёт
   применения). Исключение `setMcpServers` не роняет `session/load`: лог
   `mcp.servers.replace_failed {session_id, error: <runtimeType>}` (warning), ответ уходит как
   обычно; сбой подключения отдельного сервера — `mcp.server.failed` из ядра. Проверка «сессия
   занята» (шаг 3c) и `reattach` атомарны относительно `setMcpServers`: ожидание замены не
   разделяет проверку и переподключение (иначе `reattach` шёл бы по устаревшей проверке).
   После MVP большой или сегментированный журнал открывается `openWindowed` (§17.13.2).
5. Реплей `buildReplay(snapshot)` по активной ветке в порядке записей:
   * после MVP при `window.replayFromPathIndex > 0` — первым маркер `agent_message_chunk`
     `Earlier history of this session is not shown: <n> records before this point.` с
     `_meta.codelab.replayWindow`, затем реплей с границы хода (§17.13.2, SCL-6);
   * `user` → если `isUserWords(record)` (§8.2.5, SES-14) — `user_message_chunk` по одному на
     каждый блок контента; у записи с полем `command` (§8.2.3, этап 8.7) первым блоком идёт
     исходный текст `/<name>` или `/<name> <args>` вместо развёрнутого тела шаблона, затем
     остальные блоки (design.md change `add-agent-project-files`, D8); у `origin: "steer"` каждый блок получает
     `_meta.codelab.steer: {"id": steerId}` (§17.7.5, STEER-9); прочие user-записи (уведомления
     субагентов и задач, подсказки цикла, уведомления дедлайна, §8.2.3) пропускаются;
   * `assistant` → по блокам: `thinking` → `agent_thought_chunk`, `text` → `agent_message_chunk`,
     `toolCall` → `tool_call` с **итоговым** статусом, `title`, `kind`, `locations` (из `toolMeta`
     записи результата, §8.2.3), `rawInput` (аргументы вызова), `content` результата и по одному
     `diff` на каждый файл (из поля записи `diff` или `diffs`), `_meta.codelab.outcome` для
     `cancelled`/`rejected`/`interrupted` —
     одно уведомление на вызов, без промежуточных `tool_call_update`; для вынесенного результата
     (поле записи `spill`, с этапа 3) `content` — тот же фрагмент с маркером и путём, что видела
     модель и живой ход (§17.4.5, SPL-1); полный текст из файла в реплей не читается; сообщение с
     `origin: "loop_note"` (§5.4.1) отдаётся обычным `agent_message_chunk`; после MVP последний
     `agent_message_chunk` ответа, на который есть запись `response_hold`, получает
     `_meta.codelab.held: {"reason", "approved"}` (`approved` — есть ли `response_review`, §17.12.4);
   * `toolResult` отдельно не отправляется — он уже вошёл в `tool_call` своего вызова;
   * `compaction`, `hide`, `pin` не отправляются: пользователь видит исходную историю (§17.13.4);
   * после MVP не отправляются и служебные записи `memory_recall`, `tools_mount` (§17.11.4,
     §17.11.9), `deadline`, `response_hold`, `response_review` (§17.12.4, §17.12.5) — первая для
     модели, остальные состояние сессии; `response_hold` влияет только на `_meta.codelab.held`
     выше;
   * `branch` (после MVP, §17.6.10) → одно `agent_message_chunk` с фиксированным текстом
     `Continued from an earlier point of the conversation. Files were not restored.` (вторая фраза —
     только при эффектах); сводка покинутой ветки в реплей не выводится — она для модели;
     `branch` с `reason: "checkpoint"` (после MVP, §17.11.6) — вместо этого синтетический
     `tool_call` `toolCallId: "checkpoint_<recordId>"`, `kind: think`,
     `title: Rewound to checkpoint <label>`, `status: completed`, отчёт в `content`;
   * после MVP при объявленном `sessionTree` у `user_message_chunk` и `agent_message_chunk`
     реплея — `_meta.codelab.recordId` (id записи, для «перемотать сюда», §17.6.10); в режиме только
     чтения вызов без результата уходит со статусом `in_progress` (§17.6.8).
6. После истории: `plan` со списком задач из `buildTaskList` активной ветки, если в ветке была
   запись `task` или `plan` (change `add-subagents-and-tasks`, §17.16.6; до change — последняя
   запись `plan` → `plan`, если план был); затем `current_mode_update`,
   `config_option_update` (полный снимок; с этапа 8.8 — с опцией `agent` и восстановленным
   агентом, если она есть), `available_commands_update` (команды `AgentSession.commands`),
   `session_info_update` (`title`, `updatedAt`) — если у сессии есть заголовок. Реплей
   `session/load` этот кадр шлёт **title-only, без** `_meta.codelab.archived` (`session_bridge.dart`:
   кадр несёт только `title`/`updatedAt`); признак архива клиент получает из `session/list`, а не из
   реплея (change `add-session-management-actions`, D20). Повторный
   `session/load` уже открытой в процессе сессии идёт через `reattach` без
   `AgentRuntime.loadSession`: файлы проекта не перечитываются, команды и определения агентов
   остаются прежними до закрытия сессии (design.md change `add-agent-project-files`, D6).
7. Ответ `LoadSessionResponse(modes, configOptions)` — после всех уведомлений реплея; после MVP в
   `_meta.codelab` — `readOnly` (шаг 4) и `forkedFrom` (§17.6.10).
8. Если сессия была переподключена (шаг 3b): каждый ожидающий `session/request_permission`
   отправляется **новым** запросом на новом соединении с тем же `toolCallId`. Счётчик JSON-RPC id
   ведётся на соединение (§13.9), поэтому значение id может совпасть с id первого запроса;
   ответ, пришедший по старому соединению, до нового запроса не доходит, а решение принимается
   один раз (PERM-4; change `add-subagents-and-tasks`, D44). Вопрос, возникший во время загрузки,
   тоже ждёт ответа шага 7. Если загрузка упала после шага 3b, сессия снова ждёт переподключения
   `detachGrace` (change `handle-late-terminal-create`, D11).
8a. Usage (change `add-usage-ledger`, D8). Если `session/load` создал мост сессии (шаг 4), адаптер
   засевает агрегаты usage сессии сервера свёрткой журнала, построенной в памяти без `usage.json`
   (§12.6.1): итоги ходов, число ходов и шагов, `noUsage`, `noPrice`, субагенты и суммаризатор;
   лог debug `acp.usage.seeded`. Причину `beforeLoad` агент CodeLab больше не ставит. Повторный
   `session/load` (шаг 3) агрегаты не пересевает. После ответа шага 7 (через `Reply.after`)
   соединение, объявившее `usage`, получает `_codelab/session/usage` с `trigger: "load"` —
   `session` и `context`, если он известен мосту; без `turnId`, `step`, `turn`. Если шагов в сумме
   сессии нет, снимка нет. Снимок идёт после ответа, а не в конце реплея: клиент сбрасывает usage
   сессии при загрузке, и снимок до ответа он мог бы стереть (решение Q3 (а)).
9. По `TurnEnded` переподключённого хода ответ на исходный `session/prompt` отправить некуда
   (его соединение закрыто). Адаптер отправляет новому соединению `session_info_update` с
   `_meta.codelab.turnEnded: {"stopReason": "..."}` (расширение, §13.12), при сбое хода —
   `{"error": {errorClass, message, retryable}}` (как `data.codelab`, §13.8); после MVP при непустом
   `TurnEnded.returnedSteers` — с полем `steerReturned: ["<steerId>", …]` (§17.7.2.2).

Пример реплея (фрагмент):

```json
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"user_message_chunk","content":{"type":"text","text":"Fix the failing test in test/a_test.dart"}}}}
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"agent_thought_chunk","content":{"type":"text","text":"Read the test first."}}}}
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"tool_call","toolCallId":"call_1","title":"Read test/a_test.dart","kind":"read","status":"completed","rawInput":{"path":"test/a_test.dart"},"locations":[{"path":"/work/demo/test/a_test.dart"}],"content":[{"type":"content","content":{"type":"text","text":"1| void main() {\n2|   expect(1, 2);\n3| }"}}]}}}
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"session_info_update","title":"Fix a_test","updatedAt":"2026-10-21T08:00:04.000Z"}}}
{"jsonrpc":"2.0","id":3,"result":{"modes":{"currentModeId":"standard","availableModes":["…"]},"configOptions":["…"]}}
```

`session/list`:

```json
{"jsonrpc":"2.0","id":4,"method":"session/list","params":{"cwd":"/work/demo"}}
{"jsonrpc":"2.0","id":4,"result":{"sessions":[{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","cwd":"/work/demo","title":"Fix a_test","updatedAt":"2026-10-21T08:00:04.000Z"}],"nextCursor":"eyJ2IjoxLCJhZnRlciI6Ii4uLiJ9"}}
```

Сводки — `SessionStore.list` (§8.10), страница 50. `cwd` запроса (`_sessionList`) проверяется и
переводится, как в `session/new` (§13.4, шаг 1): отказ `toCore` → `-32602` с теми же текстами и лог
`acp.cwd.rejected` с `method: session/list` и `request_id`, `runtime.listSessions` не вызывается;
`listSessions(cwd:)` получает путь ядра. Неразбираемый `cursor` → `-32602`. `SessionInfo.cwd`
уходит в форме хоста (`toHost`, §13.7): если путь ядра сессии совпадает с переведённым `cwd`
запроса, буква диска берётся из `cwd` запроса (D14) — сессии `C:\proj` и `c:/proj/` обе
возвращаются как `C:\proj` на запрос `C:\proj`, их журналы лежат в одном каталоге
`cwdSlug('/c/proj')`. Нет совпадений — пустой `sessions`, без `nextCursor`. После MVP элементы
получают `_meta.codelab.lease: {profile, pid, since}` (сессия открыта на запись другим
процессом), `_meta.codelab.forkedFrom: {sessionId, recordId}` (§17.6.10) и
`_meta.codelab.titleSource`: `"user"` \| `"auto"` \| `"derived"` (§8.10.2). Change
`add-session-management-actions`: каждый элемент несёт `_meta.codelab.archived: <bool>`
(из `summarize`, §8.10) — **только если** на соединении согласовано расширение `sessionActions`;
без согласования ответ `session/list` остаётся прежним (никакого `_meta.codelab.archived`), чтобы
стороннему клиенту ничего нового не появлялось (`15-Extensibility.md`; agent-acp-server
«Расширения _codelab/session/rename, _codelab/session/archive и _codelab/session/delete»).

## 13.6. Режимы и опции: `session/set_mode`, `session/set_config_option`

Режимы сессии (`ModeId`) и их смысл для разрешений (§7):

| `modeId` | `PermissionMode` | Дополнительно | Устаревшие синонимы (принимаются на входе) |
|---|---|---|---|
| `plan` | `write` + запрет tier `write` и `exec` с причиной `plan mode: changes are not allowed` (текст уходит модели, поэтому английский, §11.7); tier `network` (после MVP) не запрещён — спрашивается (§7.3, §17.1.5) | секция промпта `modes/plan` | `architect` |
| `ask` | `alwaysAsk` | — | — |
| `standard` | `write` | — | `debug` |
| `accept-edits` | `acceptEdits` | чтение и правки (tier `read`, `write`) без вопроса; `exec`, MCP-инструменты и `network` спрашиваются; критические шаблоны спрашиваются (§7.3.1, P-06) | `acceptEdits` |
| `bypass` | `yolo` | критические шаблоны, правки конфигурации агента в проекте (§7.6.1, PERM-11) и сетевой выход (tier `network`, после MVP, §7.3) всё равно спрашиваются | `code` |

`autopilot` в списке нет (§10.5). Синонимы нормализуются на входе, наружу всегда уходят
основные id. После MVP синоним `architect` выбирает только режим `plan`; промпт-профиль
`architect` выбирается опцией `agent` (§17.12.2, лог `acp.mode.legacy_alias`). Смена режима действует со следующего вызова инструмента, в том числе посреди хода
(спецификация разрешает смену «while generating»); идущий вызов не прерывается.

`session/set_config_option`:

```json
{"jsonrpc":"2.0","id":5,"method":"session/set_config_option","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","configId":"mode","value":"plan"}}
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"current_mode_update","currentModeId":"plan"}}}
{"jsonrpc":"2.0","id":5,"result":{"configOptions":[{"id":"mode","name":"Режим","category":"mode","type":"select","currentValue":"plan","options":["…"]},{"id":"model","name":"Модель","category":"model","type":"select","currentValue":"openai/gpt-4o","options":["…"]}]}}
```

1. Сессии нет → `-32002`. `configId` неизвестен или `value` не из `options` → `-32602`
   (проверка параметров до поиска сессии не делается: сначала сессия, затем значение).
2. `mode` → `AgentSession.setMode` (запись `mode_change`, событие `ModeChanged`) → уведомление
   `current_mode_update` для клиентов, которые используют `modes`.
3. `model` → запись `model_change`; действует со следующего шага.
4. Ответ — **полный** список опций. Уведомление `config_option_update` в ответ на запрос клиента
   не дублируется: полный снимок уже в ответе. Агент сам меняет опции (например, slash-команда
   `/mode`) — тогда уходит `config_option_update`.
5. `effort` → запись `config_change {optionId: "effort", value}`; действует со следующего шага
   (идущий запрос к модели не прерывается).
6. Запросы `session/set_config_option` и `session/set_mode` одной сессии мост обрабатывает по
   очереди в порядке прихода: эхо `ModeChanged` принадлежит текущему запросу, на каждый запрос —
   один ответ, итог — последний запрос (design.md change `add-agent-project-files`, D12).
7. `agent` (этап 8.8) → `AgentSession.setAgent` (§15.8): если режим сессии изменился —
   `current_mode_update` до ответа; смена модели через `agent` ставит ту же заметку §2.12.3, что
   `configId: "model"`; ответ — полный снимок с согласованными `agent`, `model`, `mode`, без
   `config_option_update` (design.md change `add-agent-project-files`, D12).

Смена модели или усилия посреди хода доходит до цикла хуком `prepareNextStep` сессии на границе
шага. Заметку §2.12.3 о смене на модель без рассуждения ставит мост сессии ACP-адаптера: смена
пришла запросом клиента, а заметка не пишется в журнал и не уходит модели.

**Опции сессии** — в порядке массива `configOptions` (спецификация: важные — первыми):

| `id` | `category` | Значения | Когда есть в списке | Текущее значение |
|---|---|---|---|---|
| `mode` | `mode` | режимы таблицы выше | всегда | последний `mode_change` ветки или режим профиля |
| `model` | `model` | `ModelCatalog.models` (§2.12.2): `value` — `provider/model`, `name` — имя модели | всегда | последний `model_change` ветки или модель новой сессии по §15.4 (`agent.default_model`, последняя выбранная, первый доступный провайдер) |
| `effort` | `thought_level` | `low`, `medium`, `high` (имена `Low`, `Medium`, `High`) | только если у текущей модели `supportsReasoning` (§2.12.3) | последний `config_change` с `optionId: "effort"` на ветке или `agent.effort` |
| `agent` | нет (категории без `_` зарезервированы ACP, D12) | `default` (имя `Default`), затем `AgentSession.agents` по имени с `description` определения | только если у сессии есть хотя бы одно определение со `scope` `session` или `both` (§15.8, этап 8.8) | `AgentSession.agent`: последний `config_change` с `optionId: "agent"` на ветке, если определение есть, иначе `default` |

```json
{"id":"effort","name":"Reasoning effort","category":"thought_level","type":"select","currentValue":"medium","options":[{"value":"low","name":"Low"},{"value":"medium","name":"Medium"},{"value":"high","name":"High"}]}
```

Правила `effort`:

1. Смена модели на модель без рассуждения (через `model` или `/model`): значение сохраняется в
   сессии, опция исчезает из следующего снимка, параметр рассуждения в запросы не уходит; одна
   заметка по §2.12.3. Смена обратно на модель с рассуждением возвращает опцию с тем же значением.
   Когда смену делает клиент (`session/set_config_option` с `configId: "model"`), новый набор
   опций — в ответе на этот запрос; когда агент (`/model`) — в `config_option_update`.
2. `session/set_config_option` с `configId: "effort"`, когда опции нет в списке (модель без
   рассуждения), → `-32602` «unknown config option» — так же, как для любого неизвестного `configId`.
3. Каталог моделей изменился (фоновое обновление, §2.12.2, или живая перезагрузка конфига,
   §17.5.6, шаг 7b): для каждой открытой сессии пересчитываются опции `model` и `effort`; снимок
   отличается от последнего отправленного → `config_option_update` с полным списком опций. Во
   время хода уведомление уходит в той же очереди (§13.10), ход не прерывается. Перезагрузка
   доходит до адаптера событием сессии `ModelOptionsChanged` (новая ветка `AgentEvent`, этап 8.10;
   design.md change `add-config-writer-and-reload`, D8); `switch` проекции остаётся исчерпывающим.
   Уведомление не уходит до ответа на `session/new`/`session/load` этой сессии (ACP-8); неудачная
   перезагрузка не даёт ни одного кадра (CFG-15); текущая модель сессии, исчезнувшая из каталога,
   остаётся `currentValue` и в `options`.

`session/set_mode` есть в спецификации ACP (`12-Session Model.md`, схема
`SetSessionModeRequest {sessionId, modeId}`), но ещё не реализован в `codelab_acp_protocol`. Решение:
OpenSpec change этапа 4 добавляет `SetSessionModeRequest`/`SetSessionModeResponse` в
`codelab_acp_protocol`; обработчик — та же функция, что для `configId: "mode"`, ответ `{}`, затем
уведомление `current_mode_update`. До этого изменения метод отвечает `-32601`, а клиенты
используют `configOptions` (их спецификация называет предпочтительным способом).

Slash-команды приходят обычным `session/prompt` с текстом `/<имя> <аргументы>` (R-08). MVP
(change `add-agent-builtin-slash-commands`, D1–D7; тексты — спецификация `agent-slash-commands`,
«Встроенные команды MVP»): `/compact [<указание>]`, `/mode [<id>]`, `/model [<provider/model>]`,
`/status`, `/help`. Команды исполняет `AgentSession` без модели: ответ — одно сообщение агента
(`agent_message_chunk`) с фиксированным английским текстом, строки соединяются `\n`, затем
`stopReason: end_turn`; ни промпт, ни ответ в журнал не пишутся. Ответы:

* `/compact [<указание>]` — ручное сжатие с триггером `manual` (§9.5; непустой текст после имени —
  `SummaryRequest.focus`, §9.2); идущее фоновое сжатие `afterTurn` команда ждёт. Итог —
  `Compacted: <X> → <Y> tokens.` (§13.7), нечего сжимать (нет среза или нет выигрыша, CMP-10, §9.8) — `Nothing to compact.`; отказ — событие
  `AgentError(compaction)` и `TurnEnded(failed)` без сообщения, мост отвечает `-32603` (§13.8);
  отмена во время резюме — `stopReason: cancelled`, записи `compaction` нет. Объявляется только
  при capability `compaction`.
* `/mode <id>` — `AgentSession.setMode` (тот же путь, что `configId: "mode"`: запись
  `mode_change`, `ModeChanged`), затем `Mode: <id>.` с основным id; синонимы таблицы выше
  нормализуются. Без аргумента — `Mode: <текущий id>. Available: plan, ask, standard,
  accept-edits, bypass.`; неизвестный id (в том числе `autopilot`) — `Unknown mode: <id>.
  Available: plan, ask, standard, accept-edits, bypass.`, режим не меняется.
* `/model <provider/model>` — модель из `ModelCatalog` → `AgentSession.setModel` (запись
  `model_change`, правила `effort` ниже), затем `Model: <provider/model>.`. Без аргумента —
  `Model: <текущая модель>. Run /model <provider/model> to switch.`; модели нет в каталоге или
  аргумент начинается с `--` (форма `--role` — после MVP, §17.10.5) — `Unknown model: <аргумент>.
  Run /status to see the current model.`, модель не меняется.
* Порядок кадров `/mode` и `/model`: сначала смена — `current_mode_update` и `config_option_update`
  (`/mode`) или `config_option_update` (`/model`; смена пришла не запросом клиента, п. 4), затем
  `agent_message_chunk`, затем ответ `end_turn`. Записи `mode_change` и `model_change` — данные
  сессии: `session/load` восстанавливает режим и модель, реплей не содержит текстов команд.
* `/status` — строки `Model: <provider/model>`, `Mode: <id>`, `Working directory: <cwd>`,
  `MCP servers: none` или `MCP servers: <id> (<state>), …`; строки `Config` и `Restart required`
  (ниже) — только если в сессии объявлена `config`, поэтому по WebSocket их нет (R0-3).
* `/help` — первая строка `Commands:`, затем по строке на команду `AgentSession.commands` в
  порядке §13.4: `/<name>[ <hint>] - <description>`, у шаблона в конце ` (template)` (§17.2.9).
  Аргументы `/status` и `/help` игнорируются.

MCP prompts как команды с именем `<server>:<prompt>` (имя сервера из конфига, двоеточие отделяет
пространство имён; встроенные команды двоеточия не содержат) — после MVP, строка Should E-24
[матрицы целей](../agent-parity-goals.md), будущий change (решение пользователя 2026-11-10, Q10
change `switch-default-agent-to-dart`); до него `/<server>:<prompt>` — неизвестная команда
(правило 3). После MVP добавляются шаблоны `/<template>` и `/skill:<name>`
(§17.2.6), `/config reload|check` (§17.5.6) и `/mcp list|reload [<id>]|enable <id>|disable <id>`
(§17.5.7), команды сессии `/rename <title>`, `/branches`, `/branch <n> | <record id>`,
`/rewind [<n> | <record id>]`, `/fork [<n> | <record id>]`, `/label <text> | clear` (§17.6.10;
команды, меняющие ветку, в журнал команд не пишут и модели не отправляются), `/usage [rebuild]`
(журнал usage сессии, §12.6.1), `/redact stats | layers` (§12.4.3) и
`/tasks [cancel <id> | output <id>]` — фоновые субагенты и фоновые команды (§17.3.8, §17.9.11) —
все, как `/status`, отвечают
`agent_message_chunk` с фиксированным английским текстом и `stopReason: end_turn`, в журнал не
пишутся и модели не отправляются; `/status` получает строку `Config: ok` или
`Config: reload failed at <ISO-время> (<n> issues). Run /config check.` (при одной проблеме — `1 issue`, R7-2) и, если есть отложенные
ключи, `Restart required: <ключи>` (§17.5.6) — с change `add-agent-builtin-slash-commands`, не в
8.10, и только при объявленной `config`. Строки `System prompt: custom (<source>)` или
`System prompt: appended (<source>)`, если базовый промпт заменён или дополнен (§11.6.1), и
`Tools disabled: <names>`, если инструменты выключены (§6.3.8), `/status` получает вместе с этими
настройками (E-08, §6.3.8): в change `add-agent-builtin-slash-commands` их в ядре ещё нет.

После 9 (§17.10–§17.14) — те же правила ответа:

* `/model --role <role> <provider/model> | reset` — форма `/model`: переопределение роли модели на
  сессию, запись `config_change {optionId: "model_role.<role>"}` (§17.10.5);
* `/memory list | search <q> | add [--user] <text> | delete <id>` — заметки долговременной
  памяти, при capability `memory` (§17.11.4);
* `/timer [<duration> | until <time> | off]` — дедлайн сессии, пишет запись `deadline`
  (§17.12.5); `/approve [note]` — одобрить удержанный ответ, пишет запись `response_review`
  (§17.12.4);
* команды плагинов `/<name>` (§17.14.3): `CommandReply` отвечает как `/status`, `CommandPrompt`
  уходит модели как шаблон;
* `/compact` при `compaction.engine: structured` отвечает текстами структурного движка
  (§17.13.4, «Конфигурация»).

`/status` после 9 получает строки `Roles: smol=<model> (<source>), …` (§17.10.5),
`Tools: essential (<visible> of <enabled> visible)` в режиме `tools.load: essential` (§17.11.9),
`Deadline: …` (§17.12.5), `Hooks: <n> before, <m> after` или `Hooks: unavailable (<reason>)`
(§17.14.2.4), `Plugins: <name> <version>, …` и `Plugins skipped: <name> (<reason>)` (§17.14.3.4).
Порядок команд в `available_commands_update` — §13.4.

**Этап 8.10** (design.md change `add-config-writer-and-reload`, D12; OQ1 (а) того change).
Из встроенных команд реализуются только `/config reload|check` и
`/mcp list|reload [<id>]|enable <id>|disable <id>` — минимальным механизмом, который расширит change
встроенных команд: `AgentSession.prompt` до разворачивания шаблонов узнаёт `/config` или `/mcp`
(слово до пробела или конца блока) и отвечает без модели кадрами `agent_message_chunk` и
`stopReason: end_turn` (`cancelled` — при `session/cancel`), без `tool_call`, `plan` и
`usage_update`; ни промпт, ни ответ в журнал не пишутся (CFG-18). Команда занимает слот хода
сессии: второй `session/prompt` во время неё отклоняется тем же путём, что во время хода модели;
ходом модели она не является, поэтому замена серверов, вызванная `/mcp reload`, применяется до
ответа. По WebSocket `/config` не объявляется и не исполняется (R0-3): ответ раскрывал бы пути и
тексты проблем конфига машины агента. В 8.10 `/x` для любого другого `x` без шаблона
уходил модели как обычный текст; правило 3 ниже (`Unknown command`) действует с change
`add-agent-builtin-slash-commands` (D4): этот механизм он расширил командами MVP, а необъявленные
`/config` и `/mcp` (WebSocket, нет `ConfigSource`, выключена capability `mcp`) стали неизвестными
командами (Q6). Новых методов, полей и `_meta` нет.

Разбор:

1. Первый текстовый блок начинается с `/`, а слово после него (до первого пробельного символа)
   соответствует `^[A-Za-z0-9][A-Za-z0-9:_-]*$` — это команда. Иначе (например,
   `/usr/bin/foo is broken`) текст уходит модели как обычное сообщение.
2. Известная команда исполняется агентом: в MVP порядок поиска имени — объявленная в сессии
   встроенная команда → шаблон (§17.2.6, шаги 2 и 4). После MVP: встроенная команда → команда
   плагина (§17.14.3) → шаблон → `skill:` → MCP prompt (E-24; MCP prompt разворачивается в
   сообщение пользователя).
3. **Неизвестная команда** модели не отправляется: ответ — `agent_message_chunk` с текстом
   `Unknown command: /<name>. Run /help to list commands.` (`<name>` обрезается до 64 символов по
   рунам) и `stopReason: end_turn`; в журнал ничего не пишется (R-08). Лог —
   `command.unknown {session_id, name_bytes}` без имени (§12). Действует с change
   `add-agent-builtin-slash-commands` (D4).

## 13.7. `session/prompt`, проекция событий и `session/cancel`

```json
{"jsonrpc":"2.0","id":7,"method":"session/prompt","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","prompt":[{"type":"text","text":"Замени в README.md слово foo на bar"}]}}
```

Алгоритм `session/prompt`:

1. Сессии нет → `-32002`. Пустой `prompt` или недопустимый блок (§13.4) → `-32602`.
2. У сессии уже идёт ход → `-32602` с `data: {"codelab": {"reason": "turnActive"}}`, лог
   `acp.prompt.rejected`. Ход не прерывается, очереди нет. Сообщение посреди хода после MVP
   передаётся методом расширения `_codelab/session/steer` (§17.7.3.1); семантика
   `session/prompt` не меняется (STEER-11). Сессия только для чтения (§17.6.8) → `-32602` с
   `reason: "readOnly"`.
3. Запомнить JSON-RPC id запроса в `turn.promptRequestId`; запустить `session.prompt(content)`
   **в фоне** и вернуться к чтению кадров. Перед `session.prompt` дождаться смен режима, модели и
   агента, присланных раньше запроса (change `apply-agent-mode-atomically`, D4). Если ядро ещё ждёт фоновое сжатие, `session/cancel`
   прерывает его, и ответ — `cancelled`. Сессию закрыли до начала хода → `-32002` и лог
   `acp.prompt.rejected` с `reason: "sessionClosed"`, а после `session/cancel` — `cancelled`
   (change `cancel-prompt-waiting-for-compaction`, D4).
4. Подписка на `session.events`: каждое событие → `project(event)` → кадры в `OutboundQueue`.
   После MVP (§17.6.9, SESM-15) кадры хода расходятся по `OutboundQueue` **всех** соединений,
   загрузивших сессию: `session/update` хода — всем; эхо промпта `user_message_chunk` (с
   `_meta.codelab.recordId`) — всем, кроме отправителя; `session/request_permission` — только
   отправителю промпта (остальные видят `tool_call` в `pending`); `session_info_update` — всем.
5. По `TurnEnded` ставится в ту же очередь ответ (`stopReason` по §13.8) — после всех
   уведомлений хода (ACP-3); ответ уходит только отправителю (после MVP — с
   `_meta.codelab.userMessageId`, §17.6.10).

Проекция `AgentEvent` → `session/update`:

| Событие ядра | `sessionUpdate` | Поля и примечания |
|---|---|---|
| `TurnStarted` | — | лог `turn.start` |
| `StepStarted`, `ModelRequested` | — | лог и trace |
| `MessageStarted`/`MessageEnded` (user) | — | клиент сам показал своё сообщение; при реплее — `user_message_chunk`; после MVP другим подключённым соединениям — эхо `user_message_chunk` (§17.6.9) |
| `MessageStarted` (user, `origin: SteerOrigin`, после MVP) | `user_message_chunk` | вживую, на каждый блок, с `_meta.codelab.steer: {"id": steerId}` всем подключённым соединениям; после ответа на `_codelab/session/steer` (STEER-4, §17.7.5) |
| `MessageStarted`/`MessageEnded` (user, `isUserWordsEvent` == false, §8.2.5) | — | служебное user-сообщение (подсказка цикла §5.4.1, уведомления субагента §17.3.8, задачи JOB-11, дедлайна §17.12.5): не отправляется ни вживую, ни эхом другим соединениям (§17.6.9), ни при реплее (§13.5) |
| `MessageStarted` (assistant, `LoopNoteOrigin(deadline)`, после MVP) | `agent_message_chunk` | как заметка цикла §5.4.1: остановка по дедлайну (§17.12.5) |
| `MessageDelta` | `agent_message_chunk` | `content: {"type":"text","text": delta}` |
| `ThoughtDelta` | `agent_thought_chunk` | `content: {"type":"text","text": delta}` |
| `MessageEnded` (assistant) | — | всё уже передано дельтами |
| `ToolCallStarted` | `tool_call` | `toolCallId`, `title`, `kind` (`tool.kindOf(args)`, §6.2), `status: "pending"`, `rawInput`, `locations` (абсолютные пути) |
| (хук `markInProgress`, см. ниже) | `tool_call_update` | `status: "in_progress"` — вызов прошёл проверку разрешений и все хуки и сейчас начнёт исполняться |
| `ToolCallProgress` | `tool_call_update` | `content` как есть; для `exec` через `AcpClientExecutionEnv` — `[{"type":"terminal","terminalId": …}]` после замены локального ключа `ExecOptions.onTerminal` на id клиента-создателя |
| `ToolCallHeartbeat` (после MVP) | `tool_call_update` | `status: "in_progress"`, `title: "<title> (running <elapsed>)"` (§17.12.3) |
| `ToolCallStuck` (после MVP) | `tool_call_update` | то же, с `, no output for <silent>` в `title` (§17.12.3) |
| `ToolCallFinished(completed)` | `tool_call_update` | `status: "completed"`, `content`; для правок — по одному `{"type":"diff","path","oldText","newText"}` на каждый элемент `diffs` (`write`/`edit` — один, `lsp rename` — по файлу, §17.8.9); после MVP, если были `ToolCallHeartbeat`/`ToolCallStuck`, добавляется исходный `title` (§17.12.3) |
| `ToolCallFinished(failed)` | `tool_call_update` | `status: "failed"`, текст ошибки в `content` |
| `ToolCallFinished(cancelled)` | `tool_call_update` | `status: "failed"`, `_meta: {"codelab": {"outcome": "cancelled"}}` |
| `ToolCallFinished(rejected)` | `tool_call_update` | `status: "failed"`, `_meta: {"codelab": {"outcome": "rejected"}}`, текст причины в `content` |
| результат `interrupted` (реплей, §8.8) | `tool_call` | `status: "failed"`, `_meta: {"codelab": {"outcome": "interrupted"}}` |
| `ToolCallFinished` со `spill` (с этапа 3, §17.4) | `tool_call_update` | статус по `outcome`, как в строках выше; `content` — фрагмент вынесенного результата (начало, маркер `[output spilled: …]` с абсолютным путём на машине агента, конец), побайтово равный тексту для модели; `locations` путь выноса не получает; `_meta.codelab.spill` — только после OpenSpec (§13.12) |
| `ToolPairingRepaired` | — | лог `tool.pairing_repaired` |
| `StepEnded` | — | лог; соединениям, объявившим `usage`, — `_codelab/session/usage` с `trigger: "step"` (change `add-usage-extension`, §13.12) |
| `PlanUpdated` (до change `add-subagents-and-tasks`) | `plan` | `entries` целиком (`content`, `priority`, `status`); заменяется `TaskListChanged` (ниже) |
| `ModeChanged` | `current_mode_update` | `currentModeId`; плюс `config_option_update`, если изменение не было ответом на запрос клиента |
| `CommandsChanged` | `available_commands_update` | `availableCommands` |
| `ConfigOptionChanged` | `config_option_update` | полный снимок `configOptions` |
| `SessionTitleChanged` | `session_info_update` | `title`, `updatedAt`; после MVP — всем подключённым соединениям (§17.6.4) |
| `SessionArchivedChanged` (change `add-session-management-actions`, D4) | `session_info_update` | `_meta.codelab.archived: <bool>` (+ `updatedAt`) — **только** соединениям, согласовавшим `sessionActions`; у открытой сессии после `archiveSession` (у не открытой события нет — значение приходит следующим `session/list`) |
| `BranchChanged` (после MVP) | `session_info_update` | при объявленном `sessionTree` — `_meta.codelab.branchChanged: {leafId, fromLeafId, reason}`, всем подключённым; без расширения не передаётся (ответ команды предлагает перезагрузить сессию, §17.6.10) |
| `SessionAccessChanged` (после MVP) | `session_info_update` | при объявленном `sessionTree` — `_meta.codelab.readOnly: {owner}` или `null` (`leaseAvailable`); лог `session.lease.lost` при `leaseLost`/`foreignWrite` (§17.6.8) |
| `ContextCompacted` | — | лог; при `/compact` — `agent_message_chunk` с итогом `Compacted: 118400 → 21950 tokens.`; соединениям, объявившим `usage`, — `_codelab/session/usage` с `trigger: "compaction"` (change `add-usage-extension`); `usage` суммаризатора из события входит в сумму сессии, но не в ход (change `add-usage-ledger`, D4) |
| `CompactionDiscarded` (change `fix-discarded-compaction-usage`, D2, D5) | — | кадров `session/update` нет (при `/compact` ответ — `Nothing to compact.`, как при любом `NothingToCompact`); `usage` суммаризатора входит в сумму сессии по правилу цены `ContextCompacted`, но не в ход; соединениям, объявившим `usage`, — `_codelab/session/usage` с `trigger: "compactionDiscarded"`: без `turnId`, `step`, `turn`, `context.used` = `tokensBefore` события, `size` и `compactAt` — последнего `StepEnded` (без шагов `context` нет); отправляется и при нулевом usage — сумма тогда не растёт, причины `noUsage` у суммаризатора нет (R8 change `fix-discarded-compaction-usage`); для `stale` `used` — оценка начала прохода, реальное заполнение может быть выше; снимок и `Nothing to compact.` — в любом порядке, оба до ответа `session/prompt` |
| `SubagentStarted`, `SubagentFinished` (после MVP) | — | лог `subagent.start` / `subagent.end`; при согласованной доске — `_codelab/subagents/update` (§17.3.7); у прогона `run ≥ 2` — те же кадры; title вызова `agent_send`/`agent_resume` — `… (follow-up <run>)` / `… (resume <run>)` (§17.3.8.1) |
| `SubagentProgress` (после MVP) | — | только доска `_codelab/subagents/update`; строку прогресса уже несёт `ToolCallProgress(agent)` (§17.3.7) |
| `SubagentActivity` (change `add-subagents-and-tasks`) | — или `tool_call`/`tool_call_update` | клиенту с `subagentToolCalls` — вызовы потомков с `_meta.codelab.parentToolCallId` (§17.3.7, «Шаги потомков деревом»); остальным — не отправляется (SUB-12) |
| `TaskListChanged` (change `add-subagents-and-tasks`) | `plan` | весь список, у entry `_meta.codelab.task` (§17.16.5); при `op: restore` (смена ветки, §17.16.6) — так же, пустой список — `entries: []` |
| `ToolCallStarted(exec)` с `run_in_background` (после MVP, §17.9) | `tool_call` | `title: "Run in background: <command>"`, `kind: "execute"`; `ToolCallFinished` — сразу `completed` с текстом запуска (и терминалом во внешнем режиме) |
| `JobStarted`, `JobSettled` (после MVP) | — | лог `job.start`/`job.end`; при согласованном `jobBoard` — `_codelab/jobs/update` и поздний `tool_call_update` с `_meta.codelab.job` (§17.9.11) |
| `AgentError` | — | лог и trace; итог хода — через ответ (§13.8) |
| `TurnEnded` | ответ `session/prompt` | §13.8; после MVP непустой `returnedSteers` → `steerReturned` (§17.7.2.2); если в ходе были шаги модели — перед ответом (и перед `-32603`) соединениям, объявившим `usage`, `_codelab/session/usage` с `trigger: "turn"` (change `add-usage-extension`, ACP-3) |

Ответ `session/prompt` ставится в очередь, когда `AgentSession.prompt` вернулся: после
`TurnEnded` сессия ещё пишет автоматический заголовок (§8.10), и его `session_info_update` идёт
до ответа — ответ остаётся последним кадром хода (ACP-3).

Формы кадров вызова: `ToolCallProgress` — `tool_call_update` со `status: "in_progress"`; у
отменённого вызова — только `status: "failed"` и `_meta.codelab.outcome`, без `content` (текст об
отмене — для модели, вывод терминала клиент уже видит). Исключение — отменённый вызов `agent` с
итогом ребёнка: его финальный кадр несёт `content: []`, частичный отчёт отменённого ребёнка клиенту
не уходит; так же — в реплее `session/load` и у вложенного `agent`, закрытого вместе с поддеревом
(`failed`, `outcome: cancelled`; D52 п. 1 и D53 change `add-subagents-and-tasks`). Прочие вызовы
поддерева закрываются без `content`. Реплей отменённого вызова другого инструмента пока несёт текст
результата из журнала, а вживую ключа нет — давнее расхождение, follow-up F.7 change
`add-subagents-and-tasks`.
Пустой список — допустимое обновление ACP (`08-Tool Calls.md`, «Only the fields being changed»);
он снимает строку прогресса `explore · …`, которую клиент получил раньше, а без ключа она осталась бы
в состоянии `running`. `content: []` уходит и у `agent` без отчёта (`failed`, пустой отчёт): так же
снимается строка прогресса. Пустые `locations` не отправляются (ключа нет). События сессии приходят
подписчику асинхронно, поэтому запрос разрешения ждёт, пока `tool_call` его вызова встанет в
очередь, а `terminal/wait_for_exit` — пока в очередь встанет `tool_call_update` с терминалом.

**Исходящие пути — в форме хоста** (design.md change `unify-host-paths`, D6, D10, D14). Ядро
отдаёт пути ядра (`/c/proj/a.dart`), а ACP требует абсолютные пути (`01-Overview.md`), и на
Windows `/c/proj` абсолютным не является. Поэтому каждый путь, который сервер отправляет клиенту,
переводит `hostPaths.toHost` (§4.4.1): `SessionInfo.cwd` (§13.5), `ToolCallLocation.path` и
`Diff.path` — в `session/update`, в `session/request_permission` (§13.9) и при повторе истории
`session/load`, пути в расширениях `_codelab/*` (`cwd` поиска сессий, пути выноса, `cwd` фоновых
команд), а также `path` запросов `fs/read_text_file`/`fs/write_text_file` и `cwd` `terminal/create`
у `AcpClientExecutionEnv`. Перевод выполняет одна функция пакета «исходящий путь сессии», её
вызывают проекция, шлюз разрешений, повтор истории, `SessionInfo.cwd` и `AcpClientExecutionEnv`.

* **Буква диска корня сессии.** Мост сессии (`_wire`/`SessionBridge`) запоминает букву диска `cwd`
  запроса `session/new` или `session/load`, открывшего сессию, в регистре клиента. Путь ядра
  внутри корня сессии (по сегментам, `isInside`) уходит как `toHost` с этой буквой, путь вне
  корня — как `toHost` (заглавная буква). Причина: клиентская проверка containment `fs/*`
  (`codelab_client_acp`, `resolveWithinWorkingDirectory`) сравнивает строки с учётом регистра, и
  клиент с `cwd` `c:\proj` отклонил бы `C:\proj\a.dart`. Пример: при `cwd` `c:\proj` правка
  `src/a.dart` даёт `locations[0].path`, `diff.path` и `fs/write_text_file.path`
  `c:\proj\src\a.dart`, `terminal/create.cwd` — `c:\proj`; `/d/x.txt` → `D:\x.txt`. Для любого
  исходящего пути `o` верно `toCore(o) == Ok(c)`. Публичного API это не добавляет; хранится только
  буква, остальное восстанавливает `toHost`.
* **Непредставимый путь** (`toHost` → `null`). `AcpClientExecutionEnv` запрос **не отправляет**:
  `fs/*` → `Err(FileError(unsupported, path))`, `exec` → `Err(ExecError(spawnFailed))`. Прочие
  поля уходят как есть (пути под корнем сессии всегда представимы: непредставимый путь возможен
  только вне корней, а его `BoundedEnv` не пропускает). В обоих случаях — лог
  `acp.path.unrepresentable` (`warning`) с `field` (`SessionInfo.cwd`, `ToolCallLocation.path`,
  `Diff.path`, `fs/read_text_file.path`, `fs/write_text_file.path`, `terminal/create.cwd`, поле
  расширения) и `session_id`, без пути.
* На POSIX-хосте (`HostPaths.posix`) `toHost` тождественен: пути уходят без изменений.

**Статусы вызова.** `ToolCallStarted` эмитится при входе вызова в единую точку исполнения, **до**
проверки разрешений (§6.3.1), поэтому `tool_call` уходит со `status: "pending"`; запрос
разрешения тоже несёт `status: "pending"`. Переход в `in_progress` отправляет хук
`markInProgress`, который ACP-адаптер передаёт в `SessionSpec.extraBeforeToolCall`: сборка
(§10.7) ставит его **последним** в цепочке `beforeToolCall`, после проверки разрешений и прочих
хуков. Хук ставит в `OutboundQueue` `tool_call_update {status: "in_progress"}` и возвращает
`null` (не блокирует). События сессии приходят подписчику асинхронно, а хук вызывается в цикле
синхронно: если `tool_call` вызова ещё не спроецирован, `in_progress` откладывается до его
проекции. Если ход отменён, пока шёл запрос разрешения, вызов получает исход `cancelled`, а не
`rejected`: он отменён до старта. Если вызов отклонён, отменён до старта или не прошёл валидацию, хук не
срабатывает и статус идёт `pending → failed`. Вызовы потомков субагентов получают тот же хук: ядро
подключает к ним хуки хоста с цепочкой `toolCallId` (§17.3.3; D48 п. 1 change
`add-subagents-and-tasks`), и клиенту с `subagentToolCalls` `in_progress` вызова потомка уходит
так же; клиенту без согласия — нет, этого вызова у него нет (SUB-12). После MVP вызов `ask` (§17.11.7) остаётся в
`status: "pending"`, пока клиент не ответит на запрос `_codelab/ask`. Итоговые переходы:

| Путь вызова | Статусы на проводе |
|---|---|
| разрешён (режимом, правилом или пользователем) и исполнен | `pending` → `in_progress` → `completed` или `failed` |
| отклонён (`rejected`) | `pending` → `failed` + `_meta.codelab.outcome: "rejected"` |
| отменён до старта или во время исполнения | `pending` [→ `in_progress`] → `failed` + `_meta.codelab.outcome: "cancelled"` |
| инструмент не найден, аргументы не прошли валидацию | `pending` → `failed` |

Проверка ACP-6: тест перечисляет все подтипы `sealed class AgentEvent` и требует для каждого
строку этой таблицы (функция `project` написана исчерпывающим `switch` без `default`).

**`session/cancel`** — уведомление:

```json
{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C"}}
```

```text
onCancel(sessionId):
1. сессии нет или ход не идёт → лог acp.cancel.no_turn, ничего не отправлять
2. turnSource.cancel(const UserCancel())                         // CAN-*: токен хода (§3)
3. PendingRequests этой сессии:
   a. session/request_permission → Completer завершается cancelled (решение = отказ, PERM-7);
      поздний ответ клиента на этот id игнорируется
   b. fs/* → Completer завершается ошибкой aborted; запрос клиенту не отзывается (в ACP нечем)
   c. terminal/wait_for_exit → AcpClientExecutionEnv отправляет terminal/kill, затем
      terminal/output (хвост вывода), затем terminal/release (ENV-7)
   d. terminal/create → ожидание брошено; поздний terminalId освобождается
      terminal/release (§13.9, «Поздний ответ на terminal/create»)
4. цикл видит отмену: модель не вызывается, новые инструменты не стартуют;
   каждый начатый вызов получает ToolCallFinished(cancelled) → tool_call_update failed + outcome
5. TurnEnded(cancelled) → после всех уведомлений ответ {"stopReason":"cancelled"} (ACP-5)
6. если cancel пришёл как request (с id) → дополнительно ответ {"result": null} (терпимость)
```

Ошибки, возникшие из-за отмены (оборванный HTTP, `aborted` у инструмента), не превращаются в
JSON-RPC ошибку: ответ всегда `cancelled`, как требует спецификация.

## 13.8. Отображение итога хода

| `TurnEnded` (`reason`, `budgetExceeded`, `held`) | Ответ на `session/prompt` |
|---|---|
| `completed` | `{"stopReason": "end_turn"}` |
| `completed` и `held != null` (хук `beforeFinalResponse` вернул `Hold`, после MVP) | `{"stopReason": "end_turn", "_meta": {"codelab": {"held": "<reason>"}}}` |
| `completed` и `budgetExceeded: steps` | `{"stopReason": "max_turn_requests", "_meta": {"codelab": {"budgetExceeded": "steps"}}}` |
| `completed` и `budgetExceeded: tokens / cost / duration` | `{"stopReason": "max_turn_requests", "_meta": {"codelab": {"budgetExceeded": "tokens"}}}` |
| `completed` и `budgetExceeded: deadline` (после MVP, §17.12.5) | `{"stopReason": "max_turn_requests", "_meta": {"codelab": {"budgetExceeded": "deadline"}}}` |
| `maxTokens` | `{"stopReason": "max_tokens"}` |
| `refused` (`terminalFinish`: `content_filter`, отказ модели) | `{"stopReason": "refusal"}` |
| `cancelled` | `{"stopReason": "cancelled"}` |
| `failed` | JSON-RPC ошибка `-32603`, `data: {"codelab": {"errorClass": "auth", "message": "…", "retryable": false}}`; `errorClass` — `LlmErrorClass` для сбоя провайдера, иначе `AgentErrorClass` (`hook`, `storage`, `compaction`); после MVP потеря lease — `errorClass: "storage"`, `reason: "leaseLost"` (§17.6.8); после MVP при `errorClass: "rateLimited"` — `message` — текст §17.10.4.1, `retryable: false` при `kind: quota`; структура `data.codelab.rateLimit` — только через OpenSpec `add-rate-limit-info` |
| любой итог с непустым `returnedSteers` (после MVP, §17.7.3.3) | к ответу добавляется `_meta.codelab.steerReturned: ["<steerId>", …]` в порядке приёма; при JSON-RPC ошибке — то же поле в `data.codelab` |

Решение по `failed`. В перечислении `StopReason` нет значения «ошибка», а `end_turn` означает
«модель закончила ответ» — отдать его при сбое значит скрыть сбой: клиент покажет ход как
успешный, а `codelab -p` вернёт код 0. JSON-RPC ошибка на запрос — штатный способ сообщить, что
операция не удалась; codelab-app превращает её в состояние «ход завершился ошибкой». Все
уведомления хода, ушедшие до сбоя, остаются у клиента. Класс и текст ошибки идут в `data`
(свободное поле JSON-RPC) после редакции (OBS-2; до 1.0 — только вычистка `ProviderConfig.secrets` из текстов ошибок провайдера, редакция §12.4 — после 1.0, решение пользователя 2026-11-04 R8-1, design.md change `add-config-literal-secrets-and-migrate`, D2).

```json
{"jsonrpc":"2.0","id":7,"error":{"code":-32603,"message":"Turn failed: provider authentication error","data":{"codelab":{"errorClass":"auth","message":"401 Unauthorized from openai: check api_key_env","retryable":false}}}}
```

`data.codelab.message` — это `AgentError.message`, то есть `errorMessage` провайдера (§2.9); тот же
текст стоит в `error.message` кадра после `Turn failed: ` (`event_projection.dart`, `_turnFailed`).
С change [`log-provider-error-body`](../../../../openspec/changes/archive/2026-12-16-log-provider-error-body/design.md) (D9) в нём видна причина отказа вышестоящего провайдера у
шлюза: `(upstream: <имя>)` и сообщение, извлечённое из `error.metadata.raw`, после маскирования и
обрезки до 500 символов. Форма кадра не меняется: `message` остаётся строкой для показа, новых
полей в `data.codelab` и `_meta` нет, клиенты текст не разбирают. Полное тело ошибки провайдера в
ACP не попадает — только в лог агента в режиме диагностики (§12.3). Golden-фикстуры с ошибкой
провайдера берут текст из сценария модели и от этого формата не зависят.

```json
{"jsonrpc":"2.0","id":9,"error":{"code":-32603,"message":"Turn failed: openrouter 400: Provider returned error (upstream: Anthropic): messages.1.content.0: tool_use input should be a valid dictionary","data":{"codelab":{"errorClass":"badRequest","message":"openrouter 400: Provider returned error (upstream: Anthropic): messages.1.content.0: tool_use input should be a valid dictionary","retryable":false}}}}
```

## 13.9. Запросы агента к клиенту

`AcpClientExecutionEnv` (§4.3) и `AcpPermissionGate` (§7) отправляют запросы через
`PendingRequests` соединения, которому принадлежит сессия.

| Метод | Когда | Таймаут | При таймауте |
|---|---|---|---|
| `fs/read_text_file` | `readText` (`path` абсолютный, `line`, `limit`) | 30 с | `Err(FileError(io))` с текстом `client did not answer … (timed out)` (кода `timeout` у `FileErrorCode` нет) |
| `fs/write_text_file` | `writeText` | 30 с | `Err(FileError(io))` с тем же текстом и пометкой `the write may have completed` |
| `terminal/create` | `exec`: `command: "/bin/sh"`, `args: ["-c", <команда>]`, `cwd`, `env` (`[{name, value}]`: `exec.env` и `exec.secrets`, §4.5), `outputByteLimit` = `ExecOptions.outputByteLimit` (1 МиБ) | 30 с | `Err(ExecError.spawnFailed)`; запрос брошен, поздний `terminalId` → `terminal/release` (ниже) |
| `terminal/wait_for_exit` | после `create` | нет собственного; ограничен таймаутом `exec` (по умолчанию 120 с) | `terminal/kill` → `terminal/output` → `terminal/release`, `Err(ExecError.timeout)` с хвостом |
| `terminal/output` | после выхода или kill | 30 с | результат без вывода с пометкой |
| `terminal/kill` | отмена или таймаут | 10 с | лог, переход к `release` |
| `terminal/release` | всегда в конце (ENV-7) | 10 с | лог `acp.terminal.release_failed` |
| `session/request_permission` | `PermissionGate.request` | нет (ждёт человека); `permissions.timeout` в конфиге включает его | отмена хода, ожидание переподключения или таймаут → `cancelled` → отказ |

Ответы на `fs/read_text_file`, `terminal/create`, `terminal/wait_for_exit` и `terminal/output`
окружение разбирает терпимо к незнакомым корневым полям (`decodeAcpResult`): лишнее поле не теряет созданный терминал и результат команды. Ответ без
обязательного поля или с неверным типом — значение ошибки `malformed <метод> response: …`, а не
исключение: `readText` — `FileError(io)`, `terminal/create` — `spawnFailed`, `wait_for_exit` —
`unknown` с хвостом вывода, `terminal/output` — результат `exec` без вывода с пометкой, а у опроса
фоновой задачи — `unknown`, и состояние задачи не меняется. Тело ответов на `fs/write_text_file`,
`terminal/kill` и `terminal/release` не читается: успех — любой ответ без ошибки. Ответ
`session/request_permission` разбирается строго: незнакомое поле — отказ.

Те же запросы `terminal/*` отправляет встроенный агент при правиле 4 §13.1 (`shellThroughClient`):
`fs/*` при этом клиенту не уходят. Клиент запускает такой процесс раннером хоста из моста
`codelab_embedded` (`hostProcessLauncher`: минимальное окружение ENV-6, `cwd` — путь ОС в проводной
форме, остановка дерева ENV-5, сырой код выхода), а не раннером приложения (change
`show-embedded-exec-output`, D4, D6).

Ошибка JSON-RPC от клиента на `fs/*` (например, `-32602` «path outside cwd») — `Err(FileError)`
с текстом ошибки клиента; ход продолжается.

**Соединение терминала.** Все шаги `exec` после `terminal/create` идут по соединению, создавшему
терминал, даже если сессию уже подхватило другое (`reattach`): `terminalId` действует только на нём.
После разрыва шаги сразу завершаются `ClientDisconnected`, кадров новому клиенту нет (change
`handle-late-terminal-create`, D10; у фоновых задач — `add-background-jobs`, D15.1). Блок
`terminal` в кадрах вызова тоже показывается только создавшему соединению (D12).

**Поздний ответ на `terminal/create`** (change `handle-late-terminal-create`, D1–D9). Ожидание
`terminal/create` может прекратиться раньше ответа клиента: истёк таймаут или отменён ход. Отозвать
запрос в ACP нечем, а клиент мог уже запустить команду. Такой запрос *брошен*: `PendingRequests`
соединения помнит его id и `sessionId` из параметров (без команды, `cwd` и `env`: там секреты), не
больше 64 записей на соединение. При переполнении вытесняется самая старая запись с логом. Поздний
успешный ответ с `terminalId` сразу даёт `terminal/release` по тому же соединению с тем же
`sessionId` (таймаут `terminalRelease`). `terminal/kill` не нужен: по `10-Terminal.md` release сам
завершает работающую команду. Сбой release пишется `acp.terminal.release_failed`. Поздняя ошибка и
`result` без `terminalId` только снимают учёт. Каждый исход пишется `acp.terminal.late_create`
(`session_id`, `request_id`, `terminal_id`, `outcome`: `release` | `rejected` | `malformed` |
`evicted`). Разрыв соединения очищает учёт без кадров. Единственный путь `terminal/create` —
`ClientRequests.createTerminal`: им пользуются `exec` и запуск фоновой задачи в терминале клиента.
Результат вызова для модели не меняется.

Запрос разрешения (поля — `RequestPermissionRequest`, `ToolCallUpdate`, `PermissionOption`):

```json
{"jsonrpc":"2.0","id":"perm-3","method":"session/request_permission","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","toolCall":{"toolCallId":"call_2","title":"Edit README.md","kind":"edit","status":"pending","rawInput":{"path":"README.md","oldText":"foo","newText":"bar"},"locations":[{"path":"/work/demo/README.md","line":3}],"content":[{"type":"diff","path":"/work/demo/README.md","oldText":"# foo\n","newText":"# bar\n"}]},"options":[{"optionId":"allow_once","name":"Allow once","kind":"allow_once"},{"optionId":"allow_always","name":"Always allow README.md","kind":"allow_always"},{"optionId":"reject_once","name":"Reject","kind":"reject_once"},{"optionId":"reject_always","name":"Always reject README.md","kind":"reject_always"}]}}
{"jsonrpc":"2.0","id":"perm-3","result":{"outcome":{"outcome":"selected","optionId":"allow_once"}}}
```

`name` варианта «всегда» называет шаблон (`permissionPattern`, §7), чтобы пользователь видел
область действия решения. Для критической команды (§7.6) варианта `allow_always` нет
(`allowAlwaysOffered: false`), а `reason` идёт первым текстовым блоком `content`. Решения
`allow_always`/`reject_always` действуют до закрытия сессии и в журнал не пишутся: после
`session/load` агент спросит снова. `optionId` неизвестен → отказ с логом. Исход `cancelled` → отказ.
JSON-RPC id исходящих запросов — строки `perm-<n>`, `fs-<n>`, `term-<n>` с счётчиком на
соединение: они не пересекаются с числовыми id клиента.

## 13.10. Правила протокольного уровня

**Владелец сессии** (`add-agent-remote-exec`, D4). Для всех транспортов управляет
сессией соединение, создавшее её или последним успешно загрузившее её. Сервер
проверяет владение синхронно до первого `await`. Чужая или отсоединённая сессия
для `session/prompt`, `session/set_mode`, `session/set_config_option` и
`_codelab/session/usage/ledger` даёт `-32002` с `data.codelab.reason: "sessionNotOwned"`.
Чужой `session/cancel` не отменяет ход, на запрос сервер отвечает `null`.
У `_codelab/background/kill` сохраняется отдельный отказ без раскрытия сессии.

`session/list` и `session/load` не требуют владения. Загрузка передаёт владение
с сохранением проверки `sessionBusy`. Уже принятый запрос завершает работу
и получает ответ на исходном соединении. Уведомления о смене режима и опций
получает текущий владелец. События отказа и передачи владения описаны в §12.3.

| Правило | Поведение |
|---|---|
| Плохой кадр не убивает соединение | неразбираемый JSON → ответ `-32700` с `id: null`; не JSON-RPC 2.0 → `-32600`; неизвестный метод запроса → `-32601`; неизвестное уведомление → лог и игнор; параметры не проходят декодер `codelab_acp_protocol` → `-32602`. Соединение и активные ходы живут (ACP-4) |
| Ответ на неизвестный id | лог `acp.frame.bad`, игнор; исключение — брошенный `terminal/create`: поздний ответ даёт `acp.terminal.late_create` и при `terminalId` — `terminal/release` (§13.9) |
| Исключение обработчика | `-32603`, стек в лог, соединение живёт |
| Порядок | все кадры соединения — через одну `OutboundQueue`; ответ на `session/prompt` — после последнего уведомления хода; ответ `session/load` — после реплея |
| Сбой отправки | исключение транспорта при записи → соединение `detached`; ход продолжает работу и пишет журнал; уведомления копятся только как события ядра (не кадры) |
| Отсоединение | EOF stdin или закрытие WebSocket → соединение отвечает на уже прочитанные запросы, отправляет очередь и закрывает транспорт (у stdio выход живёт дольше входа: `echo '{…}' \| codelab-agent serve --stdio` ждёт ответа после EOF); сессии → `detached` на `detachGrace` (по умолчанию `AcpAgentServer` — 30 с; бинарь `codelab-agent` в MVP задаёт ноль, см. конец строки); после MVP — только когда отсоединились все соединения, подключённые к сессии (§17.6.9): отсоединение одного клиента ход не отменяет. Если за это время сессию загрузили новым соединением — переподключение (§13.5, шаг 3b). Иначе: активный ход отменяется (`cancelled`), ожидающие разрешения → `cancelled`. Для stdio отсоединение означает конец процесса агента, поэтому grace не ждётся. После MVP окончательное отсоединение (grace истёк) закрывает сессию `AgentSession.close`, что останавливает фоновые команды (§17.9.9). Сессия, открытая с `_meta.codelab.sealOnClose: true`, закрывается сразу при отсоединении открывшего её соединения, без `detachGrace`, с `seal: true` (§8.5.1), если других подключённых соединений нет. Бинарь `codelab-agent` в MVP задаёт `detachGrace` ноль и для WebSocket: ход без клиента не может исполнять `fs/*` и `terminal/*`, а клиент MVP не читает `turnEnded` (change `cancel-turn-on-ws-disconnect`); переподключение хода включается после MVP |
| Повторная доставка разрешения | при переподключении неотвеченный `session/request_permission` отправляется новым запросом на новом соединении с тем же `toolCallId`; счётчик JSON-RPC id — на соединение (§13.9), значение id может совпасть с прежним; решение принимается один раз (PERM-4; D44 change `add-subagents-and-tasks`) |
| Безопасное завершение | `shutdown()`: новые запросы → `-32603` «shutting down»; ожидающие разрешения → `cancelled`; активные ходы отменяются и дожидаются `TurnEnded` (не дольше `grace`); журналы дописываются; после MVP освобождаются lease сессий (§17.6.8); затем `transport.close()` |
| Нет тихих no-op | `session/cancel` без хода, `session/prompt` при активном ходе, ответ на устаревший запрос — каждое логируется отдельным событием |
| MCP по WebSocket | в `codelab-agent serve --ws` без `--local-exec` capability `mcp` выключена: серверы `mcpServers` пропускаются `mcp.server.skipped` с причиной профиля, `mcpCapabilities.http: false`; держатель токена WebSocket не может запускать команды на машине агента (отклонение §13.15, D3 change `add-agent-mcp-client`) |

**Коды ошибок:**

| Код | Когда |
|---|---|
| `-32700` Parse error | кадр не JSON |
| `-32600` Invalid request | не JSON-RPC 2.0; повторный `initialize`; `session/*` до `initialize` |
| `-32601` Method not found | метод не реализован (`authenticate`; `session/set_mode` до OpenSpec change; после MVP `_codelab/session/steer` при `steering.enabled = false`, §17.7.3.1) |
| `-32602` Invalid params | параметры не декодируются; `cwd` не абсолютный; неизвестный режим или значение опции; неверный `cursor`; ход уже идёт (`data.codelab.reason: "turnActive"`); сессия занята (`"sessionBusy"`: в MVP — `session/load` во время хода в другом соединении; после MVP — только `_codelab/session/steer` из другого соединения, §17.7.3.1); после MVP — `session/load` дочерней сессии субагента (`"subagentSession"`, §17.3.6); `session/load` сессии, открытой на запись другим процессом (`"sessionLocked"` с `owner`, §17.6.10); операция записи в сессии только для чтения (`"readOnly"`); методы `_codelab/session/*` — `"invalidTarget"`, `"invalidTitle"`, `"sessionNotLoaded"` (§17.6.10); `_codelab/session/steer` — `"noActiveTurn"`, `"steerLimit"`, `"steerTooLarge"`, `"steeringDisabled"` (§17.7.2.2) |
| `-32603` Internal error | исключение обработчика; ход завершился `failed` (§13.8), после MVP в том числе из-за потери lease (`data.codelab.reason: "leaseLost"`, §17.6.8); `shutdown` |
| `-32002` Resource not found | неизвестный `sessionId` |
| `-32000` Authentication required | зарезервирован; в MVP не используется |

Свои коды в диапазоне `-32000…-32099` не вводятся: причина уточняется полем
`data.codelab.reason`.

**Коды выхода `codelab -p`** вычисляются из ответа на `session/prompt` и событий, а не из текста
транскрипта:

| Итог | Код |
|---|---|
| `end_turn` и есть хотя бы один `agent_message_chunk` (в том числе заметка о пустом ответе, §5.4.1) | `0` |
| `end_turn` без текста ответа; `max_tokens`, `max_turn_requests`, `refusal`; JSON-RPC ошибка на `session/prompt`; обрыв соединения | `1` |
| после MVP: `end_turn` с `_meta.codelab.held` — ответ ожидает одобрения, а одобрить некому (§17.12.4) | `1` |
| неверные аргументы командной строки или конфиг | `64` |
| `cancelled` по SIGINT (Ctrl+C) или `--timeout` | `130` |
| после MVP: истёк срок `--deadline` у агента без `/timer` — CLI отправил `session/cancel` (§17.12.5) | `130` |
| SIGTERM: ход отменён, транспорт закрыт | `143` |

Таблица совпадает с целью H-02 и с dart-agent-and-clients §9.11 ([`09-11-stage-6-cli-mvp.md`](../dart-agent-and-clients/09-11-stage-6-cli-mvp.md));
причина остановки печатается в stderr (и в `stream-json` — `turn_end.stopReason`,
dart-agent-and-clients §12.5), поэтому отдельные коды для
`max_tokens` и `refusal` не нужны. Истёкший `--drain-timeout` заменяет `0` на `1` (§17.3.9).

## 13.11. InProcessAcpLink

Встроенный режим соединяет `AcpClientApplication` клиента и `AcpAgentServer` парой транспортов в
памяти: `InProcessAcpLink` с концами `client` и `agent` (этап 7, dart-agent-and-clients §9.12). Оба
конца — `InProcessAcpTransport`, реализация существующего интерфейса `AcpTransport`
([`acp_transport.dart`](../../../../packages/dart/codelab_acp_transports/lib/src/acp_transport.dart)):
сообщения передаются объектами `JsonRpcMessage` без кодирования в текст.

Код — [`packages/dart/codelab_acp_transports/lib/src/in_process_acp_transport.dart`](../../../../packages/dart/codelab_acp_transports/lib/src/in_process_acp_transport.dart),
экспорт из основного web-безопасного бареля `package:codelab_acp_transports/codelab_acp_transports.dart`.
Эскиза кода здесь нет: эскиз, план этапа, тестовая копия и реализация расходились, и каждое решение
приходилось переносить в четыре места. Поведение задаёт требование «Пара транспортов в памяти»
спецификации `agent-transports`, решения и альтернативы — design.md change
`add-in-process-acp-transport` (D2–D4, D9).

Правила:

* Доставка асинхронная, по одному сообщению, в порядке `send`: семантика та же, что у
  stdio-кадров, а обработчики не вызываются изнутри `send` другой стороны.
* Каждое сообщение во всех сборках копируется глубоко, как JSON-дерево — `params`, `result` и
  `error.data`: стороны не делят изменяемые `Map`/`List`, получатель видит неизменяемые копии.
  Код, который правит полученные `params`/`result` на месте, на проводе работает, а здесь падает с
  `UnsupportedError` — такие места копируют данные перед правкой. Выключателя копии нет (D9):
  сравнение без копии для замера 7.8, если понадобится, вводит change `add-embedded-agent-mode`.
* Не-JSON значение (`DateTime`, объект домена, объект с `toJson`, ключ `Map` не строкой, `NaN`,
  `±Infinity`) и любая другая ошибка копирования (цикл в `params` → `StackOverflowError`, исключение
  из итератора пользовательского `Map`) дают `AcpTransportException` с кодом `sendFailed` на
  отправляющей стороне, как на проводе. Сообщение не доставляется, состояние не меняется,
  соединение живёт. Текст ошибки общий для всех причин: без значения, без текста исходной ошибки и
  без `cause`.
* `send` на конце не в состоянии `connected` (до `start()`, после `close()`, после закрытия другого
  конца) — `sendFailed`; `start()` закрытого или упавшего конца — `closed`.
* Сообщение, пришедшее до `start()` получателя или до **первого** подписчика его `inbound`,
  буферизуется и выдаётся по порядку, когда конец в `connected` и подписчик есть: агент может
  ответить раньше, чем клиент запустил свой конец, а `AcpAgentServer.serve` подписывается после
  `await start()`. Буфер держится только до первого подписчика: если подписчик уже был, а сейчас
  подписчиков нет, сообщение выбрасывается, как у широковещательного потока; подписавшийся позже
  получает только новые сообщения. Размер буфера не ограничен — конец, который не запускают, держит
  память до закрытия.
* Закрытие одного конца переводит другой в `failed` с `disconnected` и закрывает его `inbound` —
  как EOF у stdio, после сообщений, отправленных до `close()`; сервер отрабатывает отсоединение по
  §13.10. Если выдать их некому (второй конец не запущен или без первого подписчика), буфер
  выбрасывается, а второй конец перед `failure` пишет в `events` одну диагностику `warning` с числом
  выброшенных сообщений, без методов, id и содержимого. `events` широковещательный: её видят те, кто
  подписан на момент закрытия (клиент подписывается до `start()`).
* Повторный `close()` ничего не делает; `close()` упавшего конца переводит его в `closed`. Свой
  невыданный буфер при `close()` выбрасывается без диагностики.
* Сообщение, доставка которого пришлась на конец, закрытый владельцем, выбрасывается без исключения
  у отправителя и без диагностики: `events` этого конца закрыт, наблюдать некому.
* `codelab_embedded` создаёт `InProcessAcpLink()`, отдаёт `link.client` `AcpClientApplication`,
  а `link.agent` — `AcpAgentServer.serve`.

## 13.12. Расширения протокола (каждое — через OpenSpec change)

Расширения этапа 4 — `outcome`, `budgetExceeded`, `data.codelab`, `turnEnded`, `critical` — вводит
OpenSpec change `add-dart-agent-acp-server` (design.md, D10); фикстуры, которые их ожидают,
объявляют `extensions` (FIX-4).

| Расширение | Где | Зачем |
|---|---|---|
| `_meta.codelab.outcome` = `cancelled` / `rejected` / `interrupted` | `tool_call`, `tool_call_update` со `status: failed` | доменный исход, которого нет в `ToolCallStatus` |
| `_meta.codelab.budgetExceeded` | ответ `session/prompt` с `max_turn_requests` | какой лимит бюджета сработал (`BudgetLimit`); значение `deadline` — после MVP (§17.12.5) |
| `_meta.codelab.held` | ответ `session/prompt` с `end_turn` и `agent_message_chunk` реплея с `{reason, approved}` (§17.12.4) | ответ ожидает одобрения (после MVP) |
| `data.codelab` (`errorClass`, `message`, `retryable`, `reason`) | JSON-RPC ошибки | машиночитаемая причина |
| `data.codelab.rateLimit` `{kind, provider, model, retryAfterMs, resetAt, window}` (после MVP, OpenSpec `add-rate-limit-info`) | JSON-RPC ошибка `-32603` на `session/prompt` с `errorClass: "rateLimited"` | клиент локализует сообщение о лимите и показывает время сброса (L-32, §17.10.4.1) |
| `_meta.codelab.turnEnded` | `session_info_update` после переподключения | итог хода, ответ на который отправить некуда |
| `_meta.codelab.critical` (`critical`, `label`) | `toolCall` в `session/request_permission` с `criticalLabel`: критическая команда (§7.6) и правка конфигурации агента (§7.6.1, PERM-11; change `mark-agent-config-edits-critical`) (§7.8) | клиент выделяет опасный вызов, headless `allow-all` его отклоняет; `allow_always` не предлагается |
| `SetSessionModeRequest` в `codelab_acp_protocol` | кодек | метод уже есть в спецификации, нет в модели |
| `clientCapabilities._meta.codelab` (change `add-subagents-and-tasks`) | `initialize`, запрос клиента | клиент CodeLab просит блок объявлений агента; без него ответ `initialize` не меняется |
| capability `subagents: {"version", "maxDepth"}`, `subagentToolCalls: {"version"}`, `tasks: {"version"}` (change `add-subagents-and-tasks`) | `agentCapabilities._meta.codelab` в `initialize` | агент поддерживает `agent` с вложенностью до `maxDepth` и `_meta.codelab.task` у plan entries; `tasks` объявляется всегда, `subagents` и `subagentToolCalls` — при `subagents.enabled` (`agent_server.dart`) |
| `_meta.codelab.subagent` `{id, type, description, depth, path, parentToolCallId}` (тип субагента везде — `type`, решение пользователя 2026-11-10) (change `add-subagents-and-tasks`, §17.3.7) | `toolCall` в `session/request_permission` от потомка; первый `tool_call` вызова `agent` вживую и при реплее — всегда `{id, type}` (D28); финальный `tool_call_update` вызова `agent` — всегда `{id, summary: {toolCalls, tokens: {input, output}, durationMs}}`, при `failed` ещё `failure` | связь запроса с вызовом `agent` корневой сессии и с потомком любой глубины; смысл задаёт вид кадра: в запросе разрешения — спрашивающий потомок, в `tool_call`/`tool_call_update` — запущенный субагент; клиент не сливает их (D43, п. 1 change); итог ребёнка с потомками для строки «N tool calls · N.Nk tokens · время» (D24) |
| `_meta.codelab.parentToolCallId` (change `add-subagents-and-tasks`, §17.3.7) | `tool_call`, `tool_call_update` вызовов потомков — только клиенту с `clientCapabilities._meta.codelab.subagentToolCalls`, вживую и при реплее | шаги потомков деревом: клиент вкладывает вызов в строку вызова `agent` с этим id |
| `_meta.codelab.task` `{id, owner, blockedBy}` (change `add-subagents-and-tasks`, §17.16.5) | entries `plan` вживую и при реплее | id, владелец и зависимости пункта списка задач; без расширения — обычный план |
| `_meta.codelab.taskChange` `{op, actor, toolCallId?, changed, deleted}` (change `add-subagents-and-tasks`, D35, §17.16.5) | `plan` вживую; при реплее нет | операция, изменившая список, и вызов `task_*`, который её сделал; без ключа клиент показывает обычный план и обычные строки вызовов |
| capability `subagentBoard` (после MVP) | `clientCapabilities._meta.codelab`, `agentCapabilities._meta.codelab` в `initialize` | согласование доски субагентов (U-21) |
| `_codelab/subagents/update`, `/list`, `/cancel`, `/history` (после MVP) | уведомление и методы | доска субагентов: снимки, отмена ребёнка, реплей журнала ребёнка (§17.3.7); `pendingNotices` для фонового режима (§17.3.8); поля снимка `run`, `followUps` и `_meta.codelab.subagentRun` в `/history` (§17.3.8.1) |
| capability `subagentWake` и `_meta.codelab.wake: true` на `session/prompt` с `prompt: []` (после MVP) | `clientCapabilities._meta.codelab`, `agentCapabilities._meta.codelab` в `initialize`; `session/prompt` | пробуждение: клиент открывает ход только для доставки уведомлений фоновых субагентов; агент сам ход не начинает (§17.3.8, SUB-13) |
| `data.codelab.reason: "subagentSession"` (после MVP) | ошибка `-32602` на `session/load` дочерней сессии | история ребёнка открывается только через родителя (§17.3.6) |
| `_meta.codelab.spill: {"path", "bytes", "lines"}` (после 9, §17.4.5) | `tool_call_update` и `tool_call` реплея с вынесенным результатом | клиент показывает «полный вывод: <путь>» без разбора текста маркера; без расширения путь виден в `content` |
| capability `sessionTree: {"version": 1}` (после MVP, §17.6.10) | `agentCapabilities._meta.codelab` в `initialize` | агент принимает методы `_codelab/session/*` |
| `_codelab/session/branches`, `/leaf`, `/rewind`, `/fork`, `/label` (после MVP) | методы клиент → агент | список веток, переключение, перемотка, fork, метки со структурированным ответом (§17.6.10); без расширения — агентские slash-команды (SESM-14). **Коллизия имени разрешена (change `add-session-management-actions`, D16):** `_codelab/session/rename` принадлежит capability `sessionActions` (волна 1, строки ниже), поэтому `sessionTree` его **не содержит** — набор добавляет только методы дерева. Структурированный ответ rename, если понадобится волне 2, — forward-compatible расширение результата того же метода под `sessionActions`, а не второй контракт под `sessionTree` (две capability на один метод неоднозначны, ACP-2) |
| `_meta.codelab.openMode` (после MVP) | параметры `session/load` | режим открытия: `write`, `readOnlyIfLocked`, `readOnly` (§17.6.8) |
| `_meta.codelab.readOnly`, `_meta.codelab.branchChanged` (после MVP) | ответ `session/load`; `session_info_update` | режим только чтения и его владелец; смена ветки — клиент перезагружает сессию (§17.6.10) |
| `_meta.codelab.recordId`, `_meta.codelab.userMessageId` (после MVP) | `user_message_chunk`/`agent_message_chunk` реплея и эхо промпта; ответ `session/prompt` | id записей для «перемотать сюда» (§17.6.10) |
| `_meta.codelab.forkedFrom`, `_meta.codelab.lease` (после MVP) | элементы `session/list`; ответ `session/load` (`forkedFrom`) | ссылка на исходную сессию; сессия открыта на запись другим процессом (§17.6.10) |
| `data.codelab.reason`: `sessionLocked` (с `owner`), `readOnly`, `leaseLost`, `invalidTarget`, `invalidTitle`, `sessionNotLoaded` (после MVP) | ошибки `-32602` (`leaseLost` — `-32603`) | причины отказа операций §17.6 |
| capability `steering: {"maxBytes", "maxPending"}` (после MVP, §17.7.2.2) | `agentCapabilities._meta.codelab` в `initialize` | агент принимает `_codelab/session/steer`; нет поля — клиент не шлёт steering (STEER-11) |
| `_codelab/session/steer` (после MVP) | метод клиент → агент; ответ `{accepted, steerId, position, phase}` | сообщение пользователя посреди хода, доставляется на границе шага (§17.7.3) |
| `_meta.codelab.steer: {"id"}` (после MVP) | `user_message_chunk` вживую и при реплее | момент и место доставки steering (§17.7.5) |
| `_meta.codelab.steerReturned` (после MVP) | ответ `session/prompt` (`data.codelab` при ошибке); `_meta.codelab.turnEnded` | принятые, но не доставленные steering-сообщения (§17.7.3.3) |
| `data.codelab.reason`: `noActiveTurn`, `steerLimit`, `steerTooLarge`, `steeringDisabled`, `sessionBusy` (после MVP) | ошибка `-32602` на `_codelab/session/steer` | причина отказа steering (§17.7.2.2) |
| capability `jobs: {"version": 1}` и `jobBoard` (после MVP, §17.9.11) | `agentCapabilities._meta.codelab`, `clientCapabilities._meta.codelab` в `initialize` | согласование доски фоновых команд |
| `_codelab/jobs/update`, `/list`, `/output`, `/kill` (после MVP) | уведомление и методы | снимки задач, `pendingNotices` (сумма с субагентами), чтение вывода, остановка (`reason: "drain"` для headless). **Согласование с `background` (change `stream-background-job-output`, D19, решение пользователя 2026-12-13, Q14):** одно действие — один метод. Change `add-subagent-board` при создании убирает `_codelab/jobs/kill` из этого резерва и останавливает задачи через `_codelab/background/kill` (§13.12.1; `reason: "drain"` добавляется туда позже необязательным параметром без смены `version`); хвост вывода доска берёт из `_codelab/background/output` или терминала клиента, `_codelab/jobs/output` остаётся в резерве только для чтения с произвольной позиции. Сам change доски `stream-background-job-output` не правит |
| `_meta.codelab.job: {id, state, exitCode}` (после MVP) | `tool_call_update` вызова `exec` после завершения задачи, в том числе вне хода | итог фоновой команды на исходном вызове; итог для карточки `exec` раньше дают `_codelab/background/exit` и `state` в `_meta.codelab.background` реплея (§13.12.1), поэтому форму `_meta.codelab.job` доска пересматривает сама (change `stream-background-job-output`, D19) |
| `_meta.codelab.sealOnClose: true` (после MVP, §8.5.1) | параметры `session/new`, `session/load` | headless-клиент: закрыть и запечатать сессию при отсоединении (S-15) |
| `_meta.codelab.titleSource` (после MVP, §8.10.2) | элементы `session/list` | откуда заголовок; клиент `--session` не сопоставляет заголовки `derived` |
| capability `sessionSearch: {"version": 1, "maxLimit", "scopes"}` (после MVP, §17.6.17) | `agentCapabilities._meta.codelab` в `initialize` | агент принимает `_codelab/session/search`; нет поля — клиент фильтрует только по заголовку и дате (D-17) |
| `_codelab/session/search` (после MVP) | метод клиент → агент; ответ `{results, nextCursor?, truncated, scanned}` | поиск по тексту сообщений `user`/`assistant` сессий папки или всех папок, сниппеты после `Redactor`, бюджет 200 журналов / 256 МиБ / 2 с (§17.6.17) |
| `data.codelab.reason`: `invalidQuery`, `searchScopeDenied`, `searchBusy` (после MVP) | ошибка `-32602` на `_codelab/session/search` | причина отказа поиска (§17.6.17) |
| capability `ask: {"version": 1}` (после MVP) | `clientCapabilities._meta.codelab` в `initialize` | клиент показывает вопросы `ask` (T-22) |
| `_codelab/ask` (после MVP) | запрос агент → клиент; ответ `{outcome, answers}` | структурные вопросы, правило ответа `cancelled` после `session/cancel` (§17.11.7) |
| `_meta.codelab.replayWindow: {"omittedRecords", "firstRecordId"}` (после 9, §17.13.2) | первое `agent_message_chunk` реплея окна | клиент показывает «загрузить раньше» без разбора текста; без расширения виден текст маркера |
| capability `usage: {"version": 1}` (change `add-usage-extension`, D3) | `clientCapabilities._meta.codelab`, `agentCapabilities._meta.codelab` в `initialize` | клиент понимает `_codelab/session/usage`; агент объявляет ключ всегда, когда отвечает блоком D9 |
| `_codelab/session/usage` (change `add-usage-extension`, D1, D2; соответствие `15-Extensibility.md` — D17) | уведомление агент → клиент, только соединениям, объявившим `usage`; поводы `step`, `turn` (до ответа `session/prompt`), `compaction`, `load` (после ответа `session/load`, change `add-usage-ledger`, D8), `compactionDiscarded` (проход сжатия отброшен после оплаченного вызова суммаризатора, change `fix-discarded-compaction-usage`, D5; клиент v1 принимает его как незнакомый повод — снимок без шага) | снимок usage шага, хода и сессии (`tokens`, `cost` десятичной строкой с `currency`, `steps`, `turns`, `partial`), заполнение контекста (`used`, `size`, `compactAt`) и `seq` сессии для идемпотентности; для строки статуса клиента (L-11, U-13, D-09, §12.6); необязательное поле `budget` в снимках `step` и `turn` — прогресс бюджета хода C-13 (`steps`, `tokens`, `cost`, `duration` с `used` и `limit`) из `StepEnded`/`TurnEnded` (§5.2), только при заданных `max_tokens`, `max_cost` или `max_duration`, в снимках `compaction`, `compactionDiscarded` и `load` его нет, без смены версии `usage` по правилу совместимости D2 change `add-usage-extension` (change `add-desktop-usage-pane`, D7); невалидный `max_cost` (NaN, бесконечность, отрицательный, не представимый целыми микродолларами) — подполя `cost` нет, а без других необязательных лимитов нет и поля `budget`; новых корневых полей и видов `sessionUpdate` нет |
| capability `usageLedger: {"version": 1}` (change `add-usage-ledger`, D7) | `agentCapabilities._meta.codelab` в `initialize` | агент принимает `_codelab/session/usage/ledger`; объявляется всегда, когда агент отвечает блоком D9; клиент ключ не объявляет |
| `_codelab/session/usage/ledger` (change `add-usage-ledger`, D6; соответствие «Custom Requests» `15-Extensibility.md`: имя с `_`, ответ с тем же `id`, поддержка объявлена ключом) | запрос клиент → агент `{sessionId, rebuild?}`; ответ `{sessionId, seq, ledger, total, turns, models, subagents?, summaries?, currency?}`; `summaries` с необязательным целым `discarded` — число отброшенных вызовов суммаризатора, только при ненулевом значении, без смены `usageLedger.version` (change `fix-discarded-compaction-usage`, D5) | журнал usage сессии по ходам и шагам (§12.6.1) для панели Usage (D-09, L-29); деньги и причины — правила `_codelab/session/usage`; незнакомая сессия — `-32002`, сбой свёртки — `-32603` с `data.codelab.reason: "usageLedgerFailed"`; агент без ключа отвечает `-32601`; одновременные запросы сессии склеиваются в одно построение, присоединившийся пишет debug `acp.usage.ledger.coalesced {session_id, rebuild}` (без токенов, денег и подписей) |
| capability `sessionActions: {"version": 1}` (change `add-session-management-actions`, D3) | `clientCapabilities._meta.codelab`, `agentCapabilities._meta.codelab` в `initialize` | by-id действия над сессией без её загрузки; агент эхом подтверждает ключ, **только если** клиент объявил его целым `version == 1` (строгое сравнение D9) **и** у агента включён `sessionPersistence` (без него нет `list`/`loadSession`, нечего действовать by-id; D3/D17). Одно согласование покрывает `_codelab/session/rename`, `_codelab/session/archive`, `_codelab/session/delete` и признак `archived` в `session/list`/`session_info_update`. Внутрисессионный ярлык `/rename` объявляется отдельно, обычной командой `available_commands` (§13.4), и **всегда** — он не зависит от `sessionActions`/`sessionPersistence` (живой ярлык над загруженной сессией, D17) |
| `_codelab/session/rename`, `_codelab/session/archive`, `_codelab/session/delete` (change `add-session-management-actions`, D1, D2, D4; соответствие «Custom Requests» `15-Extensibility.md`: имя с `_`, params в `_meta`/без новых базовых полей) | методы клиент → агент; params сырым map в `codelab_agent_acp`/`codelab_client_acp` без типов в `codelab_acp_protocol` (образец `usageLedger`, D2); ответ — пустой результат | `rename {sessionId, cwd, title}` → `AgentRuntime.renameSession` (пустой `title` → `-32602`); `archive {sessionId, cwd, archived}` → `AgentRuntime.archiveSession` (запись `custom codelab.archived`); `delete {sessionId, cwd}` → `AgentRuntime.deleteSession`. Все три — без загрузки сессии (D14), допустимы во время хода, кроме `delete` занятой (`-32602` с `data.codelab.reason: "sessionBusy"`). Коды (матрица D5): не ULID `sessionId`/неабсолютный `cwd`/пустой `title` → `-32602`; `rename`/`archive` несуществующей сессии (валидный ULID, в хранилище нет) → `-32002`; `delete` несуществующей — пустой результат (идемпотентно, не `-32002`); отказ хранилища → `-32603`; расширение не согласовано → `-32601`. Сервер ищет сессию по id и проверяет абсолютность `cwd`. При заданных `workspaceRoots` перед каждым действием он проверяет папку запроса и через `admitJournalCwd` исходную папку журнала (§13.5), даже для открытой сессии. Выход за корни даёт `-32602` с причиной `cwdOutsideWorkspaceRoots` без изменения журнала и закрытия сессии. Как инструмент модели не доступны |
| `_meta.codelab.archived` (change `add-session-management-actions`, D4, D20) | элементы `session/list`; `session_info_update` — **только** при согласованном `sessionActions` | `bool` из `summarize` (§8.10, custom `codelab.archived` latest-wins); без согласования поля нет и ответ прежний (`15-Extensibility.md`). Кадры заголовка и архива раздельны: `SessionTitleChanged`/реплей дают title-only `session_info_update` без этого ключа, `SessionArchivedChanged` — кадр с ключом без `title`. **Чтение клиентом различается по типу кадра (D20):** в элементе `session/list` (полный снимок) отсутствие ключа → `false`; в `session_info_update` (дельта) отсутствие ключа → «без изменений», иначе title-only кадр rename разархивировал бы сессию. Дельта-правило для ключа расширения `_meta.codelab.archived` задаёт `sessionActions` по аналогии с частичным обновлением ACP (`17-Schema.md` «All fields are optional…» — об объявленных `title`/`updatedAt`; для `_meta` ACP допущений не делает, `15-Extensibility.md`) |
| capability `background: {"version": 1}` (change `stream-background-job-output`, итерация 1, D14; реализовано, влито в `develop`, PR #632) | `clientCapabilities._meta.codelab`, `agentCapabilities._meta.codelab` в `initialize` | модель B: клиент показывает вывод фоновых задач на машине агента и останавливает задачи пользователем; агент эхом подтверждает ключ, только если клиент объявил его целым `version == 1`. Подробно — §13.12.1 |
| `_meta.codelab.background: {jobId, kind, state?}` (change `stream-background-job-output`, D14; реализовано, влито в `develop`) | финальный `tool_call_update` вызова `exec`, давшего `JobStarted` (`{jobId, kind}`); `tool_call` этого вызова при реплее `session/load` (ещё `state` последней записи `job`) — только при согласованном `background` | привязка карточки вызова `exec` к задаче: клиент выбирает источник вывода по `kind` и останавливает задачу по `jobId` (§13.12.1) |
| `_codelab/background/output`, `_codelab/background/exit` (change `stream-background-job-output`, D14; реализовано, влито в `develop`) | уведомления **агент → клиент**, только задачи `kind: local`, только соединению, к которому сессия привязана | вывод (`offset` в байтах UTF-8, `text`) и итог фоновой задачи на машине агента (например, встроенный агент с локальным исполнением); объединение ≤ 1 уведомления в 50 мс и ≤ 64 КиБ, курсор по кольцу без очереди, догон после `session/load` (§13.12.1) |
| `_codelab/background/kill` (change `stream-background-job-output`, D14; реализовано, влито в `develop`) | запрос **клиент → агент** `{sessionId, jobId}` → `{state}` | остановка задачи пользователем для задач обеих моделей (`JobKillReason.user`, `killedBy: "user"`, уведомление модели); ошибки `-32601`, `-32002`, `-32602` с `data.codelab.reason: "unknownJob"` (§13.12.1). Единственный метод остановки задачи пользователем, в том числе для будущей доски (D19, строка `_codelab/jobs/*` выше) |
| capability `terminalEvents: {"version": 1}` (change `stream-background-job-output`, итерация 2, D4; реализовано, влито в `develop`, PR #633, вместе с исправлениями ревью — задача 2.10e) | `clientCapabilities._meta.codelab` (только вместе с `terminal: true`), `agentCapabilities._meta.codelab` в `initialize` | модель A: терминал клиента сообщает агенту вывод и выход фоновой задачи без опроса `terminal/output` (§13.12.1) |
| `_meta.codelab.terminalEvents: {"stream"}` (change `stream-background-job-output`, D4; реализовано итерацией 2) | запрос `terminal/create` фоновой задачи — только при согласованном `terminalEvents`; ответ `terminal/create` не меняется (`pid` версия 1 не несёт, решение Q11) | подписка на поток одного терминала; `stream` выдаёт реестр потоков соединения счётчиком `ts-<n>` и регистрирует до отправки запроса; при неуспехе `terminal/create` поток снимается с реестра |
| `_codelab/terminal/output`, `_codelab/terminal/exit` (change `stream-background-job-output`, D4; реализовано итерацией 2) | уведомления **клиент → агент**; пространство `_codelab/terminal/*` закреплено за этим направлением, терминал пользователя (PTY) его не использует | вывод терминала фоновой задачи (`offset` в байтах нормализованного UTF-8 вывода, `text`) и выход (`exitStatus` ACP, `outputBytes`); дубли и перекрытия отбрасываются по `offset`, пропуск — строка о потере; форма, длины и очередь до привязки ограничены (§13.12.1) |

Агрегаты `_codelab/session/usage` считает `UsageAccounting` (`codelab_agent_acp/lib/src/usage_accounting.dart`)
на сессию сервера: шаг — из `StepEnded`, итог хода — из `TurnEnded.usage`, сессия — засев свёрткой
журнала при `session/load` (§13.5, шаг 8a), плюс итоги ходов, плюс usage суммаризатора из
`ContextCompacted.usage` и `CompactionDiscarded.usage` (changes `add-usage-ledger`, D4, D8, и `fix-discarded-compaction-usage`, D5; засев берёт отброшенные вызовы из свёртки, и «засев = `total`» держится); стоимость — в целых микродолларах, на проводе — десятичная строка (change
`add-usage-extension`, D4, D9). Причины неполноты `partial` (D6): `noPrice` — у модели шага нет
цен при ненулевых токенах (у итога хода — ещё дети с токенами и нулевой стоимостью); `beforeLoad` —
агент CodeLab после change `add-usage-ledger` не ставит: сумма сессии после `session/load` засевается
свёрткой журнала (§13.5, шаг 8a); значение остаётся в протоколе v1 для других агентов; `noUsage` — у ответа модели со
`stopReason`, отличным от `error`, со всеми нулевыми счётчиками (`input`, `output`, `cacheRead`, `cacheWrite`): провайдер usage не прислал. Шаг,
прерванный отменой посреди потока модели (`aborted`) без usage провайдера, тоже получает `noUsage` —
решение пользователя 2026-11-17 (D26), итерация 4 change, задача 4.3. Шаг с ошибкой (`error`) `noUsage` не получает: ответа модели не
было. Ядро для этого не меняется: `AgentLoop` уже эмитит `StepEnded` для `aborted` с usage,
который провайдер успел прислать.

Вход по подписке (`authMethods` и `authenticate`, §13.3, §17.10.6) — стандартные поля ACP, не
расширение. Хуки и плагины (§17.14) новых расширений протокола не вводят.

### 13.12.1. Расширения фоновых задач: `background` и `terminalEvents`

> **Статус: итерации 1 (`background`, модель B) и 2 (`terminalEvents`, модель A) change
> `stream-background-job-output` реализованы и влиты в `develop` (PR #632, #633).** Итерация 2 —
> `terminal_events.dart`, `acp_client_env.dart`, `client_requests.dart` в `codelab_agent_acp`;
> отправитель в `AcpClientApplication`; `IoTerminalProcessRunner.outputSince`; исправления ревью
> (нормализованные позиции, пределы формы и очереди, журнал пропусков) — задача 2.10e change.
> Сверено с кодом 2026-12-15; 2026-12-16 — остаток после SEEO (PR #637): встроенный агент через терминал
> клиента получает метку `kind: terminal`, остановку и поток без новой проводки (тесты-стражи задач 1.9a,
> 2.10c). Change архивирован 2026-12-16. Источник решений — `openspec/changes/archive/2026-12-16-stream-background-job-output/design.md`, D4–D6, D12–D21.
> **Пересмотрено 2026-12-14 (решения пользователя Q15–Q18):** встроенный агент с `execThroughClient`
> исполняет `exec` через `terminal/*` клиента (change `show-embedded-exec-output`, SEEO) — это модель A;
> показ вывода терминала клиента — change `show-terminal-output-in-tool-call` (STO, заархивирован,
> PR #634).

Оба расширения следуют `15-Extensibility.md`: имена методов с `_`, данные — в `_meta` типов ACP,
поддержка объявляется в `_meta` capability-объектов, неизвестное уведомление получатель игнорирует.
Новых методов и корневых полей самого ACP нет, `codelab_acp_protocol` не меняется: `_meta` у
`CreateTerminalRequest`, `CreateTerminalResponse`, `ToolCall` и `ToolCallUpdate` уже есть, а
`params` методов `_codelab/*` обе стороны разбирают сырыми map вне пакета протокола (образец
`_codelab/session/usage`).

**Две модели владения процессом** (D13). Модель выбирает не клиент, а место исполнения, которое
задаёт хост (§17.9.8, D12):

| | Модель A — терминал клиента | Модель B — процесс у агента |
|---|---|---|
| когда | `serve`, клиент объявил `terminal`; встроенный агент `embedded-*` с `execThroughClient` и `terminal` клиента (SEEO, правило 4 §13.1) | хост с `localEnv` без `shellThroughClient`, например встроенный агент с локальным исполнением (без `execThroughClient`; с ним — правила 1–3 §13.1: `exec_sandbox: required`, хост Windows, клиент без `terminal`) |
| `kind` задачи | `terminal` | `local` |
| вывод агенту | `_codelab/terminal/*` (`terminalEvents`) или опрос `terminal/output` | пайпы процесса |
| вывод в UI | снимок терминала клиента (STO, `ToolCallView.terminals`) | `_codelab/background/output`, `/exit` → `ToolCallView.backgroundOutput` |
| остановка из UI | `_codelab/background/kill` (через агента) | `_codelab/background/kill` |
| привязка к карточке | блок `terminal` в `content` и `_meta.codelab.background` | `_meta.codelab.background` |
| ввод, resize, PTY | нет | нет |

Остановка из UI идёт через агента и в модели A: если клиент убьёт свой терминал сам, агент увидит
выход по сигналу, а не остановку пользователем — модель не получит уведомления `stopped by the user`,
а журнал и `max_running` посчитают иначе. Путь остановки один: `JobManager.kill(id, JobKillReason.user)`.

**Расширение `background` (модель B, итерация 1).**

*Согласование.*

* Клиент CodeLab объявляет `clientCapabilities._meta.codelab.background: {"version": 1}`, только если
  его хост показывает вывод фоновых задач (desktop — карточка вызова `exec`; `apps/codelab_cli` ключ не
  объявляет, решение Q10). От `clientCapabilities.terminal` объявление не зависит.
* Агент отвечает `agentCapabilities._meta.codelab.background: {"version": 1}`, только если клиент
  объявил ключ с `version`, равным целому JSON-числу `1` (не `1.0`, не `"1"`; правило D9 change
  `add-subagents-and-tasks`). От режима фона сессий ответ не зависит: режим решается при открытии сессии.
* Согласовано — только при ключе у обеих сторон. Без согласования агент не шлёт ни
  `_codelab/background/*`, ни `_meta.codelab.background`, а на `_codelab/background/kill` отвечает
  `-32601`.

*Привязка к вызову.* При согласовании мост добавляет `_meta.codelab.background` к кадрам вызова
`exec`, который действительно запустил задачу (мост узнаёт его по `JobStarted`, D15.5 change
`add-background-jobs`), и только к ним:

* живой финальный `tool_call_update` — `{"jobId": "<id>", "kind": "local" | "terminal"}`;
* `tool_call` этого вызова при реплее `session/load` — то же и `"state"`: статус последней записи `job`
  задачи (`running`, `exited`, `killed`, `timed_out`, `lost`, `interrupted`). Записи `job` по-прежнему
  не дают отдельных кадров реплея (§17.9.10).

У `kind: "terminal"` метка идёт рядом с блоком `terminal` в `content`: вывод клиент показывает снимком
своего терминала (STO), а `jobId` нужен для остановки. Так же для встроенного агента по SEEO: мост
узнаёт вызов по `JobStarted`, отдельной проводки не нужно.

*Уведомления агент → клиент* (Custom Notifications, без `id`; только задачи `kind: local`; только
соединению, к которому сессия сейчас привязана — `SessionBridge.sink`):

```json
{"jsonrpc":"2.0","method":"_codelab/background/output",
 "params":{"sessionId":"…","toolCallId":"call_5","jobId":"job_k3f9a1c2","offset":0,"text":"…"}}
{"jsonrpc":"2.0","method":"_codelab/background/exit",
 "params":{"sessionId":"…","toolCallId":"call_5","jobId":"job_k3f9a1c2","state":"killed",
           "killedBy":"user","exitCode":null,"signal":"SIGTERM","outputBytes":18342}}
```

* `offset` — позиция начала `text` в байтах UTF-8 вывода задачи: та же позиция, что у `JobManager`
  (§17.9.4; D7 change `add-background-jobs`). `text` содержит только целые символы.
* `state` — `exited`, `killed` или `timed_out` (у локальной задачи `lost` не бывает); `killedBy` —
  при `killed`, значение как в записи `job` (§17.9.10); `exitCode`, `signal` — как в записи
  `job`; `outputBytes` — полный объём вывода задачи.
* **Порядок** держит одна исходящая очередь соединения (ACP-3): первое `output` задачи уходит после
  кадра с её `_meta.codelab.background`; `exit` — после последнего `output` задачи и не раньше
  итоговой записи `job` (`JobSettled`); `exit` уходит ровно один раз на соединение.
* **Объединение и предел.** На задачу и соединение — не чаще одного `output` в 50 мс по `Clock` агента
  и не больше 64 КиБ `text` в уведомлении. Пределы — константы версии 1, а не ключи конфигурации:
  проектный слой недоверенной папки на них не влияет (D18).
* **Курсор вместо очереди.** Отправитель на сессию (в `codelab_agent_acp`) держит только курсор
  `sent` на задачу и по сигналу `SessionBackgroundJobs.outputChanged` читает срез
  `slice(jobId, from: sent, maxBytes: 64 КиБ)` из кольца `JobManager` (§17.9.2.2). Если кольцо
  вытеснило позицию `sent`, срез начинается с начала кольца: `offset` следующего `output` больше `sent`,
  и клиент видит пропуск. Память агента не растёт сверх кольца `jobs.buffer_bytes`; `exit`
  не отбрасывается никогда (`docs/architecture/streaming.md` §14).

*Переподключение и догон* (`AGENTS.md` §9):

* Поток — только наблюдение. Разрыв соединения задачу не трогает (модель B), курсоры соединения
  выбрасываются.
* После ответа на `session/load` (сессия привязана к этому соединению) агент для каждой задачи
  сессии, которую держит `JobManager` (`kind: local`, работающей или завершённой в этом процессе),
  шлёт вывод с начала кольца кусками по правилам выше, затем `exit`, если задача завершена. Клиент
  сливает догон с принятым по `offset` без удвоения.
* Задачи, известные только по журналу (завершены до перезапуска агента, `interrupted`), потока не
  получают: их итог несёт `state` в `_meta.codelab.background` реплея.
* После `session/new` догона нет: задач ещё нет.
* Двойной подписки нет: у сессии один `sink`, при `reattach` курсоры строятся заново.
* Встроенный агент: закрытие клиентского конца останавливает задачи прежним правилом локальной
  задачи, и после закрытия ни одного `_codelab/background/*` не отправляется.

*Запрос клиент → агент* `_codelab/background/kill`:

```json
{"jsonrpc":"2.0","id":17,"method":"_codelab/background/kill",
 "params":{"sessionId":"…","jobId":"job_k3f9a1c2"}}
{"jsonrpc":"2.0","id":17,"result":{"state":"killed"}}
```

* Работает для задач обеих моделей: `SessionBackgroundJobs.stopByUser(jobId)` →
  `JobManager.kill(jobId, JobKillReason.user)` — дерево процессов у `local`, `terminal/kill` и ровно
  один `terminal/release` у `terminal`. Итоговая запись `job` — `killedBy: "user"`, следующий ход
  модели получает уведомление `The background command was stopped by the user.` (§17.9.6).
* Ответ — после остановки, не дольше `killTimeout`: `{"state": "killed"}`. Уже завершённая задача —
  её состояние без действий (идемпотентно). Гонка с `job_kill` модели и выходом процесса — побеждает
  первый переход `JobManager`, второй получает итоговое состояние (`killedBy` остаётся прежним).
* Допустим во время хода и вне его. Разрешения не спрашивает: действие пользователя сужает, а не
  расширяет то, что делает агент. Решение по одному `jobId` к другому не применяется (§10 `AGENTS.md`).
* Ошибки:

| Случай | Ответ |
|---|---|
| расширение `background` не согласовано на этом соединении | `-32601` |
| сессия не привязана к этому соединению (чужая или незагруженная) | `-32002` |
| `jobId` не из задач сессии в памяти `JobManager` (в том числе задача только из журнала) | `-32602` с `data.codelab.reason: "unknownJob"` |
| неверная форма параметров (`sessionId` или `jobId` не строка) | `-32602` без причины |

* Лог `acp.background.kill` (info: `session_id`, `job_id`, `state`). Логи расширения не содержат
  текста вывода, команды и `cwd`.

*Безопасность* (D18): только просмотр и остановка — ввода (`stdin` фонового процесса закрыт, §17.9.3),
resize и PTY нет, методов `_codelab/background/input|resize` версия 1 не вводит. Процесс идёт на
allowlist окружения ENV-6, поэтому секретов агента вывести не может. Вывод не маскируется ни на
проводе, ни в UI (решение пользователя 2026-12-13, Q13; R8-1) — это тот же вывод, что видит модель;
клиент показывает его простым текстом без исполнения управляющих и escape-последовательностей.

**Расширение `terminalEvents` (модель A, итерация 2).**

*Согласование.* Клиент CodeLab объявляет `clientCapabilities._meta.codelab.terminalEvents:
{"version": 1}`, только если поддерживает поток и объявляет `terminal: true`. Агент отвечает тем же
ключом, только если клиент объявил его с целым `version == 1` и `terminal: true`. Согласовано — только
при ключе у обеих сторон; иначе — запасной путь: опрос `terminal/output` (§17.9.8, D5).

*Подписка.* Поток идёт только для запрошенных терминалов: обычный `exec` ждёт
`terminal/wait_for_exit` и в потоке не нуждается. Агент кладёт в `terminal/create` фоновой задачи
`_meta.codelab.terminalEvents: {"stream": "<id>"}`; `stream` выдаёт реестр потоков соединения счётчиком
`ts-<n>` (не `IdGenerator`: PKG-6 — инвариант ядра, а уникальность нужна только внутри реестра соединения;
подделка ничего не даёт — проверяются ещё `sessionId` и `terminalId`; D4) и регистрирует **до** отправки запроса — уведомление может обработаться раньше,
чем продолжение `await` ответа запишет `terminalId`. Ответ `terminal/create` не меняется: `pid`
версия 1 не несёт (решение Q11; можно добавить позже необязательным полем без смены `version`).

*Уведомления клиент → агент:*

```json
{"jsonrpc":"2.0","method":"_codelab/terminal/output",
 "params":{"sessionId":"…","terminalId":"…","stream":"…","offset":0,"text":"…"}}
{"jsonrpc":"2.0","method":"_codelab/terminal/exit",
 "params":{"sessionId":"…","terminalId":"…","stream":"…","outputBytes":1234,
           "exitStatus":{"exitCode":0,"signal":null}}}
```

* `offset` — смещение начала `text` в байтах UTF-8 **нормализованного** вывода процесса (stdout и stderr
  в порядке поступления; адаптер терминала клиента заменяет неверные последовательности каждого пайпа на
  U+FFFD при записи в буфер) с 0, до усечения `outputByteLimit`; незавершённая последовательность UTF-8
  переносится в следующее уведомление. Конец уведомления — `offset + bytes(text)`; `outputBytes` — в той же
  системе позиций (исправление ревью итерации 2, D4: позиции по исходным байтам при `text` с U+FFFD
  уводили курсор вперёд и молча теряли вывод). `exitStatus` — тип ACP `TerminalExitStatus` без изменений.
* Клиент объединяет вывод терминала: не чаще одного `output` в 50 мс и не больше 64 КиБ `text`.
  Отправитель держит только курсор и читает буфер адаптера (`TerminalProcessHandle.outputSince`) по
  сигналу `changes` (порт STO); если буфер `outputByteLimit` вытеснил ещё не отправленное, `offset`
  следующего `output` больше курсора, и агент видит пропуск (пересмотрено 2026-12-14, D4). Ответ
  `terminal/create` уходит раньше первого уведомления, `exit` — после дочитывания вывода (не дольше
  2 с) и после последнего `output`. После `exit`, ответа на `terminal/release` и разрыва соединения
  уведомлений по терминалу нет.

*Приём у агента.*

* Реестр потоков `stream → процесс` — у `ClientRequests` соединения, очищается при `disconnected`.
  Уведомление с неизвестным `stream`, чужим `sessionId`, `terminalId`, не совпавшим с ответом
  `terminal/create`, или неверной формы игнорируется с логом `acp.terminal.event_dropped` (debug,
  `reason`, без текста; значение `stream` — только для потока из реестра). Форма проверяется до поиска
  в реестре и до очереди: `stream` ≤ 64 символов, `sessionId` и `terminalId` ≤ 256, `signal` ≤ 32,
  `offset` и `outputBytes` — целые от 0 до 2^53 − 1, `text` ≤ 64 КиБ UTF-8. Очередь до обработки ответа
  `terminal/create` — ≤ 256 уведомлений и ≤ 256 КиБ (байты `text` + 512), `terminalId` сверяется при
  привязке; `offset > received + 2^32` отбрасывается (`offset_jump`).
* Процесс хранит `received`: `offset + bytes(text) <= received` — дубль, отбрасывается;
  `offset < received` — перекрытие, принимается хвост после `received`; `offset > received` — пропуск
  (вытеснение буфера терминала клиента или ошибка клиента): в вывод задачи идёт строка
  `[Note: some output was dropped by the client terminal before this point.]` (та же константа, что у
  `TerminalMirror`, экспорт из бареля ядра), приём продолжается. Журнал: первый пропуск потока —
  `acp.terminal.stream_gap` (warning, без текста), остальные считаются и при закрытии потока дают одну
  запись `acp.terminal.stream_gaps` (`gaps`, `dropped_bytes`).
* `exit` применяется один раз; при `outputBytes > received` перед выходом добавляется та же строка о
  потере; поздний `output` после `exit` отбрасывается.
* Процесс с потоком — `BackgroundProcess.outputSource == stream` (§17.9.2.1): `JobManager` ведёт его
  путём локальной задачи, без таймера и внеочередного опроса; остановка — `terminal/kill`, ожидание
  `exit` в пределах `killTimeout`, ровно один `terminal/release`, финального `terminal/output` нет.
* Разрыв соединения очищает реестр, задача переходит в `lost`, как с опросом. Новое соединение потоки
  не наследует; повторного `terminal/create` для живой задачи не бывает.
* При `AcpServerConfig.localEnv` ключ согласуется так же, но
  `terminal/create` агент не отправляет; уведомление `_codelab/terminal/*` без запроса имеет неизвестный
  `stream` и отбрасывается (D12).

**Общее для обоих потоков.** Смещение — в байтах, а не номер сообщения: байтовая позиция совпадает с
моделью позиций `JobManager` и даёт проверку и дублей, и перекрытий при объединении (у снимков
`_codelab/session/usage` номер `seq` достаточен, потому что каждое сообщение — полное состояние, а
здесь — приращение). Неизвестные поля уведомлений и `_meta.codelab.background` игнорируются; новые
значения `state` клиент показывает как «завершено»; несовместимое изменение — новое значение `version`.

## 13.13. Последовательности

Ход с инструментом и разрешением:

```mermaid
sequenceDiagram
    participant C as ACP-клиент
    participant A as AcpAgentServer
    participant S as AgentSession
    participant M as Модель
    C->>A: session/prompt id 7
    A->>S: prompt в фоне
    S->>M: шаг 1
    M-->>S: текст и вызов edit README.md
    S-->>A: MessageDelta
    A-->>C: session/update agent_message_chunk
    S-->>A: ToolCallStarted call_2
    A-->>C: session/update tool_call pending
    S->>A: PermissionGate.request
    A->>C: session/request_permission id perm-3
    C-->>A: outcome selected allow_once
    S-->>A: хук markInProgress
    A-->>C: tool_call_update in_progress
    S-->>A: ToolCallFinished completed с diff
    A-->>C: tool_call_update completed
    S->>M: шаг 2 с результатом
    M-->>S: финальный текст
    A-->>C: session/update agent_message_chunk
    S-->>A: TurnEnded completed
    A-->>C: _codelab/session/usage trigger turn, если клиент объявил usage
    A-->>C: ответ id 7 stopReason end_turn
```

Отмена посреди инструмента:

```mermaid
sequenceDiagram
    participant C as ACP-клиент
    participant A as AcpAgentServer
    participant E as AcpClientExecutionEnv
    participant S as AgentSession
    C->>A: session/prompt id 9
    A-->>C: tool_call call_4 pending
    A-->>C: tool_call_update call_4 in_progress
    E->>C: terminal/create sh -c dart test
    C-->>E: terminalId term-1
    E->>C: terminal/wait_for_exit
    C->>A: session/cancel
    A->>S: cancel токена хода
    E->>C: terminal/kill
    E->>C: terminal/output
    E->>C: terminal/release
    S-->>A: ToolCallFinished cancelled
    A-->>C: tool_call_update failed, outcome cancelled
    S-->>A: StepEnded и TurnEnded cancelled
    A-->>C: _codelab/session/usage step, затем turn, если клиент объявил usage
    A-->>C: ответ id 9 stopReason cancelled
```

Загрузка сессии:

```mermaid
sequenceDiagram
    participant C as ACP-клиент
    participant A as AcpAgentServer
    participant R as AgentRuntime
    participant J as SessionStore
    C->>A: session/load sessionId, cwd
    A->>R: loadSession
    R->>J: open с ремонтом
    J-->>R: снимок и отчёт о ремонте
    R->>J: append interrupted при необходимости
    R-->>A: AgentSession и replay
    loop каждая запись активной ветки
        A-->>C: session/update user_message_chunk, agent_message_chunk, tool_call
    end
    A-->>C: plan, current_mode_update, config_option_update
    A-->>C: available_commands_update, session_info_update
    A-->>C: ответ modes и configOptions
    A-->>C: _codelab/session/usage trigger load, если клиент объявил usage и в сумме есть шаги
```

## 13.14. Инварианты

1. **ACP-1.** Адаптер не отправляет значения перечислений, которых нет в `codelab_acp_protocol` (в том числе статус `cancelled` для tool call); каждый исходящий кадр проходит кодек `codelab_acp_protocol`.
2. **ACP-2.** Каждое расширение `_meta`, `data.codelab` или `_codelab/*` перечислено в §13.12 и имеет ссылку на OpenSpec change.
3. **ACP-3.** Ответ на `session/prompt` отправляется после последнего `session/update` этого хода; ответ на `session/load` — после последнего уведомления реплея.
4. **ACP-4.** Ошибка разбора или обработки одного кадра не закрывает соединение и не прерывает активные ходы.
5. **ACP-5.** После `session/cancel` ответ на `session/prompt` — `stopReason: cancelled`, даже если отмена вызвала ошибки в провайдере или инструментах.
6. **ACP-6.** Каждый подтип `AgentEvent` либо проецируется, либо явно помечен «не передаётся» в таблице §13.7, и это проверено тестом.
7. **ACP-7.** Сбой хода (`TurnEnded(failed)`) никогда не отображается в `end_turn`.
8. **ACP-8.** Уведомления сессии не отправляются до ответа на `session/new`, который сообщает её `sessionId`.
9. **ACP-9.** Каждый `terminal/create` завершается `terminal/release`, включая отмену, таймаут и отсоединение (ENV-7).
10. **ACP-10.** Опция `effort` присутствует в `configOptions` тогда и только тогда, когда у текущей модели сессии `supportsReasoning`; её значение переживает смену модели и `session/load`.
11. **ACP-11.** Изменение списка моделей каталога или набора опций отправляется клиенту одним `config_option_update` с полным снимком на сессию; ответ на `session/set_config_option` этот снимок не дублирует.
12. **ACP-12.** Команды `/usage` и `/redact` не создают записей в журнале и не вызывают модель.

## 13.15. Обоснование решения

* **Фоновый ход и одна исходящая очередь.** Только так соединение принимает `session/cancel` и
  ответы на разрешения во время хода, а порядок «уведомления → ответ» гарантирован
  конструкцией, а не дисциплиной.
* **`-32603` для сбоя хода.** Честнее, чем `end_turn`, и не требует нового значения
  `StopReason`; причина машиночитаема через `data`.
* **`configOptions` как основной канал режимов.** Спецификация называет их предпочтительными, а
  codelab-app уже использует их; `modes` отдаются для совместимости.
* **`/bin/sh -c` в `terminal/create`.** Модель пишет команду строкой с пайпами и `&&`;
  спецификация передаёт `command` и `args` без shell. Явный `/bin/sh -c` переносит интерпретацию
  на клиента предсказуемо и совпадает с тем, как тестовый агент codelab-app уже вызывает
  терминал.
* **`effort` — стандартная опция `thought_level`, и только когда она что-то значит.** Категория
  из спецификации даёт клиентам общий селектор без расширения протокола; опция, которая для
  текущей модели ничего не меняет, вводила бы пользователя в заблуждение.
* **Переподключение с grace.** WebSocket рвётся при сне ноутбука; отменять ход сразу — терять
  работу. Ограниченное окно 30 с не держит ресурсы бесконечно. Это механизм `AcpAgentServer`;
  бинарь `codelab-agent` в MVP его не включает (`detachGrace` ноль, change
  `cancel-turn-on-ws-disconnect`): клиент MVP не возобновляет ход, а ход без клиента не может
  исполнять `fs/*` и `terminal/*`.
* **Сбой аутентификации провайдера — `-32603`, а не `-32000`.** `auth_required` (`-32000`) в
  ACP просит клиента пройти `authenticate` по одному из `authMethods`, а их нет (§13.3): ключ
  провайдера — конфигурация агента, и клиенту нечего предложить пользователю. Поэтому это сбой
  хода с `errorClass: "auth"` (§13.8), а `-32000` остаётся за входом по подписке после MVP.

Известные отклонения адаптера от требований `docs/protocols/acp/protocol/` (сверка после этапа 4); каждое
закрыто решением, а не пропущено:

| Требование ACP | Отклонение | Почему и до каких пор |
|---|---|---|
| `03-Session Setup.md`: агент MUST подключать MCP-серверы по stdio | профиль без транспорта `stdio` в capability `mcp` (`mobile`) и WS-профиль бинаря (`codelab-agent serve --ws` без `--local-exec`, capability `mcp` выключена) пропускают серверы с логом `mcp.server.skipped` и причиной профиля | `mobile`: запуск процессов недоступен. `--ws`: безопасность выше протокола (`AGENTS.md` §2) — держатель токена WebSocket иначе запускал бы произвольные команды на машине агента, а клиент может быть на другой машине (решение пользователя, D3 change `add-agent-mcp-client`); исключение задаёт `add-agent-remote-exec` (D5). В `serve --stdio` и `serve --ws --local-exec` stdio- и HTTP-серверы подключаются (R-24, E-02, E-03; `mcpCapabilities.http: true`), профиль `embedded-cli` их тоже разрешает (хост встроенного режима — этап 7); пропускаются только `sse` и неизвестный `type` (§13.4, шаг 2) |
| `03-Session Setup.md`: `cwd` MUST быть абсолютным путём; UNC `\\server\share\…` и `\\?\…` на Windows — тоже абсолютные пути | UNC и `\\?\` (`\\.\`) как `cwd` на Windows-хосте — `-32602` «cwd is not supported: UNC and device paths» | у UNC нет формы пути ядра, а `\\?\` и `\\.\` — пространства имён устройств и путей без нормализации Win32, вне модели путей (§4.4.1). Решение Q1 change `unify-host-paths`; поддержка UNC — отдельный будущий change (§16.3). `codelab_acp_protocol` по-прежнему считает UNC абсолютным: это ограничение агента, а не протокольной проверки |

## 13.16. Как проверить

* Golden-фикстуры (§14) на каждый метод и каждый вид `session/update`: `acp/initialize-capabilities`, `acp/session-new-modes-config`, `acp/session-load-replay`, `acp/session-list-cwd-filter`, `acp/prompt-text-end-turn`, `acp/prompt-tool-permission-allow`, `acp/prompt-tool-permission-reject-continues`, `acp/prompt-cancel-mid-tool`, `acp/prompt-max-turn-requests`, `acp/prompt-failed-provider-auth`, `acp/set-config-option-model`, `acp/errors-bad-frame-survives` (ACP-1, ACP-3, ACP-5, ACP-7).
* После MVP: фикстуры управления сессиями `acp/session-rename`, `acp/session-fork`, `acp/session-rewind`, `acp/session-leaf-branch-changed`, `acp/session-commands-no-extension`, `acp/session-load-locked` (§17.6.16); steering — `acp/prompt-steer-during-tool`, `acp/steer-no-active-turn`, `acp/steer-returned-on-cancel`, `acp/initialize-steering-capability` (§17.7.11); LSP — `acp/tool-lsp-rename-permission`, `acp/tool-lsp-rename-permission-reject` (§17.8.14); провайдеры — `acp/authenticate-oauth`, `acp/slash-model-role` (§17.10.6, §17.10.5).
* Тест исчерпывающей проекции: список подтипов `AgentEvent` ↔ таблица §13.7 (ACP-6).
* Contract test: `AcpClientApplication` codelab-app через `InProcessAcpLink()` (копирование сообщений всегда) против адаптера на scripted LLM.
* Тест пары `InProcessAcpLink` (§13.11): `codelab_acp_transports/test/in_process_acp_transport_test.dart` — сценарии требования «Пара транспортов в памяти» спецификации `agent-transports`: порядок и нереентерабельность доставки, буфер до первого подписчика, копия и отказ на не-JSON значении, закрытие с выбросом буфера.
* Fuzz-тест кадров: мусор, неполный JSON, массив вместо объекта, неизвестный метод, ответ на неизвестный id — соединение живо, ход продолжается (ACP-4).
* Тест порядка: медленный транспорт и 1 000 дельт — ответ `session/prompt` последний кадр хода (ACP-3).
* Тест `session/new`: уведомлений до ответа нет (ACP-8); stdio-MCP в профиле `mobile` пропущен с логом; `sse` и неизвестный `type` пропущены с `mcp.server.skipped`, сессия создана; повторный `session/load` открытой сессии применяет новый набор серверов (D11).
* MCP (change `add-agent-mcp-client`): шесть фикстур с ролью `agent` и `setup.mcp` (§14.2, этап 8) — `acp/session-new-with-mcp`, `acp/mcp-tool-permission`, `acp/mcp-stdio-tool-call`, `acp/mcp-http-tool-call`, `acp/mcp-result-fenced`, `acp/set-mode-plan-rejects-mcp-write` — зелёные в агентском прогоне (`codelab_agent_acp/test/conformance_test.dart`); бинарь — `apps/codelab_agent/test/mcp_stdio_process_test.dart` (настоящий stdio-сервер) и `agent_host_test.dart` (`mcpCapabilities.http: true` по `--stdio`, `false` и MCP выключен по `--ws`).
* Тест отсоединения (`AcpAgentServer` с `detachGrace` по умолчанию): WebSocket закрыт во время ожидания разрешения → через 30 с ход `cancelled`, журнал содержит `rejected`; повтор с переподключением в пределах окна → новый `session/request_permission` с тем же `toolCallId`.
* Тест `terminal/*`: таймаут `exec`, отмена, ошибка `wait_for_exit` → `release` всегда (ACP-9).
* Тест кодов выхода `codelab -p` на каждую строку таблицы §13.10.
* `acp/config-model-options-from-endpoint` (golden, fake `/models`): `session/new` до ответа endpoint — опция `model` из конфига и кэша; после фонового обновления — один `config_option_update` с моделями endpoint в порядке §2.12.2; повторное обновление без изменений — уведомлений нет; модель текущей сессии, исчезнувшая из ответа, остаётся `currentValue` и в `options` (ACP-11, LLM-13).
* `acp/config-effort-option` (golden): модель с рассуждением — опция `effort` третьей, `category: "thought_level"`, `currentValue` из `agent.effort`; `set_config_option effort=high` → ответ с полным снимком, запись `config_change`, следующий запрос несёт параметр рассуждения; смена на модель без рассуждения → опции `effort` нет, первый `agent_message_chunk` следующего хода — заметка §2.12.3 ровно один раз, в запросе параметра нет; `set_config_option effort` в этом состоянии → `-32602`; смена обратно → опция с `high`; `session/load` восстанавливает значение (ACP-10).
* `acp/slash-usage` (golden, change `add-usage-ledger`, D11): `available_commands_update` содержит `usage` сразу после `status`; `/usage` отвечает текстом §12.6.1 с `end_turn`, `/usage x` — `Usage: /usage [rebuild]`; число записей журнала до и после не меняется, scripted LLM не вызвана, кадров `_codelab/session/usage` нет (ACP-12). После MVP `acp/usage-and-redact-commands` добавит `redact` и `/redact layers` (§12.4.3).
* Бюджет хода в usage (change `add-desktop-usage-pane`, D7): фикстура `acp/prompt-usage-budget` (роли `agent`, `client`, метка `usage`) — `budget` в снимках `step` и `turn` при `max_tokens` и `max_cost`; существующие usage-фикстуры не меняются (лимитов, кроме шагов, в них нет). Модульно — `codelab_agent_acp/test/usage_budget_projection_test.dart` (в том числе: снимок `compactionDiscarded` без `budget`), `codelab_agent_core/test/loop/turn_budget_progress_test.dart`; клиентская роль фикстуры и разбор поля в kit — `codelab_client_core/test/usage/usage_fixture_test.dart`, `usage/usage_budget_test.dart` (§12.1.5 п. 3b dart-agent-and-clients).
* Журнал usage (change `add-usage-ledger`, D11): фикстуры `acp/usage-ledger-request` (роли `agent`, `client`), `acp/usage-ledger-rebuild`, `acp/session-load-usage-full`, `acp/compact-usage-summary` с метками `usage` и `usageLedger`; ключ `usageLedger` в `acp/initialize-codelab-extensions`. Модульно — `codelab_agent_acp/test/usage_ledger_request_test.dart` (форма ответа, `seq`, ошибки, запрос во время хода), `usage_ledger_seed_test.dart` (засев равен свёртке, снимок `load`, суммаризатор в сумме), `usage_ledger_size_test.dart` (замер 1 000 × 40).
* Usage (change `add-usage-extension`, D13): фикстуры `acp/prompt-usage-steps`, `acp/prompt-usage-unpriced`, `acp/prompt-usage-cancelled`, `acp/compact-usage-context`, `acp/prompt-usage-compaction-off`, `acp/session-load-usage-partial` (заменена `acp/session-load-usage-full` change `add-usage-ledger`), у которых `extensions` содержит `usage` (D19 п. 8); ключ `usage` в `acp/initialize-codelab-extensions`; фикстуры без объявления `usage` кадров `_codelab/session/usage` не содержат. Модульно — `packages/dart/codelab_agent_acp/test/usage_bridge_test.dart` (агрегаты, причины `partial`, микродоллары) и `usage_projection_test.dart` (порядок кадров, `seq`, отмена посреди инструмента и посреди потока модели, сбой провайдера, переход сессии к новому соединению, `acp.usage.sent`). Отмена посреди потока без usage провайдера (`noUsage`, D26) проверяется только модульными тестами: шаг `aborted` без `session/cancel` клиента не является поведением ACP, и фикстуры для него нет.

---

← [12. Наблюдаемость и модель ошибок](12-observability-and-errors.md) · [Оглавление ядра](../agent-core-architecture.md) · [14. Формат golden ACP-фикстур](14-golden-fixtures.md) →
