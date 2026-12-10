## ADDED Requirements

### Requirement: Порт BackgroundShell
Порт `ExecutionEnv` SHALL иметь опциональную возможность `BackgroundShell` с методом `spawn(command, BackgroundExecOptions)`, проверяемую через `is` (design.md change `add-background-jobs`, D3; `agent-core/17-9-background-commands.md` §17.9.2.1).

Правила:
- `spawn` SHALL возвращаться сразу после запуска процесса: `Ok(BackgroundProcess)` или `Err(ExecError)` с кодами `spawnFailed`, `shellUnavailable`, `outsideWorkspace`. Ожидаемые сбои — значения, а не исключения (ENV-1).
- Окружение и `cwd` процесса SHALL строиться так же, как у `Shell.exec` (allowlist §4.5, ENV-6); `stdin` процесса SHALL быть закрыт.
- `BackgroundProcess` SHALL давать `pid` (у процесса хоста), поток чанков вывода stdout и stderr в порядке поступления, `exited` (код или сигнал), идемпотентный `kill()` (завершение дерева процессов по §4.6, шаг 6, не дольше 5 с — ENV-5) и `release()`.
- Обёртки env (`BoundedEnv`, `ListingOverlayEnv`) SHALL реализовывать `BackgroundShell`, только если его реализует внутренний env, — то же правило, что для `DirectoryListing`, `BinaryFiles` и `PathResolver` (ENV-4). Для `ListingOverlayEnv` внутренний env — основной (`primary`); env листинга на возможность не влияет. Если внутренний env `BackgroundShell` не реализует, обёртка НЕ SHALL его реализовывать: проверка `is BackgroundShell` — единственный способ узнать возможность, и обёртка не должна давать на неё `true` без возможности.
- `BoundedEnv.spawn` SHALL проверять `cwd` тем же правилом, что `exec` (ENV-2): `cwd` вне корня даёт `Err(ExecError(outsideWorkspace))` без запуска процесса. `ListingOverlayEnv.spawn` SHALL передавать вызов основному (`primary`) env.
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
- `terminateTree(pid)` — завершение процесса и его потомков (§4.6, шаг 6), не дольше 5 с до `SIGKILL` (ENV-5), в том числе для процесса, который не является дочерним; мёртвый `pid` НЕ SHALL давать ошибку.

`LocalProcessProbe` пакета `codelab_agent_io` (конструктор без аргументов, экспорт из бареля) SHALL реализовывать порт: `host` — имя хоста ОС; на macOS и Linux `startTime` — по `ps -o lstart=` в локали `C`. `pid` на macOS и Linux — pid текущего процесса. На Windows `startTime` и `pid` SHALL всегда давать `null`, а `isAlive` — `true` без проверки: сирота там не опознаётся и не трогается, модель получает `pid` (решение Q6). Хосты с `dart:io` (`codelab_embedded/io.dart`, `apps/codelab_agent`) SHALL передавать `LocalProcessProbe()`.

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
