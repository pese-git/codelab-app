## ADDED Requirements

### Requirement: Stderr внешнего агента — канал диагностики
CodeLab SHALL считать строки stderr внешнего stdio-агента (`AcpTransportDiagnostic` с `source: 'stderr'`) каналом диагностики агента, а не payload протокола (`docs/protocols/acp/protocol/16-Transports.md`: агент MAY писать в stderr журнал, клиент MAY его сохранять). Ядро клиента SHALL записывать каждую строку в диагностику (`DiagnosticEntry`) и в журнал (категория `application`, `component=transport`, `source=stderr`) при любой базовой политике payload, `full` или `metadataOnly`. Перед записью строка SHALL проходить `SecretRedactor`. Строка, пришедшая от транспорта прежнего поколения соединения, SHALL NOT попадать в диагностику и журнал диагностики. За содержимое stderr SHALL отвечать агент: CodeLab SHALL NOT разбирать строки и выбирать, какие из них данные пользователя (design.md change `clarify-release-log-payload`, D1; решение пользователя 2026-11-30).

#### Scenario: Строка stderr в release
- **WHEN** хост с базовой политикой `metadataOnly` получает от stdio-агента строку stderr `Authorization: Bearer <токен>`
- **THEN** диагностика ядра и запись журнала с `source=stderr` и `component=transport` несут эту строку, а токен в ней замаскирован

#### Scenario: Строка stderr при full
- **WHEN** хост с базовой политикой `full` получает ту же строку stderr
- **THEN** диагностика и запись журнала совпадают с записью при `metadataOnly`: политика payload на stderr не влияет

#### Scenario: Строка stderr прежнего соединения
- **WHEN** после переподключения транспорт прежнего поколения публикует строку stderr
- **THEN** строка не попадает в `diagnostics` ядра клиента и в журнал диагностики, а пишется только отладочная запись об отброшенном событии

### Requirement: Текст CodeLab в описании сбоя для журнала
При базовой политике `metadataOnly` описание сбоя в диагностике ядра клиента, в диагностике kit (`WorkspaceDiagnostic`) и в записях журнала app SHALL нести текст CodeLab из поля `message` исключений `AcpClientApplicationException`, `AcpTransportException`, `StateTransitionException` и `ClientWorkspaceException`. Текст SHALL проходить `SecretRedactor`. Поле `message` по инварианту этих классов не содержит текста агента (acp-protocol-client «Сообщение исключения ядра клиента — текст CodeLab», agent-transports «Сообщение ошибки транспорта — текст CodeLab», acp-client-kit «Сообщение исключения kit — текст CodeLab»).

Описание SHALL иметь вид `<класс>: <message>`, у `AcpTransportException` — `AcpTransportException(<код>): <message>`. Если у исключения есть причина, к описанию SHALL добавляться ` (cause: <описание причины>)`. Причина описывается на один уровень:
- ответ-ошибка агента — код JSON-RPC и стандартное имя кода;
- исключение из перечисленных классов — его описание без его собственной причины;
- прочее — только класс.

Текст ответа-ошибки агента (`error.message`, `error.data`) SHALL NOT попадать в описание при `metadataOnly`. При политике `full` описание SHALL оставаться текстом для пользователя после маскирования, как прежде (design.md change `clarify-release-log-payload`, D4).

#### Scenario: Постоянный текст CodeLab в журнале release
- **WHEN** при базовой политике `metadataOnly` пользователь создаёт сессию без подключённого агента и kit пишет диагностику сбоя
- **THEN** диагностика несёт `ClientWorkspaceException: Connect an agent before creating a session.`, а не одно имя класса

#### Scenario: Ответ-ошибка агента в журнале release
- **WHEN** при базовой политике `metadataOnly` агент отвечает на `session/new` ошибкой `-32603`, у которой `error.message` содержит маркер `AGENT_MESSAGE_MARKER`, а `error.data` — маркер `AGENT_DATA_MARKER`
- **THEN** запись журнала app о сбое несёт `AcpClientApplicationException: ACP request session/new failed (cause: JSON-RPC error -32603 (Internal error))` и не содержит ни одного маркера

#### Scenario: Сбой транспорта в журнале release
- **WHEN** при базовой политике `metadataOnly` подключение к WebSocket-агенту не удаётся
- **THEN** описание сбоя несёт текст CodeLab исключения ядра клиента и в причине код и текст CodeLab транспортной ошибки, а текста исключения сокета в описании нет
