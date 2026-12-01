## ADDED Requirements

### Requirement: Перевод путей хоста и ядра
`codelab_agent_core` SHALL содержать единственный модуль перевода путей хоста в пути ядра и обратно — `HostPaths` (`lib/src/env/host_paths.dart`, экспорт из бареля) с вариантами `HostPaths.posix` и `HostPaths.windows`, который хост выбирает явно (design.md change `unify-host-paths`, D1, D2). Ядро и адаптеры НЕ SHALL переводить пути в обход `HostPaths`, а модуль SHALL использовать только явные контексты `package:path` (`p.posix`, `p.windows`), без стиля ОС процесса.

#### Scenario: Таблица не зависит от ОС процесса
- **WHEN** `host_paths_test.dart` с таблицей `host_paths_cases.dart` запускается на Linux и на Windows
- **THEN** все строки таблицы обоих вариантов дают одинаковый результат: стиль задаёт вариант `HostPaths`, а не ОС процесса

#### Scenario: Дифференциальная проверка нормализации ядра
- **WHEN** `posix_path_differential_test.dart` сравнивает `normalizePath('/r', x)` с `p.posix.normalize(p.posix.join('/r', x))` на таблице и сгенерированных путях из сегментов `a`, `.`, `..` и пустых
- **THEN** результаты совпадают; пути `~` и `~/…` исключены, у `normalizePath` для них `null` (design.md change `unify-host-paths`, D5)

### Requirement: Путь хоста Windows в путь ядра
`HostPaths.windows.toCore(hostPath)` SHALL возвращать `Result<String, HostPathError>`: `Ok` с путём ядра `/x/…` только для пути с корнем диска `X:\` или `X:/`, иначе `Err` с причиной `HostPathRejection` и исходной строкой; проверки SHALL идти в порядке таблицы D3 design.md change `unify-host-paths`, первая сработавшая решает.

#### Scenario: Путь с корнем диска
- **WHEN** `HostPaths.windows.toCore` получает `C:\proj`, `c:/proj`, `C:\proj\`, `C:/a\b`, `C:\`, `C:\Proj\Src`, `C:\a\.\b\..\c` и `C:\..\x`
- **THEN** результаты — `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/a/b')`, `Ok('/c')`, `Ok('/c/Proj/Src')`, `Ok('/c/a/c')` и `Ok('/c/x')`: буква диска в нижнем регистре, разделители `/` и `\` равнозначны, `.` и `..` вычисляются лексически (`..` у корня диска остаётся корнем), завершающий разделитель снимается, регистр остальных сегментов сохраняется (`host_paths_test.dart` по таблице `host_paths_cases.dart`)

#### Scenario: Отказы с причиной в порядке проверок
- **WHEN** `HostPaths.windows.toCore` получает `''`, `C:\a\0b` (с символом `\0`), `\?\C:\x`, `\.\pipe\x`, `\/?/C:/x`, `\server\share\x`, `//server/share/x`, `\foo`, `/foo`, `/c/proj`, `C:demo`, `C:`, `demo` и `.\demo`
- **THEN** результаты — `Err` с причинами `empty`, `nul`, `device`, `device`, `device`, `unc`, `unc`, `rootRelative`, `rootRelative`, `rootRelative`, `driveRelative`, `driveRelative`, `notAbsolute` и `notAbsolute`; у каждого `HostPathError.path` — исходная строка; префиксы устройств проверяются раньше UNC, UNC — раньше пути от корня текущего диска

### Requirement: Путь хоста POSIX в путь ядра
`HostPaths.posix.toCore(hostPath)` SHALL возвращать `Ok` с путём без изменений, если он начинается с `/` и не содержит `\0`, иначе `Err` с причиной `empty`, `nul` или `notAbsolute`.

#### Scenario: Путь Windows на POSIX-хосте
- **WHEN** `HostPaths.posix.toCore` получает `C:\proj`, `/work/demo/../x`, `work/demo`, `''` и `/a\0b` (с символом `\0`)
- **THEN** результаты — `Err(notAbsolute)`, `Ok('/work/demo/../x')` без нормализации, `Err(notAbsolute)`, `Err(empty)` и `Err(nul)`

### Requirement: Путь ядра в путь хоста
`HostPaths.toHost(corePath)` SHALL возвращать путь хоста или `null`, если путь ядра на этом хосте непредставим; для любого `h` с `toCore(h) == Ok(c)` SHALL выполняться `toHost(c) != null` и `toCore(toHost(c)!) == Ok(c)`.

#### Scenario: Обратный перевод Windows и круг
- **WHEN** `HostPaths.windows.toHost` получает `/c/proj/a.txt`, `/c`, `/`, `/foo` и `/server/share`, а затем для каждого `Ok(c)` таблицы проверяется `toCore(toHost(c)!)`
- **THEN** первые два дают `C:\proj\a.txt` и `C:\` (представим только путь, первый сегмент которого — одна ASCII-буква), остальные — `null`, а круг возвращает тот же `c` для всех строк таблицы

#### Scenario: Обратный перевод POSIX
- **WHEN** `HostPaths.posix.toHost` получает `/work/demo/a.txt` и `/`
- **THEN** результаты — те же строки без изменений

## MODIFIED Requirements

### Requirement: LocalExecutionEnv пакета codelab_agent_io
`LocalExecutionEnv` SHALL реализовывать `ExecutionEnv`, `DirectoryListing`, `BinaryFiles` и `PathResolver` поверх `dart:io` и проходить тот же контрактный набор, что `MemoryExecutionEnv`.

`exec` SHALL работать по §4.6 документа ядра:
1. Несуществующий `cwd` → `spawnFailed`.
2. Запуск через `/bin/sh -c` (на Windows `cmd.exe /d /s /c`) с `includeParentEnvironment: false`.
3. `stdin` закрывается сразу.
4. `stdout` и `stderr` читаются в общий кольцевой буфер не больше `outputByteLimit` байт; при переполнении отбрасывается начало и ставится `truncated`; каждый чанк уходит в `onOutput`.
5. Таймаут или отмена завершают дерево процессов: снимок таблицы процессов, `SIGTERM` всем потомкам одним проходом, до 2 с ожидания, `SIGKILL` оставшимся.

Управление SHALL возвращаться не позже чем через 5 с после сигнала (ENV-5).

Окружение процесса SHALL состоять только из базового набора §4.5 и `ExecOptions.env` (ENV-6). Базовый набор:
- `PATH`, `HOME`, `USER`, `LANG`, `LC_ALL`, `TMPDIR`, `SHELL` — значения хоста, если заданы;
- фиксированные `TERM=dumb`, `PAGER=cat`, `GIT_PAGER=cat`, `GIT_TERMINAL_PROMPT=0`.

Пути хоста SHALL переводиться в пути ядра и обратно только через `HostPaths` (requirement «Перевод путей хоста и ядра»). Вариант задаёт параметр конструктора `hostPaths`; по умолчанию — `localHostPaths` (`HostPaths.windows` на Windows, иначе `HostPaths.posix`; design.md change `unify-host-paths`, D6, D7). Методы `ExecutionEnv`, `DirectoryListing`, `BinaryFiles`, `PathResolver` и `ExecOptions.cwd` SHALL принимать только пути ядра; относительный путь берётся от `cwd`.

Конструктор SHALL принимать `cwd`:
- пути ядра (начинается с `/`) — как есть;
- пути хоста — через `HostPaths.toCore`; отказ — `ArgumentError` с причиной.

Конструктор НЕ SHALL обращаться к файловой системе. Если путь ядра непредставим на хосте (`toHost` → `null`), файловая операция SHALL возвращать `Err(FileError(unsupported, path))`, а `exec` — `Err(ExecError(spawnFailed, message: 'path is not representable on this host'))`, до обращения к диску. Пути, которые `LocalExecutionEnv` возвращает (`FileStat.path`, `realpath`), SHALL быть путями ядра. Путь ОС, который `HostPaths.toCore` отклоняет (например UNC от `resolveSymbolicLinks`), SHALL давать `Err(FileError(unsupported, path))`, а не путь в форме хоста.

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
- **THEN** путь считается относительным от `cwd` (`/c/proj/C:\proj`), и результат — ошибка, а не `stat` каталога `C:\proj` (`local_execution_env_test.dart`)

#### Scenario: Непредставимый путь ядра
- **WHEN** `LocalExecutionEnv` с `hostPaths: HostPaths.windows` получает `readText('/server/share/a.txt')` или `exec` с `ExecOptions.cwd: '/'`
- **THEN** результат — `Err(FileError(unsupported))` или `Err(ExecError(spawnFailed))`, к файловой системе обращений нет

#### Scenario: Конструктор принимает обе формы cwd
- **WHEN** `LocalExecutionEnv` с `hostPaths: HostPaths.windows` создаётся с `cwd` `C:\proj`, `/c/proj` и `/`
- **THEN** `cwd` — `/c/proj`, `/c/proj` и `/`, обращений к файловой системе нет; `cwd: 'C:proj'` даёт `ArgumentError` с причиной `driveRelative`
