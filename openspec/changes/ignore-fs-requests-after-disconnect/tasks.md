Код меняется только в `packages/dart/codelab_client_acp`. Сценарии — в `specs/acp-fs-client/spec.md` этого change, требование «Запрос и ответ fs/* только в пределах соединения запроса». Порядок событий в тестах задают `Completer`-ы, `Future.delayed` не используется. Коммиты — только по просьбе пользователя.

## 1. Красные тесты

- [x] 1.1 `[client]` Новый файл `test/application/fs_request_after_disconnect_test.dart` на `FakeAcpTransport`, сценарии «Запись после обрыва соединения», «Чтение после обрыва соединения» «Запрос с неверными параметрами после обрыва соединения» и «Запрос после неудачного подключения»: порт не вызван, ответа нет, нет ошибок `application.protocol` и `application.fs`, записано одно `event_ignored` с `kind: fs_request`, `reason: connection_lost`, поколением, `method` и `request_id`, без пути и содержимого. Обрыв создаётся через `emitEvent(AcpTransportEvent.failure(…))`, как в `terminal_response_after_disconnect_test.dart`: после `fail()` фейк не принимает входящие кадры.
- [x] 1.2 `[client]` В том же файле контрольные тесты для чтения и записи: без обрыва и после переподключения (сценарий «Запрос нового соединения после обрыва») порт вызван, ответ ушёл, `event_ignored` нет; в начальном состоянии «отключено» без единой потери запрос не отбрасывается.
- [x] 1.3 `[client]` В том же файле один тест на настоящем `WebSocketAcpTransport` с локальным `HttpServer` на `127.0.0.1:0`, сценарий «Запрос после кадра с нарушением протокола»: сервер отвечает на `initialize` и `session/new`, затем шлёт подряд кадр не в формате JSON и `fs/write_text_file`. Порядок кадров гарантирует один сокет. Тест ждёт доставки кадра клиенту через `transport.inbound`, поэтому без исправления падает на проверке, а не по таймауту. Он же проверяет, что нет ложной диагностики `application.protocol`: на фейке из 1.1 отправка после обрыва удаётся, и ошибка не появилась бы. Тест на stdio не нужен: он запускает процесс, а проверяет тот же путь.
- [x] 1.4 `[client]` `test/fs_access_test.dart`: в существующие тесты об обрыве, новом соединении и `dispose` во время операции добавить случай «обрыв, затем новое соединение» и проверку одного `event_ignored` с `kind: fs_response` и нужным `reason` (сценарии «Обрыв во время операции» и «Замена соединения или закрытие ядра во время операции»). Эти проверки зелёные сразу: код пути не меняется.
- [x] 1.5 `[client]` Проверить, что тесты 1.1 и 1.3 падают по ожидаемой причине (порт вызван или нет `event_ignored`), а 1.2 и 1.4 проходят.

## 2. Исправление (`lib/src/application/`)

- [x] 2.1 `[client]` Перенести `isConnectionDead` и `logStaleEvent` из `TerminalRequestHost` в `ClientRequestHost`; `_isTerminalConnectionDead` в `acp_client_application.dart` переименовать в `_isConnectionDead`. Поведение `terminal/*` не меняется.
- [x] 2.2 `[client]` `FsRequestHandler.handleRead` и `handleWrite`: при потерянном соединении записать `event_ignored` с `kind: fs_request` и выйти до проверки порта и разбора параметров.
- [x] 2.3 `[client]` Обновить doc-комментарии на русском: `ClientRequestHost`, `TerminalRequestHost`, `FsRequestHandler`, `_isConnectionDead`, `_logStaleEvent` и ссылки `[TerminalRequestHost.isConnectionDead]`.

## 3. Документация

- [x] 3.1 `[client]` (исполнитель — `docs-writer`) `packages/dart/codelab_client_acp/doc/03-agent-requests-fs-terminal.md`: описать запрос `fs/*` после обрыва, ответ только в соединение запроса и значения `kind` (`fs_request` — файл не тронут, `fs_response` — операция уже началась); обновить таблицу тестов.
- [x] 3.2 `[client]` `docs/architecture/observability.md` §20: добавить `fs_request` и `fs_response` в описание `event_ignored`.

## 4. Проверки затронутого

- [x] 4.1 `[client]` `fvm dart format --output=none --set-exit-if-changed` для изменённых файлов; `fvm dart analyze` и `fvm dart test` в `packages/dart/codelab_client_acp`.
- [x] 4.2 `[client]` `melos run protocol-conformance`, `conformance:client`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent` и `web-compile` (корневой `AGENTS.md` §21: изменён клиентский ACP-слой, пакет web-безопасен).
- [x] 4.3 `[client]` `openspec validate ignore-fs-requests-after-disconnect --strict`.

## 5. Ревью

- [x] 5.1 `[client]` Ревью `architecture-reviewer` и `acp-safety-reviewer`; исправить замечания и повторить затронутые проверки.
