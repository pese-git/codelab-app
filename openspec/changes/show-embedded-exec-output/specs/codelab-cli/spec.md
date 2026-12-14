## ADDED Requirements

### Requirement: Команды встроенного агента в CLI
С профилем встроенного агента CLI SHALL открывать агента с `execThroughClient: true` и раннером терминалов из моста `codelab_embedded`, как desktop (design.md change `show-embedded-exec-output`, D8, Q7). REPL и TUI вывод терминала не печатают (требование «Вывод терминала вызова в CLI»).

#### Scenario: Команда в headless
- **WHEN** `codelab -p "run echo hi"` со встроенным агентом и сценарием модели, вызывающим `exec` с `echo hi`
- **THEN** команда исполняется через `terminal/*` клиента CLI, итоговая строка вызова и ответ агента печатаются как раньше, код выхода CLI — `0`
