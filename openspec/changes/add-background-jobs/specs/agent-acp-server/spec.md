## ADDED Requirements

### Requirement: Проекция фоновых команд
ACP-сервер SHALL проецировать фоновые команды стандартными кадрами без новых методов, полей и состояний ACP (design.md change `add-background-jobs`, D11, D18; §17.9.11):
- `exec` с `run_in_background: true` — `tool_call` с `kind: "execute"` и `title: "Run in background: <command>"`; после запуска — `tool_call_update` со `status: "completed"` и текстом запуска, до выхода процесса;
- таймаут обычного `exec` — `tool_call_update` со `status: "failed"` и текстом результата; признак таймаута в `_meta` НЕ SHALL добавляться;
- `job_output` и `job_kill` — обычные вызовы с `kind` `read` и `other`; заголовок `job_output` с `id` — `Read output of <id>`, без `id` (список задач сессии) — `List background jobs`; заголовок `job_kill` — `Stop background job <id>`;
- уведомления `origin: "job_notice"` НЕ SHALL отправляться клиенту как `user_message_chunk` ни вживую, ни при реплее `session/load` (JOB-11);
- в режиме локального исполнения (`localEnv`: встроенный агент, `serve --local-exec`) запросы `terminal/*` клиенту НЕ SHALL отправляться;
- закрытие соединения, которое не закрывает сессию (отсоединение при `detachGrace` = 0 отменяет только ход), НЕ SHALL останавливать локальные фоновые задачи сессии; `session/load` этой сессии новым соединением SHALL возвращать ту же сессию с теми же задачами (design.md change `add-background-jobs`, D5, Q8). `AcpAgentServer.shutdown` SHALL останавливать их через закрытие сессий.

#### Scenario: Фоновый запуск во встроенном режиме
- **WHEN** сценарий модели в профиле `embedded-cli` с режимом `bypass` запускает `exec` с `run_in_background: true`, а процесс продолжает работать
- **THEN** клиент получает `tool_call` с `title` `Run in background: …` и `tool_call_update` со `status: "completed"` до выхода процесса, ни одного `terminal/*` (фикстура `acp/tool-exec-background-local`)

#### Scenario: Отключение WebSocket не останавливает локальные задачи
- **WHEN** сервер с `localEnv` и `detachGrace` = 0 (как `serve --ws --local-exec`), соединение A запускает фоновую задачу, процесс которой продолжает работать, и закрывается; затем соединение B выполняет `initialize`, `session/load` той же сессии и `session/prompt`, в котором модель вызывает `job_output` без `id`
- **THEN** процесс задачи после закрытия A жив, `kill()` не вызывался; ответ `job_output` в ходе B содержит строку задачи со статусом `running`; после `AcpAgentServer.shutdown` процесс не жив (`codelab_agent_acp`, тест на `server_harness`)

#### Scenario: Реплей без уведомления
- **WHEN** сессия с доставленным уведомлением задачи загружается `session/load`
- **THEN** реплей содержит `tool_call` вызова `exec` с текстом запуска и не содержит `user_message_chunk` с текстом `<job-notice`

### Requirement: Фоновые команды через терминал клиента
В итерации 3 при `clientCapabilities.terminal: true` сервер SHALL выбирать для сессии env клиента ACP, реализующий `BackgroundShell` существующими методами `terminal/*` (`docs/protocols/acp/protocol/10-Terminal.md`; design.md change `add-background-jobs`, D3, D15; JOB-8). У `serve --stdio` этот env оборачивается в `ListingOverlayEnv`, и обёртка реализует `BackgroundShell` только вместе с ним (agent-execution-env «Порт BackgroundShell»). Фоновый запуск в таком env:
- запуск — `terminal/create` с `command` оболочки, `args` `["-c", <command>]`, `cwd`, `env` и `outputByteLimit = jobs.buffer_bytes`; терминал встраивается в вызов `exec` блоком `{"type":"terminal","terminalId"}`;
- финальное `tool_call_update` вызова `exec` с ключом `content` SHALL нести блоки встроенных терминалов первыми, в порядке встраивания, а затем блоки результата запуска: по ACP `content` заменяет коллекцию (`17-Schema.md`, `ToolCallUpdate`), и без блока клиент потерял бы живой вывод задачи (design.md change `add-background-jobs`, D15.5). Реплей `session/load` блока терминала НЕ SHALL содержать;
- `terminal/wait_for_exit` для фоновой задачи НЕ SHALL вызываться;
- вывод и выход — опросом `terminal/output` раз в `jobs.poll_interval`, а также внеочередным опросом сразу перед `job_output` с `id` и перед `job_kill` (D15.3); перед остановкой по сроку жизни и закрытием сессии внеочередного опроса НЕ SHALL быть; опросы одной задачи НЕ SHALL перекрываться; приращение вычисляется по длине вывода, а при `truncated` — по якорю из последних не более 4096 переданных байт; если якорь не найден, в вывод задачи SHALL добавляться строка `[Note: some output was dropped by the client terminal before this point.]` и лог `job.output_gap`;
- выход процесса определяется по `exitStatus` в ответе `terminal/output`; если `exitStatus` пришёл во внеочередном опросе перед `job_kill`, задача SHALL перейти в `exited`, `terminal/kill` НЕ SHALL отправляться, а результат `job_kill` — `Background job <id> is not running (state: exited <N>)`;
- остановка — `terminal/kill`, затем финальный `terminal/output`, затем `terminal/release`; у `job_kill` работающей задачи этому предшествует внеочередной `terminal/output`. `terminal/kill` и финальный опрос вместе ограничены 5 с; после этого срока `terminal/release` SHALL отправляться всё равно, не дожидаясь ответа (лог `job.kill_timeout`); поздний ответ финального `terminal/output` НЕ SHALL менять вывод и снимок задачи. Если `terminal/kill` завершился ошибкой (лог `job.kill_failed`), финальный `terminal/output` SHALL отправляться в пределах того же срока; если срок истёк до ответа на `terminal/kill`, финального `terminal/output` нет. Состояние задачи SHALL оставаться `killed` или `timedOut` при любом исходе `terminal/kill` и финального опроса; `exitStatus` финального ответа SHALL дополнять код выхода или сигнал задачи (запись `job`, лог `job.end`), не меняя состояние (design.md change `add-background-jobs`, D15.3). Слот `jobs.max_running` SHALL освобождаться после `terminal/release`, в том числе при сбое `terminal/kill`: `terminal/release` сам завершает команду (`10-Terminal.md`, «Releasing Terminals»);
- `terminal/release` SHALL отправляться ровно один раз на каждый терминал задачи на любом пути, в том числе при ошибке и закрытии сессии;
- ошибка опроса, кроме разрыва соединения (таймаут ответа, ошибка JSON-RPC), НЕ SHALL менять состояние задачи;
- терминал задачи принадлежит соединению, которое его создало: разрыв этого соединения SHALL сразу, не дожидаясь следующего опроса, переводить `running`-задачу в `lost` с уведомлением `The background command was lost: the client terminal that ran it is no longer available.`; запросы `terminal/*` по этому терминалу после разрыва НЕ SHALL отправляться ни старому, ни новому соединению (клиент завершает терминалы при отключении — acp-terminal-client «Завершение активных процессов при disconnect/dispose»). Если сессия закрывается без соединения, задача тоже переходит в `lost`. Задача, которая к разрыву уже не `running` (останавливается или вышла), своё состояние сохраняет; оставшиеся запросы её остановки НЕ SHALL отправляться.

Фоновый режим через терминал клиента SHALL включаться, только если клиент соединения, открывшего сессию (`session/new` или `session/load` сессии, не открытой в сервере), объявил `clientCapabilities.terminal: true` в `initialize` (`10-Terminal.md`, «Checking Support»: при `false` или отсутствии поля агент НЕ ДОЛЖЕН вызывать методы `terminal/*`). Иначе env сессии SHALL не реализовывать `BackgroundShell`: у сессии нет параметра `run_in_background`, инструментов `job_output` и `job_kill` и секции промпта `tools/exec_background`, текст таймаута `exec` — без подсказки про фон, а сервер SHALL писать лог `acp.session.background_off` (info) с `session_id` и `reason: "client_terminal_not_declared"`. Если сессию с фоновым режимом подхватывает соединение без `terminal`, новый фоновый запуск SHALL завершаться ошибкой `shellUnavailable` без запросов `terminal/*`, как обычный `exec`. Новых методов, полей и состояний ACP это правило НЕ SHALL вводить.

#### Scenario: Внешний режим
- **WHEN** клиент объявил `terminal`, сервер работает без `--local-exec`, модель запускает фоновую задачу, затем вызывает `job_output` с её `id`, затем `job_kill`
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
