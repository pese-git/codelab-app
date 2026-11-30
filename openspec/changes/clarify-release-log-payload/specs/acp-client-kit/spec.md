## ADDED Requirements

### Requirement: Сообщение исключения kit — текст CodeLab
Поле `message` у `ClientWorkspaceException` SHALL содержать только текст CodeLab: постоянный шаблон, id сессии или `message` другого исключения CodeLab. Пример последнего — текст проблем конфигурации встроенного агента. Текст агента SHALL NOT попадать в `message`.

`describeFailure` SHALL давать текст для пользователя, у `AcpClientApplicationException` — через `userMessage`. Этот текст SHALL совпадать с прежним текстом, в том числе для ответа-ошибки агента. Описание сбоя для диагностики kit при базовой политике `metadataOnly` SHALL нести `message` исключения CodeLab по требованию structured-logging «Текст CodeLab в описании сбоя для журнала» (design.md change `clarify-release-log-payload`, D3, D4).

#### Scenario: Текст сбоя для пользователя прежний
- **WHEN** `describeFailure` получает исключение ядра клиента по ответу-ошибке агента с маркером `AGENT_MESSAGE_MARKER` в `error.message`
- **THEN** результат равен `ACP request session/new failed: AGENT_MESSAGE_MARKER` после маскирования секретов

#### Scenario: Диагностика kit в release с текстом CodeLab
- **WHEN** при базовой политике `metadataOnly` загрузка сессии не удаётся из-за ответа-ошибки агента с маркером
- **THEN** `WorkspaceDiagnostic` несёт префикс CodeLab, `ACP request session/load failed` и код ошибки, но не маркер
