# acp-terminal-client Specification

## Purpose
Клиентская сторона ACP-методов `terminal/*` (`create`, `output`, `wait_for_exit`, `kill`, `release`): CodeLab запускает команды агента и управляет жизненным циклом процесса. Отдельного подтверждения клиент не запрашивает — разрешение остаётся решением агента (`AGENTS.md` §10, исключение для `terminal/*`); компенсирующий контроль — ограничение `cwd` рабочей директорией сессии. Вывод ограничивается `outputByteLimit`, активные процессы завершаются при отключении и dispose, запуск процессов изолирован за platform-boundary. Нормативный источник — `docs/protocols/acp/protocol/10-Terminal.md`.
## Requirements
### Requirement: Поддержка terminal/create без client-side approval
CodeLab SHALL реализовывать входящий ACP-метод `terminal/create`, если и только если `ClientCapabilities.terminal` заявлена как `true` при `initialize`, и SHALL запускать процесс сразу после прохождения проверки working directory, без собственного approval-запроса — в соответствии с ACP, где `session/request_permission` является опциональным (`MAY`) решением агента, а не обязательным протокольным шагом перед `terminal/create`.

#### Scenario: Команда запускается немедленно
- **WHEN** агент отправляет `terminal/create` с `command`/`args`, и `cwd` (если задан) находится внутри working directory активной сессии
- **THEN** CodeLab запускает процесс в этом `cwd` (или в working directory сессии по умолчанию) и возвращает `CreateTerminalResponse` с новым `terminalId`, не запрашивая подтверждения пользователя и не дожидаясь завершения команды

#### Scenario: cwd выходит за пределы working directory
- **WHEN** `terminal/create` указывает `cwd`, который после канонизации не находится внутри working directory активной сессии
- **THEN** CodeLab отклоняет запрос типизированной protocol/security-ошибкой и не запускает процесс

#### Scenario: Команда не может быть запущена
- **WHEN** указанный `command` не найден или не может быть исполнен (ошибка ОС)
- **THEN** CodeLab отклоняет запрос типизированной ошибкой, отражающей причину сбоя, не приводя к падению приложения

### Requirement: Жизненный цикл terminal-процесса
CodeLab SHALL хранить состояние каждого созданного `terminalId` в рамках соответствующей ACP-сессии как явную state machine (`running`, `exited`), и SHALL корректно обрабатывать `terminal/output`, `terminal/wait_for_exit`, `terminal/kill`, `terminal/release` относительно этого состояния.

#### Scenario: Получение вывода работающего процесса
- **WHEN** агент вызывает `terminal/output` для `terminalId` работающего процесса
- **THEN** CodeLab возвращает накопленный вывод, `truncated: false` (если лимит не превышен) и `exitStatus: null`

#### Scenario: Ожидание завершения
- **WHEN** агент вызывает `terminal/wait_for_exit` для существующего `terminalId`
- **THEN** CodeLab возвращает управление только после завершения процесса, с его `exitCode`/`signal`

#### Scenario: Kill не освобождает terminalId
- **WHEN** агент вызывает `terminal/kill` для работающего процесса
- **THEN** CodeLab завершает процесс, но `terminalId` остаётся валидным для последующих `terminal/output`/`terminal/wait_for_exit`/`terminal/release`

#### Scenario: Kill уже завершившегося процесса — не ошибка
- **WHEN** агент вызывает `terminal/kill` для `terminalId`, чей процесс уже завершился естественным образом
- **THEN** CodeLab обрабатывает это как no-op, не возвращая ошибку и не изменяя уже зафиксированный exit-статус

#### Scenario: Release освобождает ресурсы
- **WHEN** агент вызывает `terminal/release` для существующего `terminalId`
- **THEN** CodeLab завершает процесс (если он ещё работает), освобождает связанные ресурсы, и последующие вызовы `terminal/*` с этим `terminalId` возвращают ошибку "unknown terminal"

#### Scenario: Обращение к неизвестному или уже освобождённому terminalId
- **WHEN** `terminal/output`, `terminal/wait_for_exit` или `terminal/kill` вызваны с `terminalId`, который не существует в рамках сессии или уже был освобождён
- **THEN** CodeLab возвращает типизированную ACP-ошибку, не приводя к падению приложения

### Requirement: Ограничение вывода по outputByteLimit
CodeLab SHALL ограничивать накопленный вывод terminal-процесса значением `outputByteLimit` из `terminal/create`, если оно задано, обрезая буфер с начала по границе допустимого символа.

#### Scenario: Вывод превышает лимит
- **WHEN** суммарный вывод процесса превышает заданный `outputByteLimit`
- **THEN** CodeLab обрезает начало буфера, чтобы уместиться в лимит, сохраняя валидность строки на границе символа, и `terminal/output` возвращает `truncated: true`

### Requirement: Завершение активных процессов при disconnect/dispose
CodeLab SHALL завершать (kill) все активные terminal-процессы ACP-сессии при disconnect этой сессии и все активные terminal-процессы всех сессий при завершении приложения, в том числе при выходе по запросу ОС (Cmd+Q, закрытие последнего окна), когда дерево виджетов не размонтируется (agent-workbench-ui «Выход из приложения завершает процессы клиента»).

При `dispose` ядра ACP-клиента завершение terminal-процессов и закрытие транспорта SHALL идти параллельно, а `dispose` SHALL ждать завершения обоих (design.md change `add-client-process-shutdown-on-exit`, D4). Каждое завершение — по требованию «Принудительное завершение terminal-процесса». `dispose` SHALL также дожидаться запусков `terminal/create`, начатых до него: процесс, запущенный после очистки реестра, SHALL завершаться и SHALL NOT регистрироваться (D12). После этого реестр SHALL быть пуст, а повторный `dispose` SHALL ждать то же закрытие и SHALL NOT слать сигналы. Завершение с непустым реестром SHALL записывать событие `terminal_processes_killed` с полями `count` и `reason` (`connection_closed` или `dispose`), без команд, аргументов, путей и идентификаторов терминалов (D6). Событие SHALL записываться после того, как сигналы отправлены; сбой записи SHALL NOT мешать завершению процессов (D15).

#### Scenario: Сессия отключается с активными процессами
- **WHEN** ACP-сессия переходит в disconnected при наличии `terminalId` в состоянии `running`
- **THEN** CodeLab убивает эти процессы, не оставляя висящих child-процессов

#### Scenario: Приложение закрывается с активными процессами
- **WHEN** приложение завершает работу при наличии активных terminal-процессов в любой сессии
- **THEN** CodeLab убивает все эти процессы перед завершением

#### Scenario: Выход из приложения по запросу ОС
- **WHEN** пользователь нажимает Cmd+Q при работающем terminal-процессе внешнего агента
- **THEN** процесс завершён до выхода процесса CodeLab, в журнале есть `terminal_processes_killed` с `count: 1` и `reason: dispose`

#### Scenario: terminal/create запускается во время dispose
- **WHEN** агент прислал `terminal/create`, и `dispose` ядра клиента вызван, пока процесс ещё запускается
- **THEN** после запуска процесс завершается, `terminalId` не регистрируется, ответ на `terminal/create` не отправляется, `dispose` завершается после завершения процесса

#### Scenario: Сбой журнала не оставляет процессы живыми
- **WHEN** запись события `terminal_processes_killed` бросает исключение при `dispose` с работающим terminal-процессом
- **THEN** процесс всё равно завершён, а `dispose` завершается без исключения

#### Scenario: Завершение процессов не задерживает закрытие транспорта
- **WHEN** `dispose` вызывается при работающем terminal-процессе, игнорирующем `SIGTERM`, и подключённом stdio-агенте
- **THEN** закрытие транспорта начинается, не дожидаясь завершения terminal-процесса, а `dispose` завершается после того, как завершены оба

### Requirement: Изоляция process execution за platform-boundary
Реализация запуска и управления процессами SHALL находиться в infrastructure-слое приложения и SHALL NOT быть доступна напрямую из `domain`, `application` или `presentation`, и SHALL оставаться независимой от порта `UserShellLauncher` и владельца вкладок панели Terminal (`integrated-terminal`, «Терминал пользователя независим от ACP terminal/*»).

#### Scenario: Domain/application не содержат прямых вызовов dart:io Process
- **WHEN** запускается статический анализ `packages/dart/codelab_client_acp`
- **THEN** пакет не импортирует `dart:io` для управления процессами напрямую, а обращается к ним через порт/интерфейс, реализуемый в `apps/codelab_desktop`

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

### Requirement: Ответ на terminal-запрос только в соединение запроса
Ответ на `terminal/create`, `terminal/output`, `terminal/wait_for_exit`, `terminal/kill` и `terminal/release` — и результат, и ошибка — SHALL отправляться только в то соединение, из которого пришёл запрос (design.md change `add-client-process-shutdown-on-exit`, D15). Если за время обработки транспорт заменён (Connect, Reconnect) или ядро ACP-клиента закрыто, CodeLab SHALL NOT отправлять ответ и SHALL записывать в журнал событие отброшенного устаревшего результата (`event_ignored`, `reason: stale_generation`) с поколением соединения запроса, без команды и путей.

Если соединение оборвалось без смены поколения и ядро остаётся открытым, CodeLab SHALL NOT отправлять результат или ошибку по запросам `terminal/wait_for_exit`, `terminal/kill` и `terminal/release` из оборванного соединения. Для каждого такого запроса CodeLab SHALL записать ровно одно событие `event_ignored` с `kind: terminal_response`, `reason: connection_lost`, поколением соединения запроса, `method` и `request_id`, без команды и путей.

#### Scenario: Обрыв соединения во время ожидания процесса
- **WHEN** клиент обрабатывает `terminal/wait_for_exit`, `terminal/kill` или `terminal/release`, соединение обрывается и ожидание процесса завершается успешно или с ошибкой до переподключения
- **THEN** клиент не пытается отправить ответ, не создаёт диагностику ошибки отправки и записывает `event_ignored` с `reason: connection_lost`

#### Scenario: Запрос из очереди после обрыва соединения
- **WHEN** запрос `terminal/wait_for_exit`, `terminal/kill` или `terminal/release` поступил в очередь до обрыва соединения, а до обработчика дошёл после обрыва без переподключения
- **THEN** клиент отбрасывает запрос до обращения к процессу, не отправляет ответ и записывает `event_ignored` с `reason: connection_lost`

#### Scenario: Reconnect во время terminal/kill
- **WHEN** агент вызвал `terminal/kill` для процесса, игнорирующего `SIGTERM`, и до ответа пользователь выполняет Reconnect к новому агенту
- **THEN** процесс завершён, ответ на `terminal/kill` не отправляется ни старому, ни новому агенту, в журнале есть `event_ignored` с `reason: stale_generation`

#### Scenario: Reconnect во время terminal/wait_for_exit
- **WHEN** агент ждёт `terminal/wait_for_exit`, и транспорт заменяется до выхода процесса
- **THEN** процесс завершён заменой соединения, ответ на `terminal/wait_for_exit` новому агенту не отправляется

#### Scenario: Reconnect во время запуска terminal/create
- **WHEN** агент прислал `terminal/create`, и транспорт заменяется, пока процесс запускается
- **THEN** запущенный процесс завершается, `terminalId` не регистрируется, ответ новому агенту не отправляется

### Requirement: Сигнал изменений terminal-процесса
Порт `TerminalProcessHandle` SHALL давать поток `changes` — сигнал без данных о том, что накопленный вывод изменился или процесс вышел (design.md change `show-terminal-output-in-tool-call`, D3). Поток SHALL закрываться после выхода процесса и дочитывания его вывода. Сигнал SHALL NOT нести текст вывода: снимок берётся из `outputTail`, `truncated` и `state` того же объекта (требование «Ограниченное чтение хвоста вывода terminal-процесса»). Реализация в `codelab_client_io` SHALL давать сигнал на каждую порцию stdout и stderr и на выход процесса; склейку частых сигналов делает ядро клиента, а не адаптер.

#### Scenario: Вывод и выход дают сигнал
- **WHEN** процесс, запущенный через `IoTerminalProcessRunner`, печатает строку в stdout, затем строку в stderr и выходит с кодом 0
- **THEN** подписчик `changes` получает не меньше трёх сигналов, после последнего `state` — `exited` с `exitCode: 0`, а поток закрыт

#### Scenario: Подписка после выхода
- **WHEN** на `changes` подписываются после того, как процесс вышел и вывод дочитан
- **THEN** подписчик сразу получает завершение потока без сигналов

### Requirement: Ограниченное чтение хвоста вывода terminal-процесса
Порт `TerminalProcessHandle` SHALL давать метод `outputTail(int maxBytes)`, возвращающий запись `({String text, bool cut})` (design.md change `show-terminal-output-in-tool-call`, D3, пересмотр Q4): `text` — декодированные не больше `maxBytes` последних байт текущего буфера вывода (уже обрезанного по `outputByteLimit`), начало которых выровнено вперёд до границы символа UTF-8; `cut` — `true`, если начало текущего буфера в результат не вошло. Буфер не длиннее `maxBytes` SHALL давать тот же текст, что `output`, и `cut: false`. `outputTail` SHALL NOT менять буфер, `output` и `truncated`; `maxBytes < 1` SHALL давать `ArgumentError`. Реализация в `codelab_client_io` SHALL читать хвост за время, пропорциональное `maxBytes`, а не размеру буфера.

Ядро клиента SHALL строить снимок вывода (требование «Снимок вывода встроенного терминала») из `outputTail` с пределом `terminalOutputReadLimit` = 262 144 байт (4 × 65 536) и SHALL NOT читать для снимка `output`. Ответ на `terminal/output` SHALL по-прежнему строиться из полного `output` и `truncated` (требования «Жизненный цикл terminal-процесса» и «Ограничение вывода по outputByteLimit» не меняются).

#### Scenario: Хвост буфера по границе символа
- **WHEN** процесс, запущенный через `IoTerminalProcessRunner` без `outputByteLimit`, печатает строку из двухбайтовых и трёхбайтовых символов UTF-8 длиннее 64 байт, и вызывается `outputTail(64)`
- **THEN** результат не длиннее 64 байт в UTF-8, не начинается с U+FFFD, является окончанием `output`, а `cut` — `true`; `outputTail` с пределом больше буфера возвращает весь `output` и `cut: false`

#### Scenario: Большой буфер без outputByteLimit
- **WHEN** агент создаёт терминал без `outputByteLimit`, процесс печатает 1 MiB вывода строками по 80 символов, затем агент вызывает `terminal/output`
- **THEN** снимок терминала построен через `outputTail(262144)` без чтения `output`: текст не длиннее 65 536 символов, начинается с начала строки, кончается последней строкой, `truncated` — `true`; ответ на `terminal/output` содержит весь вывод (1 MiB) и `truncated: false`

#### Scenario: Трёхбайтовые символы не ломают выравнивание по строке
- **WHEN** процесс без `outputByteLimit` печатает 300 000 трёхбайтовых символов UTF-8 строками по 40 символов
- **THEN** текст снимка не длиннее 65 536 символов, начинается с начала строки, `truncated` — `true`

### Requirement: Снимок вывода встроенного терминала
CodeLab SHALL вести для каждого терминала, созданного через `terminal/create`, снимок вывода для отображения — отдельно от реестра процессов `terminal/*` (design.md change `show-terminal-output-in-tool-call`, D1, D2). Снимок SHALL содержать хвост накопленного вывода не длиннее 65 536 символов (UTF-16), признак `truncated` (начало вывода отброшено лимитом `outputByteLimit` или пределом хвоста), состояние процесса (`running` или `exited` с `exitCode`/`signal` по требованию «Принудительное завершение terminal-процесса»), признак `released` и множество `toolCallId`, к вызовам которых снимок привязан. При обрезке хвоста первая неполная строка SHALL отбрасываться.

Снимки SHALL публиковаться в `AcpSession.terminals` сессии терминала. Изменение снимка SHALL NOT менять ходы, статус сессии и вызовы инструментов.

После `terminal/release` снимок SHALL оставаться доступным с последним выводом и признаком `released` (`10-Terminal.md`, «Releasing Terminals»: клиент SHOULD продолжать показывать вывод после release), хотя `terminalId` для методов `terminal/*` уже неизвестен (требование «Жизненный цикл terminal-процесса»). Если к ответу на `terminal/release` процесс ещё не вышел (истёк срок `SIGTERM`, послан `SIGKILL`), снимок SHALL получить статус выхода, когда процесс выйдет. Завершение процессов при разрыве соединения SHALL так же оставлять снимки со статусом выхода.

#### Scenario: Вывод виден после release
- **WHEN** агент создаёт терминал, встраивает его в вызов `call_1`, процесс печатает `hi` и выходит с кодом 0, агент вызывает `terminal/output`, затем `terminal/release`
- **THEN** `terminal/output` с этим `terminalId` после release возвращает ошибку "unknown terminal", а снимок терминала в `AcpSession.terminals` содержит `hi`, `exitCode: 0`, `released: true` и привязку к `call_1`

#### Scenario: Release процесса, игнорирующего SIGTERM
- **WHEN** агент вызывает `terminal/release` для процесса, игнорирующего `SIGTERM`
- **THEN** ответ на release приходит по требованию «Принудительное завершение terminal-процесса», а снимок после выхода процесса получает `signal: SIGKILL` и `exitCode: null`

#### Scenario: Хвост большого вывода
- **WHEN** процесс без `outputByteLimit` печатает 200 000 символов строками по 80 символов
- **THEN** текст снимка не длиннее 65 536 символов, начинается с начала строки, кончается последней напечатанной строкой, а `truncated` — `true`

### Requirement: Привязка снимка терминала к вызову
Снимок терминала SHALL привязываться к вызову инструмента только по живому кадру `tool_call` или `tool_call_update` той же сессии, чей `content` содержит блок `terminal` с этим `terminalId` и который пришёл, пока снимок существует (design.md change `show-terminal-output-in-tool-call`, D4). Привязка SHALL запоминать пару «`toolCallId` + ход живого кадра», а не один `toolCallId`: агент МОЖЕТ повторять `toolCallId` и `terminalId` после reconnect, поэтому снимок SHALL считаться привязанным к строке вызова, только если совпадают и вызов, и ход. Кадры реплея `session/load` SHALL NOT привязывать снимки. Блок с `terminalId`, которого нет среди снимков сессии, SHALL NOT создавать снимок и SHALL записываться в журнал событием `terminal.output.unbound` уровня debug с `session_id` и `tool_call_id`, без `terminalId` и текста.

Событие процесса, снимок которого уже удалён или заменён снимком другого процесса с тем же `terminalId`, SHALL отбрасываться и SHALL NOT менять текущий снимок (`AGENTS.md` §9).

#### Scenario: Блок в реплее не привязывается
- **WHEN** при `session/load` агент повторяет историю с кадром `tool_call_update`, содержащим блок `terminal` с `terminalId` `term-3`, а позже в той же сессии клиент создаёт новый терминал `term-3` и агент встраивает его в вызов `call_9`
- **THEN** снимок `term-3` привязан только к `call_9`, а вызов из реплея к нему не привязан

#### Scenario: Повтор toolCallId и terminalId после reconnect и реплея не показывает чужой вывод
- **WHEN** в прошлом соединении ход вызвал `call_0` со встроенным терминалом `term-3`; пользователь выполняет Reconnect, `session/load` реплеит этот ход с `call_0` и блоком `term-3`; затем в новом ходе нового соединения агент снова создаёт терминал `term-3` и встраивает его в вызов с тем же `toolCallId` `call_0`, а процесс печатает вывод
- **THEN** снимок `term-3` привязан к паре (`call_0`, новый ход); строка `call_0` нового хода показывает вывод нового процесса, а строка `call_0` реплея — «вывод недоступен» (`TerminalOutputView.unavailable`)

#### Scenario: Неизвестный терминал
- **WHEN** агент присылает `tool_call` с блоком `terminal`, чей `terminalId` клиент в этой сессии не создавал
- **THEN** снимок не создаётся, обработка обновления не падает, в журнале есть `terminal.output.unbound` с `session_id` и `tool_call_id`

#### Scenario: Поздний сигнал процесса прежнего соединения
- **WHEN** пользователь выполняет Reconnect, пока процесс прежнего соединения выходит после `SIGTERM`, а новое соединение создаёт терминал с тем же `terminalId`
- **THEN** выход прежнего процесса не меняет снимок нового терминала

### Requirement: Склейка публикаций вывода терминала
Изменения вывода терминала SHALL публиковаться в `AcpSession` не чаще одного раза за 100 мс на сессию: первое изменение после паузы — сразу, остальные в пределах окна — одной публикацией в конце окна с последним состоянием всех изменившихся снимков (design.md change `show-terminal-output-in-tool-call`, D5). Создание снимка, выход процесса и `terminal/release` SHALL публиковаться без ожидания окна. Таймер окна SHALL отменяться при новом `connect`/`reconnect` и `dispose`; публикации после `dispose` SHALL NOT происходить.

#### Scenario: Частый вывод склеивается
- **WHEN** процесс за 100 мс трижды дописывает вывод после первой публикации
- **THEN** ядро клиента публикует сессию один раз в конце окна, и снимок содержит все три порции

#### Scenario: Выход публикуется сразу
- **WHEN** процесс выходит внутри окна склейки
- **THEN** публикация со статусом выхода происходит без ожидания конца окна

#### Scenario: Dispose во время окна
- **WHEN** `dispose` вызван, пока ждёт отложенная публикация вывода
- **THEN** публикации после `dispose` нет

### Requirement: Пределы и очистка снимков терминала
CodeLab SHALL хранить в сессии не больше 32 снимков освобождённых терминалов; при превышении SHALL удаляться самый ранний освобождённый (design.md change `show-terminal-output-in-tool-call`, D6). Снимки неосвобождённых терминалов живут, пока живёт запись процесса в реестре сессии.

При `session/load` сессии SHALL удаляться снимки её освобождённых терминалов и сниматься привязки остальных. При новом `connect`/`reconnect` SHALL удаляться все снимки прежнего соединения и отменяться подписки на их процессы; при `dispose` — все снимки и подписки. При разрыве соединения без нового подключения снимки SHALL оставаться и получать статус выхода завершённых процессов. Удаление снимков по пределу, `session/load` или смене соединения SHALL записываться событием `terminal.output.dropped` уровня debug с числом снимков и причиной (`limit`, `session_load`, `connection_changed`), без `terminalId` и текста; `session_id` SHALL присутствовать у причин `limit` и `session_load` (у `connection_changed` удаляются снимки всех сессий одной записью, и `session_id` нет).

#### Scenario: Предел освобождённых снимков
- **WHEN** в сессии освобождено 33 терминала
- **THEN** у сессии 32 снимка, снимка первого освобождённого нет, в журнале `terminal.output.dropped` с `reason: limit` и `count: 1`

#### Scenario: Reconnect сбрасывает снимки
- **WHEN** у сессии есть снимок работающего терминала, и пользователь выполняет Reconnect
- **THEN** процесс завершён по требованию «Завершение активных процессов при disconnect/dispose», снимков прежнего соединения нет, в журнале `terminal.output.dropped` с `reason: connection_changed`

#### Scenario: Обрыв соединения оставляет вывод
- **WHEN** соединение с агентом обрывается при работающем терминале, и Reconnect не выполнялся
- **THEN** процесс завершён, а снимок остаётся с выводом и статусом выхода по сигналу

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

### Requirement: Нормализация вывода terminal-процесса в UTF-8
Адаптер terminal-процесса (`IoTerminalProcessRunner` в `codelab_client_io`) SHALL записывать вывод в буфер уже нормализованным в корректный UTF-8 (design.md change `stream-background-job-output`, D4, «Позиции — байты нормализованного вывода»):
- stdout и stderr SHALL декодироваться каждый своим потоковым декодером UTF-8 с заменой неверных последовательностей на U+FFFD; нормализованный текст каждого пайпа SHALL совпадать с `utf8.decode(<все байты пайпа>, allowMalformed: true)` независимо от того, как пайп разрезан на чанки;
- незавершённая на конце чанка последовательность SHALL ждать следующего чанка того же пайпа и НЕ SHALL попадать в буфер раньше; чанк другого пайпа между ними её не портит;
- при закрытии пайпа и не позже перехода процесса в `exited` незавершённая последовательность SHALL сбрасываться в буфер как U+FFFD до последнего сигнала `changes`;
- все позиции вывода — `total`, вытеснение `outputByteLimit`, `from` и `to` чтения с позиции, `offset` и `outputBytes` потока `_codelab/terminal/*` — SHALL считаться в байтах UTF-8 нормализованного вывода.

`output`, `outputTail` (требование «Ограниченное чтение хвоста вывода terminal-процесса» change `show-terminal-output-in-tool-call`) и ответ `terminal/output` SHALL читать тот же нормализованный буфер. Для корректного UTF-8 вывод SHALL оставаться прежним. Фейк `FakeTerminalProcessHandle` (`codelab_acp_testing`) SHALL давать `appendBytes` с той же нормализацией.

#### Scenario: Неверный байт в середине
- **WHEN** процесс печатает байты `61 FF 62 0A` (`a`, неверный байт, `b`, перевод строки), затем `63 0A`
- **THEN** `output` — `a�b\nc\n`, `outputSince(0, 1024)` — `from: 0`, `to: 8`, `total: 8`; `outputSince(6, 1024)` — `from: 6`, `to: 8`, `text: "c\n"`

#### Scenario: Символ, разрезанный чанками пайпа
- **WHEN** процесс печатает `D1`, через 100 мс `91 0A` (`ё` и перевод строки разорваны между чанками stdout)
- **THEN** после первого чанка `total: 0` и `outputSince(0, 1024)` даёт пустой `text`; после второго — `text: "ё\n"`, `to: 3`, `total: 3`; U+FFFD в `output` не появляется ни в какой момент

#### Scenario: Чередование stdout и stderr внутри символа
- **WHEN** процесс печатает в stdout байт `D1`, затем в stderr `x`, затем в stdout `91`
- **THEN** `output` — `xё`, `total: 3`; U+FFFD нет

#### Scenario: Незавершённая последовательность при выходе
- **WHEN** процесс печатает байты `61 D1` и выходит с кодом 0
- **THEN** к моменту, когда `state` — `exited`, и до закрытия `changes` `output` — `a�` (U+FFFD на месте `D1`), `total: 4`; `_codelab/terminal/exit` потока (если он запрошен) несёт `outputBytes: 4`

#### Scenario: Неверные байты и вытеснение
- **WHEN** терминал создан с `outputByteLimit: 64`, процесс печатает 100 байт `FF` и выходит
- **THEN** `total: 300`; буфер не длиннее 64 байт и состоит из целых U+FFFD (21 символ, 63 байта); `outputSince(0, 1024)` — `from: 237`, `to: 300`

### Requirement: Чтение вывода terminal-процесса с позиции
Порт `TerminalProcessHandle` SHALL давать метод `outputSince(int offset, int maxBytes)`, возвращающий запись `({int from, int to, String text, int total})` (design.md change `stream-background-job-output`, D4). Позиции — байты UTF-8 нормализованного вывода (требование «Нормализация вывода terminal-процесса в UTF-8»):
- `total` — полный объём вывода процесса (stdout и stderr в порядке поступления) с начала, без учёта усечения `outputByteLimit`;
- `from` — байтовая позиция начала `text`: `offset`, если байт с этой позиции ещё в буфере адаптера, иначе позиция начала буфера (вывод до неё вытеснен `outputByteLimit`); `from` выровнена вперёд до границы символа UTF-8;
- `text` — целые символы буфера с позиции `from`, не больше `maxBytes` байт;
- `to` — позиция конца прочитанного; SHALL выполняться `to == from + utf8.encode(text).length`, и `to <= total`.

`outputSince` SHALL NOT менять буфер, `output`, `outputTail` и `truncated`; `offset < 0` или `maxBytes < 1` SHALL давать `ArgumentError`. Реализация в `codelab_client_io` SHALL читать за время, пропорциональное `maxBytes`, из того же хранения кусками, что `outputTail` (требование «Ограниченное чтение хвоста вывода terminal-процесса» change `show-terminal-output-in-tool-call`). Все реализации порта в репозитории (`codelab_client_io`, `codelab_acp_testing`, фейки тестов) SHALL реализовать метод.

#### Scenario: Чтение подряд
- **WHEN** процесс, запущенный через `IoTerminalProcessRunner`, напечатал `hello\nworld\n`, и вызывается `outputSince(6, 1024)`
- **THEN** результат — `from: 6`, `to: 12`, `text: "world\n"`, `total: 12`

#### Scenario: Вытеснение буфером outputByteLimit
- **WHEN** терминал создан с `outputByteLimit: 64`, процесс напечатал 200 байт ASCII, и вызывается `outputSince(0, 1024)`
- **THEN** `from` не меньше 136, `to: 200`, `text` — окончание `output`, `total: 200`

#### Scenario: Граница символа
- **WHEN** процесс напечатал `ёж` (4 байта UTF-8), и вызывается `outputSince(1, 1024)` и `outputSince(0, 3)`
- **THEN** первый результат — `from: 2`, `to: 4`, `text: "ж"`; второй — `from: 0`, `to: 2`, `text: "ё"`

### Requirement: Поток вывода и выхода терминала по запросу агента
Если расширение `terminalEvents` согласовано в `initialize` (capability `acp-protocol-client`, «Объявление terminalEvents»), а запрос `terminal/create` несёт `_meta.codelab.terminalEvents.stream` (строка), CodeLab SHALL для этого терминала (design.md change `stream-background-job-output`, D4):
- отвечать `CreateTerminalResponse` без изменений (только `terminalId`) и отправлять ответ раньше первого уведомления этого терминала;
- по сигналу `changes` handle терминала (требование «Сигнал изменений terminal-процесса» change `show-terminal-output-in-tool-call`) читать вывод `outputSince(sent, 65536)` с курсора `sent` и отправлять уведомления `_codelab/terminal/output` с `sessionId`, `terminalId`, `stream`, `offset` (= `from` чтения) и `text`; курсор после отправки SHALL быть `to` чтения. Отправитель НЕ SHALL держать собственную копию вывода сверх курсора;
- объединять вывод одного терминала: не чаще одного уведомления `output` в 50 мс и не больше 64 КиБ `text` в уведомлении. Смещения уведомлений одного терминала SHALL идти без повторов, и для каждого уведомления `offset + utf8.encode(text).length` SHALL быть его концом; пропуск (`offset` больше `sent`) SHALL возникать, только если буфер `outputByteLimit` вытеснил ещё не отправленный вывод;
- после выхода процесса и дочитывания вывода (закрытие `changes`) отправлять оставшийся вывод и затем одно уведомление `_codelab/terminal/exit` с `sessionId`, `terminalId`, `stream`, `outputBytes` (= `total`) и `exitStatus` в форме `TerminalExitStatus` ACP;
- не отправлять уведомлений по терминалу после `exit`, после ответа на `terminal/release`, после разрыва соединения и после смены поколения соединения; поздний сигнал процесса прежнего поколения SHALL отбрасываться.

Поток SHALL работать при любом раннере терминалов соединения (в том числе раннере моста встроенного агента, change `show-embedded-exec-output`). Буфер `outputByteLimit`, ответ `terminal/output` и снимок терминала для показа SHALL работать как прежде, независимо от потока. Без согласованного расширения или без `stream` в запросе CodeLab НЕ SHALL отправлять уведомления. Containment `cwd`, отсутствие client-side approval, завершение при disconnect и `dispose` SHALL оставаться прежними.

#### Scenario: Терминал с потоком
- **WHEN** расширение согласовано, и агент присылает `terminal/create` для `sh -c 'printf hello; sleep 0.1; printf world'` с `_meta.codelab.terminalEvents.stream: "s1"`
- **THEN** ответ содержит только `terminalId` и уходит до уведомлений; затем `_codelab/terminal/output` со `stream: "s1"` и смещениями, сумма текстов которых — `helloworld`, без пропусков и повторов смещений; затем один `_codelab/terminal/exit` с `outputBytes: 10` и `exitCode: 0` (`codelab_client_acp`, фейковый терминал; `codelab_client_io`, настоящий процесс)

#### Scenario: Многобайтный символ на границе чанков
- **WHEN** процесс печатает `ё` так, что её два байта приходят в разных чанках пайпа
- **THEN** ни одно уведомление `output` не содержит половину символа, `offset` следующего уведомления учитывает оба байта

#### Scenario: Неверные байты в потоке
- **WHEN** расширение согласовано, процесс терминала с потоком печатает байты `61 FF 62 0A`, затем через 100 мс `63 0A` и выходит с кодом 0
- **THEN** уведомления `output` идут без пропусков: первое — `offset: 0`, `text: "a�b\n"`, следующее — `offset: 6`, `text: "c\n"` (или одно с `offset: 0` и обоими текстами); `_codelab/terminal/exit` — `outputBytes: 8`; агент, сверяющий `offset` с длиной принятого `text`, не видит пропуска (`codelab_client_acp` с `FakeTerminalProcessHandle.appendBytes`; `codelab_client_io`, настоящий процесс)

#### Scenario: Отставание больше буфера
- **WHEN** терминал с потоком создан с `outputByteLimit: 1024`, и процесс внутри одного окна объединения печатает 4096 байт и выходит
- **THEN** в потоке уведомлений есть пропуск: `offset` одного из `output` больше суммы ранее отправленного и не меньше 3072; последнее `output` кончается позицией 4096; `_codelab/terminal/exit` — `outputBytes: 4096`

#### Scenario: Терминал без запроса потока
- **WHEN** расширение согласовано, а `terminal/create` пришёл без `_meta.codelab.terminalEvents`
- **THEN** уведомлений `_codelab/terminal/*` по этому терминалу нет

#### Scenario: Поток не согласован
- **WHEN** агент не ответил ключом `terminalEvents` в `initialize`, но прислал `terminal/create` с `_meta.codelab.terminalEvents.stream`
- **THEN** CodeLab ведёт терминал без потока

#### Scenario: Release до выхода
- **WHEN** агент присылает `terminal/release` для работающего терминала с потоком
- **THEN** процесс завершается по требованию «Принудительное завершение terminal-процесса», после ответа на `terminal/release` уведомлений по терминалу нет
