## Context

### Как сейчас (сверено с `develop`, `b54de09e`)

Путь запроса агента к клиенту — слой соединения пакета `codelab_agent_acp` (§13.1, §13.9 `agent-core/13-acp-adapter.md`):

- `ClientRequests.request(method, params, prefix:, timeout:, cancel:)` (`connection/client_requests.dart`) выдаёт id `term-<n>`, регистрирует ожидание `PendingRequests.expect(id)` и ставит кадр в `OutboundQueue`. Таймер `timeout` и `cancel.onCancel` вызывают `PendingRequests.fail(id, …)`. Это `ClientTimedOut` или `ClientCallCancelled`.
- `PendingRequests.fail` (`connection/pending_requests.dart`) удаляет id из `_waiting` и завершает ожидание ошибкой. После этого id соединению неизвестен.
- Поздний ответ: `InboundRouter._route` → `PendingRequests.complete(response)` → `false` → лог `acp.frame.bad` (`warning`, `reason: unknown response id`, `id`) и кадр отбрасывается. Ошибки протокола нет, ответа клиенту нет, соединение живёт (ACP-4, §13.10 «Ответ на неизвестный id»). Это поведение закреплено тестами: `acp_client_env_test.dart` (поздний ответ `fs/read_text_file`), `acp_permission_gate_test.dart`, `robustness/bad_frames_test.dart`.
- `AcpClientExecutionEnv.exec` (`acp_client_env.dart`) вызывает `request(acpTerminalCreate, …, timeout: _timeouts.terminalCreate, cancel: options.cancel)`. `ClientCallCancelled` → `ExecError(aborted)`, остальные `ClientCallFailure` → `ExecError(spawnFailed)`. `terminalId` нет, поэтому `finally` с `_release` не достигается: он стоит после успешного `create`.
- `AcpTimeouts.terminalCreate` по умолчанию 30 с. У `terminalRelease` — 10 с.

Итог: если `terminal/create` отменён или просрочен, а клиент всё же создал терминал, то позже приходит `{"result":{"terminalId":"…"}}`. Агент пишет `acp.frame.bad`, и терминал остаётся у клиента без владельца. Окна два:
1. Таймаут — клиент ответил позже 30 с. Клиент CodeLab отвечает сразу после запуска процесса, так что окно узкое. Для медленного или стороннего клиента оно реально.
2. Отмена — `session/cancel` пришёл, пока `terminal/create` в пути. Это окно шире: оно есть и у клиента CodeLab, достаточно отменить ход в момент запуска команды. Ревью итерации 3 назвало только таймаут, но причина та же, поэтому change закрывает оба окна.

### Итерация 3 change `add-background-jobs`

Итерация 3 ещё не влита в `develop` (ветка `feature/add-background-jobs-terminal`). Она добавляет `AcpClientBackgroundEnv.spawn`, который вызывает тот же `requests.request(acpTerminalCreate, …, timeout: _timeouts.terminalCreate)` без `cancel`. Учитываются именно захваченные при запуске запросы соединения, создавшего терминал (D15.1 того change). Кроме того, итерация 3 трогает `PendingRequests` (сигнал `closed` в `failAll`) и `ClientRequests` (`disconnected`, `isDisconnected`). Это аддитивные правки в тех же файлах, что и здесь.

### Что говорит ACP (`docs/protocols/acp/protocol/10-Terminal.md`)

- «The Agent **MUST** release the terminal using `terminal/release` when it's no longer needed».
- «The `terminal/release` kills the command if still running and releases all resources»; после release `terminalId` недействителен для остальных `terminal/*`.
- `terminal/kill` завершает команду без освобождения, после него «The Agent **MUST** still call `terminal/release`».
- Отозвать запрос `terminal/create` средствами ACP нельзя: `$/cancel_request` в `codelab_acp_protocol` нет, а `session/cancel` относится к ходу, а не к запросу агента.
- Клиент CodeLab (acp-terminal-client, «Release освобождает ресурсы») на `terminal/release` завершает процесс (SIGTERM → SIGKILL через 2 с) и освобождает `terminalId`.

## Goals / Non-Goals

**Goals:**
- Терминал, созданный клиентом в ответ на брошенный агентом `terminal/create`, освобождается `terminal/release`, как только агент узнаёт его `terminalId`.
- Одна реализация для `exec` и для фоновых задач (после итерации 3).
- Учёт брошенных запросов ограничен и не переживает соединение.
- Ни одной новой сущности ACP.

**Non-Goals:**
- Поздние ответы других запросов (`fs/*`, `session/request_permission`, шаги терминала): ресурса у клиента они не оставляют.
- Изменение результата `exec` для модели.
- Отзыв запроса у клиента до ответа: в ACP нечем.

## Decisions

### D1. Механизм — в слое соединения, а не в env

Брошенный id запоминает `PendingRequests` соединения, отправившего `terminal/create`. Освобождение по позднему ответу делает `ClientRequests` этого соединения. `ClientRequests.createTerminal` — единственный путь `terminal/create` в пакете.

Почему:
- Поздний ответ приходит в `PendingRequests` того соединения, куда ушёл запрос. Только там id ещё имеет смысл: счётчик id ведётся на соединение (§13.9).
- `terminalId` принадлежит этому соединению. После `reattach` `ClientLink.requests` указывает на новое соединение, а освобождать терминал надо через старое. Слой соединения правильно выбирает получателя по построению, ему не нужна дисциплина вызывающего (то же рассуждение, что D15.1 `add-background-jobs`).
- env к моменту позднего ответа уже вернул результат. У него нет живого кадра стека, который мог бы ждать ответ.
- Оба env (`exec` и `spawn`) получают поведение одним вызовом без копий.

Альтернатива — учёт в каждом env (поле «брошенные create» и своя подписка на поздний ответ). Отвергнута: env не видит входящих кадров, ему пришлось бы открыть `PendingRequests` наружу. Код был бы в двух местах, и после `reattach` env выбрал бы неверное соединение.

### D2. Форма API

`PendingRequests`:
- новый метод `abandon(JsonRpcId id, Object error, {required void Function(JsonRpcResponse) onLate, required void Function() onEvicted})`. Он завершает ожидание ошибкой, как `fail`, и **только если id ещё ожидается** кладёт его в ограниченный учёт брошенных (D4). Если ответ уже пришёл или ожидание уже снято другим путём (таймаут и отмена сработали оба), вызов ничего не делает. Так закрыты гонки «ответ против таймаута» и «таймаут против отмены»;
- `complete(response)` сначала ищет ожидание, затем брошенный id. Брошенный id удаляется из учёта, вызывается `onLate(response)`, результат — `true`: кадр обработан, `acp.frame.bad` не пишется. Повторный ответ с тем же id — уже неизвестный: `false` и `acp.frame.bad`, как сейчас;
- `failAll` очищает учёт брошенных без вызовов (D6).

`ClientRequests`:
- общая закрытая отправка, которой пользуются `request` и `createTerminal`. Таймер и отмена вызывают `abandon`, если передан обработчик позднего ответа, иначе `fail`, как сейчас. Публичный `request` не меняется;
- новый метод
  ```dart
  Future<acp.TerminalId> createTerminal(
    acp.CreateTerminalRequest params, {
    required Duration timeout,
    required Duration releaseTimeout,
    CancelToken? cancel,
  })
  ```
  Ошибки — те же `ClientCallFailure`, что у `request`. Ответ вовремя декодируется так же, как сейчас в `exec` (`acpTerminalCreate.decodeResult`). Обработчик позднего ответа замыкает только `params.sessionId` и id запроса. Команду, аргументы, `cwd` и `env` он не держит: там секреты, и хранить их незачем;
- конструктор получает `Logger`: событиям D7 нужен логгер, а соединение уже передаёт свой в `OutboundQueue` и `InboundRouter`.

`AcpClientExecutionEnv.exec` вызывает `createTerminal` с `timeout: _timeouts.terminalCreate`, `releaseTimeout: _timeouts.terminalRelease`, `cancel: options.cancel`. Ветки ошибок не меняются.

Альтернативы:
- общий параметр `onLateResult` у публичного `request` для любого метода. Отвергнута: единственный потребитель — `terminal/create` (§13 `AGENTS.md`, без абстракций «на вырост»), а универсальный крючок звал бы обрабатывать поздние ответы, у которых нет ресурса;
- отдельный класс «реестр терминалов соединения». Отвергнута: состояние — одна ограниченная карта, и ей естественно жить рядом с `_waiting`.

### D3. Поздний успех — только `terminal/release`, без `terminal/kill`

По `10-Terminal.md` `terminal/release` сам завершает ещё работающую команду и освобождает ресурсы. Клиент CodeLab делает так же (acp-terminal-client). Поэтому агент шлёт один запрос:
```json
{"jsonrpc":"2.0","id":"term-7","method":"terminal/release","params":{"sessionId":"<sessionId из create>","terminalId":"<из позднего ответа>"}}
```
Таймаут — `AcpTimeouts.terminalRelease` (10 с). Ответ (`null` или `{}`) никто не ждёт сверх таймаута. Сбой (ошибка клиента, таймаут, разрыв) пишется `acp.terminal.release_failed` с `{session_id, terminal_id, reason}`, как у обычного `_release`, и ход не затрагивает. Отправка идёт fire-and-forget: `unawaited` над `Future`, у которого все исключения пойманы и залогированы (§12). Иначе обработчик кадра в `InboundRouter._route` ждал бы сеть.

Альтернатива — `kill`, затем `release` (так было предложено в Q20). Отвергнута: по ACP `kill` здесь избыточен. Он удваивает число кадров и ожиданий (10 с + 10 с) и не даёт ничего, чего не даёт `release`: вывод брошенной команды агенту не нужен. Если пользователь предпочтёт `kill` как страховку от клиента, который нарушает «release kills», это открытый вопрос Q1.

### D4. Учёт ограничен числом, без срока жизни

Не больше 64 брошенных `terminal/create` на соединение (константа `PendingRequests`, в тестах её можно передать через конструктор). При переполнении вытесняется самая старая запись (порядок вставки), вызывается её `onEvicted`, и пишется лог `acp.terminal.late_create` с `outcome: evicted`. Поздний ответ на вытесненный id становится обычным «неизвестным id» (`acp.frame.bad`).

Почему без срока: поздний ответ через минуту или через час всё равно означает живой процесс у клиента. Срок жизни вернул бы утечку для самых медленных клиентов. Память не течёт и без срока: запись — id и `sessionId`, их не больше 64, и они живут не дольше соединения (D6).

Почему 64: брошенный `create` — редкость (таймаут 30 с или отмена в момент запуска). Чтобы упереться в предел, клиенту надо не ответить на 64 `terminal/create` подряд. Такой клиент неисправен, и лог `evicted` это покажет.

Альтернативы:
- без предела. Отвергнута: неотвечающий клиент и модель, которая повторяет `exec`, растили бы карту без границы;
- срок жизни (например, 10 мин). Отвергнута по причине выше.

### D5. Таймаут `terminal/create` остаётся

Альтернатива — не таймаутить `terminal/create` вовсе. Тогда ответ всегда пришёл бы к ждущему, и `exec` освободил бы терминал сам. Отвергнута:
- клиент, который не отвечает, вешает `exec` навсегда. У фоновых задач итерации 3 нет `cancel` на `spawn`, и они повисли бы без выхода;
- окно отмены (ход отменён, пока `create` в пути) остаётся и без таймаута: ожидание прекращает `CancelToken`, а ответ приходит позже;
- §13.9 намеренно даёт таймаут каждому шагу, кроме ожидания человека и `wait_for_exit`.

### D6. Увеличить таймаут — не решение

Альтернатива — поднять `terminalCreate` до 120 с или сделать его настраиваемым. Отвергнута: окно сужается, но не закрывается, а окно отмены не меняется совсем. При этом модель дольше ждёт ответа от неисправного клиента. Значение 30 с не меняется.

### D7. Разрыв, завершение и закрытая сессия

- **Разрыв соединения.** `failAll` очищает учёт брошенных без кадров: отправлять уже некуда. Клиент CodeLab при отключении сам завершает процессы сессии (acp-terminal-client, «Завершение активных процессов при disconnect/dispose»). Для стороннего клиента ACP поведение не определяет, и агент на это повлиять не может. Этот предел записан в «Risks».
- **`shutdown` сервера.** Он не ждёт поздних ответов и поздних `release`. `close()` соединения ждёт `router.drained` и `outbound.idle`. Поздний `release`, поставленный до `transport.close()`, уходит. Его ожидание завершает `failAll` разрыва (`ClientDisconnected` → `acp.terminal.release_failed`). Время завершения не растёт.
- **Сессия агента закрыта или отсоединена, соединение живо.** `release` всё равно уходит с `sessionId` из `create`. Терминал принадлежит клиентской сессии, а не `SessionBridge`, и мост для отправки не нужен: `ClientRequests` соединения доступен и без него. Если клиент уже не знает сессию или терминал, его ошибка пишется `acp.terminal.release_failed`, и других последствий нет.
- **`reattach`.** Поздний ответ на старый id может прийти только по старому соединению. Если старое соединение закрыто, работает пункт «Разрыв». Новое соединение о брошенном id не знает и знать не должно: его счётчик id свой (§13.9), а `terminalId` чужой.

### D8. Порядок влития с итерацией 3 `add-background-jobs`

Change не зависит от итерации 3 и может влиться раньше или позже неё.

- **Если этот change влит первым.** При перебазировании итерации 3 `AcpClientBackgroundEnv.spawn` вызывает `requests.createTerminal(…)` (захваченных `requests`, D15.1 того change) вместо `requests.request(acpTerminalCreate, …)`. Тест — сценарий «Поздний ответ на terminal/create фоновой задачи» из spec-дельты. Это задача 4.1 `tasks.md`. Её выполняет исполнитель итерации 3 при перебазировании. Конфликт в `pending_requests.dart` и `client_requests.dart` текстовый: сигнал `closed` итерации 3 и учёт брошенных здесь не пересекаются. В `failAll` оба действия независимы.
- **Если итерация 3 влита первой.** Задача 4.1 выполняется в этом change после перебазирования на `develop`.

В обоих случаях задача 4.1 зависит от merge итерации 3 и до него не начинается. Остальные задачи от итерации 3 не зависят. Требование в spec-дельте сформулировано для любого `terminal/create` агента, поэтому после влития обоих оно покрывает и фоновый env без правки спецификации.

После влития обоих в `add-background-jobs/design.md` риск «Поздний ответ `terminal/create`» и Q20 отмечаются закрытыми ссылкой на этот change. Это правка документа итерации 3 её исполнителем, здесь `openspec/changes/add-background-jobs/` не меняется.

### D9. Наблюдаемость

Новое событие `acp.terminal.late_create`. Поля `session_id`, `request_id` (id брошенного `terminal/create`), `terminal_id` (если декодирован) и `outcome`:

| `outcome` | Уровень | Когда |
|---|---|---|
| `release` | `warning` | поздний успешный ответ, `terminal/release` отправлен |
| `rejected` | `info` | поздний ответ ошибкой JSON-RPC (поле `code`, без `message` клиента) |
| `malformed` | `warning` | поздний `result` не декодируется в `CreateTerminalResponse`, освобождать нечего |
| `evicted` | `warning` | запись вытеснена пределом D4 |

`warning` у `release`: процесс модели проработал у пользователя без учёта, и это стоит видеть. Команда, `args`, `cwd`, `env` в событие не попадают никогда. Брошенный `terminal/create` больше не пишет `acp.frame.bad`, а остальные поздние ответы пишут его, как раньше («Нет тихих no-op», §13.10).

### Затронутые пакеты и граф

- Только `codelab_agent_acp` (сторона `agent`, слой `acp`, ADR-0002). Новых зависимостей нет. Allowlist ядра (PKG-2) и правило PKG-3 (без `dart:io`) не затронуты.
- Направление зависимостей не меняется: env → `ClientRequests` → `PendingRequests`/`OutboundQueue`.
- Новое правило сторожа в `codelab_architecture_tests/test/support/rules.dart` не нужно. Граф пакетов в `README.md` не меняется.
- `codelab_acp_protocol` не меняется: `CreateTerminalResponse`, `ReleaseTerminalRequest`, `acpTerminalRelease` уже есть.
- Фикстуры `codelab_acp_testing` не добавляются. Сценарий требует ответа клиента позже таймаута агента или после отмены. Формат фикстур не управляет часами агента, и ожидание 30 с реального времени в прогоне `conformance:agent` недопустимо. Поведение проверяют тесты пакета на `InProcessAcpLink` с `FakeClock` (`ClientChannel`, `ServerHarness`), как остальные таймауты §13.9. Существующие фикстуры (`prompt-cancel-during-terminal.json` и другие) не меняются: в них ответ на `terminal/create` приходит вовремя.

## Risks / Trade-offs

- **[Сторонний клиент и разрыв]** После разрыва агент освободить терминал не может. Если клиент не завершает процессы при отключении, команда живёт. Это предел ACP, а не этого change. Клиент CodeLab их завершает.
- **[Клиент нарушает «release kills»]** Если клиент на `terminal/release` только освобождает id и не останавливает процесс, команда живёт. → Q1: добавить `terminal/kill` перед `release` как страховку.
- **[Гонки]** Ответ против таймаута, таймаут против отмены, двойной поздний ответ: `abandon` регистрирует id только если тот ещё ожидается, а `complete` удаляет запись до вызова `onLate`. Поэтому `release` по одному `create` уходит не больше одного раза. Каждая гонка — отдельный тест (задачи 1.1, 2.1).
- **[Поздний release без ответа]** Ожидание ограничено `terminalRelease` (10 с). Ошибка не теряется (`acp.terminal.release_failed`), ход и соединение не затронуты.
- **[Пропуск для модели]** Модель получила `spawnFailed` или `aborted` и могла уже повторить `exec`. Первый процесс будет остановлен `release`, а второй работает штатно. Модель об освобождении не узнаёт: инструмент уже вернул результат. Это приемлемо.
- **[Permissions и containment]** Не затронуты. `release` не запускает ничего нового. `sessionId` и `terminalId` берутся из исходного запроса и ответа того же соединения, чужой `terminalId` невозможен по построению (D1, D7).
- **[Секреты]** Обработчик не держит `env` запроса (`exec.secrets`). В лог идут только id.
- **[Web-безопасность]** `codelab_agent_acp` не импортирует `dart:io`, и change это не меняет.
- **[Совместимость вперёд]** Ответ `terminal/create` с лишними полями декодирует существующий `CreateTerminalResponse`. Если обязательного `terminalId` нет, это `malformed` и лог, без исключения в цикле чтения.

## Migration Plan

Миграции нет: данных и настроек change не трогает. Откат — revert кода. Поведение до change — утечка терминала, и откат её возвращает.

## Open Questions

- **Q1.** Отправлять ли перед `terminal/release` ещё `terminal/kill` как страховку от клиента, который не завершает процесс по `release`? По умолчанию нет (D3): ACP требует, чтобы `release` завершал команду.
- **Q2.** Предел 64 брошенных `terminal/create` на соединение. Подходит, или нужен другой (D4)?
