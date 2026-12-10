## ADDED Requirements

### Requirement: Встроенный агент останавливает фоновые задачи
`EmbeddedAgent.dispose()` и закрытие клиентского конца SHALL останавливать процессы фоновых задач всех сессий через закрытие сессий (capability `agent-runtime`, «Фоновые команды сессии»), в пределах существующего порядка остановки встроенного агента (design.md change `add-background-jobs`, D5).

#### Scenario: dispose при работающей задаче
- **WHEN** встроенный агент с настоящим `LocalExecutionEnv` запустил фоновую задачу `sh -c 'sleep 300'`, и хост вызывает `dispose()`
- **THEN** после завершения `dispose()` процесс задачи и его потомки не живы (`codelab_embedded`, Dart VM)
