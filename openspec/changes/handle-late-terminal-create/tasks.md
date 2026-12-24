Порядок: 0 → 1 → 2 → 3 → 4 → 5. Итерация 3 change `add-background-jobs`, от которой зависела задача 4, влита (design.md, D8). Код меняется только в пакете `packages/dart/codelab_agent_acp`. По таблице зон в `CLAUDE.md` этот пакет ведёт `acp-protocol-engineer`, поэтому кодовые задачи помечены `[protocol]`.

TDD (`codelab_agent_core/AGENTS.md` §2, `codelab_agent_acp/AGENTS.md` §3): красный тест каждой пары коммитится отдельно до кода, но только по явной просьбе пользователя. Тесты идут на `InProcessAcpLink` с `FakeClock` и `RecordingLogger` (`test/support/client_channel.dart`, `server_harness.dart`). Фикстуры `codelab_acp_testing` не добавляются: формат фикстур не управляет часами агента (design.md, «Затронутые пакеты и граф»).

## 0. Документы

- [x] 0.1 `[protocol]` Документ ядра до кода (выполнено архитектором 2026-12-11; «сначала документ», `codelab_agent_acp/AGENTS.md`). Изменены:
  - `docs/architecture/proposals/agent-core/13-acp-adapter.md`:
    - §13.7 — пункт 3d алгоритма `session/cancel`;
    - §13.9 — строка `terminal/create` таблицы и абзац «Поздний ответ на `terminal/create`»;
    - §13.10 — строка «Ответ на неизвестный id»;
  - `docs/architecture/proposals/agent-core/12-observability-and-errors.md` — событие `acp.terminal.late_create` в строке `acp`.

## 1. Учёт брошенных запросов (`lib/src/connection/pending_requests.dart`)

- [x] 1.1 `[protocol]` Красные юнит-тесты, новый `test/connection/pending_requests_test.dart` (spec «Поздний ответ на terminal/create»: «Повторный поздний ответ», «Гонка ответа и таймаута», «Разрыв соединения очищает учёт», «Предел брошенных запросов»; design.md, D2, D4, D7):
  - `abandon` ожидаемого id: ожидание завершается ошибкой, поздний `complete` → `true` и один вызов `onLate` с ответом;
  - повторный `complete` того же id → `false`, `onLate` не зовётся второй раз;
  - `abandon` id, на который ответ уже пришёл (`complete` раньше), и второй `abandon` того же id (таймаут и отмена) — без записи в учёт: поздний `complete` → `false`;
  - `failAll` очищает учёт: `complete` после него → `false`, `onLate` и `onEvicted` не вызываются;
  - предел (передаётся в конструктор; по умолчанию 64): `limit + 1` брошенных → один `onEvicted` самой старой записи, её поздний ответ → `false`, ответы остальных → `true`;
  - `fail` без изменений: поздний `complete` → `false`.
- [x] 1.2 `[protocol]` Реализация 1.1. В `PendingRequests` появляются `abandon(id, error, {onLate, onEvicted})`, ограниченная карта брошенных в порядке вставки и проверка карты в `complete`; `failAll` её очищает. Doc-комментарии на русском, по схеме «почему / для чего / как» со ссылками на D2, D4, D7. Комментарий класса и `fail` больше не обещает «неизвестный id» для любого позднего ответа.

## 2. `ClientRequests.createTerminal` и `exec` (`client_requests.dart`, `acp_client_env.dart`)

- [x] 2.1 `[protocol]` Подготовка тестов: `FakeClient` (`test/support/client_channel.dart`) получает ответ ошибкой JSON-RPC на придержанный запрос (`respondError(request, code, message)`). `ClientChannel` передаёт `RecordingLogger` в `ClientRequests`. Это только поддержка тестов, без проверок поведения.
- [x] 2.2 `[protocol]` Красные тесты, новый `test/late_terminal_create_test.dart` через `ClientChannel` и `AcpClientExecutionEnv.exec`. По сценарию spec на тест:
  - «Поздний terminalId после таймаута»: `exec` → `spawnFailed`, затем ровно один `terminal/release` с `sessionId: sess_1` и поздним `terminalId`, без `terminal/kill`; `acp.terminal.late_create` с `outcome: release`, `request_id`, `terminal_id`; `acp.frame.bad` нет;
  - «Поздний terminalId после отмены хода»: `exec` → `aborted`, затем `terminal/release`;
  - «Поздняя ошибка на terminal/create»: кадров `terminal/*` после `create` нет, `outcome: rejected`;
  - «Поздний ответ без terminalId»: `outcome: malformed`, кадров нет, следующий `exec` на том же канале проходит;
  - «Повторный поздний ответ»: один `release`, второй ответ — `acp.frame.bad`;
  - «Гонка ответа и таймаута»: ответ за миг до 30 с — обычный путь, `release` один;
  - «Поздний release без ответа»: через 10 с `acp.terminal.release_failed` с `session_id` и `terminal_id`;
  - «Разрыв соединения очищает учёт»: `FakeClient.close()` до ответа — нет `release` и `late_create`;
  - «Предел брошенных запросов»: 65 `exec` без ответа, одно `outcome: evicted`, 64 поздних `release`;
  - «Секреты брошенного запроса не попадают в лог»: значение секрета из `ExecOptions.env`, команда и `cwd` не встречаются ни в одном поле записей `RecordingLogger`.
- [x] 2.3 `[protocol]` Красный тест сервера, `test/late_terminal_create_test.dart` (группа на `ServerHarness`), сценарий «Сессия агента закрыта до позднего ответа». Ход с `exec` бросает `terminal/create` отменой, сессия закрывается, соединение получает поздний `terminalId` → `terminal/release` уходит с `sessionId` сессии. Ошибка клиента на него даёт `acp.terminal.release_failed`.
- [x] 2.4 `[protocol]` Реализация 2.2–2.3:
  - `logger` в конструкторе `ClientRequests` становится обязательным (`_Connection` уже передаёт его);
  - общая закрытая отправка для `request` и `createTerminal` (D2): таймер и отмена зовут `abandon`, если есть обработчик позднего ответа, иначе `fail`;
  - `createTerminal(params, {timeout, releaseTimeout, cancel})`: обработчик замыкает только `params.sessionId` и id. Поздний успех ставит `terminal/release` через `unawaited` в `Future` со всеми пойманными и залогированными ошибками (§12 корневого `AGENTS.md`). События — по таблице D9;
  - общий `_createTerminal` (для `exec` и `spawn`) вызывает `requests.createTerminal(…)` с `terminalCreate`, `terminalRelease` и `options.cancel`; ветки `ExecError` не меняются.

  Doc-комментарии `createTerminal` и обработчика — на русском, со ссылками на D1–D3, D7, D9 и `10-Terminal.md`.
- [x] 2.5 `[protocol]` Регрессия: существующие тесты остаются зелёными без правки ожиданий. Это `acp_client_env_test.dart` (поздний ответ `fs/read_text_file` → `acp.frame.bad`), `acp_permission_gate_test.dart`, `robustness/bad_frames_test.dart`, `acp_client_env_terminal_cancel_test.dart` и `cancel_test.dart`. Если какой-то тест требует правки, это сигнал изменения поведения сверх spec: остановиться и вернуть вопрос архитектору.

## 3. Документация пакета

- [x] 3.1 `[protocol]` (исполнитель — `docs-writer`, шаг 2а `/implement`) `packages/dart/codelab_agent_acp/doc/03-projection-and-client-requests.md`:
  - в разделе запросов и отмены (п. 4) поздний ответ на брошенный `terminal/create` не попадает в «неизвестный id», а освобождает терминал;
  - пункт «Ошибки» раздела `exec`;
  - раздел «Поздний ответ на `terminal/create`» с описанием `createTerminal`.
- [x] 3.2 `[protocol]` (исполнитель — `docs-writer`) `packages/dart/codelab_agent_acp/doc/05-extending-and-troubleshooting.md`:
  - строка `acp.terminal.late_create` в таблице событий;
  - новый раздел диагностики «`acp.terminal.late_create`» (симптом, причина, что сделать);
  - уточнение в разделе «`acp.frame.bad` — `unknown response id`»: брошенный `terminal/create` туда больше не попадает;
  - п. 5 «Отмена».
- [x] 3.3 `[protocol]` (исполнитель — `docs-writer`) `packages/dart/codelab_agent_acp/doc/01-structure.md`:
  - описание `InboundRouter`: поздний ответ на брошенный `terminal/create` — не `acp.frame.bad`;
  - описания `PendingRequests` (учёт брошенных, предел 64, очистка в `failAll`) и `ClientRequests` (`createTerminal`);
  - число строк файлов в таблице.

  `README.md` пакета, абзац «Запросы агента к клиенту», дополняется одной фразой: поздний `terminalId` освобождается `terminal/release`.

## 4. Фоновые задачи после итерации 3 `add-background-jobs`

- [x] 4.1 `[protocol]` Красный тест в `test/acp_client_env_background_test.dart` (файл итерации 3), сценарий «Поздний ответ на terminal/create фоновой задачи». `spawn` → `spawnFailed` по таймауту, затем поздний `terminalId` → `terminal/release` через захваченные при запуске `requests` соединения. Задача не зарегистрирована в `JobManager`.
- [x] 4.2 `[protocol]` Реализация 4.1: `AcpClientBackgroundEnv.spawn` идёт через общий `_createTerminal`, то есть через `requests.createTerminal(…)` захваченного соединения, без `cancel`.
- [x] 4.3 `[protocol]` (не требуется: `add-background-jobs` заархивирован, архив не правится, `17-9-background-commands.md` риск не упоминает; D8) Отметить в `openspec/changes/add-background-jobs/design.md` риск «Поздний ответ `terminal/create`» и Q20 закрытыми ссылкой на `handle-late-terminal-create`. Если `docs/architecture/proposals/agent-core/17-9-background-commands.md` упоминает этот риск, обновить и его.

## 4а. `exec` после переподключения (D10)

- [x] 4а.1 `[protocol]` Красные тесты `test/exec_reconnect_test.dart`: подмена соединения во время показа терминала и до отмены, закрытое соединение, `session/load` сразу после разрыва на `ServerHarness`.
- [x] 4а.2 `[protocol]` `AcpClientExecutionEnv.exec` захватывает `ClientRequests` до `terminal/create` и передаёт их в `_awaitTerminal`, `_kill`, `_output`, `_release`. Документы: §13.9 `13-acp-adapter.md`, `doc/01`, `doc/03`, `doc/04` пакета.

## 4б. Вопрос разрешения при гонке с `session/load` (D11)

- [x] 4б.1 `[protocol]` Красный тест в `test/detach_test.dart`: `session/load` со сдвигом относительно разрыва, вопрос повторяется после ответа и не отклоняется; ветви `waitForReconnect` — `test/bridge_reconnect_test.dart`.
- [x] 4б.2 `[protocol]` `SessionBridge` помнит незаконченную загрузку (`_loading`), `waitForReconnect` ждёт её конца и после снятия `_detached`. Документы: `doc/01`, `doc/02`, `doc/04` пакета.
- [x] 4б.3 `[protocol]` Красные тесты и правка `session/load`: закрытое соединение не подхватывает сессию, запоздалое завершение не вызывает `resume`, ошибка реплея возвращает мост в `detach`.
- [x] 4б.4 `[protocol]` Красные тесты и правка по ревью: вопрос ждёт конца загрузки до отправки, повторный `detach` не заводит второй таймер, после ошибки загрузки ход не обращается к этому клиенту.

## 4в. Показ терминала после переподключения (D12)

- [x] 4в.1 `[protocol]` Красный тест `test/terminal_reconnect_test.dart`: `session/load` сразу после `terminal/create` для обычной и фоновой команды; ветви моста — там же.
- [x] 4в.2 `[protocol]` `AcpClientExecutionEnv.terminalCreated` и учёт владельца терминала в `SessionBridge`. Из кадров, придержанных реплеем, терминал убирается при выпуске другому соединению. Документы: §13.9 `13-acp-adapter.md`, `doc/01`–`doc/04` пакета.

## 5. Проверка (§21 корневого `AGENTS.md`)

- [x] 5.1 `[protocol]` `fvm dart format --set-exit-if-changed` по изменённым файлам; `fvm dart analyze` в `packages/dart/codelab_agent_acp` и в зависимых пакетах, если менялся публичный API (`AcpTimeouts` и барель не меняются, поэтому только пакет); `fvm dart test` в `packages/dart/codelab_agent_acp`.
- [x] 5.2 `[protocol]` Скрипты Melos для изменённой границы:
  - `melos run conformance:agent` — изменена ACP-проекция агента;
  - `melos run conformance:embedded` и `melos run test:e2e:cli:dart-agent` — через `codelab_agent_acp` с агентом работают мост `codelab_embedded` и CLI;
  - `melos run guard` — подтвердить, что импорты и allowlist не изменились;
  - `melos run web-compile` — подтвердить web-безопасность пакета.
- [x] 5.3 `[protocol]` `openspec validate handle-late-terminal-create --strict`.

## 6. Исправления по ревью

- [x] 6.1 Воспроизвести повтор id, зависший реплей и позднюю ошибку загрузки на том же соединении.
- [x] 6.2 Разделить экземпляры терминалов и поколения привязки, проверить регрессии.
- [x] 6.3 Проверить стабильность terminal_events, пакет, conformance, CLI, архитектуру, web и OpenSpec.
- [x] Проверить локальную метку терминала и отсутствие текста отказа в диагностике обычных и поздних запросов.
