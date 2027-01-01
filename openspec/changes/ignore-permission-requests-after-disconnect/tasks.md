Код меняется только в `packages/dart/codelab_client_acp`, тесты — ещё и в `packages/dart/codelab_client_core`. Сценарии — в `specs/approval-safety/spec.md` этого change. Порядок событий задаёт сам тест, `Future.delayed` с задержкой не используется. Обрыв создаётся через `emitEvent(AcpTransportEvent.failure(…))`: после `fail()` фейк не принимает входящие кадры. Коммиты — только по просьбе пользователя.

## 1. Красные тесты

- [x] 1.1 `[client]` Новый файл `codelab_client_acp/test/application/permission_request_after_disconnect_test.dart` на `FakeAcpTransport`, сценарии «Запрос сразу после обрыва, пока ход ещё не закрыт» (`emitEvent` и `emitInbound` подряд, без ожидания между ними), «Запрос после закрытия хода», «Неверные параметры после обрыва» и «Запрос после неудачного подключения». Проверить: одобрения и ответа нет, нет ошибок `application.permission`, записано одно `event_ignored` с `kind`, `reason`, поколением, `method` и `request_id`, без заголовка, аргументов и вариантов ответа. В первом сценарии ход — `failed`.
- [x] 1.2 `[client]` В том же файле контрольные тесты: без обрыва запрос создаёт одобрение; после переподключения работает сценарий «Запрос нового соединения с id отброшенного». `event_ignored` с `kind: permission_request` для этих запросов нет. Начальное состояние «отключено» без потерь уже покрывает `application_use_cases_test.dart`: там ядро работает без `connect`.
- [x] 1.3 `[client]` `codelab_client_acp/test/application/resumed_turn_test.dart`: сценарий «Прерванный ход не возобновляется».
- [x] 1.4 `[client]` `codelab_client_core/test/approvals/approvals_dropped_on_connection_change_test.dart`: обрыв и сразу за ним запрос в том же такте; сессия — `failed`, `pendingApprovals` пуст, карточки одобрения в транскрипте нет.
- [x] 1.5 `[client]` Проверить, что 1.1, 1.3 и 1.4 падают по ожидаемой причине (одобрение создано, ход возобновлён, отправлен `cancelled` или нет `event_ignored`), а 1.2 проходит.

Тест на настоящем транспорте не нужен. Порядок «обрыв, затем запрос» воспроизводит фейк, ложная диагностика возникает только при отправке, а её отсутствие видно по `sentMessages`. Доставку кадров после сбоя уже проверяет тест WebSocket в `fs_request_after_disconnect_test.dart`.

## 2. Исправление

- [x] 2.1 `[client]` `_handlePermissionRequest` в `acp_client_application.dart`: при `_isConnectionDead` записать `event_ignored` через `_logStaleEvent` с `kind: permission_request` и выйти до разбора параметров и до обращения к `_handledPermissionRequests`.
- [x] 2.2 `[client]` Обновить doc-комментарии `_isConnectionDead` и `_logStaleEvent`: они называют только `fs/*` и `terminal/*`.

## 3. Документация

- [x] 3.1 `[client]` (исполнитель — `docs-writer`) `packages/dart/codelab_client_acp`: в `README.md` («Одобрения»), `doc/02-connection-and-turns.md` («Одобрения») и `doc/execution-on-client.md` (раздел «Б») указать, что после обрыва запрос отбрасывается без ответа, а `cancelled` уходит только в живое соединение.
- [x] 3.2 `[client]` (исполнитель — `docs-writer`) `packages/dart/codelab_client_core/doc/08-approvals.md`, «Снятие при смене соединения»: запрос, пришедший после обрыва, в `pendingApprovals` не попадает.
- [x] 3.3 `[client]` `docs/architecture/observability.md` §20: добавить `permission_request` в описание `event_ignored`. `docs/architecture/session-lifecycle.md` §52: добавить правило о запросе после обрыва.

## 4. Проверки затронутого

- [x] 4.1 `[client]` `fvm dart format --output=none --set-exit-if-changed` для изменённых файлов; `fvm dart analyze` и `fvm dart test` в `packages/dart/codelab_client_acp` и `packages/dart/codelab_client_core`.
- [x] 4.2 `[client]` `melos run protocol-conformance`, `conformance:client`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent` и `web-compile` (корневой `AGENTS.md` §21: изменён клиентский ACP-слой, пакет web-безопасен).
- [x] 4.3 `[client]` `openspec validate ignore-permission-requests-after-disconnect --strict`.

## 5. Ревью

- [x] 5.1 `[client]` Ревью `architecture-reviewer` и `acp-safety-reviewer`; исправить замечания и повторить затронутые проверки.
