# 4. ExecutionEnv

> Часть [архитектуры ядра агента CodeLab](../agent-core-architecture.md). Status: Accepted. Общие соглашения, термины и порядок чтения — в оглавлении.

← [3. Отмена](03-cancellation.md) · [Оглавление ядра](../agent-core-architecture.md) · [5. Цикл агента](05-agent-loop.md) →

## 4.1. Назначение

Единственная точка, через которую ядро трогает файлы и процессы. Встроенные инструменты пишутся
один раз поверх порта и работают и локально, и через ACP-клиента, и в памяти.

## 4.2. Контракт

```dart
sealed class Result<T, E> { const Result(); }
final class Ok<T, E> extends Result<T, E> { const Ok(this.value); final T value; }
final class Err<T, E> extends Result<T, E> { const Err(this.error); final E error; }
// Использование: switch (r) { Ok(:final value) => ..., Err(:final error) => ... }

enum FileErrorCode { notFound, permissionDenied, isDirectory, notDirectory, outsideWorkspace,
    tooLarge, notText, unsupported, io }
final class FileError {
  const FileError(this.code, this.path, [this.message]);
  final FileErrorCode code; final String path; final String? message;
}

enum FileType { file, directory, link, other }
final class FileStat {
  const FileStat({required this.path, required this.type, this.size, this.modified});
  final String path;            // абсолютный нормализованный путь
  final FileType type;
  final int? size;              // байты; null — неизвестно (ACP-клиент)
  final DateTime? modified;
}

final class ExecOptions {
  const ExecOptions({required this.cwd, this.env = const {}, this.timeout,
      this.cancel = CancelToken.none, this.onOutput, this.onTerminal, this.outputByteLimit = 1 << 20});
  final String cwd;                                  // абсолютный путь
  final Map<String, String> env;                     // поверх минимального окружения (ENV-6)
  final Duration? timeout;
  final CancelToken cancel;
  final void Function(String chunk)? onOutput;       // поток вывода по мере поступления
  final void Function(String terminalId)? onTerminal;   // ACP: id терминала для встраивания в tool_call
  final int outputByteLimit;                         // хранится хвост не больше лимита; при выносе — max_file_bytes (§17.4.3)
}
final class ExecResult {
  const ExecResult({required this.exitCode, required this.output, required this.truncated,
      required this.duration, this.signal});
  final int? exitCode; final String? signal;         // код или сигнал завершения
  final String output;                               // stdout и stderr в порядке поступления
  final bool truncated;                              // начало вывода отброшено лимитом
  final Duration duration;
}
enum ExecErrorCode { aborted, timeout, shellUnavailable, spawnFailed, outsideWorkspace, unknown }
final class ExecError {
  const ExecError(this.code, {this.message, this.outputTail = '', this.duration});
  final ExecErrorCode code; final String? message;
  final String outputTail;                           // при aborted/timeout: хвост, не больше 64 КиБ
  final Duration? duration;
}
```

```dart
abstract interface class FileSystem {
  String get cwd;                                                     // корень сессии
  Future<Result<String, FileError>> readText(String path, {int? line, int? limit});   // line с 1
  Future<Result<void, FileError>> writeText(String path, String content);              // создаёт родителей
  Future<Result<FileStat, FileError>> stat(String path);
}
abstract interface class Shell {
  Future<Result<ExecResult, ExecError>> exec(String command, ExecOptions options);
}
abstract interface class ExecutionEnv implements FileSystem, Shell {}

// Опциональные возможности, проверяются через `is`:
abstract interface class DirectoryListing { Future<Result<List<FileStat>, FileError>> listDir(String path); }
abstract interface class BinaryFiles { Future<Result<Uint8List, FileError>> readBytes(String path); }
abstract interface class PathResolver { Future<Result<String, FileError>> realpath(String path); }
```

Семантика методов:

* Пути на входе — абсолютные или относительные `cwd`; на выходе (`FileStat.path`) — абсолютные нормализованные.
* `readText(path, line, limit)`: строки с номера `line` (с 1), не больше `limit`; без параметров — весь файл. Файл с невалидным UTF-8 → `notText`. Каталог → `isDirectory`.
* `writeText` пишет файл целиком, создаёт недостающие родительские каталоги, перезаписывает существующий.
* `exec` исполняет строку команды через shell хоста; ненулевой код возврата — это `Ok(ExecResult(exitCode: N))`, а не `Err`: ошибка исполнения команды — данные для модели.
* Ожидаемые ошибки — значения `FileError` / `ExecError` с кодом, а не исключения (ENV-1).

**Порт долгоживущего процесса** (после MVP, `env/process_port.dart`, §17.8.2). В отличие от
`Shell.exec` процесс живёт долго, с открытым `stdin`, и запускается без shell; нужен языковым
серверам (`codelab_agent_lsp`). Это отдельный порт, а не часть `ExecutionEnv`: его передаёт хост
только туда, где корень сессии лежит на локальной файловой системе агента (§10.4).

```dart
abstract interface class ByteProcessLauncher {
  int? get hostPid;                                  // pid агента для initialize.processId; null — неизвестен
  /// Запуск без shell: executable ищется в PATH окружения env. Окружение — базовый набор §4.5
  /// плюс env; окружение процесса хоста целиком не наследуется (ENV-6).
  Future<Result<ByteProcess, ExecError>> start(String executable, List<String> args,
      {required String workingDirectory, Map<String, String> env = const {}});
}
abstract interface class ByteProcess {
  int get pid;
  StreamSink<List<int>> get stdin;
  Stream<List<int>> get stdout;
  Stream<List<int>> get stderr;
  Future<int> get exitCode;
  /// Завершение дерева процессов: SIGTERM всем потомкам, через grace — SIGKILL (§4.6, шаг 6).
  Future<void> terminate({Duration grace = const Duration(seconds: 2)});
}
```

**Исполнение в фоне** (`env/background_shell.dart`, §17.9.2.1; change `add-background-jobs`,
design.md D3). Опциональная возможность `ExecutionEnv` `BackgroundShell`, проверяется через `is`,
как `DirectoryListing`: `spawn(command, options)` запускает команду через тот же shell и с тем же
окружением и `cwd`, что `Shell.exec` (§4.5, ENV-6), закрывает `stdin` и возвращается сразу после
запуска процесса (локально) или ответа на `terminal/create` (ACP). На ней строятся фоновые команды
(capability `backgroundJobs`, §10.2, §10.8).

Состав порта в итерации 1 change — сокращённый (D3):

```dart
abstract interface class BackgroundShell {
  Future<Result<BackgroundProcess, ExecError>> spawn(
      String command, BackgroundExecOptions options);
}
final class BackgroundExecOptions { cwd; env; outputByteLimit; onTerminal; }
abstract interface class BackgroundProcess {
  int? get pid;                     // local; null у терминала клиента
  String? get terminalId;           // итерация 3
  Stream<String> get chunks;        // local: сырые чанки stdout+stderr по порядку
  Future<ExecExit> get exited;      // код или сигнал
  Future<void> kill();              // дерево процессов (§4.6, шаг 6); идемпотентно
  Future<void> release();           // local: отписка от пайпов; ACP: terminal/release ровно один раз
}
```

`processStart` (восстановление сирот) и `snapshot()` (зеркало терминала) добавляются в итерациях 2
и 3 вместе со своими потребителями: контракт расширяется, используемые сигнатуры не меняются.
Ожидаемые сбои `spawn` — значения `Err(ExecError)` с кодами `spawnFailed`, `shellUnavailable`,
`outsideWorkspace` (ENV-1).

Кто реализует:

* `LocalExecutionEnv` (`codelab_agent_io`) — с итерации 1: тот же код запуска, что у `exec`
  (§4.6, шаги 1–3), без дублирования; `kill()` — `ProcessTree` пакета `codelab_process` (§4.6, шаг 6); `release()`
  отписывается от пайпов не позже льготного периода после выхода (§4.6, шаг 7).
* Env клиента ACP — с итерации 3 и только в варианте, который сервер выбирает для соединения с
  `clientCapabilities.terminal: true` (§4.7, §17.9.8; D15). Для клиента без `terminal` сервер
  ставит env без этой возможности: ядро тогда не включает фоновый режим сессии.
* `MemoryExecutionEnv` — нет.

**Правило обёрток** (D3). Обёртка env реализует `BackgroundShell`, только если его реализует
внутренний env, — по общему правилу ENV-4, как `DirectoryListing`, `BinaryFiles` и `PathResolver`.
Без возможности у внутреннего env обёртка порт не реализует, и `is BackgroundShell` остаётся
единственным способом узнать возможность:

* `BoundedEnv.wrap` выбирает вариант и по `inner is BackgroundShell`: возможность — ещё один
  `base mixin _Background on _Bounded`, как `_Listing`, `_Binary`, `_Resolver` (§4.3); варианты с
  ним — объявления без своего кода. `spawn` проверяет `cwd` тем же кодом, что `exec` (§4.4,
  шаг 7): вне корня — `Err(ExecError(outsideWorkspace))`, процесс не запускается (ENV-2, ENV-3);
* `ListingOverlayEnv(primary, listing)` — фабричный конструктор: при `primary is BackgroundShell`
  он даёт вариант с портом, который передаёт `spawn` основному env, иначе — вариант без порта.
  Env листинга на возможность не влияет: процессы запускает `primary`;
* новая обёртка env следует тому же правилу.

Почему не «обёртка реализует порт всегда и отвечает `shellUnavailable`»: `ListingOverlayEnv` сам
стоит базовым env сессии `serve --stdio` без `--local-exec` —
`ListingOverlayEnv(AcpClientExecutionEnv, localListing(cwd))` (§4.7), и решение сессии
`baseEnv is BackgroundShell` (§10.8) включило бы там фоновый режим, которого нет. Смотреть сквозь
обёртки в решении сессии тоже не стали: знание об устройстве обёрток утекло бы в ядро сессии, и
каждая новая обёртка добавляла бы ветку проверки (design.md D3, альтернативы (в), (г)).

## 4.3. Реализации и декораторы

| Реализация | Пакет | Что делает |
|---|---|---|
| `LocalExecutionEnv` | `codelab_agent_io` | `dart:io`: файлы, процессы, завершение дерева процессов, ограниченное чтение пайпов; реализует все опциональные возможности (§4.6); в профиле `mobile` — с корнем в каталоге документов приложения, `exec` выключен capability `shellExec` (§10.4). Методы принимают только пути ядра; стиль путей хоста — параметр конструктора `hostPaths` (по умолчанию `localHostPaths`) и поле только для чтения с тем же значением (§4.4.1) |
| `MemoryExecutionEnv` | ядро | файлы в памяти с POSIX-путями; `exec` → `Err(shellUnavailable)`; дефолт тестов и основа `PersistentWebEnv` профиля `web` (§4.8) |
| `PersistentWebEnv` | этап 10, место — в OpenSpec этапа | `MemoryExecutionEnv` с зеркалированием в IndexedDB |
| `AcpClientExecutionEnv` | `codelab_agent_acp` | файлы и команды исполняет ACP-клиент (§4.7) |
| `BoundedEnv` | ядро | декоратор: граница рабочей папки (§4.4). Экспортируется из публичного бареля (`show BoundedEnv`, только фабрика `wrap`): им же `ProjectFilesLoader` (`codelab_agent_io`) ограничивает чтение файлов проекта корнем области (design.md change `add-agent-project-files`, D1, D2) |
| `EnvVarsEnv` | ядро | декоратор: добавляет в `exec` переменные сессии и секреты по allowlist (§4.5) |
| `LocalProcessLauncher` (после MVP) | `codelab_agent_io` | порт `ByteProcessLauncher`: `Process.start(executable, args, runInShell: false, includeParentEnvironment: false)`, завершение дерева процессов как в §4.6; нет файла в `PATH` → `Err(ExecError(spawnFailed, message: 'command "<executable>" was not found'))` (§17.8.2) |

Цепочка декораторов собирается в `buildAgentCore` (§10) в фиксированном порядке:

```text
инструменты → BoundedEnv → EnvVarsEnv → базовый env хоста (Local | AcpClient | Memory)
```

**`LocalExecutionEnv` и пути хоста** (design.md change `unify-host-paths`, D6 «`LocalExecutionEnv`»):

* методы `ExecutionEnv`, `DirectoryListing`, `BinaryFiles`, `PathResolver` и `ExecOptions.cwd` принимают только пути ядра; путь хоста в методе (`stat('C:\proj')`) считается относительным от `cwd` и даёт непредставимый сегмент;
* перед обращением к диску путь ядра переводится `hostPaths.toHost`; `null` — `Err(FileError(unsupported, path))` или `Err(ExecError(spawnFailed, message: 'path is not representable on this host'))` до любого вызова `dart:io`. Это последний рубеж для сегментов, которые Win32 прочитал бы иначе, чем ядро (§4.4.1);
* `realpath` переводит результат `resolveSymbolicLinks` через `hostPaths.toCoreResolved`; отказ — `Err(FileError(unsupported, path))`, а для `BoundedEnv` — отказ цели (§4.4, шаг 2);
* `listDir` переводит путь каждой записи `hostPaths.toCore` и **пропускает** запись, которую путь ядра не выражает (имя с завершающей точкой, `:`, зарезервированное имя — такие создают программы через `\\?\`). Записи нет в результате, ошибки и диагностики нет: одна такая запись не ломает `ls`/`search` всего каталога, а модель всё равно не смогла бы её адресовать — `toHost` отклоняет тот же сегмент (§4.4.1, круг). Запись невидима и недостижима ни одним методом окружения;
* конструктор принимает `cwd` в двух формах — путь ядра (начинается с `/`, так приходит из фабрики `localEnv(cwd)`) или путь хоста (`Directory.current.path`, временный каталог теста) через `hostPaths.toCore` — и к диску не обращается. Отказ `toCore` — `ArgumentError`: это защита от ошибки программиста, а не путь для пользователя. Рабочий каталог хост проверяет сам до сборки и сообщает ошибку пользователю (код `64` бинаря, `EmbeddedAgentConfigException` встроенного агента; §4.4.1);
* параметр `hostPaths` — шов теста вместо скрытого `io.Platform.isWindows`; хост передаёт один экземпляр стиля серверу, окружению и адаптерам, поле `hostPaths` позволяет тесту хоста это сверить (D7 «Один стиль на хост»).

Декоратор реализует опциональную возможность, только если её реализует внутренний env и
декоратор может сохранить свои гарантии (ENV-4). Поэтому декораторы — не один класс, а набор
вариантов, который выбирает фабрика `BoundedEnv.wrap(inner, root)` по `inner is DirectoryListing`,
`inner is BinaryFiles`, `inner is PathResolver`.

```mermaid
classDiagram
    class ExecutionEnv {
        <<interface>>
        cwd
        readText(path, line, limit)
        writeText(path, content)
        stat(path)
        exec(command, options)
    }
    class DirectoryListing {
        <<interface>>
        listDir(path)
    }
    class PathResolver {
        <<interface>>
        realpath(path)
    }
    class LocalExecutionEnv
    class MemoryExecutionEnv
    class AcpClientExecutionEnv
    class PersistentWebEnv
    class BoundedEnv {
        root
    }
    ExecutionEnv <|.. LocalExecutionEnv
    DirectoryListing <|.. LocalExecutionEnv
    PathResolver <|.. LocalExecutionEnv
    ExecutionEnv <|.. MemoryExecutionEnv
    DirectoryListing <|.. MemoryExecutionEnv
    ExecutionEnv <|.. AcpClientExecutionEnv
    MemoryExecutionEnv <|-- PersistentWebEnv
    ExecutionEnv <|.. BoundedEnv
    BoundedEnv o-- ExecutionEnv : inner
```

## 4.4. Алгоритм: BoundedEnv

Нормализация POSIX-пути `normalize(base, p)` (ядро, `posix_path.dart`):

1. Если `p` начинается с `~/` или равен `~` — `Err(outsideWorkspace)`: домашний каталог ядро не разворачивает.
2. Если `p` относительный — `p = base + '/' + p`.
3. Разбить по `/`, выбросить пустые сегменты и `.`; на `..` удалить последний сегмент результата (у корня `..` остаётся корнем).
4. Собрать `'/' + сегменты.join('/')`.

Проверка пути `p` для любой операции:

1. `abs = normalize(cwd, p)`.
2. Если внутренний env реализует `PathResolver`: найти самый длинный существующий префикс `abs` (идти от полного пути к корню, вызывая `stat`); `real = realpath(префикс) + оставшиеся сегменты`. Так ссылка в середине пути разрешается, а несуществующий хвост (новый файл) — нет. Если `stat` префикса прошёл, а `realpath` префикса вернул `Err` (любой код, в том числе `unsupported`: результат ОС непредставим в ядре — UNC, `\\?\Volume{…}`, §4.4.1), цель отклоняется шагом 5, а **не** проверяется лексически по `abs` (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»). Лексический откат был бы fail-open: junction или подключённый диск внутри корня, ведущий на UNC, прошёл бы как путь внутри корня. Подъём к предку при `Err` от `stat` не меняется: несуществующий путь разрешать нечем. Висячая ссылка внутри корня под правило тоже попадает: `stat` видит запись-ссылку, `realpath` падает `notFound`, и любая операция через неё отклоняется — иначе запись по ссылке создала бы файл там, куда она ведёт, в том числе вне корня. Правило действует и для корней только для чтения (шаг 9).
3. Корень `root` нормализуется и разрешается (`realpath`) один раз при создании `BoundedEnv`. Если корень существует, а его `realpath` не удался, лексический `root` ничего не пропускает: подъём от любой цели доходит до существующего префикса с той же ошибкой, и цель отклоняется шагом 2.
4. Путь принимается, только если **сегменты** `real` начинаются с сегментов `root`: `real == root` или `real.startsWith(root + '/')`. Сравнение строк по префиксу без разделителя запрещено: `/proj_evil` не входит в `/proj`.
5. Иначе — `Err(FileError(outsideWorkspace, p))` **до** обращения к внутреннему env для самой операции.
6. Внутреннему env передаётся `abs` (не `real`): сообщения об ошибках и `locations` показывают путь так, как его видит пользователь.
7. Для `exec` проверяется `ExecOptions.cwd` (по тому же алгоритму). Содержимое команды `BoundedEnv` не ограничивает: это зона разрешений (§7).
8. `listDir` дополнительно фильтрует результат: записи-ссылки, разрешающиеся вне корня, остаются в списке как `FileType.link`, но последующие операции с ними отклоняются шагом 4.
9. **Корни только для чтения** (каталог выноса текущей сессии `<файл журнала без .jsonl>/spills/` — с этапа 3, §17.4.4; после MVP — корни skills, §17.2.3). `BoundedEnv(inner, root: …, readOnlyRoots: [...], readOnlyFs: fs)`: корни `readOnlyRoots` нормализуются и разрешаются через `readOnlyFs` один раз при создании, как `root`. Операции чтения (`readText`, `readBytes`, `stat`, `listDir`, поиск) принимают путь, если `real` лежит в `root` **или** в одном из `readOnlyRoots` по правилу сегментов шага 4; такой путь уходит в `readOnlyFs`, а не во внутренний env. Запись, правка, удаление и `ExecOptions.cwd` принимаются только в `root`: путь в `readOnlyRoots` для них — `Err(FileError(outsideWorkspace, p))`, **даже если** корень только для чтения лежит внутри `root` (например, `$CODELAB_HOME` внутри `cwd`): проверка `readOnlyRoots` выполняется до проверки `root`. `readOnlyFs == null` → `readOnlyRoots` игнорируются. В MVP список пуст.

Примеры при `root = /proj` (каталог `/proj/link` — ссылка на `/etc`, `/proj/docs` — ссылка на `/proj/site/docs`):

| Вход | `abs` | `real` | Итог |
|---|---|---|---|
| `src/a.dart` | `/proj/src/a.dart` | `/proj/src/a.dart` | принят |
| `/proj` | `/proj` | `/proj` | принят |
| `../x` | `/x` | `/x` | `outsideWorkspace` |
| `src/../../etc/passwd` | `/etc/passwd` | `/etc/passwd` | `outsideWorkspace` |
| `/proj_evil/x` | `/proj_evil/x` | `/proj_evil/x` | `outsideWorkspace` (общий префикс имени) |
| `link/passwd` | `/proj/link/passwd` | `/etc/passwd` | `outsideWorkspace` (ссылка наружу) |
| `docs/new/file.md` (каталога `new` нет) | `/proj/docs/new/file.md` | `/proj/site/docs/new/file.md` | принят |
| `~/.ssh/id_rsa` | — | — | `outsideWorkspace` |
| `./a//b/./c` | `/proj/a/b/c` | `/proj/a/b/c` | принят |

Пути Windows (`C:\proj`) ядро не понимает: до ядра они доходят только в форме ядра `/c/proj`,
перевод выполняют границы через `HostPaths` (§4.4.1).

### 4.4.1. Пути хоста

Ядро работает только с **путями ядра** — POSIX-путями от `/`; на Windows-хосте первый сегмент —
буква диска в нижнем регистре (`C:\proj` → `/c/proj`). Путь хоста становится путём ядра и обратно
в одном модуле — `HostPaths` (`codelab_agent_core/lib/src/env/host_paths.dart`, экспорт из бареля;
design.md change `unify-host-paths`, D1–D3). Варианты — `HostPaths.posix` и `HostPaths.windows`;
вариант выбирает хост явно (`localHostPaths` в `codelab_agent_io`), ядро ОС не угадывает (`platform-integration.md` §11, §48: адаптеры принимают платформу швом теста).
Модуль — чистые функции на явных контекстах `p.windows`/`p.posix` пакета `path` (§1.2), без IO.

```dart
enum HostPathRejection { empty, nul, notAbsolute, driveRelative, rootRelative, unc, device, invalidSegment }
final class HostPathError { final HostPathRejection reason; final String path; }  // path — исходная строка

final class HostPaths {
  static const posix = …; static const windows = …;
  Result<String, HostPathError> toCore(String hostPath);        // ввод клиента и конфигурации
  Result<String, HostPathError> toCoreResolved(String osPath);  // только результат resolveSymbolicLinks
  String? toHost(String corePath);                              // null — непредставим на хосте
}
```

Цикл, инструменты, `BoundedEnv` и журналы `HostPaths` не вызывают: ядро получает уже переведённые
пути. Абсолютным ядро считает только путь, начинающийся с `/` (`isAbsolutePath` в
`config/key_path.dart`), а `pathComponents`, `normalizePath` и `isInside` режут путь только по `/`.
Строки хоста `\work`, `C:work`, `C:\proj` для ядра не абсолютны (design.md change
`unify-host-paths`, D6 «Абсолютный путь внутри ядра»).

**`HostPaths.windows.toCore(h)`.** «Разделитель» — `\` или `/`: Win32 их не различает. Проверки
идут сверху вниз, первая сработавшая решает:

| Вход | Результат | Почему |
|---|---|---|
| `''` | `Err(empty)` | |
| содержит `<NUL>` (U+0000) | `Err(nul)` | обрезка пути в нижних слоях |
| два разделителя, затем `?` или `.`, затем разделитель или конец строки: `\\?\C:\x`, `\\.\pipe\x`, `\\.\C:\x`, `\/?/C:/x`, `//?/C:/x`, `\\?` | `Err(device)` | пространство имён устройств и путей без нормализации Win32 — вне модели; `p.windows` считает такие строки UNC или путём от корня, поэтому префикс проверяет `HostPaths` до `p.windows` |
| два разделителя, иначе: `\\server\share\x`, `//server/share/x` | `Err(unc)` | UNC не поддерживается (решение Q1); формы ядра для UNC нет |
| один разделитель в начале: `\foo`, `/foo`, `/c/proj`, `\??\C:\x` | `Err(rootRelative)` | путь от корня **текущего** диска зависит от состояния процесса; форма ядра `/c/proj` от клиента тоже отклоняется (решение Q2) |
| ASCII-буква и `:` без разделителя: `C:demo`, `C:` | `Err(driveRelative)` | путь от текущего каталога диска |
| всё остальное без корня диска: `demo`, `.\demo`, `..\x`, `Ä:\x` | `Err(notAbsolute)` | буква диска — только ASCII |
| корень диска, но после `p.windows.normalize` хоть один сегмент недопустим: `C:\proj\x.`, `C:\proj\x ` (пробел в конце), `C:\a:b`, `C:\proj\CON`, `C:\proj\nul.txt`, `C:\proj\a*b` | `Err(invalidSegment)` | Win32 понял бы сегмент не так, как ядро |
| `C:\proj`, `c:/proj`, `C:\proj\`, `C:/a\b`, `C:\`, `C:\Proj\Src`, `C:\a\.\b\..\c`, `C:\..\x` | `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/a/b')`, `Ok('/c')`, `Ok('/c/Proj/Src')`, `Ok('/c/a/c')`, `Ok('/c/x')` | буква — в нижний регистр, разделители равны, `.` и `..` вычисляются лексически (так же их вычисляет Win32 `GetFullPathName`; `..` у корня диска остаётся корнем), регистр сегментов сохраняется |

**Недопустимый сегмент** — одно правило в обе стороны: для `toCore` (после нормализации) и для
`toHost`. Сегмент недопустим, если он содержит `\`, `/`, `:`, `<NUL>`, любой из `<`, `>`, `"`, `|`,
`?`, `*` или символ с кодом 1–31; оканчивается на `.` или пробел; совпадает без учёта регистра с
зарезервированным именем устройства (`CON`, `PRN`, `AUX`, `NUL`, `COM0`–`COM9`, `LPT0`–`LPT9`,
`COM¹`–`COM³`, `LPT¹`–`LPT³`, `CONIN$`, `CONOUT$`) сам или с расширением — сравнивается часть до
первой `.` без завершающих пробелов (`nul.txt`, `CON.tar.gz`, `aux .md`). Список шире обычно
цитируемого: лишний отказ безопасен, пропущенное устройство — нет (источник — документация Win32
«Naming Files, Paths, and Namespaces»).

Почему правило нужно и в направлении ядро → хост. Ядро режет путь только по `/`: сегмент
`a\..\..\x` для него — одно имя внутри корня, а Win32 читает `\` как разделитель и `..` как подъём.
`BoundedEnv` такую цель не ловит: для нового файла он поднимается к существующему предку и
приклеивает остаток как есть. Так же `config.local.yaml.` (Win32 снимет точку) и
`.codelab\config.local.yaml` дали бы другой файл, чем сравнивает PERM-11 (§7), — обход защиты
конфигурации; `:` открывает альтернативный поток NTFS, зарезервированное имя — устройство. Поэтому
направление fail-closed: `toHost` отказывает, `LocalExecutionEnv` возвращает `unsupported` до
обращения к диску (§4.3). Такие имена не поддерживаются ни в одну сторону.

**`HostPaths.windows.toHost(c)`** возвращает путь хоста, только если `c` нормализован
(`normalizePath('/', c) == c`), первый сегмент — одна строчная ASCII-буква и ни один следующий
сегмент не недопустим: `/c/a/b` → `C:\a\b`, `/c` → `C:\`. Иначе — `null`: `/`, `/foo`,
`/server/share`, `/C/proj`, `/c/proj//x`, `/c/proj/../x`, `/c/proj/a\..\..\x`, `/c/proj/x.`,
`/c/proj/f:s`, `/c/proj/nul.txt`. Буква диска у `toHost` — заглавная.

**`HostPaths.windows.toCoreResolved(osPath)`** — разбор результата `resolveSymbolicLinks`; ввод
клиента и конфигурации идёт только через `toCore` (там `\\?\C:\x` — `device`):

| Результат ОС | Итог | Почему |
|---|---|---|
| `C:\x` | `Ok('/c/x')` | как `toCore` |
| `\\?\C:\x` | `Ok('/c/x')` | префикс `\\?\` перед корнем диска снимается, дальше — `toCore`, в том числе `invalidSegment` |
| `\\?\UNC\s\sh\x`, `\\s\sh\x` | `Err(unc)` | подключённый сетевой диск разрешается в UNC (решение Q1) |
| `\\?\Volume{…}\x`, прочие `\\?\…`, `\\.\…` | `Err(device)` | том без буквы непредставим в ядре |

**`HostPaths.posix`.** `toCore(h)`: `''` → `empty`, `<NUL>` → `nul`, не с `/` → `notAbsolute`, иначе
`Ok(h)` **без изменений** — на POSIX `..` после ссылки ОС вычисляет не лексически, а ядро и так
нормализует путь само и проверяет `realpath` (§4.4). `toCoreResolved` совпадает с `toCore`,
`toHost(c)` — `c`. Следствие: `C:\proj` на POSIX-хосте — `notAbsolute`.

**Круг.** Для каждого `h` с `toCore(h) == Ok(c)` верно `toHost(c) != null` и
`toCore(toHost(c)!) == Ok(c)`. Строка `invalidSegment` в `toCore` нужна и для круга: без неё
`C:\proj\x.` давал бы `/c/proj/x.`, а `toHost` — `null`. Свойство проверяется на всей таблице
(`host_paths_test.dart`; чистые функции, тест одинаков на Linux и Windows).

**Регистр** (D4). Буква диска приводится к нижнему регистру, остальные сегменты — нет: приведение
всего пути изменило бы пути, которые видят пользователь и модель, сломало бы каталоги с
регистрозависимостью и тождественность обратного перевода. Для безопасности это fail-closed:
`BoundedEnv` сравнивает с учётом регистра (`/c/PROJ/x` при корне `/c/proj` отклоняется), PERM-11 на
Windows и macOS сравнивает без учёта регистра (запрет шире), а корень сессии и `trusted_projects`
приходят через `realpath` в фактическом регистре. Цена: `C:\Proj` и `C:\proj` без `realpath` дают
разные слаги каталога журналов — как и раньше, и как на macOS.

**Буква диска корня сессии** (D14). Клиент сравнивает пути `fs/*` со своим `cwd` с учётом регистра,
поэтому ACP-сервер запоминает для сессии букву диска в том регистре, в каком её прислал клиент в
`cwd` запроса `session/new` или `session/load`. Исходящий путь ядра внутри корня сессии (по
сегментам) уходит как `toHost` с буквой корня сессии, вне корня — как `toHost` (заглавная буква);
`toHost == null` — правило непредставимого пути (§13.7). Круг сохраняется: `toCore` приводит букву к
нижнему регистру. На POSIX-хосте правило ничего не меняет.

**Границы перевода** (D6). `HostPaths` вызывают только границы; дальше ядро получает путь ядра —
`SessionSpec.cwd`, `loadSession(cwd:)`, `listSessions(cwd:)`, `SessionHeader.cwd` и `cwdSlug`,
фабрики `localEnv`/`localListing`, `CoreConfig.trustedProjects` и `projectRoot`:

| Вход или выход | Кто переводит | Отказ |
|---|---|---|
| `cwd` `session/new`, `session/load`, `session/list` | ACP-сервер, `toCore` (§13.4, §13.5) | `-32602` до создания сессии, лог `acp.cwd.rejected` |
| рабочий каталог хоста (`Directory.current.path`) | `apps/codelab_agent` до `loadServeConfig`, `localEmbeddedAgentOpener` до загрузки конфигурации | код `64` и stderr `codelab-agent: the working directory is not supported: <причина>`; `EmbeddedAgentConfigException` с источником `cwd`. Текст причины везде — `hostPathRejectionText` ядра (рядом с `HostPathRejection`), в том числе у `-32602` сервера |
| `$CODELAB_HOME`, `HOME`/`USERPROFILE`, корни навыков, `cwd` stdio-сервера MCP, пути расширений `codelab_setup` | адаптеры `codelab_agent_io`, `codelab_setup` | как у входа сейчас: `ConfigUsageException`, диагностика `unresolved_root`, проблема конфигурации |
| пути PERM-11 (`agentConfigPathsFor`, `sessionSkillRootsFor`) | `codelab_agent_io`: каноническая форма (результат `resolveSymbolicLinks`) — `toCoreResolved`, лексическая — `toCore` | fail-closed без пропуска: отказ канонической формы — лексическая форма, отказ обеих при сборке хоста — `ConfigUsageException` с ключом источника (у бинаря — код `64`, у открывателя — `EmbeddedAgentConfigException`); у корней навыков сессии — элемент как есть и диагностика `unresolved_root`, остальные корни сохраняются |
| папка проекта пользователя (`projectTrustAt`, `loadProjectExtensions`, `agentDefinitionRowsAt`) | `codelab_agent_io`, `codelab_setup`: проверка до `LocalExecutionEnv`, `realpath` — по пути ядра | проект недоверенный, без канонизации, текст причины без пути |
| вид элемента `skills.extra_roots` | `skill_root_entry.dart` ядра со стилем `HostPaths` вызывающего | абсолютный непредставимый — правило PERM-11 |
| `trusted_projects`, корень проекта | `ConfigLoader`: `toCore` **до** диска, затем `toCoreResolved` (§15.3) | UNC, устройство, недопустимый сегмент — предупреждение `config.trusted_projects.unsupported_path`; прочие — проблема `expected an absolute path`; корень проекта — проблема загрузки |
| `ProjectConfigLoader.loadForProject(canonicalCwd)` (ядро → адаптер) | `FileConfigSource`, `toHost` до вызова загрузчика | проблема `the project folder is not representable on this host`, сессия отклоняется `ProjectConfigException` |
| пути методов `ExecutionEnv` (ядро → `dart:io`) | `LocalExecutionEnv`, `toHost`; `realpath` — `toCoreResolved` (§4.3) | `FileError(unsupported)` / `ExecError(spawnFailed)` до диска |
| исходящие пути ACP: `SessionInfo.cwd`, `ToolCallLocation.path`, `Diff.path`, пути `fs/*` и `cwd` `terminal/create`, пути расширений `_codelab/*` | ACP-сервер, `toHost` с буквой корня сессии (§13.7) | запрос `AcpClientExecutionEnv` не отправляется; прочие поля — как есть; лог `acp.path.unrepresentable` |

Вне `HostPaths` остаётся только приведение разделителей **хоста** для сравнения двух путей хоста
между собой — `config_link_containment.dart` (§15): это не перевод в форму ядра; цель ссылки, которую
`toCore` отклоняет как UNC, устройство или недопустимый сегмент, отклоняет слой. Поддержка UNC и
перевод этого модуля на `HostPaths` — открытая тема §16.3.

## 4.5. Алгоритм: EnvVarsEnv и окружение процессов

1. Базовое окружение процесса (строит `LocalExecutionEnv`, не наследует окружение GUI-процесса целиком): `PATH`, `HOME`, `USER`, `LANG`, `LC_ALL`, `TMPDIR`, `SHELL` — значения из окружения хоста, если заданы; плюс фиксированные `TERM=dumb`, `PAGER=cat`, `GIT_PAGER=cat`, `GIT_TERMINAL_PROMPT=0` (команды не должны ждать интерактивного ввода).
2. `EnvVarsEnv` добавляет переменные сессии из конфигурации (`exec.env`, §15) и секреты по allowlist (`exec.secrets = [{env: GITHUB_TOKEN, secret: github/token}]`): `env` — имя переменной окружения процесса, `secret` — имя секрета в `SecretStore` (§17.5.4); значение читается из `SecretStore` по `secret` при каждом `exec` и передаётся как переменная `env`.
3. `ExecOptions.env` вызова перекрывает оба набора.
4. Значения секретов регистрируются в редакторе (§12): если команда или вывод содержат значение, в транскрипт и лог попадает `[REDACTED]`.

## 4.6. Алгоритм: LocalExecutionEnv.exec

1. Проверить, что `cwd` существует и это каталог; иначе `Err(spawnFailed, message: 'working directory does not exist')`.
2. Запустить `Process.start(shell, ['-c', command], workingDirectory: cwd, environment: env, includeParentEnvironment: false)`, где `shell` = `/bin/sh` (на Windows — `cmd.exe /d /s /c`); переопределяется конфигом `exec.shell`. Ошибка запуска → `Err(spawnFailed)`; нет shell → `Err(shellUnavailable)`.
3. Сразу закрыть `stdin` процесса: интерактивные команды получают EOF, а не зависают.
4. Читать `stdout` и `stderr` параллельно, декодировать `Utf8Decoder(allowMalformed: true)` и складывать в общий кольцевой буфер в порядке поступления чанков. Буфер хранит не больше `outputByteLimit` байт (инструмент `exec` передаёт 1 МиБ, а при включённом выносе — `tools.spill.max_file_bytes`, §17.4.3): при переполнении отбрасывается начало (по границе символа), ставится `truncated = true`. Каждый чанк передаётся в `onOutput`.
5. Ждать первое из трёх: `exitCode`, таймер `timeout`, `cancel.onCancel`.
6. Таймаут или отмена → **завершение дерева процессов**:
   1. Снимок таблицы процессов: `ps -A -o pid=,ppid=,lstart=` с `LC_ALL=C` (на Windows — `%SystemRoot%\System32\taskkill.exe /T /F /PID <pid>` по абсолютному пути и сразу к шагу 7). Процесс в дереве — пара (pid, время старта).
   2. Построить отображение «родитель → дети» и собрать всех потомков корневого процесса (обход в ширину с множеством посещённых: цикл в таблице не зацикливает обход; чтение без корня или своего pid — отказ).
   3. Отправить `SIGTERM` всем собранным процессам, чья пара есть в этом чтении, одним проходом (сначала собираем, потом шлём: иначе убитый родитель «передаёт» детей процессу init, и они выпадают из следующего снимка).
   4. Подождать до 2 с от `SIGTERM` выхода корня и потомков: срок общий для дерева, потомок не получает `SIGKILL` раньше срока, даже если корень вышел сразу.
   5. Отправить `SIGKILL` всем собранным процессам, чья пара есть в повторном снимке, плюс их новым потомкам из него. Корень сигналится по handle; pid ≤ 1, свой процесс и его предки сигналов не получают.

   Шаги 1–5 выполняет `ProcessTree` пакета `codelab_process`, общий с клиентом; тем же путём `kill()` останавливает фоновую задачу (§17.9). `ps` запускается по абсолютному пути из `/bin/ps`, `/usr/bin/ps`, а не по `PATH` (change `add-background-jobs`, D13.9, мера 3). Каждый вызов `ps` ограничен 500 мс, чтения до `SIGTERM` и по сроку делят один бюджет 500 мс. Отказ чтения (нет утилиты из списка, ошибка, превышение предела, неполное чтение) — потомки сигналов этого и следующих проходов не получают, корень получает; `exec` возвращает обычный таймаут или отмену и пишет `exec.tree_walk_failed`, а `kill()` фоновой задачи завершается типизированной ошибкой (change [`add-client-process-tree-termination`](../../../../openspec/changes/archive/2026-12-16-add-client-process-tree-termination/design.md), D2, D4, D5, D7, D9).
7. После завершения процесса дождаться закрытия пайпов не дольше 1 с; затем отписаться от них принудительно (внук мог унаследовать дескриптор и держать пайп открытым). Общее время возврата после сигнала — не больше 5 с (ENV-5).
8. Результат: обычный выход → `Ok(ExecResult(exitCode, output, truncated, duration))`; таймаут → `Err(ExecError(timeout, outputTail: хвост ≤ 64 КиБ, duration))`; отмена → `Err(ExecError(aborted, ...))`.

## 4.7. Алгоритм: AcpClientExecutionEnv

Env выбирается, если клиент объявил в `initialize` `clientCapabilities.fs.readTextFile`,
`fs.writeTextFile` и `terminal`. Метод, для которого возможности нет, возвращает
`Err(unsupported)` (`exec` — `ExecErrorCode.shellUnavailable`) и ни одного запроса не отправляет (`docs/protocols/acp/protocol/09-File System.md`,
`10-Terminal.md`: агент НЕ ДОЛЖЕН вызывать необъявленные методы).

| Метод env | ACP |
|---|---|
| `readText(path, line, limit)` | `fs/read_text_file` с `sessionId`, абсолютным `path`, `line`, `limit` |
| `writeText(path, content)` | `fs/write_text_file` |
| `stat(path)` | в ACP нет stat: `fs/read_text_file` с `limit: 1`; успех → `FileStat(type: file, size: null)`; ошибка «не найдено» → `notFound` |
| `exec(command, options)` | `terminal/create` → `terminal/wait_for_exit` → `terminal/output` → `terminal/release` |
| `listDir`, `readBytes`, `realpath` | не реализуются (в ACP таких методов нет) |

Ошибки JSON-RPC: код `-32002` (resource not found) → `notFound`; прочие коды → `io` с текстом
`message` ответа; разрыв соединения → `io` с текстом `client connection lost`. У порта
`FileSystem` нет токена отмены: при `session/cancel` мост сессии вызывает `abortPending()`, и
ожидающие `fs/*` завершаются `io` с текстом `aborted` (§13.7).

После MVP (§17.11.2): в профиле `agent-serve` для stdio-клиента `BoundedEnv` получает
`BinaryFiles` от локальной ФС агента (та же, что даёт `listDir` для `fileListing` transport
`local`, §10.4); `readBytes` в ACP не отправляется. Для WebSocket-клиента `BinaryFiles` нет.

Алгоритм `exec`:

1. `terminal/create` с `command: "/bin/sh"`, `args: ["-c", command]`, `cwd`, `env` (массив `{name, value}`), `outputByteLimit`. Ответ — `terminalId`; вызвать `options.onTerminal(terminalId)` (ACP-проекция встраивает `{"type":"terminal","terminalId"}` в `tool_call`).
2. Гонка: `terminal/wait_for_exit` против таймера `timeout` и `cancel.onCancel`.
3. Таймаут или отмена → `terminal/kill`.
4. `terminal/output` → `output`, `truncated`, `exitStatus`.
5. `terminal/release` — **всегда**, в блоке `finally`, в том числе если шаги 2–4 завершились ошибкой (ENV-7). Ошибка самого `release` только логируется.
6. Результат: как в §4.6, шаг 8; `exitCode`/`signal` — из `wait_for_exit` или `exitStatus`.

Пример обмена (кадры укорочены):

```json
{"jsonrpc":"2.0","id":11,"method":"terminal/create","params":{"sessionId":"sess_1","command":"/bin/sh","args":["-c","dart test"],"cwd":"/work/demo","env":[{"name":"GIT_PAGER","value":"cat"}],"outputByteLimit":1048576}}
{"jsonrpc":"2.0","id":11,"result":{"terminalId":"term_7"}}
{"jsonrpc":"2.0","id":12,"method":"terminal/wait_for_exit","params":{"sessionId":"sess_1","terminalId":"term_7"}}
{"jsonrpc":"2.0","id":12,"result":{"exitCode":1,"signal":null}}
{"jsonrpc":"2.0","id":13,"method":"terminal/output","params":{"sessionId":"sess_1","terminalId":"term_7"}}
{"jsonrpc":"2.0","id":13,"result":{"output":"00:01 +3 -1: Some tests failed.\n","truncated":false,"exitStatus":{"exitCode":1,"signal":null}}}
{"jsonrpc":"2.0","id":14,"method":"terminal/release","params":{"sessionId":"sess_1","terminalId":"term_7"}}
{"jsonrpc":"2.0","id":14,"result":null}
```

При отмене между `id: 12` и ответом: агент отправляет `terminal/kill`, затем `terminal/output` и
`terminal/release`; ответ на `wait_for_exit`, если придёт позже, игнорируется.

`ls` и `search` поверх этого env недоступны (нет `DirectoryListing`): профиль выключает их с
причиной (§10). При подключении по stdio клиент и агент на одной машине, поэтому `ls` и `search` работают по локальной файловой системе под `BoundedEnv`; по WebSocket они выключены с причиной (§10.4, §16.2). Сборка — `ListingOverlayEnv(AcpClientExecutionEnv, local)`: `listDir` и `stat` локальные (каталог через клиента не проверить), а содержимое файлов, в том числе для `search`, читается через клиента — он отдаёт и несохранённые правки редактора.

## 4.8. Алгоритм: MemoryExecutionEnv

1. Хранилище — `SplayTreeMap<String, _Node>` по абсолютному нормализованному пути; узел — файл (`Uint8List` + `modified`) или каталог. Корень `/` и `cwd` существуют всегда.
2. `writeText` создаёт все недостающие каталоги-предки; запись в путь, где предок — файл, → `notDirectory`.
3. `readText` декодирует UTF-8 строго (`allowMalformed: false`); ошибка → `notText`. Срез `line`/`limit` — по `\n`.
4. `listDir` — прямые потомки в лексикографическом порядке путей.
5. `modified` берётся из `Clock` хоста — тесты детерминированы.
6. `exec` → `Err(ExecError(shellUnavailable, message: 'shell is not available on this platform'))`.
7. Ссылок нет, поэтому `PathResolver` не реализуется: `BoundedEnv` обходится нормализацией.

## 4.9. Инварианты

1. **ENV-1.** Методы `FileSystem` и `Shell` не бросают для ожидаемых ошибок (нет файла, нет прав, таймаут, отмена); исключение — только дефект реализации.
2. **ENV-2.** Ни один инструмент не получает базовый env в обход `BoundedEnv`.
3. **ENV-3.** Путь вне корня сессии отклоняется до вызова базового env, в том числе через `..`, символическую ссылку и соседний каталог с общим префиксом имени. Единственное исключение — чтение из `readOnlyRoots` (§4.4, шаг 9; SKL-9, SPL-5): только операции чтения и только каталоги загруженных skills и каталог выноса текущей сессии; запись, правка, удаление и `cwd` команды в них отклоняются так же, даже если они лежат внутри корня сессии.
4. **ENV-4.** Декораторы пробрасывают опциональные возможности базового env только если могут сохранить свои гарантии (`BoundedEnv` проверяет путь и для `listDir`, и для `readBytes`, и для `cwd` у `spawn`). Возможности, которой нет у внутреннего env, у декоратора тоже нет — в том числе `BackgroundShell` у `BoundedEnv` и `ListingOverlayEnv` (§4.2, «Правило обёрток»; §10.8).
5. **ENV-5.** `exec` с отменой или таймаутом возвращает управление не позже чем через 5 с после сигнала, даже если процесс не реагирует на SIGTERM.
6. **ENV-6.** Переменные окружения `exec` — только явные (`ExecOptions.env`, `EnvVarsEnv`) плюс минимальный базовый набор (§4.5); значения секретов не попадают в транскрипт.
7. **ENV-7.** `AcpClientExecutionEnv` всегда вызывает `terminal/release` для созданного терминала, включая пути ошибки и отмены.

## 4.10. Обоснование решения

* **Узкий базовый `FileSystem`.** В базовый интерфейс входят только операции, которые есть у
  всех реализаций, включая ACP-клиента. Листинг, бинарное чтение и `realpath` — опциональные
  возможности: инструмент, которому они нужны, проверяет их явно, а профиль выключает его, если
  возможности нет. Это честнее, чем эмулировать листинг там, где его нет.
* **Граница рабочей папки — отдельный обязательный декоратор.** Одна проверка в одном месте через
  нормализованный путь и сравнение сегментов: дефект «строковый префикс» (`/proj_evil` проходит
  проверку `/proj`) невозможен по построению. Отдельный декоратор проще протестировать на всех
  реализациях сразу.
* **`realpath` существующего префикса.** Проверка только нормализованной строки пропускает
  символическую ссылку наружу; проверка `realpath` целого пути не работает для нового файла.
  Разрешение самого длинного существующего префикса закрывает оба случая.
* **Ошибка `realpath` существующего префикса — отказ.** Если префикс существует (`stat` прошёл), а
  `realpath` вернул `Err`, цель отклоняется, а не проверяется лексически. Лексический откат
  безопасен, только пока всё, что `realpath` не разрешает, и лексически лежит вне корня. Это
  перестало быть так, когда `realpath` начал отказывать на результатах ОС, непредставимых в ядре
  (§4.4.1, `toCoreResolved`): junction или подключённый сетевой диск **внутри** корня, ведущий на
  UNC, лексически выглядит путём внутри корня, а на деле выводит за него — откат был бы fail-open
  (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»). Отказ дешевле: путь, который
  ядро не может проверить, ему и не нужен. Цена — проект на сетевом диске на Windows не
  открывается, пока нет поддержки UNC (§16.3); гонка «префикс удалён между `stat` и `realpath`» тоже
  даёт отказ — безопасная сторона. То же правило действует для `cwd` сессии в ACP-сервере (§13.4) и
  для корня `BoundedEnv`.
* **Ненулевой код возврата — `Ok`.** Упавший тест — нормальный результат команды, который модель
  должна увидеть с выводом; `Err` зарезервирован для случаев, когда команда не выполнилась.
* **Дерево процессов через снимок таблицы.** Dart не даёт создать новую process group при
  `Process.start`; обход потомков по `ps` работает одинаково на macOS и Linux и убивает внуков
  (`npm test` запускает node, node запускает воркеры).
* **Закрытый `stdin` и `GIT_TERMINAL_PROMPT=0`.** Агент не умеет отвечать на интерактивные
  вопросы команды; без этого команда висит до таймаута.

## 4.11. Как проверить

* `bounded_env_test.dart` — табличный тест §4.4 поверх `MemoryExecutionEnv` и (в `_io`) поверх `LocalExecutionEnv` с реальными ссылками во временном каталоге: все строки таблицы, включая `/proj_evil` и ссылку наружу; внутренний env не получает ни одного вызова для отклонённого пути (ENV-3).
* `bounded_env_capabilities_test.dart`: обёртка над env без `DirectoryListing` не реализует `DirectoryListing`; над env с ним — реализует и проверяет путь (ENV-4).
* `bounded_env_test.dart`, `listing_overlay_env_test.dart` (change `add-background-jobs`): `spawn` с `cwd` `../outside` → `Err(outsideWorkspace)` без вызова внутреннего env, с `cwd` `sub` — доходит до него с абсолютным путём; `BoundedEnv` над `MemoryExecutionEnv` — не `BackgroundShell`; `ListingOverlayEnv` отдаёт `spawn` основному env, а над основным env без `BackgroundShell` (и env листинга с ним) порт не реализует, `DirectoryListing` — реализует.
* `local_background_shell_test.dart` (`codelab_agent_io`, Dart VM): `spawn` возвращается до выхода процесса; `kill()` дважды — процесс и внук не живы, второй вызов без новых сигналов; `cat` получает конец ввода; несуществующий `cwd` → `spawnFailed`.
* `wiring_single_env_test.dart`: все инструменты сборки получили один и тот же экземпляр внешнего `BoundedEnv` (ENV-2).
* `execution_env_contract.dart` — общий набор, который прогоняется на `MemoryExecutionEnv`, `LocalExecutionEnv` и `AcpClientExecutionEnv` с fake-клиентом: чтение диапазона строк, запись с созданием родителей, `notFound`, `isDirectory`, `notText`, отсутствие исключений (ENV-1). Для `AcpClientExecutionEnv` — с `clientBacked: true`: клиент различает только «не найдено», поэтому набор требует ошибку-значение без точного кода, а `stat` — файл без размера и без каталогов.
* `local_exec_test.dart`: ненулевой код → `Ok`; таймаут с `sh -c 'trap "" TERM; sleep 60'` → `Err(timeout)` не позже 5 с (ENV-5); вывод больше лимита → хвост и `truncated`; окружение не содержит переменной, заданной в тестовом процессе, но не в allowlist (ENV-6); `read` из `stdin` получает EOF.
* `acp_client_env_test.dart` на fake ACP-клиенте: успех, ненулевой код, таймаут, отмена, ошибка `wait_for_exit` — во всех случаях `terminal/release` вызван ровно один раз (ENV-7); без capability `terminal` — `Err(unsupported)` и ни одного кадра.

---

← [3. Отмена](03-cancellation.md) · [Оглавление ядра](../agent-core-architecture.md) · [5. Цикл агента](05-agent-loop.md) →
