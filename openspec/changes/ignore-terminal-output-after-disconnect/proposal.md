## Why

Требование `acp-terminal-client` «Ответ на terminal-запрос только в соединение запроса» запрещает отвечать после обрыва соединения без смены поколения, но называет только `terminal/wait_for_exit`, `terminal/kill` и `terminal/release`. Остались два пути, где клиент отвечает в мёртвый транспорт:

- `terminal/output`, дошедший из очереди до обработчика после обрыва: клиент читает вывод процесса и пытается отправить ответ;
- `terminal/create`, запуск которого закончился ошибкой после обрыва: клиент пытается отправить ошибку.

Отправка не удаётся, и в диагностике появляется ложная ошибка отправки. Записи `event_ignored` об отброшенном ответе при этом нет.

## What Changes

- `terminal/output`, дошедший до обработчика после обрыва, отбрасывается до обращения к процессу, как `wait_for_exit`, `kill` и `release`.
- Ошибка `terminal/create`, случившаяся после обрыва, агенту не отправляется.
- В обоих случаях в журнал идёт одно событие `event_ignored` с `kind: terminal_response`, `reason: connection_lost`, `method` и `request_id`.
- Требование явно описывает уже действующее поведение `terminal/create` при обрыве: кадр из очереди отбрасывается до запуска (`kind: terminal_create_request`), а успешно, но поздно запущенный процесс завершается (`kind: terminal_create_result`). Код этих двух путей не меняется.

## Не входит

- Ответы на `fs/*` после обрыва.
- Поведение при смене поколения (Connect, Reconnect) и закрытии ядра.
- Поздний ответ на `terminal/create` на стороне агента: это change `handle-late-terminal-create`.
- Методы и поля ACP: формат сообщений не меняется.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `acp-terminal-client`: требование «Ответ на terminal-запрос только в соединение запроса» распространяется на `terminal/output` и `terminal/create` при обрыве без смены поколения.

## Impact

- Код: `packages/dart/codelab_client_acp/lib/src/application/terminal_request_handler.dart` и, для обязательного `lossEpoch` во внутренней отправке ответов, `acp_client_application.dart`. Используются уже существующие проверка потерянного соединения и счётчик потерь, новых сущностей нет, поэтому `design.md` не нужен.
- Документация: `packages/dart/codelab_client_acp/doc/03-agent-requests-fs-terminal.md`, `docs/architecture/observability.md`.
- Публичный API, зависимости пакетов и правила сторожа не меняются.
