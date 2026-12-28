Код меняется только в `packages/dart/codelab_client_acp`. Сценарии — в `specs/acp-terminal-client/spec.md` этого change, требование «Ответ на terminal-запрос только в соединение запроса». Коммиты — только по просьбе пользователя.

## 1. Красные тесты

- [x] 1.1 `[client]` `test/application/terminal_response_after_disconnect_test.dart`, сценарий «Запрос из очереди после обрыва соединения» для `terminal/output`: ответа и диагностики ошибки отправки нет, вывод процесса не читается, записано одно `event_ignored` с `kind: terminal_response`, `reason: connection_lost`, `method` и `request_id`. Обрыв, пока строится ответ: ответ не отправляется. Контрольные тесты: без обрыва и после переподключения ответ уходит.
- [x] 1.2 `[client]` `test/application/terminal_late_create_after_disconnect_test.dart`, сценарий «Запуск terminal/create закончился ошибкой после обрыва соединения» для `TerminalStartFailure` и для неожиданной ошибки раннера: те же проверки. Контрольный тест: без обрыва ошибка уходит агенту.
- [x] 1.3 `[client]` Проверить, что тесты 1.1 и 1.2 на обрыв падают по ожидаемой причине, а контрольные проходят. В том же файле тестов `terminal/create` проверить `kind` в уже существующих тестах обрыва: `terminal_create_request` для кадра из очереди и `terminal_create_result` для позднего успешного старта (если проверки нет — добавить; эти тесты зелёные сразу, код веток не меняется).

## 2. Исправление (`lib/src/application/terminal_request_handler.dart`)

- [x] 2.1 `[client]` `handleOutput`: при потерянном соединении отбросить запрос до обращения к раннеру и процессу, как в `handleWaitForExit`; в ответ и ошибки передавать `lossEpoch`.
- [x] 2.2 `[client]` `handleCreate`: передавать `lossEpoch` в отправку ответа и ошибок. Ветки `terminal_create_request` и `terminal_create_result` не менять.
- [x] 2.3 `[client]` Обновить doc-комментарии на русском, в том числе перечни методов у `_isStaleOperationResponse` в `acp_client_application.dart`.
- [x] 2.4 `[client]` Сделать `lossEpoch` обязательным в `TerminalRequestHost` и `_sendOperationResponse`, чтобы пропуск был ошибкой компиляции.

## 3. Документация

- [x] 3.1 `[client]` (исполнитель — `docs-writer`) `packages/dart/codelab_client_acp/doc/03-agent-requests-fs-terminal.md`: в пунктах о гонках `terminal/create` и об ответе старому соединению описать `terminal/output`, ошибку запуска после обрыва и значения `kind`; обновить строку о `terminal_response_after_disconnect_test.dart` в таблице тестов.
- [x] 3.2 `[client]` `docs/architecture/observability.md`: добавить `reason: connection_lost` и `kind: terminal_create_request` в описание `event_ignored`.

## 4. Проверки затронутого

- [x] 4.1 `[client]` `fvm dart format --output=none --set-exit-if-changed` для изменённых файлов; `fvm dart analyze` и `fvm dart test` в `packages/dart/codelab_client_acp`.
- [x] 4.2 `[client]` `melos run protocol-conformance`, `conformance:client`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded` и `test:e2e:cli:dart-agent` (корневой `AGENTS.md` §21: изменён клиентский ACP-слой).
- [x] 4.3 `[client]` `openspec validate ignore-terminal-output-after-disconnect --strict`.

## 5. Ревью

- [x] 5.1 `[client]` Ревью `architecture-reviewer` и `acp-safety-reviewer`; исправить замечания и повторить затронутые проверки.
