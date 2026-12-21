# codelab_client_io

Адаптеры `dart:io` для клиентского слоя CodeLab: файлы, процессы, сокеты и JSON-файлы. Пакеты `codelab_client_core` и `codelab_client_acp` web-безопасны и описывают только порты. Терминальный клиент `codelab` и CodeLab app на десктопе нуждаются в одних и тех же реализациях этих портов. Пакет хранит их в одном месте.

Политики здесь нет. Правила очереди, профилей и недавних проектов живут в `codelab_client_core`; пакет переносит их на файловую систему, процессы и сокеты.

## Место в архитектуре

Пакет — сторона `client`, слой `io` (ADR-0002): чистый Dart, без Flutter, не web-безопасен. Адаптеры создаются в composition root клиентов; Cubit-ы CodeLab app берут из пакета только тип порта `DirectoryExists`.

```mermaid
flowchart LR
  cli["apps/codelab_cli"] --> io["codelab_client_io"]
  desktop["apps/codelab_desktop"] --> io
  io --> core["codelab_client_core"]
  io --> acp["codelab_client_acp"]
  io --> proto["codelab_acp_protocol"]
  io --> transports["codelab_acp_transports (io.dart)"]
  io --> process["codelab_process"]
```

Стрелки — зависимости из `pubspec.yaml`; `path` — служебная. Обратные зависимости — `apps/codelab_cli` и `apps/codelab_desktop`. Расширять список зависимостей пакета можно только через OpenSpec change (сторож `melos run guard`).

## Что внутри

Публичное API экспортирует `lib/codelab_client_io.dart`.

| Часть | Для чего | Порт |
|---|---|---|
| `IoTextFileIo` | чтение и запись текстовых файлов для `fs/read_text_file` и `fs/write_text_file` | `TextFileReader`, `TextFileWriter` (`codelab_client_acp`) |
| `IoTerminalProcessRunner` | запуск процессов для `terminal/*`, сбор вывода, хвост вывода `outputTail`, сигнал `changes` об изменении вывода и выходе, завершение процесса вместе с потомками (`SIGTERM`, затем `SIGKILL`) | `TerminalProcessRunner` (`codelab_client_acp`) |
| `ioTransportResolver`, `stdioTreeLogger` | профиль подключения превращается в stdio- или WebSocket-транспорт; с `logger` пишет `stdio_agent_tree_terminated` при закрытии stdio-агента. `stdioTreeLogger(logger)` — готовый `onTreeTerminated` для приложений со своими фабриками транспорта | `TransportResolver` (`codelab_client_core`) |
| `IoProjectFiles` | дерево и просмотр файлов проекта | `ProjectFiles` (`codelab_client_core`) |
| `JsonFileProfileStore` | профили подключения в `profiles.json` | `ProfileStore` (`codelab_client_core`) |
| `JsonFileRecentProjectsStore` | недавние проекты в `recent_projects.json`, общий у CLI и app | `RecentProjectsStore` (`codelab_client_core`) |
| `IoThemeLibrary` | пользовательские темы: каталог `themes/*.json` и импорт файла темы | `ThemeLibrary` (`codelab_client_core`) |
| `WorkingDirectoryProvider`, `IoWorkingDirectoryProvider` | рабочая папка процесса клиента (`Directory.current`) | — |
| `DirectoryExists`, `ioDirectoryExists` | проверка, что папка проекта ещё существует | — |
| `resolveCodelabHome`, `CodelabHomeException` | единое правило вычисления `$CODELAB_HOME` | — |

Константа `acpClientIoPackageName` — имя пакета.

## Как использовать

Composition root создаёт адаптеры один раз и передаёт их в ядро клиента.

```dart
const textFileIo = IoTextFileIo();

final application = AcpClientApplication(
  transport: transport,
  clientInfo: const Implementation(name: 'my-client', version: '1.0.0'),
  textFileReader: textFileIo,
  textFileWriter: textFileIo,
  terminalProcessRunner: const IoTerminalProcessRunner(),
);

final home = resolveCodelabHome(Platform.environment);
final profiles = JsonFileProfileStore('$home/profiles.json');
final resolver = ioTransportResolver(secrets: mySecretSource, logger: myLogger);
```

`resolver` передают в `ClientWorkspace(resolvers: [...])`. Живой пример — `apps/codelab_cli/lib/src/composition_root.dart`.

Свой запуск процесса для `IoTerminalProcessRunner`:

- `IoTerminalProcessRunner({TerminalProcessStart? start, Logger? logger})`. `kill()` запуска по умолчанию завершает процесс команды и его потомков (`SIGTERM`, общий срок 2 с, затем `SIGKILL`; не позже ~3 с). С `logger` после каждой остановки пишется событие `terminal_process_tree_terminated` с полями `descendants`, `killed`, `snapshot` (без pid, команды и `cwd`; `warning` при `snapshot: failed`). Без `start` раннер запускает команду через `Process.start` и наследует окружение приложения целиком (пустой `env` запроса означает «окружение приложения без добавок»). Буфер вывода, `outputByteLimit`, хвост `outputTail`, `changes`, `waitForExit` и `kill` — одна реализация при любом запуске.
- Для приложений со своими фабриками stdio-транспорта: `stdioTreeLogger(logger)` даёт обратный вызов `onTreeTerminated` для `StdioAcpTransport`.
- `TerminalProcessStart` — функция запуска с именованными аргументами `command`, `args`, `env`, `cwd`; она возвращает `TerminalProcessIo`: потоки `stdout` и `stderr`, `exit` (сырой код выхода, как `Process.exitCode`) и `kill()`. Ошибка запуска превращается в `TerminalStartFailure`.
- Зачем: раннер встроенного агента не должен наследовать окружение приложения (там лежат переменные, из которых конфигурация подставляет ключи провайдеров). Composition root клиента передаёт `start`, который запускает процесс через `hostProcessLauncher` моста [`codelab_embedded`](../codelab_embedded/README.md), и адаптирует его `EmbeddedProcess` к `TerminalProcessIo`. Клиентский слой при этом не импортирует `package:codelab_agent_*`.
- Срок `kill()`: `Future` завершается за время, которое задаёт запуск. У запуска по умолчанию это не позже около 3 секунд (SIGTERM дереву, затем SIGKILL выжившим). Запуск моста останавливает дерево тем же `ProcessTree` (в `HostProcess` пакета `codelab_agent_io`): не позже около 2,5 секунд (общий срок дерева 2 с плюс остаток бюджета `ps` 500 мс). Срок не обрезается по таймеру: обрезка оставила бы остановку без владельца.
- Для профиля встроенного агента `start` передают composition root CLI (`apps/codelab_cli/lib/src/embedded_transport_resolver.dart`) и desktop (`apps/codelab_desktop/lib/app/embedded_transport_resolver.dart`): они включают `execThroughClient: true`. Для внешних профилей `start` не задаётся.

Что вернётся при ошибках:

- `IoTextFileIo`: нет файла — `FsNotFoundFailure`, другая ошибка файловой системы — `FsIoFailure`.
- `IoTerminalProcessRunner`: процесс не запустился — `TerminalStartFailure`.
- `IoProjectFiles`: `ProjectFilesFailure` без содержимого файла.
- `resolveCodelabHome`: `CodelabHomeException` для `~user/…`, для `~` без домашнего каталога и когда нет ни `CODELAB_HOME`, ни `HOME`/`USERPROFILE`. Правило и таблица значений — в [каталоге `CODELAB_HOME`](../../../docs/ops/codelab-home.md).

### Как `ioTransportResolver` выбирает транспорт

Резолвер — это `ConfigTransportResolver` из `codelab_client_core` с подставленными фабриками `StdioAcpTransport.new` и `WebSocketAcpTransport.new` из `codelab_acp_transports/io.dart`. Строки `stdio:…` и `ws://…` резолвер не разбирает: их превращает в профиль хост (в CLI — `apps/codelab_cli/lib/src/profiles/profile_arg.dart`). Резолвер получает уже готовый профиль.

| Профиль | Что делает резолвер |
|---|---|
| `StdioProfile` (`stdio:…`) | процесс `command` с `args` и `env`; `cwd` — корень процесса агента, если `runInProjectDirectory` истинно, иначе не задан |
| `WebSocketProfile` (`ws://…`, `wss://…`) | WebSocket-соединение по `uri`; токен — значение `tokenRef`, прочитанное из `secrets`; нет `tokenRef` или `secrets` — токена нет |
| `EmbeddedProfile` (`embedded`, `default`) | не поддерживается: `supports` возвращает `false`. Встроенного агента открывает резолвер самого приложения (`EmbeddedTransportResolver` в `apps/codelab_cli` и `apps/codelab_desktop`) поверх `codelab_embedded` |

Профиль без подходящего резолвера даёт `UnsupportedConnectionProfileException`. Встроенный агент в `profiles.json` не записывается: `JsonFileProfileStore.save` отклоняет `EmbeddedProfile` и зарезервированные id (`embedded`, `default`) через `ArgumentError`, а файл не меняется. Записи `default` из старых файлов `load` возвращает как есть, `remove` их удаляет.

### Что хранят JSON-файлы

- `JsonFileProfileStore` пишет `{"version": 1, "profiles": [...]}`. Секреты в файл не попадают: у WebSocket-профиля только ссылка `tokenRef`. Нет файла — пустой список; битый файл, другая версия или неизвестный тип профиля — `FormatException`.
- `JsonFileRecentProjectsStore` пишет `{"version": 1, "projects": [{"path", "lastOpenedAt"}]}`: правило списка (одна запись на путь, последний открытый первым, не больше `recentProjectsLimit`) берёт у `mergeRecentProjects` из `codelab_client_core`. Нет файла — пустой список; нечитаемый файл, другая версия или запись неверного вида — `FormatException`, и `record` с `merge` файл при этом не меняют. Операции одного экземпляра идут по очереди; между процессами порядок не гарантирован, при одновременной записи может потеряться одна запись. Файл `$CODELAB_HOME/recent_projects.json` использует и CLI, и CodeLab app.
- `IoThemeLibrary` читает `<home>/themes/*.json` (подкаталоги не обходятся, а подкаталог с именем вида `x.json` даёт запись с ошибкой `unreadable`; не больше 64 КиБ на файл; нет каталога — пустой список, не каталог или нечитаем — `ThemeCatalogException`; сбой чтения одного файла — запись с ошибкой, а не исключение). Импорт копирует файл байт в байт под именем из его поля `name`, а не из имени источника; файл с тем же содержимым не перезаписывается, существующую тему без `replace` не заменяет.
- Запись идёт во временный файл в том же каталоге с `flush: true`, затем `rename`. После сбоя питания остаётся целый старый или целый новый файл.

Где лежат эти файлы и кто их пишет — в [каталоге `CODELAB_HOME`](../../../docs/ops/codelab-home.md), в [эксплуатации `codelab`](../../../apps/codelab_cli/doc/operations.md) и в [эксплуатации CodeLab app](../../../apps/codelab_desktop/doc/operations.md).

## Границы рабочей папки

Здесь два разных механизма.

**`fs/*` и `terminal/*`.** Адаптеры `IoTextFileIo` и `IoTerminalProcessRunner` пути не проверяют. Ограничение `path` и `cwd` рабочей папкой сессии делает ядро клиента до вызова адаптера: `resolveWithinWorkingDirectory` в `codelab_client_acp` (`lib/src/domain/fs_access.dart`), вызывается из `AcpClientApplication`. Это единственный рубеж по `AGENTS.md` §10, поэтому адаптер нельзя подключать в обход `AcpClientApplication`.

**Панель Files.** `IoProjectFiles` проверяет границу сам: считает realpath корня и цели до перечисления и чтения, поэтому символическая ссылка внутри проекта не выводит наружу. Перечисляется один уровень (до 5000 записей, `.git` скрыт), читается не больше `maxBytes + 1` байт. Между проверкой и открытием ссылку можно подменить; окно узкое, чтение только на чтение. Подробности — в doc-комментарии класса и в design change `add-file-preview-and-tree`.

## Тесты

```bash
cd packages/dart/codelab_client_io
fvm dart test
```

Тесты идут на Dart VM: настоящие файлы во временной папке, дочерние процессы `/bin/sh`, агент из `codelab_acp_testing` и WebSocket-сервер на loopback. Сети наружу нет.

## Руководство разработчика

Подробнее — в [`doc/README.md`](doc/README.md): карта `lib/src/`, кто собирает адаптеры, форматы файлов и рецепт нового JSON-хранилища.

## Правила пакета

Правила для изменений — в [`AGENTS.md`](AGENTS.md). Главное: `lib/**` не импортирует Flutter, секреты не пишутся в файлы, политики в пакете нет.

## Смотрите также

- [`codelab_client_core`](../codelab_client_core/README.md) — порты и политики клиентского слоя.
- [`codelab_client_acp`](../codelab_client_acp/README.md) — протокольный клиент и порты `fs/*`, `terminal/*`.
- [`codelab_acp_transports`](../codelab_acp_transports/README.md) — транспорты stdio и WebSocket.
- [`codelab_embedded`](../codelab_embedded/README.md) — встроенный агент, который открывают резолверы приложений.
- [Разработка `codelab`](../../../apps/codelab_cli/doc/01-overview.md), [разработка CodeLab app](../../../apps/codelab_desktop/doc/01-overview.md).
