## Why

После обрыва соединения клиент всё ещё выполняет запросы агента `fs/*`, если кадр дошёл до обработчика до переподключения. `fs/write_text_file` записывает файл по запросу из соединения, которого уже нет; ответ отправить некуда, и в диагностике появляется ложная ошибка отправки (`application.protocol`).

Воспроизведено на настоящих транспортах:

- stdio и WebSocket после кадра не в формате JSON (`protocolViolation`) переводят соединение в `ClientConnectionFailed`, но продолжают доставлять следующие кадры;
- stdio доставляет кадры и тогда, когда агент вышел, а его дочерний процесс держит stdout.

Для `fs/read_text_file` вывод сделан по коду: путь обработки тот же, отдельно чтение не воспроизводилось.

У `terminal/*` такая проверка уже есть. Ответ на операцию `fs/*`, начатую до обрыва, клиент тоже уже не отправляет, но в спецификации `acp-fs-client` это не описано.

## What Changes

- `fs/read_text_file` и `fs/write_text_file`, дошедшие до обработчика после обрыва без переподключения, отбрасываются до разбора параметров и обращения к файлам. Ответа и диагностики ошибки отправки нет, в журнал идёт одно событие `event_ignored` с `kind: fs_request` и `reason: connection_lost`.
- Спецификация описывает уже действующее правило: ответ на `fs/*` отправляется только в соединение запроса, начатая операция не прерывается, а её неотправленный ответ виден в журнале как `event_ignored` с `kind: fs_response`. Код этого пути не меняется.

## Решения

- **Отдельный `kind: fs_request` для отброшенного запроса.** Он отличает невыполненный запрос от `fs_response`, где операция уже началась и файл мог измениться. Для записи это главный вопрос при разборе журнала. Так же устроен `terminal/create` (`terminal_create_request` и `terminal_create_result`). Альтернатива — общий `fs_response`, как `terminal_response` у `terminal/output` и `terminal/kill`, — отклонена: по журналу нельзя было бы понять, обращался ли клиент к файлу.
- **Проверка в обработчике, общая с терминалами.** `isConnectionDead` и `logStaleEvent` переносятся из `TerminalRequestHost` в `ClientRequestHost`: `FsRequestHandler` нужны оба. Альтернатива — отбрасывать все кадры в `_bindTransport` после обрыва — отклонена: она изменила бы обработку ответов, уведомлений и `session/request_permission`.
- **Начатая запись не прерывается.** У порта `TextFileWriter` нет отмены, а прерванная запись могла бы оставить файл неполным.

Других решений нет, поэтому `design.md` не нужен.

## Не входит

- Прекращение чтения потока транспортом после сбоя.
- `session/request_permission` после обрыва.
- `FsNotFoundFailure` при записи и тексты ошибок `fs/*`.
- Запрос, доставленный до обрыва: например, агент прислал его и сразу вышел. Он обрабатывается как обычно.
- Поведение `terminal/*`, методы и поля ACP.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `acp-fs-client`: новое требование «Запрос и ответ fs/* только в пределах соединения запроса».

## Impact

- Код: `packages/dart/codelab_client_acp/lib/src/application/` — `fs_request_handler.dart`, `client_request_host.dart`, `terminal_request_handler.dart` (только объявления интерфейса и ссылки на них), `acp_client_application.dart` (нейтральное имя вместо `_isTerminalConnectionDead`).
- Документация: `packages/dart/codelab_client_acp/doc/03-agent-requests-fs-terminal.md`, `doc/04-testing-extending-troubleshooting.md` того же пакета (подключение в `fs_access_test.dart`), `docs/architecture/observability.md`.
- Публичный API, зависимости пакетов и правила сторожа не меняются: интерфейсы внутренние, баррель их не экспортирует.
