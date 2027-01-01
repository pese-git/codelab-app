Порядок: сначала `codelab_acp_transports`, затем `codelab_client_acp`. Сливаются вместе: очередь без исправления ответов сделает второй ответ достижимым на stdio. Решения `D1`–`D8` — в `design.md`. Порядок событий в тестах задают `Completer`-ы и `failNextSend`; `Future.delayed` допустим только в тестах с настоящим процессом: сроки `close` и ожидание файла, в который пишет агент. Коммиты — только по просьбе пользователя; красные тесты коммитятся отдельно.

## 1. Очередь записи: красные тесты (`packages/dart/codelab_acp_transports`)

- [x] 1.1 `[protocol]` Новый `test/io/stdio_acp_transport_send_test.dart` на настоящих процессах (POSIX, `@TestOn('!windows')`): сценарии «Несколько отправок в одном такте» (`/bin/cat` возвращает строки в `inbound`), «Сообщение не кодируется», «Агент вышел посреди очереди», «Агент закрыл stdin и продолжает работать».
- [x] 1.2 `[protocol]` В том же файле: выход агента, stdin которого держит его внук; все `send` завершаются `sendFailed`, событие `failure` приходит раньше их ошибок. Тело каждого теста идёт в `runZonedGuarded`: необработанных ошибок нет.
- [x] 1.3 `[protocol]` `test/io/stdio_acp_transport_send_test.dart`: сценарии `close` во время отправки «Закрытие во время записи», «Закрытие при агенте, который не читает stdin», «Повторное закрытие сокращает ожидание записи».
- [x] 1.4 `[protocol]` Проверить, что тесты падают по ожидаемой причине: `Bad state: StreamSink is bound to a stream`, ложный успех второго `send`, нет EOF или висящий `send`. Прежние тесты `close` проходят.

## 2. Очередь записи: код

- [x] 2.1 `[protocol]` `StdioAcpTransport.send`: очередь с одним пишущим циклом, первое сообщение пишется в вызове `send` (D1); запоминание ошибки stdin (D2).
- [x] 2.2 `[protocol]` `_fail` отклоняет очередь после публикации события (D2).
- [x] 2.3 `[protocol]` `_close`: сразу отклонить не начатое, ждать начатую запись до `_eofDeadline`, затем закрыть stdin (D3). Цикл ожидания срока из `_waitForProcessExit` использовать и здесь, а не копировать.
- [x] 2.4 `[protocol]` Doc-комментарии `send`, `close` и класса.

## 3. Ответы на разрешения и отмена: красные тесты (`packages/dart/codelab_client_acp`)

- [x] 3.1 `[client]` `_GatedTransport` из `permission_request_handler_test.dart` вынести в общий файл `test/application/gated_transport.dart`. Нужны задержка отдельной отправки и её завершение ошибкой.
- [x] 3.2 `[client]` `permission_request_handler_test.dart`: пять сценариев требования «Один ответ на запрос разрешения». «Повтор после сбоя отправки» расширяет существующий тест случаем задержанной отправки.
- [x] 3.3 `[client]` Новый `test/application/cancel_turn_in_flight_test.dart`: восемь сценариев требования «Отмена хода, пока сообщения отправляются». В «Отмена, пока отправляется решение» — два порядка: `selected` завершается раньше и позже `session/cancel`.
- [x] 3.4 `[client]` Там же: обрыв без замены и `dispose` во время отправки решения и отмены; все вызовы завершаются, необработанных ошибок нет.
- [x] 3.5 `[client]` Новый `test/application/stdio_concurrent_sends_test.dart` на `StdioAcpTransport` с процессом-агентом: пять `fs/read_text_file` одним куском — пять ответов; `respondToPermission` и `cancelTurn` в одном такте — агент получил `selected` и `session/cancel` в этом порядке.
- [x] 3.6 `[client]` Проверить, что 3.2–3.4 падают по ожидаемой причине (второй ответ, расхождение статуса, лишняя ошибка отмены), а контрольные случаи «Повтор после сбоя отправки» и «Решения по разным запросам» проходят. 3.5 красный без раздела 2 и зелёный с ним: зафиксировать красный прогон до слияния разделов.

## 4. Ответы на разрешения и отмена: код

- [x] 4.1 `[client]` `PermissionRequestHandler`: резерв в `respond`, снятие резерва, сброс в `forgetRequests`, ожидание начатых решений хода (D5, D8).
- [x] 4.2 `[client]` `AcpClientApplication.cancelTurn`: регистрация отмены до первого `await`, порядок шагов, сверка id хода, повторный вызов (D6, D7). `PermissionRequestHost` получает проверку «отмена этого хода началась».
- [x] 4.3 `[client]` Проверка поколения после сбоя отправки в `respond` и `cancelTurn` (D8).
- [x] 4.4 `[client]` Doc-комментарии `PermissionRequestHandler`, `respond`, `answer`, `cancelTurn`.

## 5. Документация

- [x] 5.1 `[protocol]` (исполнитель — `docs-writer`) `packages/dart/codelab_acp_transports/doc/01-design.md`: запись через очередь, коды `sendFailed` и `closed`, порядок `close`; `doc/02-extending-and-troubleshooting.md` и `doc/00-getting-started.md`: новый тест и случай `sendFailed` после закрытия stdin агентом.
- [x] 5.2 `[client]` (исполнитель — `docs-writer`) `packages/dart/codelab_client_acp`: `doc/02-connection-and-turns.md` («Отмена», «Одобрения»), `doc/execution-on-client.md` (псевдокод `respond` и `cancelTurn`; строка о `sendFailed` для `terminal/wait_for_exit` больше не верна), `doc/04-testing-extending-troubleshooting.md` («permission request is not pending»).
- [x] 5.3 `[client]` (исполнитель — `docs-writer`) `packages/dart/codelab_client_core/doc/08-approvals.md` и `doc/16-troubleshooting.md`: решение отклоняется и во время отправки другого решения или отмены хода.
- [x] 5.4 `[agent]` (исполнитель — `docs-writer`) `packages/dart/codelab_agent_core/doc/algorithms/execution-sides.md`: пример 4 и строка «Граничных случаев» о `sendFailed`. Пример заново не снят: прокладки, которой его снимали, в репозитории нет; рядом с ним указано, что кадры сняты на прежнем коде.
- [x] 5.5 `[client]` `docs/architecture/permissions.md` §32 (решение во время отмены), `concurrency.md` (очередь записи stdio в описании `StdioAcpTransport`), `acp-boundary.md` и `streaming.md` §26 (порядок `cancelTurn`).

## 6. Проверки затронутого

- [x] 6.1 `[protocol]` `fvm dart format --output=none --set-exit-if-changed` для изменённых файлов; `fvm dart analyze` и `fvm dart test` в `packages/dart/codelab_acp_transports`.
- [x] 6.2 `[client]` То же в `packages/dart/codelab_client_acp`; тесты `packages/dart/codelab_client_core`, тесты CLI и app про одобрения и отмену: меняется исход второго решения.
- [x] 6.3 `[client]` `melos run protocol-conformance`, `conformance:client`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`.
- [x] 6.4 `[client]` `openspec validate serialize-client-sends-and-permission-answers --strict`.

## 7. Ревью

- [x] 7.1 `[client]` Ревью `architecture-reviewer` и `acp-safety-reviewer`; исправить замечания и повторить затронутые проверки.
