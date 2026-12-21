## ADDED Requirements

### Requirement: Расширение terminalEvents на стороне агента
Сервер SHALL поддерживать расширение CodeLab `terminalEvents` по правилам `15-Extensibility.md` (имена с `_`, данные в `_meta`, поддержка объявляется в `_meta` capability-объектов; design.md change `stream-background-job-output`, D4). Новых методов и корневых полей самого ACP оно НЕ SHALL вводить. Расширение SHALL быть перечислено в §13.12 документа ядра со ссылкой на этот change (ACP-2).

**Согласование.** Ответ `initialize` SHALL содержать `agentCapabilities._meta.codelab.terminalEvents: {"version": 1}`, только если клиент объявил `clientCapabilities._meta.codelab.terminalEvents` с `version`, равным целому JSON-числу `1` (не `1.0`, не `"1"`), и `clientCapabilities.terminal: true`. Иначе ключа нет, и расширение для соединения не согласовано.

**Подписка.** Только при согласованном расширении `terminal/create` фоновой задачи SHALL нести `_meta.codelab.terminalEvents: {"stream": "<id>"}`. `stream` выдаёт реестр потоков соединения — счётчик `ts-<n>`, уникальный в пределах соединения (D4, «Кто выдаёт `stream`»), — и он SHALL быть зарегистрирован в реестре соединения до отправки запроса. При любом исходе `terminal/create`, кроме успешного ответа с `terminalId` (ошибка JSON-RPC, истечение срока, разрыв, ответ неверной формы, исключение), поток SHALL сниматься с реестра. `terminal/create` обычного `exec` поток НЕ SHALL запрашивать. `pid` из ответа `terminal/create` сервер НЕ SHALL использовать: `BackgroundProcess.pid` терминальной задачи — `null`, запись `job` — без `pid` и `procStart` (D4, решение Q4).

**Приём уведомлений** `_codelab/terminal/output` (`sessionId`, `terminalId`, `stream`, `offset`, `text`) и `_codelab/terminal/exit` (`sessionId`, `terminalId`, `stream`, `outputBytes`, `exitStatus`):
- уведомление с неизвестным для соединения `stream`, чужим `sessionId`, `terminalId`, не совпавшим с ответом `terminal/create`, или неверной формы SHALL игнорироваться с логом `acp.terminal.event_dropped` (debug, `reason`, без текста). Значение `stream` SHALL попадать в лог, только если поток найден в реестре; при неизвестном `stream` и неверной форме его в логе НЕ SHALL быть;
- форма SHALL проверяться полностью до поиска в реестре и до постановки в очередь ожидания: `params` — объект; `stream` — строка не длиннее 64 символов; `sessionId` и `terminalId` — строки не длиннее 256 символов; у `output` `offset` — целое от 0 до 2^53 − 1, `text` — строка не больше 64 КиБ в байтах UTF-8; у `exit` `outputBytes` — целое от 0 до 2^53 − 1, `exitStatus` — объект с `exitCode` (целое или `null`) и `signal` (строка не длиннее 32 символов или `null`). Неизвестные поля SHALL игнорироваться;
- уведомление, пришедшее до обработки ответа `terminal/create`, SHALL ждать привязки в очереди потока не больше 256 уведомлений и 256 КиБ суммарной цены (байты `text` плюс 512 на уведомление, у `exit` — 512); сверх предела — `event_dropped` с `reason: backlog_full`. При привязке очередь SHALL применяться в порядке прихода с той же проверкой `terminalId`, что после привязки;
- `offset` и `outputBytes` — позиции в байтах UTF-8 нормализованного вывода процесса (capability `acp-terminal-client`, «Нормализация вывода terminal-процесса в UTF-8»); конец уведомления — `offset + bytes(text)`, где `bytes` — длина `text` в UTF-8. Часть `text`, уже принятая (`offset + bytes(text) <= received`), SHALL отбрасываться; при перекрытии SHALL приниматься только хвост после `received`. При `offset > received + 2^32` уведомление SHALL отбрасываться с `reason: offset_jump`, `received` не меняется. При `received < offset <= received + 2^32` в вывод задачи SHALL добавляться строка `[Note: some output was dropped by the client terminal before this point.]`, после чего приём продолжается;
- журнал пропусков на поток: первый пропуск (по `offset` или по `outputBytes` в `exit`) SHALL давать `acp.terminal.stream_gap` (warning: `session_id`, `stream`, `expected`, `got`, без текста); следующие SHALL только считаться; при закрытии потока (`exit`, `terminal/release`, разрыв), если пропусков было больше одного, SHALL писаться одна запись `acp.terminal.stream_gaps` (warning: `session_id`, `stream`, `gaps`, `dropped_bytes`). Строка о потере в выводе задачи SHALL добавляться на каждый пропуск;
- `exit` SHALL применяться один раз. Если `outputBytes > received`, перед выходом SHALL добавляться та же строка о потере. `output` после `exit` SHALL отбрасываться;
- разрыв соединения SHALL очищать реестр потоков соединения; задачи с потоком переходят в `lost`, как задачи с опросом. Новое соединение потоки НЕ SHALL наследовать.

**Источник вывода.** Процесс терминальной задачи с согласованным расширением SHALL иметь `outputSource: stream`: вывод — `chunks`, выход — `exited`, таймера опроса и внеочередного `terminal/output` нет. `snapshot()` такого процесса, если его вызвали, SHALL отправлять `terminal/output`, как у процесса без потока, и НЕ SHALL возвращать ошибку из-за потока (D6). Без согласования — `outputSource: poll` и требование «Фоновые команды через терминал клиента» без изменений (D5, D6).

**Остановка с потоком** (`job_kill`, `_codelab/background/kill`, срок `maxDuration`, закрытие сессии; D6, «Ответ `terminal/kill` — не выход»):
- порядок — `terminal/kill`, ожидание `_codelab/terminal/exit` этого потока, затем ровно один `terminal/release`; финального `terminal/output` нет;
- ответ на `terminal/kill` НЕ SHALL считаться выходом процесса и НЕ SHALL закрывать поток: `_codelab/terminal/output`, пришедшие после ответа на `terminal/kill` и до `exit`, SHALL приниматься в вывод задачи по правилам `offset`, а `exitCode` и `signal` из `exit` SHALL попадать в итог задачи (запись `job`, `job.end`) при неизменных `state: killed` (или `timed_out`) и `killedBy`;
- `terminal/kill`, ожидание `exit` и ожидание ответа `terminal/release` SHALL укладываться в один срок `killTimeout` (5 с по умолчанию) по `Clock` агента, как остановка терминальной задачи с опросом (D15.3 change `add-background-jobs`);
- если `exit` не пришёл до истечения срока, `terminal/kill` завершился ошибкой или не уложился в срок, `terminal/release` SHALL отправляться без дальнейшего ожидания `exit`; задача остаётся в своём итоговом состоянии, код и сигнал — неизвестны (`null`), если `exit` не пришёл; истечение срока — лог `job.kill_timeout`, ошибка — `job.kill_failed`;
- после отправки `terminal/release` поток SHALL быть закрыт: поздние `output` и `exit` этого `stream` отбрасываются с логом `acp.terminal.event_dropped`, а ожидание выхода процесса у агента завершается.

**Локальное исполнение.** Согласование ключа от env сессии не зависит. Если env сессии — `localEnv(cwd)` (`serve --local-exec`; встроенный агент без shell через клиента по требованию «Shell через клиента при локальных файлах» change `show-embedded-exec-output`), фоновые задачи исполняет `localEnv`, и запросы `terminal/*` клиенту НЕ SHALL отправляться. Если env сессии — shell через клиента (`AcpServerConfig.shellThroughClient`, клиент объявил `terminal`), фоновые задачи идут через `terminal/*` этого соединения, и требование действует для них так же, как без `localEnv` (design.md change `stream-background-job-output`, D3, D12).

#### Scenario: Согласование
- **WHEN** клиент объявил `terminal: true` и `_meta.codelab.terminalEvents: {"version": 1}`
- **THEN** ответ `initialize` содержит `agentCapabilities._meta.codelab.terminalEvents: {"version": 1}`; при `version: 1.0`, при `"1"` или без `terminal` ключа в ответе нет

#### Scenario: Фоновая задача с потоком
- **WHEN** расширение согласовано, модель запускает фоновую задачу, клиент шлёт `_codelab/terminal/output` с `offset` 0 и 6 (текст `hello\n` и `world\n`), затем `_codelab/terminal/exit` с `exitCode: 0` и `outputBytes: 12`
- **THEN** `terminal/create` несёт `_meta.codelab.terminalEvents.stream`; агент не отправляет ни одного `terminal/output`; задача переходит в `exited` с кодом 0 сразу после `exit`, её вывод — `hello\nworld\n`; отправлен ровно один `terminal/release` (фикстура `acp/tool-exec-background-terminal-stream`, `conformance:agent`)

#### Scenario: Дубль и перекрытие
- **WHEN** после принятых 12 байт приходит `output` с `offset` 6 и текстом `world\nagain\n`, затем повтор того же уведомления
- **THEN** в вывод задачи добавляется только `again\n` один раз, заметки о потере нет

#### Scenario: Пропуск смещения
- **WHEN** после принятых 12 байт приходит `output` с `offset` 20
- **THEN** в вывод задачи добавляется строка `[Note: some output was dropped by the client terminal before this point.]`, затем текст; лог `acp.terminal.stream_gap` без текста

#### Scenario: Поздние и чужие уведомления
- **WHEN** после `exit` задачи приходят `output` и второй `exit` с тем же `stream`, а также `output` с неизвестным `stream`
- **THEN** состояние и вывод задачи не меняются, лог `acp.terminal.event_dropped` для неизвестного `stream`; в записи `reason: unknown_stream` и нет значения `stream`

#### Scenario: Текст с символом замены
- **WHEN** клиент шлёт `output` с `offset` 0 и текстом `a�b\n` (6 байт UTF-8), затем `output` с `offset` 6 и текстом `c\n`, затем `exit` с `outputBytes: 8`
- **THEN** вывод задачи — `a�b\nc\n`; строки о потере и лога `acp.terminal.stream_gap` нет

#### Scenario: Неверная форма и пределы
- **WHEN** приходят `output` со `stream` длиннее 64 символов, с `offset` 2^53, с `text` больше 64 КиБ в UTF-8, и `exit` с `signal` длиннее 32 символов
- **THEN** каждое отбрасывается с `acp.terminal.event_dropped` и `reason: malformed` без значения `stream`; вывод и состояние задачи не меняются

#### Scenario: Скачок смещения
- **WHEN** после принятых 12 байт приходит `output` с `offset` 12 + 2^32 + 1, затем `output` с `offset` 12 и текстом `next\n`
- **THEN** первое отбрасывается с `reason: offset_jump` без строки о потере; второе принимается, вывод задачи продолжается текстом `next\n`

#### Scenario: Очередь до привязки
- **WHEN** до обработки ответа `terminal/create` приходят `output` неверной формы, затем пять `output` по 64 КиБ подряд, затем ответ обрабатывается, причём одно из уведомлений очереди несёт чужой `terminalId`
- **THEN** уведомление неверной формы отброшено сразу (`malformed`), в очередь не попало; в очередь попали не больше 256 КиБ цены, остальное — `backlog_full`; после привязки уведомление с чужим `terminalId` отброшено (`terminal_mismatch`), остальные применены по порядку, недостающий вывод виден строкой о потере

#### Scenario: Неуспех terminal/create
- **WHEN** клиент отвечает на `terminal/create` фоновой задачи с потоком ошибкой JSON-RPC, а в другом случае — ответом без `terminalId`
- **THEN** в обоих случаях задача не запущена (`spawnFailed`), реестр потоков соединения пуст, уведомление с выданным `stream` отбрасывается как `unknown_stream`

#### Scenario: Журнал пропусков
- **WHEN** у задачи с потоком подряд три пропуска по `offset` (по 100 байт), затем `exit` без пропуска
- **THEN** в выводе задачи три строки о потере; в журнале одна запись `acp.terminal.stream_gap` (первый пропуск) и при `exit` одна запись `acp.terminal.stream_gaps` с `gaps: 3` и `dropped_bytes: 300`; ни одна запись не содержит текста вывода

#### Scenario: snapshot процесса с потоком
- **WHEN** у работающего процесса задачи с потоком вызывается `snapshot()`
- **THEN** агент отправляет клиенту `terminal/output` по `terminalId` задачи и возвращает его результат, а не ошибку

#### Scenario: Уведомление раньше продолжения ответа
- **WHEN** клиент отправляет ответ `terminal/create` и сразу за ним `_codelab/terminal/output`, и сервер обрабатывает уведомление до продолжения `await` ответа
- **THEN** вывод принят: `stream` зарегистрирован до отправки `terminal/create`

#### Scenario: Остановка с потоком
- **WHEN** модель вызывает `job_kill` работающей задачи с потоком
- **THEN** клиент получает `terminal/kill`, затем после `_codelab/terminal/exit` — ровно один `terminal/release`; ни одного `terminal/output`

#### Scenario: Хвост вывода и выход после ответа на kill
- **WHEN** задача с потоком приняла 6 байт (`hello\n`), модель вызывает `job_kill`, клиент отвечает на `terminal/kill`, и только после ответа присылает `_codelab/terminal/output` с `offset` 6 и текстом `bye\n`, затем `_codelab/terminal/exit` с `outputBytes: 10` и `exitStatus: {"exitCode": null, "signal": "SIGTERM"}`
- **THEN** `terminal/release` уходит только после `exit` и ровно один раз; вывод задачи — `hello\nbye\n` без строки о потере; итоговая запись `job` — `state: "killed"`, `killedBy: "model"`, `signal: "SIGTERM"`; часы теста при этом не продвигаются

#### Scenario: Клиент не прислал exit после kill
- **WHEN** модель вызывает `job_kill` задачи с потоком, клиент отвечает на `terminal/kill`, но `_codelab/terminal/exit` не присылает
- **THEN** до истечения `killTimeout` по часам агента `terminal/release` не отправляется и `job_kill` не отвечает; после истечения срока отправлен ровно один `terminal/release`, задача — `killed` без кода и сигнала, лог `job.kill_timeout`; `output` и `exit` этого `stream`, пришедшие после `terminal/release`, отбрасываются с `acp.terminal.event_dropped`

#### Scenario: Разрыв соединения
- **WHEN** соединение задачи с потоком разрывается
- **THEN** задача сразу в `lost`, реестр потоков соединения пуст, запросов `terminal/*` по ней больше нет

#### Scenario: pid клиента не используется
- **WHEN** клиент отвечает на `terminal/create` фоновой задачи с `_meta.codelab.terminalEvents.pid: 4242`
- **THEN** `pid` задачи — `null`, запись `job` без `pid` и `procStart`

#### Scenario: Клиент без расширения
- **WHEN** клиент объявил `terminal`, но не `terminalEvents`
- **THEN** `terminal/create` без `_meta.codelab.terminalEvents`, вывод и выход — опросом `terminal/output` (фикстура `acp/tool-exec-background-terminal`)

#### Scenario: Удалённый агент с локальным исполнением по WebSocket
- **WHEN** сервер создан с `localEnv` без `shellThroughClient` и `detachGrace` = 0 (как `serve --ws --local-exec`); соединение A объявило `terminal` и `_meta.codelab.terminalEvents: {"version": 1}`, модель запускает фоновую задачу, процесс которой продолжает работать, и A закрывается; соединение B с теми же возможностями выполняет `session/load` той же сессии и `session/prompt`, в котором модель вызывает `job_output` без `id`
- **THEN** процесс запущен через `localEnv`, запись `job` — `kind: "local"`; ни A, ни B не получают ни одного `terminal/*`; после закрытия A процесс жив и `kill()` не вызывался; ответ `job_output` в ходе B содержит задачу со статусом `running`; после `AcpAgentServer.shutdown` процесс не жив (`codelab_agent_acp`, `server_harness`)

#### Scenario: Shell через клиента с потоком
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: true` (change `show-embedded-exec-output`), клиент объявил `terminal` и `_meta.codelab.terminalEvents: {"version": 1}`, и модель запускает фоновую задачу
- **THEN** `terminal/create` несёт `_meta.codelab.terminalEvents.stream`, задача — `kind: "terminal"` с `outputSource: stream`, агент не отправляет ни одного `terminal/output` до остановки; файловые инструменты при этом исполняются без `fs/*` (`codelab_agent_acp`, `server_harness`)

### Requirement: Расширение background на стороне агента
Сервер SHALL поддерживать расширение CodeLab `background` — вывод и выход фоновых задач на машине агента для UI клиента и остановку задачи пользователем — по правилам `15-Extensibility.md` (design.md change `stream-background-job-output`, D13, D14). Новых методов и корневых полей самого ACP оно НЕ SHALL вводить. Расширение SHALL быть перечислено в §13.12 документа ядра со ссылкой на этот change (ACP-2).

**Согласование.** Ответ `initialize` SHALL содержать `agentCapabilities._meta.codelab.background: {"version": 1}`, только если клиент объявил `clientCapabilities._meta.codelab.background` с `version`, равным целому JSON-числу `1`. Без согласования сервер НЕ SHALL отправлять `_codelab/background/*` и `_meta.codelab.background`, а на `_codelab/background/kill` SHALL отвечать `-32601`.

**Привязка к вызову.** При согласовании финальный `tool_call_update` вызова `exec`, запустившего задачу (по `JobStarted`), SHALL нести `_meta.codelab.background: {"jobId": "<id>", "kind": "local" | "terminal"}`; `kind` — место исполнения задачи, которое дал env сессии (`terminal` — у env клиента без `localEnv` и у shell через клиента change `show-embedded-exec-output`). `tool_call` этого вызова при реплее `session/load` SHALL нести тот же объект и `state` — статус последней записи `job` задачи (`running`, `exited`, `killed`, `timed_out`, `lost`, `interrupted`). Остальные вызовы метку НЕ SHALL получать.

**Поток** (только задачи `kind: local`, только соединению, к которому сессия привязана):
- `_codelab/background/output` с `sessionId`, `toolCallId`, `jobId`, `offset` и `text`: `offset` — позиция начала `text` в байтах UTF-8 вывода задачи (позиции `JobManager`), `text` — целые символы;
- `_codelab/background/exit` с `sessionId`, `toolCallId`, `jobId`, `state` (`exited`, `killed`, `timed_out`), `killedBy` (при `killed`), `exitCode`, `signal` и `outputBytes`;
- первое `output` задачи SHALL уходить после кадра с её `_meta.codelab.background`; `exit` — после последнего `output` задачи и после итоговой записи `job`; `exit` SHALL отправляться ровно один раз на соединение;
- на задачу и соединение — не чаще одного `output` в 50 мс по `Clock` агента и не больше 64 КиБ `text` в уведомлении. Отправитель SHALL читать вывод из кольца задачи по курсору, не копя данные; если кольцо вытеснило позицию курсора, следующий `output` начинается с начала кольца (`offset` больше уже отправленного);
- после ответа на `session/load` сервер SHALL отправить этому соединению для каждой задачи сессии, которую держит `JobManager` (`kind: local`), вывод с начала кольца и затем `exit`, если задача завершена; это касается и задачи, запущенной при соединении без согласия `background`, если реплей этого `session/load` отдал её метку. Задачи, известные только по журналу, потока НЕ SHALL получать;
- разрыв соединения задачи НЕ SHALL трогать; курсоры соединения выбрасываются.

**Остановка.** Запрос `_codelab/background/kill` с `sessionId` и `jobId` SHALL останавливать задачу сессии любой модели (`kind: local` и `terminal`) с причиной `user` и отвечать `{"state": "<wire>"}` после остановки, не дольше `killTimeout`. Уже завершённая задача SHALL давать её состояние без действий. Сессия, не привязанная к этому соединению, — ошибка `-32002`; `jobId` не из задач сессии — `-32602` с `data.codelab.reason: "unknownJob"`. Запрос НЕ SHALL спрашивать разрешения и допустим во время хода и вне его. Сервер SHALL писать лог `acp.background.kill` (info: `session_id`, `job_id`, `state`), а при отказе — `acp.background.kill_rejected` (warning: `reason` — `not_negotiated`, `session_not_found` или `unknown_job`; `session_id` и `job_id` — кроме `not_negotiated`).

Логи расширения НЕ SHALL содержать текст вывода, команду и `cwd`.

#### Scenario: Согласование background
- **WHEN** клиент объявил `_meta.codelab.background: {"version": 1}`
- **THEN** ответ `initialize` содержит `agentCapabilities._meta.codelab.background: {"version": 1}`; при `version: 1.0`, `"1"` или без ключа у клиента ключа в ответе нет

#### Scenario: Вывод локальной задачи клиенту
- **WHEN** расширение согласовано, сервер создан с `localEnv`, модель запускает фоновую задачу, процесс печатает `hello\n`, через 100 мс `world\n` и выходит с кодом 0
- **THEN** финальный `tool_call_update` вызова несёт `_meta.codelab.background: {"jobId": "<id>", "kind": "local"}` и уходит раньше первого `_codelab/background/output`; уведомления `output` идут со смещениями 0 и 6 и с этими текстами; затем одно `_codelab/background/exit` с `state: "exited"`, `exitCode: 0`, `outputBytes: 12`; ни одного `terminal/*` (фикстура `acp/tool-exec-background-local-stream`, `conformance:agent`)

#### Scenario: Объединение и предел
- **WHEN** процесс задачи за 10 мс печатает 200 КиБ
- **THEN** в каждом `output` не больше 64 КиБ `text`, между двумя `output` задачи не меньше 50 мс по часам теста, смещения идут подряд

#### Scenario: Медленное соединение и вытеснение кольца
- **WHEN** при `jobs.buffer_bytes` = 1 МиБ процесс печатает 3 МиБ быстрее, чем уходят уведомления
- **THEN** память отправителя не растёт сверх курсора; следующий `output` после вытеснения начинается с начала кольца, его `offset` больше суммы уже отправленного; `exit` приходит

#### Scenario: Без согласования
- **WHEN** клиент не объявил `background`, а модель запускает фоновую задачу с выводом
- **THEN** ни одного `_codelab/background/*`, кадры вызова без `_meta.codelab.background`; запрос `_codelab/background/kill` даёт `-32601` (фикстура `acp/tool-exec-background-local`)

#### Scenario: Догон после session/load
- **WHEN** сервер с `localEnv` и `detachGrace` = 0, соединение A с `background` запускает фоновую задачу, процесс напечатал `abc\n` и работает, A закрывается; соединение B с `background` выполняет `session/load` этой сессии
- **THEN** реплей содержит `tool_call` вызова с `_meta.codelab.background` и `state: "running"`; после ответа на `session/load` B получает `_codelab/background/output` с `offset` 0 и `abc\n`, затем живой вывод; A после закрытия не получает ничего (`codelab_agent_acp`, `server_harness`)

#### Scenario: Догон задачи, запущенной без согласия
- **WHEN** сервер с `localEnv` и `detachGrace` = 0, соединение A без `background` запускает фоновую задачу, процесс напечатал `abc\n` и работает, A закрывается; соединение B с `background` выполняет `session/load` этой сессии, затем процесс выходит
- **THEN** реплей содержит `tool_call` вызова с `_meta.codelab.background` и её `jobId`; после ответа на `session/load` B получает `_codelab/background/output` с `abc\n`, затем одно `_codelab/background/exit` этой задачи (`codelab_agent_acp`, `background_extension_load_test.dart`)

#### Scenario: Остановка пользователем
- **WHEN** расширение согласовано, задача `kind: local` работает, клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** процесс и его потомки завершены; ответ `{"state": "killed"}`; затем `_codelab/background/exit` с `state: "killed"` и `killedBy: "user"`; итоговая запись `job` — `killedBy: "user"`; следующий ход модели получает уведомление с `The background command was stopped by the user.`

#### Scenario: Остановка задачи терминала клиента
- **WHEN** `serve` без `localEnv`, клиент объявил `terminal` и `background`, задача `kind: terminal` работает, клиент отправляет `_codelab/background/kill`
- **THEN** клиент получает `terminal/kill` и ровно один `terminal/release`, ответ `{"state": "killed"}`; `_codelab/background/output` по этой задаче не отправлялись

#### Scenario: Повторная остановка и гонка с job_kill
- **WHEN** задача уже остановлена `job_kill` модели, и клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** ответ `{"state": "killed"}` без новых сигналов и записей `job`; `killedBy` остаётся `model`

#### Scenario: Чужая сессия и неизвестная задача
- **WHEN** клиент отправляет `_codelab/background/kill` для сессии, не привязанной к его соединению, или с `jobId`, которого нет в сессии
- **THEN** ответ — `-32002` для сессии и `-32602` с `data.codelab.reason: "unknownJob"` для задачи; задачи не остановлены
