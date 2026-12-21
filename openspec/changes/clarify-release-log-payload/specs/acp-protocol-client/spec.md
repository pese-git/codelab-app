## ADDED Requirements

### Requirement: Сообщение исключения ядра клиента — текст CodeLab
Поле `message` у `AcpClientApplicationException`, его подклассов и `StateTransitionException` SHALL содержать только текст CodeLab: постоянный шаблон и метаданные, которые CodeLab знает сам. Метаданные — метод ACP, id запроса или сессии, таймаут, тип результата, `message` другого исключения CodeLab. Текст собеседника SHALL NOT попадать в `message`. К нему относятся `error.message` и `error.data` ответа-ошибки агента, фрагменты кадров и текст исключений разбора и ОС. Такой текст SHALL храниться только в `cause`. Исключение по ответу-ошибке агента SHALL иметь `message` вида `ACP request <метод> failed` и `cause` с этим `JsonRpcError`.

Текст для пользователя SHALL собираться из `message` и причины единым правилом `AcpClientApplicationException.userMessage`. Если причина — ответ-ошибка агента, правило даёт `<message>: <error.message>`, иначе `message`. Этим правилом SHALL пользоваться `toString()` исключения и текст сбоя use case-ов. Текст для пользователя SHALL оставаться прежним: сообщение хода в транскрипте, `PromptFailure`, текст сбоя use case-ов (design.md change `clarify-release-log-payload`, D2, D3).

#### Scenario: Текст агента только в причине
- **WHEN** агент отвечает на `session/prompt` ошибкой, у которой `error.message` содержит маркер `AGENT_MESSAGE_MARKER`, а `error.data` — маркер `AGENT_DATA_MARKER`
- **THEN** `message` брошенного `AcpClientApplicationException` равен `ACP request session/prompt failed` и не содержит маркеров
- **AND** `cause` исключения — этот `JsonRpcError`

#### Scenario: Текст для пользователя не меняется
- **WHEN** агент отвечает на `session/prompt` той же ошибкой
- **THEN** `userMessage` исключения равен `ACP request session/prompt failed: AGENT_MESSAGE_MARKER`
- **AND** сообщение хода в транскрипте равно `AcpClientApplicationException: ACP request session/prompt failed: AGENT_MESSAGE_MARKER` после маскирования секретов, как до этого требования
- **AND** `PromptFailure` хода несёт `AGENT_MESSAGE_MARKER`

#### Scenario: Инвариант на любом запросе
- **WHEN** агент отвечает ошибкой с маркерами на `session/new`, `session/load` или `session/set_config_option`
- **THEN** `message` брошенного исключения не содержит маркеров, а `userMessage` содержит маркер `error.message`
