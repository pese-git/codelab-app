Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2, `packages/dart/codelab_client_acp/AGENTS.md`). Красный тест — отдельный коммит до кода; коммит делается только по просьбе пользователя. Тест-характеристика закрепляет уже существующее поведение и ДОЛЖЕН быть зелёным сразу. Если он красный, исполнитель останавливается и сообщает: значит, факты Context в design.md неверны, а не тест. В скобках — требование и сценарий дельты или решение design.md.

Метки исполнителей:
- `[protocol]` — `packages/dart/codelab_acp_transports` (зона `acp-protocol-engineer`);
- `[client]` — `packages/dart/codelab_client_acp`, `packages/dart/codelab_client_core` (зона `client-engineer`);
- `[desktop]` — `apps/codelab_desktop` (зона `desktop-engineer`);
- `[docs]` — `docs/architecture/**` и `openspec/**`, исполнитель `codelab-architect`. README и `doc/` пакетов — `docs-writer`, это указано в задаче.
- `[agent]`, `[site]` — задач нет.

## 0. Условия старта

- [ ] 0.1 `[docs]` PR #457 (`feature/agent-error-text-metadata-only`) влит в `develop`, ветка `feature/clarify-release-log-payload` обновлена от `develop`. Реализация возможна и раньше, на основе ветки PR #457. Архивация — только после `redesign-protocol-pane` (proposal, «Зависимость от `redesign-protocol-pane`»).

## 1. stderr внешнего агента — канал диагностики (D1)

Кодовых задач нет: поведение уже соответствует D1. Только тесты-характеристики.

- [ ] 1.1 `[client]` Тест-характеристика (structured-logging «Stderr внешнего агента — канал диагностики», сценарии «Строка stderr в release» и «Строка stderr при full»). В `structured_logging_test.dart` тест с группой по `ProtocolPayloadPolicy.values`: ядро клиента создаётся с **явной** политикой, `FakeAcpTransport.emitDiagnostic(message: 'Authorization: Bearer stderr-token', source: 'stderr')`. Ожидается:
  - ровно одна запись журнала с `source=stderr`, `component=transport`, `category=application`, уровень `info`;
  - `event` с маской вместо `stderr-token`;
  - тот же текст в `client.diagnostics.single.message`;
  - записи при `full` и `metadataOnly` совпадают.
  Имя — «stderr is an agent diagnostic channel: written and masked under every payload policy».
- [ ] 1.2 `[client]` Тест-характеристика (тот же требование, сценарий «Строка stderr прежнего соединения»; §9 `AGENTS.md`). В `structured_logging_test.dart` или рядом с тестами переподключения: подключиться к транспорту A, заменить его на B через `reconnect` и после этого опубликовать `emitDiagnostic(source: 'stderr')` из A. Ожидается:
  - в `client.diagnostics` записи нет;
  - в журнале нет записи с `source=stderr`;
  - есть отладочная `event_ignored` с `connection_generation` поколения A.
  Имя — «drops stderr lines of a superseded transport generation».
- [ ] 1.3 `[protocol]` Проверить, что существующие тесты stdio (`codelab_acp_transports_test.dart`: строка stderr → `diagnostic` с `source: 'stderr'`, `severity: info`) покрывают сценарий agent-transports «Потоки протокола и диагностики разделены». Если нет теста «после `close` строки stderr не публикуются», добавить его как характеристику в `stdio_acp_transport_close_test.dart`.

## 2. Транспорт: `message` — текст CodeLab (D2, D5)

- [ ] 2.1 `[protocol]` Тест-характеристика (agent-transports «Сообщение ошибки транспорта — текст CodeLab», сценарии «Невалидный кадр stdio» и «Строка stderr не попадает в ошибку»). Скрипт-агент в `codelab_acp_transports_test.dart` (по образцу соседних) пишет в stderr `AGENT_STDERR_MARKER`, в stdout невалидный JSON с `AGENT_FRAME_MARKER`, во втором прогоне завершается с кодом 3. Ожидается:
  - ни один `AcpTransportException` из событий `failure` и брошенных исключений не содержит маркеров в `message`;
  - у `protocolViolation` маркер кадра есть в `cause.toString()`.
  Имя — «transport exception messages never carry agent output».
- [ ] 2.2 `[protocol]` Тест-характеристика (сценарий «Невалидный кадр WebSocket») в тестах `WebSocketAcpTransport`: локальный сервер шлёт текстовый кадр с маркером. Ожидается, что маркера нет в `message` ошибки `protocolViolation`.
- [ ] 2.3 `[protocol]` Doc-комментарий `AcpTransportException.message` (`acp_transport.dart`) — инвариант D2 по-русски (§15 `AGENTS.md`).

## 3. Ядро клиента: `message` без текста агента, `userMessage`, формат для журнала (D2–D5)

- [ ] 3.1 `[client]` Красный тест (acp-protocol-client «Сообщение исключения ядра клиента — текст CodeLab», все сценарии). Новый файл `test/exception_message_invariant_test.dart`. Агент `FakeAcpTransport` отвечает ошибкой `-32603` с `message: 'AGENT_MESSAGE_MARKER'` и `data: {'detail': 'AGENT_DATA_MARKER'}` на `session/new`, `session/load`, `session/prompt` и `session/set_config_option`. Для каждого запроса:
  - `message` пойманного `AcpClientApplicationException` равен `ACP request <метод> failed`;
  - `cause` — этот `JsonRpcError`;
  - `userMessage` равен `ACP request <метод> failed: AGENT_MESSAGE_MARKER`;
  - `toString()` равен `AcpClientApplicationException: ACP request <метод> failed: AGENT_MESSAGE_MARKER`.

  Для `session/prompt` ещё:
  - `PromptTurn.failureMessage` равен прежней строке;
  - `PromptFailure.request.message` содержит маркер.

  При `metadataOnly` ни один маркер не встречается в `client.diagnostics` и в записях журнала. Сейчас красный: `message` содержит текст агента, геттера `userMessage` нет.
- [ ] 3.2 `[client]` Красный тест (structured-logging «Текст CodeLab в описании сбоя для журнала»; D4). В `agent_error_text_test.dart` переписать группу `describeFailureMetadata` на новый формат:
  - `JsonRpcError` — без изменений;
  - `AcpClientApplicationException` с причиной `JsonRpcError` → `AcpClientApplicationException: ACP request x failed (cause: JSON-RPC error -32603 (Internal error))`;
  - `AcpRequestTimeoutException` → `AcpRequestTimeoutException: ACP request session/new timed out after 60000 ms.`;
  - `AcpTransportException(sendFailed, 'Failed to send.')` → `AcpTransportException(sendFailed): Failed to send.`;
  - `AcpClientApplicationException('Failed to connect ACP transport.', cause: AcpTransportException(startFailed, …, cause: SocketException-подобный объект))` → причина с кодом и текстом CodeLab транспорта, без текста сокета;
  - `StateTransitionException` → `StateTransitionException: <message>`;
  - токен в `message` замаскирован;
  - прочее → `runtimeType`.

  Исключения в тестах строятся в новой форме, без текста агента в `message`. Сейчас красный.
- [ ] 3.3 `[client]` Реализация (D2, D3, D4):
  - `acp_client_application.dart`:
    - `_completePendingRequest` строит `AcpClientApplicationException('ACP request ${pending.method} failed', cause: agentError)`;
    - геттер `String get userMessage` у `AcpClientApplicationException`, `toString()` через него;
    - doc-комментарии класса и геттера по §15: инвариант D2, кто читает `userMessage`, а кто `message`;
    - текст диагностики `_completePendingRequest` при `full` и `metadataOnly` не меняется;
  - `use_cases.dart` → `_mapApplicationFailure` передаёт `error.userMessage` в `message` сбоя;
  - `failure_metadata.dart` → `describeFailureMetadata` по D4: один уровень причины, `redactText` на `message`. Doc-комментарий обновить: абзац «сообщение исключения здесь не используется вовсе» заменить ссылкой на инвариант D2 этого change.

  Тесты 3.1, 3.2 зелёные. `application_use_cases_test.dart` («ACP request session/prompt failed: agent rejected prompt» при `full`) зелёный без правки. Если он падает, текст диагностики `full` изменился, а этого быть не должно.
- [ ] 3.4 `[client]` Существующие тесты `codelab_client_acp`, которые строят исключение в прежней форме (`agent_error_text_test.dart`, `payload_policy_diagnostics_test.dart`, `superseded_connection_attempt_test.dart`), перевести на новую форму. Ожидания текста для пользователя не менять.

## 4. Kit: `describeFailure`, `describeFailureForDiagnostic` (D3, D4)

- [ ] 4.1 `[client]` Красный тест (acp-client-kit «Сообщение исключения kit — текст CodeLab»; structured-logging «Текст CodeLab в описании сбоя для журнала», сценарий «Постоянный текст CodeLab в журнале release»). В `diagnostics_test.dart` и `workspace_failure_text_test.dart` исключение `_agentFailure` строится в новой форме (`'ACP request x failed'`, `cause: JsonRpcError`). Ожидается:
  - `describeFailure` даёт прежнюю строку `ACP request x failed: <маркер>` с маскированием;
  - `describeFailureForDiagnostic(ClientWorkspaceException('Connect an agent before creating a session.'), metadataOnly)` = `ClientWorkspaceException: Connect an agent before creating a session.`;
  - диагностика `createSession` без агента при `metadataOnly` несёт этот текст;
  - диагностика `session/load` с ответом-ошибкой несёт `ACP request session/load failed` и код, но не маркер.

  Сейчас красный: `describeFailure` берёт `message`, `ClientWorkspaceException` описывается классом.
- [ ] 4.2 `[client]` Реализация в `lib/src/diagnostics/diagnostics.dart`:
  - `describeFailure` — ветка `AcpClientApplicationException` берёт `userMessage`;
  - `describeFailureForDiagnostic` при `metadataOnly` описывает `ClientWorkspaceException` как `ClientWorkspaceException: <redactText(message)>`, остальное передаёт `describeFailureMetadata`;
  - doc-комментарий `ClientWorkspaceException` (`client_workspace_exception.dart`) — инвариант D2.

  Тесты 4.1 и остальные тесты пакета зелёные.

## 5. App: журнал сбоев с текстом CodeLab (D4)

- [ ] 5.1 `[desktop]` Тест (structured-logging «Текст CodeLab в описании сбоя для журнала», сценарий «Ответ-ошибка агента в журнале release»). В `shell_diagnostics_test.dart` `_wrapped()` строится в новой форме (`'ACP request session/new failed'`, `cause: _agentError()`). Ожидается:
  - `recordFailure('Failed to create session', _wrapped())` при `metadataOnly` пишет `Failed to create session: AcpClientApplicationException: ACP request session/new failed (cause: JSON-RPC error -32603 (Internal error))` без маркеров;
  - при `full` — с маркером `message` агента, как прежде;
  - `recordFailure` с `ClientWorkspaceException` при `metadataOnly` несёт её `message`.

  Тест красный, пока не сделаны 3.3 и 4.2, и зелёный после них без правки кода app. Если для зелёного теста нужна правка кода app, это расхождение с D7 и о нём надо сообщить.
- [ ] 5.2 `[desktop]` Тесты cubit-ов из PR #457 (`connection_cubit_test.dart`, `shell_cubit_characterization/harness.dart`, `fake_protocol_workspace.dart`) перевести на новую форму исключения там, где они его строят. Ожидания текста баннера и транскрипта не менять.

## 6. Документация

- [x] 6.1 `[docs]` `docs/architecture/observability.md`: новый §48б «stderr внешнего агента», правка §48а (текст CodeLab в описании сбоя, ссылка на этот change).
- [x] 6.2 `[docs]` `docs/architecture/error-handling.md`: §14 (инвариант `AcpTransportException.message`), §20 (текст собеседника — только в `cause`), §40 (`userMessage`, формат `describeFailureMetadata`).
- [ ] 6.3 `[docs]` `docs-writer`: сверить `apps/codelab_desktop/doc/operations.md` (абзац о журнале release из PR #457) и README `codelab_client_acp` и `codelab_client_core` с D1 и D4. Записать, что `application.log` несёт строки stderr внешнего агента и текст CodeLab о сбоях. Если в README описан `describeFailureMetadata` или `message` исключений, обновить.
- [ ] 6.4 `[docs]` После реализации сверить имена тестов в tasks.md с кодом (1.1, 1.2, 2.1). Переименованный тест — правка ссылки здесь, не теста.

## 7. Проверка затронутого (§21 `AGENTS.md`)

- [ ] 7.1 `[protocol]` `fvm dart format --set-exit-if-changed` изменённых файлов. В `codelab_acp_transports` — `fvm dart analyze` и `fvm dart test`.
- [ ] 7.2 `[client]` `fvm dart analyze` и `fvm dart test` в `codelab_client_acp` и `codelab_client_core`. Изменён публичный API `codelab_client_acp` (`userMessage`, значение `message`), поэтому ещё `fvm dart analyze` в `codelab_client_io`, `codelab_embedded`, `apps/codelab_cli`, `codelab_agent_acp` (контрактный тест) и тесты `apps/codelab_cli`. Скрипты Melos — `conformance:client`, `web-compile`, `test:e2e:cli:embedded`.
- [ ] 7.3 `[desktop]` `fvm flutter analyze` и `fvm flutter test` в `apps/codelab_desktop` (затронутые тесты: `shell_diagnostics_test.dart`, `connection_cubit_test.dart`, характеристики shell).
- [ ] 7.4 `[docs]` `openspec validate clarify-release-log-payload --strict`.
