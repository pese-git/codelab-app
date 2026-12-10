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
- `terminal/wait_for_exit` для фоновой задачи НЕ SHALL вызываться;
- вывод и выход — опросом `terminal/output` раз в `jobs.poll_interval` и сразу перед `job_output` и остановкой; приращение вычисляется по длине вывода, а при `truncated` — по якорю из последних не более 4096 переданных байт; если якорь не найден, в вывод задачи SHALL добавляться строка `[Note: some output was dropped by the client terminal before this point.]` и лог `job.output_gap`;
- выход процесса определяется по `exitStatus` в ответе `terminal/output`;
- остановка — `terminal/kill`, затем финальный `terminal/output`, затем `terminal/release`;
- `terminal/release` SHALL отправляться ровно один раз на каждый терминал задачи на любом пути, в том числе при ошибке и закрытии сессии;
- ошибка опроса, кроме разрыва соединения (таймаут ответа, ошибка JSON-RPC), НЕ SHALL менять состояние задачи;
- терминал задачи принадлежит соединению, которое его создало: разрыв этого соединения SHALL переводить задачу в `lost` с уведомлением `The background command was lost: the client terminal that ran it is no longer available.`; запросы `terminal/*` по этому терминалу после разрыва НЕ SHALL отправляться ни старому, ни новому соединению (клиент завершает терминалы при отключении — acp-terminal-client «Завершение активных процессов при disconnect/dispose»). Если сессия закрывается без соединения, задача тоже переходит в `lost`.

Фоновый режим через терминал клиента SHALL включаться, только если клиент соединения, открывшего сессию (`session/new` или `session/load` сессии, не открытой в сервере), объявил `clientCapabilities.terminal: true` в `initialize` (`10-Terminal.md`, «Checking Support»: при `false` или отсутствии поля агент НЕ ДОЛЖЕН вызывать методы `terminal/*`). Иначе env сессии SHALL не реализовывать `BackgroundShell`: у сессии нет параметра `run_in_background`, инструментов `job_output` и `job_kill` и секции промпта `tools/exec_background`, текст таймаута `exec` — без подсказки про фон, а сервер SHALL писать лог `acp.session.background_off` (info) с `session_id` и `reason: "client_terminal_not_declared"`. Если сессию с фоновым режимом подхватывает соединение без `terminal`, новый фоновый запуск SHALL завершаться ошибкой `shellUnavailable` без запросов `terminal/*`, как обычный `exec`. Новых методов, полей и состояний ACP это правило НЕ SHALL вводить.

#### Scenario: Внешний режим
- **WHEN** клиент объявил `terminal`, сервер работает без `--local-exec`, модель запускает фоновую задачу, затем вызывает `job_kill`
- **THEN** клиент получает `terminal/create` с `outputByteLimit`, `tool_call_update` со `status: "completed"` и блоком терминала до выхода процесса, затем опросы `terminal/output`, ни одного `terminal/wait_for_exit`, затем `terminal/kill`, `terminal/output` и ровно один `terminal/release` (фикстура `acp/tool-exec-background-terminal`)

#### Scenario: Клиент без terminal
- **WHEN** сервер без `localEnv`, клиент выполняет `initialize` без `terminal` в `clientCapabilities` (поле отсутствует, а во втором варианте — `terminal: false`), затем `session/new` и `session/prompt`
- **THEN** схемы инструментов первого шага модели не содержат `run_in_background`, `job_output` и `job_kill`, ни один запрос `terminal/*` не отправлен, лог содержит `acp.session.background_off` с `reason: "client_terminal_not_declared"` (`codelab_agent_acp`, тест на `server_harness`)

#### Scenario: Разрыв соединения с терминальной задачей
- **WHEN** клиент объявил `terminal`, модель запустила фоновую задачу через `terminal/create`, затем соединение закрывается, а новое соединение загружает сессию `session/load` и присылает `session/prompt`
- **THEN** задача в состоянии `lost`; после закрытия первого соединения не отправлено ни одного `terminal/*` с её `terminalId`; первый шаг хода нового соединения получает уведомление `job_notice` со статусом `lost`

#### Scenario: Выход через exitStatus
- **WHEN** очередной ответ `terminal/output` содержит `exitStatus` с `exitCode: 0`
- **THEN** задача переходит в `exited` с кодом 0, `terminal/release` отправлен один раз, в очереди уведомлений — одно уведомление

#### Scenario: Потерянный вывод клиента
- **WHEN** ответ `terminal/output` приходит с `truncated: true`, и якорь в нём не найден
- **THEN** вывод задачи содержит строку `[Note: some output was dropped by the client terminal before this point.]`, лог содержит `job.output_gap`
