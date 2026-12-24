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

В событиях диагностики терминала агент SHALL использовать локальную метку `terminal_id` для связи событий одного терминала. Внешний `terminalId` и текст ошибки клиента НЕ SHALL попадать в лог. При отказе клиента сохраняется числовой код ошибки.

#### Scenario: Клиент вернул конфиденциальные данные
- **WHEN** клиент вернул маркер в идентификаторе терминала или в сообщении об ошибке kill, output либо release
- **THEN** лог не содержит маркера, а запросы ACP используют исходный идентификатор

#### Scenario: Поздний terminalId после таймаута
- **WHEN** модель зовёт `exec`, клиент не отвечает на `terminal/create` 30 с, а затем отвечает `{"terminalId": "term_late"}`
- **THEN** `exec` уже вернул `ExecError(spawnFailed)` с текстом `timed out`; после позднего ответа агент отправляет ровно один `terminal/release` с `sessionId` исходного запроса и `terminalId: "term_late"`, не отправляет `terminal/kill`; в логе `acp.terminal.late_create` с `outcome: release`, `request_id` брошенного запроса и локальной меткой `terminal_id`, без `acp.frame.bad` (`codelab_agent_acp/test/late_terminal_create_test.dart`)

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

### Requirement: Показ терминала только создавшему соединению
Блок `{"type": "terminal", "terminalId"}` в `tool_call_update` SHALL отправляться только соединению, создавшему терминал, в том числе для вызовов потомков и финального кадра вызова, запустившего фоновую задачу (design.md change `handle-late-terminal-create`, D12). Если сессию подхватило другое соединение, остальное содержимое кадра SHALL сохраняться; если другого содержимого нет, SHALL отправляться статус без `content`. Из кадров, придержанных реплеем прежнего соединения, при отправке новому SHALL убираться только блоки терминала; сами кадры НЕ SHALL теряться.

#### Scenario: Сессию загрузили сразу после создания терминала
- **WHEN** клиент ответил на `terminal/create`, соединение закрылось, и новое соединение сразу загрузило сессию
- **THEN** новое соединение не получает ни одного кадра с этим `terminalId` ни для обычной, ни для фоновой команды (`codelab_agent_acp/test/terminal_reconnect_test.dart`)

#### Scenario: Новый клиент выдал тот же terminalId
- **WHEN** фоновая команда показала терминал прежнему соединению, а новое выдало тот же `terminalId` другой команде, и первый вызов завершился
- **THEN** финальный кадр первого вызова не содержит блока терминала (`codelab_agent_acp/test/terminal_reconnect_test.dart`)

### Requirement: Изоляция привязок и экземпляров терминала
При повторной загрузке сервер SHALL сохранять порядок отложенных обновлений и выпускать их после актуального реплея независимо от старых чтений. Завершение прежней загрузки НЕ SHALL менять новую привязку даже на том же соединении. При повторе идентификатора сервер SHALL различать экземпляры терминала до обработки события.

#### Scenario: Повтор terminalId до доставки прогресса
- **WHEN** новый клиент выдаёт тот же id до обработки прогресса старого вызова
- **THEN** старый вызов получает только статус, новый получает собственный терминал

#### Scenario: Старый реплей ещё читает журнал
- **WHEN** новый клиент завершил загрузку и ответил на вопрос, пока прежнее чтение заблокировано
- **THEN** новый клиент получает turnEnded до завершения прежнего чтения

#### Scenario: Ошибка после повторной загрузки на том же соединении
- **WHEN** старый реплей завершается ошибкой во время следующего хода после повторной загрузки
- **THEN** клиент сохраняет возможность отменить новый ход

## MODIFIED Requirements

### Requirement: Фоновые команды через терминал клиента
В итерации 3 при `clientCapabilities.terminal: true` сервер SHALL выбирать для сессии env клиента ACP, реализующий `BackgroundShell` существующими методами `terminal/*` (`docs/protocols/acp/protocol/10-Terminal.md`; design.md change `add-background-jobs`, D3, D15; JOB-8). У `serve --stdio` этот env оборачивается в `ListingOverlayEnv`, и обёртка реализует `BackgroundShell` только вместе с ним (agent-execution-env «Порт BackgroundShell»). Фоновый запуск в таком env:
- запуск — `terminal/create` с `command` оболочки, `args` `["-c", <command>]`, `cwd`, `env` и `outputByteLimit = jobs.buffer_bytes`; терминал встраивается в вызов `exec` блоком `{"type":"terminal","terminalId"}`;
- финальное `tool_call_update` вызова `exec`, который запустил фоновую задачу, с ключом `content` SHALL нести блоки встроенных терминалов, созданных текущим соединением, первыми, в порядке встраивания (терминал прежнего соединения НЕ SHALL повторяться, design.md change `handle-late-terminal-create`, D12), а затем блоки результата запуска: по ACP `content` заменяет коллекцию (`17-Schema.md`, `ToolCallUpdate`), и без блока клиент потерял бы живой вывод задачи (design.md change `add-background-jobs`, D15.5). Реплей `session/load` блока терминала НЕ SHALL содержать. Вызов признаётся запустившим задачу по событию ядра `JobStarted` этого вызова, а не по `run_in_background: true` в аргументах: `exec` с этим аргументом в сессии без фонового режима (ключ схемой не объявлен и игнорируется) и запуск, не дошедший до регистрации задачи, SHALL получать финальное обновление обычного `exec` — без блоков терминала (design.md change `add-background-jobs`, D15.5);
- `terminal/wait_for_exit` для фоновой задачи НЕ SHALL вызываться;
- вывод и выход — опросом `terminal/output` раз в `jobs.poll_interval`, а также внеочередным опросом сразу перед `job_output` с `id` и перед `job_kill` (D15.3); перед остановкой по сроку жизни и закрытием сессии внеочередного опроса НЕ SHALL быть; опросы одной задачи НЕ SHALL перекрываться; приращение вычисляется по длине вывода, а при `truncated` — по якорю из последних не более 4096 переданных байт среди вхождений, которые кончаются не правее длины прошлого ответа; поиск якоря SHALL быть линейным по длине ответа. Если якорь не найден, в вывод задачи SHALL добавляться строка `[Note: some output was dropped by the client terminal before this point.]`, затем весь ответ, и лог `job.output_gap` с `cause: "anchor_missing"`; если вхождений больше одного, — строка `[Note: some output may have been dropped by the client terminal before this point.]`, затем вывод после последнего такого вхождения, и лог `job.output_gap` с `cause: "anchor_ambiguous"`. Лог `job.output_gap` SHALL писаться не больше одного раза на задачу для каждой `cause` (design.md change `add-background-jobs`, D15.3, «Якорь»);
- внеочередной опрос перед `job_output` SHALL ждаться не дольше отмены хода: по отмене чтение идёт по уже полученному выводу без ошибки; перед `job_kill` — не дольше 5 с и не дольше отмены хода, после чего задача, ещё `running`, останавливается. Брошенный опрос SHALL доезжать в фоне: его ответ применяется, если задача ещё `running`, и отбрасывается иначе (D15.3, «Ожидание внеочередного опроса»);
- выход процесса определяется по `exitStatus` в ответе `terminal/output`; если `exitStatus` пришёл во внеочередном опросе перед `job_kill`, задача SHALL перейти в `exited`, `terminal/kill` НЕ SHALL отправляться, а результат `job_kill` — `Background job <id> is not running (state: exited <N>)`;
- остановка — `terminal/kill`, затем финальный `terminal/output`, затем `terminal/release`; у `job_kill` работающей задачи этому предшествует внеочередной `terminal/output`. `terminal/kill`, финальный опрос и ожидание ответа на `terminal/release` вместе ограничены 5 с; после этого срока `terminal/release` SHALL отправляться всё равно, а ответ на него НЕ SHALL ждаться (лог `job.kill_timeout`); поздняя ошибка `terminal/release` SHALL писаться логом `job.release_failed`. После выхода процесса и после `lost` ожидание ответа на `terminal/release` тоже SHALL быть не дольше 5 с; поздний ответ финального `terminal/output` НЕ SHALL менять вывод и снимок задачи. Если `terminal/kill` завершился ошибкой (лог `job.kill_failed`), финальный `terminal/output` SHALL отправляться в пределах того же срока; если срок истёк до ответа на `terminal/kill`, финального `terminal/output` нет. Состояние задачи SHALL оставаться `killed` или `timedOut` при любом исходе `terminal/kill` и финального опроса; `exitStatus` финального ответа SHALL дополнять код выхода или сигнал задачи (запись `job`, лог `job.end`), не меняя состояние (design.md change `add-background-jobs`, D15.3). Слот `jobs.max_running` SHALL освобождаться после ответа на `terminal/release` или истечения срока его ожидания, в том числе при сбое `terminal/kill`: `terminal/release` сам завершает команду (`10-Terminal.md`, «Releasing Terminals»);
- `terminal/release` SHALL отправляться ровно один раз на каждый терминал задачи на любом пути, в том числе при ошибке и закрытии сессии;
- ошибка опроса, кроме разрыва соединения (таймаут ответа, ошибка JSON-RPC), НЕ SHALL менять состояние задачи;
- терминал задачи принадлежит соединению, которое его создало: разрыв этого соединения SHALL сразу, не дожидаясь следующего опроса, переводить `running`-задачу в `lost` с уведомлением `The background command was lost: the client terminal that ran it is no longer available.`; запросы `terminal/*` по этому терминалу после разрыва НЕ SHALL отправляться ни старому, ни новому соединению (клиент завершает терминалы при отключении — acp-terminal-client «Завершение активных процессов при disconnect/dispose»). Если сессия закрывается без соединения, задача тоже переходит в `lost`. Задача, которая к разрыву уже не `running` (останавливается или вышла), своё состояние сохраняет; оставшиеся запросы её остановки НЕ SHALL отправляться.

Фоновый режим через терминал клиента SHALL включаться, только если клиент соединения, открывшего сессию (`session/new` или `session/load` сессии, не открытой в сервере), объявил `clientCapabilities.terminal: true` в `initialize` (`10-Terminal.md`, «Checking Support»: при `false` или отсутствии поля агент НЕ ДОЛЖЕН вызывать методы `terminal/*`). Иначе env сессии SHALL не реализовывать `BackgroundShell`: у сессии нет параметра `run_in_background`, инструментов `job_output` и `job_kill` и секции промпта `tools/exec_background`, текст таймаута `exec` — без подсказки про фон, а сервер SHALL писать лог `acp.session.background_off` (info) с `session_id` и `reason: "client_terminal_not_declared"`. Если сессию с фоновым режимом подхватывает соединение без `terminal`, новый фоновый запуск SHALL завершаться ошибкой `shellUnavailable` без запросов `terminal/*`, как обычный `exec`. Новых методов, полей и состояний ACP это правило НЕ SHALL вводить.

#### Scenario: Внешний режим
- **WHEN** клиент объявил `terminal`, сервер работает без `localEnv`, модель запускает фоновую задачу, затем вызывает `job_output` с её `id`, затем `job_kill`
- **THEN** клиент получает `terminal/create` с `outputByteLimit`, `tool_call_update` со `status: "completed"` и `content` `[терминал, текст запуска]` до выхода процесса, затем `terminal/output` перед результатом `job_output`, ни одного `terminal/wait_for_exit`, затем для `job_kill` — `terminal/output`, `terminal/kill`, `terminal/output` и ровно один `terminal/release` (фикстура `acp/tool-exec-background-terminal`, `conformance:agent`)

#### Scenario: Выход до job_kill
- **WHEN** процесс терминальной задачи вышел после последнего опроса по таймеру, и модель вызывает `job_kill`
- **THEN** внеочередной `terminal/output` возвращает `exitStatus`, задача в `exited` с этим кодом, `terminal/kill` не отправлен, `terminal/release` отправлен один раз, результат `job_kill` — `Background job <id> is not running (state: exited <N>)`, в очереди одно уведомление (`codelab_agent_acp`, `acp_client_env_background_test.dart`)

#### Scenario: Сбой остановки терминала
- **WHEN** модель вызывает `job_kill` работающей терминальной задачи, а клиент отвечает ошибкой на `terminal/kill` и на финальный `terminal/output`
- **THEN** после `terminal/kill` отправлен финальный `terminal/output`, затем ровно один `terminal/release`; задача в `killed`, лог `job.kill_failed`, слот свободен после `terminal/release` (`codelab_agent_acp`, `acp_client_env_background_test.dart`; `codelab_agent_core`, `job_manager_terminal_test.dart`)

#### Scenario: Остановка дольше срока
- **WHEN** клиент не отвечает на `terminal/kill` или на финальный `terminal/output` дольше 5 с
- **THEN** через 5 с после `terminal/kill` отправлен `terminal/release`, лог `job.kill_timeout`, задача в `killed` или `timedOut`, слот свободен; ответ финального опроса, пришедший позже, не меняет вывод и код выхода задачи (`codelab_agent_core`, `job_manager_terminal_test.dart`)

#### Scenario: Выход в финальном опросе
- **WHEN** после `terminal/kill` финальный `terminal/output` возвращает `exitStatus` с `exitCode: 143`
- **THEN** задача остаётся `killed` с `killedBy: model`, её снимок и лог `job.end` несут код выхода 143, результат `job_kill` — `Stopped background job …` (`codelab_agent_core`, `job_manager_terminal_test.dart`)

#### Scenario: Неоднозначный якорь
- **WHEN** задача печатает строку `tick\n` раз в секунду, клиент держит вывод на пределе `outputByteLimit`, и два ответа `terminal/output` подряд приходят с `truncated: true` и одинаковым текстом из повторов `tick\n`
- **THEN** второй ответ не добавляет в вывод задачи повтор уже переданного текста длиннее одной строки `tick\n`, вывод содержит строку `[Note: some output may have been dropped by the client terminal before this point.]`, лог `job.output_gap` с `cause: "anchor_ambiguous"` записан один раз и на следующих таких ответах не повторяется (`codelab_agent_core`, `terminal_mirror_test.dart`, `job_manager_terminal_test.dart`)

#### Scenario: Вхождение якоря в новом выводе
- **WHEN** ответ `terminal/output` с `truncated: true` содержит якорь прошлого ответа один раз в старой части и ещё раз — целиком правее длины прошлого ответа
- **THEN** приращение — вывод после вхождения в старой части; заметки и лога `job.output_gap` нет

#### Scenario: Отмена во время внеочередного опроса
- **WHEN** клиент не отвечает на `terminal/output`, модель вызывает `job_output {"id":…}`, а затем клиент присылает `session/cancel`; отдельно — модель вызывает `job_kill`, и клиент не отвечает на внеочередной `terminal/output` 5 с
- **THEN** `job_output` возвращается сразу после отмены с уже полученным выводом, без ошибки; ответ опроса, пришедший позже, добавляет вывод задаче; `job_kill` через 5 с после вызова переводит задачу в `killed` и отправляет `terminal/kill` (`codelab_agent_core`, `job_manager_terminal_test.dart`)

#### Scenario: Клиент не отвечает на terminal/release
- **WHEN** сессия закрывается с работающей терминальной задачей, клиент отвечает на `terminal/kill` и финальный `terminal/output` сразу, а на `terminal/release` не отвечает
- **THEN** `terminal/release` отправлен ровно один раз, закрытие сессии завершается не позже 5 с после `terminal/kill`, а не через `AcpTimeouts.terminalRelease`; поздний таймаут запроса пишется `job.release_failed` (`codelab_agent_core`, `job_manager_terminal_test.dart`)

#### Scenario: run_in_background в сессии без фонового режима
- **WHEN** клиент объявил `terminal`, конфигурация задаёт `jobs.enabled: false`, и модель вызывает `exec` с `command: "echo hi"` и `run_in_background: true`
- **THEN** команда выполняется обычным `exec` через `terminal/create` и `terminal/wait_for_exit`, финальное `tool_call_update` несёт в `content` только текст результата, без блока терминала (`codelab_agent_acp`, `background_terminal_test.dart`)

#### Scenario: Клиент без terminal
- **WHEN** сервер без `localEnv`, клиент выполняет `initialize` без `terminal` в `clientCapabilities` (поле отсутствует, а во втором варианте — `terminal: false`), затем `session/new` и `session/prompt`
- **THEN** схемы инструментов первого шага модели не содержат `run_in_background`, `job_output` и `job_kill`, ни один запрос `terminal/*` не отправлен, лог содержит `acp.session.background_off` с `reason: "client_terminal_not_declared"` (`codelab_agent_acp`, тест на `server_harness`)

#### Scenario: Разрыв соединения с терминальной задачей
- **WHEN** клиент объявил `terminal`, модель запустила фоновую задачу через `terminal/create`, затем соединение закрывается, а новое соединение загружает сессию `session/load` и присылает `session/prompt`
- **THEN** задача в состоянии `lost` сразу после закрытия, до следующего опроса по таймеру; после закрытия первого соединения не отправлено ни одного `terminal/*` с её `terminalId`; первый шаг хода нового соединения получает уведомление `job_notice` со статусом `lost`

#### Scenario: Выход через exitStatus
- **WHEN** очередной ответ `terminal/output` содержит `exitStatus` с `exitCode: 0`
- **THEN** задача переходит в `exited` с кодом 0, `terminal/release` отправлен один раз, в очереди уведомлений — одно уведомление

#### Scenario: Потерянный вывод клиента
- **WHEN** ответ `terminal/output` приходит с `truncated: true`, и якорь в нём не найден
- **THEN** вывод задачи содержит строку `[Note: some output was dropped by the client terminal before this point.]`, лог содержит `job.output_gap`
