## Context

Как сейчас. Проверено по ветке `feature/agent-error-text-metadata-only` (PR #457, 905a8655) 2026-11-30.

**stderr внешнего агента**
- `StdioAcpTransport._handleStderrLine` (`packages/dart/codelab_acp_transports/lib/src/io/stdio_acp_transport.dart`) отправляет каждую непустую строку stderr событием `AcpTransportEvent.diagnostic(message: line, severity: info, source: 'stderr')`. После `close` (`_isClosed`) строки не публикуются. Серверные транспорты (`stdio_server_acp_transport.dart`, `websocket_server_acp_transport.dart`) и `InProcessAcpTransport` тоже шлют `diagnostic`, но со своим `source`. stderr чужого процесса читает только клиентский stdio.
- `AcpClientApplication._bindTransport` подписывается на `events` с поколением соединения. Событие прежнего поколения отбрасывается с отладочной записью `event_ignored` (`_logStaleEvent('transport_event', …)`) и в диагностику не попадает. Тестом это сейчас не закреплено: `transport_event` в тестах `codelab_client_acp` не встречается.
- `_handleTransportEvent` → `_recordDiagnostic(message: line, source: 'stderr', component: transport)`. Сначала `_recordDiagnostic` маскирует `message` через `SecretRedactor.redactText` при любой политике. Затем запись идёт в кольцевой буфер `diagnostics` (500) и в журнал (`_logDiagnosticEntry`, категория `application`, уровень `info`). Политика payload на неё не влияет. Маскирование и `component=transport` проверяет `structured_logging_test.dart` («masks secrets in structured log output», «tags transport diagnostics with component=transport»), но без явной политики: там действует `metadataOnly` по умолчанию.
- Где строки видны пользователю:
  - desktop — встроенный журнал (`LogBuffer`, вид Log панели Protocol и полноэкранный просмотр) и в release `application.log`, а в debug консоль;
  - CLI — stderr терминала, только с `--verbose`. Без него логгер молчит, и строки stderr внешнего агента пользователь CLI не видит;
  - `ShellDiagnostics` app и `WorkspaceDiagnostic` kit строки stderr не получают.
- При сбое старта или выходе процесса `_handleProcessExit` даёт `AcpTransportException(disconnected, 'Stdio ACP agent exited unexpectedly with code N.')`. Баннер соединения показывает этот текст, а объяснение агента осталось в журнале строками stderr перед ним.
- Эталонный профиль `codelabAgentStdioProfile` передаёт `CODELAB_LOG_LEVEL=DEBUG` (`transport_configs.dart`): «чтобы stderr внешнего агента в диагностике app был подробным».
- ACP: «The agent MAY write UTF-8 strings to its standard error (`stderr`) for logging purposes. Clients MAY capture, forward, or ignore this logging» (`docs/protocols/acp/protocol/16-Transports.md`). Spec `agent-transports` «Stdio transport», сценарий «Потоки протокола и диагностики разделены»: «stderr показывается как поток диагностики/логов».

**Текст в `message` исключений.** Поиск по `lib/` пакетов `codelab_client_acp`, `codelab_client_core`, `codelab_client_io`, `codelab_acp_transports` и по `lib/` приложений: все конструкции `AcpClientApplicationException(`, `ClientWorkspaceException(`, `AcpTransportException(` и `StateTransitionException(` и интерполяции в их `message`.
- **Единственное место с текстом агента** — `_completePendingRequest`: `AcpClientApplicationException('ACP request ${pending.method} failed: ${agentError.message}', cause: agentError)`.
- Остальные интерполяции — метаданные CodeLab:
  - `method` и тип результата: `ACP response for $method decoded to …`, `Failed to send ACP request $method.`;
  - таймаут (`AcpRequestTimeoutException`);
  - код выхода процесса (`Stdio ACP agent exited unexpectedly with code $exitCode.`);
  - имя заголовка (`Invalid header value for $key.`), сторона и постоянный текст (`In-process $_side transport $text.`);
  - id сессии (`Unknown session ${id.value}.`, `Session ${id.value} is detached …`).
- Транспорты кладут текст собеседника только в `cause`:
  - `Agent wrote invalid ACP JSON-RPC to stdout.` и `… to WebSocket.` с `cause: JsonRpcProtocolException`;
  - `Failed to read ACP stdout stream.` с `cause: error`.
- Передача `message` от исключения к исключению:
  - `AcpConnectionLostException(error.message)` получает `message` транспортной ошибки — по инварианту это текст CodeLab;
  - `ClientWorkspaceException(error.message)` в `apps/codelab_desktop/lib/app/embedded_transport_resolver.dart` получает `EmbeddedAgentConfigException.message`. Это перечень `ConfigIssue` и подсказка с путём `$home/config.yaml`. Текст строит CodeLab (`codelab_agent_io`), исходных фрагментов YAML в нём нет: `yaml_reader.dart` берёт только `message` исключения разбора.
- `server_frames.dart` (`'unparsable JSON: ${error.message}'`) строит `data` ответа-ошибки **сервера** агента, а не исключение клиента. Это вне инварианта.
- Читатели `message` ради текста агента:
  - `describeFailure` (`codelab_client_core/lib/src/diagnostics/diagnostics.dart`);
  - `_mapApplicationFailure` (`use_cases.dart`, поле `AcpClientApplicationFailure.message`);
  - `_promptFailureOf`, ветка без `JsonRpcError`.

  Заметка хода в транскрипте собирается из `redactText(error.toString())` в `sendPrompt`. `PromptFailure` при причине `JsonRpcError` строится из `cause` (`PromptFailure.fromJsonRpcError`) и от `message` не зависит.
- Тесты, которые строят исключение в прежней форме (`message` с текстом агента): `agent_error_text_test.dart`, `workspace_failure_text_test.dart`, `diagnostics_test.dart`, `shell_diagnostics_test.dart`. `application_use_cases_test.dart` проверяет текст диагностики `ACP request session/prompt failed: agent rejected prompt` при политике `full`.

**Снимок рабочего пространства.** `WorkspaceRestorer` пишет `'Failed to read workspace snapshot: ${_host.diagnosticFailureText(error)}'`. В desktop хранилище снимка — `SharedPreferencesWorkspaceSnapshotStore` (`apps/codelab_desktop/lib/core/platform/`) на Flutter-плагине. Его ошибки — исключения плагина, а не `FileSystemException`. В `codelab_client_io` реализации `WorkspaceSnapshotStore` нет, и CLI снимок не ведёт.

## Goals / Non-Goals

**Goals:**
- Статус stderr внешнего агента записан явно (spec, `observability.md`) и закреплён тестами.
- Журнал release при `metadataOnly` несёт текст CodeLab о сбое и не несёт текста агента.
- Инвариант «`message` — текст CodeLab, текст собеседника — в `cause`» записан в spec и `error-handling.md` и проверяется тестами.
- Текст для пользователя не меняется побайтно.

**Non-Goals:**
- Буфер и показ хвоста stderr (D1, альтернатива (а)).
- Изменение ACP, агентской стороны, эталонного профиля stdio.
- Типизированный сбой хранилища снимка (D6).

## Decisions

### D1. stderr внешнего агента — канал диагностики агента, а не payload протокола

Решение пользователя 2026-11-30, вариант (б).

`AcpTransportDiagnostic(source: 'stderr')` — журнал **агента**, который он сам решил отдать клиенту по каналу, отведённому для этого ACP. Это не данные протокола между клиентом и агентом. Правила:
- строка stderr пишется в диагностику ядра клиента и в журнал при **любой** `ProtocolPayloadPolicy`. `full` и `metadataOnly` различаются только для payload протокола: кадров, `protocol_message`, текста ответа-ошибки агента;
- строка **всегда** проходит `SecretRedactor.redactText` до буфера `diagnostics` и до журнала. Маскирование одно, в `_recordDiagnostic`;
- уровень записи `info` и `component=transport`, как сейчас;
- строки прежнего поколения соединения в диагностику не попадают. Фильтр поколения в `_bindTransport` уже стоит, этот change закрепляет его тестом (§9 `AGENTS.md`). Транспорт после `close` строк не публикует;
- **за содержимое stderr отвечает агент.** CodeLab не разбирает строки и не решает, что в них данные пользователя. Остаточный риск: агент с отладочным журналом может писать в stderr промпты, пути и фрагменты файлов. В release-сборке desktop они окажутся в `application.log`. Риск принят решением пользователя и описан в `observability.md` §48б.

Код уже работает так, поэтому кодовых задач по stderr нет. Задачи — тесты-характеристики (tasks.md, 1.x): запись при `metadataOnly` и при `full` с маскированием токена, отсечение строки прежнего поколения.

Альтернативы:
- **(а) при `metadataOnly` писать в журнал только размер и счётчик строк, последние N строк держать в ограниченном буфере в памяти и показывать пользователю при сбое старта или выходе процесса.** Отклонено решением пользователя 2026-11-30. Причины по фактам кода:
  - stderr — единственное место, где внешний агент объясняет сбой старта: нет ключа, нет конфигурации, упал рантайм. Код выхода в `AcpTransportException` причину не называет. Без текста запуск внешнего агента в release перестаёт быть диагностируемым (§16 `AGENTS.md`);
  - смысла данных вариант не меняет. Хвост, показанный в баннере, — те же строки агента, только в состоянии UI, а не в журнале;
  - нужен новый механизм: владелец буфера (ядро клиента или kit), очистка при переподключении по поколению, новое поле состояния соединения для хвоста, показ в desktop и CLI. Это три пакета ради правила, которое ACP оставляет клиенту (`MAY capture, forward, or ignore`);
  - журнал release нужен для разбора после факта, а хвост в памяти теряется с процессом. Сбой, о котором пользователь сообщит позже, разобрать будет нечем.
- **(в) не писать stderr в журнал release вовсе.** Отклонено по той же причине, что (а): запуск внешнего агента становится недиагностируемым.
- **Гибрид: (б) в журнал плюс хвост stderr в баннере сбоя старта.** Не входит в change. Это UX-улучшение показа, а не правило данных; если понадобится, его можно сделать отдельным change, и (б) ему не мешает.

### D2. Инвариант: `message` исключений клиента — только текст CodeLab, текст собеседника — только в `cause`

Классы: `AcpClientApplicationException` и все подклассы, `ClientWorkspaceException`, `AcpTransportException`, `StateTransitionException`. Это тот же набор, который `describeFailure` уже читает по полю `message`.

`message` ДОЛЖЕН быть постоянным шаблоном CodeLab. Шаблон МОЖЕТ подставлять метаданные, которые CodeLab знает сам:
- имя метода ACP, id запроса и сессии;
- тип результата, таймаут, код выхода процесса, имя заголовка;
- текст, который построил другой код CodeLab по тому же инварианту: `message` другого исключения из набора, `EmbeddedAgentConfigException.message`.

В `message` НЕ ДОЛЖНЫ попадать:
- `JsonRpcError.message` и `data` агента;
- строки stderr;
- фрагменты кадров, `toString()` и `message` исключений разбора (`JsonRpcProtocolException`, `FormatException`), ОС (`SocketException`, `FileSystemException`, `ProcessException`) и плагинов.

Всё это кладётся в `cause`.

Почему именно так: по полю `message` журнал при `metadataOnly` может писать текст CodeLab, не разбирая строку (D4). Различать безопасные шаблоны по содержимому строки нельзя: это и было причиной правила D3 `redesign-protocol-pane`. Инвариант по полю делает различение структурным.

Инвариант не ослабляет D3 `redesign-protocol-pane`: текст агента в журнале при `metadataOnly` по-прежнему не появляется, просто теперь он живёт только в `cause`.

Альтернативы:
- **отдельное поле `logMessage` рядом с `message`** — отклонено: два текста на исключение, и каждый новый конструктор должен помнить про оба;
- **подкласс `AcpAgentErrorException` с полями `method` и `error`** — отклонено: шаблон `AcpClientApplicationException(cause: JsonRpcError)` уже используют `_promptFailureOf`, `jsonRpcErrorCodeOf`, `token_rejection.dart` и `describeFailureMetadata`. Подкласс добавил бы тип ради одного конструктора, а инвариант всё равно нужен для остальных (§13 `AGENTS.md`).

### D3. Текст для пользователя — одним правилом `userMessage`

`AcpClientApplicationException` получает публичный геттер:

```dart
String get userMessage => switch (cause) {
  JsonRpcError(message: final agentText) => '$message: $agentText',
  _ => message,
};
```

Если `cause` — `JsonRpcError`, геттер возвращает `'<message>: <cause.message>'`, иначе `message`. `_completePendingRequest` строит `message` = `ACP request <method> failed` без двоеточия, поэтому `userMessage` даёт ровно прежнюю строку `ACP request <method> failed: <текст агента>`.

Через `userMessage` работают:
- `toString()` — `AcpClientApplicationException: <userMessage>`. На нём построены заметка хода (`sendPrompt`, `redactText(error.toString())`) и `full`-ветка `_causeDetail`;
- `describeFailure` (`codelab_client_core`) — ветка `AcpClientApplicationException` берёт `userMessage`, остальные классы по-прежнему `message`;
- `_mapApplicationFailure` (`use_cases.dart`) — `AcpClientApplicationFailure.*(message: error.userMessage)`;
- `_promptFailureOf`, ветка без `JsonRpcError` — `message` и `userMessage` там совпадают, правка не нужна.

Маскирование не меняется: `describeFailure` и `sendPrompt` уже применяют `SecretRedactor.redactText` к собранному тексту. Остальным классам набора `userMessage` не нужен: текста собеседника в их `message` нет, а `cause` пользователю не показывается (`error-handling.md` §20).

Альтернативы:
- **собирать текст в `describeFailure`, `toString()` и `_mapApplicationFailure` по отдельности** — отклонено: три копии правила, и расхождение сразу меняет текст для пользователя;
- **оставить текст агента в `message` и ввести поле `codelabMessage`** — отклонено: инвариант перевернулся бы, и любой новый читатель `message` в журнале снова получил бы текст агента.

### D4. Формат описания сбоя для журнала при `metadataOnly`

`describeFailureMetadata(Object error)` (`codelab_client_acp`) — новое правило:
- `JsonRpcError` → `JSON-RPC error <code> (<имя>)`, у незнакомого кода — `JSON-RPC error <code>`. Без изменений;
- `AcpClientApplicationException` (с подклассами), `AcpTransportException`, `StateTransitionException` → `<класс>: <redactText(message)>`;
  - у `AcpTransportException` после класса стоит код: `AcpTransportException(<code.name>): <message>`;
  - если у исключения есть `cause`, добавляется ` (cause: <описание причины>)`. Описание причины — то же правило на **один** уровень, а у причины, которая сама из набора, — без её `cause`. Так нет рекурсии по цепочке и нет текста ОС;
- прочее → `runtimeType`. Без изменений.

Примеры:
- `AcpClientApplicationException: ACP request session/prompt failed (cause: JSON-RPC error -32603 (Internal error))`;
- `AcpRequestTimeoutException: ACP request session/new timed out after 60000 ms.`;
- `AcpClientApplicationException: Failed to connect ACP transport. (cause: AcpTransportException(startFailed): Failed to connect WebSocket ACP agent.)`;
- `AcpTransportException(protocolViolation): Agent wrote invalid ACP JSON-RPC to stdout. (cause: JsonRpcProtocolException)`.

`describeFailureForDiagnostic(error, policy)` (`codelab_client_core`) при `metadataOnly` сначала обрабатывает `ClientWorkspaceException` → `ClientWorkspaceException: <redactText(message)>` (`cause` у класса нет), а остальное отдаёт `describeFailureMetadata`. `codelab_client_acp` не знает типов kit: направление зависимостей `core → acp` сохраняется.

`redactText` на `message` остаётся. Шаблон CodeLab может подставить значение, похожее на секрет, например имя заголовка `Authorization`. Маскирование дёшево и уже применяется к каждой записи в `_recordDiagnostic` и `ShellDiagnostics.record`.

Что меняется в записях:
- `_completePendingRequest`: текст диагностики при `metadataOnly` (`ACP request <method> failed: <describeFailureMetadata(agentError)>`) **не меняется**, в его аргументе `JsonRpcError`;
- `ClientWorkspace`, `WorkspaceRestorer`, `ShellDiagnostics.recordFailure` (`connection_cubit`, `sessions_cubit`): после префикса CodeLab теперь идёт `message` исключения CodeLab, а не одно имя класса;
- `attempt_superseded` (`error_class`, `error_code`) и `_causeDetail` (класс при `metadataOnly`) не меняются: это поля причины, а не описание сбоя.

Альтернативы:
- **писать только `message` без класса** — отклонено: класс отличает таймаут от отказа транспорта и уже стоит в журнале PR #457;
- **рекурсивно по всей цепочке `cause`** — отклонено: длина записи не ограничена, а нижние уровни — это исключения ОС, у которых и так пишется только класс.

### D5. Проверка инварианта — поведенческие тесты с маркером, без правила сторожа

Тесты (tasks.md, 2.x–4.x):
- **ядро клиента** (`codelab_client_acp`, новый файл `exception_message_invariant_test.dart`):
  - агент отвечает ошибкой с маркерами `AGENT_MESSAGE_MARKER` в `error.message` и `AGENT_DATA_MARKER` в `error.data` на `session/new`, `session/load`, `session/prompt` и `session/set_config_option`;
  - у пойманного исключения маркеров нет в `message`;
  - `userMessage` и `toString()` содержат `AGENT_MESSAGE_MARKER`, `userMessage` равен прежней строке `ACP request <method> failed: AGENT_MESSAGE_MARKER`;
  - заметка хода (`PromptTurn.failureMessage`) и `PromptFailure.message` совпадают с прежними значениями;
  - при `metadataOnly` ни один маркер не встречается в `client.diagnostics` и в записях журнала;
- **kit** (`codelab_client_core`): `describeFailure` по исключению из ответа-ошибки даёт прежний текст с маркером. `describeFailureForDiagnostic(…, metadataOnly)` даёт текст CodeLab без маркера; у `ClientWorkspaceException` — с её `message`;
- **транспорты** (`codelab_acp_transports`, характеристика): stdio-агент пишет в stdout невалидный JSON с маркером, в stderr строку с маркером и завершается. WebSocket-сервер шлёт кадр с маркером. Маркер не встречается в `message` ни одного `AcpTransportException` из событий `failure` и брошенных исключений;
- **app** (`apps/codelab_desktop`): `ShellDiagnostics.recordFailure` при `metadataOnly` пишет текст CodeLab и не пишет маркер.

Почему не правило сторожа. Сторож `codelab_architecture_tests` — сканер строк на `RegExp` без `package:analyzer` (`host_assembly.dart`, `ui_literals.dart`; allowlist зависимостей пакета: `lints`, `path`, `test`). Правило «нет интерполяции `JsonRpcError.message` в конструкторе исключения» на строках ненадёжно по трём причинам:
- аргумент `message` занимает несколько строк, а текст агента может прийти через локальную переменную;
- `AcpConnectionLostException(error.message)` и `ClientWorkspaceException(error.message)` законно передают текст CodeLab. Отличить их от `agentError.message` можно только по типу, то есть нужен анализатор;
- зависимость `analyzer` в пакете сторожа ради одного правила непропорциональна (§13 `AGENTS.md`).

Поведенческий тест проверяет то, что важно: маркер агента не доходит до `message` и журнала. Он ловит и косвенные пути.

Альтернативы:
- **правило сторожа на `RegExp`** — отклонено, причины выше;
- **правило сторожа на `package:analyzer`** — отклонено: новая зависимость сторожа и разбор AST ради одного места в коде;
- **только ревью** — отклонено: инвариант безопасности без автоматической проверки ломается молча.

### D6. `WorkspaceRestorer` — без типизированного сбоя хранилища

Задача брифа — «ошибки файловой системы у `WorkspaceRestorer` при `metadataOnly` теряют код ошибки ОС». По коду файловой системы на этом пути нет:
- desktop хранит снимок в `shared_preferences` (`SharedPreferencesWorkspaceSnapshotStore`), и ошибки там — исключения плагина;
- в `codelab_client_io` реализации `WorkspaceSnapshotStore` нет;
- CLI снимок не ведёт.

Сбои `session/load` и `session/new` при восстановлении — исключения из набора D2, и после D4 их текст CodeLab попадает в журнал. Исключение плагина при `metadataOnly` по-прежнему даёт только класс.

Решение: типизированный сбой хранилища (`SnapshotStoreFailure` с кодом) и порт с кодом ошибки не вводятся. Сейчас нет ни одной реализации, которая дала бы код, а один класс ради гипотетического файлового хранилища — абстракция на вырост (§13 `AGENTS.md`). Если снимок переедет в файл `codelab_client_io` (по образцу `recent_projects.json`), типизированный сбой с `FileSystemException.osError.errorCode` в `cause` и постоянным `message` по инварианту D2 войдёт в тот change.

Альтернативы:
- **`SnapshotStoreException(code, message)` в `codelab_client_core`, адаптер desktop переводит исключения плагина** — отклонено: у плагина нет стабильных кодов, кроме `PlatformException.code`, а пользы для диагностики снимка мало;
- **порт `WorkspaceSnapshotStore` возвращает `Either` с кодом** — отклонено: смена публичного порта ради одной записи журнала.

### D7. Пакеты, слои, сторож, граф

- `codelab_acp_transports` (`acp_transports`) — только тесты;
- `codelab_client_acp` (`client_acp`) — application: `AcpClientApplicationException.userMessage`, `_completePendingRequest`, `use_cases.dart`, `failure_metadata.dart`;
- `codelab_client_core` (`client_core`) — `diagnostics.dart` (`describeFailure`, `describeFailureForDiagnostic`);
- `apps/codelab_desktop` — только тесты.

Направление зависимостей прежнее: `codelab_client_core → codelab_client_acp → codelab_acp_transports`. Новых зависимостей и пакетов нет. Правило сторожа в `rules.dart` не нужно (D5), граф пакетов в `README.md` не меняется. Web-безопасность: правки в web-безопасных пакетах без `dart:io` — `web-compile` в проверках затронутого.

## Risks / Trade-offs

- **Агент пишет данные пользователя в stderr** (D1). Агент с отладочным журналом может выводить промпты, пути и вывод команд, а в release-сборке desktop они окажутся в `application.log`. → Принято решением пользователя; `observability.md` §48б называет ответственность агента. `SecretRedactor` снимает токены и ключи. Эталонный профиль передаёт `CODELAB_LOG_LEVEL=DEBUG` своему агенту, поэтому сначала стоит проверить, что пишет журнал `codelab-agent` на уровне `debug` (Open Questions, Q1).
- **Смена значения `message` у исключения с ответом-ошибкой агента** (D3). Внешний потребитель `codelab_client_acp`, читавший `message` ради текста агента, его потеряет. → В monorepo таких читателей нет, кроме исправляемых (Context). `userMessage` — публичная замена, описанная в doc-комментарии и `error-handling.md` §40.
- **Новый конструктор нарушит инвариант** (D2), а тест с маркером проверяет только перечисленные запросы. → Единственный путь ответа-ошибки агента — `_completePendingRequest`, и через него идут все запросы. Тест транспортов покрывает входящий кадр и stderr. Инвариант записан в spec, `error-handling.md` и doc-комментарии классов, ревью безопасности сверяет его по чек-листу.
- **Пути конфигурации в журнале release** (`EmbeddedAgentConfigException.message` → `ClientWorkspaceException`). → Это текст CodeLab о локальной конфигурации без фрагментов YAML, а путь `$CODELAB_HOME/config.yaml` уже стоит в других записях журнала. Принимается как текст CodeLab.
- **Длина записи журнала растёт** на `message` и одну причину. → Шаблоны короткие, рекурсии нет (D4).

## Migration Plan

Данных для переноса нет. После обновления записи о сбоях в журнале release снова несут текст CodeLab. Текст для пользователя прежний.

## Open Questions

- **Q1.** Оставлять ли `CODELAB_LOG_LEVEL=DEBUG` в эталонном профиле stdio (`codelabAgentStdioProfile`) теперь, когда stderr в release явно идёт в `application.log`? Это требование `agent-transports` «Референсный профиль codelab-agent», и этот change его не меняет. Рекомендация: проверить события `codelab-agent` уровня `debug` на данные пользователя. Если они там есть, отдельным change понизить уровень профиля до `info` в release. Решение за пользователем.
