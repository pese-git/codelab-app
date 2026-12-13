## ADDED Requirements

### Requirement: Порт BackgroundShell
Порт `ExecutionEnv` SHALL иметь опциональную возможность `BackgroundShell` с методом `spawn(command, BackgroundExecOptions)`, проверяемую через `is` (design.md change `add-background-jobs`, D3; `agent-core/17-9-background-commands.md` §17.9.2.1).

Правила:
- `spawn` SHALL возвращаться сразу после запуска процесса: `Ok(BackgroundProcess)` или `Err(ExecError)` с кодами `spawnFailed`, `shellUnavailable`, `outsideWorkspace`. Ожидаемые сбои — значения, а не исключения (ENV-1).
- Окружение и `cwd` процесса SHALL строиться так же, как у `Shell.exec` (allowlist §4.5, ENV-6); `stdin` процесса SHALL быть закрыт.
- `BackgroundProcess` SHALL давать `pid` (у процесса хоста), поток чанков вывода stdout и stderr в порядке поступления, `exited` (код или сигнал), идемпотентный `kill()` (завершение дерева процессов по §4.6, шаг 6, не дольше 5 с — ENV-5) и `release()`.
- Обёртки env (`BoundedEnv`, `ListingOverlayEnv`) SHALL реализовывать `BackgroundShell`, только если его реализует внутренний env, — то же правило, что для `DirectoryListing`, `BinaryFiles` и `PathResolver` (ENV-4). Для `ListingOverlayEnv` внутренний env — основной (`primary`); env листинга на возможность не влияет. Если внутренний env `BackgroundShell` не реализует, обёртка НЕ SHALL его реализовывать: проверка `is BackgroundShell` — единственный способ узнать возможность, и обёртка не должна давать на неё `true` без возможности.
- `BoundedEnv.spawn` SHALL проверять `cwd` тем же правилом, что `exec` (ENV-2): `cwd` вне корня даёт `Err(ExecError(outsideWorkspace))` без запуска процесса. `ListingOverlayEnv.spawn` SHALL передавать вызов основному (`primary`) env.
- С итерации 3 `BackgroundProcess` SHALL давать `kind` (`local` или `terminal`) и `snapshot()`. У `terminal` (env клиента ACP) вывод и выход SHALL браться только из `snapshot()` (ответ `terminal/output`: вывод, `truncated`, выход), поток чанков пуст, а `exited` SHALL завершаться только значением `ExecExit.lost()` — при разрыве соединения, создавшего терминал; после разрыва процесс НЕ SHALL отправлять запросы `terminal/*`. У `local` `snapshot()` не используется, а `exited` никогда не даёт `lost` (design.md change `add-background-jobs`, D15.2).
- `MemoryExecutionEnv` НЕ SHALL реализовывать `BackgroundShell`.
- Ядро НЕ SHALL знать механизм ОС: в `codelab_agent_core` нет `dart:io` и `Platform` (PKG-1).

#### Scenario: Обёртка проверяет cwd
- **WHEN** `BoundedEnv.wrap` оборачивает фейковый env с `BackgroundShell`, и `spawn` вызывается с `cwd` `../outside`, а затем с `cwd` `sub`
- **THEN** первый вызов даёт `Err(ExecError(outsideWorkspace))`, внутренний `spawn` не вызывался; второй доходит до внутреннего env с абсолютным `cwd` внутри корня (`bounded_env_test.dart`)

#### Scenario: Внутренний env без возможности
- **WHEN** `BoundedEnv.wrap` оборачивает `MemoryExecutionEnv`
- **THEN** результат не реализует `BackgroundShell` (`is BackgroundShell` — `false`), а прочие возможности выбираются, как до change (`bounded_env_test.dart`)

#### Scenario: Проброс через ListingOverlayEnv
- **WHEN** `ListingOverlayEnv` собран над основным env с `BackgroundShell` и env листинга без `BackgroundShell`, и вызывается `spawn`
- **THEN** результат реализует `BackgroundShell`, вызов получает основной env, а не env листинга (`listing_overlay_env_test.dart`)

#### Scenario: ListingOverlayEnv над env без возможности
- **WHEN** `ListingOverlayEnv` собран над основным env без `BackgroundShell` (как `AcpClientExecutionEnv` у `serve --stdio` без `--local-exec`) и env листинга с `BackgroundShell` (как `LocalExecutionEnv`)
- **THEN** результат не реализует `BackgroundShell`, а `DirectoryListing` реализует, как до change; сессия над ним фонового режима не получает (`listing_overlay_env_test.dart`)

### Requirement: Фоновый запуск в LocalExecutionEnv
`LocalExecutionEnv` пакета `codelab_agent_io` SHALL реализовывать `BackgroundShell` (design.md change `add-background-jobs`, D3):
- запуск — тем же shell и с тем же окружением, что `exec`; `stdin` закрыт сразу после запуска;
- каталог, непредставимый на хосте или несуществующий, SHALL давать `Err(ExecError(spawnFailed))` без запуска, как у `exec`;
- `chunks` — декодированный UTF-8 (`allowMalformed`) вывод stdout и stderr в порядке поступления;
- `kill()` SHALL завершать дерево процессов функцией `terminateTree` (§4.6, шаг 6) и быть идемпотентным: повторный вызов ждёт ту же остановку и сигналов не шлёт;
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

### Requirement: Проба процессов ОС
Ядро SHALL получать сведения ОС о процессах машины только через порт `ProcessProbe` (`codelab_agent_core`, поле `AgentCoreServices.processProbe`, по умолчанию `null`; итерация 2; design.md change `add-background-jobs`, D13.1; PKG-1). Порт — тот же, что lease §17.6.8 расширит полем `bootId` вместе со своим потребителем:
- `host` — имя этой машины;
- `pid` — pid этого процесса агента, источник поля `ownerPid` записей `job` (решение Q10, D13.8); `null`, если проба не проверяет жизнь процессов (`isAlive` без проверки) — тогда владелец не записывается;
- `isAlive(pid)` — жив ли процесс; ошибка проверки SHALL давать `true`;
- `startTime(pid)` — время старта в UTC с целыми секундами или `null`, если процесса нет или время недоступно;
- `terminateTree(pid)` — завершение процесса и его потомков (§4.6, шаг 6), не дольше 5 с до `SIGKILL` (ENV-5), в том числе для процесса, который не является дочерним; мёртвый `pid` НЕ SHALL давать ошибку. Ответ — `TreeTermination`: `attempted` (сигналы отправлены или процесса уже нет) или `protectedTarget`. Процесс самой пробы и его предки (до init включительно) НЕ SHALL получать сигналы: если `pid` — сам процесс, его предок или init, сигналы не отправляются вовсе и ответ — `protectedTarget`; иначе они исключаются из списка потомков (design.md change `add-background-jobs`, D13.9, мера 2). Если снимок таблицы процессов не получен или в нём нет pid самой пробы (снимок неполон), сигналы НЕ SHALL отправляться, а вызов SHALL завершаться ошибкой (D13.9, мера 7).

Состав порта в этом change — `host`, `pid`, `isAlive`, `startTime`, `terminateTree`; lease добавит только `bootId`. Ядро SHALL ждать `isAlive` и `startTime` не дольше 5 с по `Clock` хоста; истечение срока трактуется как ошибка (`true` и `null` соответственно; D13.9).

`LocalProcessProbe` пакета `codelab_agent_io` (конструктор без аргументов, экспорт из бареля) SHALL реализовывать порт: `host` — имя хоста ОС; на macOS и Linux `startTime` — по `ps -o lstart=` в локали `C`. `pid` на macOS и Linux — pid текущего процесса. `ps` и `kill` SHALL запускаться по абсолютному пути — первому существующему из `/bin/ps`, `/usr/bin/ps` и `/bin/kill`, `/usr/bin/kill` соответственно, а не поиском по `PATH`; то же правило поиска `ps` SHALL действовать в построении дерева процессов (`process_tree.dart`), общем с остановкой `exec` и stdio MCP-серверов. Если `kill` из списка нет, `isAlive` SHALL давать `true`; если нет `ps`, `startTime` SHALL давать `null`, а `terminateTree` НЕ SHALL отправлять сигналы и завершается ошибкой. Снимок таблицы процессов (`ps -A -o …`) при ненулевом коде выхода `ps` SHALL давать ошибку, а не пустую или частичную таблицу. Каждый запуск `ps` и `kill` SHALL ограничиваться собственным сроком 2 с: по истечении процесс `ps`/`kill` завершается, а вызов считается неудачным (`isAlive` → `true`, `startTime` → `null`, снимок — ошибка). Завершение потомков по pid (`terminatePids`) SHALL получать крайний срок и НЕ SHALL отправлять `SIGKILL` после него; `terminateTree(pid)` пробы передаёт срок 6,5 с от своего начала (D13.9, мера 9). Крайний срок и пауза перед `SIGKILL` SHALL отсчитываться по монотонным часам (`Stopwatch`), а не по настенным (`DateTime.now()`): перевод часов НЕ SHALL сокращать паузу или продлевать срок (раунд 3). На Windows `startTime` и `pid` SHALL всегда давать `null`, а `isAlive` — `true` без проверки: сирота там не опознаётся и не трогается (решение Q6), исход восстановления — `left` без `pid` в уведомлении (решение Q17 уточняет Q6). Хосты с `dart:io` (`codelab_embedded/io.dart`, `apps/codelab_agent`) SHALL передавать `LocalProcessProbe()`.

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
Остановка процесса, запущенного самим агентом, — `exec` по таймауту и отмене, `kill()` фоновой задачи `LocalExecutionEnv` и закрытие stdio MCP-сервера — SHALL останавливать корень и тогда, когда снимок таблицы процессов не получен (нет `ps` из списка, ненулевой код, срок): корень получает `SIGTERM`, после паузы — `SIGKILL` через handle процесса, а не по pid из таблицы (design.md change `add-background-jobs`, D13.9, мера 3; решение Q12 принимает потерю обхода потомков, но не остановки корня). При этом:
- `LocalExecutionEnv.exec` SHALL возвращать обычный результат таймаута или отмены, а не исключение;
- если снимок не получен, `LocalExecutionEnv` (при `exec` по таймауту и отмене и при `kill()` фоновой задачи) SHALL писать `exec.tree_walk_failed` (warning) в логгер, переданный хостом необязательным параметром конструктора `logger` (без логгера — лога нет); полей у лога нет — env не знает ни сессии, ни вызова, — текста ошибки и пути `ps` в нём НЕ SHALL быть (design.md change `add-background-jobs`, D13.9, мера 3);
- если при закрытии stdio MCP-сервера не получен снимок потомков или остановка дерева завершилась ошибкой снимка, `StdioProcessTransport` SHALL писать один лог `mcp.server.tree_walk_failed` (warning, `server` — имя сервера; без текста ошибки) на закрытие;
- `kill()` фоновой задачи после остановки корня SHALL завершаться ошибкой снимка (менеджер пишет `job.kill_failed`, слот держится до выхода процесса — `agent-tools` «Сбой остановки — слот занят до выхода»);
- закрытие stdio MCP-сервера SHALL закрывать stdin (EOF) независимо от ошибки снимка потомков и доводить остановку корня до конца;
- восстановление сирот (`ProcessProbe.terminateTree(pid)` по pid из журнала) без снимка сигналов НЕ SHALL отправлять (требование «Проба процессов ОС»).

#### Scenario: exec по таймауту без ps
- **WHEN** `exec` с таймаутом 1 с запускает `sh -c 'sleep 30'`, а поиск `ps` подменён на несуществующий путь (внутренний API `src/`)
- **THEN** результат — обычный таймаут (`ExecError(timeout)`), исключения нет, процесс `sh` не жив; с переданным логгером записан `exec.tree_walk_failed` (warning) без полей и текста ошибки (`process_tree_test.dart`, Dart VM, кроме Windows)

#### Scenario: Фоновая задача без ps
- **WHEN** фоновая задача `sh -c 'trap "" TERM; sleep 30'` останавливается `kill()` при подменённом на несуществующий путь `ps`
- **THEN** корень получил `SIGTERM`, затем `SIGKILL`, `exited` завершается, `kill()` завершается ошибкой, записан `exec.tree_walk_failed` (`local_background_shell_no_ps_test.dart`, Dart VM, кроме Windows)

#### Scenario: MCP-сервер без ps
- **WHEN** stdio MCP-сервер закрывается при подменённом на несуществующий путь `ps`
- **THEN** сервер получает EOF, при игнорировании EOF — `SIGTERM` и `SIGKILL` корню; `close()` завершается без исключения; записан один `mcp.server.tree_walk_failed` с `server` и без текста ошибки (`stdio_process_transport_no_ps_test.dart`, Dart VM, кроме Windows)
