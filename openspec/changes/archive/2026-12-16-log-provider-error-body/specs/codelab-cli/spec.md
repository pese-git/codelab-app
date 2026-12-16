## ADDED Requirements

### Requirement: Флаг --debug-llm-errors встроенного агента CLI
Флаг `codelab --debug-llm-errors` (без значения) и переменная `CODELAB_DEBUG_LLM_ERRORS=1` SHALL включать режим диагностики ошибок провайдера встроенного агента. Composition root передаёт признак в `localEmbeddedAgentOpener(debugLlmErrors: …)` (capability `embedded-agent`, «Режим диагностики ошибок провайдера встроенного агента»; design.md change `log-provider-error-body`, D11). На внешнего агента флаг НЕ SHALL влиять. Справка флага SHALL говорить, что тело ответа может содержать фрагменты запроса.

Без `--verbose` при включённом режиме CLI SHALL выводить в stderr только записи агента `llm.provider_error`, `llm.provider_error.body` и `llm.provider_error.body_enabled`. Если задан ещё и `--debug-secrets`, к ним добавляется `secrets.lookup`. Остальной лог агента от флага НЕ SHALL появляться. С `--verbose` лог выводится как раньше, записи режима входят в него. Записи SHALL проходить `SecretRedactor` и очистку управляющих символов, как у `CliEmbeddedLogger`. stdout headless НЕ SHALL меняться.

#### Scenario: Флаг без --verbose
- **WHEN** запускается `codelab -a embedded --debug-llm-errors -p hi`, и провайдер отвечает `400` с маркером в поле `param` у `metadata.raw`
- **THEN** stderr содержит строки `llm.provider_error.body_enabled`, `llm.provider_error` и `llm.provider_error.body` с маркером и не содержит других событий агента; stdout маркера не содержит; текст ошибки хода содержит причину из `metadata.raw` (agent-llm «Классификация ошибок провайдера»)

#### Scenario: Без флага
- **WHEN** тот же запуск без `--debug-llm-errors`, без `--verbose` и без переменной
- **THEN** stderr не содержит записей агента, кроме текста ошибки хода; маркера нет ни в stderr, ни в stdout

#### Scenario: Флаг и --debug-secrets
- **WHEN** запуск с `--debug-llm-errors --debug-secrets` без `--verbose`
- **THEN** stderr содержит и `secrets.lookup`, и записи `llm.provider_error*`, других событий агента нет
