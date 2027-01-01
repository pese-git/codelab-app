## ADDED Requirements

### Requirement: session/prompt после смен конфигурации
`session/prompt` SHALL передаваться ядру только после завершения всех `session/set_config_option` и `session/set_mode` этой сессии, полученных раньше него (design.md change `apply-agent-mode-atomically`, D4). Ошибка смены НЕ SHALL мешать запросу. Во время ожидания запрос SHALL считаться идущим: второй `session/prompt` отклоняется с `turnActive`, а `session/cancel` даёт ответ `cancelled` без запроса к модели.

#### Scenario: Две смены и запрос подряд
- **WHEN** у доверенного проекта есть `reviewer.md` с `mode: plan`, а клиент без ожидания ответов присылает `session/set_config_option` с `configId: "model"`, затем с `configId: "agent"`, `value: "reviewer"` и сразу `session/prompt`
- **THEN** оба запроса смены получают ответ, а первый запрос к модели идёт с профилем `reviewer` и режимом `plan` (`config_options_agent_test.dart`)

#### Scenario: Отмена во время ожидания смен
- **WHEN** `session/prompt` ждёт присланные раньше смены, и приходит `session/cancel`
- **THEN** ответ на `session/prompt` — `cancelled`, запроса к модели нет, смены применены (`config_options_agent_test.dart`)
