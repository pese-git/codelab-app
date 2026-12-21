# Файлы и процессы: `LocalExecutionEnv`

Глава про окружение исполнения: как инструменты агента (`read`, `write`, `edit`, `ls`, `search`, `exec`) попадают на настоящий диск и в настоящие процессы. Что такое `ExecutionEnv`, `BoundedEnv` и как инструменты ими пользуются, объясняет [глава 6 ядра](../../codelab_agent_core/doc/06-tools.md#окружение-executionenv). Здесь — только реализация на `dart:io`.

Код: `lib/src/env/`. Нормы: [`agent-execution-env`](../../../../openspec/specs/agent-execution-env/spec.md) (ENV-1…ENV-6).

## Состав

| Файл | Что делает |
|---|---|
| `local_execution_env.dart` | класс `LocalExecutionEnv`: файловые операции, `exec` и фоновый запуск `spawn` (порт `BackgroundShell` ядра) |
| `local_host_paths.dart` | `localHostPaths`: стиль путей этого процесса (`HostPaths.windows` или `HostPaths.posix`) |
| `working_directory.dart` | `workingDirectoryProblem`: проверка рабочего каталога хоста, текст причины отказа |
| `host_variables.dart` | `hostEnvironmentAllowlist`: какие переменные видят дочерние процессы |
| `output_buffer.dart` | кольцевой буфер вывода команды |
| `host_process.dart` | `startHostProcess` и `HostProcess`: запуск процесса по запросу клиента `terminal/create` для встроенного агента |
| `process_tree.dart` | помощники пробы процессов: таблица `pid → ppid`, поиск `ps` и `kill`, запуск со сроком, завершение сирот. Завершение дерева у `exec`, фоновых задач, `HostProcess` и MCP здесь не живёт: оно в пакете [`codelab_process`](../../codelab_process/README.md) |
| `tree_walk_failed.dart` | `TreeWalkFailed`: типизированная ошибка `kill()` фоновой задачи, когда потомки не обойдены |
| `process_probe.dart` | `LocalProcessProbe`: проба процессов ОС для восстановления фоновых задач |

## Пути ядра и пути хоста

Ядро работает только с путями через `/`. На Windows путь `C:\proj` в ядре выглядит как `/c/proj`. Перевод между двумя формами делает `HostPaths` из ядра ([`host_paths.dart`](../../codelab_agent_core/lib/src/env/host_paths.dart): `toCore`, `toCoreResolved`, `toHost`), а не само окружение. Окружение держит стиль в параметре и поле `hostPaths` (по умолчанию `localHostPaths`, один экземпляр на хост — `lib/src/env/local_host_paths.dart`).

```dart
HostPaths.windows.toCore(r'C:\proj\src');       // Ok('/c/proj/src')
HostPaths.windows.toHost('/c/proj/src');        // r'C:\proj\src'
HostPaths.windows.toHost(r'/c/proj/a\..\x');    // null: непредставим
```

Правила окружения:

- Каждая публичная операция принимает **только путь ядра**: `/c/proj/x` или относительный путь от `cwd`. Путь хоста (`C:\proj\x`) метод не принимает: сервер ACP и хосты переводят его на своей границе. Ветки «это путь хоста» в окружении больше нет.
- Внутри путь ядра превращается в путь ОС через `hostPaths.toHost`. Если путь на этом хосте непредставим (сегмент с `\`, `:`, завершающей точкой, имя устройства вроде `nul.txt`, путь без буквы диска), операция возвращает `Err(FileError(unsupported))` и до диска не доходит. Так сегмент `a\..\..\x` не выходит за корень, а запись в `.codelab\config.local.yaml` не обходит защиту PERM-11.
- `realpath` переводит ответ ОС через `hostPaths.toCoreResolved`: префикс `\?\C:\` снимается, а UNC и том без буквы дают `Err(FileError(unsupported))`. `BoundedEnv` из ядра считает такой отказ нарушением границы (`outsideWorkspace`), а не откатывается к лексической проверке.
- `listDir` не показывает запись, чьё имя путём ядра не выражается.
- `exec` с `cwd`, который непредставим на хосте, не запускает процесс: `Err(ExecError(spawnFailed, message: 'working directory is not supported'))`.
- Конструктор принимает `cwd` в двух формах: путь ОС (`C:\proj`) и путь ядра (`/c/proj`, так его отдаёт сервер ACP). Каталог, который не переводится (UNC, `C:proj`, относительный), конструктор отвергает `ArgumentError`: это ошибка программиста, а не ожидаемый отказ. Хост проверяет каталог заранее функцией `workingDirectoryProblem(dir, hostPaths)` (`lib/src/env/working_directory.dart`) и сообщает пользователю одной строкой; тексты причин живут в одном месте, чтобы бинарь, встроенный агент и ответ сервера ACP не разошлись. Путь в текст не попадает.

Стиль выбирает хост, а не окружение: бинарь и открыватели `codelab_embedded` читают `localHostPaths` один раз и передают тот же экземпляр серверу ACP, базовому окружению, фабрике окружений сессий и `FileConfigSource`. Остальной код проверок платформы не распространяет (корневой `AGENTS.md`, §11); тесты ветки Windows передают `hostPaths: HostPaths.windows` и идут на любой ОС.

## Файловые операции

Все операции возвращают `Result<_, FileError>`: ожидаемая ошибка — значение (ENV-1). Исключение бросается только на ошибках программиста.

| Метод | Поведение |
|---|---|
| `readBytes` | нет файла — `notFound`; каталог — `isDirectory`; прочее — `_error` ниже |
| `readText` | читает байты, декодирует строго; не UTF-8 — `notText`; затем `sliceLines(line, limit)`. BOM в начале файла остаётся в тексте (тест `a BOM at the start of a file is kept by readText`) |
| `writeText` | создаёт недостающие родительские каталоги, пишет байты UTF-8 с `flush: true`; каталог вместо файла — `isDirectory`. Замены через временный файл нет: запись не атомарна |
| `stat` | без перехода по ссылкам: ссылка видна как `FileType.link` |
| `listDir` | без перехода по ссылкам, записи отсортированы по пути; ссылка — `link`. Не каталог — `notDirectory` |
| `realpath` | `File(path).resolveSymbolicLinks()`, результат — через `toCoreResolved`; ошибка ОС — `FileError`, непредставимый результат (UNC, том без буквы) — `unsupported` |

Поле `size` у `FileStat` заполняется только для обычных файлов; у ссылки нет ни размера, ни времени изменения.

Перевод ошибки ОС в `FileErrorCode` (`_error`) идёт по числовому коду `errno`:

| `errno` | `FileErrorCode` |
|---|---|
| 2 | `notFound` |
| 13 или 1 | `permissionDenied` |
| 20 | `notDirectory` |
| 21 | `isDirectory` |
| прочие | `io` (с текстом ОС в `message`) |

Коды — POSIX. Ветка Windows проверяется вручную (CI работает на Linux, [`AGENTS.md` пакета](../AGENTS.md)).

`LocalExecutionEnv` сам не ограничивает пути: `../../etc` он откроет. Границу рабочей папки ставит обёртка ядра `BoundedEnv.wrap(env, root)`; хост оборачивает окружение один раз при сборке. `BoundedEnv` опирается на `realpath` этого класса, поэтому `LocalExecutionEnv` реализует `PathResolver` ([глава 7](07-project-files.md) показывает, как это используется).

## `exec`: жизненный цикл команды

```dart
Future<Result<ExecResult, ExecError>> exec(String command, ExecOptions options)
```

Команда запускается оболочкой: `/bin/sh -c <команда>` на POSIX, `cmd.exe /d /s /c <команда>` на Windows. Оболочку можно заменить параметром `shell` конструктора.

```mermaid
sequenceDiagram
    participant tool as Инструмент exec
    participant env as LocalExecutionEnv
    participant proc as Процесс sh
    participant tree as ProcessTree.terminate
    tool->>env: exec команда и ExecOptions
    env->>proc: Process.start без окружения родителя
    env->>proc: закрыть stdin
    proc-->>env: stdout и stderr кусками
    env->>env: OutputBuffer, onOutput
    alt процесс вышел сам
        proc-->>env: exitCode
    else истёк timeout или отмена
        env->>tree: завершить дерево
        tree->>proc: SIGTERM корню и потомкам, общий срок 2 с, SIGKILL выжившим
    end
    env->>env: ждать каналы до 1 с, отписаться
    env-->>tool: Ok(ExecResult) или Err(ExecError)
```

Шаги по коду:

1. **Каталог.** Если `options.cwd` не существует, результат — `Err(ExecError(spawnFailed, message: 'working directory does not exist'))`.
2. **Запуск.** `Process.start` с `includeParentEnvironment: false`. Окружение строится из трёх частей, позднее перекрывает раннее: allowlist хоста, фиксированные переменные, `options.env`.
3. **stdin закрывается сразу.** Команда, которая читает ввод, получает EOF, а не зависает. Тест: `stdin is closed: a reading command gets EOF`.
4. **Вывод.** stdout и stderr декодируются `Utf8Decoder(allowMalformed: true)` и складываются в `OutputBuffer` в порядке прихода. Каждый кусок уходит ещё и в `options.onOutput` (живой вывод в клиент).
5. **Конец.** Побеждает первое из трёх событий: выход процесса, `options.timeout`, отмена `options.cancel`.
6. **Завершение дерева.** При таймауте и отмене вызывается `ProcessTree.terminate` ([завершение дерева](#завершение-дерева-процессов)). Исключений он не бросает. Если дерево не обойти (нет `ps` из списка путей), корень всё равно останавливается, а `exec` возвращает обычный таймаут или отмену ([пределы](#пределы-пробы-и-дерева-процессов)).
7. **Хвост каналов.** Потомок мог унаследовать канал и держать его после выхода родителя. Окружение ждёт каналы не дольше 1 секунды и отписывается.

Исход:

| Событие | Результат |
|---|---|
| процесс вышел с кодом `n >= 0` | `Ok(ExecResult(exitCode: n, …))`; ненулевой код — тоже `Ok` (тест `a non-zero exit code is Ok with the output`) |
| процесс убит сигналом (код `< 0`) | `Ok(ExecResult(signal: 'SIG<n>', exitCode: null))` |
| истёк `timeout` | `Err(ExecError(timeout, outputTail: …, duration: …))` |
| отмена | `Err(ExecError(aborted, outputTail: …))` |
| нет оболочки | `Err(ExecError(shellUnavailable))` — только на POSIX, если файла оболочки нет |
| `cwd` непредставим на хосте | `Err(ExecError(spawnFailed, message: 'working directory is not supported'))`, процесс не запускается |
| другая ошибка запуска | `Err(ExecError(spawnFailed, message: …))` |

Норма ENV-5: после таймаута или отмены `exec` возвращается не позднее чем через 5 секунд. Её обеспечивают общий срок дерева 2 с у `ProcessTree.terminate`, остаток бюджета `ps` 500 мс и «1 с на каналы»; тесты задают пределы с запасом.

Тест `cancel kills the grandchildren (T-09)` проверяет, что отмена убивает и внуков. Тест `output over the limit keeps the tail and says truncated` — что при переполнении остаётся конец вывода.

### Окружение процесса

Из окружения хоста проходят только имена из `hostEnvironmentAllowlist`: `PATH`, `HOME`, `USER`, `LANG`, `LC_ALL`, `TMPDIR`, `SHELL`. Ключи облаков и токены не доходят до команды (ENV-6). Поверх идут фиксированные значения, чтобы команда не ждала ввода человека:

| Переменная | Значение |
|---|---|
| `TERM` | `dumb` |
| `PAGER`, `GIT_PAGER` | `cat` |
| `GIT_TERMINAL_PROMPT` | `0` |

Реальный запуск `env | sort | cut -d= -f1` на этом окружении печатает имена `GIT_PAGER`, `GIT_TERMINAL_PROMPT`, `HOME`, `PAGER`, `PATH`, `PWD`, `SHELL`, `SHLVL`, `TERM`, `TMPDIR`, `USER`, `_`. `PWD`, `SHLVL` и `_` добавляет сама оболочка; `LANG` и `LC_ALL` нет в списке, потому что их не было в окружении запускающего процесса.

Чтобы тест увидел «утечку», `LocalExecutionEnv` принимает `hostEnvironment`: тест подставляет туда словарь с «секретной» переменной и проверяет, что команда её не видит (`local_exec_test.dart`).

### Кольцевой буфер вывода

`OutputBuffer(limit)` хранит вывод в порядке прихода и не больше `limit` байт UTF-8, где `limit` — `options.outputByteLimit`. При переполнении отбрасывается начало, причём по границе символа, и выставляется `truncated`. Метод `tail(bytes)` отдаёт последние байты; при ошибках `timeout` и `aborted` в `outputTail` идёт хвост до 64 КиБ (`_tailLimit`).

### Завершение дерева процессов

Dart не умеет запускать процесс в новой группе, поэтому потомков находит `ProcessTree` из пакета [`codelab_process`](../../codelab_process/README.md): по таблице процессов `ps`. Окружение создаёт `const ProcessTree()` и вызывает `terminate(process)`; в тестах подставляет `ProcessTree.withSeams` (параметр `processTree` у `LocalExecutionEnv`, `startHostProcess` и `StdioProcessTransport`, [глава 12](12-testing.md#швы-и-фейки)).

1. Одно чтение таблицы собирает состав: корень и все потомки по цепочке «родитель → дети». Каждый потомок идентифицируется парой (pid, время старта).
2. Корню и потомкам уходит `SIGTERM` за один проход: если сначала убить родителя, дети уйдут к init и выпадут из обхода.
3. Общий срок на всё дерево — 2 секунды от `SIGTERM`. Если дерево вышло раньше, вызов завершается сразу.
4. По сроку таблица читается ещё раз, и выжившие получают `SIGKILL`. Код выхода после `SIGKILL` не ждут.

Время вызова — не больше 2 секунд плюс остаток бюджета чтений таблицы: каждое чтение ограничено 500 мс, и все чтения одного вызова делят этот бюджет. Подробности алгоритма — [в документе пакета](../../codelab_process/doc/01-algorithm.md).

Отказ `ps` не бросает исключение: `terminate` возвращает итог со статусом снимка `failed`, корень получает `SIGTERM`, ожидание до срока и `SIGKILL`, а потомки сигналов не получают. Что делает с этим вызывающий:

| Вызывающий | При `snapshot: failed` |
|---|---|
| `exec` (таймаут, отмена) | пишет `exec.tree_walk_failed`; результат остаётся обычным таймаутом или отменой |
| `kill()` фоновой задачи | пишет `exec.tree_walk_failed` и бросает `TreeWalkFailed`; менеджер ядра пишет `job.kill_failed` |
| `HostProcess.kill()` | пишет `exec.tree_walk_failed`, если у хоста есть логгер; ошибку не пробрасывает |
| `StdioProcessTransport.close()` | пишет один `mcp.server.tree_walk_failed` на закрытие |

На Windows `ProcessTree` пока корень жив запускает `%SystemRoot%\System32\taskkill.exe /T /F /PID <pid>`; при отказе корень завершается средствами `dart:io`. Форма вызова (как `dart:io` передаёт абсолютный путь при пробелах в нём) без Windows-среды не проверялась и остаётся открытым вопросом change; ветка проверяется вручную.

Проба сирот (`LocalProcessProbe.terminateTree`) этот механизм не использует: она завершает процесс, который агенту не ребёнок, и у неё свой контракт ([ниже](#проба-процессов-localprocessprobe)).

## Фоновый запуск: `spawn`

`LocalExecutionEnv` реализует опциональный порт ядра `BackgroundShell` (`implements … BackgroundShell`). Метод `spawn(command, BackgroundExecOptions)` нужен фоновым командам агента ([`codelab_agent_core`, глава 06](../../codelab_agent_core/doc/06-tools.md#фоновые-команды), сквозной разбор — [глава 14](../../codelab_agent_core/doc/14-background-exec.md)): dev-серверу нужен процесс, который живёт между ходами, а `exec` возвращается только после выхода.

`spawn` возвращается сразу после старта процесса. Запуск общий с `exec`: тот же метод `_start` строит `cwd`, оболочку и окружение (allowlist плюс фиксированные переменные плюс `options.env`, ENV-6) и закрывает `stdin`. Ошибки запуска — те же значения `Err(ExecError)` (`spawnFailed`, `shellUnavailable`), а не исключения. Таймаута у `spawn` нет: срок жизни и остановку держит `JobManager` ядра.

Результат — `BackgroundProcess` (внутренний класс `_LocalBackgroundProcess`):

| Член | Что делает |
|---|---|
| `chunks` | поток декодированного вывода stdout и stderr в порядке прихода; слушатель один |
| `exited` | выход процесса: `ExecExit(exitCode)` или `ExecExit(signal: 'SIG<n>')`, если код отрицательный |
| `pid` | pid процесса хоста; `terminalId` у локального процесса `null` |
| `kind` | `BackgroundEnvKind.local`: процесс запущен самим агентом, вывод идёт потоком `chunks` (у терминала клиента ACP из `codelab_agent_acp` значение `terminal`) |
| `kill()` | `ProcessTree.terminate` (дерево процессов, как в [завершении дерева](#завершение-дерева-процессов)); срок потомков общий, 2 с от `SIGTERM`; без `ps` из списка путей корень останавливается, а вызов завершается `TreeWalkFailed` (`job.kill_failed` у ядра); повторный вызов ждёт ту же остановку и сигналов не шлёт |
| `snapshot()` | у локального процесса не используется: возвращает `Err(ExecError(ExecErrorCode.unknown))`, менеджер ядра его не зовёт (опрос `snapshot()` нужен только терминальным задачам) |
| `release()` | снимает подписки на каналы; идемпотентен |

После выхода процесса внук мог унаследовать канал и держать его открытым. Поэтому окружение ждёт каналы не дольше `_pipeGrace` (1 с), отписывается и закрывает `chunks`; задача не зависает из-за внука. Вывод `spawn` не ограничивает и не хранит: кольцо вывода (`jobs.buffer_bytes`) ведёт `JobManager`.

Обёртки ядра `BoundedEnv` и `ListingOverlayEnv` реализуют порт, только если его реализует внутренний env; `BoundedEnv` проверяет `cwd` фонового запуска так же, как у `exec`. Если окружение собирает хост, отличный от `LocalExecutionEnv` (клиент ACP, память), порта нет, и фон у сессии выключен.

## Проба процессов: `LocalProcessProbe`

После сбоя агента фоновая команда могла остаться жить. Чтобы ядро поняло, жив ли процесс записанной задачи и тот ли он (pid мог достаться чужому), оно использует порт `ProcessProbe`; ядро web-безопасно и ОС не знает. `LocalProcessProbe` (`lib/src/env/process_probe.dart`) — его реализация для `dart:io`. Хост создаёт `LocalProcessProbe()` и передаёт в `AgentCoreServices.processProbe`; встроенный агент и `codelab-agent` делают это сами. Что ядро делает с ответами — [`codelab_agent_core`, глава 08](../../codelab_agent_core/doc/08-sessions-and-compaction.md#восстановление-после-сбоя).

| Член | macOS и Linux | Windows |
|---|---|---|
| `host` | `Platform.localHostname` | то же |
| `pid` | pid этого процесса (пишется в `ownerPid` записей `job`) | `null`: `isAlive` не проверяет, и записанный владелец считался бы живым вечно |
| `isAlive(pid)` | `kill -0` (`kill` из `/bin` или `/usr/bin`; без него — «жив»); мёртвым считается только ответ `No such process`, остальное (в том числе отказ в правах и сбой запуска) — «жив» | всегда `true` |
| `startTime(pid)` | `ps -o lstart= -p <pid>` с `LC_ALL=C`, разбор в UTC с точностью до секунды; ошибка, отсутствие процесса или отсутствие `ps` — `null` | всегда `null` |
| `terminateTree(pid)` | снимок таблицы процессов, затем SIGTERM, ожидание до 5 с и SIGKILL выжившим (помощники `process_tree.dart`, а не `ProcessTree`: у пробы свои защита предков и крайний срок); мёртвый pid — не ошибка. Из дерева исключаются сам агент, его предки и init; если цель — один из них или `pid <= 1`, сигналов нет, и проба отвечает `TreeTermination.protectedTarget`; иначе — `TreeTermination.attempted`. Крайний срок сигналов — 6,5 с от начала вызова по монотонным часам (после него `SIGKILL` не уходит, вызов завершается ошибкой). Снимок не получен или неполон (нет `ps`, ненулевой код, срок, нет своего pid) — `ProcessException` без единого сигнала | `taskkill /T /F /PID` по абсолютному пути `%SystemRoot%\System32\taskkill.exe` (недопустимый `SystemRoot` — `ProcessException` без запуска) |

Без времени старта сирота не опознаётся и не трогается, поэтому на Windows восстановление только сообщает модели, что задача прервана. Ветка Windows проверяется вручную.

### Пределы пробы и дерева процессов

- **Только системные пути.** `ps` и `kill` запускаются по абсолютным путям: `/bin/ps`, `/usr/bin/ps`, `/bin/kill`, `/usr/bin/kill` (`psSearchPaths`, `killSearchPaths`). Поиск по `PATH` не используется намеренно: каталоги `PATH` могут вести в рабочую папку проекта (`./bin`, `node_modules/.bin`, `direnv`), и `ps`, положенный туда моделью, запускался бы с правами агента. Найденный путь запоминается.
- **NixOS и Guix: мягкая деградация.** Там `ps` лежит вне этих каталогов (NixOS — `/run/current-system/sw/bin/ps`), поэтому снимок таблицы процессов не строится и потомки не обходятся. Свой процесс при этом останавливается всегда, по handle `Process`: `SIGTERM`, пауза, `SIGKILL`. `exec` по таймауту или отмене возвращает обычный таймаут или отмену; фоновая задача (`kill()`, `job_kill`) получает остановленный корень и ошибку (`job.kill_failed`, слот держится до выхода процесса); stdio MCP-сервер всегда получает EOF, затем останавливается так же. Восстановление сироты по `pid` из журнала без `ps` сигналов не шлёт: у чужого `pid` нет handle, а без снимка нельзя исключить предков агента. До остановки дело не доходит: без `ps` `startTime` отвечает `null`, ядро записывает `left` без `pid` ещё до `terminateTree` и `job.kill_failed` не пишет. Исход `left` вместе с `job.kill_failed` бывает только при неполном снимке или ненулевом коде `ps`, когда время старта ответило и совпало с записанным.
- **Снимок fail-closed.** Ненулевой код `ps` или срок не дают пустую или частичную таблицу, а бросают `ProcessException`; снимок без собственного pid агента неполон. В обоих случаях проба сигналов не шлёт.
- **Сроки.** У каждого запуска `ps` и `kill` в пакете свой срок 2 с (`toolRunTimeout`): по его истечении запущенный процесс получает `SIGKILL`. Для снимка это ошибка, для `isAlive` — «жив», для `startTime` — `null`. Крайний срок сигналов `terminateTree(pid)` — 6,5 с; внешний срок ядра — 7 с. Срок и пауза перед `SIGKILL` измеряются монотонными часами (`Stopwatch`), поэтому перевод системных часов (NTP, выход из сна) не сокращает паузу до нуля и не растягивает срок.
- **Защищённая цель.** Если `pid` — сам агент, его предок или init, `terminateTree(pid)` не шлёт сигналов и отвечает `TreeTermination.protectedTarget`; ядро записывает исход `unknown` без `job.kill_failed`.
- **Логи необойдённого дерева.** Если снимок дерева не получен, а корень остановлен по handle, пишется предупреждение (`warning`) без текста ошибки: `exec.tree_walk_failed` — при таймауте и отмене `exec`, в `kill()` фоновой задачи и в `HostProcess.kill()`, полей нет (окружение не знает ни сессии, ни вызова; логгер ему передаёт хост необязательным параметром `logger` у `LocalExecutionEnv`, без него лога нет); `mcp.server.tree_walk_failed` — при закрытии stdio MCP-сервера, поле `server` (имя сервера). Сессию и задачу для фоновой команды даёт соседний `job.kill_failed`.
- **Общее правило поиска.** `ps` ищется только по абсолютным путям и в пробе, и в `ProcessTree` (`codelab_process`, который обслуживает `exec`, фоновый процесс, `HostProcess` и stdio-транспорт MCP). Список путей повторён в двух местах, но правило одно, поэтому предел действует везде. `taskkill` на Windows тоже запускается только по абсолютному пути.

## Запуск процесса по запросу клиента: `startHostProcess`

Когда встроенный агент включает `shellThroughClient` ([`codelab_agent_acp`](../../codelab_agent_acp/doc/03-projection-and-client-requests.md#команды-встроенного-агента-через-клиента)), команду запускает клиент по `terminal/create`. Клиент и агент — один процесс, но клиент не должен запускать её с окружением приложения: в нём лежат переменные, из которых конфигурация подставляет ключи провайдеров. Поэтому раннер терминалов встроенного профиля запускает процесс функцией `startHostProcess` с правилами `LocalExecutionEnv`. Её вызывает мост [`codelab_embedded`](../../codelab_embedded/README.md) (`hostProcessLauncher`); клиентам она доступна только через него.

```dart
final process = await startHostProcess(
  command: '/bin/sh',
  args: ['-c', 'dart test'],
  cwd: '/home/user/proj',
  hostPaths: localHostPaths,
  environment: Platform.environment,
);
final code = await process.exitCode; // как Process.exitCode
```

| Параметр | Что значит |
|---|---|
| `command`, `args` | форма `terminal/create`: программа и аргументы без оболочки сверху. Оболочку (`/bin/sh -c …`) строит тот, кто присылает запрос; двойной обёртки, как у `spawn`, нет |
| `env` | переменные запроса; идут поверх базового набора |
| `environment` | окружение процесса агента; из него проходят только имена из `hostEnvironmentAllowlist` |
| `cwd`, `hostPaths` | рабочий каталог — путь ОС в проводной форме `terminal/create` (`C:\proj`), а не путь ядра (`/c/proj`) |

Правила:

- **Окружение (ENV-6).** Базовый набор, фиксированные переменные и `env` запроса; окружение процесса агента не наследуется (`includeParentEnvironment: false`). `stdin` закрыт. Код общий с `exec` и `spawn` (`child_process.dart`).
- **`cwd` — путь ОС, fail-closed.** Функция переводит `cwd` в путь ядра (`hostPaths.toCore`: относительный путь, UNC, устройство и недопустимый сегмент отклоняются), затем обратно в каталог запуска (`toHost`). Отказ или несуществующий каталог — `ProcessException` без запуска. Это проверка формы, а не containment: границу рабочей папки до запроса ставят `BoundedEnv` ядра и проверка `cwd` у клиента.
- **Остановка (ENV-5).** `HostProcess.kill()` останавливает дерево так же, как `exec`: `ProcessTree.terminate`, SIGTERM, общий срок 2 с, затем SIGKILL. Повторный вызов ждёт ту же остановку. Ошибка снимка дерева не пробрасывается: корень остановлен по handle, а раннеру клиента нечем её обработать; она пишется в логгер хоста событием `exec.tree_walk_failed`. Срок `Future` — не больше около 2,5 с (общий срок дерева 2 с плюс остаток бюджета `ps`).
- **Выход — сырой код.** `HostProcess.exitCode` — `Future<int>` как `Process.exitCode`: на POSIX отрицательное значение — номер сигнала. Толкует код только клиент; агент и второе правило перевода не вводит.

Другие поля: `stdout` и `stderr` — одноподписочные потоки, `pid` — идентификатор процесса ОС. Тип экспортирует барель пакета (`startHostProcess`, `HostProcess`).

## Что запомнить

- `LocalExecutionEnv` не ограничивает пути. Границу ставит `BoundedEnv` из ядра.
- Ошибка ОС — `Result`, а не исключение; `exec` с ненулевым кодом — тоже `Ok`.
- Команда видит окружение только из allowlist и фиксированных переменных.
- Запись файла не атомарна; атомарная запись нужна конфигурации и секретам, и там она реализована отдельно ([глава 4](04-config-writing-and-reload.md), [глава 5](05-secrets.md)).
- `exec` возвращается не позднее чем через 5 секунд после таймаута или отмены.
- `startHostProcess` запускает команду по форме `terminal/create` с теми же правилами окружения и остановки; `cwd` для неё — путь ОС, а не путь ядра.
- `spawn` не ждёт выхода процесса: владелец (`JobManager` ядра) сам читает `chunks`, ждёт `exited` и вызывает `kill` и `release`.

## Смотрите также

- [Инструменты и `ExecutionEnv` в ядре](../../codelab_agent_core/doc/06-tools.md)
- [Контракт окружения: тест ядра](../../codelab_agent_core/test/env/execution_env_contract.dart); пакет прогоняет его на `LocalExecutionEnv` (`test/local_execution_env_test.dart`)
- Спецификация [`agent-execution-env`](../../../../openspec/specs/agent-execution-env/spec.md)
