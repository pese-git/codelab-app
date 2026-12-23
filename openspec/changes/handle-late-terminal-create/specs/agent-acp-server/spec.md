## ADDED Requirements

### Requirement: Поздний ответ на terminal/create
Агент может перестать ждать ответа на свой запрос `terminal/create` раньше, чем ответил клиент: истёк таймаут `AcpTimeouts.terminalCreate` или отменён ход. Такой запрос далее называется брошенным. Правило касается любого `terminal/create` агента: `exec` через `AcpClientExecutionEnv` и запуск фоновой задачи в терминале клиента (design.md change `handle-late-terminal-create`, D1, D8). Для брошенного запроса соединение SHALL помнить его id и `sessionId` из параметров. Команду, аргументы, `cwd` и `env` запроса соединение НЕ SHALL хранить.

Когда на брошенный запрос приходит ответ:
- успешный ответ с `terminalId` SHALL сразу давать по тому же соединению запрос `terminal/release` с тем же `sessionId` и пришедшим `terminalId`, с таймаутом `AcpTimeouts.terminalRelease`. `terminal/kill` перед ним НЕ SHALL отправляться: по `10-Terminal.md` `terminal/release` сам завершает ещё работающую команду (D3). Сбой этого `terminal/release` (ошибка клиента, таймаут, разрыв) SHALL записываться `acp.terminal.release_failed` с `session_id` и `terminal_id` и НЕ SHALL влиять на ходы и соединение;
- ответ ошибкой JSON-RPC SHALL только снимать учёт id, без кадров;
- `result` без декодируемого `terminalId` SHALL только снимать учёт id, без кадров и без исключения в цикле чтения;
- каждый такой ответ SHALL записываться событием `acp.terminal.late_create` с полями `session_id`, `request_id`, `terminal_id` (если декодирован) и `outcome`: `release`, `rejected` или `malformed`. Событие `acp.frame.bad` для него НЕ SHALL писаться. Повторный ответ с тем же id SHALL обрабатываться как ответ на неизвестный id (`acp.frame.bad`), и второго `terminal/release` НЕ SHALL быть.

Учёт брошенных запросов SHALL быть ограничен 64 записями на соединение. При переполнении вытесняется самая старая запись с событием `acp.terminal.late_create` и `outcome: evicted`, а поздний ответ на вытесненный id обрабатывается как ответ на неизвестный id (D4). Разрыв соединения SHALL очищать учёт без отправки кадров (D7). Ответ, пришедший до таймаута и до отмены, SHALL обрабатываться как раньше, без дополнительного `terminal/release` сверх шагов `exec` (D2). Ни команда, ни `args`, ни `cwd`, ни `env` брошенного запроса НЕ SHALL попадать в лог.

Результат вызова для модели НЕ SHALL меняться: таймаут `terminal/create` даёт `ExecError(spawnFailed)`, отмена — `ExecError(aborted)`.

#### Scenario: Поздний terminalId после таймаута
- **WHEN** модель зовёт `exec`, клиент не отвечает на `terminal/create` 30 с, а затем отвечает `{"terminalId": "term_late"}`
- **THEN** `exec` уже вернул `ExecError(spawnFailed)` с текстом `timed out`; после позднего ответа агент отправляет ровно один `terminal/release` с `sessionId` исходного запроса и `terminalId: "term_late"`, не отправляет `terminal/kill`; в логе `acp.terminal.late_create` с `outcome: release`, `request_id` брошенного запроса и `terminal_id: "term_late"`, без `acp.frame.bad` (`codelab_agent_acp/test/late_terminal_create_test.dart`)

#### Scenario: Поздний terminalId после отмены хода
- **WHEN** ход отменён, пока `terminal/create` ждёт ответа, а клиент затем отвечает `terminalId`
- **THEN** `exec` вернул `ExecError(aborted)`, и после позднего ответа агент отправляет `terminal/release` по этому `terminalId`

#### Scenario: Поздняя ошибка на terminal/create
- **WHEN** клиент отвечает ошибкой JSON-RPC на брошенный `terminal/create`
- **THEN** агент не отправляет ни одного кадра `terminal/*`; в логе `acp.terminal.late_create` с `outcome: rejected`, без `acp.frame.bad`

#### Scenario: Поздний ответ без terminalId
- **WHEN** клиент отвечает на брошенный `terminal/create` результатом без поля `terminalId`
- **THEN** кадров `terminal/*` нет, соединение и ходы продолжают работу; в логе `acp.terminal.late_create` с `outcome: malformed`

#### Scenario: Повторный поздний ответ
- **WHEN** клиент дважды отвечает с одним id брошенного `terminal/create`
- **THEN** `terminal/release` уходит один раз, второй ответ пишет `acp.frame.bad` с `reason: unknown response id`

#### Scenario: Гонка ответа и таймаута
- **WHEN** ответ на `terminal/create` пришёл раньше таймаута, а таймер затем срабатывает
- **THEN** `exec` идёт обычным путём `wait_for_exit` → `output` → `release`, запрос не считается брошенным, а `terminal/release` по этому терминалу уходит один раз

#### Scenario: Поздний release без ответа
- **WHEN** агент отправил `terminal/release` по позднему `terminalId`, а клиент на него не отвечает
- **THEN** через `AcpTimeouts.terminalRelease` в логе `acp.terminal.release_failed` с `session_id` и `terminal_id`, соединение и идущие ходы продолжают работу

#### Scenario: Разрыв соединения очищает учёт
- **WHEN** `terminal/create` брошен по таймауту, а соединение закрывается до ответа клиента
- **THEN** агент не отправляет `terminal/release` и не пишет `acp.terminal.late_create`; учёт брошенных запросов соединения пуст

#### Scenario: Предел брошенных запросов
- **WHEN** на соединении брошено 65 запросов `terminal/create` без ответа
- **THEN** самая старая запись вытеснена с `acp.terminal.late_create` и `outcome: evicted`; поздний ответ на её id пишет `acp.frame.bad` без `terminal/release`, а поздний ответ на любой из 64 оставшихся даёт `terminal/release`

#### Scenario: Сессия агента закрыта до позднего ответа
- **WHEN** сессия агента закрыта или отсоединилась, а соединение, отправившее брошенный `terminal/create`, живо и получает поздний `terminalId`
- **THEN** `terminal/release` уходит по этому соединению с `sessionId` исходного запроса; ошибка клиента на него пишется `acp.terminal.release_failed`

#### Scenario: Секреты брошенного запроса не попадают в лог
- **WHEN** `exec` с секретом в `env` бросает `terminal/create` по таймауту, а клиент затем отвечает `terminalId`
- **THEN** ни одно событие лога (`acp.terminal.late_create`, `acp.terminal.release_failed`) не содержит значения секрета, команды или `cwd`

#### Scenario: Поздний ответ на terminal/create фоновой задачи
- **WHEN** запуск фоновой задачи в терминале клиента (`AcpClientBackgroundEnv.spawn`, change `add-background-jobs`, итерация 3) бросает `terminal/create` по таймауту, а клиент затем отвечает `terminalId`
- **THEN** `spawn` уже вернул `ExecError(spawnFailed)`, задача не зарегистрирована, а агент отправляет `terminal/release` по позднему `terminalId` через соединение, отправившее `terminal/create` (`codelab_agent_acp/test/acp_client_env_background_test.dart`; design.md, D8)

### Requirement: Соединение терминала exec
Запросы `terminal/wait_for_exit`, `terminal/kill`, `terminal/output` и `terminal/release` обычного `exec` SHALL отправляться только по соединению, создавшему терминал, даже если сессию уже загрузило другое соединение (design.md change `handle-late-terminal-create`, D10). Новому соединению запросы по этому `terminalId` НЕ SHALL отправляться. Если создавшее соединение закрыто, оставшиеся запросы, включая `terminal/release`, SHALL завершаться сразу, без кадров и без ожидания их таймаутов: терминалы закрытого соединения освобождает его клиент. Если ответа на `terminal/wait_for_exit` ещё не было, а ход не отменён и срок команды не истёк, `exec` SHALL возвращать ошибку с текстом `client connection lost`. Если код выхода уже получен, `exec` SHALL возвращать результат, а недоступный вывод помечать `[output unavailable]`.

#### Scenario: Сессию загрузили сразу после разрыва
- **WHEN** `exec` ждёт `terminal/wait_for_exit`, соединение закрывается, и новое соединение сразу загружает сессию
- **THEN** новое соединение не получает ни одного запроса `terminal/*` по терминалу прежнего, `exec` завершается ошибкой с текстом `client connection lost` (`codelab_agent_acp/test/exec_reconnect_test.dart`)

#### Scenario: Отмена после смены соединения сессии
- **WHEN** запросы сессии уже принадлежат новому соединению, а создавшее терминал соединение живо, и ход отменяется
- **THEN** `terminal/kill`, `terminal/output` и `terminal/release` уходят по соединению, создавшему терминал (`codelab_agent_acp/test/exec_reconnect_test.dart`)

### Requirement: Повтор вопроса при загрузке во время разрыва
Если новое соединение загружает сессию с идущим ходом одновременно с разрывом прежнего, ожидающий `session/request_permission` SHALL отправляться новому соединению после ответа на `session/load`, независимо от того, что адаптер обработал раньше: ошибку прежнего запроса или `session/load` (design.md change `handle-late-terminal-create`, D11). Отказ за пользователя из-за этого порядка НЕ SHALL приниматься. Повтор по закрытому соединению НЕ SHALL выполняться. Закрытое соединение НЕ SHALL подхватывать сессию с идущим ходом или сессию другого соединения. Если загрузка сессии с идущим ходом завершилась ошибкой после её перехода к новому соединению, сессия SHALL снова ждать переподключения `detachGrace`, а новые запросы хода НЕ SHALL уходить этому соединению. Вопрос, возникший во время загрузки, SHALL ждать ответа на `session/load`.

#### Scenario: session/load одновременно с разрывом
- **WHEN** ход ждёт `session/request_permission`, соединение закрывается, и в тот же момент новое соединение загружает сессию
- **THEN** новое соединение получает ответ на `session/load`, а после него ровно один `session/request_permission` с тем же `toolCallId`; события `acp.permission.failed` нет (`codelab_agent_acp/test/detach_test.dart`)

#### Scenario: Соединение, подхватившее сессию, тоже закрыто
- **WHEN** ошибка прежнего запроса дошла до шлюза, когда сессия уже принадлежит новому соединению, но и оно закрыто
- **THEN** вопрос по нему не повторяется (`codelab_agent_acp/test/bridge_reconnect_test.dart`)

#### Scenario: Новое соединение закрылось, не закончив загрузку
- **WHEN** второе соединение закрывается во время своего `session/load`, и сессию загружает третье
- **THEN** третье получает ответ на `session/load`, а после него один `session/request_permission`; запоздалое завершение загрузки второго соединения вопрос не отпускает (`codelab_agent_acp/test/detach_test.dart`)

#### Scenario: Загрузка завершилась ошибкой
- **WHEN** `session/load` сессии с идущим ходом завершился `-32603` во время реплея
- **THEN** повторный `session/load` получает ожидающий вопрос, а без него ход отменяется по истечении `detachGrace` (`codelab_agent_acp/test/detach_test.dart`)

#### Scenario: Вопрос возник во время загрузки
- **WHEN** ход доходит до вызова с разрешением, пока новое соединение ещё загружает сессию
- **THEN** `session/request_permission` уходит только после ответа на `session/load` (`codelab_agent_acp/test/bridge_reconnect_test.dart`)
