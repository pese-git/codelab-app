# agent-mcp-client Specification

## Purpose
MCP-клиент Dart-агента: пакет `codelab_agent_mcp` подключает MCP-серверы сессии из `mcpServers` (`session/new`, `session/load`) по stdio (`codelab_agent_io`) и streamable HTTP и проецирует их инструменты `mcp__<server>__<tool>` в реестр сессии ядра. Клиент работает с обеими эпохами MCP — `2026-07-28` (`server/discover`, версия в `_meta` каждого запроса) и legacy `2025-11-25` с `initialize`, — определяя эпоху пробой. Каждый MCP-вызов проходит политику разрешений с уровнем `exec`, а его результат огорожен как недоверенный. Сбой одного сервера отключает только его, сессия создаётся. Список инструментов обновляется по `tools/list_changed` на границе шага. Локальные сбои транспорта не выдаются за JSON-RPC-ошибки, секреты `env` и `headers` не попадают в логи. Свой минимальный клиент без сторонних MCP-библиотек — решение D1 change `add-agent-mcp-client`; нормативные тексты — `docs/protocols/mcp/specification/` и `docs/protocols/mcp/specification/2025-11-25/`. Отступления от MCP (подмножество JSON Schema, процесс stdio-сервера на сессию, отсутствие перезапуска сервера, stdio MCP выключен по WebSocket) записаны в `design.md` архивного change и в `agent-core-architecture` §6.4 и §13.15.
## Requirements
### Requirement: Пакет codelab_agent_mcp и решение о библиотеке
MCP-клиент Dart-агента SHALL жить в пакете `packages/dart/codelab_agent_mcp` (agent-core-architecture §1.2):
- зависимости — только `codelab_agent_core`, `http`, `meta`, `async`;
- без `dart:io`, Flutter, ACP и клиентских пакетов (PKG-3).

Клиент SHALL быть собственным минимальным кодом (design.md, D1): ни один пакет pub.dev не прошёл чек-лист этапа 8. Сторонний код НЕ SHALL копироваться. Кодек JSON-RPC 2.0 SHALL быть собственным кодом пакета, не кодеком `codelab_acp_protocol` и не `json_rpc_2` (D4).

#### Scenario: Пакет web-безопасен
- **WHEN** запускается `fvm dart run melos run guard`
- **THEN** ни один файл `packages/dart/codelab_agent_mcp/lib/`, включая `lib/testing.dart`, не импортирует `dart:io`, `package:flutter/`, `package:codelab_acp_` и `package:codelab_client_`

#### Scenario: Решение записано
- **WHEN** ревьюер открывает design.md change `add-agent-mcp-client`
- **THEN** D1 содержит кандидатов, отметку по каждому пункту чек-листа и решение «свой клиент»

### Requirement: Эпоха сервера и версия протокола
`McpClient` SHALL быть клиентом dual-era по `docs/protocols/mcp/specification/basic/versioning.md` (design.md, D2, D5) и выполнять подключение одного сервера в пределах `connectTimeout` сервера (по умолчанию 10 с).

- **Эпоха.** Первая посылка — `server/discover` с modern `_meta`.
  - `DiscoverResult` с `2026-07-28` в `supportedVersions` → modern.
  - `-32022` или `DiscoverResult` без `2026-07-28` → нет общей версии. Соединение закрывается с `mcp.server.failed` и причиной `no common protocol version: server supports [...]`, где перечислены только версии сервера формата `YYYY-MM-DD`; отката на `initialize` НЕТ.
  - `-32020` или `-32021` на пробе → сервер modern отверг пробу. Соединение закрывается с `mcp.server.failed` и причиной `server rejected the probe (code <N>)`; отката на `initialize` НЕТ.
  - stdio: любая другая ошибка или отсутствие ответа за `min(5 с, connectTimeout / 2)` → legacy.
  - HTTP: `4xx` без распознанной modern-ошибки (`-32020`, `-32021`, `-32022`) в теле → legacy; решает тело, а не статус, поэтому `400`, `404` или `405` с такой ошибкой — modern. `-32601` modern-ошибкой пробы не считается.
  - Эпоха SHALL кэшироваться на время жизни процесса (stdio) или на `origin` URL (HTTP) в памяти. Кэш SHALL пропускать пробу только для `legacy`: modern-сервер SHALL получать `server/discover` всегда, потому что только он даёт `capabilities`. Неподтвердившийся кэш (`initialize` вернул ошибку) SHALL удаляться, и эпоха определяется пробой заново один раз.
- **Modern.** Каждый запрос SHALL нести `_meta` с `io.modelcontextprotocol/protocolVersion: "2026-07-28"`, `io.modelcontextprotocol/clientCapabilities: {}` и `io.modelcontextprotocol/clientInfo` (`version` — версия агента из ядра). Клиент SHALL трактовать отсутствующий `resultType` как `complete`, а неизвестный — как ответ не по схеме. При `capabilities.tools.listChanged` клиент SHALL открывать `subscriptions/listen` с `toolsListChanged: true` и ждать `notifications/subscriptions/acknowledged`. Неудача подписки НЕ SHALL отключать сервер:
  - ошибка или успешный ответ на `subscriptions/listen` до подтверждения → сервер подключён без обновлений, лог `mcp.message.ignored` с `kind: subscription_failed`;
  - подтверждения нет за `min(5 с, connectTimeout / 2)` → так же, без обновлений, и запросу подписки SHALL уходить сигнал отмены своего транспорта (stdio — `notifications/cancelled`, HTTP — закрытие потока ответа; `basic/patterns/cancellation.md`, «Timeouts»);
  - подтверждение без `toolsListChanged` → без обновлений.

  Подписку, снятую сервером — успешным ответом на `subscriptions/listen` или `notifications/cancelled` с `requestId`, равным id `subscriptions/listen` (`cancellation.md`), — клиент SHALL считать завершённой: сервер подключён без обновлений, лог `mcp.message.ignored` с `kind: subscription_closed`, при `close()` сигнал отмены на этот id НЕ SHALL отправляться. `requestId` SHALL сравниваться с id `subscriptions/listen` строго, с учётом типа (`5` ≠ `"5"`); `notifications/cancelled` с другим `requestId` или другим типом id SHALL игнорироваться с `kind: unknown_notification`.
- **Legacy.** Клиент SHALL выполнить `initialize` с `protocolVersion: "2025-11-25"` и пустыми `capabilities`, принять в ответе `2025-11-25`, `2025-06-18` или `2025-03-26` (иначе `mcp.server.failed` с причиной `unsupported protocol version <v>`, где `<v>` — версия формата `YYYY-MM-DD` или `(unrecognized)`) и отправить `notifications/initialized`. `initialize` НЕ SHALL отменяться уведомлением. Legacy-ветка SHALL считаться выбранной с момента отправки `initialize`: с этого момента клиент SHALL отвечать на `ping` сервера пустым результатом (в том числе в окне рукопожатия), на прочие запросы сервера — `-32601`, и принимать входящие пакеты JSON-RPC (массив).
- **Modern и окно пробы.** На запрос сервера в modern-эпохе и до отправки `initialize` клиент НЕ SHALL отвечать (`basic/transports/stdio.md`, «Sending Messages»; `basic/transports/streamable-http.md`, «Sending Messages», п. 4): лог `mcp.message.ignored` с `kind: server_request` и `method` не длиннее 64 символов, соединение не рвётся.
- **Обе эпохи.** `tools/list` SHALL читаться по всем страницам `nextCursor`, не больше 100 страниц. Исходящие id SHALL быть целыми числами без повторов в пределах соединения. Пустая строка SHALL считаться допустимым курсором, а не концом списка. Инструмент с невалидным `x-mcp-header` (HTTP) или с `execution.taskSupport: "required"` при объявленном `tasks.requests.tools.call` (legacy) SHALL пропускаться с `mcp.tool.invalid` и `reason`, остальные инструменты регистрируются.

Определённая эпоха SHALL логироваться `mcp.server.era`. Deprecated HTTP+SSE и `2024-11-05` НЕ SHALL поддерживаться.

#### Scenario: Modern-сервер
- **WHEN** fake-сервер эпохи modern отвечает на `server/discover` `supportedVersions: ["2026-07-28"]` и `capabilities.tools.listChanged: true`, а `tools/list` отдаёт два инструмента на двух страницах
- **THEN** `initialize` не отправлен, каждый запрос несёт `_meta.io.modelcontextprotocol/protocolVersion: "2026-07-28"`, открыт `subscriptions/listen`, получены оба инструмента, логи `mcp.server.era` с `era: modern` и `mcp.server.connect` с `tools: 2`

#### Scenario: Legacy-сервер на stdio с откатом по ошибке
- **WHEN** stdio-сервер эпохи legacy отвечает на `server/discover` ошибкой `-32601`
- **THEN** клиент отправляет `initialize` с `protocolVersion: "2025-11-25"`, затем `notifications/initialized`, получает инструменты; `mcp.server.era` — `era: legacy`, `probe: fallback_error`

#### Scenario: Legacy-сервер молчит на пробу
- **WHEN** stdio-сервер не отвечает на `server/discover`
- **THEN** через время пробы клиент откатывается на `initialize`; поздний ответ на пробу, если придёт, игнорируется с `mcp.message.ignored`

#### Scenario: Legacy-сервер по HTTP
- **WHEN** HTTP-сервер отвечает на `server/discover` `400` с пустым телом
- **THEN** клиент выполняет `initialize`, запоминает `Mcp-Session-Id` и продолжает в legacy

#### Scenario: Несовместимая версия
- **WHEN** modern-сервер отвечает на `server/discover` ошибкой `-32022` с `data.supported: ["2027-01-01"]`
- **THEN** `initialize` не отправлен, соединение закрыто, `mcp.server.failed` с причиной `no common protocol version: server supports [2027-01-01]`, сессия создана без инструментов сервера

#### Scenario: Версия сервера неверного формата
- **WHEN** modern-сервер отвечает `-32022` с `data.supported: ["evil\nversion"]`
- **THEN** причина `mcp.server.failed` — `no common protocol version: server supports []`

#### Scenario: Legacy-версия вне набора
- **WHEN** legacy-сервер отвечает на `initialize` `protocolVersion: "2024-11-05"`
- **THEN** соединение закрыто, `mcp.server.failed` с причиной `unsupported protocol version 2024-11-05`

#### Scenario: Таймаут подключения
- **WHEN** legacy-сервер не отвечает на `initialize` до конца `connectTimeout`
- **THEN** транспорт закрыт, `notifications/cancelled` для `initialize` не отправлен, лог `mcp.server.failed`

#### Scenario: Бесконечная пагинация
- **WHEN** сервер на каждую страницу `tools/list` возвращает новый `nextCursor`
- **THEN** после 100 страниц соединение закрыто с причиной `tools/list pagination did not end`

#### Scenario: Кэш эпохи HTTP
- **WHEN** две сессии подключают HTTP-серверы с одним `origin`, первая определила `legacy`
- **THEN** вторая пропускает пробу, `mcp.server.era` — `probe: cached`

#### Scenario: Modern-сервер пробуется всегда
- **WHEN** две сессии подключают HTTP-серверы с одним `origin`, первая определила `modern`
- **THEN** вторая тоже отправляет `server/discover`, `mcp.server.era` — `probe: discover_result`

#### Scenario: Подписка не удалась
- **WHEN** modern-сервер с `tools.listChanged` отвечает на `subscriptions/listen` ошибкой JSON-RPC до подтверждения
- **THEN** сервер подключён с инструментами из `tools/list`, лог `mcp.message.ignored` с `kind: subscription_failed`, `mcp.server.failed` нет

#### Scenario: Подтверждения подписки нет
- **WHEN** modern-сервер на stdio принимает `subscriptions/listen`, но не присылает подтверждение
- **THEN** не позже `min(5 с, connectTimeout / 2)` клиент отправляет одно `notifications/cancelled` с `requestId` подписки, продолжает подключение без обновлений и читает `tools/list`; при `close()` второго `notifications/cancelled` на этот id нет

#### Scenario: Probe отклонён modern-ошибкой
- **WHEN** сервер отвечает на `server/discover` ошибкой `-32021`
- **THEN** `initialize` не отправлен, соединение закрыто, `mcp.server.failed` с причиной `server rejected the probe (code -32021)`

#### Scenario: Запрос modern-сервера без ответа
- **WHEN** modern-сервер после подключения присылает запрос `{"id": 7, "method": "sampling/createMessage"}`
- **THEN** клиент не пишет в транспорт ни ответа, ни ошибки с `id: 7`, лог `mcp.message.ignored` с `kind: server_request` и `method: sampling/createMessage`, сервер подключён

#### Scenario: Ping в окне рукопожатия
- **WHEN** legacy-сервер после отката на `initialize` присылает `ping` до ответа на `initialize`
- **THEN** клиент отвечает на `ping` пустым `result` с тем же `id`, затем рукопожатие завершается как обычно

#### Scenario: Сервер снял подписку
- **WHEN** modern-сервер после подтверждения подписки присылает `notifications/cancelled` с `requestId`, равным id `subscriptions/listen`, а затем `notifications/tools/list_changed` с тем же `subscriptionId`
- **THEN** лог `mcp.message.ignored` с `kind: subscription_closed`, сервер подключён, уведомление `list_changed` не вызывает `tools/list`, при `close()` клиент не отправляет `notifications/cancelled` на id подписки

### Requirement: Вызов инструмента, отмена и таймаут
`McpClient.callTool` SHALL отправлять `tools/call {name, arguments}` с исходным именем инструмента сервера (в modern — с `_meta` протокола).

- **Отмена.** При отмене токена вызова клиент SHALL сразу завершить вызов `CancelledException` и один раз подать сигнал отмены по `basic/patterns/cancellation.md`:
  - stdio (обе эпохи) — `notifications/cancelled {requestId, reason}`;
  - Streamable HTTP modern — только закрытие потока ответа запроса, без `notifications/cancelled`;
  - Streamable HTTP legacy — `notifications/cancelled` и закрытие потока ответа.

  Ответ, пришедший после отмены или таймаута, SHALL игнорироваться с `mcp.message.ignored` и не менять состояние.
- **Таймаут** вызова — `McpServerConfig.callTimeout` сервера (ключ конфигурации `mcp.servers[*].call_timeout`, design.md change `add-agent-configuration`, D10). Если он `null` (серверы `session/new` и серверы конфига без ключа) — `McpClientOptions.callTimeout` коннектора, по умолчанию 10 минут. По истечении — тот же сигнал отмены и результат-ошибка `MCP server <id> did not answer tools/call within <n> s.`, где `<n>` — таймаут этого сервера в секундах.
- **Обрыв.** Закрытие транспорта (`done`) или обрыв потока ответа запроса при живом транспорте (`abortedRequests` порта `McpTransport`) во время вызова SHALL давать результат-ошибку `MCP server <id> disconnected during the call: <reason>` без автоматического повтора `tools/call`. Вызов сервера, упавшего раньше, — `MCP server <id> is not connected. Continue without it.`
- **Ошибки ответа:**
  - ошибка JSON-RPC — `MCP server <id> returned an error: <message> (code <code>)`;
  - локальный сбой HTTP-транспорта без JSON-RPC-тела — `MCP server <id> transport error: <reason>`, без кода;
  - ответ не по схеме или неизвестный `resultType` — `MCP server <id> returned an invalid tools/call result.`;
  - `resultType: input_required` — `MCP server <id> asked for client input, which is not supported.`

Ни одна из этих ошибок НЕ SHALL прерывать ход (TOOL-3). Ошибка в потоке `incoming` или `abortedRequests` транспорта SHALL переводить клиент сервера в «не подключён» с `mcp.server.failed` и причиной `disconnected: transport error`.

#### Scenario: Отмена хода доходит до stdio-сервера
- **WHEN** fake stdio-сервер держит `tools/call`, а клиент ACP присылает `session/cancel`
- **THEN** сервер получает ровно одно `notifications/cancelled` с `requestId` вызова, `tool_call_update` — `cancelled`, ход завершается `stopReason: cancelled`

#### Scenario: Отмена на modern HTTP
- **WHEN** вызов modern HTTP-сервера отменён, пока поток ответа открыт
- **THEN** поток ответа закрыт клиентом, POST с `notifications/cancelled` не отправлен, итог `cancelled`

#### Scenario: Ответ сразу после отмены
- **WHEN** ответ сервера на вызов приходит после сигнала отмены
- **THEN** итог вызова остаётся `cancelled`, ответ записан в лог `mcp.message.ignored` с `kind: late_response`

#### Scenario: Процесс сервера упал во время вызова
- **WHEN** процесс stdio-сервера выходит, пока вызов ждёт ответа
- **THEN** результат вызова — ошибка `MCP server fake disconnected during the call: …`, ход продолжается следующим шагом модели

#### Scenario: Ошибка сервера
- **WHEN** сервер отвечает на `tools/call` ошибкой `-32602` «Unknown tool»
- **THEN** результат — ошибка с этим сообщением и кодом, outcome `failed`, ход продолжается

#### Scenario: Сервер просит ввод
- **WHEN** modern-сервер отвечает на `tools/call` `resultType: "input_required"`
- **THEN** результат — ошибка `… asked for client input, which is not supported.`, повторного `tools/call` нет

#### Scenario: Таймаут сервера сильнее общего
- **WHEN** `McpClientConnector` создан с `McpClientOptions(callTimeout: 10 min)`, сервер `a` имеет `callTimeout: 2 s`, сервер `b` — `null`, и оба не отвечают на `tools/call` на `FakeClock`
- **THEN** через 2 с вызов `a` завершается ошибкой `… within 2 s.` и сигналом отмены, а вызов `b` ещё ждёт до 600 с

### Requirement: Обновление списка инструментов
По `notifications/tools/list_changed` клиент SHALL перечитать `tools/list`; в modern уведомление принимается только с `io.modelcontextprotocol/subscriptionId` своей подписки `subscriptions/listen`, в legacy — с общего канала stdio или GET-потока HTTP. Уведомление во время перечитывания SHALL ставить один повтор, а не параллельное перечитывание. Уведомление, пришедшее во время подключения, SHALL вызывать одно перечитывание сразу после рукопожатия. Сбой перечитывания SHALL оставлять прежний набор и сервер подключённым, с логом `mcp.tools.refresh_failed {server, reason}` (warning). Таймаут страницы `tools/list` перечитывания (`connectTimeout` сервера) SHALL сопровождаться одним сигналом отмены своего транспорта на id этой страницы (stdio — `notifications/cancelled`, HTTP — закрытие потока ответа; `cancellation.md`, «Timeouts»); причина — `no answer to tools/list`. Новый набор SHALL проходить те же правила имён и коллизий, что при подключении; коллизия в обновлении SHALL отключать сервер, чьё обновление её вызвало. Ядро SHALL применять его только на границе шага, до сборки запроса к модели, и никогда внутри пакета вызовов. Применение SHALL сопровождаться логом `mcp.tools.changed` с добавленными и удалёнными именами.

#### Scenario: Новый инструмент между шагами
- **WHEN** сервер присылает `list_changed` с новым инструментом `lookup` во время исполнения пакета вызовов
- **THEN** вызовы пакета исполняются по прежнему набору, а следующий запрос к модели содержит схему `mcp__fake__lookup`

#### Scenario: Два уведомления подряд
- **WHEN** сервер присылает два `list_changed` подряд
- **THEN** клиент делает не больше двух `tools/list`, и итоговый набор соответствует последнему ответу

#### Scenario: Уведомление во время подключения
- **WHEN** сервер присылает `list_changed` после подписки, но до ответа на первый `tools/list`
- **THEN** после подключения клиент делает ещё один `tools/list`, и набор сессии соответствует второму ответу

#### Scenario: Перечитывание не удалось
- **WHEN** после `list_changed` сервер отвечает на `tools/list` ошибкой `-32603`
- **THEN** набор инструментов сервера прежний, сервер подключён, лог `mcp.tools.refresh_failed` с причиной `tools/list failed (code -32603)` без текста ошибки сервера

#### Scenario: Таймаут перечитывания шлёт отмену
- **WHEN** после `list_changed` stdio-сервер не отвечает на `tools/list` дольше `connectTimeout`
- **THEN** клиент отправляет одно `notifications/cancelled` с `requestId` этого `tools/list`, набор прежний, сервер подключён, лог `mcp.tools.refresh_failed` с причиной `no answer to tools/list`

#### Scenario: Коллизия в обновлении
- **WHEN** сервер `b`, стоящий в списке позже `a`, работает, а `a` присылает `list_changed` с инструментом, чьё имя совпало с инструментом `b`
- **THEN** отключён `a` с `mcp.server.failed`, причина называет оба сервера; инструменты `b` остаются

### Requirement: stdio-транспорт MCP
`StdioProcessTransport` пакета `codelab_agent_io` (`lib/src/mcp/stdio_process_transport.dart`) SHALL реализовывать порт ядра `McpTransport`:
- **Запуск.** Процесс `command` с `args` в рабочей папке сессии; родительское окружение не наследуется. Ошибка запуска — `McpTransportException` с причиной `spawn failed: …`, отменённый до запуска `cancel` — `cancelled`. `open` получает логгер сессии (с `session_id`) и пишет через него события транспорта.
- **Окружение.** Только переменные базового набора §4.5 (`PATH`, `HOME`, `USER`, `LANG`, `LC_ALL`, `TMPDIR`, `SHELL`) со значениями хоста и `env` сервера поверх них (ENV-6); список — общий allowlist `codelab_agent_io`.
- **Кадры.** Одна строка UTF-8 на сообщение. Исходящее сообщение с переводом строки SHALL отклоняться до записи. Входящая строка ровно 16 МиБ SHALL приниматься, длиннее — закрывать транспорт с причиной `message too large`. stderr SHALL читаться всегда и попадать в лог `mcp.server.stderr` только уровнем debug, не больше 4 КиБ на строку.
- **Закрытие.** Пока процесс сервера жив, снять его потомков (срок утилиты снимка 500 мс) до закрытия stdin; закрыть stdin, ждать выхода 2 с; затем завершить дерево через `ProcessTree` пакета `codelab_process` со снимком и сроком 5 с (spec process-tree-termination «Завершение дерева дочерних процессов»; design.md change `add-client-process-tree-termination`, D9): `SIGTERM` серверу, если он не вышел, и живым потомкам из снимка одним проходом, общий срок 5 с от `SIGTERM` для всего дерева, `SIGKILL` выжившим. Потомок SHALL NOT получать `SIGKILL` раньше срока из-за того, что сервер вышел раньше, и SHALL получать сигнал только после сверки пары (pid, время старта) по чтению таблицы того же прохода (D7). Снимок, не полученный до EOF, SHALL передаваться в завершение дерева, и утилита снимка в этом закрытии SHALL NOT вызываться повторно. После `SIGKILL` код выхода SHALL ждаться не дольше 2 с и не позже 9 с от начала закрытия, чтобы вместе с дочитыванием каналов (до 1 с) закрытие уложилось в 10 с (D4). Отказ снимка таблицы процессов — requirement «Остановка своего процесса без обхода дерева» spec `agent-execution-env`. Лог `mcp.server.closed {server, transport, exit_code}` с `session_id`.

#### Scenario: Окружение по allowlist
- **WHEN** тестовый процесс хоста имеет `SECRET_X=1`, а сервер запускается с `env: [{"name":"API_KEY","value":"k"}]`
- **THEN** процесс сервера видит `API_KEY=k` и `PATH` хоста и не видит `SECRET_X`

#### Scenario: Сервер не выходит по EOF
- **WHEN** процесс сервера игнорирует закрытие stdin и `SIGTERM`
- **THEN** `close()` завершает его `SIGKILL` вместе с потомками не позже 10 с, в том числе когда утилита снимка зависает (шов `ProcessTree`)

#### Scenario: Ошибка запуска
- **WHEN** `command` указывает на несуществующий файл
- **THEN** подключение заканчивается `mcp.server.failed` с причиной `spawn failed: …`, сессия создаётся без инструментов сервера

#### Scenario: Потомок переживает выход сервера по EOF
- **WHEN** процесс сервера запустил в фоне потомка, игнорирующего EOF и `SIGTERM`, и сам выходит по закрытию stdin
- **THEN** вышедший сервер сигналов не получает, потомок получает `SIGTERM` и через 5 с `SIGKILL`, потомка нет в таблице процессов, `close()` завершается не позже 10 с

### Requirement: Транспорт streamable HTTP
`StreamableHttpTransport` пакета `codelab_agent_mcp` SHALL работать на `http.Client`, переданном хостом, по `basic/transports/streamable-http.md`.

- **Обе эпохи.**
  - Каждое сообщение — `POST` с `Content-Type: application/json` и `Accept: application/json, text/event-stream`; заголовки сервера идут вместе со служебными, служебные их перекрывают.
  - Ответ запроса принимается как `application/json` или как поток `text/event-stream` (`SseDecoder` ядра, комментарии keep-alive пропускаются); для уведомлений — `202 Accepted`.
  - Редиректы не выполняются: `3xx` закрывает соединение, лог `mcp.server.failed` с причиной `disconnected: HTTP redirect (<status>) is not followed` без URL и `Location`. Сбой соединения — `disconnected: connection failed: <runtimeType>`.
  - Лимит 16 МиБ SHALL применяться к телу JSON-ответа и к одному событию SSE-потока (поток ответа, `subscriptions/listen`, legacy GET), а не ко всему потоку.
  - `200 application/json` без ответа на id своего запроса: JSON-RPC-ошибка с `id: null` SHALL привязываться к запросу с кодом сервера, иначе — локальный сбой `unexpected response (HTTP 200)`.
  - Отмена в modern SHALL прерывать HTTP-запрос и до получения заголовков ответа.
  - Принимаются только схемы `http` и `https`: иначе `open` отказывает с `invalid url`, и коннектор пишет `mcp.server.failed` с этой причиной.
  - Ответ без JSON-RPC-тела НЕ SHALL оформляться JSON-RPC-ошибкой: транспорт SHALL сообщать его типизированным сбоем запроса через порт `McpTransport` (id, причина, признак повторяемости) с причиной `HTTP <status>`, `response body too large` (тело больше 16 МиБ), `invalid JSON in the response` или `unexpected response (HTTP <status>)`. Модель видит `MCP server <id> transport error: <reason>` без кода, лог — `'<method> failed: <reason>'`. Ошибка с JSON-RPC-телом, в том числе с `id: null`, SHALL привязываться к id запроса своего POST.
- **Modern.**
  - Каждый POST несёт `MCP-Protocol-Version: 2026-07-28` и `Mcp-Method`, `tools/call` — ещё `Mcp-Name` и `Mcp-Param-<имя>` для свойств `inputSchema` с `x-mcp-header`. Значения вне безопасного ASCII кодируются `=?base64?…?=`.
  - Ответ `-32020` на `tools/call` SHALL давать один `tools/list` и один повтор вызова с новым id; перечитывание идёт через общий цикл обновления: изменение набора сообщается ядру только при реальном изменении, сбой — `mcp.tools.refresh_failed`.
  - Свойство с `x-mcp-header` без `type` SHALL считаться невалидным: инструмент исключается с `mcp.tool.invalid` и `reason: invalid x-mcp-header`.
  - `Mcp-Session-Id`, GET и `DELETE` НЕ SHALL использоваться.
- **Legacy.**
  - `Mcp-Session-Id` из ответа на `initialize` шлётся в следующих запросах; `MCP-Protocol-Version` — для `2025-06-18` и `2025-11-25`, его ставит транспорт по ответу `initialize` и только из принятого набора версий; `McpClient` зеркалит заголовки только в modern.
  - GET-поток уведомлений открывается при `tools.listChanged` (`405` — потока нет).
  - `404` при выданном `Mcp-Session-Id` — конец соединения с `mcp.server.closed {transport: http, reason: HTTP session expired}` (сознательное отступление от повторного `initialize` legacy: переподключения в MVP нет).
  - При закрытии — `DELETE` (best effort, ожидание не дольше 2 с).
  - Поток ответа, закрытый сервером до ответа после события с `id`, SHALL возобновляться `GET` с `Last-Event-ID` после паузы `retry` (без `retry` — 1 с; `retry` больше 24 ч игнорируется, пауза зажата `connectTimeout` сервера), не больше 5 раз на запрос; неудачное возобновление — debug-лог `mcp.message.ignored` с `kind: stream_resume_failed`, конец GET-потока — с `kind: notification_stream_closed` и `reason` (`docs/protocols/mcp/specification/2025-11-25/basic/transports.md`). Это дочитывание того же ответа, а не новый `tools/call`.
- **Повтор после обрыва** (`changelog.md`, п. 9). Без возобновления оборванный запрос `tools/list`, `server/discover` и `subscriptions/listen` SHALL повторяться один раз с новым id; новый id `subscriptions/listen` становится `subscriptionId`, `list_changed` со старым id НЕ SHALL приниматься. Для подписки, оборванной после подтверждения, клиент SHALL после подтверждения переизданной ровно один раз перечитать `tools/list`, чтобы не потерять изменения из окна обрыва; переиздание до первого `tools/list` подключения отдельного перечитывания не даёт. Ожидание подтверждения переизданной подписки после подключения — `min(5 с, connectTimeout / 2)`. Повторный обрыв подписки — жизнь без обновлений (`subscription_failed` до подтверждения, `subscription_closed` после). `tools/call` НЕ SHALL повторяться автоматически, результат — «disconnected during the call».

#### Scenario: Ответ потоком SSE
- **WHEN** `MockClient` отвечает на `tools/call` потоком `text/event-stream` с уведомлением `notifications/progress` и затем ответом
- **THEN** вызов получает результат из ответа, уведомление записано `mcp.message.ignored`, транспорт жив

#### Scenario: Заголовки modern-вызова
- **WHEN** modern-клиент вызывает инструмент `get_weather`, у которого свойство `region` помечено `x-mcp-header: Region`, с аргументами `{"region": "Москва"}`
- **THEN** POST несёт `MCP-Protocol-Version: 2026-07-28`, `Mcp-Method: tools/call`, `Mcp-Name: get_weather` и `Mcp-Param-Region: =?base64?…?=` с UTF-8 значения, и не несёт `Mcp-Session-Id`

#### Scenario: Сессия legacy-сервера
- **WHEN** legacy-сервер отвечает на `initialize` с заголовком `Mcp-Session-Id: s-1` и версией `2025-06-18`
- **THEN** каждый следующий `POST` и `DELETE` при закрытии несут `Mcp-Session-Id: s-1` и `MCP-Protocol-Version: 2025-06-18`

#### Scenario: Редирект не выполняется
- **WHEN** сервер отвечает `307` с `Location` на другой хост
- **THEN** запрос на другой хост не отправлен, подключение заканчивается `mcp.server.failed` с причиной `disconnected: HTTP redirect (307) is not followed`, в которой нет URL

#### Scenario: Схема URL не http
- **WHEN** HTTP-сервер задан с `url` `ftp://example.com/mcp`
- **THEN** подключение заканчивается `mcp.server.failed` с причиной `invalid url`, запрос не отправлен

#### Scenario: Ответ без JSON-RPC-тела
- **WHEN** сервер отвечает на `tools/list` статусом `500` без тела
- **THEN** запрос завершён локальным сбоем транспорта с причиной `HTTP 500`, JSON-RPC-кода нет, причина в логе — `tools/list failed: HTTP 500`

#### Scenario: Опрос legacy-потока
- **WHEN** legacy-сервер `2025-11-25` отправляет событие `id: e1` с `retry: 100` и закрывает соединение потока ответа на `tools/call` до ответа
- **THEN** через 100 мс клиент отправляет `GET` с `Last-Event-ID: e1`, получает ответ вызова из возобновлённого потока, второго `tools/call` нет

#### Scenario: Обрыв modern-потока на вызове
- **WHEN** поток ответа modern-сервера на `tools/call` обрывается без ответа
- **THEN** результат — «disconnected during the call», повторного `tools/call` нет; оборванный `tools/list` повторён один раз с новым id

#### Scenario: Оборванная подписка переиздаётся
- **WHEN** поток ответа modern-сервера на `subscriptions/listen` обрывается без ответа после подтверждения
- **THEN** клиент один раз отправляет `subscriptions/listen` с новым id, после его подтверждения ровно один раз перечитывает `tools/list`, принимает `list_changed` только с новым `subscriptionId`; при втором обрыве сервер остаётся подключённым без обновлений

#### Scenario: Истёкшая legacy-сессия
- **WHEN** после legacy-подключения `POST` получает `404`
- **THEN** транспорт закрыт с причиной `HTTP session expired`, следующий вызов инструментов сервера — ошибка «is not connected»

### Requirement: Проекция результата MCP-инструмента
`McpTool` SHALL сводить `CallToolResult.content` в один `TextContent` в порядке блоков (части соединяются `\n`):
- `text` — как есть;
- `resource` с `text` — `<resource uri="<uri>">\n<text>\n</resource>`;
- `resource` с `blob` — `[binary resource <uri>, <n> bytes, not shown]`;
- `resource_link` — `[resource link: <uri> (<name>)]`;
- `audio` — `[audio omitted: <mimeType>, <n> bytes]`;
- `image` — отдельный `ImageContent`, если модель шага принимает картинки, иначе `[image omitted: the model does not accept images (<mimeType>)]`;
- неизвестный тип — `[unsupported content: <type>]`;
- пустой `content` — канонический JSON `structuredContent`, если он есть, иначе `[MCP tool returned no content]`.

`isError: true` SHALL давать outcome `failed`.

#### Scenario: Смешанное содержимое
- **WHEN** сервер возвращает блоки `text` «a», `resource_link` `file:///x` с именем `x` и `resource` с текстом «b»
- **THEN** результат — один огороженный `TextContent`: `a\n[resource link: file:///x (x)]\n<resource uri="…">\nb\n</resource>`

#### Scenario: Картинка для модели без картинок
- **WHEN** модель шага не принимает картинки, а сервер возвращает `image` `image/png`
- **THEN** в результате текст `[image omitted: the model does not accept images (image/png)]` и нет `ImageContent`

#### Scenario: Ошибка инструмента
- **WHEN** сервер возвращает `{"content":[{"type":"text","text":"not found"}],"isError":true}`
- **THEN** `tool_call_update` — `failed`, модель получает огороженный текст `not found`

### Requirement: Наблюдаемость MCP без секретов
Клиент, транспорты и ядро SHALL писать события `mcp.server.skipped`, `mcp.server.era`, `mcp.server.connect`, `mcp.server.failed`, `mcp.server.closed`, `mcp.server.stderr` (debug), `mcp.tools.changed`, `mcp.tools.refresh_failed`, `mcp.tool.invalid`, `mcp.tool.description_truncated`, `mcp.call.cancelled`, `mcp.call.timeout`, `mcp.message.ignored` (debug) с полями design.md, D13, `session_id` и `server`. События `mcp.server.connect` и `mcp.server.failed` MCP-клиента и коннектора для конкретного сервера SHALL нести и поле `origin` (`session` — сервер из `mcpServers` клиента, `config` — сервер конфигурации): по WebSocket с `--local-exec` процессы серверов клиента запускаются на машине агента, и источник запуска должен быть виден в логе (design.md change `add-agent-remote-exec`, D10, Q3). Значения `env`, `headers`, `args`, `Mcp-Session-Id`, `Mcp-Param-*` и тела сообщений НЕ SHALL попадать ни в одно поле лога. Поле `reason` SHALL содержать только текст кода CodeLab: `message` и `data` ошибки сервера, неизвестный `resultType` и `serverInfo` в него НЕ SHALL входить. Версии протокола от сервера (`protocolVersion`, `supportedVersions`) SHALL входить только после проверки формата `YYYY-MM-DD`; не прошедшие проверку SHALL отбрасываться. Имя метода запроса сервера SHALL попадать только в `mcp.message.ignored` с `kind: server_request` (debug), не длиннее 64 символов по рунам; ошибка JSON-RPC описывается как `'<method> failed (code N)'`, непредвиденное исключение — `unexpected error: <runtimeType>`; длина — не больше 200 символов с обрезкой по рунам. Описания серверов НЕ SHALL записываться в журнал сессии.

#### Scenario: Секреты не в логе
- **WHEN** сессия подключает stdio-сервер с `env` `API_KEY=sk-123` и HTTP-сервер с заголовком `Authorization: Bearer t-456`, оба сервера падают
- **THEN** ни одна запись `RecordingLogger` и ни одна строка журнала сессии не содержит `sk-123` и `t-456`

#### Scenario: Текст ошибки сервера не в логе
- **WHEN** сервер отвечает на `tools/list` при подключении ошибкой `-32603` с `message` `token sk-789 expired`
- **THEN** `mcp.server.failed` имеет причину `tools/list failed (code -32603)`, и ни одна запись лога не содержит `sk-789`

#### Scenario: Источник сервера в логе
- **WHEN** сессия подключает stdio-сервер `a` из `mcpServers` клиента и stdio-сервер `b` из конфигурации
- **THEN** `mcp.server.connect` сервера `a` несёт `origin: "session"`, сервера `b` — `origin: "config"`

### Requirement: Fake MCP-сервер для тестов
`codelab_agent_mcp` SHALL предоставлять в `lib/testing.dart` собственный `FakeMcpServer` с эпохой `modern`, `legacy` или `dualEra` (design.md, D15):
- **Modern:** `server/discover`, проверка `_meta` (`-32602`, `-32022`), `subscriptions/listen`, `resultType`, проверка HTTP-заголовков (`-32020`).
- **Legacy:** `initialize` с настраиваемой версией ответа, `ping`, ошибка или молчание на `server/discover`, `Mcp-Session-Id`, GET-поток, `DELETE`.
- **Общий сценарий:** инструменты, результаты по имени, задержка, ожидание отмены, падение, `list_changed`, `input_required`.
- **Запись:** полученные `tools/call`, `notifications/cancelled` и закрытые потоки ответов.
- **Входы:** пара транспортов в памяти и HTTP-обработчик для `MockClient`.

Реальный процесс fake-сервера для e2e SHALL запускаться точкой входа `apps/codelab_agent/test/support/fake_mcp_stdio_server.dart` поверх того же `FakeMcpServer`.

#### Scenario: Сервер записывает вызовы
- **WHEN** тест вызывает `mcp__fake__echo {"text":"hi"}` через fake-сервер в памяти
- **THEN** `FakeMcpServer.calls` содержит ровно `{"name":"echo","arguments":{"text":"hi"}}`

### Requirement: Переподключение и состояние серверов сессии
Сессия `McpClientConnector` SHALL вести каждый свой сервер — из конфига (`origin: config`) и из `session/new` (`origin: session`) — по автомату `connecting`, `connected`, `failed`, `disabled` (`agent-core-architecture` §17.5.7; design.md, D11).

**Переходы:**
- `connected` → `failed`: процесс вышел, транспорт закрыт, HTTP 404 сессии;
- `connecting` → `failed`: ошибка или таймаут `initialize`/`tools/list`;
- `failed` → `connecting`: после задержки `min(30 с, 2^attempt с × (1 + 0.2·r))`, где `attempt` — число предыдущих сбоев подряд, а `r ∈ [0, 1)` — из `Random`, переданного хостом;
- `connecting` → `failed` без таймера: отмена токена запроса (`McpConnectRequest.cancel` — закрытие сессии или `dispose()` во время попытки, в том числе во время раскрытия секретов) с `lastError` `connection cancelled`, без `mcp.server.failed`;
- `disabled` — коллизия имён, `enabled: false` или `setEnabled(name, false)`.

Счётчик `attempt` SHALL сбрасываться только после соединения, прожившего не меньше 10 с. Таймеры SHALL создаваться через `Clock.timer`, а `r` — браться из `Random`; оба `McpClientConnector` SHALL получать от хоста (PKG-6), коннектор НЕ SHALL создавать `Timer` и читать системные часы. Сервер, не подключившийся при создании сессии, SHALL тоже переходить в `failed` и пробоваться в фоне; ответ `session/new` ждёт только первую попытку.

**Вызовы инструментов:**
- вызов в полёте при падении сервера SHALL завершаться результатом `isError` с текстом `MCP server <name> disconnected during the call: <reason>` и НЕ SHALL повторяться;
- вызов, пока сервер после успешного подключения не в `connected` (простой до повтора или идущая попытка), SHALL давать `isError` с текстом `MCP server <name> is not connected (retry in <n>s). Continue without it or try later.`, без обращения к транспорту; `n` — секунды до назначенной попытки, округлённые до целого и не меньше 1 (попытка не назначена — 1);
- инструменты SHALL переживать переподключение: после него вызов того же инструмента SHALL идти на новое соединение без пересоздания инструмента в реестре.

Инструменты упавшего сервера SHALL оставаться в реестре. Новый набор после таймерного переподключения SHALL применяться только через `takeUpdate()` на границе шага; неизменённый набор обновления НЕ SHALL давать. Явные действия, во время которых ход модели не идёт, — начальное подключение, `reconnect`, `setEnabled(name, true)`, `replaceServers`, — SHALL регистрировать инструменты в наборе сессии коннектора (`tools`, с проверкой коллизий) сразу по итогу своей попытки, а не по таймерной отметке «набор изменился»; реестр сессии ядра получает набор ближайшим `takeUpdate()` (до следующего шага или хода).

`close()` сессии и `AgentRuntime.dispose()` SHALL отменять таймеры и идущие подключения; сервер в `connecting` SHALL переходить в `failed` с `lastError` `connection cancelled` без `mcp.server.failed` и без таймера. Подключение, завершившееся после `close()`, SHALL закрываться сразу и не регистрироваться. Процессов stdio после `close()` НЕ SHALL оставаться.

**Порт `McpSessionTools`:**
- `servers` SHALL возвращать сводку каждого сервера сессии в порядке списка, в любом состоянии, включая `failed` и `disabled`: `McpServerSummary {name, toolCount, origin, transport, state, lastError, retryIn}`, где `retryIn` — только у `failed` с назначенным повтором, а `toolCount` у `disabled` — 0. Новые поля SHALL иметь умолчания конструктора (`origin: session`, `transport: stdio`, `state: connected`, без `lastError` и `retryIn`);
- `lastError` SHALL быть текстом кода CodeLab (правила «Наблюдаемость MCP без секретов») не длиннее 200 символов, без значений `env`, `headers` и секретов;
- `reconnect(name)` SHALL разрывать соединение и подключать сервер сразу; неизвестное имя или сервер в `disabled` — ничего. Сервер, удалённый идущей `replaceServers`, НЕ SHALL подключаться вызовами `setEnabled(name, true)` или `reconnect(name)`, пришедшими во время замены;
- `setEnabled(name, enabled)` SHALL менять состояние только в этой сессии и в памяти. `setEnabled(name, false)` SHALL закрывать транспорт, снимать таймер и давать `disabled` с `lastError` `disabled by /mcp disable`. `setEnabled(name, true)` SHALL подключать и сервер, выключенный конфигом (`enabled: false`), — с параметрами, которые коннектор получил последними, то есть применённого снимка (R6-1); сервер, выключенный коллизией имён, SHALL подключаться заново, а повторная коллизия — снова давать `disabled` с `lastError` `tool name collision: <имя инструмента>`.

Сервер конфига с `enabled: false` SHALL приходить коннектору с признаком `McpServerConfig.enabled == false` и находиться в состоянии `disabled` без подключения. `McpServerConfig.sameConnection` НЕ SHALL учитывать `enabled`; `replaceServers` SHALL считать сервер прежним, только если совпали параметры соединения и `enabled`, а у сервера с ручным выбором `setEnabled` — ещё и `connectTimeout`/`callTimeout` (R6-2): `true → false` закрывает сервер, `false → true` подключает новый. Сервер, выключенный `setEnabled(name, false)`, `replaceServers` с прежним описанием НЕ SHALL будить (R6-2).

Шаблоны `${secret:…}` сервера конфига SHALL раскрываться заново перед каждой попыткой подключения функцией раскрытия `McpConnectRequest.expandSecrets` (`McpSecretExpander`), которую передаёт ядро; коннектор зовёт её только для сервера с непустыми `secretValues`. Значение секрета НЕ SHALL храниться в коннекторе между попытками. Неудачное раскрытие — `McpSecretsException(reason)` — SHALL быть сбоем попытки: транспорт не открывается, состояние `failed`, `lastError` — `reason` (`secret <name> is not set`, `secret <name> cannot be read: <backend> is unavailable` или `no secret store`) без значения, затем обычная задержка повтора. Сервер при этом SHALL оставаться в `servers`.

**Логи:**
- `mcp.server.failed {server, transport, reason}` (warning) — на первом и каждом десятом подряд сбое; пишет только супервизор сессии коннектора: `McpClient` под ним свои записи сбоев НЕ SHALL писать (`logFailures: false`);
- `mcp.server.retry {server, attempt, delay_ms}` (info) — на остальных; `attempt` — номер сбоя подряд, считая с 1;
- `mcp.server.state {server, from, to}` (debug);
- `mcp.server.connect` — на каждом успехе.

Все записи — с `session_id`, без значений `env`, `headers` и текстов сервера.

#### Scenario: Задержки повторов
- **WHEN** fake-транспорт закрывается сразу после каждого подключения, используются `FakeClock` и `Random(0)`
- **THEN** попытки идут через ≈1, 2, 4, 8, 16, 30, 30 с, каждая задержка не меньше базовой и не больше базовой плюс 20 %, и не больше 30 с (`core/mcp-reconnect-after-crash`, E-04)

#### Scenario: Логи серии сбоев
- **WHEN** сервер падает сразу после каждого подключения одиннадцать раз подряд
- **THEN** `mcp.server.failed` записан на 1-м и 10-м сбое, остальные девять — `mcp.server.retry` с `attempt` 2…9 и 11; `McpClient` записей `mcp.server.failed` не добавил

#### Scenario: Сброс после стабильного соединения
- **WHEN** сервер после трёх неудач подключился, проработал 10 с и упал
- **THEN** следующая задержка ≈1 с

#### Scenario: Вызов в полёте и вызов во время простоя
- **WHEN** сервер падает во время вызова `mcp__docs__search`, а модель вызывает его снова до переподключения
- **THEN** первый вызов — `isError` с `disconnected during the call`, второй — `isError` с `is not connected (retry in <n>s)`; повторной отправки первого вызова серверу нет

#### Scenario: Новый набор после переподключения
- **WHEN** сервер переподключается во время пакета вызовов и отдаёт в `tools/list` новый инструмент
- **THEN** пакет исполняется по прежнему набору, а следующий запрос к модели содержит новую схему

#### Scenario: Закрытие сессии во время ожидания повтора
- **WHEN** сервер в `failed` ждёт повтора, и сессия закрывается
- **THEN** таймер отменён, новых процессов не запускается, лог `mcp.server.retry` больше не появляется

#### Scenario: Подключение завершилось после закрытия
- **WHEN** подключение stdio-сервера завершается после `close()` сессии
- **THEN** транспорт закрыт сразу, инструменты не зарегистрированы, процесс сервера завершён

#### Scenario: Секрет не задан при повторе
- **WHEN** сервер конфига с заголовком `${secret:codelab/mcp/gh/authorization}` упал, а секрет к следующей попытке удалён
- **THEN** состояние `failed`, `lastError` — `secret codelab/mcp/gh/authorization is not set`, следующая попытка — по расписанию задержек

#### Scenario: Выключенный конфигом сервер
- **WHEN** конфиг задаёт сервер `docs` с `enabled: false`, затем `setEnabled("docs", true)`
- **THEN** до вызова `servers` содержит `docs` в состоянии `disabled` и процесс не запущен; после вызова сервер подключается в этой сессии, конфиг не изменён

#### Scenario: Состояние серверов
- **WHEN** у сессии серверы `github` (config, http, подключён, 12 инструментов) и `docs` (session, stdio, `failed` после выхода процесса с кодом 1)
- **THEN** `servers` возвращает обе сводки в порядке списка, у `docs` — `lastError` `process exited with code 1` и `retryIn`

#### Scenario: Инструмент после переподключения
- **WHEN** сервер `docs` упал и переподключился по таймеру с тем же набором инструментов, а модель вызывает `mcp__docs__search`
- **THEN** вызов идёт на новое соединение и завершается `completed`; `takeUpdate()` обновления не даёт, реестр сессии не менялся

#### Scenario: Явное переподключение регистрирует сразу
- **WHEN** сервер `docs` в `failed` с `retryIn` 20 с, и вызывается `reconnect("docs")`, а сервер отдаёт новый инструмент
- **THEN** попытка идёт сразу, не дожидаясь таймера; после возврата `reconnect` сервер `connected`, `tools` коннектора уже содержит новый инструмент, а ближайший `takeUpdate()` отдаёт обновление

#### Scenario: Отмена во время подключения
- **WHEN** первая попытка подключения сервера `slow` ещё идёт, и токен запроса отменяется
- **THEN** транспорт `slow` закрыт, состояние `failed` с `lastError` `connection cancelled`, `retryIn` нет, таймера повтора и записи `mcp.server.failed` нет

#### Scenario: Включение выключенного сервера с параметрами применённого снимка
- **WHEN** коннектор получил stdio-сервер `d` с `enabled: false` и `command: a`, затем `setEnabled("d", true)`
- **THEN** запущен процесс `a` — команда из описания, переданного коннектору; другой команды коннектор не знает (R6-1)

#### Scenario: Ручное действие во время замены
- **WHEN** `replaceServers` удаляет сервер `old`, и до её завершения вызываются `setEnabled("old", true)` и `reconnect("old")`
- **THEN** транспорт `old` не открывается, после замены `old` нет в `servers`

### Requirement: Поток состояний серверов сессии
`McpSessionTools` SHALL предоставлять `Stream<List<McpServerSummary>> get changes` — полный список сводок серверов сессии в порядке `servers` после каждой смены состояния (`connecting`, `connected`, `failed`, `disabled`), числа инструментов, `lastError` или состава серверов (`replaceServers`, `setEnabled`, `reconnect`) (`17-5-agent-setup.md`, OQ4; design.md change `add-provider-setup-ui`, D12). Поток SHALL быть широковещательным, НЕ SHALL повторять последнее значение новому подписчику (снимок — `servers`) и SHALL закрываться в `close()`. Сводки SHALL подчиняться тем же правилам, что `servers`: `lastError` — текст кода CodeLab без текстов сервера и секретов.

`AgentRuntime` SHALL давать хосту порт состояния MCP сессии (`mcpStatus(SessionId)`: снимок `servers`, `changes`, `reconnect(name)`), для любой открытой сессии: у сессии без MCP-серверов `servers` пуст, а `changes` SHALL присылать список, когда серверы появятся после перезагрузки конфига (решение Q18 design.md). Для неизвестной или закрытой сессии — `null`. Новых методов и полей ACP порт НЕ SHALL вводить.

#### Scenario: Сбой и восстановление сервера
- **WHEN** у сессии сервер `docs` в `connected`, его процесс завершается, затем по `reconnect('docs')` подключается снова
- **THEN** подписчик `changes` получает списки с `docs` в `failed` (с `retryIn`), `connecting` и `connected` в этом порядке; `servers` после этого показывает `connected`

#### Scenario: Первый сервер после перезагрузки конфига
- **WHEN** сессия открыта без MCP-серверов, хост получил `mcpStatus` и подписан на `changes`, затем в конфиг добавлен сервер `docs`, и агент перечитал конфиг
- **THEN** порт был не `null` с пустым `servers`, подписчик получает список с `docs` (`connecting`, затем `connected`) без повторного вызова `mcpStatus`

#### Scenario: Поток закрывается с сессией
- **WHEN** сессия закрывается
- **THEN** поток `changes` завершается, таймеры повторов отменены

