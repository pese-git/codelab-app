## ADDED Requirements

### Requirement: Порт BackgroundShell
Порт `ExecutionEnv` SHALL иметь опциональную возможность `BackgroundShell` с методом `spawn(command, BackgroundExecOptions)`, проверяемую через `is` (design.md change `add-background-jobs`, D3; `agent-core/17-9-background-commands.md` §17.9.2.1).

Правила:
- `spawn` SHALL возвращаться сразу после запуска процесса: `Ok(BackgroundProcess)` или `Err(ExecError)` с кодами `spawnFailed`, `shellUnavailable`, `outsideWorkspace`. Ожидаемые сбои — значения, а не исключения (ENV-1).
- Окружение и `cwd` процесса SHALL строиться так же, как у `Shell.exec` (allowlist §4.5, ENV-6); `stdin` процесса SHALL быть закрыт.
- `BackgroundProcess` SHALL давать `pid` (у процесса хоста), поток чанков вывода stdout и stderr в порядке поступления, `exited` (код или сигнал), идемпотентный `kill()` (завершение дерева процессов по §4.6, шаг 6, не дольше 5 с — ENV-5) и `release()`.
- `BoundedEnv` и `ListingOverlayEnv` SHALL реализовывать `BackgroundShell` всегда. `BoundedEnv.spawn` SHALL проверять `cwd` тем же правилом, что `exec` (ENV-2): `cwd` вне корня даёт `Err(ExecError(outsideWorkspace))` без запуска процесса. `ListingOverlayEnv` SHALL передавать вызов основному (`primary`) env.
- Если внутренний env `BackgroundShell` не реализует, обёртки SHALL возвращать `Err(ExecError(shellUnavailable, message: 'background commands are not available'))`, не запуская процесс.
- `MemoryExecutionEnv` НЕ SHALL реализовывать `BackgroundShell`.
- Ядро НЕ SHALL знать механизм ОС: в `codelab_agent_core` нет `dart:io` и `Platform` (PKG-1).

#### Scenario: Обёртка проверяет cwd
- **WHEN** `BoundedEnv.wrap` оборачивает фейковый env с `BackgroundShell`, и `spawn` вызывается с `cwd` `../outside`, а затем с `cwd` `sub`
- **THEN** первый вызов даёт `Err(ExecError(outsideWorkspace))`, внутренний `spawn` не вызывался; второй доходит до внутреннего env с абсолютным `cwd` внутри корня (`bounded_env_test.dart`)

#### Scenario: Внутренний env без возможности
- **WHEN** `BoundedEnv.wrap` оборачивает `MemoryExecutionEnv`, и вызывается `spawn`
- **THEN** результат — `Err(ExecError(shellUnavailable))` с сообщением `background commands are not available`

#### Scenario: Проброс через ListingOverlayEnv
- **WHEN** `ListingOverlayEnv` собран над основным env с `BackgroundShell` и вызывается `spawn`
- **THEN** вызов получает основной env, а не env листинга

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
