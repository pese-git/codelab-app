## ADDED Requirements

### Requirement: Режим диагностики ошибок провайдера встроенного агента
`localEmbeddedAgentOpener` SHALL получить необязательный параметр `debugLlmErrors` (по умолчанию `false`), по образцу `debugSecrets`. Открыватель SHALL включать `CoreLlmServices.logProviderErrorBodies` у функции модели встроенного агента, только если `debugLlmErrors` равен `true` или параметр `environment` содержит `CODELAB_DEBUG_LLM_ERRORS=1` (capability `agent-llm`, «Тело HTTP-ошибки провайдера в режиме диагностики»; design.md change `log-provider-error-body`, D3, D11). Признак SHALL доходить до сервисов LLM каждого снимка конфигурации, в том числе после перезагрузки конфига. Остальные параметры открывателя НЕ SHALL меняться. Без параметра и переменной режим SHALL быть выключен в app и CLI в любой сборке. Если режим включён, открыватель SHALL писать в лог агента одну запись `llm.provider_error.body_enabled` уровня `warning`.

Записи `llm.provider_error` и `llm.provider_error.body` встроенного агента SHALL проходить существующее маскирование журнала клиента (`CodeLabEmbeddedLogger`, `CliEmbeddedLogger`) без изменений клиентов.

#### Scenario: Встроенный агент без переменной
- **WHEN** открыватель получает окружение без `CODELAB_DEBUG_LLM_ERRORS`, а `MockClient` провайдера отвечает на ход `400` с маркером в `metadata.raw`
- **THEN** лог агента содержит `llm.provider_error` без маркера, записей `llm.provider_error.body` и `llm.provider_error.body_enabled` нет

#### Scenario: Встроенный агент с переменной
- **WHEN** тот же ход, окружение содержит `CODELAB_DEBUG_LLM_ERRORS=1`
- **THEN** лог агента содержит одну запись `llm.provider_error.body_enabled` и запись `llm.provider_error.body` с маркером; события клиента и ответ `session/prompt` маркера не содержат

#### Scenario: Параметр открывателя
- **WHEN** открыватель вызван с `debugLlmErrors: true` и окружением без переменной
- **THEN** режим включён так же, как с `CODELAB_DEBUG_LLM_ERRORS=1`

#### Scenario: Режим переживает перезагрузку конфига
- **WHEN** с `CODELAB_DEBUG_LLM_ERRORS=1` конфиг перезагружается, и следующий ход получает `400`
- **THEN** запись `llm.provider_error.body` пишется и после перезагрузки
