## ADDED Requirements

### Requirement: Раннер терминалов на соединение
`AcpClientApplication.connect` SHALL принимать необязательный `terminalRunner` (design.md change `show-embedded-exec-output`, D6). Раннер соединения SHALL заменять раннер конструктора на время поколения соединения. `clientCapabilities.terminal` в `initialize` соединения SHALL быть `true` только при раннере, действующем в этом поколении. `terminal/create` SHALL исполняться раннером поколения, в котором пришёл запрос. Запрос прежнего поколения SHALL отбрасываться до раннера, как любое входящее сообщение прежнего поколения. Containment `cwd` и остальные требования этой capability SHALL действовать при любом раннере.

#### Scenario: Раннер соединения
- **WHEN** клиент создан с раннером A, а `connect` вызван с раннером B, и агент шлёт `terminal/create`
- **THEN** процесс запускает раннер B; раннер A не вызывается

#### Scenario: Соединение без раннера
- **WHEN** у клиента нет раннера конструктора, и `connect` вызван без `terminalRunner`
- **THEN** `initialize` отправляет `clientCapabilities.terminal: false`

#### Scenario: Поздний terminal/create прежнего поколения
- **WHEN** после `reconnect` с другим раннером доставляется `terminal/create`, пришедший по прежнему транспорту
- **THEN** он отбрасывается до раннера, ни один процесс не запускается
