## ADDED Requirements

### Requirement: Раннер терминалов на соединение
`AcpClientApplication.connect` SHALL принимать выбор раннера соединения `TerminalRunnerChoice` — одно значение из трёх вариантов (design.md change `show-embedded-exec-output`, D6):
- `ApplicationTerminalRunner` (по умолчанию) — раннер конструктора, как до change;
- `ConnectionTerminalRunner(runner)` — свой раннер соединения, заменяющий раннер конструктора на время поколения;
- `NoTerminalRunner` — соединение без терминалов, даже если раннер конструктора есть.

`ReconnectCommand` SHALL нести тот же выбор (по умолчанию `ApplicationTerminalRunner`). Пары «раннер + флаг без терминалов» в API НЕ SHALL быть. `clientCapabilities.terminal` в `initialize` соединения SHALL быть `true` только при раннере, действующем в этом поколении. `terminal/create` SHALL исполняться раннером поколения, в котором пришёл запрос. Запрос прежнего поколения SHALL отбрасываться до раннера, как любое входящее сообщение прежнего поколения. Containment `cwd` и остальные требования этой capability SHALL действовать при любом раннере.

#### Scenario: Раннер соединения
- **WHEN** клиент создан с раннером A, а `connect` вызван с `ConnectionTerminalRunner(B)`, и агент шлёт `terminal/create`
- **THEN** процесс запускает раннер B; раннер A не вызывается

#### Scenario: Соединение без раннера
- **WHEN** у клиента нет раннера конструктора, и `connect` вызван с выбором по умолчанию
- **THEN** `initialize` отправляет `clientCapabilities.terminal: false`

#### Scenario: Явно без терминалов
- **WHEN** клиент создан с раннером A, а `connect` вызван с `NoTerminalRunner`
- **THEN** `initialize` отправляет `clientCapabilities.terminal: false`; если агент всё же шлёт `terminal/create`, он получает ошибку, а раннер A не вызывается

#### Scenario: Поздний terminal/create прежнего поколения
- **WHEN** после `reconnect` с другим раннером доставляется `terminal/create`, пришедший по прежнему транспорту
- **THEN** он отбрасывается до раннера, ни один процесс не запускается

### Requirement: Диагностика запуска terminal-процесса без аргументов команды
Запись диагностики о запуске процесса по `terminal/create` (`Started terminal process via terminal/create.`, источник `application.terminal`) SHALL содержать только `sessionId`, `terminalId`, `command` и `cwd`. Аргументы команды (`args`) и переменные (`env`) в контекст записи НЕ SHALL попадать ни в каком виде, в том числе маскированном (design.md change `show-embedded-exec-output`, D10). Причина: у оболочки текст команды модели целиком лежит в `args` и может содержать секрет, который шаблоны маскирования не распознают; запись диагностики сохраняется вместе с сессией.

#### Scenario: Команда оболочки не попадает в диагностику
- **WHEN** агент шлёт `terminal/create` с `command: "/bin/sh"`, `args: ["-c", "TOKEN=abc123 ./deploy"]` и `env: [{name: "API_KEY", value: "k"}]`, и процесс запущен
- **THEN** запись диагностики о запуске есть, её контекст не содержит ключей `args` и `env`, и ни одно значение контекста не содержит `abc123`

## MODIFIED Requirements

### Requirement: Принудительное завершение terminal-процесса
Завершение terminal-процесса — по `terminal/kill`, `terminal/release`, при disconnect и `dispose` — SHALL сначала посылать процессу `SIGTERM`. Если процесс не вышел за 2 s, SHALL посылаться `SIGKILL` (design.md change `add-client-process-shutdown-on-exit`, D4). Операция завершения SHALL заканчиваться после выхода процесса или после отправки `SIGKILL`, не дольше чем примерно через 2 s. Ответ на `terminal/kill` SHALL отправляться после неё.

Исключение — раннер с внедрённым запуском процесса хоста встроенного агента (`IoTerminalProcessRunner(start:)` поверх `hostProcessLauncher` моста; design.md change `show-embedded-exec-output`, D7, D14). Для него сигналы SHALL получать процесс команды и его потомки (остановка дерева по ENV-5, правила `LocalExecutionEnv`). `SIGKILL` SHALL посылаться выжившим не позже 2 s после `SIGTERM`. Операция завершения SHALL заканчиваться в сроки остановки дерева агента: обычно примерно через 2 s, а при зависшей утилите снимка таблицы процессов — не дольше примерно 6 s.

Статус выхода SHALL выводиться из результата выхода, который сообщила ОС, а не из того, какой сигнал CodeLab послал (design.md change `add-client-process-shutdown-on-exit`, D14):
- процесс вышел с кодом выхода — `exitCode` равен этому коду (не меньше 0), `signal` — `null`, даже если перед этим процессу посылался `SIGTERM`;
- процесс завершён сигналом — `exitCode` равен `null`, `signal` — имя этого сигнала (`SIGTERM`, `SIGKILL`; для номеров, различающихся между платформами, — `SIG` и номер).

Правило вывода статуса SHALL быть одним для любого раннера: внедрённый запуск отдаёт сырой код выхода ОС, а не готовый сигнал (design.md change `show-embedded-exec-output`, D4).

`exitCode` в `TerminalExitStatus` SHALL NOT быть отрицательным (`docs/protocols/acp/protocol/17-Schema.md`, `TerminalExitStatus`: `minimum: 0`). Завершение уже вышедшего процесса SHALL оставаться no-op и SHALL NOT менять зафиксированный статус. У раннера по умолчанию сигнал получает только сам процесс команды, его потомки — нет (design.md, Q2).

#### Scenario: Процесс выходит по SIGTERM
- **WHEN** агент вызывает `terminal/kill` для процесса, который завершается по `SIGTERM`
- **THEN** ответ приходит после выхода процесса, `terminal/wait_for_exit` возвращает `exitCode: null` и `signal: SIGTERM`, `SIGKILL` не отправлялся

#### Scenario: Процесс игнорирует SIGTERM
- **WHEN** агент вызывает `terminal/kill` для процесса, игнорирующего `SIGTERM`
- **THEN** через 2 s процесс получает `SIGKILL`, ответ на `terminal/kill` приходит не позже чем примерно через 2 s, процесс завершён, `terminal/wait_for_exit` возвращает `exitCode: null` и `signal: SIGKILL`

#### Scenario: Процесс обрабатывает SIGTERM и выходит с кодом
- **WHEN** агент вызывает `terminal/kill` для процесса, который по `SIGTERM` сам завершается с кодом 0 (`trap 'exit 0' TERM`)
- **THEN** `terminal/wait_for_exit` возвращает `exitCode: 0` и `signal: null`, `SIGKILL` не отправлялся

#### Scenario: Ни один статус выхода не содержит отрицательного кода
- **WHEN** terminal-процесс завершён сигналом — по `terminal/kill` или извне
- **THEN** ответы `terminal/output` и `terminal/wait_for_exit` содержат `exitCode: null` и имя сигнала, а не отрицательный `exitCode`

#### Scenario: Повторное завершение
- **WHEN** `terminal/kill` вызывается для процесса, уже завершённого предыдущим `terminal/kill`
- **THEN** сигналы не отправляются, ошибки нет, статус выхода не меняется

#### Scenario: Раннер хоста встроенного агента завершает дерево
- **WHEN** раннер встроенного профиля (запуск моста) исполняет `terminal/create` с командой, породившей дочерний `sleep 600`, и агент вызывает `terminal/kill`
- **THEN** завершены процесс команды и его потомок, `terminal/wait_for_exit` возвращает `exitCode: null` и `signal: SIGTERM` или `SIGKILL` по правилу вывода статуса
