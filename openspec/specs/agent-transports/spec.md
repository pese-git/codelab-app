## Purpose

Заменяемый транспортный слой, соединяющий CodeLab с процессом или endpoint'ом ACP-агента — общий порт transport, конкретные реализации stdio и WebSocket, встроенное описание stdio-агента `codelabAgentStdioProfile` (`codelab-agent serve --stdio`) для Dart-агента CodeLab, а также fake/test-двойники, используемые для проверки остального приложения без реального агента.
## Requirements
### Requirement: Общий порт transport
CodeLab SHALL предоставлять общую абстракцию transport для входящих сообщений, исходящей отправки, событий жизненного цикла, штатного завершения и типизированных ошибок. Порт общий для клиентской и агентской стороны: `inbound` несёт сообщения другой стороны соединения, `send` — сообщения этой стороны (design.md change `add-codelab-agent-binary`, D2).

#### Scenario: Transport заменяем
- **WHEN** core-логика отправляет или получает сообщения ACP
- **THEN** она работает через порт transport, а не через конкретные классы stdio/WebSocket

#### Scenario: Transport падает
- **WHEN** соединение transport падает
- **THEN** CodeLab отображает сбой в типизированное состояние transport и понятную пользователю диагностику

#### Scenario: Один порт у клиента и агента
- **WHEN** `AcpAgentServer` обслуживает соединение через серверный транспорт
- **THEN** он использует тот же интерфейс `AcpTransport`, что и клиент, а `inbound` отдаёт ему сообщения клиента

### Requirement: Stdio transport
CodeLab SHALL поддерживать локальных ACP-агентов через JSON-RPC 2.0 поверх stdio.

Закрытие stdio-транспорта клиентом SHALL следовать `docs/protocols/acp/protocol/16-Transports.md` («Close stdin, terminate subprocess») и быть ограниченным по времени (design.md change `add-client-process-shutdown-on-exit`, D3). Подпроцессом агента SHALL считаться процесс агента вместе с деревом его потомков (design.md change `add-client-process-tree-termination`, D3):
1. пока процесс агента жив, снять его потомков (`ProcessTree` пакета `codelab_process`, spec process-tree-termination «Завершение дерева дочерних процессов») со сроком утилиты снимка не больше 500 ms и не больше остатка срока ожидания из шага 3;
2. закрыть stdin процесса агента;
3. ждать его выхода не дольше `timeout` вызова `close` (по умолчанию 5 s), отсчитанного от начала закрытия; время снимка входит в этот срок;
4. не вышел — завершить дерево агента со снимком из шага 1: `SIGTERM` процессу агента и всем потомкам, через 2 s — `SIGKILL` выжившим (общий срок дерева);
5. вышел по EOF, а потомки из снимка ещё живы — завершить этих потомков тем же порядком: `SIGTERM`, 2 s, `SIGKILL`. Сам вышедший процесс агента сигналов SHALL NOT получать.

Потомок агента SHALL получать сигнал только после сверки пары (pid, время старта) по чтению таблицы процессов того же прохода (spec process-tree-termination; D7). Если снимок в шаге 1 не получен, утилита снимка SHALL NOT вызываться повторно в этом закрытии, и сигналы SHALL получать только процесс агента, если он не вышел (D5).

`close` SHALL завершаться не позже чем примерно через `timeout` + 2 s. Вызовы утилиты снимка после шага 3 SHALL в сумме добавлять к этому не больше 500 ms (бюджет операции завершения дерева, D4), то есть `close` SHALL завершаться не позже чем примерно через `timeout` + 2,5 s и при зависшей утилите. `close` SHALL NOT ждать выхода процессов без предела. Выход процесса при закрытии SHALL считаться штатным, а не сбоем транспорта.

Если завершение отправило сигналы процессу агента или потомкам либо снимок не получен (`snapshot: failed`), а транспорт создан с обратным вызовом `onTreeTerminated`, транспорт SHALL передать ему итог: число потомков в снимке, число получивших `SIGKILL` и статус снимка. Исключение из обратного вызова SHALL NOT мешать закрытию (D8). Composition root клиента SHALL записывать итог событием `stdio_agent_tree_terminated` без pid, команды, аргументов, `cwd` и окружения; при `snapshot: failed` — уровнем `warning`.

Повторный и параллельный `close` (design.md change `add-client-process-shutdown-on-exit`, D13):
- SHALL ждать то же закрытие и SHALL NOT повторно снимать дерево и слать сигналы;
- если закрытие ещё ждёт выхода после закрытия stdin, а предел повторного вызова истекает раньше, ожидание SHALL сокращаться до него;
- более поздний предел SHALL NOT продлевать ожидание; ожидание после `SIGTERM` (2 s) SHALL NOT сокращаться.

`close`, вызванный во время `start`, SHALL дождаться запуска процесса и закрыть запущенный процесс в том же порядке. `start` в этом случае SHALL завершаться ошибкой транспорта с кодом `closed` и SHALL NOT публиковать событий о подключении.

#### Scenario: Дочерний процесс запускается
- **WHEN** пользователь подключается через stdio
- **THEN** CodeLab запускает настроенную команду как дочерний процесс с настроенными args, cwd и env

#### Scenario: Потоки протокола и диагностики разделены
- **WHEN** дочерний процесс пишет в stdout и stderr
- **THEN** stdout разбирается как протокольный поток ACP, а stderr показывается как поток диагностики/логов

#### Scenario: Агент выходит по закрытию stdin
- **WHEN** клиент вызывает `close`, и агент без живых потомков завершается по EOF stdin до истечения `timeout`
- **THEN** сигналы не отправляются, обратный вызов `onTreeTerminated` не вызывается, транспорт переходит в `closed` без события сбоя

#### Scenario: Агент игнорирует EOF и SIGTERM
- **WHEN** клиент вызывает `close(timeout: 200 ms)` для агента, игнорирующего EOF stdin и `SIGTERM`
- **THEN** агент получает `SIGTERM`, через 2 s — `SIGKILL`, процесс завершён, `close` завершается не позже чем примерно через 3 s

#### Scenario: Внук агента игнорирует SIGTERM
- **WHEN** клиент вызывает `close(timeout: 200 ms)` для агента, который игнорирует EOF и запустил внука с `trap '' TERM`
- **THEN** агент и внук получают `SIGTERM`, через 2 s выжившие получают `SIGKILL`, ни агента, ни внука нет в таблице процессов, `close` завершается не позже чем примерно через 3 s

#### Scenario: Потомок переживает выход агента по EOF
- **WHEN** агент запустил в фоне внука, игнорирующего EOF и `SIGTERM`, и сам выходит по EOF stdin после `close`
- **THEN** вышедший агент сигналов не получает, внук получает `SIGTERM` и через 2 s `SIGKILL`, внука нет в таблице процессов, `close` завершается не позже чем примерно через `timeout` + 2 s, обратный вызов `onTreeTerminated` получает итог с числом потомков не меньше 1

#### Scenario: Повторное закрытие с меньшим пределом
- **WHEN** идёт `close(timeout: 5 s)` агента, игнорирующего EOF, и через 100 ms вызывается `close(timeout: 200 ms)`
- **THEN** оба вызова завершаются вместе, агент получает `SIGTERM` примерно через 300 ms после первого вызова, а не через 5 s, `SIGTERM` отправлен один раз

#### Scenario: Закрытие во время запуска
- **WHEN** `close` вызывается, пока `start` ещё запускает процесс агента
- **THEN** после запуска процесс получает закрытие stdin и при необходимости сигналы, процесс завершён, `start` завершается ошибкой с кодом `closed`, `close` завершается после завершения процесса

#### Scenario: Снимок потомков агента не получен
- **WHEN** клиент вызывает `close(timeout: 200 ms)` для агента, игнорирующего EOF и `SIGTERM`, а снимок таблицы процессов завершается отказом (шов `ProcessTree` транспорта, внутренний API)
- **THEN** утилита снимка вызывается один раз, агент получает `SIGTERM` и через 2 s `SIGKILL`, `close` завершается без исключения, обратный вызов `onTreeTerminated` получает итог с `snapshot: failed`

#### Scenario: Сбой обратного вызова не мешает закрытию
- **WHEN** обратный вызов `onTreeTerminated` бросает исключение при закрытии агента, игнорирующего EOF
- **THEN** процесс агента завершён, транспорт в `closed`, `close` завершается без исключения

### Requirement: Референсный профиль codelab-agent
CodeLab SHALL предоставлять встроенное описание stdio-агента `codelabAgentStdioProfile` (основной барель `codelab_acp_transports`) для Dart-агента CodeLab (задача 9.3; design.md change `switch-default-agent-to-dart`, D10). Значения описания:
- имя — `codelab-agent (stdio)`;
- команда — `codelab-agent`;
- аргументы — `serve --stdio`;
- env — `CODELAB_LOG_LEVEL=DEBUG`.

Описание SHALL быть единственным источником значений по умолчанию команды и аргументов stdio-черновика профиля подключения (`ProfileDraft`, `codelab_client_core`): «Command» — `codelab-agent`, «Arguments» — `serve --stdio`.

Описание НЕ SHALL сохраняться в `profiles.json` и НЕ SHALL показываться на странице «Connection» отдельной строкой. Профиль по умолчанию в app и CLI — встроенный агент (capability `app-settings` «Список профилей на странице «Connection»», capability `codelab-cli` «Профили подключения CLI»).

Ни встроенное описание, ни значение по умолчанию какого-либо черновика профиля НЕ SHALL содержать команду `codelab` с аргументом `serve`: после переключения команда `codelab` принадлежит терминальному клиенту.

#### Scenario: Описание указывает на Dart-агента
- **WHEN** код читает `codelabAgentStdioProfile`
- **THEN** имя — `codelab-agent (stdio)`, команда — `codelab-agent`, аргументы — `['serve', '--stdio']`, env — `{'CODELAB_LOG_LEVEL': 'DEBUG'}`, `cwd` не задан

#### Scenario: Описание подключается
- **WHEN** stdio-транспорт открывается с аргументами и env `codelabAgentStdioProfile`, а команда заменена запуском бинаря `apps/codelab_agent` из исходников (тест бинаря, сценарий `--llm-script`)
- **THEN** процесс агента принимает аргументы `serve --stdio`, и `initialize` ACP получает ответ `protocolVersion: 1`

#### Scenario: Черновик «Add profile» совпадает с описанием
- **WHEN** создаётся stdio-черновик `ProfileDraft` без явных значений команды и аргументов
- **THEN** его команда и аргументы равны команде и аргументам `codelabAgentStdioProfile`

#### Scenario: Нет умолчаний Python-агента
- **WHEN** проверяются `codelabAgentStdioProfile` и значения по умолчанию `ProfileDraft`
- **THEN** ни одно из них не содержит команду `codelab` с аргументом `serve`

### Requirement: WebSocket transport
CodeLab SHALL support remote ACP agents over WebSocket for MVP remote workflows, including user-initiated and automatic reconnect after disconnect.

`WebSocketAcpTransport` SHALL выполнять рукопожатие штатным `WebSocket.connect` из `dart:io`, без собственной реализации рукопожатия (design.md change `add-app-settings-shell`, D12, задача 3.3a). При отказе рукопожатия со статусом, отличным от 101, транспорт SHALL завершать открытие `AcpTransportException` с кодом `startFailed` и причиной `AcpWebSocketHandshakeRejected(statusCode)`, где `statusCode` берётся из типизированного поля `WebSocketException.httpStatusCode`. Текст `WebSocketException` НЕ SHALL разбираться. Если значение заголовка (например, токена) недопустимо для HTTP, ошибка открытия НЕ SHALL содержать это значение ни в тексте, ни в причине. Заголовок `Authorization` НЕ SHALL переноситься при редиректе на другой origin.

#### Scenario: Remote agent connects
- **WHEN** user configures a WebSocket endpoint and token/header if required
- **THEN** CodeLab opens the connection and performs ACP initialization over WebSocket

#### Scenario: WebSocket disconnects
- **WHEN** the WebSocket closes unexpectedly
- **THEN** CodeLab enters disconnected state and offers reconnect

#### Scenario: User reconnects a WebSocket transport
- **WHEN** user selects reconnect while the active transport is WebSocket
- **THEN** CodeLab opens a new WebSocket connection using the current endpoint/token configuration and performs ACP initialization, updating connection status and diagnostics on success or failure

#### Scenario: WebSocket reconnect fails
- **WHEN** a WebSocket reconnect attempt fails (network error, auth failure, or protocol mismatch)
- **THEN** CodeLab sets connection status to failed and records a user-readable diagnostic describing the failure, without leaving the UI in the connecting state indefinitely

#### Scenario: Отказ рукопожатия со статусом
- **WHEN** WebSocket-сервер на loopback отвечает на запрос обновления соединения статусом 401
- **THEN** открытие транспорта завершается `AcpTransportException(startFailed)` с причиной `AcpWebSocketHandshakeRejected` и `statusCode` 401

#### Scenario: Недопустимое значение заголовка
- **WHEN** транспорт открывается с токеном `sk-test-leak-0123456789\n`, содержащим перевод строки
- **THEN** открытие завершается `AcpTransportException(startFailed)`, а ни текст ошибки, ни её причина не содержат `sk-test-leak-0123456789`

#### Scenario: Редирект на другой origin
- **WHEN** сервер на loopback отвечает на рукопожатие с токеном редиректом на другой порт loopback
- **THEN** второй сервер не получает заголовок `Authorization`

### Requirement: Тестирование transport
CodeLab SHALL включать fake transport и интеграционные тесты для stdio и совместимости с codelab-agent.

#### Scenario: Fake transport управляет core-тестами
- **WHEN** запускаются тесты state machine ядра
- **THEN** fake transport может детерминированно эмитировать входящие сообщения и перехватывать исходящие

#### Scenario: Stdio-интеграция обрабатывает ошибки процесса
- **WHEN** codelab-agent завершается, эмитирует невалидный JSON или пишет диагностику в stderr
- **THEN** CodeLab фиксирует типизированные состояния и диагностику, не падая

### Requirement: Web-безопасный публичный барель transport
Основная точка входа `package:codelab_acp_transports/codelab_acp_transports.dart` SHALL экспортировать без транзитивного импорта `dart:io`:
- порт transport;
- классы конфигурации `StdioAcpTransportConfig`, `StdioAcpAgentProfile` и `WebSocketAcpTransportConfig`;
- пару транспортов в памяти `InProcessAcpLink` и `InProcessAcpTransport`.

Реализации `StdioAcpTransport` и `WebSocketAcpTransport` SHALL экспортироваться только из отдельной точки входа `package:codelab_acp_transports/io.dart`. Файлы основного бареля НЕ SHALL ссылаться на файлы IO-точки входа.

#### Scenario: Основной барель не тянет dart:io
- **WHEN** сторож архитектуры проверяет `packages/dart/codelab_acp_transports/lib/` по правилу web-безопасного пакета с исключением IO-точки входа
- **THEN** нарушений нет. `grep -rn "dart:io"` по `lib/codelab_acp_transports.dart`, `lib/src/transport_configs.dart` и `lib/src/in_process_acp_transport.dart` ничего не находит, а `web_safe_barrel_test.dart` не находит `dart:io`, достижимого из этих точек входа

#### Scenario: Пара в памяти доступна из основного бареля
- **WHEN** код импортирует только `package:codelab_acp_transports/codelab_acp_transports.dart`
- **THEN** ему доступны `InProcessAcpLink` и `InProcessAcpTransport`, и импорт `package:codelab_acp_transports/io.dart` для них не нужен

#### Scenario: Код создания транспорта импортирует io.dart
- **WHEN** composition root приложения создаёт `StdioAcpTransport` или `WebSocketAcpTransport`
- **THEN** он импортирует `package:codelab_acp_transports/io.dart`, а поведение подключения по stdio и WebSocket не меняется — интеграционные тесты stdio проходят

### Requirement: Серверные транспорты ACP
`package:codelab_acp_transports/io.dart` SHALL экспортировать серверные транспорты агента:
- `StdioServerAcpTransport` — stdin/stdout процесса (параметры потоков для тестов): одна строка UTF-8 — одно сообщение, длина строки не ограничена, запись сообщений не перемешивается, пустые строки пропускаются, EOF входа закрывает `inbound`;
- `WebSocketServerAcpTransport` — обёртка над принятым `WebSocket` из `dart:io`: один текстовый кадр — одно сообщение, закрытие сокета закрывает `inbound`.

Плохой сырой кадр транспорт SHALL обрабатывать сам и не закрывать соединение (ACP-4): неразбираемый JSON — ответ `-32700` с `id: null`; JSON не JSON-RPC 2.0 — `-32600` с `id` кадра, если он читается, иначе `null`; бинарный кадр WebSocket — `-32600`. О каждом таком кадре транспорт SHALL сообщать событием `diagnostic` уровня `warning`. Серверные транспорты НЕ SHALL экспортироваться из web-безопасного бареля.

#### Scenario: Мегабайтная строка
- **WHEN** во вход `StdioServerAcpTransport` записана одна строка с сообщением размером 2 МиБ
- **THEN** `inbound` отдаёт одно сообщение целиком

#### Scenario: Неразбираемый JSON
- **WHEN** во вход серверного транспорта приходит строка `{"jsonrpc": "2.0", "id": 1,`
- **THEN** транспорт отправляет `{"jsonrpc":"2.0","id":null,"error":{"code":-32700,…}}`, а следующий корректный запрос доходит до `inbound`

#### Scenario: Не JSON-RPC
- **WHEN** приходит `{"id": 7, "method": "initialize"}` без `jsonrpc`
- **THEN** транспорт отвечает `-32600` с `id: 7`, соединение живёт

#### Scenario: Порядок записи
- **WHEN** сервер отправляет 1 000 сообщений подряд без ожидания
- **THEN** выход содержит 1 000 строк в порядке отправки, каждая — целое сообщение

### Requirement: Пара транспортов в памяти
`package:codelab_acp_transports/codelab_acp_transports.dart` SHALL экспортировать `InProcessAcpLink` — пару соединённых концов `client` и `agent` типа `InProcessAcpTransport`, реализаций порта `AcpTransport`. Сообщение, отправленное в один конец, SHALL приходить в `inbound` другого объектом `JsonRpcMessage` без кодирования в текст (`agent-core-architecture` §13.11; design.md, D1). Концы создаются только парой: публичного конструктора у `InProcessAcpTransport` нет.

Доставка (design.md, D4):
- доставка SHALL быть асинхронной: обработчики получателя НЕ SHALL вызываться изнутри `send` отправителя;
- в одном направлении сообщения SHALL доставляться в порядке вызовов `send`;
- сообщение, пришедшее на конец, который ещё не запущен или у `inbound` которого ещё не было ни одного подписчика, SHALL буферизоваться и выдаваться по порядку, когда конец в `connected` и подписчик появился;
- буфер SHALL держаться только до первого подписчика: если у запущенного конца подписчик `inbound` уже был, а сейчас подписчиков нет, пришедшее сообщение SHALL выбрасываться; сообщения, накопленные в `idle` после того, как подписчик пришёл и отписался, SHALL выбрасываться при `start()`, и подписавшийся позже его НЕ SHALL получать. Подписчик, появившийся при живом подписчике, SHALL получать только сообщения, пришедшие после его подписки;
- `send` на конце не в `connected` SHALL бросать `AcpTransportException` с кодом `sendFailed`; `start()` на конце в `closing`, `closed` или `failed` — с кодом `closed`.

Копирование (design.md, D3):
- `send` SHALL делать глубокую копию дерева JSON в `params`, `result` и `error.data`; получатель SHALL получать неизменяемые `Map` и `List`;
- значение вне JSON — объект не из `null`/`bool`/`String`/конечного `num`/`List`/`Map`, ключ `Map` не строкой, `NaN`, `±Infinity` — SHALL давать `AcpTransportException` с кодом `sendFailed` на отправляющей стороне. Сообщение при этом НЕ SHALL доставляться, а состояние конца НЕ SHALL меняться;
- любая другая ошибка при копировании — включая `Error`, например `StackOverflowError` на цикле в `params` или исключение из итератора пользовательского `Map`, — SHALL давать тот же `AcpTransportException` с кодом `sendFailed` с теми же гарантиями: сообщение не доставляется, состояние не меняется;
- текст исключения копирования SHALL быть общим для всех причин; он, `cause` и диагностика НЕ SHALL содержать значение из сообщения или текст исходной ошибки.

Закрытие (design.md, D4):
- `close()` SHALL переводить конец через `closing` в `closed` с событиями `stateChanged`, закрывать его `events` и `inbound`; повторный `close()` SHALL ничего не делать;
- второй конец, если он не в `closing`, `closed` или `failed`, SHALL получить событие `failure` с кодом `disconnected`, перейти в `failed` и закрыть `inbound` после сообщений, отправленных до `close()`;
- невыданные сообщения второго конца — он не запущен или у его `inbound` ещё не было подписчика — SHALL выбрасываться при закрытии первого конца. Если выброшено хотя бы одно сообщение, второй конец SHALL до события `failure` писать в свои `events` одну диагностику уровня `warning` с числом выброшенных сообщений; диагностика НЕ SHALL содержать методы, id и содержимое сообщений. `events` широковещательный: диагностику получают подписчики `events` в момент закрытия первого конца, в том числе подписанные до `start()`;
- сообщение, доставка которого приходится на конец, закрытый своим владельцем, SHALL выбрасываться без исключения у отправителя и без диагностики.

#### Scenario: Порядок 1000 сообщений
- **WHEN** оба конца запущены, у `agent.inbound` есть подписчик, а `client` отправляет 1000 запросов с id `1…1000` подряд без ожидания доставки
- **THEN** `agent.inbound` отдаёт ровно 1000 сообщений с id `1…1000` в порядке отправки

#### Scenario: Доставка не реентерабельна
- **WHEN** подписчик `agent.inbound` записывает факт получения, а тест проверяет запись сразу после `await client.send(...)` и до следующей микрозадачи
- **THEN** запись пуста, а после `pumpEventQueue()` содержит сообщение

#### Scenario: Сообщение до start() получателя
- **WHEN** `agent` запущен, `client` ещё в `idle` и подписан на `inbound`, `agent` отправляет запрос
- **THEN** до `client.start()` подписчик ничего не получает, после `client.start()` получает запрос

#### Scenario: Сообщение до первого подписчика
- **WHEN** оба конца запущены, у `agent.inbound` нет подписчика, `client` отправляет два запроса, затем на `agent.inbound` подписываются
- **THEN** подписчик получает оба запроса в порядке отправки

#### Scenario: После отписки сообщения не буферизуются
- **WHEN** оба конца запущены, на `agent.inbound` подписываются и отписываются, затем `client` отправляет запрос, затем на `agent.inbound` подписываются снова
- **THEN** новый подписчик ничего не получает; следующий запрос `client` он получает

#### Scenario: Поздний подписчик при живом подписчике
- **WHEN** оба конца запущены, первый подписчик `agent.inbound` получил запрос `1`, затем подписывается второй, и `client` отправляет запрос `2`
- **THEN** первый подписчик получает `1` и `2`, второй — только `2`

#### Scenario: Изменение Map после send не видно получателю
- **WHEN** `client` отправляет запрос с `params` `{"prompt": [{"type": "text", "text": "hi"}]}`, а после `send` отправитель очищает вложенный список и добавляет ключ во внешний `Map`
- **THEN** получатель видит исходное `{"prompt": [{"type": "text", "text": "hi"}]}`, а попытка изменить полученные `params` бросает `UnsupportedError`

#### Scenario: Копия error.data
- **WHEN** `agent` отправляет ответ с `error` `{code: -32603, message: "x", data: {"codelab": {"reason": "r"}}}`, а после `send` отправитель меняет вложенный `Map`
- **THEN** получатель видит `data` `{"codelab": {"reason": "r"}}`, и `data` неизменяемо

#### Scenario: DateTime в params
- **WHEN** `client` отправляет запрос с `params` `{"at": DateTime.utc(2026)}`
- **THEN** `send` бросает `AcpTransportException` с кодом `sendFailed`, текст которого не содержит `2026`; получатель ничего не получает; `client.state` остаётся `connected`, и следующий корректный запрос доставляется

#### Scenario: Ключ не строкой и нечисловой double
- **WHEN** `client` отправляет `params` `{1: "x"}`, затем `{"v": double.nan}`, затем `{"v": double.infinity}`
- **THEN** каждый `send` бросает `AcpTransportException` с кодом `sendFailed`, получатель ничего не получает

#### Scenario: Ошибка итератора при копировании
- **WHEN** `client` отправляет `params` — `Map`, чей итератор `entries` бросает `StateError` с текстом `secret-42`
- **THEN** `send` бросает `AcpTransportException` с кодом `sendFailed` и тем же текстом, что при `DateTime` в `params`; текст не содержит `secret-42`, `cause` равен `null`; получатель ничего не получает, `client.state` остаётся `connected`

#### Scenario: send до start и после close
- **WHEN** `client.send` вызывается до `client.start()`, затем после `client.close()`
- **THEN** оба вызова бросают `AcpTransportException` с кодом `sendFailed`

#### Scenario: Закрытие одного конца
- **WHEN** оба конца запущены, и `client.close()` завершился
- **THEN** `client.state` — `closed`; `agent.events` содержит `failure` с кодом `disconnected` и `stateChanged(failed)`; `agent.state` — `failed`; поток `agent.inbound` завершён (done); `agent.send` бросает `AcpTransportException` с кодом `sendFailed`

#### Scenario: Сообщения до close доставляются до отсоединения
- **WHEN** `agent` отправляет три уведомления и сразу, не дожидаясь доставки, вызывает `close()`
- **THEN** подписчик `client.inbound` получает все три уведомления до события done, затем `client.state` — `failed`

#### Scenario: Повторный close идемпотентен
- **WHEN** `client.close()` вызывается дважды
- **THEN** второй вызов завершается без исключения и без новых событий; `agent.events` содержит ровно одно событие `failure`

#### Scenario: События состояний
- **WHEN** подписчик `client.events` наблюдает `client.start()`, затем `client.close()`
- **THEN** он получает `stateChanged` с состояниями `connecting`, `connected`, `closing`, `closed` в этом порядке

#### Scenario: Закрытие конца в failed и start после закрытия
- **WHEN** `client` закрыт, `agent` в `failed`, затем вызываются `agent.close()` и `agent.start()`
- **THEN** `agent.close()` переводит его в `closed`, а `agent.start()` бросает `AcpTransportException` с кодом `closed`

#### Scenario: Невыданный буфер при закрытии второго конца
- **WHEN** на `client.events` подписан наблюдатель, `client` либо запущен без подписчика `inbound`, либо ещё в `idle`; `agent` запущен, отправляет два уведомления с текстом `secret-42` в `params` и сразу вызывает `close()`
- **THEN** наблюдатель `client.events` получает ровно одну `diagnostic` уровня `warning`, текст которой содержит число `2` и не содержит `secret-42` и имён методов, затем `failure` с кодом `disconnected` и `stateChanged(failed)`; подписка на `client.inbound` получает done без сообщений

#### Scenario: Доставка на закрытый конец
- **WHEN** наблюдатель подписан на `agent.events`, `client` отправляет запрос, а `agent.close()` вызывается до доставки
- **THEN** `client.send` завершается без исключения, запрос никому не доставлен, наблюдатель `agent.events` не получает `diagnostic`

### Requirement: Ошибка запуска stdio transport без аргументов
Если дочерний процесс не запускается, `StdioAcpTransport.start()` SHALL отдавать наружу — и брошенным исключением, и полем `cause` ошибки `AcpTransportException(startFailed)` в событии `AcpTransportFailure` — `ProcessException` без аргументов команды: `executable`, `message` и `errorCode` исходной ошибки сохраняются, `arguments` пусты (design.md change `redact-cli-stdio-profile-args`, D8). Аргументы могут нести секрет, а `ProcessException.toString()` печатает их строкой `Command: <executable> <arguments>`, и этот текст попадает в журналы и вывод клиентов. Тип ошибки и `errorCode` SHALL оставаться прежними: по ним клиенты могут классифицировать сбой без разбора текста (design.md change `remove-test-connection`, D2). Ошибки запуска другого типа SHALL передаваться без изменений.

#### Scenario: Аргументы не попадают в ошибку запуска
- **WHEN** `StdioAcpTransport` с командой `/nonexistent/agent` и аргументами `--api-key`, `sk-test-leak-0123456789`, `sk-test-leak-0123456789` вызывает `start()`
- **THEN** `start()` бросает `ProcessException` с `executable` `/nonexistent/agent`, пустыми `arguments`, тем же `errorCode` и `message`, что у ошибки ОС; событие `AcpTransportFailure` несёт `AcpTransportException` с кодом `startFailed` и той же ошибкой в `cause`; `toString()` обеих не содержит `sk-test-leak-0123456789` и `--api-key`

