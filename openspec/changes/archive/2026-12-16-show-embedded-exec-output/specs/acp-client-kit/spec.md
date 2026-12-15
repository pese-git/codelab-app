## ADDED Requirements

### Requirement: Раннер терминалов профиля
Резолвер транспорта МОЖЕТ реализовывать `TerminalRunnerSource` и давать раннер терминалов для профиля (design.md change `show-embedded-exec-output`, D6). `ClientWorkspace.connect` и `reconnect` SHALL переводить ответ резолвера в выбор раннера соединения `TerminalRunnerChoice` (capability `acp-terminal-client`, «Раннер терминалов на соединение») и передавать его ядру клиента: раннер резолвера → `ConnectionTerminalRunner`. Для `EmbeddedProfile`, если резолвер раннера не дал, kit SHALL выбирать `NoTerminalRunner` (`terminal: false`) и НЕ SHALL подставлять раннер приложения. Для остальных профилей без раннера резолвера SHALL выбираться `ApplicationTerminalRunner`, как раньше.

#### Scenario: Встроенный профиль с раннером моста
- **WHEN** резолвер встроенного профиля реализует `TerminalRunnerSource` и отдаёт раннер R
- **THEN** соединение объявляет `terminal: true`, и `terminal/create` исполняет R

#### Scenario: Встроенный профиль без раннера
- **WHEN** резолвер встроенного профиля `TerminalRunnerSource` не реализует, а у приложения есть `IoTerminalProcessRunner`
- **THEN** соединение объявляет `terminal: false`, `IoTerminalProcessRunner` для него не вызывается

#### Scenario: Внешний профиль
- **WHEN** профиль stdio, резолвер раннера не даёт
- **THEN** соединение использует раннер приложения и объявляет `terminal: true`, как раньше
