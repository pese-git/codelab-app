# agent-execution-env Specification

## Purpose
Окружение исполнения Dart-агента: порт `ExecutionEnv` с ошибками как значениями `Result`, граница рабочей папки `BoundedEnv`, `MemoryExecutionEnv` для тестов и web и `LocalExecutionEnv` пакета `codelab_agent_io` для файловой системы и процессов хоста. Инструменты работают только через этот порт, поэтому ядро остаётся без `dart:io` (`agent-core-architecture` §4).
## Requirements
### Requirement: Порт ExecutionEnv и ошибки как значения
Ядро SHALL обращаться к файлам и процессам только через порт `ExecutionEnv`, который объединяет `FileSystem` (`cwd`, `readText(path, {line, limit})`, `writeText`, `stat`) и `Shell` (`exec(command, ExecOptions)`). Опциональные возможности `DirectoryListing`, `BinaryFiles` и `PathResolver` SHALL проверяться через `is`.

Ожидаемые ошибки SHALL возвращаться значениями `Err(FileError)` и `Err(ExecError)` с кодом из `FileErrorCode` и `ExecErrorCode`, а не исключениями (ENV-1).

Семантика методов:
- пути на входе — абсолютные или относительные `cwd`, на выходе — абсолютные нормализованные;
- `readText` отдаёт строки с номера `line` (с 1), не больше `limit`; невалидный UTF-8 → `notText`; каталог → `isDirectory`;
- `writeText` создаёт недостающих родителей;
- ненулевой код возврата `exec` — это `Ok(ExecResult(exitCode: N))`.

#### Scenario: Ненулевой код — данные, а не ошибка
- **WHEN** команда завершается с кодом 1
- **THEN** `exec` возвращает `Ok` с `exitCode: 1` и выводом команды

#### Scenario: Ожидаемая ошибка не бросает
- **WHEN** `readText` вызывается для несуществующего файла, для каталога и для файла с невалидным UTF-8
- **THEN** возвращаются `Err` с кодами `notFound`, `isDirectory` и `notText`, и ни один вызов не бросает исключение

### Requirement: Граница рабочей папки BoundedEnv
Ни один инструмент НЕ SHALL получать базовый env в обход `BoundedEnv` (ENV-2). `BoundedEnv.wrap(inner, root)` SHALL проверять путь каждой операции по алгоритму §4.4 документа ядра:

1. Путь нормализуется: `~` и `~/` отклоняются, относительный путь приклеивается к `cwd`, `.` и пустые сегменты выбрасываются, `..` снимает сегмент.
2. Если внутренний env реализует `PathResolver`, разрешается самый длинный существующий префикс пути. Если `stat` этого префикса прошёл, а `realpath` вернул `Err` (любой код, в том числе `unsupported` — результат непредставим в ядре: UNC, `\\?\Volume{…}`), путь SHALL отклоняться, а НЕ SHALL проверяться лексически (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»). Это относится и к корню: если корень существует, а его `realpath` не удался, ни одна цель под ним не принимается.
3. Путь принимается, только если его **сегменты** начинаются с сегментов корня.
4. Отклонённый путь даёт `Err(FileError(outsideWorkspace, p))` до любого обращения к внутреннему env для этой операции (ENV-3).

Внутреннему env SHALL передаваться нормализованный путь `abs`, а не разрешённый `real`. Для `exec` проверяется `ExecOptions.cwd`, а содержимое команды — нет.

`wrap` SHALL возвращать обёртку, которая реализует опциональную возможность, только если её реализует внутренний env. Путь для `listDir` и `readBytes` SHALL проверяться так же (ENV-4). Записи-ссылки из `listDir`, разрешающиеся вне корня, остаются в списке как `FileType.link`, а последующие операции с ними отклоняются.

#### Scenario: Соседний каталог с общим префиксом
- **WHEN** при корне `/proj` запрашивается `/proj_evil/x`
- **THEN** результат — `outsideWorkspace`, внутренний env не получает ни одного вызова (`bounded_env_test.dart: rejects sibling directory with shared prefix`)

#### Scenario: Таблица §4.4
- **WHEN** при корне `/proj` проверяются `src/a.dart`, `/proj`, `../x`, `src/../../etc/passwd`, `~/.ssh/id_rsa`, `./a//b/./c`
- **THEN** приняты `src/a.dart`, `/proj` и `./a//b/./c` (как `/proj/a/b/c`), остальные отклонены с `outsideWorkspace`

#### Scenario: Пути Windows после приведения
- **WHEN** при корне `/c/proj` (из `C:\proj`) проверяются `/c/proj2/x` и `/c/proj/../proj2/x`
- **THEN** оба пути отклонены с `outsideWorkspace`

#### Scenario: Ссылка наружу и новый файл за ссылкой внутрь
- **WHEN** внутренний env реализует `PathResolver`, `/proj/link` ведёт на `/etc`, а `/proj/docs` — на `/proj/site/docs`
- **THEN** `link/passwd` отклоняется, а `docs/new/file.md` в несуществующем каталоге принимается

#### Scenario: Ошибка realpath существующего пути
- **WHEN** внутренний env — фейк с `PathResolver` при корне `/proj`: `/proj/j` существует (`stat` — `Ok`), а `realpath('/proj/j')` возвращает `Err(FileError(unsupported))`; запрашиваются `readText('j/a.txt')` и `writeText('j/new.txt', …)` для ещё не созданного файла
- **THEN** оба результата — `Err(FileError(outsideWorkspace))`, внутренний env не получает ни `readText`, ни `writeText`, а `src/a.dart`, где `realpath` работает, по-прежнему принимается (`bounded_env_test.dart`, идёт на любой ОС)

#### Scenario: Ошибка realpath корня
- **WHEN** у того же фейка корень `/proj` существует, а `realpath('/proj')` возвращает `Err(FileError(unsupported))`; запрашивается `writeText('src/new.dart', …)`
- **THEN** результат — `Err(FileError(outsideWorkspace))`, а не проверка по лексическому корню

#### Scenario: Обёртка не выдумывает возможностей
- **WHEN** `BoundedEnv.wrap` получает env без `DirectoryListing`
- **THEN** результат не реализует `DirectoryListing`; для env с ним — реализует и проверяет путь

### Requirement: MemoryExecutionEnv
`MemoryExecutionEnv` SHALL хранить файлы в памяти по абсолютным POSIX-путям, всегда иметь каталоги `/` и `cwd` и реализовывать `DirectoryListing`. Поведение:
- `writeText` создаёт предков; если предок — файл, результат `notDirectory`;
- `readText` декодирует UTF-8 строго, срез `line`/`limit` идёт по `\n`;
- `listDir` возвращает прямых потомков в лексикографическом порядке;
- `modified` берётся из `Clock` хоста;
- `exec` → `Err(ExecError(shellUnavailable, message: 'shell is not available on this platform'))`.

`PathResolver` НЕ SHALL реализовываться.

#### Scenario: Общий контрактный набор
- **WHEN** контрактный набор `execution_env_contract.dart` (чтение диапазона строк, запись с созданием родителей, `notFound`, `isDirectory`, `notText`) прогоняется на `MemoryExecutionEnv`
- **THEN** все проверки проходят без исключений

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

### Requirement: ListingOverlayEnv
`ListingOverlayEnv(primary, listing)` SHALL реализовывать `ExecutionEnv` и `DirectoryListing`: `listDir` и `stat` берутся у `listing`, остальные операции (`readText`, `writeText`, `exec`) — у `primary`. `stat` локальный, потому что в ACP нет метода stat и каталог через клиента не проверить (design.md, D15). Сессия оборачивает его в `BoundedEnv` целиком, поэтому граница рабочей папки одна для обоих env (§4.7, §10.4 документа ядра; design.md change `add-dart-agent-acp-server`, D5).

Хост ACP-сервера передаёт `listing`, только когда клиент и агент работают на одной машине (stdio) и файлы с командами идут через клиента. Если хост передаёт `localEnv` (встроенный агент, `codelab-agent serve --local-exec`), `ListingOverlayEnv` не используется: листинг даёт сам `localEnv` (design.md change `add-agent-remote-exec`, D5). Без `listing` и без `localEnv` `ls` и `search` выключены с причиной.

#### Scenario: Листинг локально, чтение через клиента
- **WHEN** `ls` и `read` вызываются над `ListingOverlayEnv(fakeClientEnv, memoryEnv)`
- **THEN** `ls` возвращает содержимое `memoryEnv` без запросов к клиенту, а `read` идёт в `fakeClientEnv`

#### Scenario: Граница общая
- **WHEN** `ls` вызывается с путём вне `cwd` сессии над `BoundedEnv(ListingOverlayEnv(...))`
- **THEN** вызов отклоняется `outsideWorkspace` до обращения к `listing`

### Requirement: Корни только для чтения
`BoundedEnv.wrap(inner, root, {readOnlyRoots, readOnlyFs, execInReadOnlyRoots})` SHALL принимать необязательные корни только для чтения, файловую систему для них и признак, что внутренний env исполняет команды на той же машине, что `readOnlyFs` (`agent-core-architecture` §4.4, §17.2.3; design.md change `add-agent-skills`, D5; решения пользователя Q4, Q17, Q23; SKL-9):
1. корни `readOnlyRoots` SHALL нормализоваться и разрешаться `realpath` через `readOnlyFs` один раз при создании обёртки;
2. операции чтения (`readText`, `readBytes`, `stat`, `listDir`) SHALL принимать путь, если его разрешённая форма лежит в `root` **или** в одном из `readOnlyRoots` по правилу сегментов §4.4; путь в `readOnlyRoots` SHALL уходить в `readOnlyFs`, а не во внутренний env;
3. запись, правка и удаление SHALL приниматься только в `root`; путь в `readOnlyRoots` для них — `Err(FileError(outsideWorkspace, p))` до обращения к любому env (ENV-3);
4. `ExecOptions.cwd` в `readOnlyRoots` SHALL приниматься и передаваться внутреннему env, только если `execInReadOnlyRoots == true`; иначе — `Err(FileError(outsideWorkspace, p))` до обращения к env. Содержимое команды, как и прежде, не проверяется (запись командой ловит политика разрешений, PERM-11);
5. без `readOnlyFs` `readOnlyRoots` SHALL игнорироваться: поведение — как у `wrap(inner, root)`;
6. ссылка из корня только для чтения, ведущая за его пределы, SHALL отклоняться так же, как ссылка из `root`.

Обёртка SHALL реализовывать опциональную возможность, только если её реализует внутренний env (ENV-4); для путей в `readOnlyRoots` — только если её реализует и `readOnlyFs`.

В `readOnlyRoots` рантайм SHALL класть только канонические каталоги загруженных навыков, лежащие вне `root` и не содержащие его: каталог навыка внутри рабочей папки остаётся обычной частью `root`, и правку в нём решает PERM-11, а сессия, открытая внутри каталога навыка, правит его как рабочую папку (design.md change `add-agent-skills`, D17). Рантайм SHALL ставить `execInReadOnlyRoots: true`, только если env сессии исполняет команды на машине агента (локальное окружение встроенного агента, `AcpServerConfig.localEnv`); у env клиента ACP (`AcpClientExecutionEnv`) — `false`: клиент ограничивает `cwd` `terminal/create` рабочей папкой сессии (`AGENTS.md` §10), и запрос с `cwd` в каталоге агента он отклонит. Подсказку SHALL давать инструмент `exec` до вызова env: он сравнивает `cwd` с `readOnlyRoots` сессии и при `execInReadOnlyRoots == false` возвращает модели ошибку инструмента с подсказкой запустить скрипт по абсолютному пути с `cwd` рабочей папки (capability `agent-skills`, «Сопутствующие файлы и скрипты навыка»; решение Q23 (а)); `BoundedEnv` при этом остаётся последним рубежом и различать причины `outsideWorkspace` не обязан. Клиенту запрос не отправляется, containment клиента не меняется.

#### Scenario: Чтение и запись в корне только для чтения
- **WHEN** при корне `/proj` и `readOnlyRoots: [/home/u/.codelab/skills/notes]` выполняются `readText` и `writeText` по пути `/home/u/.codelab/skills/notes/ref.md`
- **THEN** чтение возвращает содержимое из `readOnlyFs`, внутренний env вызова не получил; запись — `outsideWorkspace`, ни один env вызова не получил

#### Scenario: Соседи корня только для чтения недоступны
- **WHEN** при тех же корнях читаются `/home/u/.codelab/config.yaml` и `/home/u/.codelab/skills/other/SKILL.md`
- **THEN** оба — `outsideWorkspace`

#### Scenario: cwd команды в каталоге навыка
- **WHEN** `exec` получает `ExecOptions.cwd` `/home/u/.codelab/skills/notes`; в первом варианте `execInReadOnlyRoots: true`, во втором — `false`
- **THEN** в первом варианте (локальное исполнение, решение Q17) команда передана внутреннему env с этим `cwd`; во втором (env клиента ACP) — `outsideWorkspace` до обращения к внутреннему env, `terminal/create` не отправляется

#### Scenario: Ссылка наружу из корня только для чтения
- **WHEN** `/home/u/.codelab/skills/notes/link` ведёт на `/etc`, и читается `link/passwd`
- **THEN** результат — `outsideWorkspace`

#### Scenario: Сессия внутри каталога навыка
- **WHEN** сессия открыта в `/home/u/.codelab/skills/notes/scripts`, а навык `notes` загружен из `/home/u/.codelab/skills/notes`
- **THEN** этот каталог не входит в `readOnlyRoots`, и `writeText('/home/u/.codelab/skills/notes/scripts/a.py', …)` уходит во внутренний env как запись в рабочей папке (критичность правки решает PERM-11)

### Requirement: Перевод путей хоста и ядра
`codelab_agent_core` SHALL содержать единственный модуль перевода путей хоста в пути ядра и обратно — `HostPaths` (`lib/src/env/host_paths.dart`, экспорт из бареля) с вариантами `HostPaths.posix` и `HostPaths.windows`, который хост выбирает явно (design.md change `unify-host-paths`, D1, D2). Ядро и адаптеры НЕ SHALL переводить пути между формой хоста и формой ядра и НЕ SHALL определять абсолютность пути хоста в обход `HostPaths`; ядро SHALL считать абсолютным только путь ядра, начинающийся с `/`, и резать пути только по `/` (`isAbsolutePath`, `pathComponents`). Приведение разделителей пути хоста для сравнения двух путей хоста между собой (`config_link_containment.dart` в `codelab_agent_io`) переводом не считается (design.md change `unify-host-paths`, D6 «Пути хоста, которые остаются вне `HostPaths`»). Модуль SHALL импортировать `package:path` только как `import 'package:path/path.dart' as p show posix, windows, Context;` и использовать только явные контексты (`p.posix`, `p.windows`), без стиля ОС процесса.

Обозначения в требованиях и сценариях этой спецификации: в code span `\` записан как есть, без экранирования (`\\?\C:\x` начинается с двух `\`); `<NUL>` — символ U+0000.

#### Scenario: Таблица не зависит от ОС процесса
- **WHEN** `host_paths_test.dart` с таблицей `host_paths_cases.dart` запускается на Linux и на Windows
- **THEN** все строки таблицы обоих вариантов дают одинаковый результат: стиль задаёт вариант `HostPaths`, а не ОС процесса

#### Scenario: Абсолютный путь внутри ядра
- **WHEN** `isAbsolutePath` ядра получает `\work`, `C:work`, `C:\proj` и `/c/proj`, а `samePath` — пары (`/x/a\b`, `/x/a/b`) и (`/c/proj`, `/c/proj/`)
- **THEN** абсолютен только `/c/proj`; первая пара — разные пути, вторая — один (`key_path_test.dart`; design.md change `unify-host-paths`, D6 «Абсолютный путь внутри ядра»)

#### Scenario: Дифференциальная проверка нормализации ядра
- **WHEN** `posix_path_differential_test.dart` сравнивает `normalizePath('/r', x)` с `p.posix.normalize(p.posix.join('/r', x))` на таблице и сгенерированных путях из сегментов `a`, `.`, `..` и пустых
- **THEN** результаты совпадают; пути `~` и `~/…` исключены, у `normalizePath` для них `null` (design.md change `unify-host-paths`, D5)

### Requirement: Путь хоста Windows в путь ядра
`HostPaths.windows.toCore(hostPath)` SHALL возвращать `Result<String, HostPathError>`: `Ok` с путём ядра `/x/…` только для пути с корнем диска `X:\` или `X:/` (буква — ASCII), все сегменты которого после лексической нормализации допустимы, иначе `Err` с причиной `HostPathRejection` и исходной строкой. Проверки SHALL идти в порядке таблицы D3 design.md change `unify-host-paths`, первая сработавшая решает: `empty`, `nul`, `device`, `unc`, `rootRelative`, `driveRelative`, `notAbsolute`, `invalidSegment`.

Сегмент SHALL считаться недопустимым (одно правило для `toCore` и `toHost`), если он содержит `\`, `/`, `:`, `<NUL>`, любой из `<`, `>`, `"`, `|`, `?`, `*` или символ с кодом 1–31; оканчивается на `.` или пробел; совпадает без учёта регистра с зарезервированным именем устройства (`CON`, `PRN`, `AUX`, `NUL`, `COM0`–`COM9`, `LPT0`–`LPT9`, `COM¹`–`COM³`, `LPT¹`–`LPT³`, `CONIN$`, `CONOUT$`) сам или с расширением — сравнивается часть до первой `.` без завершающих пробелов.

`HostPaths.windows.toCoreResolved(osPath)` SHALL переводить результат `resolveSymbolicLinks` ОС: префикс `\\?\` перед корнем диска снимается, остальное — как `toCore`. Ввод клиента и конфигурации SHALL переводиться только `toCore`.

Текст причины отказа для пользователя SHALL давать одна функция ядра `hostPathRejectionText(HostPathRejection)` рядом с `HostPathRejection`: `unc` и `device` — `UNC and device paths`, `invalidSegment` — `invalid Windows path segment`, остальные — `not an absolute path`. Сервер ACP и адаптеры НЕ SHALL держать свои копии этих текстов (design.md change `unify-host-paths`, D6 «Тексты причин отказа»).

#### Scenario: Тексты причин отказа
- **WHEN** `hostPathRejectionText` получает каждое значение `HostPathRejection`
- **THEN** `unc` и `device` дают `UNC and device paths`, `invalidSegment` — `invalid Windows path segment`, `empty`, `nul`, `notAbsolute`, `rootRelative` и `driveRelative` — `not an absolute path`; текст не содержит пути (`host_paths_test.dart`)

#### Scenario: Путь с корнем диска
- **WHEN** `HostPaths.windows.toCore` получает `C:\proj`, `c:/proj`, `C:\proj\`, `C:/a\b`, `C:\`, `C:\Proj\Src`, `C:\a\.\b\..\c`, `C:\..\x` и `C:\a.\..\b`
- **THEN** результаты — `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/a/b')`, `Ok('/c')`, `Ok('/c/Proj/Src')`, `Ok('/c/a/c')`, `Ok('/c/x')` и `Ok('/c/b')`: буква диска в нижнем регистре, разделители `/` и `\` равнозначны, `.` и `..` вычисляются лексически (`..` у корня диска остаётся корнем), завершающий разделитель снимается, регистр остальных сегментов сохраняется, сегменты проверяются после нормализации (`host_paths_test.dart` по таблице `host_paths_cases.dart`)

#### Scenario: Отказы с причиной в порядке проверок
- **WHEN** `HostPaths.windows.toCore` получает `''`, `C:\a<NUL>b`, `\\?\C:\x`, `\\.\pipe\x`, `\\.\C:\x`, `\/?/C:/x`, `//?/C:/x`, `\\?`, `\\server\share\x`, `//server/share/x`, `\foo`, `/foo`, `/c/proj`, `\??\C:\x`, `C:demo`, `C:`, `demo`, `.\demo` и `Ä:\x`
- **THEN** результаты — `Err` с причинами `empty`, `nul`, `device`, `device`, `device`, `device`, `device`, `device`, `unc`, `unc`, `rootRelative`, `rootRelative`, `rootRelative`, `rootRelative`, `driveRelative`, `driveRelative`, `notAbsolute`, `notAbsolute` и `notAbsolute`; у каждого `HostPathError.path` — исходная строка; префиксы устройств (два разделителя, `?` или `.`, затем разделитель или конец строки) проверяются раньше UNC, UNC — раньше пути от корня текущего диска; `\??\` — путь от корня текущего диска, а `Ä:` — не буква диска

#### Scenario: Недопустимый сегмент пути хоста
- **WHEN** `HostPaths.windows.toCore` получает `C:\proj\x.`, `C:\proj\x ` (пробел в конце), `C:\a:b`, `C:\proj\CON`, `C:\proj\nul.txt`, `C:\proj\Aux .md` и `C:\proj\a*b`
- **THEN** все результаты — `Err(invalidSegment)` с исходной строкой: Win32 понял бы такой сегмент иначе, чем ядро (снял бы точку или пробел, открыл бы альтернативный поток или устройство)

#### Scenario: Результат realpath ОС
- **WHEN** `HostPaths.windows.toCoreResolved` получает `C:\x`, `\\?\C:\x`, `\\?\UNC\s\sh\x`, `\\s\sh\x` и `\\?\Volume{0b1c2d3e-0000-0000-0000-000000000000}\x`
- **THEN** результаты — `Ok('/c/x')`, `Ok('/c/x')`, `Err(unc)`, `Err(unc)` и `Err(device)`; а `HostPaths.windows.toCore` для `\\?\C:\x` по-прежнему даёт `Err(device)` (`host_paths_test.dart`, идёт на Linux)

### Requirement: Путь хоста POSIX в путь ядра
`HostPaths.posix.toCore(hostPath)` SHALL возвращать `Ok` с путём без изменений, если он начинается с `/` и не содержит `<NUL>`, иначе `Err` с причиной `empty`, `nul` или `notAbsolute`. `HostPaths.posix.toCoreResolved` SHALL совпадать с `toCore`.

#### Scenario: Путь Windows на POSIX-хосте
- **WHEN** `HostPaths.posix.toCore` получает `C:\proj`, `/work/demo/../x`, `work/demo`, `''` и `/a<NUL>b`
- **THEN** результаты — `Err(notAbsolute)`, `Ok('/work/demo/../x')` без нормализации, `Err(notAbsolute)`, `Err(empty)` и `Err(nul)`

### Requirement: Путь ядра в путь хоста
`HostPaths.toHost(corePath)` SHALL возвращать путь хоста или `null`, если путь ядра на этом хосте непредставим; для любого `h` с `toCore(h) == Ok(c)` SHALL выполняться `toHost(c) != null` и `toCore(toHost(c)!) == Ok(c)`.

`HostPaths.windows.toHost(c)` SHALL возвращать `null`, если `c` не нормализован (`normalizePath('/', c) != c`), если первый сегмент — не одна строчная ASCII-буква или если любой следующий сегмент недопустим по правилу requirement «Путь хоста Windows в путь ядра». Это направление fail-closed (design.md change `unify-host-paths`, D3): ядро режет путь только по `/`, а Win32 читает `\` внутри сегмента как разделитель, завершающую точку снимает, `:` открывает альтернативный поток, а зарезервированное имя — устройство; такой путь НЕ SHALL доходить до файловой системы хоста. `HostPaths.posix.toHost(c)` SHALL возвращать `c`.

#### Scenario: Обратный перевод Windows и круг
- **WHEN** `HostPaths.windows.toHost` получает `/c/proj/a.txt`, `/c`, `/`, `/foo`, `/server/share` и `/C/proj`, а затем для каждого `Ok(c)` таблицы проверяется `toCore(toHost(c)!)`
- **THEN** первые два дают `C:\proj\a.txt` и `C:\`, остальные — `null`, а круг возвращает тот же `c` для всех строк таблицы

#### Scenario: Сегмент, который Win32 читает иначе
- **WHEN** `HostPaths.windows.toHost` получает `/c/proj/a\..\..\x`, `/c/proj/x.`, `/c/proj/x ` (пробел в конце), `/c/proj/f:s`, `/c/proj/CON`, `/c/proj/nul.txt`, `/c/proj/a<NUL>b`, `/c/proj//x` и `/c/proj/../x`
- **THEN** все результаты — `null` (`host_paths_test.dart` по таблице `host_paths_cases.dart`, идёт на Linux)

#### Scenario: Обратный перевод POSIX
- **WHEN** `HostPaths.posix.toHost` получает `/work/demo/a.txt` и `/`
- **THEN** результаты — те же строки без изменений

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
- **WHEN** `ListingOverlayEnv` собран над основным env без `BackgroundShell` (как `AcpClientExecutionEnv` у `serve --stdio` без объявленного клиентом `terminal`) и env листинга с `BackgroundShell` (как `LocalExecutionEnv`)
- **THEN** результат не реализует `BackgroundShell`, а `DirectoryListing` реализует, как до change; сессия над ним фонового режима не получает (`listing_overlay_env_test.dart`)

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

