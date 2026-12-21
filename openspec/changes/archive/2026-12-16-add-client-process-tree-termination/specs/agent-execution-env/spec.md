## MODIFIED Requirements

### Requirement: LocalExecutionEnv пакета codelab_agent_io
`LocalExecutionEnv` SHALL реализовывать `ExecutionEnv`, `DirectoryListing`, `BinaryFiles` и `PathResolver` поверх `dart:io` и проходить тот же контрактный набор, что `MemoryExecutionEnv`.

`exec` SHALL работать по §4.6 документа ядра:
1. Несуществующий `cwd` → `spawnFailed`.
2. Запуск через `/bin/sh -c` (на Windows `cmd.exe /d /s /c`) с `includeParentEnvironment: false`.
3. `stdin` закрывается сразу.
4. `stdout` и `stderr` читаются в общий кольцевой буфер не больше `outputByteLimit` байт; при переполнении отбрасывается начало и ставится `truncated`; каждый чанк уходит в `onOutput`.
5. Таймаут или отмена завершают дерево процессов через `ProcessTree` пакета `codelab_process` со сроком 2 с (spec process-tree-termination «Завершение дерева дочерних процессов»; design.md change `add-client-process-tree-termination`, D9): снимок таблицы процессов, `SIGTERM` корню и всем потомкам одним проходом, общий срок 2 с от `SIGTERM` для всего дерева, `SIGKILL` выжившим и новым потомкам. Потомок SHALL NOT получать `SIGKILL` раньше срока из-за того, что корень вышел раньше. Потомок SHALL получать сигнал только после сверки пары (pid, время старта) по чтению таблицы того же прохода (D7). Вызовы `ps` SHALL добавлять к сроку 2 с не больше 500 мс на операцию (D4). Отказ снимка таблицы процессов — требование «Остановка своего процесса без обхода дерева».

Управление SHALL возвращаться не позже чем через 5 с после сигнала (ENV-5).

Окружение процесса SHALL состоять только из базового набора §4.5 и `ExecOptions.env` (ENV-6). Базовый набор:
- `PATH`, `HOME`, `USER`, `LANG`, `LC_ALL`, `TMPDIR`, `SHELL` — значения хоста, если заданы;
- фиксированные `TERM=dumb`, `PAGER=cat`, `GIT_PAGER=cat`, `GIT_TERMINAL_PROMPT=0`.

Пути хоста SHALL переводиться в пути ядра и обратно только через `HostPaths` (requirement «Перевод путей хоста и ядра»). Вариант задаёт параметр конструктора `hostPaths`; по умолчанию — `localHostPaths` (`HostPaths.windows` на Windows, иначе `HostPaths.posix`; design.md change `unify-host-paths`, D6, D7). Методы `ExecutionEnv`, `DirectoryListing`, `BinaryFiles`, `PathResolver` и `ExecOptions.cwd` SHALL принимать только пути ядра; относительный путь берётся от `cwd`.

Конструктор SHALL принимать `cwd`:
- пути ядра (начинается с `/`) — как есть;
- пути хоста — через `HostPaths.toCore`; отказ — `ArgumentError` с причиной. Это защита от ошибки программиста: хост проверяет свой рабочий каталог до создания окружения и сообщает пользователю ошибку сам (capability agent-binary «Рабочий каталог бинаря вне модели путей», embedded-agent «Папка запуска встроенного агента вне модели путей»).

Вариант стиля SHALL быть доступен полем `hostPaths` только для чтения: хост передаёт один экземпляр серверу, окружению и адаптерам, и тест хоста сверяет их (design.md change `unify-host-paths`, D7 «Один стиль на хост»).

Конструктор НЕ SHALL обращаться к файловой системе. Если путь ядра непредставим на хосте (`toHost` → `null`, в том числе из-за недопустимого сегмента), файловая операция SHALL возвращать `Err(FileError(unsupported, path))`, а `exec` — `Err(ExecError(spawnFailed, message: 'path is not representable on this host'))`, до обращения к диску. Пути, которые `LocalExecutionEnv` возвращает (`FileStat.path`, `realpath`), SHALL быть путями ядра. `realpath` SHALL переводить результат ОС через `HostPaths.toCoreResolved`; отказ (например UNC от `resolveSymbolicLinks` для подключённого сетевого диска) SHALL давать `Err(FileError(unsupported, path))`, а не путь в форме хоста.

`listDir` SHALL переводить путь каждой записи каталога `HostPaths.toCore` и SHALL пропускать запись, которую путь ядра не выражает (отказ `toCore`, например имя с завершающей точкой или зарезервированное имя устройства): такая запись НЕ SHALL попадать в результат, а листинг остальных записей SHALL оставаться `Ok` без ошибки и без диагностики. Запись невидима модели и недостижима ни одним методом окружения, потому что `toHost` отклоняет тот же сегмент (design.md change `unify-host-paths`, D6 «`LocalExecutionEnv`»).

#### Scenario: Процесс игнорирует SIGTERM
- **WHEN** команда `sh -c 'trap "" TERM; sleep 60'` запущена с таймаутом 1 с
- **THEN** `exec` возвращает `Err(ExecError(timeout))` с хвостом вывода не позже чем через 6 с после запуска (`local_exec_test.dart`)

#### Scenario: Окружение по allowlist
- **WHEN** в тестовом процессе задана переменная `CODELAB_TEST_SECRET`, а команда печатает `env`
- **THEN** вывод не содержит `CODELAB_TEST_SECRET` и содержит `GIT_TERMINAL_PROMPT=0`

#### Scenario: Вывод больше лимита
- **WHEN** команда печатает больше `outputByteLimit` байт
- **THEN** `ExecResult.output` содержит хвост не длиннее лимита, а `truncated` равен `true`

#### Scenario: Интерактивная команда не зависает
- **WHEN** команда читает из `stdin`
- **THEN** она получает EOF и завершается без таймаута

#### Scenario: Отмена убивает внуков
- **WHEN** команда запускает дочерний `sleep 60` в фоне и ждёт его, а токен отменяется
- **THEN** `exec` возвращает `Err(ExecError(aborted))`, и в таблице процессов не остаётся потомков корневого процесса

#### Scenario: Путь хоста в методе окружения не принимается
- **WHEN** `LocalExecutionEnv(cwd: '/c/proj', hostPaths: HostPaths.windows)` получает `stat('C:\proj')`
- **THEN** путь считается относительным от `cwd` (`/c/proj/C:\proj`, один сегмент `C:\proj` с `:` и `\`), `toHost` даёт `null`, и результат — `Err(FileError(unsupported))` без обращения к диску, а не `stat` каталога `C:\proj` (`local_execution_env_test.dart`, идёт на любой ОС)

#### Scenario: Сегмент с обратной косой чертой не выходит за корень
- **WHEN** `LocalExecutionEnv(cwd: '/c/proj', hostPaths: HostPaths.windows)` получает `writeText('/c/proj/a\..\..\x', 'data')`, а также `writeText` по путям `/c/proj/x.`, `/c/proj/f:s` и `/c/proj/nul.txt`
- **THEN** каждый результат — `Err(FileError(unsupported))`, к файловой системе обращений нет: в Win32 первый путь был бы `C:\x` вне корня сессии (`local_execution_env_test.dart`, идёт на любой ОС)

#### Scenario: Обход PERM-11 через сегмент Windows не создаёт файл
- **WHEN** запись идёт в `/c/proj/.codelab\config.local.yaml` или `/c/proj/.codelab/config.local.yaml.` через `LocalExecutionEnv` с `HostPaths.windows` и корнем `/c/proj` — пути, которые сравнение PERM-11 по сегментам `/` не считает защищённым файлом `/c/proj/.codelab/config.local.yaml`
- **THEN** результат — `Err(FileError(unsupported))` до обращения к диску, и защищённый файл не создаётся и не меняется (`local_execution_env_test.dart`, идёт на любой ОС)

#### Scenario: Непредставимый путь ядра
- **WHEN** `LocalExecutionEnv` с `hostPaths: HostPaths.windows` получает `readText('/server/share/a.txt')` или `exec` с `ExecOptions.cwd: '/'`
- **THEN** результат — `Err(FileError(unsupported))` или `Err(ExecError(spawnFailed))`, к файловой системе обращений нет

#### Scenario: Конструктор принимает обе формы cwd
- **WHEN** `LocalExecutionEnv` с `hostPaths: HostPaths.windows` создаётся с `cwd` `C:\proj`, `/c/proj` и `/`
- **THEN** `cwd` — `/c/proj`, `/c/proj` и `/`, обращений к файловой системе нет; `cwd: 'C:proj'` даёт `ArgumentError` с причиной `driveRelative`

#### Scenario: Запись каталога вне модели путей
- **WHEN** `LocalExecutionEnv(cwd: '/c/proj', hostPaths: HostPaths.windows)` получает `listDir('/c/proj')`, а каталог ОС `C:\proj` (подменён через `IOOverrides`) содержит записи `a.txt`, `x.`, `nul.txt` и `b`
- **THEN** результат — `Ok` с записями `/c/proj/a.txt` и `/c/proj/b`; записей `x.` и `nul.txt` в нём нет, ошибки и диагностики нет (`local_execution_env_test.dart`, идёт на любой ОС)

#### Scenario: Потомок получает остаток срока
- **WHEN** команда `sh -c` запускает потомка, который по `SIGTERM` завершается через 1 с (`trap 'sleep 1; exit 0' TERM`), и ждёт его, а токен отменяется
- **THEN** корень выходит по `SIGTERM` сразу, потомок не получает `SIGKILL` и завершается сам, `exec` возвращает `Err(ExecError(aborted))` не позже чем через 5 с после сигнала (ENV-5), в таблице процессов не остаётся потомков корня

### Requirement: Фоновый запуск в LocalExecutionEnv
`LocalExecutionEnv` пакета `codelab_agent_io` SHALL реализовывать `BackgroundShell` (design.md change `add-background-jobs`, D3):
- запуск — тем же shell и с тем же окружением, что `exec`; `stdin` закрыт сразу после запуска;
- каталог, непредставимый на хосте или несуществующий, SHALL давать `Err(ExecError(spawnFailed))` без запуска, как у `exec`;
- `chunks` — декодированный UTF-8 (`allowMalformed`) вывод stdout и stderr в порядке поступления;
- `kill()` SHALL завершать дерево процессов тем же путём, что `exec` по таймауту, — `ProcessTree` пакета `codelab_process` со сроком 2 с, общим для дерева (§4.6, шаг 6; design.md change `add-client-process-tree-termination`, D9), — и быть идемпотентным: повторный вызов ждёт ту же остановку и сигналов не шлёт;
- `release()` SHALL отписываться от пайпов не позже чем через льготный период после выхода процесса: внук, унаследовавший пайп, не держит задачу.

#### Scenario: spawn возвращается до выхода
- **WHEN** `spawn` запускает `sh -c 'echo ready; sleep 30'`
- **THEN** `spawn` возвращается меньше чем за 2 с, поток `chunks` даёт `ready\n`, `exited` ещё не завершён (`local_background_shell_test.dart`, Dart VM)

#### Scenario: kill завершает внука
- **WHEN** задача запущена командой, которая порождает внука (`sh -c 'sleep 100 & wait'`), и вызывается `kill()` дважды
- **THEN** после первого вызова не живы ни процесс, ни внук; второй вызов завершается без новых сигналов; `exited` даёт сигнал или код выхода

#### Scenario: stdin закрыт
- **WHEN** задача запускает `cat`
- **THEN** `cat` получает конец ввода и выходит с кодом 0

#### Scenario: Потомок фоновой задачи получает остаток срока
- **WHEN** фоновая задача `sh -c` запустила потомка, который по `SIGTERM` завершается через 1 с (`trap 'sleep 1; exit 0' TERM`), и ждёт его, а затем вызывается `kill()`
- **THEN** корень выходит по `SIGTERM` сразу, потомок не получает `SIGKILL` и завершается сам, `kill()` завершается без ошибки не позже чем через 5 с (ENV-5), в таблице процессов не остаётся потомков корня (`local_background_shell_test.dart`, Dart VM, кроме Windows)

### Requirement: Проба процессов ОС
Ядро SHALL получать сведения ОС о процессах машины только через порт `ProcessProbe` (`codelab_agent_core`, поле `AgentCoreServices.processProbe`, по умолчанию `null`; итерация 2; design.md change `add-background-jobs`, D13.1; PKG-1). Порт — тот же, что lease §17.6.8 расширит полем `bootId` вместе со своим потребителем:
- `host` — имя этой машины;
- `pid` — pid этого процесса агента, источник поля `ownerPid` записей `job` (решение Q10, D13.8); `null`, если проба не проверяет жизнь процессов (`isAlive` без проверки) — тогда владелец не записывается;
- `isAlive(pid)` — жив ли процесс; ошибка проверки SHALL давать `true`;
- `startTime(pid)` — время старта в UTC с целыми секундами или `null`, если процесса нет или время недоступно;
- `terminateTree(pid)` — завершение процесса и его потомков (§4.6, шаг 6), не дольше 5 с до `SIGKILL` (ENV-5), в том числе для процесса, который не является дочерним; мёртвый `pid` НЕ SHALL давать ошибку. Ответ — `TreeTermination`: `attempted` (сигналы отправлены или процесса уже нет) или `protectedTarget`. Процесс самой пробы и его предки (до init включительно) НЕ SHALL получать сигналы: если `pid` — сам процесс, его предок или init, сигналы не отправляются вовсе и ответ — `protectedTarget`; иначе они исключаются из списка потомков (design.md change `add-background-jobs`, D13.9, мера 2). Если снимок таблицы процессов не получен или в нём нет pid самой пробы (снимок неполон), сигналы НЕ SHALL отправляться, а вызов SHALL завершаться ошибкой (D13.9, мера 7).

Состав порта в этом change — `host`, `pid`, `isAlive`, `startTime`, `terminateTree`; lease добавит только `bootId`. Ядро SHALL ждать `isAlive` и `startTime` не дольше 5 с по `Clock` хоста; истечение срока трактуется как ошибка (`true` и `null` соответственно; D13.9).

`LocalProcessProbe` пакета `codelab_agent_io` (конструктор без аргументов, экспорт из бареля) SHALL реализовывать порт: `host` — имя хоста ОС; на macOS и Linux `startTime` — по `ps -o lstart=` в локали `C`. `pid` на macOS и Linux — pid текущего процесса. `ps` и `kill` SHALL запускаться по абсолютному пути — первому существующему из `/bin/ps`, `/usr/bin/ps` и `/bin/kill`, `/usr/bin/kill` соответственно, а не поиском по `PATH`; то же правило поиска `ps` SHALL действовать в `ProcessTree` пакета `codelab_process`, которым агент останавливает `exec`, фоновые задачи и stdio MCP-серверы (spec process-tree-termination; design.md change `add-client-process-tree-termination`, D9). На Windows `terminateTree` пробы SHALL запускать `taskkill` только по абсолютному пути `%SystemRoot%\System32\taskkill.exe` (тем же правилом, что `ProcessTree`, spec process-tree-termination), а не поиском по имени; недопустимый `SystemRoot` или отсутствие файла SHALL давать ошибку без запуска (design.md change `add-client-process-tree-termination`, D6). Помощники снимка и сигналов пробы (`runTool`, `processParents`, `childrenOf`, `terminatePids`, поиск утилит) SHALL оставаться в `codelab_agent_io` со своим сроком 2 с (решения Q4, Q5 того change). Если `kill` из списка нет, `isAlive` SHALL давать `true`; если нет `ps`, `startTime` SHALL давать `null`, а `terminateTree` НЕ SHALL отправлять сигналы и завершается ошибкой. Снимок таблицы процессов (`ps -A -o …`) при ненулевом коде выхода `ps` SHALL давать ошибку, а не пустую или частичную таблицу. Каждый запуск `ps` и `kill` пробы SHALL ограничиваться собственным сроком 2 с: по истечении процесс `ps`/`kill` завершается, а вызов считается неудачным (`isAlive` → `true`, `startTime` → `null`, снимок — ошибка). Завершение потомков по pid (`terminatePids`) SHALL получать крайний срок и НЕ SHALL отправлять `SIGKILL` после него; `terminateTree(pid)` пробы передаёт срок 6,5 с от своего начала (D13.9, мера 9). Крайний срок и пауза перед `SIGKILL` SHALL отсчитываться по монотонным часам (`Stopwatch`), а не по настенным (`DateTime.now()`): перевод часов НЕ SHALL сокращать паузу или продлевать срок (раунд 3). На Windows `startTime` и `pid` SHALL всегда давать `null`, а `isAlive` — `true` без проверки: сирота там не опознаётся и не трогается (решение Q6), исход восстановления — `left` без `pid` в уведомлении (решение Q17 уточняет Q6). Хосты с `dart:io` (`codelab_embedded/io.dart`, `apps/codelab_agent`) SHALL передавать `LocalProcessProbe()`.

#### Scenario: Живой процесс
- **WHEN** проба спрашивает о только что запущенном `sleep 60`
- **THEN** `isAlive` — `true`, `startTime` не `null`, отличается от момента запуска меньше чем на 3 с и одинаково при двух вызовах (`process_probe_test.dart`, Dart VM, кроме Windows)

#### Scenario: Pid своего процесса
- **WHEN** проба спрашивается о `pid`
- **THEN** на macOS и Linux это pid текущего процесса (`pid` из `dart:io`) и `isAlive(probe.pid)` — `true`; на Windows — `null` (`process_probe_test.dart`)

#### Scenario: Мёртвый pid
- **WHEN** процесс вышел и исчез из таблицы процессов
- **THEN** `isAlive` — `false`, `startTime` — `null`, `terminateTree` завершается без ошибки

#### Scenario: Завершение не дочернего дерева
- **WHEN** `terminateTree` вызывается для процесса, порождённого не пробой, у которого есть внук
- **THEN** не живы ни процесс, ни внук

#### Scenario: Предок не завершается
- **WHEN** `terminateTree` вызывается для `pid` родителя процесса пробы (тест запускает процесс-посредник, который запускает пробу в дочернем процессе) или для `pid` самой пробы
- **THEN** сигналы не отправлены, ответ — `protectedTarget`: посредник, проба и соседние потомки посредника живы (`process_probe_test.dart`, Dart VM, кроме Windows)

#### Scenario: ps и kill по абсолютному пути
- **WHEN** в `PATH` процесса первым стоит каталог с исполняемыми файлами `ps` и `kill`, которые пишут метку в файл
- **THEN** `isAlive`, `startTime` и `terminateTree` дают прежние ответы, метки нет (`process_probe_test.dart`)

#### Scenario: Нет ps и kill из списка
- **WHEN** поиск исполняемых файлов не нашёл ни одного пути из списка (тест подменяет список через внутренний API `src/`; публичный конструктор `LocalProcessProbe()` остаётся без аргументов)
- **THEN** `isAlive` — `true`, `startTime` — `null`, `terminateTree` сигналов не отправляет и завершается ошибкой (`process_probe_seams_test.dart`)

#### Scenario: Разбор lstart
- **WHEN** разбирается вывод `ps -o lstart=` — день с ведущим пробелом (`Tue Oct  7 08:02:00 2026`), двузначный день, лишние пробелы и перевод строки, незнакомый месяц, неполная строка
- **THEN** первые три дают время в UTC с целыми секундами, последние два — `null` (`process_probe_seams_test.dart`)

#### Scenario: Снимок таблицы неполон или не получен
- **WHEN** проба собрана через `LocalProcessProbe.withToolPaths` с `ps`, который даёт пустой вывод с кодом 0, а затем с `ps`, который выходит с ненулевым кодом, и вызывается `terminateTree` для живого процесса, порождённого тестом
- **THEN** в обоих случаях сигналы не отправлены, процесс жив, вызов завершается ошибкой; `processParents` с `ps`, выходящим с ненулевым кодом, бросает `ProcessException` (`process_probe_seams_test.dart`, Dart VM, кроме Windows)

#### Scenario: Зависший ps и крайний срок
- **WHEN** `ps`, подложенный через внутренний API, не завершается; затем `terminatePids` вызывается с крайним сроком, который истекает раньше конца паузы перед `SIGKILL`, для процесса, игнорирующего `SIGTERM`
- **THEN** `isAlive`/`startTime`/снимок дают безопасный ответ или ошибку через 2 с, зависший `ps` завершён (`process_probe_seams_test.dart`); `terminatePids` после крайнего срока `SIGKILL` не отправляет, процесс жив, вызов завершается ошибкой (`process_tree_test.dart`)

### Requirement: Остановка своего процесса без обхода дерева
Остановка процесса, запущенного самим агентом, — `exec` по таймауту и отмене, `kill()` фоновой задачи `LocalExecutionEnv` и закрытие stdio MCP-сервера — SHALL останавливать корень и тогда, когда снимок таблицы процессов не получен (нет `ps` из списка, ненулевой код, срок): корень получает `SIGTERM`, после паузы — `SIGKILL` через handle процесса, а не по pid из таблицы (design.md change `add-background-jobs`, D13.9, мера 3; решение Q12 принимает потерю обхода потомков, но не остановки корня). Остановку выполняет `ProcessTree` пакета `codelab_process`: снимок не получен — его итог `snapshot: failed`; срок одного запуска `ps` — 500 мс, а чтения вне срока `grace` делят один бюджет 500 мс на операцию (spec process-tree-termination; design.md change `add-client-process-tree-termination`, D4, D5, D9). На Windows итог `snapshot: failed` даёт и отказ `taskkill.exe` — ненулевой код при живом корне, отказ запуска, превышение предела 2 с, недопустимый `SystemRoot`; корень тогда завершается `Process.kill` (D6). При этом:
- `LocalExecutionEnv.exec` SHALL возвращать обычный результат таймаута или отмены, а не исключение;
- если снимок не получен, `LocalExecutionEnv` (при `exec` по таймауту и отмене и при `kill()` фоновой задачи) SHALL писать `exec.tree_walk_failed` (warning) в логгер, переданный хостом необязательным параметром конструктора `logger` (без логгера — лога нет); полей у лога нет — env не знает ни сессии, ни вызова, — текста ошибки и пути `ps` в нём НЕ SHALL быть (design.md change `add-background-jobs`, D13.9, мера 3);
- если при закрытии stdio MCP-сервера не получен снимок потомков или остановка дерева завершилась ошибкой снимка, `StdioProcessTransport` SHALL писать один лог `mcp.server.tree_walk_failed` (warning, `server` — имя сервера; без текста ошибки) на закрытие;
- `kill()` фоновой задачи после остановки корня SHALL завершаться типизированной ошибкой «потомки не обойдены» пакета `codelab_agent_io` (без текста ОС, пути `ps` и pid), а не `ProcessException`; менеджер пишет `job.kill_failed`, слот держится до выхода процесса — `agent-tools` «Сбой остановки — слот занят до выхода» (design.md change `add-client-process-tree-termination`, D9);
- закрытие stdio MCP-сервера SHALL закрывать stdin (EOF) независимо от ошибки снимка потомков и доводить остановку корня до конца;
- восстановление сирот (`ProcessProbe.terminateTree(pid)` по pid из журнала) без снимка сигналов НЕ SHALL отправлять (требование «Проба процессов ОС»).

#### Scenario: exec по таймауту без ps
- **WHEN** `exec` с таймаутом 1 с запускает `sh -c 'sleep 30'`, а снимок таблицы процессов завершается отказом (шов `ProcessTree`, внутренний API `src/`)
- **THEN** результат — обычный таймаут (`ExecError(timeout)`), исключения нет, процесс `sh` не жив; с переданным логгером записан `exec.tree_walk_failed` (warning) без полей и текста ошибки (`local_execution_env_tree_walk_log_test.dart`, Dart VM, кроме Windows)

#### Scenario: Фоновая задача без ps
- **WHEN** фоновая задача `sh -c 'trap "" TERM; sleep 30'` останавливается `kill()` при отказе снимка таблицы процессов (шов `ProcessTree`)
- **THEN** корень получил `SIGTERM`, затем `SIGKILL`, `exited` завершается, `kill()` завершается типизированной ошибкой, а не `ProcessException`, записан `exec.tree_walk_failed` (`local_background_shell_no_ps_test.dart`, Dart VM, кроме Windows)

#### Scenario: MCP-сервер без ps
- **WHEN** stdio MCP-сервер закрывается при отказе снимка таблицы процессов (шов `ProcessTree`)
- **THEN** сервер получает EOF, при игнорировании EOF — `SIGTERM` и `SIGKILL` корню; `close()` завершается без исключения; записан один `mcp.server.tree_walk_failed` с `server` и без текста ошибки (`stdio_process_transport_no_ps_test.dart`, Dart VM, кроме Windows)

#### Scenario: Фоновая задача на Windows при отказе taskkill
- **WHEN** `kill()` фоновой задачи выполняется на Windows (шов платформы `ProcessTree`), а `taskkill.exe` выходит с ненулевым кодом при живом корне
- **THEN** корень завершается `Process.kill`, `kill()` завершается типизированной ошибкой, записан `exec.tree_walk_failed` (`local_background_shell_no_ps_test.dart`)

#### Scenario: taskkill пробы по абсолютному пути
- **WHEN** `terminateTree` пробы выполняется на Windows (шов платформы, внутренний API `src/`) с `SystemRoot`, равным `C:\Windows`, а затем с пустым `SystemRoot`
- **THEN** в первом случае запускается `C:\Windows\System32\taskkill.exe`, во втором — ничего не запускается и вызов завершается ошибкой (`process_probe_seams_test.dart`)
