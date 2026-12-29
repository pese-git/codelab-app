## ADDED Requirements

### Requirement: Стиль путей хоста ACP-сервера
`AcpServerConfig` SHALL иметь поле `hostPaths` — вариант `HostPaths` хоста агента, по умолчанию `HostPaths.posix`; при `HostPaths.posix` поведение сервера SHALL совпадать с прежним (design.md change `unify-host-paths`, D6, D7). Сервер НЕ SHALL определять стиль путей по виду строки `cwd` и НЕ SHALL импортировать `dart:io` или `package:path` (PKG-3, allowlist пакета не меняется).

#### Scenario: Умолчание POSIX
- **WHEN** сервер создан без `hostPaths`, и клиент вызывает `session/new` с `cwd` `C:\proj` (в JSON-тексте запроса — `"cwd": "C:\\proj"`, `\` экранирован), а затем с `cwd` `/work/demo`
- **THEN** первый запрос даёт `-32602` `cwd must be an absolute path`, второй создаёт сессию с `SessionSpec.cwd` `/work/demo`, а исходящие пути этой сессии уходят без изменений

### Requirement: Входящий cwd — путь ядра
Сервер SHALL переводить `cwd` `session/new`, `session/load` и `session/list` через `hostPaths.toCore` до любого обращения к окружению и до создания сессии. Дальше он SHALL передавать только путь ядра: в `SessionSpec.cwd`, `AgentRuntime.loadSession(cwd:)`, `AgentRuntime.listSessions(cwd:)`, фабрики `localEnv`/`localListing` и проверку существования каталога, поэтому `SessionHeader.cwd` и `cwdSlug` строятся от пути ядра.

Значения `cwd` в сценариях — строки после разбора JSON, `\` в code span записан как есть; в JSON-тексте запроса он экранируется (`C:\proj` передаётся как `"C:\\proj"`).

#### Scenario: cwd Windows на Windows-хосте
- **WHEN** сервер создан с `hostPaths: HostPaths.windows`, и клиент вызывает `session/new` с `cwd` `C:\proj`
- **THEN** сессия создаётся с `SessionSpec.cwd` `/c/proj`, фабрика `localEnv` и проверка существования каталога получают `/c/proj` (`host_paths_server_test.dart`; тест идёт на любой ОС)

#### Scenario: session/load и session/list с cwd Windows
- **WHEN** сервер с `hostPaths: HostPaths.windows` получает `session/load` с `cwd` `C:\proj`, а затем `session/list` с `cwd` `c:/proj`
- **THEN** `AgentRuntime.loadSession` получает `cwd` `/c/proj`, `AgentRuntime.listSessions` — `cwd` `/c/proj`

#### Scenario: Две записи одной папки
- **WHEN** сервер с `hostPaths: HostPaths.windows` создаёт сессии с `cwd` `C:\proj` и `c:/proj/`, затем клиент вызывает `session/list` с `cwd` `C:\proj`
- **THEN** в ответе обе сессии, у каждой `cwd` — `C:\proj`; журналы лежат в одном каталоге `cwdSlug('/c/proj')`

### Requirement: Отказ во входящем cwd
Отказ `hostPaths.toCore` для `cwd` SHALL давать `-32602` до создания сессии: причины `unc` и `device` — с сообщением `cwd is not supported: UNC and device paths`, `invalidSegment` — `cwd is not supported: invalid Windows path segment`, остальные — `cwd must be an absolute path`.

Если окружение для проверки каталога (`localEnv` или `localListing`) реализует `PathResolver`, а `realpath` переведённого `cwd` вернул `Err`, тогда как `stat` того же `cwd` — существующая запись типа каталог или ссылка (`FileType.directory` или `FileType.link`: так выглядит junction на UNC), сервер SHALL отвечать `-32602` `cwd is not supported: cannot resolve real path` и НЕ SHALL открывать сессию с лексическим корнем (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»); если `stat` не прошёл или вернул файл — прежнее `cwd does not exist`.

Тексты причин `cwd is not supported: …` SHALL браться из той же функции ядра, что и тексты отказа рабочего каталога бинаря и встроенного агента (`hostPathRejectionText`; design.md change `unify-host-paths`, D6 «Тексты причин отказа»).

Каждый отказ SHALL писать лог `acp.cwd.rejected` с `method`, `request_id` (id JSON-RPC запроса) и `reason` (имя `HostPathRejection` или `realpath`), без самого пути.

#### Scenario: Отказы cwd на Windows-хосте
- **WHEN** сервер с `hostPaths: HostPaths.windows` получает `session/new` с `cwd` `/c/proj`, `C:proj`, `demo`, `\\server\share\proj`, `\\?\C:\proj` или `C:\proj\nul`
- **THEN** первые три дают `-32602` `cwd must be an absolute path`, следующие два — `-32602` `cwd is not supported: UNC and device paths`, последний — `-32602` `cwd is not supported: invalid Windows path segment`; сессия не создаётся, фабрика `localEnv` не вызывается, в логе `acp.cwd.rejected` с причинами `rootRelative`, `driveRelative`, `notAbsolute`, `unc`, `device`, `invalidSegment`, с `request_id` каждого запроса и без пути

#### Scenario: realpath существующего cwd не удался
- **WHEN** сервер с `hostPaths: HostPaths.windows` и `localEnv`, который возвращает фейк с `PathResolver`: `stat('/c/proj')` — каталог, а `realpath('/c/proj')` — `Err(FileError(unsupported))` (так `LocalExecutionEnv` отвечает на junction или подключённый диск, ведущий на UNC); клиент вызывает `session/new` с `cwd` `C:\proj`
- **THEN** ответ — `-32602` `cwd is not supported: cannot resolve real path`, сессия не создаётся, `AgentRuntime.createSession` не вызывается, в логе `acp.cwd.rejected` с `reason` `realpath` и без пути (`host_paths_server_test.dart`, идёт на любой ОС)

#### Scenario: realpath ссылки-cwd не удался
- **WHEN** тот же фейк, но `stat('/c/proj')` возвращает `FileType.link` (junction на UNC), а `realpath('/c/proj')` — `Err(FileError(unsupported))`; клиент вызывает `session/new` с `cwd` `C:\proj`
- **THEN** ответ — `-32602` `cwd is not supported: cannot resolve real path`, а не `cwd does not exist`; сессия не создаётся, в логе `acp.cwd.rejected` с `reason` `realpath` (`host_paths_server_test.dart`, идёт на любой ОС)

#### Scenario: Отказ cwd в session/list
- **WHEN** сервер с `hostPaths: HostPaths.windows` получает `session/list` с `cwd` `C:proj`
- **THEN** ответ — `-32602` `cwd must be an absolute path`, `AgentRuntime.listSessions` не вызывается, в логе `acp.cwd.rejected` с `method` `session/list` и `request_id` запроса

### Requirement: Исходящие пути в форме хоста
Пути, которые сервер отправляет клиенту, SHALL переводиться `hostPaths.toHost`: `SessionInfo.cwd`, `ToolCallLocation.path` и `Diff.path` (в `session/update`, в `session/request_permission` и при повторе истории `session/load`), пути в расширениях `_codelab/*` и пути запросов `AcpClientExecutionEnv` (`path` в `fs/read_text_file` и `fs/write_text_file`, `cwd` в `terminal/create`).

Сервер SHALL запоминать для каждой сессии корень в форме хоста — `toHost` пути ядра её `cwd` с буквой диска в том регистре, в каком её прислал клиент в `cwd` запроса `session/new` или `session/load`, открывшего сессию (design.md change `unify-host-paths`, D14). Путь ядра внутри корня сессии (по сегментам) SHALL уходить как `toHost` с буквой диска корня сессии, путь вне корня — как `toHost` без изменений. `SessionInfo.cwd` в ответе `session/list` с `cwd` запроса SHALL брать букву диска из `cwd` запроса, если путь ядра сессии совпадает с переведённым `cwd` запроса. Для любого исходящего пути `o` SHALL выполняться `toCore(o) == Ok(c)`, где `c` — исходный путь ядра. На POSIX-хосте пути SHALL уходить без изменений.

#### Scenario: Исходящие пути в форме хоста
- **WHEN** у сессии сервера с `hostPaths: HostPaths.windows` и `cwd` `C:\proj` инструмент `edit` правит `src/a.dart`
- **THEN** `tool_call` несёт `locations[0].path` `C:\proj\src\a.dart`, а содержимое `diff` — `path` `C:\proj\src\a.dart`

#### Scenario: Регистр буквы диска cwd клиента
- **WHEN** сервер с `hostPaths: HostPaths.windows` создаёт сессию с `cwd` `c:\proj` (без `localEnv`, клиент объявил `fs` и `terminal`); инструмент `edit` правит `src/a.dart`, затем агент выполняет команду
- **THEN** `locations[0].path` и `path` в `diff` — `c:\proj\src\a.dart`, `fs/write_text_file` уходит с `path` `c:\proj\src\a.dart`, `terminal/create` — с `cwd` `c:\proj`; запрос `session/request_permission` для той же правки несёт те же `c:\proj\…` (`host_paths_server_test.dart`, идёт на любой ОС)

#### Scenario: Путь вне корня сессии
- **WHEN** проекция сессии сервера с `hostPaths: HostPaths.windows` и корнем `c:\proj` получает событие инструмента с `Location` `/d/x.txt` и `/c/other/y.txt`
- **THEN** `locations` — `D:\x.txt` и `C:\other\y.txt`: вне корня сессии буква диска — как у `toHost`

#### Scenario: Повтор истории с буквой диска запроса
- **WHEN** у сервера с `hostPaths: HostPaths.windows` сессию, созданную с `cwd` `C:\proj`, в которой `edit` правил `src/a.dart`, загружают `session/load` с `cwd` `c:\proj`
- **THEN** `ToolCallLocation.path` и `Diff.path` в повторе истории — `c:\proj\src\a.dart`

#### Scenario: Файлы и команды через клиента в форме хоста
- **WHEN** сессия сервера с `hostPaths: HostPaths.windows` и `cwd` `C:\proj` без `localEnv` читает и пишет `src/a.dart` и выполняет команду, а клиент объявил `fs` и `terminal`
- **THEN** агент отправляет `fs/read_text_file` и `fs/write_text_file` с `path` `C:\proj\src\a.dart` и `terminal/create` с `cwd` `C:\proj`

### Requirement: Непредставимый исходящий путь
Если `hostPaths.toHost` возвращает `null`, запрос `AcpClientExecutionEnv` НЕ SHALL отправляться, а результат SHALL быть `Err(FileError(unsupported, path))` для `fs/*` или `Err(ExecError(spawnFailed))` для `exec`. Прочие поля SHALL отправляться как есть. В обоих случаях SHALL писаться лог `acp.path.unrepresentable` уровня `warning` с `field` (имя поля или метода, например `fs/write_text_file.path`) и `session_id`, без пути.

#### Scenario: Непредставимый путь не уходит клиенту
- **WHEN** `AcpClientExecutionEnv` с `HostPaths.windows` получает `readText('/server/share/a.txt')`, `writeText` по пути `/c/proj/a\..\..\x` (сегмент с `\`, design.md, D3) или `exec` с `ExecOptions.cwd: '/'`
- **THEN** результат — `Err(FileError(unsupported))` или `Err(ExecError(spawnFailed))`, запросы `fs/read_text_file`, `fs/write_text_file` и `terminal/create` не отправлены, а в логе `acp.path.unrepresentable` с `field` метода и `session_id` сессии, без пути

#### Scenario: Непредставимый путь в проекции
- **WHEN** проекция сервера с `hostPaths: HostPaths.windows` получает событие инструмента с `Location` `/server/share/a.txt`
- **THEN** `locations[0].path` уходит как `/server/share/a.txt`, в логе `acp.path.unrepresentable` уровня `warning` с полем и `session_id`, без пути
