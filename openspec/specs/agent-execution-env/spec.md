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
5. Таймаут или отмена завершают дерево процессов: снимок таблицы процессов, `SIGTERM` всем потомкам одним проходом, до 2 с ожидания, `SIGKILL` оставшимся.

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

### Requirement: ListingOverlayEnv
`ListingOverlayEnv(primary, listing)` SHALL реализовывать `ExecutionEnv` и `DirectoryListing`: `listDir` и `stat` берутся у `listing`, остальные операции (`readText`, `writeText`, `exec`) — у `primary`. `stat` локальный, потому что в ACP нет метода stat и каталог через клиента не проверить (design.md, D15). Сессия оборачивает его в `BoundedEnv` целиком, поэтому граница рабочей папки одна для обоих env (§4.7, §10.4 документа ядра; design.md change `add-dart-agent-acp-server`, D5).

Хост ACP-сервера передаёт `listing`, только когда клиент и агент работают на одной машине (stdio). Без него `ls` и `search` выключены с причиной.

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
