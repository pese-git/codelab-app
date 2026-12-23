# Проекция и запросы к клиенту

Глава описывает две половины одной работы. Первая — как события ядра (`AgentEvent`) становятся кадрами `session/update`, а итог хода — ответом на `session/prompt`. Вторая — как агент просит клиента о разрешении, файлах и терминалах: `AcpPermissionGate` и `AcpClientExecutionEnv` поверх `ClientRequests`.

Краткая таблица проекции и порядок кадров в целом ходе уже даны в [главе ядра](../../codelab_agent_core/doc/03-request-flow.md#проекция-событий-в-sessionupdate). Здесь — поля кадров, статусы, `_meta` и реплей.

## Проекция событий

`projectEvent(event, configOptions:, replay:, subagentResult:, subagentPrefix:)` ([`event_projection.dart`](../lib/src/event_projection.dart)) — чистая функция: событие в список `acp.SessionUpdate`. Пустой список — событие клиенту не передаётся. `switch` исчерпывающий без `default` (ACP-6): новый подтип `AgentEvent` не скомпилируется, пока для него не выбрано соответствие. Параллельно `projectionTable` хранит то же соответствие текстом; тест сверяет её ключи с подтипами иерархии ([глава 4](04-testing.md#проекция)).

Мост вызывает `projectEvent` на каждое событие сессии и ставит кадры в очередь. Состояние (итоги потомков, цепочки) хранит мост, а не функция: он передаёт нужное параметрами.

### Что уходит клиенту

| Событие ядра | Кадр `session/update` | Поля |
|---|---|---|
| `MessageDelta` | `agent_message_chunk` | `content: {type: text, text: <дельта>}` |
| `ThoughtDelta` | `agent_thought_chunk` | то же |
| `ToolCallStarted` | `tool_call` | `toolCallId`, `title`, `kind`, `status: pending`, `rawInput`; `locations` — только если не пусты; `_meta.codelab.subagent {id, type}` — только у вызова `agent` |
| `ToolCallProgress` | `tool_call_update` | `status: in_progress`, `content`: текст, `diff` или `{type: terminal, terminalId}`; терминал — только соединению, которое его создало |
| `ToolCallFinished` | `tool_call_update` | статус, содержимое и `_meta` — по таблице ниже |
| `TaskListChanged` | `plan` | `entries` и `_meta.codelab.taskChange` (см. ниже) |
| `ModeChanged` | `current_mode_update`, затем `config_option_update` | `currentModeId`; полный снимок опций |
| `ModelOptionsChanged` | `config_option_update` | полный снимок опций |
| `SessionTitleChanged` | `session_info_update` | `title`, `updatedAt` |
| `SessionArchivedChanged` | `session_info_update` | `updatedAt` и `_meta.codelab.archived`; только клиенту с согласием `sessionActions` (фильтр в `SessionBridge`), остальным кадра нет |
| `SubagentActivity` | `tool_call` / `tool_call_update` с цепочкой `toolCallId` | только клиенту с согласием; `_meta.codelab.parentToolCallId` |
| `TurnStarted`, `StepStarted`, `ModelRequested`, `MessageStarted`, `MessageEnded`, `ToolPairingRepaired`, `AgentError`, `SubagentStarted`, `SubagentProgress`, `SubagentFinished` | — | клиент их не видит |
| `StepEnded`, `ContextCompacted`, `CompactionDiscarded` | — | usage уходит уведомлением `_codelab/session/usage`, а не `session/update` |
| `TurnEnded` | — | итог хода — ответ на `session/prompt` |

Почему отдельные кадры не нужны:

- `MessageStarted` и `MessageEnded` не уходят: весь текст ответа уже отправлен дельтами.
- `AgentError` не уходит: сбой хода сообщает ответ на `session/prompt`. Мост запоминает последний `AgentError` без повтора в `_failure`.
- `kind` берётся как `acp.ToolKind.values.byName(event.kind.name)`. Названия видов ядра обязаны совпадать с названиями в протоколе; тест `tool_kind_mapping_test.dart` проверяет это по каждому виду. Вид `switchMode` в протоколе есть, а в ядре нет: агент такого вида не порождает.

Содержимое вызова (`acpContent`): текст и картинки идут как есть; рассуждение и вызов, если попали в содержимое, — текстом (`[tool call <имя>]`), а не потерей данных. Правка файла — один `diff` на каждый изменённый файл (`path`, `oldText`, `newText`).

### Статусы вызова

В ACP у вызова четыре статуса: `pending`, `in_progress`, `completed`, `failed`. Кадр `tool_call` всегда идёт со статусом `pending`. `in_progress` отправляет либо хук `markInProgress` (вызов прошёл разрешения и вот-вот исполняется), либо `ToolCallProgress`. Итог — `ToolCallFinished`.

Исходов у ядра больше, чем статусов у протокола, поэтому всё, кроме исполненного вызова, — `failed`, а подробность идёт в `_meta.codelab.outcome` (`finishedStatus`, `finishedMeta`):

| Исход ядра | `status` | `_meta.codelab.outcome` | `content` |
|---|---|---|---|
| `completed` | `completed` | нет | содержимое и diff результата |
| `failed` | `failed` | нет | содержимое результата (текст ошибки) |
| `rejected` | `failed` | `rejected` | содержимое результата |
| `cancelled` | `failed` | `cancelled` | ключа нет; у `agent` с итогом ребёнка — `[]` |
| вызов прерван (`interrupted`; так реплей показывает вызов без результата в оборванном ходе) | `failed` | `interrupted` | содержимое результата |

Пустой `content: []` у отменённого `agent` не случаен: клиент уже получил строку прогресса вида `explore · …`, и без ключа `content` она осталась бы в состоянии «выполняется». Пустой список по ACP означает «только изменённые поля» и снимает её.

Реальная трасса вызова `exec` (запуск `serve --stdio` на сценарной модели; режим `standard`; клиент разрешил вызов и сыграл терминал; `sessionId` и пути замаскированы, `params` запроса разрешения сокращён — целиком он ниже):

```text
a2c {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"<session-id>","update":{"sessionUpdate":"tool_call","toolCallId":"call_1","title":"echo hi","kind":"execute","status":"pending","rawInput":{"command":"echo hi"}}}}
a2c {"jsonrpc":"2.0","id":"perm-1","method":"session/request_permission","params":{ … }}
c2a {"jsonrpc":"2.0","id":"perm-1","result":{"outcome":{"outcome":"selected","optionId":"allow_once"}}}
a2c {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"<session-id>","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"in_progress"}}}
a2c {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"<session-id>","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"in_progress","content":[{"type":"terminal","terminalId":"term_1"}]}}}
a2c {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"<session-id>","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"completed","content":[{"type":"content","content":{"type":"text","text":"hi\n"}}]}}}
```

Видны три кадра `tool_call_update` и порядок: `tool_call` раньше запроса разрешения, `in_progress` после ответа клиента, терминал встроен в вызов до `terminal/wait_for_exit`.

### План и список задач

`TaskListChanged` проецируется в `plan`: `entries` — весь список (`content` — тема задачи, `priority`, `status`), у каждого пункта `_meta.codelab.task {id, owner, blockedBy}`. Описание задачи в ACP не уходит. У самого `plan` живой кадр несёт `_meta.codelab.taskChange {op, actor, toolCallId?, changed, deleted}` — привязку операции к вызову `task_*`; `toolCallId` пропускается у операций `restore`, `assign` и изменений не от вызова. При реплее `taskChange` нет: реплей показывает состояние, а не операцию.

### Вызовы потомков

`SubagentActivity` даёт кадры, только если мост передал `subagentPrefix` — а он передаёт его лишь клиенту с согласием `subagentToolCalls`. Проекция вложенного события идёт теми же правилами, что у вызова корня; меняются только `toolCallId` (цепочка `<префикс>/<id>`) и `_meta.codelab.parentToolCallId`. Текст и рассуждения потомка клиенту не уходят: проекция даёт для них пустой список. Итог вызова `agent` (`SubagentFinished`) приходит в ядре до `ToolCallFinished` вызова; мост запоминает его и передаёт параметром `subagentResult`, а в финальном кадре появляется `_meta.codelab.subagent {id, summary {toolCalls, tokens, durationMs}}` и, при `failed`, `failure`. Клиенту показывается тело отчёта без обёртки `<subagent-report>` и ограды `untrusted-content`, которые нужны только модели.

### Пути для клиента

Ядро держит пути в форме `/c/proj`, а клиент на Windows сравнивает их со своим `cwd` в форме `C:\proj`. Поэтому каждый путь, который уходит клиенту, проходит одну функцию пакета: `SessionPaths` (`session_paths.dart`). Она переводит путь ядра в путь хоста по `AcpServerConfig.hostPaths` (`HostPaths.toHost`). Соединение создаёт `SessionPaths` один раз на сессию (`session/new`, `session/load`) и отдаёт один экземпляр мосту, шлюзу разрешений и окружению.

| Куда уходит путь | Поле | Что делает `SessionPaths` с непредставимым путём |
|---|---|---|
| `session/update`, повтор истории `session/load` | `locations[].path` вызова, `Diff.path` | путь уходит как есть, в лог — `acp.path.unrepresentable` |
| `session/request_permission` | `locations`, `Diff.path` в `toolCall` (те же функции проекции) | так же |
| `session/list` | `SessionInfo.cwd` | так же |
| `fs/read_text_file`, `fs/write_text_file` | `path` | запрос клиенту не отправляется: `FileError(unsupported)` |
| `terminal/create` | `cwd` | запрос не отправляется: `ExecError(spawnFailed, message: 'path is not representable on this host')` |

Буква диска берётся у клиента. Клиентская проверка рабочей папки сравнивает строки с учётом регистра, а `toHost` всегда отдаёт заглавную букву. Клиент с `cwd` `c:\proj` отверг бы `C:\proj\a.dart` как лежащий вне папки. Поэтому путь внутри корня сессии получает букву `cwd` из запроса `session/new` или `session/load` в её регистре, а путь на другом диске (`/d/x.txt`) — заглавную (`D:\x.txt`). В `session/list` записи той же папки, что `cwd` запроса, получают букву запроса. На POSIX-хосте перевод тождественен, буква не применяется.

`acp.path.unrepresentable` — предупреждение с полями `field` (например, `fs/read_text_file.path`, `Diff.path`) и `session_id`. Сам путь в лог не пишется.

## Итог хода

`turnResponse(ended, failure:, cancelRequested:)` строит ответ на `session/prompt`. Таблица «`TurnEnded` → `stopReason`» уже есть [в главе ядра](../../codelab_agent_core/doc/03-request-flow.md#sessionprompt). Детали из кода:

- `cancelRequested` приоритетнее всего: ответ `cancelled`, даже если отмена вызвала ошибки (ACP-5).
- `completed` с исчерпанным лимитом — `max_turn_requests` и `_meta.codelab.budgetExceeded: <имя лимита>`.
- `failed` — исключение `AcpRequestError` `-32603` с сообщением `Turn failed: <сообщение>` и `data.codelab {errorClass, message, retryable}`. `errorClass` — `failure.errorClass?.name ?? failure.cls.name`, а при отсутствии `AgentError` — `unknown`; `message` — текст ошибки или `the turn failed`. `retryable` истинно для классов `network`, `timeout`, `rateLimited`, `server`: повтор хода может пройти; сбой хоста (`hook`, `storage`, `compaction`) повтором не лечится. Сбой не маскируется под `end_turn` (ACP-7).

Ответ строится дважды в двух разных местах: `SessionBridge.prompt` — для запроса, `_turnEndedInfo` — для итога хода, чей запрос остался у закрытого соединения ([глава 2](02-session-bridge.md#отсоединение-и-переподключение)).

## Реплей

`replayUpdates(events)` ([`replay.dart`](../lib/src/replay.dart)) строит историю для `session/load`. Отличия от живой проекции:

| Что в журнале | Живой ход | Реплей |
|---|---|---|
| сообщение пользователя | — (клиент его отправил сам) | `user_message_chunk` на каждый блок |
| ответ ассистента | дельтами `agent_message_chunk` и `agent_thought_chunk` | по одному кадру на блок: непустое рассуждение — `agent_thought_chunk`, текст и картинка — `agent_message_chunk` |
| вызов инструмента | `tool_call` → `in_progress` → `tool_call_update` | один `tool_call` сразу с итоговым статусом, `rawInput`, `locations`, `content`, `_meta`; заголовок — из `ToolCallStarted`, а если его нет — `toolCallId` |
| вызов `agent`, отклонённый проверкой | первый кадр несёт резерв id | `_meta.codelab.subagent.type` из аргументов вызова (`general`, если нет); id не выдумывается |
| вызов потомка | цепочка кадров | один `tool_call` с цепочкой `toolCallId` — только клиенту с согласием |

Служебные записи (сжатие, режим, план, заголовок) посреди истории не отправляются: последние значения идут хвостом в `SessionBridge.replayInto`: `plan` (без `taskChange`), `current_mode_update`, `config_option_update`, `available_commands_update`, `session_info_update`. Метаданные первого кадра и итога вызова реплей сливает в один объект (`_mergeMeta`), потому что вызов в реплее — один кадр.

## Запросы агента к клиенту

Все запросы агента к клиенту идут через `ClientRequests`. Её держат окружение и шлюз сессии, а не мост.

### Ожидание ответа клиента

`ClientRequests.request(method, params, prefix:, timeout:, cancel:)`:

1. Уже отменённый `cancel` — исключение без отправки кадра. Закрытое соединение (`PendingRequests.isClosed`) — `ClientDisconnected`.
2. Выдаёт id `<prefix>-<n>`, регистрирует ожидание, ставит кадр в `OutboundQueue`.
3. Если задан `timeout`, запускает таймер часов хоста; по истечении ожидание завершается `ClientTimedOut`.
4. Если задан `cancel`, отмена завершает ожидание `ClientCallCancelled`. Запрос клиенту не отзывается — в ACP нечем. Поздний ответ клиента попадёт в «неизвестный id» и будет проигнорирован (PERM-4: решение принимается один раз); у `terminal/create` он обрабатывается иначе ([ниже](#поздний-ответ-на-terminalcreate)).
5. Ответ с ошибкой JSON-RPC — `ClientRejected`; иначе возвращается `result` как JSON, а разбирает его вызывающий: окружение — `decodeAcpResult`, терпимо к незнакомым корневым полям, `AcpPermissionGate` — строгим `decodeResult` (незнакомое поле — отказ).

### Поздний ответ на `terminal/create`

`terminal/create` отправляет только `ClientRequests.createTerminal` — и для `exec`, и для фоновой команды. Если ожидание прекратили таймаут или отмена, клиент всё ещё может создать терминал и ответить позже. Такой запрос *брошен*: соединение помнит его id и `sessionId` (без команды, `cwd` и `env`), не больше 64 записей.

| Поздний ответ | Что делает агент | `outcome` в `acp.terminal.late_create` |
|---|---|---|
| `result` с `terminalId` | сразу шлёт `terminal/release` по тому же соединению (таймаут `terminalRelease`); `terminal/kill` не нужен: release сам завершает команду (`10-Terminal.md`) | `release` |
| ошибка JSON-RPC | только снимает учёт | `rejected` |
| `result` без `terminalId` | только снимает учёт | `malformed` |

Запись, вытесненная пределом, пишется с `outcome: evicted`, и её поздний ответ становится «неизвестным id». Разрыв соединения очищает учёт без кадров. Сбой позднего release — `acp.terminal.release_failed`; отказ клиента пишется только кодом, без его текста: в нём может быть команда. Модель о позднем терминале не узнаёт: вызов уже вернул `spawnFailed` или `aborted`.

### Отказы и таймауты

`ClientCallFailure` — запечатанный класс из четырёх случаев; `toString` идёт в лог шлюза и в `FileError` для случаев, кроме отказа клиента; при `ClientRejected` модель получает `error.message` клиента (`ClientCallFailure.reason`, `_fsRequest`).

| Случай | Когда | Текст |
|---|---|---|
| `ClientRejected(error)` | клиент ответил ошибкой JSON-RPC | `ClientRejected(<код>: <сообщение>)` |
| `ClientTimedOut(method, after)` | клиент не ответил за таймаут | `client did not answer <метод> in <N> s (timed out)` |
| `ClientCallCancelled` | ход отменён | `aborted` |
| `ClientDisconnected` | соединение закрыто до ответа | `client connection lost` |

Таймауты — `AcpTimeouts` из `AcpServerConfig.timeouts`. По умолчанию: `fs` — 30 с, `terminalCreate` — 30 с, `terminalOutput` — 30 с, `terminalKill` — 10 с, `terminalRelease` — 10 с. У `session/request_permission` таймаута нет: человек думает сколько нужно, ожидание прерывает отмена. У `terminal/wait_for_exit` собственного таймаута у `ClientRequests` тоже нет: срок команды задаёт `ExecOptions.timeout` инструмента.

### `AcpPermissionGate`

Шлюз реализует `PermissionGate` ядра ([глава ядра о разрешениях](../../codelab_agent_core/doc/07-permissions.md)): политика решает, спрашивать ли человека, шлюз только доставляет вопрос. Алгоритм `request(req, cancel)`:

1. **Ждёт объявления вызова.** Через `announced(waitFor)` моста: запрос не должен опередить `tool_call`. `waitFor` — id вызова; для запроса потомка у клиента без согласия на вызовы потомков — id вызова `agent` корня, потому что цепочку такой клиент не увидит никогда. Ожидание гоняется с отменой (`raceCancel`): отменённый ход не оставляет висящий `Future`. Исход при отмене — `cancelled`, на провод ничего не уходит.
2. **Отправляет `session/request_permission`** с `prefix: 'perm'`.
3. **Ждёт ответ в цикле.** Перед каждой отправкой шлюз зовёт `waitForReconnect` моста: пока у сессии нет клиента, закончившего загрузку, вопрос ждёт. `ClientDisconnected` — не отказ: шлюз ждёт переподключения и задаёт вопрос заново (новый id, тот же `toolCallId`). Если сессию не переподключили, а ход отменён, решение `cancelled`.
4. **Разбирает ответ** (`acpSessionRequestPermission.decodeResult`). Неразбираемый ответ — отказ с записью `acp.permission.failed {reason: invalid answer: …}`.
5. **Переводит решение**: `cancelled` клиента — `PermissionDecision.cancelled`; выбор варианта — по `optionId`.

Правило безопасности: любой сбой — отказ (`rejectOnce`), а не разрешение. Так сделаны все пути ошибки: ошибка клиента, таймаут, разрыв без переподключения, неразбираемый ответ. Вариант, которого агент не предлагал (в том числе `allow_always`, если политика его не разрешила), — тоже `rejectOnce` и запись `acp.permission.unknown_option {session_id, tool_call_id, option_id}`.

Вопрос самодостаточен: в нём `toolCall` (`ToolCallUpdate` со статусом `pending`, `rawInput`, `locations`, причина первым текстовым блоком, `diff` на каждый файл) и варианты. `optionId` совпадает с видом варианта; имена — для человека. Пустой `content` не отправляется. `_meta.codelab` в вопросе один объект: `critical: true` и `label` — для критических команд и правок конфигурации агента (PERM-11), `subagent {id, type, description, depth, path, parentToolCallId}` — если спрашивает потомок. Раздельные ключи верхнего уровня затёрли бы друг друга. Кадр запроса из реального прогона (режим `standard`, вызов `exec`):

```json
{"jsonrpc":"2.0","id":"perm-1","method":"session/request_permission","params":{"sessionId":"<session-id>","toolCall":{"toolCallId":"call_1","title":"echo hi","kind":"execute","status":"pending","rawInput":{"command":"echo hi"}},"options":[{"optionId":"allow_once","name":"Allow once","kind":"allow_once"},{"optionId":"allow_always","name":"Always allow echo hi","kind":"allow_always"},{"optionId":"reject_once","name":"Reject","kind":"reject_once"},{"optionId":"reject_always","name":"Always reject echo hi","kind":"reject_always"}]}}
```

Ответ клиента `{"outcome":{"outcome":"selected","optionId":"allow_once"}}` шлюз переводит в `PermissionDecision.allowOnce`.

### `AcpClientExecutionEnv`

Сводная таблица «кто и где» для всех способов подключения, примеры кадров и граничные случаи — [алгоритм исполнения](../../codelab_agent_core/doc/algorithms/execution-sides.md); клиентская половина — [исполнение на клиенте](../../codelab_client_acp/doc/execution-on-client.md).

Окружение реализует `ExecutionEnv` ядра запросами к клиенту: встроенные инструменты пишутся один раз над `ExecutionEnv`, а клиент показывает пользователю правки и терминалы и держит ограничение рабочей папки (`AGENTS.md` §10). Если хост задал `AcpServerConfig.localEnv`, это окружение не создаётся: файлы и команды исполняет сам хост, а `fs/*` и `terminal/*` клиенту не уходят — если не включён `shellThroughClient` ([ниже](#команды-встроенного-агента-через-клиента); [глава ядра: встроенный режим](../../codelab_agent_core/doc/03-request-flow.md#встроенный-режим)).

#### Что получает ядро при создании сессии

Хост с `localEnv` может ограничить выбор папки через `AcpServerConfig.workspaceRoots`. Сервер [проверяет рабочую папку](01-structure.md) до вызова `_Connection._wire`. Этот метод собирает порты сессии. При загрузке из журнала дополнительно действует [допуск исходной папки](02-session-bridge.md). После загрузки только соединение-владелец может продолжать ход или менять режим. Для действий по id через `sessionActions` владеть мостом не требуется. При заданных корнях ядро проверяет исходную папку журнала перед каждым переименованием, архивированием и удалением, в том числе у открытой сессии.

| | `serve` без `--local-exec` | Хост с `localEnv` (встроенный агент или `serve --local-exec`) |
|---|---|---|
| окружение | `AcpClientBackgroundEnv`, если клиент объявил `terminal`, иначе `AcpClientExecutionEnv`; при `localListing` — `ListingOverlayEnv` поверх него | `localEnv(cwd)`; при `shellThroughClient` может быть составным ([ниже](#команды-встроенного-агента-через-клиента)) |
| шлюз | `AcpPermissionGate` | `AcpPermissionGate` |
| хук `extraBeforeToolCall` | `bridge.markInProgress` | `bridge.markInProgress` |
| `execOnHost` | `false`: команды исполняет клиент, каталог навыка агента ему не виден | `true`; при `shellThroughClient` и правиле «через клиента» — `false` ([ниже](#команды-встроенного-агента-через-клиента)) |
| фоновые команды | есть при `terminal: true` у клиента ([ниже](#фоновые-команды-в-терминале-клиента)) | зависят от поддержки `BackgroundShell` выбранным окружением |

#### Команды встроенного агента через клиента

Встроенный агент (`localEnv`) по умолчанию исполняет всё сам, и клиент не видит терминала команды. `AcpServerConfig.shellThroughClient: true` меняет это: файлы и листинг остаются у хоста, а `exec` и фоновые команды идут клиенту по `terminal/*`. Тогда клиент встраивает терминал в вызов и показывает вывод ([ниже](#терминал)). Флаг по умолчанию `false`; без `localEnv` он даёт `HostWiringException` при создании сервера.

Сервер выбирает исполнение при `session/new` и `session/load` сессии, которая в нём ещё не открыта. Правила проверяются по порядку, первое сработавшее решает:

| № | Условие | Исполнение | `reason` в логе |
|---|---|---|---|
| 1 | `AcpServerConfig.requireLocalShell(cwd)` вернула `true` | локально | `sandbox_required` |
| 2 | `hostPaths.isWindows` | локально | `host_shell_unsupported` |
| 3 | клиент не объявил `terminal` | локально | `client_no_terminal` |
| 4 | иначе | через клиента | — |

- `requireLocalShell` — необязательная функция хоста: она получает путь ядра папки сессии и отвечает, нужна ли для неё обязательная песочница записи (команды через `terminal/create` песочницу не получают). Сервер вызывает её один раз при открытии сессии; открытую сессию перезагрузка конфигурации не переключает. `null` — правило 1 не действует. Сейчас `codelab_embedded` функцию не задаёт.
- Правило 2: `terminal/create` несёт `/bin/sh -c`, а оболочки по стилю хоста у окружения клиента нет, поэтому на хосте Windows команды остаются локальными (`cmd /d /s /c`), как без флага. Стиль берётся из `hostPaths`, а не из `Platform`.
- При правиле 4 окружение сессии — закрытый класс `ClientShellOverlayEnv`: `exec` и фоновые команды (`BackgroundShell`) отдаёт `AcpClientBackgroundEnv`, остальное — `localEnv(cwd)`. `ExecSandboxShell` оно не переносит: у команд через клиента песочницы нет. Фоновые задачи получают `kind: terminal`, итоговый кадр и зеркало вывода — как в [разделе выше](#фоновые-команды-в-терминале-клиента).
- `execOnHost` при правиле 4 равен `false`: клиент ограничивает `cwd` `terminal/create` рабочей папкой, поэтому `exec` с `cwd` в каталоге навыка вне неё отклоняет инструмент `exec`, не доходя до клиента. При правилах 1–3 `execOnHost` равен `true`, как раньше.
- Решение принимается при открытии сессии. `reattach` другим соединением его не пересматривает: если у нового соединения нет `terminal`, `spawn` отвечает `shellUnavailable`.

Результат выбора сервер пишет один раз на открытие сессии (не при `reattach`) событием `acp.session.execution` (`info`) с полями `session_id`, `exec` (`local` или `client`) и `listing` (`local` при `localEnv` или `localListing`, иначе `none`). Поле `reason` есть только при возврате к локальным командам по правилам 1–3. У `serve --local-exec` на обоих транспортах `exec` и `listing` равны `local`, причины нет. Команды, пути и аргументы в запись не попадают.

#### Файлы

| Метод `ExecutionEnv` | Запрос ACP | Особенности |
|---|---|---|
| `readText(path, line:, limit:)` | `fs/read_text_file` | путь делается абсолютным и нормализуется от `cwd` сессии, затем переводится в форму хоста ([пути для клиента](#пути-для-клиента)) |
| `writeText(path, content)` | `fs/write_text_file` | таймаут не значит, что записи не было: к сообщению добавляется `; the write may have completed` |
| `stat(path)` | `fs/read_text_file` с `limit: 1` | в ACP нет `stat`; успешное чтение — файл без размера, каталоги через клиента не видны |
| `listDir`, `readBytes`, `realpath` | — | не реализованы: таких методов в ACP нет |

Если клиент не объявил `fs.readTextFile` или `fs.writeTextFile`, метод отвечает `FileError(FileErrorCode.unsupported, <путь>)` без кадра. Отказ клиента — значение `FileError`, а не исключение (ENV-1): ошибка `-32002` клиента — `FileErrorCode.notFound`, любая другая (или таймаут, отмена, разрыв) — `FileErrorCode.io` с текстом сбоя. Ответ `fs/read_text_file` неверной формы — тоже `io`: `malformed fs/read_text_file response: …`. Реальная трасса: модель читает несуществующий файл, клиент отвечает `-32002`:

```text
a2c {"jsonrpc":"2.0","id":"fs-1","method":"fs/read_text_file","params":{"sessionId":"<session-id>","path":"~/projects/demo/missing.txt","line":1,"limit":2001}}
c2a {"jsonrpc":"2.0","id":"fs-1","error":{"code":-32002,"message":"Resource not found"}}
a2c {"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"<session-id>","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_1","status":"failed","content":[{"type":"content","content":{"type":"text","text":"File not found: missing.txt"}}]}}}
```

Отмена хода прекращает идущие `fs/*` через `abortPending`: у порта нет токена, поэтому окружение держит по одному `CancelTokenSource` на запрос (`_fsInFlight`), а мост зовёт `abortPending` из `cancel()`.

#### Терминал

`exec(command, options)` идёт цепочкой `terminal/create` → `terminal/wait_for_exit` → `terminal/output` → `terminal/release`; `terminal/kill` добавляется при отмене или таймауте команды.

```mermaid
sequenceDiagram
  participant tool as Инструмент exec
  participant env as AcpClientExecutionEnv
  participant br as SessionBridge
  participant cl as Клиент
  tool->>env: exec команда
  env->>cl: terminal/create
  cl-->>env: terminalId
  env->>tool: onTerminal с terminalId
  tool->>br: ToolCallProgress с терминалом
  br-->>cl: tool_call_update с терминалом
  br-->>env: terminalShown
  env->>cl: terminal/wait_for_exit
  cl-->>env: exitCode
  env->>cl: terminal/output
  cl-->>env: вывод
  env->>cl: terminal/release
  env-->>tool: ExecResult
```

Подробности из кода (`acp_client_env.dart`):

- **Команда.** Всегда `/bin/sh -c <команда>`; `env`, `cwd` и `outputByteLimit` — из `ExecOptions` (в трассе — `1048576`). `cwd` уходит клиенту в форме хоста; если он непредставим, `terminal/create` не отправляется ([пути для клиента](#пути-для-клиента)).
- **Без `terminal` у клиента.** `ExecError(shellUnavailable, message: 'the client does not support terminals')` без кадра; того же требует и `spawn` фона, если сессию подхватило соединение без `terminal`.
- **Ошибки.** Сбой `terminal/create` или ответ без `terminalId` — `ExecError(spawnFailed)`; отмена до создания — `aborted`. Терминал, созданный клиентом уже после таймаута или отмены, освобождается ([поздний ответ](#поздний-ответ-на-terminalcreate)). Сбой `terminal/wait_for_exit` (не отмена) — `ExecError(unknown, message: 'terminal/wait_for_exit failed: …', outputTail: <вывод>)`; ответ неверной формы — тот же `unknown` с текстом `malformed terminal/wait_for_exit response: …`.
- **Таймаут и отмена.** `ExecOptions.timeout` и токен отмены останавливают ожидание через общий источник `stop`. Дальше окружение шлёт `terminal/kill` (таймаут `terminalKill`), забирает `terminal/output` и возвращает `ExecError(timeout)` при таймауте команды или `aborted` при отмене; вывод — в `outputTail`.
- **Освобождение.** `terminal/release` вызывается в `finally` на любом пути (ENV-7, ACP-9). Сбой `kill`, `output`, `release` не ломает результат: пишется `acp.terminal.kill_failed`, `acp.terminal.output_failed`, `acp.terminal.release_failed` с `{session_id, terminal_id, reason}`.
- **Переподключение.** `exec` захватывает запросы соединения до `terminal/create`, и все его шаги идут по этому соединению: `terminalId` действует только на нём. После разрыва оставшиеся шаги сразу завершаются `ClientDisconnected`. Если ответа на `wait_for_exit` ещё не было, `exec` возвращает `ExecError(unknown)` с текстом `client connection lost`; уже полученный код выхода не теряется. Новый клиент запросов по чужому терминалу не получает.
- **Результат.** Код выхода — из ответа `wait_for_exit`, а если его нет — из `exitStatus` ответа `terminal/output`. Если вывод не получен, `output` — `[output unavailable]`.
- **Показ терминала.** Пока `terminalShown` моста не завершился, `wait_for_exit` не посылается; ожидание гоняется с отменой (`raceCancel`), чтобы `exec` не повис, если мост отбросил кадр.

Ответ клиента на `terminal/release` и `terminal/kill` может быть `null` или `{}`; окружение принимает оба.

#### Фоновые команды в терминале клиента

Сквозной разбор подсистемы со схемами всех потоков — [`codelab_agent_core`, глава 14](../../codelab_agent_core/doc/14-background-exec.md).

Если клиент объявил `terminal`, `_Connection._wire` при открытии сессии (`session/new` и `session/load` сессии, не открытой в сервере) создаёт `AcpClientBackgroundEnv` — наследника `AcpClientExecutionEnv`, который реализует порт ядра `BackgroundShell`. Ядро по `env is BackgroundShell` включает сессии `run_in_background` у `exec` и инструменты `job_output`, `job_kill` ([глава ядра 06](../../codelab_agent_core/doc/06-tools.md#фоновые-команды)). Чтобы клиент без `terminal` фона не получил, решение принимается здесь, по `link.capabilities.terminal`.

Устройство терминальной задачи (закрытый `_AcpTerminalProcess`):

| Действие | Запрос ACP | Особенности |
|---|---|---|
| запуск `spawn` | `terminal/create` | `/bin/sh -c <команда>`, `env`, `cwd` в форме хоста, `outputByteLimit` из опций; `terminal/wait_for_exit` не шлётся. Идентификатор терминала сразу уходит в `onTerminal`, и клиент показывает живой вывод |
| вывод и выход | `terminal/output` или поток `terminalEvents` | с согласием клиента на `terminalEvents` вывод и выход приходят уведомлениями клиента, `terminal/output` не шлётся ([расширение ниже](#расширение-terminalevents-поток-вывода-терминала-клиента)). Без него менеджер задач опрашивает терминал сам: по таймеру `jobs.poll_interval` и внеочередно перед `job_output` и перед `job_kill` модели. Ответ — весь текущий вывод и `exitStatus`; приращение менеджер считает по длине и по якорю |
| остановка | с потоком: `terminal/kill` → `terminal/release`; опросом: `terminal/output` → `terminal/kill` → `terminal/output` → `terminal/release` | с потоком после ответа на `kill` менеджер ждёт `_codelab/terminal/exit` и конец вывода в пределах одного `killTimeout`, затем шлёт `release`. Опросом первый `output` — внеочередной опрос перед остановкой по `job_kill`: вышедший сам процесс получает `exited`, и `terminal/kill` не уходит. Остановка по сроку и при закрытии сессии идёт с `kill`. Сбой `kill` пишется как `job.kill_failed`, дальше идут финальный опрос (только опросом) и `release` |
| освобождение | `terminal/release` | ровно один раз на любом исходе (ENV-7); сбой — `acp.terminal.release_failed` |

Таймауты запросов — `AcpTimeouts` (`terminalCreate`, `terminalOutput`, `terminalKill`, `terminalRelease`). Сбой опроса (при пути опросом) состояние задачи не меняет, следующий опрос повторит. Если клиент мог отбросить начало вывода между опросами (`truncated`), менеджер добавляет в вывод заметку и пишет `job.output_gap` с полем `cause`. `anchor_missing` — якоря в окне нет, потеря установлена, заметка `[Note: some output was dropped by the client terminal before this point.]`. `anchor_ambiguous` — якорь встречается несколько раз, вывод взят после последнего вхождения, потеря возможна, заметка `[Note: some output may have been dropped by the client terminal before this point.]`. Запись пишется раз на задачу для каждой причины ([ядро, глава 10](../../codelab_agent_core/doc/10-observability-and-errors.md#что-пишет-ядро)).

**Клиент без `terminal` при отсутствии `localEnv`.** Сессия получает обычный `AcpClientExecutionEnv`: у модели нет `run_in_background`, `job_output`, `job_kill`. При открытии сессии (один раз, не при `reattach`) сервер пишет `acp.session.background_off` (`info`) с полями `session_id` и `reason: client_terminal_not_declared`. Ядро при этом пишет `job.session_off` с `reason: env_unsupported`. При `localEnv` без `shellThroughClient` (встроенный агент) этот выбор не делается и лога нет; выбор исполнения команд при `shellThroughClient` описан [ниже](#команды-встроенного-агента-через-клиента).

**Разрыв соединения.** Терминал принадлежит соединению, создавшему его. `ClientRequests.disconnected` (и `isDisconnected`) завершается при закрытии соединения (`PendingRequests.failAll`); процесс задачи захватывает запросы своего соединения при запуске, поэтому `reattach` подменой `ClientLink.requests` его не касается. По сигналу задача сразу получает `ExecExit.lost()` и состояние `lost`; запросов `terminal/*` после разрыва нет, а освобождение терминалов клиент делает сам при отключении ([главу 2](02-session-bridge.md#фоновые-задачи-и-отсоединение)).

**Финальное обновление вызова.** Фоновый `exec` завершается `tool_call_update` с блоками `terminal` первыми, затем с текстом результата запуска: иначе `content` заменит коллекцию, и клиент потеряет живой вывод. Терминал, созданный прежним соединением, не повторяется. Мост запоминает терминалы вызовов верхнего уровня и передаёт их проекции (`embeddedTerminals`) только для вызова, запустившего задачу: фоновым вызов считается по событию `JobStarted`, а не по `rawInput`. `exec` с `run_in_background` в сессии без фона и отклонённые запуски получают обычный финальный кадр.

## Расширение background: вывод и остановка фоновых задач

Расширение CodeLab `background` (change `stream-background-job-output`, D13, D14; код — [`background_extension.dart`](../lib/src/background_extension.dart)) решает две задачи: клиент видит вывод фоновой задачи, которую запустил сам агент (`kind: local`, встроенный агент или `codelab-agent` с локальным исполнением), и пользователь может её остановить. Задачи в терминале клиента (`kind: terminal`) в этой части не участвуют: их вывод клиент берёт из собственного терминала, поток `_codelab/background/output` для них не идёт. Как агент получает вывод такой задачи от клиента — в [расширении `terminalEvents`](#расширение-terminalevents-поток-вывода-терминала-клиента).

**Согласование.** Клиент объявляет `clientCapabilities._meta.codelab.background` с целым `version: 1`; агент отвечает тем же ключом в `agentCapabilities._meta.codelab`. Ответ не зависит от режима фона сессии. Согласие читается в момент каждого события (`SessionBridge._backgroundAgreed`). Без согласия ни меток, ни потока нет, а `_codelab/background/kill` отвечает `-32601`.

| Кадр | Направление | Когда и что несёт |
|---|---|---|
| `_meta.codelab.background` в `tool_call_update` | агент → клиент | Финальный кадр вызова `exec`, запустившего задачу: `{jobId, kind}`. В реплее `session/load` метка идёт со статусом последней записи `job` журнала: `{jobId, kind, state}`. Метку получает только вызов верхнего уровня |
| `_codelab/background/output` | агент → клиент (уведомление) | `{sessionId, toolCallId, jobId, offset, text}`: кусок вывода. `offset` — позиция первого байта куска в потоке задачи (байты UTF-8); если начало вывода вытеснено из кольца `jobs.buffer_bytes`, `offset` больше ожидаемого, и клиент видит пропуск. Не чаще одного кадра на задачу за 50 мс, не больше 64 КиБ текста в кадре |
| `_codelab/background/exit` | агент → клиент (уведомление) | `{sessionId, toolCallId, jobId, state, killedBy?, exitCode, signal, outputBytes}`: итог задачи. `killedBy` есть только у `state: killed`. Уходит один раз, после последнего `output` и после итога `JobSettled`; не отбрасывается |
| `_codelab/background/kill` | клиент → агент (запрос) | `{sessionId, jobId}`; ответ `{state}` приходит после остановки, не дольше `killTimeout` ядра. Уже завершённая задача даёт своё состояние, повтор безопасен |

Порядок. Поток для задачи начинается только после того, как кадр с меткой вызова поставлен в очередь соединения (`BackgroundOutputSender.arm`); одна очередь исходящих кадров гарантирует «метка, затем `output`». Кадры потока на время реплея придерживаются так же, как `session/update`. `exit` остановленной задачи уходит после ответа на `_codelab/background/kill` (`holdExit` / `releaseExit`).

Объём памяти. Отправитель не копит данные: он хранит позицию на задачу и по сигналу ядра `SessionBackgroundJobs.outputChanged` читает срез из кольца задачи. Менеджер ядра хранит до 32 завершённых задач. Перед чтением среза и при очистке потоков отправитель проверяет через `SessionBackgroundJobs.contains(id)`, хранит ли менеджер задачу. Проверка не создаёт снимок задачи.

Отправитель проверяет потоки при `started`, `settled`, `catchUp` и при срабатывании таймера окна. Между проверкой и чтением нет асинхронной паузы. Если `contains(id)` вернул `false`, отправитель пропускает вызов `slice`, который для неизвестного идентификатора выбрасывает `StateError`. Неотправленный остаток вывода теряется.

Если итог забытой задачи уже известен, а `exit` ещё не ушёл, отправитель учитывает состояние потока.

- Если отправка разрешена (`arm`), но `exit` удержан до ответа на `_codelab/background/kill`, поток сохраняется. Последний `releaseExit` запускает повторную проверку. Обрыв соединения и закрытие сессии сбрасывают удержания.
- При разрешённой отправке и активном соединении без удержания отправитель удаляет поток и один раз передаёт `exit` по сохранённому снимку `JobSettled`.
- Если передать `exit` невозможно, отправитель удаляет поток. Клиент может получить итог при `session/load` по метке последней записи `job`.

В последнем случае отправитель пишет `acp.background.exit_dropped` с полями `session_id`, `job_id` и `reason` без команды и вывода. Причина `reset` означает, что соединение сбросили и поток ещё не получил новое разрешение, `not_armed` — что соединение активно, но `arm` ещё не вызван, `inactive` — что после `arm` соединение стало неактивным. Для неактивного потока без `arm` и без сброса записи нет. Так бывает, когда клиент не согласовал расширение `background`.

Вывод не маскируется: клиент получает текст так, как его напечатал процесс.

Переподключение. При `detach` и `reattach` позиции потока сбрасываются (`BackgroundOutputSender.reset`), задачи при этом не затрагиваются. После ответа на `session/load` мост запускает догон (`startBackgroundCatchUp`): весь вывод задач `local`, которые ещё держит менеджер, уходит заново с начала кольца, затем `exit` завершённых. У завершённой задачи со сжатым кольцом (хвост до 16 КиБ) догон начинается с начала хвоста: `offset` первого кадра больше 0, клиент показывает пропуск. Забытые менеджером задачи в догон не попадают. Клиент сливает догон с уже принятым по `offset`. Сбой догона пишется `acp.background.catch_up_failed` (`warning`) и сессию не отнимает.

Остановка пользователем. `_backgroundKill` не вызывает шлюз разрешений: действие пользователя сужает работу агента, а не расширяет. Запрос работает для задач обеих моделей и идёт одним путём — `SessionBackgroundJobs.stopByUser` (`JobKillReason.user`): у `kind: local` ядро останавливает дерево процессов, у `kind: terminal` выполняются `terminal/kill` и один `terminal/release` ([выше](#фоновые-команды-в-терминале-клиента)). Модель узнаёт об остановке уведомлением `The background command was stopped by the user.`, в журнал уходит запись с `killedBy: "user"`. Остановка терминальной задачи: терминал клиента завершает процесс команды вместе с потомками (`SIGTERM`, общий срок 2 с, `SIGKILL` выжившим). Потомки остаются, только если клиент не смог прочитать таблицу процессов: на NixOS и Guix `ps` лежит вне `/bin` и `/usr/bin`, и клиент пишет `terminal_process_tree_terminated` со `snapshot: failed`. Дерево завершает клиент, а не агент.

| Код | Причина |
|---|---|
| `-32601` | клиент не согласовал `background` |
| `-32602` | `sessionId` или `jobId` не строка; `jobId` не из задач сессии в памяти менеджера (в том числе известный только по журналу) — с `data.codelab.reason: "unknownJob"` |
| `-32002` | сессия неизвестна или привязана к другому соединению |

Лог остановки — `acp.background.kill` (`session_id`, `job_id`, `state`); текст вывода, команда и `cwd` в него не попадают. Тесты: `test/background_extension_test.dart` и соседние `test/background_*`.

## Расширение terminalEvents: поток вывода терминала клиента

Расширение CodeLab `terminalEvents` (change `stream-background-job-output`, D4; код — [`terminal_events.dart`](../lib/src/terminal_events.dart)) отвечает на вопрос «как агент узнаёт вывод и выход фоновой команды, которая идёт в терминале клиента, не опрашивая его». Клиент сам шлёт приращения вывода уведомлениями; агент складывает их в вывод задачи так же, как вывод локального процесса. Типизированных моделей расширение не вводит: `params` разбираются как сырой `Map`.

**Согласование.** Клиент объявляет `clientCapabilities.terminal: true` и `_meta.codelab.terminalEvents` с целым `version: 1`; агент отвечает тем же ключом в `agentCapabilities._meta.codelab` (`terminalEventsConsent`). Согласие читается из `ClientLink.capabilities` в момент `terminal/create`. Без согласия ключа в ответе нет, поток не просится, а фоновая команда идёт опросом `terminal/output`.

| Кадр | Направление | Что несёт |
|---|---|---|
| `_meta.codelab.terminalEvents` в `terminal/create` | агент → клиент | `{stream}`: имя потока (`ts-<номер>`, счётчик соединения). Агент просит поток только при согласии |
| `_codelab/terminal/output` | клиент → агент (уведомление) | `{sessionId, terminalId, stream, offset, text}`: приращение вывода. `offset` — позиция первого байта `text` в выводе терминала (байты UTF-8), `text` — не больше 64 КиБ |
| `_codelab/terminal/exit` | клиент → агент (уведомление) | `{sessionId, terminalId, stream, outputBytes, exitStatus: {exitCode?, signal?}}`: выход процесса; `outputBytes` — полный объём вывода |

Порядок на стороне клиента: ответ на `terminal/create`, затем `output`, затем `exit`. На стороне агента поток регистрируется в `TerminalStreams` до отправки `terminal/create` (иначе уведомление, обработанное раньше продолжения `await`, потерялось бы), привязывается к `terminalId` после ответа, а уведомления, пришедшие раньше ответа, ждут привязки (не больше 256 штук).

**Приём (`TerminalOutputStream`).** Клиент шлёт недоверенные данные, поэтому каждое уведомление проверяется и отбрасывается без ошибки, если не подходит:

| Случай | Действие |
|---|---|
| `offset + длина` не больше уже принятого | дубль, отбрасывается |
| `offset` меньше принятого, но кусок выходит дальше | принимается только хвост, начиная с принятой позиции |
| `offset` больше принятого | в вывод задачи вставляется заметка `[Note: some output was dropped by the client terminal before this point.]` (константа ядра `terminalGapNote`), кусок принимается, лог `acp.terminal.stream_gap` (`warning`; `session_id`, `stream`, `expected`, `got`, без текста) |
| `exit` с `outputBytes` больше принятого | перед выходом идёт та же заметка о потере |
| неизвестный `stream`, чужая `sessionId`, чужой `terminalId`, неверная форма, `text` больше 64 КиБ, переполнение очереди до привязки | отбрасывается, лог `acp.terminal.event_dropped` (`debug`; `reason`: `unknown_stream`, `foreign_session`, `terminal_mismatch`, `malformed`, `backlog_full`; без текста) |

Поток кончается по `exit` (после него вывод закрывается, затем завершается выход процесса), по разрыву соединения (`ExecExit.lost()`, реестр очищается вместе с соединением) и по `terminal/release`. Ответ на `terminal/kill` поток не закрывает: хвост вывода и `exit` приходят после него. Если `release` ушёл раньше `exit`, выход процесса завершается без кода и сигнала. Новое соединение потоки прежнего не наследует.

**Остановка с потоком.** `JobManager` для задачи с потоком не заводит ни зеркала вывода, ни таймера опроса. По `job_kill`, сроку или закрытию сессии он шлёт `terminal/kill`, ждёт `exit` и конец вывода в пределах одного `killTimeout`, затем один `terminal/release`; итог в журнал и модели идёт после ожидания, с кодом или сигналом из `exit`. Не уложился в срок — лог `job.kill_timeout`, `release` уходит без ожидания. Если `terminal/kill` завершился ошибкой (`job.kill_failed`), ожидания нет. Дерево процессов команды завершает клиент: `terminal/kill` и `terminal/release` останавливают процесс вместе с потомками (общий срок 2 с).

Лог `acp.terminal.*` текст вывода не содержит (`AGENTS.md` §16). Тесты: `test/terminal_events_test.dart`.

## Нормы и спецификации

| Что | Где |
|---|---|
| проекция событий, статусы, реплей | [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md): «session/prompt, проекция и итог хода», «session/load и реплей» |
| запросы агента к клиенту | там же: «Запросы агента к клиенту» |
| окружение и контейнмент путей | [`agent-execution-env`](../../../../openspec/specs/agent-execution-env/spec.md) |
| разрешения | [`agent-permissions`](../../../../openspec/specs/agent-permissions/spec.md), [`docs/architecture/permissions.md`](../../../../docs/architecture/permissions.md) |
| субагенты | [`agent-subagents`](../../../../openspec/specs/agent-subagents/spec.md) |
| исключение ACP `fs/*` и `terminal/*` из клиентского approval | корневой [`AGENTS.md`](../../../../AGENTS.md), раздел 10 |
| расширение `background`: вывод и остановка фоновых задач | [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md) (после архивации change `stream-background-job-output`), [раздел выше](#расширение-background-вывод-и-остановка-фоновых-задач) |
| расширение `terminalEvents`: поток вывода терминала клиента | [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md) (после архивации change `stream-background-job-output`), [раздел выше](#расширение-terminalevents-поток-вывода-терминала-клиента) |
| уведомление `_codelab/session/usage` и запрос журнала | [алгоритм учёта usage](../../codelab_agent_core/doc/algorithms/usage.md), [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md) |

Дальше: [тестирование](04-testing.md).
