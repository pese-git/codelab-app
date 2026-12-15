## MODIFIED Requirements

### Requirement: Принудительное завершение terminal-процесса
Завершение terminal-процесса — по `terminal/kill`, `terminal/release`, при disconnect и `dispose` — SHALL завершать процесс команды вместе с деревом его потомков (design.md change `add-client-process-tree-termination`, D2, D3). На POSIX:
1. пока процесс команды жив, SHALL сниматься таблица процессов и собираться все его потомки;
2. процессу команды и всем потомкам SHALL одним проходом посылаться `SIGTERM`;
3. если за 2 s вышли не все, выжившим и новым потомкам из повторного снимка SHALL посылаться `SIGKILL` (design.md change `add-client-process-shutdown-on-exit`, D4).

Потомок SHALL получать сигнал только после сверки пары (pid, время старта) по чтению таблицы процессов того же прохода; процесс команды — через handle, пока его код выхода не получен (spec process-tree-termination «Завершение дерева дочерних процессов»; D7).

Срок 2 s SHALL отсчитываться от отправки `SIGTERM` и SHALL быть общим для всего дерева: потомок SHALL NOT получать `SIGKILL` раньше срока только потому, что процесс команды вышел раньше. Операция завершения SHALL заканчиваться после выхода всего дерева или после отправки `SIGKILL`, не позже чем примерно через 3 s. Ответ на `terminal/kill` SHALL отправляться после неё.

Исключение — раннер с внедрённым запуском процесса хоста встроенного агента (`IoTerminalProcessRunner(start:)` поверх `hostProcessLauncher` моста; design.md change `show-embedded-exec-output`, D7, D14). Для него дерево процесса команды SHALL завершать `HostProcess.kill()` стороны агента по правилам `LocalExecutionEnv` (`ProcessTree` пакета `codelab_process`, срок 2 s; spec agent-execution-env «LocalExecutionEnv пакета codelab_agent_io», ENV-5; design.md change `add-client-process-tree-termination`, D9). Операция завершения SHALL заканчиваться не позже чем примерно через 3 s. Событие клиента `terminal_process_tree_terminated` для такого раннера SHALL NOT записываться: остановку и её журнал ведёт запуск хоста. Если чтение таблицы процессов не удалось, процесс команды SHALL завершаться по handle, `kill` SHALL NOT завершаться ошибкой, а в логгер хоста, переданный запуску (`startHostProcess(logger:)` / `hostProcessLauncher(logger:)`), SHALL записываться событие `exec.tree_walk_failed` уровня `warning` без полей и текста ошибки.

Если чтение таблицы процессов не удалось, операция SHALL NOT завершаться ошибкой, а потомки SHALL NOT получать сигналы этого и следующих проходов: процесс команды завершается в том же порядке (`SIGTERM`, 2 s, `SIGKILL`), а если не удался только повторный снимок по сроку, `SIGKILL` получает только процесс команды (D5). Это случаи, когда утилита снимка не запустилась, завершилась с ошибкой, не уложилась в свой предел, её вывод не разобран или чтение неполно. На Windows дерево SHALL завершаться принудительно средствами ОС (`taskkill.exe /T /F` по абсолютному пути из `%SystemRoot%\System32`), пока процесс команды жив. При отказе этого средства SHALL завершаться процесс команды, как раньше (D6).

Статус выхода SHALL выводиться из результата выхода процесса команды, который сообщила ОС, а не из того, какой сигнал CodeLab послал (design.md change `add-client-process-shutdown-on-exit`, D14):
- процесс вышел с кодом выхода — `exitCode` равен этому коду (не меньше 0), `signal` — `null`, даже если перед этим процессу посылался `SIGTERM`;
- процесс завершён сигналом — `exitCode` равен `null`, `signal` — имя этого сигнала (`SIGTERM`, `SIGKILL`; для номеров, различающихся между платформами, — `SIG` и номер).

Правило вывода статуса SHALL быть одним для любого раннера: внедрённый запуск отдаёт сырой код выхода ОС, а не готовый сигнал (design.md change `show-embedded-exec-output`, D4).

Выход потомков на статус выхода SHALL NOT влиять. `exitCode` в `TerminalExitStatus` SHALL NOT быть отрицательным (`docs/protocols/acp/protocol/17-Schema.md`, `TerminalExitStatus`: `minimum: 0`).

Завершение уже вышедшего процесса команды SHALL оставаться no-op: SHALL NOT снимать таблицу процессов, слать сигналы и менять зафиксированный статус. Параллельные вызовы завершения одного процесса SHALL делить одно завершение.

Завершение, отправившее сигналы, SHALL записывать событие `terminal_process_tree_terminated` (D8):
- поля — `descendants` (число потомков в снимке), `killed` (сколько процессов получили `SIGKILL`) и `snapshot` (`ok`, `failed` или `unsupported`);
- при `snapshot: failed` — уровень `warning`;
- без pid, команд, аргументов, путей, окружения и текста ошибок.

Событие записывается, если composition root передал адаптеру логгер.

#### Scenario: Процесс выходит по SIGTERM
- **WHEN** агент вызывает `terminal/kill` для процесса без потомков, который завершается по `SIGTERM`
- **THEN** ответ приходит после выхода процесса, `terminal/wait_for_exit` возвращает `exitCode: null` и `signal: SIGTERM`, `SIGKILL` не отправлялся

#### Scenario: Процесс игнорирует SIGTERM
- **WHEN** агент вызывает `terminal/kill` для процесса, игнорирующего `SIGTERM`
- **THEN** через 2 s процесс получает `SIGKILL`, ответ на `terminal/kill` приходит не позже чем примерно через 3 s, процесс завершён, `terminal/wait_for_exit` возвращает `exitCode: null` и `signal: SIGKILL`

#### Scenario: Процесс обрабатывает SIGTERM и выходит с кодом
- **WHEN** агент вызывает `terminal/kill` для процесса, который по `SIGTERM` сам завершается с кодом 0 (`trap 'exit 0' TERM`)
- **THEN** `terminal/wait_for_exit` возвращает `exitCode: 0` и `signal: null`, `SIGKILL` не отправлялся

#### Scenario: Внук игнорирует SIGTERM
- **WHEN** агент вызывает `terminal/kill` для команды `sh -c`, которая запустила в фоне внука с `trap '' TERM` и ждёт его (`wait`)
- **THEN** процесс команды и внук получают `SIGTERM`. Процесс команды выходит, а внук через 2 s после `SIGTERM` получает `SIGKILL`. Ответ на `terminal/kill` приходит не позже чем примерно через 3 s. Ни процесса команды, ни внука нет в таблице процессов. `terminal/wait_for_exit` возвращает статус по коду выхода процесса команды (`exitCode: null`, `signal: SIGTERM`)

#### Scenario: Дерево выходит по SIGTERM раньше срока
- **WHEN** агент вызывает `terminal/kill` для команды, у которой процесс и все потомки завершаются по `SIGTERM`
- **THEN** ответ на `terminal/kill` приходит после выхода всего дерева, раньше 2 s, `SIGKILL` никому не отправлялся, событие `terminal_process_tree_terminated` содержит `killed: 0`

#### Scenario: Потомок получает полный срок после выхода корня
- **WHEN** процесс команды выходит по `SIGTERM` сразу, а его потомок обрабатывает `SIGTERM` и выходит через 1 s
- **THEN** потомок не получает `SIGKILL` и завершается сам, ответ на `terminal/kill` приходит после его выхода

#### Scenario: Таблицу процессов снять не удалось
- **WHEN** агент вызывает `terminal/kill`, а утилита снимка таблицы процессов недоступна или завершается ошибкой
- **THEN** процесс команды завершается по прежнему порядку (`SIGTERM`, 2 s, `SIGKILL`), ответ на `terminal/kill` — успешный, ошибки нет, событие `terminal_process_tree_terminated` записано с `snapshot: failed` и уровнем `warning`

#### Scenario: Ни один статус выхода не содержит отрицательного кода
- **WHEN** terminal-процесс завершён сигналом — по `terminal/kill` или извне
- **THEN** ответы `terminal/output` и `terminal/wait_for_exit` содержат `exitCode: null` и имя сигнала, а не отрицательный `exitCode`

#### Scenario: Повторное завершение
- **WHEN** `terminal/kill` вызывается для процесса, уже завершённого предыдущим `terminal/kill`
- **THEN** таблица процессов не снимается, сигналы не отправляются, ошибки нет, статус выхода не меняется

#### Scenario: Параллельные kill и release
- **WHEN** агент вызывает `terminal/release`, пока идёт завершение того же процесса по `terminal/kill`
- **THEN** оба запроса ждут одно завершение, второй снимок таблицы и второй проход сигналов не выполняются

#### Scenario: Раннер хоста встроенного агента завершает дерево
- **WHEN** раннер встроенного профиля (запуск моста) исполняет `terminal/create` с командой, породившей дочерний `sleep 600`, и агент вызывает `terminal/kill`
- **THEN** завершены процесс команды и его потомок, ответ на `terminal/kill` приходит не позже чем примерно через 3 s, `terminal/wait_for_exit` возвращает `exitCode: null` и `signal: SIGTERM` или `SIGKILL` по правилу вывода статуса, событие `terminal_process_tree_terminated` не записано

#### Scenario: Раннер хоста встроенного агента без снимка таблицы
- **WHEN** раннер встроенного профиля исполняет `terminal/kill`, а чтение таблицы процессов на стороне хоста не удалось
- **THEN** процесс команды завершён, ответ на `terminal/kill` — успешный, в логгер хоста записано одно событие `exec.tree_walk_failed` без полей, событие `terminal_process_tree_terminated` не записано

#### Scenario: Журнал без идентифицирующих данных
- **WHEN** `terminal/kill` завершает команду с потомками
- **THEN** событие `terminal_process_tree_terminated` содержит `descendants` не меньше 1, `killed` и `snapshot: ok`, и в нём нет pid, команды, аргументов, `cwd` и `terminalId`
