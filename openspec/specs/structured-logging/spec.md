## Purpose

Структурное логирование CodeLab на `structured_log`: единая Logger-абстракция вместо `print`/`debugPrint`, correlation-идентификаторы, маскирование секретов, ownership логирования по слоям, ограниченная история diagnostic-событий и protocol tracing, выключенный по умолчанию в release. Подробности — `docs/architecture/observability.md`.

## Requirements

### Requirement: Logger-абстракция вместо print/debugPrint
CodeLab SHALL писать значимые lifecycle- и diagnostic-события production-кода через порт `Logger` клиента (`codelab_client_acp`) или агента (`codelab_agent_core`), а не через `print`. Адаптер клиента на `structured_log` — `StructuredLogLogger`. Запись SHALL быть structured-событием: имя события в поле `event`, компонент-источник в поле `component` (требование «Логирование по слоям согласно ownership»), корреляция (требование «Correlation-идентификаторы на значимых событиях») и поля контекста события. Вызов `print` в коде пакетов и приложений SHALL отклоняться статическим анализом (правило `avoid_print` в `analysis_options.yaml`).

Выбор адаптера и sinks, внедрение логгера и имена полей — `docs/architecture/observability.md` §7, §33, §34, §61.

#### Scenario: Смена состояния соединения — structured-запись
- **WHEN** `AcpClientApplication` переходит в состояние готовности после переподключения
- **THEN** журнал получает запись с `event` `connection_state_changed`, полями `from` и `to` (имена состояний), `component` `client` и `connection_generation` (`structured_logging_test.dart`, «reconnect logs the current connection_generation»)

#### Scenario: print в рабочем коде
- **WHEN** файл `lib/` пакета или приложения вызывает `print`
- **THEN** `fvm dart analyze` сообщает `avoid_print`

### Requirement: Correlation-идентификаторы на значимых событиях
CodeLab SHALL включать в structured-события стабильные correlation-идентификаторы — `session_id`, `request_id`, `connection_generation`, а где применимо `tool_call_id` — переиспользуя уже существующие в приложении значения (session-scoping, `AcpClientApplication.generation`, request/tool-call identifiers), не создавая параллельной схемы идентификаторов.

#### Scenario: Reconnect логируется с connection_generation
- **WHEN** CodeLab выполняет reconnect транспорта
- **THEN** structured-событие reconnect содержит `connection_generation`, значение которого совпадает с текущим `AcpClientApplication.generation` после реконнекта

#### Scenario: Stale-событие логируется с correlation исходного запроса
- **WHEN** приходит событие, относящееся к операции из предыдущего `connection_generation`
- **THEN** CodeLab логирует его как проигнорированное (`reason=stale_generation` или эквивалент) вместе с `connection_generation` этого устаревшего события, не применяя его к текущему state

### Requirement: Маскирование секретов в structured-выводе
CodeLab SHALL маскировать секреты в каждом structured-событии клиента до того, как оно попадёт в любой sink: процессор `secretRedactionProcessor` в настройке `configureCodeLabLogging` применяет `SecretRedactor` к тексту события и полям контекста. Правила распознавания секретов задаёт одно требование — approval-safety «Редактирование секретов»; отдельного набора правил для журнала SHALL NOT быть.

#### Scenario: Секрет в context-поле маскируется
- **WHEN** структурное событие содержит в context-поле значение с ключом, распознаваемым как секрет (например, `token`, `password`, `api_key`)
- **THEN** значение этого поля в итоговом structured-выводе заменено на `<redacted>`

#### Scenario: Секрет внутри свободного текста сообщения маскируется
- **WHEN** транспорт сообщает диагностику с текстом `Authorization: Bearer transport-token`
- **THEN** поле `event` записи журнала — `Authorization: Bearer <redacted>`, как и текст `DiagnosticEntry` этого события (`structured_logging_test.dart`, «masks secrets in structured log output»)

### Requirement: Логирование по слоям согласно ownership
CodeLab SHALL помечать structured-события клиента компонентом-источником в поле `component`. `codelab_acp_protocol` и `codelab_acp_transports` сами не журналируют: протокол сообщает об ошибках исключениями, транспорт — событиями `AcpTransportEvent`. Запись о них SHALL писать `AcpClientApplication` с `component` `protocol` (ошибки разбора и отправки сообщений) или `transport` (диагностика и сбои транспорта, устаревшие события старого поколения); собственные события протокольного клиента — с `component` `client`. Логгеры app получают `component` в composition root (`observability.md` §3).

#### Scenario: Transport diagnostic-событие помечено своим компонентом
- **WHEN** транспорт эмитит `AcpTransportEvent.diagnostic` из stderr агента
- **THEN** запись журнала несёт `component` `transport` и `category` `application` (`structured_logging_test.dart`, «tags transport diagnostics with component=transport»)

#### Scenario: Сбой отправки запроса помечен компонентом protocol
- **WHEN** отправка `session/new` падает с `AcpTransportException`
- **THEN** запись журнала уровня `error` с `event` `Failed to send ACP request session/new.` несёт `component` `protocol` (`structured_logging_test.dart`, «tags protocol send failures with component=protocol»)

### Requirement: Ограниченная (bounded) история diagnostic-событий
CodeLab SHALL хранить in-memory историю diagnostic-событий протокольного клиента только в одном ограниченном буфере — `AcpClientApplication.diagnostics` на 500 записей `DiagnosticEntry`; при превышении вытесняются самые старые записи. Снимок сессии `AcpSession` диагностику SHALL NOT нести: запись диагностики SHALL NOT менять снимки сессий и SHALL NOT публиковать `sessionChanges`. Поток `AcpClientApplication.diagnosticChanges` публикует каждую запись для хостов, но в app и CLI подписчиков у него нет: до пользователя диагностика протокольного клиента доходит через журнал (окно журнала desktop, `--verbose` CLI). `ClientWorkspace.diagnostics` — отдельный поток `WorkspaceDiagnostic` ядра клиента, записи `DiagnosticEntry` он не пересылает. Structured-вывод в журнал от предела SHALL NOT зависеть: каждое событие пишется в журнал.

#### Scenario: Превышение лимита вытесняет старые записи
- **WHEN** транспорт эмитит 520 диагностик подряд
- **THEN** `AcpClientApplication.diagnostics` содержит 500 записей от `diag-20` до `diag-519`, а журнал получил все 520 событий (`structured_logging_test.dart`, «bounds in-memory diagnostics while structured output stays complete»)

#### Scenario: Диагностика не меняет снимок сессии
- **WHEN** при открытой сессии транспорт эмитит диагностику
- **THEN** запись есть в `AcpClientApplication.diagnostics`, снимок `AcpSession` этой сессии не меняется, а `sessionChanges` не публикует ни одного события (`structured_logging_test.dart`, «diagnostics do not change the session snapshot»)

### Requirement: Protocol tracing выключен по умолчанию в release
CodeLab SHALL держать полный ACP payload tracing выключенным по умолчанию в release-сборке и SHALL включать его только явным debug/developer-действием, не автоматически при возникновении ошибки.

Полнота payload SHALL определяться политикой payload ядра клиента, которую задаёт хост (acp-protocol-client «Кадры ACP клиента»; design.md change `redesign-protocol-pane`, D3): desktop — `full` только в debug-сборке, CLI — `full` только с `--verbose`, по умолчанию — `metadataOnly`. При `metadataOnly` запись `protocol_message` SHALL нести направление, вид, метод, id, размер и корреляцию (`session_id`, `connection_generation`), но не `payload` — в любом sink, включая встроенный журнал app и файл `protocol.log`. Включение файла `protocol.log` SHALL оставаться отдельным явным действием и SHALL NOT менять политику payload. Это же правило SHALL действовать на диагностику ядра в ветках ошибок декодирования и обработки сообщений (сбой декодирования ответа или запроса, пропуск неподдерживаемого `sessionUpdate`): при `metadataOnly` такие записи SHALL нести только метаданные (метод, id, сессию, размер, класс ошибки) и SHALL NOT нести сырые `params`, `result` или `payload` (решение пользователя 2026-11-23). Текст ответа-ошибки агента (`error.message` и `error.data`) — тоже payload: при `metadataOnly` диагностика ядра клиента (`DiagnosticEntry`), диагностика kit (`WorkspaceDiagnostic`) и записи журнала app о сбое SHALL нести только метод, id, сессию, код ошибки, стандартное имя кода, класс ошибки и постоянный текст CodeLab и SHALL NOT нести `error.message`, `error.data` или текст исключения, в которое они вложены; текст для пользователя (сообщение хода в транскрипте, баннер соединения, вывод CLI) SHALL сохранять текст агента после маскирования секретов при любой политике (design.md change `redesign-protocol-pane`, D3, «Текст ошибки агента»). Поле `cause` записи журнала SHALL нести только причину диагностики, а вложенная причина — отдельный ключ `inner_cause`; ни одно значение SHALL NOT перекрываться. Режим Trace кадров (acp-protocol-client «Кадры ACP клиента») SHALL NOT менять запись `protocol_message`: полные payload в режиме Trace есть только в буфере кадров, а не в журнале и не в файле (design.md change `redesign-protocol-pane`, D17).

#### Scenario: Release-сборка не пишет полный payload по умолчанию
- **WHEN** CodeLab работает как release-сборка без явно включённого protocol tracing
- **THEN** structured-события lifecycle не содержат полного сырого ACP payload — только method/type, ids, размер и outcome

#### Scenario: Встроенный журнал release-сборки без payload
- **WHEN** release-сборка app отправляет `session/prompt` с текстом промпта
- **THEN** запись `protocol_message` во встроенном журнале (вид `Log` панели Protocol и полноэкранный просмотр) содержит `direction`, `method` `session/prompt`, `request_id` и `size`, но не содержит `payload` и текста промпта

#### Scenario: Явное включение раскрывает полный payload
- **WHEN** хост работает с политикой payload `full` (debug-сборка app или CLI с `--verbose`)
- **THEN** CodeLab включает в protocol-trace structured-события (отдельный канал полного трейсинга, помеченный как `protocol`) полный ACP payload после маскирования секретов

#### Scenario: Trace не пишет payload в журнал
- **WHEN** release-сборка app с включённым Trace отправляет `session/prompt`
- **THEN** кадр в панели Protocol несёт payload, а запись `protocol_message` во встроенном журнале и в `protocol.log` — нет

#### Scenario: Неподдерживаемый sessionUpdate в release
- **WHEN** release-сборка с политикой `metadataOnly` получает `session/update` с незнакомым значением `sessionUpdate` и пропускает его
- **THEN** запись журнала о пропуске несёт метод, `sessionUpdate`, `session_id` и размер, но не `payload` уведомления

#### Scenario: Сбой декодирования ответа в release
- **WHEN** release-сборка с политикой `metadataOnly` получает ответ, `result` которого не декодируется в ожидаемый тип
- **THEN** диагностика и запись журнала о сбое несут метод, `request_id`, размер и класс ошибки, но не `result` и не `params`

#### Scenario: Ошибка агента в release
- **WHEN** хост с политикой `metadataOnly` получает ответ-ошибку `-32603` на `session/prompt`, у которой `error.message` содержит путь к файлу, а `error.data` — фрагмент данных
- **THEN** диагностика ядра, диагностика kit и запись журнала о сбое несут метод, `request_id`, код `-32603` и имя `Internal error`, но не текст `error.message` и не `error.data`
- **AND** сообщение хода в транскрипте содержит текст `error.message` агента после маскирования секретов

#### Scenario: Ошибка агента при явном включении
- **WHEN** хост с политикой `full` получает тот же ответ-ошибку, `error.message` которой содержит токен
- **THEN** диагностика и запись журнала о сбое несут текст `error.message` и `error.data` агента, а токен замаскирован

#### Scenario: Ключ причины не перекрывается
- **WHEN** транспорт падает с ошибкой, у которой есть вложенная причина
- **THEN** запись журнала о сбое несёт и `cause` (причину диагностики), и `inner_cause` (вложенную причину)

### Requirement: Существующий контракт diagnostics-потока не меняется
CodeLab SHALL сохранять неизменной внешнюю форму существующего diagnostics-потока (`AcpClientApplication.diagnostics`) при добавлении structured-логирования — новый Logger-вывод является дополнительным output к тому же, уже отредактированному через `SecretRedactor`, набору полей, а не заменой этого потока.

#### Scenario: Diagnostics-поток сохраняет форму записей
- **WHEN** происходит diagnostic-событие после включения structured-логирования
- **THEN** подписчики `AcpClientApplication.diagnostics` получают запись той же формы (`DiagnosticEntry` с теми же полями), что и до этого change

### Requirement: Маршрутизация категорий журнала по sink
Запись журнала клиента SHALL нести поле `category`: `application` — обычные события, `protocol` — трасса протокола. Настройка `configureCodeLabLogging` SHALL направлять категории по sink так:
- sink приложения (консоль, `application.log`) SHALL получать только `application`;
- sink встроенного журнала app (`inAppViewerOutput`) SHALL получать `application` и `protocol` всегда, без отдельного переключателя: видимость — фильтр категории в окне журнала, полноту payload задаёт политика payload (требование «Protocol tracing выключен по умолчанию в release»);
- файловый sink трассы (`protocol.log`) SHALL получать только `protocol` и SHALL быть выключен, пока его явно не включит `setProtocolTracingEnabled(true)`.

#### Scenario: Файл трассы выключен по умолчанию
- **WHEN** клиент без явного включения трассы создаёт сессию
- **THEN** ни один sink приложения и трассы не получает записей `category` `protocol` (`structured_logging_test.dart`, «protocol tracing sink is off by default»)

#### Scenario: Встроенный журнал получает обе категории
- **WHEN** настроен `inAppViewerOutput`, файл трассы выключен, транспорт эмитит диагностику и клиент создаёт сессию
- **THEN** встроенный журнал получил записи `application` и `protocol`, а sink приложения записей `protocol` не получил (`structured_logging_test.dart`, «in-app viewer sink always captures both application and protocol-trace events…»)

### Requirement: Причина сбоя в диагностике по политике payload
Текст причины сбоя SHALL следовать базовой политике payload ядра клиента (требование «Protocol tracing выключен по умолчанию в release»). Правило SHALL действовать для поля `DiagnosticEntry.cause` и для вложенной причины в `context['inner_cause']` (ключ `cause` записи журнала занят `DiagnosticEntry.cause`), например внутренней причины `AcpTransportException`:
- при `metadataOnly` — только имя класса ошибки, без её `toString()`;
- при `full` — текст `toString()` после маскирования секретов.

Запись журнала берёт причину из той же записи диагностики и второго варианта текста не строит.

#### Scenario: Причина сбоя транспорта при metadataOnly
- **WHEN** при политике `metadataOnly` транспорт падает с `AcpTransportException(code: protocolViolation)`, внутренняя причина которой — исключение с данными агента в тексте
- **THEN** `context['code']` диагностики — `protocolViolation`, `context['inner_cause']` — имя класса внутренней причины, а ни диагностика, ни журнал не содержат её текста (`payload_policy_diagnostics_test.dart`, «внутренняя причина сбоя транспорта», «metadataOnly: code и класс причины, без её текста»)

#### Scenario: Причина сбоя при full
- **WHEN** тот же сбой происходит при политике `full`
- **THEN** `context['inner_cause']` содержит замаскированный текст внутренней причины (`payload_policy_diagnostics_test.dart`, «full: замаскированный текст причины, как прежде»)

#### Scenario: Причина сбоя адаптера при metadataOnly
- **WHEN** при политике `metadataOnly` адаптер чтения файла бросает при обработке `fs/read_text_file` исключение, текст которого содержит данные
- **THEN** `DiagnosticEntry.cause` содержит имя класса исключения, но не его текст, и журнал этого текста тоже не содержит (`payload_policy_diagnostics_test.dart`, «metadataOnly: только класс ошибки, без cause.toString()»)
