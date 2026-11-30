## ADDED Requirements

### Requirement: Режим диагностики ошибок провайдера в бинаре
Флаг `serve --debug-llm-errors` (без значения) и переменная `CODELAB_DEBUG_LLM_ERRORS=1` SHALL включать `CoreLlmServices.logProviderErrorBodies` у сервисов LLM бинаря (capability `agent-llm`, «Тело HTTP-ошибки провайдера в режиме диагностики»; design.md change `log-provider-error-body`, D3). Без флага и переменной режим SHALL быть выключен. Режим НЕ SHALL менять уровень лога. Справка флага SHALL говорить, что тело ответа может содержать фрагменты запроса.

Записи `llm.provider_error` и `llm.provider_error.body` SHALL идти в те же приёмники, что весь лог бинаря: stderr и файл JSON Lines, если он задан `--log-file`, `CODELAB_LOG_FILE` или `logging.file` (requirement «Логи бинаря»). Своего файла режим НЕ SHALL создавать.

Если режим включён, бинарь SHALL при старте писать одну запись `llm.provider_error.body_enabled` уровня `warning` без полей со значениями.

Переменная `CODELAB_DEBUG_LLM_ERRORS` SHALL входить в список известных переменных загрузчика: она НЕ SHALL давать предупреждение `config.env.unknown`.

#### Scenario: Режим выключен по умолчанию
- **WHEN** `codelab-agent serve --stdio --log-level debug` проводит ход, на который провайдер отвечает `400` с маркером в `metadata.raw`
- **THEN** stderr содержит запись `llm.provider_error` и не содержит маркера; записи `llm.provider_error.body` нет

#### Scenario: Флаг включает тело
- **WHEN** тот же ход с `--debug-llm-errors` и уровнем лога по умолчанию (`info`)
- **THEN** stderr содержит одну запись `llm.provider_error.body_enabled` при старте и запись `llm.provider_error.body` с маркером после маскирования

#### Scenario: Тело в файле лога
- **WHEN** бинарь запущен с `--debug-llm-errors --log-file <tmp>/agent.log`, и провайдер отвечает `400`
- **THEN** `<tmp>/agent.log` (права `0600`) содержит строку JSON Lines с `"event":"llm.provider_error.body"`; других файлов в `$CODELAB_HOME/logs` не создано

#### Scenario: Переменная без предупреждения
- **WHEN** бинарь запущен с `CODELAB_DEBUG_LLM_ERRORS=1`
- **THEN** режим включён, записи `config.env.unknown` о `CODELAB_DEBUG_LLM_ERRORS` нет
