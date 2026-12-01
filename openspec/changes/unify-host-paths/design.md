## Context

Ядро агента работает только с POSIX-путями (`agent-core-architecture` §4.4; D3 change `add-agent-core-loop-and-tools`). На Windows `LocalExecutionEnv` переводит путь хоста в путь ядра и обратно (`C:\proj\a.txt` ↔ `/c/proj/a.txt`) функциями `toCorePath`/`toHostPath`. Инвариант держится ради containment: `BoundedEnv`, `normalizePath`, `isInside` сравнивают строки по сегментам `/`. Такое сравнение детерминировано и тестируется на любой ОС — это приоритет 1 (`AGENTS.md` §2).

Пробел в другом: не определено, **где** путь хоста становится путём ядра. Поэтому каждый вход решал это сам:

| Вход | Где сейчас | Что не так |
|---|---|---|
| `cwd` `session/new`/`load`/`list` | `agent_server.dart` `_isAbsolute` (регулярка, `f24481a9`) | проверяет, но не переводит: в ядро уходит `C:\proj` |
| пути методов `ExecutionEnv` | `LocalExecutionEnv._host`, ветка `_hostAbsolute` (`ebe11690`) | env принимает две формы — следствие строки выше |
| `$CODELAB_HOME`, `HOME` | `ProjectFilesLoader._corePathOrNull` (`f7630a3f`) | перевод по месту |
| `trusted_projects`, корень проекта | `ConfigLoader._withCanonicalTrust`, `_canonical` | остаются в форме хоста (по чтению кода) |
| пути PERM-11, корни навыков, `cwd` MCP | `agent_config_paths.dart`, `skill_roots.dart`, `stdio_process_transport.dart` | переводят `toCorePath`/`toHostPath` — правильно, но каждый сам |
| исходящие пути ACP | `event_projection.dart`, `acp_client_env.dart` | уходят в форме ядра `/c/…` |
| `CODELAB_CONFIG` | `isAbsoluteConfigPath` (своя регулярка, без UNC) | третье определение «абсолютного» |

Что проверено в `path-1.9.1` (кэш pub; `pubspec.lock` — 1.9.1, ограничение в workspace — `^1.9.0`):
- в `lib/` нет `dart:io`; текущий каталог берётся через `Uri.base`;
- готовые контексты `p.posix`, `p.windows`, `p.url`; у `Context` есть `isAbsolute`, `isRootRelative`, `rootPrefix`, `split`, `normalize`, `canonicalize`, `isWithin`, `equals`;
- `p.windows.rootLength`: `/…` и `\…` (кроме `\\`) — 1, то есть `isAbsolute` **и** `isRootRelative`; `\\server\share\…` — длина корня до второго `\` после сервера; `C:\`/`C:/` — 3; `C:demo` — 0;
- `\\?\C:\x` для `p.windows` — UNC с «сервером» `?`: отдельной обработки префиксов `\\?\` и `\\.\` нет;
- `//server/share` для `p.windows` — путь от корня (первый символ `/` даёт длину корня 1), хотя Win32 считает его UNC. Поэтому префиксы `\\`, `//`, `\\?\`, `\\.\` (и смешанные `\/`) `HostPaths` проверяет сам до вызова `p.windows`, а `p.windows` использует для разбора диска, сегментов и нормализации;
- `p.windows.canonicalizePart` — `toLowerCase`, `codeUnitsEqual` считает `/` и `\` равными, `isWithin` сравнивает по сегментам без учёта регистра.

Чего `path` не делает: не ходит на диск (symlink, junction, `realpath` остаются за `LocalExecutionEnv`), не определяет форму строк ядра, не знает зарезервированных имён Windows, 8.3 и альтернативных потоков.

## Goals / Non-Goals

**Goals:**
- Путь хоста становится путём ядра в одном модуле, правила которого заданы одной таблицей.
- В ядро, журналы, фабрики окружения и методы `ExecutionEnv` попадают только пути ядра.
- Клиент получает пути в форме своей ОС: ACP требует абсолютные пути, и `C:\…` — абсолютный путь на Windows.
- Containment не ослабевает: всё, что не переводится однозначно, отклоняется до обращения к диску.
- Правила тестируются на Linux, а на Windows проходит сквозной тест.

**Non-Goals:** см. «Не входит» в `proposal.md`.

## Decisions

### D1. Модуль границы — `HostPaths` в `codelab_agent_core`

```dart
// packages/dart/codelab_agent_core/lib/src/env/host_paths.dart
enum HostPathRejection { empty, nul, notAbsolute, driveRelative, rootRelative, unc, device }

final class HostPathError {
  const HostPathError(this.reason, this.path);
  final HostPathRejection reason;
  final String path;
}

final class HostPaths {
  static const posix = HostPaths._(windows: false);
  static const windows = HostPaths._(windows: true);
  final bool isWindows;

  /// Строгий перевод пути хоста в путь ядра (таблица D3).
  Result<String, HostPathError> toCore(String hostPath);

  /// Путь ядра → путь хоста; `null` — путь на этом хосте непредставим.
  String? toHost(String corePath);
}
```

Почему в ядре:
- модуль нужен `codelab_agent_acp` (без `dart:io`, allowlist закрыт) и `codelab_agent_io`;
- общий пакет у них один — ядро;
- модуль — чистые функции без IO, поэтому PKG-1 он не нарушает.

Инвариант «ядро работает только с путями ядра» сохраняется. Цикл, инструменты, `BoundedEnv` и журналы `HostPaths` не вызывают. Его вызывают только границы: ACP-сервер, адаптеры `codelab_agent_io`, `codelab_setup` и хосты.

Как вариант выбирается: явно, хостом. Ядро ОС не угадывает (PKG-6, `platform-integration.md` §45: «адаптеры принимают платформу швом теста»).

Два `const`-варианта вместо интерфейса с реализациями: поведение различается только таблицей, а интерфейс и `…Impl` здесь — церемония (`AGENTS.md` §13).

Альтернативы:
- **Модуль в `codelab_agent_io`, функция-порт в `AcpServerConfig`.** PKG-2 не меняется. Но тип порта всё равно пришлось бы объявить в ядре или в `codelab_agent_acp`, правила разошлись бы по двум пакетам, а тесты сервера зависели бы от IO-пакета. Отклонено.
- **Модуль в `codelab_agent_acp`.** `codelab_agent_io` от него не зависит и не должен. Отклонено.
- **Отдельный пакет `codelab_agent_paths`.** Один файл не оправдывает пакет, правило сторожа и строку allowlist у каждого потребителя (§13). Отклонено.
- **Ничего не менять, только латки.** Это шестое определение «абсолютного» и бесконечная охота за местами (таблица Context). Перевод `cwd` при входе в ядро и обратный перевод исходящих путей латкой по месту не делаются: нужен один владелец правила. Отклонено.

### D2. `package:path`: где и как

- **`codelab_agent_core`** — прямая зависимость `path: ^1.9.0`. PKG-2 становится `{http, meta, collection, async, crypto, path}`; правятся `coreAllowlist` в `pubspec_allowlist_test.dart`, PKG-2 в `codelab_agent_core/AGENTS.md`, §1.2 в `01-layers-and-packages.md` и spec workspace-architecture. `path` уже в транзитивном замыкании ядра (`http` → `http_parser` → `source_span` → `path`). Нового кода в сборку это не добавляет, а web-компиляцию не ломает: `path` web-безопасен.
- **Только явные контексты.** Ядру разрешены `p.posix` и `p.windows`. Верхнеуровневые функции (`p.join`, `p.normalize`, `p.current`, `p.context`, `p.style`) берут стиль из `Uri.base`, то есть ОС процесса. На Windows VM они дали бы `\` в путях ядра и скрыто прочитали бы платформу. Новое правило сторожа в `rules.dart`:

  ```dart
  PackageRule(
    'packages/dart/codelab_agent_core',
    forbidden: ['package:path/'],
    exclude: ['src/env/host_paths.dart'],
    sealExclude: false,
  ),
  ```

  Импорт `path` разрешён одному файлу. Что внутри файла нет верхнеуровневых функций, проверяют ревью и тест таблицы: на Linux неявный контекст — POSIX, и кейсы Windows упали бы.
- **`codelab_agent_acp`** — без `path` и без изменения allowlist. Он вызывает `HostPaths` ядра.
- **`codelab_agent_io`** — `path` уже в его allowlist (`ioAllowlist`), но в `pubspec.yaml` его нет. Добавляется только если задача этапа 2 работает с путями **хоста** (`p.join` над `dart:io`). Перевод форм всегда идёт через `HostPaths`.
- **`codelab_client_core` (kit)** — в этом change не меняется. Зависимость `path`, `kitAllowlist` и правило импорта для kit — в change `unify-client-host-paths` (решение Q5, D8).

### D3. Правила `HostPaths` — одна таблица

`HostPaths.windows.toCore(h)`. Проверки идут сверху вниз, первая сработавшая решает:

| Вход | Результат | Почему |
|---|---|---|
| `''` | `Err(empty)` | |
| содержит `\0` | `Err(nul)` | обрезка пути в нижних слоях |
| `\\?\…`, `\\.\…` (с `/` или `\`) | `Err(device)` | `p.windows` считает их UNC с сервером `?`/`.`; пространства имён устройств и путей без нормализации Win32 — вне модели |
| `\\server\share…`, `//server/share…` | `Err(unc)` | Решение Q1: отклоняем, поддержка UNC — отдельный будущий change. Формы ядра для UNC нет: `normalizePath` схлопнет `//`, а `/server/share` неотличим от пути от корня. Поведение `realpath` и `BoundedEnv` на UNC не проверено |
| `\foo`, `/foo`, `/c/proj` | `Err(rootRelative)` | на Windows это путь от корня **текущего** диска: смысл зависит от состояния процесса. Форма ядра `/c/proj` от клиента тоже отклоняется (решение Q2) |
| `C:demo`, `C:` | `Err(driveRelative)` | путь от текущего каталога диска |
| `demo`, `.\demo`, `..\x` | `Err(notAbsolute)` | |
| `C:\proj`, `c:/proj`, `C:\proj\`, `C:/a\b` | `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/proj')`, `Ok('/c/a/b')` | буква диска — в нижнем регистре (как D3 `add-agent-core-loop-and-tools`), разделители `/` и `\` равны |
| `C:\` | `Ok('/c')` | корень диска |
| `C:\Proj\Src` | `Ok('/c/Proj/Src')` | регистр сегментов сохраняется (D4) |
| `C:\a\.\b\..\c`, `C:\..\x` | `Ok('/c/a/c')`, `Ok('/c/x')` | лексическая нормализация `p.windows.normalize`. На Windows она совпадает с семантикой ОС: Win32 (`GetFullPathName`) вычисляет `..` лексически, а `..` у корня диска остаётся корнем |

`HostPaths.posix.toCore(h)`: `''` → `empty`; `\0` → `nul`; не начинается с `/` → `notAbsolute`; иначе `Ok(h)` **без изменений**.

POSIX-вход не нормализуется: на POSIX `..` после symlink ядро ОС вычисляет не лексически, а ядро агента и так нормализует сам и проверяет `realpath` (§4.4). Поэтому поведение на POSIX-хосте остаётся прежним. Асимметрия с Windows намеренная: там нормализация лексическая и у ОС.

Ещё одно следствие: `C:\proj` на POSIX-хосте — `notAbsolute`, как до `f24481a9`.

`HostPaths.windows.toHost(c)`:
- `c` — нормализованный абсолютный путь ядра с первым сегментом из одной ASCII-буквы: `/c/a/b` → `C:\a\b`, `/c` → `C:\`;
- иначе (`/`, `/foo`, `/server/share`, путь не от `/`) — `null`.

`HostPaths.posix.toHost(c)` — `c`.

Свойство круга, проверяется на всей таблице: для каждого `h` с `toCore(h) == Ok(c)` верно `toHost(c) != null` и `toCore(toHost(c)!) == Ok(c)`.

### D4. Регистр и containment

Буква диска приводится к нижнему регистру, сегменты — нет. Почему не `canonicalize`:
- приведение всего пути к нижнему регистру изменило бы пути, которые видят пользователь и модель;
- на Windows бывает регистрозависимость по каталогам (WSL, `fsutil … setCaseSensitiveInfo`);
- обратный перевод перестал бы быть тождественным.

Влияние на безопасность — fail-closed:
- `BoundedEnv` сравнивает с учётом регистра. Путь `/c/PROJ/x` при корне `/c/proj` **отклоняется**, лишнего он не пропустит;
- защита конфигурации агента (`AgentConfigPaths`, PERM-11) уже сравнивает без учёта регистра на macOS и Windows (`platform-integration.md` §45). Запрет, наоборот, срабатывает шире — это безопасная сторона;
- корень сессии и `trusted_projects` канонизируются `realpath` (`resolveSymbolicLinks` на Windows возвращает фактический регистр). Обе стороны сравнения приходят в одной форме.

Цена: `C:\Proj` и `C:\proj` без `realpath` дают разные слаги каталога журналов. Такая сессия «теряется» для `session/list` с другим написанием. Это не регресс: так было и раньше, и так же на macOS.

### D5. `normalizePath`/`isInside` на `p.posix` не переводятся

Оценка:
- **Польза мала.** Функции — 20 строк, их поведение закреплено таблицей §4.4 и сценариями spec agent-execution-env.
- **Семантика `p.posix` другая**, и каждая разница — место для ошибки в примитиве containment:
  - `isWithin('/proj', '/proj')` — `false`, а `isInside` — `true`;
  - `normalize` оставляет ведущие `..` у относительного пути;
  - правила `~` нет вовсе.
- **Риск без выигрыша в поведении** противоречит приоритету 1.

Вместо переписывания — дифференциальный тест `posix_path_differential_test.dart`: на таблице и сгенерированных путях (сегменты из `a`, `.`, `..`, `''`, `~`) `normalizePath('/r', x)` совпадает с `p.posix.normalize(p.posix.join('/r', x))`, кроме оговорённых случаев (`~`). Это ловит расхождение, если кто-то поменяет `posix_path.dart`. Зависимость `path` в ядре для теста не нужна сверх D2.

### D6. Где переводятся пути: список границ

Входящие пути (хост → ядро, `toCore`; отказ — значение, до любого IO):

| Вход | Кто вызывает | Отказ |
|---|---|---|
| `cwd` `session/new`, `session/load` | `_Connection._checkCwd` | `-32602`: `cwd must be an absolute path`; для `unc`/`device` — `cwd is not supported: UNC and device paths` |
| `cwd` `session/list` | `_sessionList` | так же |
| `Directory.current.path` хоста, `$CODELAB_HOME`, `HOME`/`USERPROFILE`, `trusted_projects`, корень проекта, `skills.extra_roots`, пути PERM-11 | адаптеры `codelab_agent_io`, хост | как у входа сейчас: `ConfigUsageException`, диагностика `unresolved_root`, проблема конфига. Исключение: UNC или `\\?\` в `trusted_projects` — абсолютный путь, который агент не поддерживает. Он отбрасывается с предупреждением `config.trusted_projects.unsupported_path` и не делает конфиг невалидным, чтобы запись, которая и раньше ни с чем не совпадала, не ломала запуск агента |

Дальше ядро получает только путь ядра:
- `SessionSpec.cwd`, `loadSession(cwd:)`, `listSessions(cwd:)`;
- `SessionHeader.cwd` и, значит, `cwdSlug` — ответ на половину вопроса §16.3;
- `localEnv(cwd)`/`localListing(cwd)`;
- аргументы `stat`/`realpath` в `_checkCwd`.

Исходящие пути (ядро → хост, `toHost`):

| Поле | Где | `toHost == null` |
|---|---|---|
| `SessionInfo.cwd` (`session/list`) | `_sessionList` | значение как есть (журнал сборки этой ветки, D6 «Данные») и лог `acp.path.unrepresentable` |
| `ToolCallLocation.path`, `Diff.path` | `event_projection.dart` | значение как есть и лог `acp.path.unrepresentable`. Пути под корнем сессии всегда представимы; такое возможно только для пути вне корней, а его `BoundedEnv` не пропускает |
| `fs/read_text_file`, `fs/write_text_file` `path`; `terminal/create` `cwd` | `AcpClientExecutionEnv` | `Err(FileError(unsupported, path))` / `Err(ExecError(spawnFailed))` **без запроса клиенту** |
| пути в расширениях `_codelab/*` (`cwd` в результатах поиска сессий, пути spill, `cwd` фоновых команд — инвентаризация задачей 2.3) | проекция расширений | как у `SessionInfo.cwd` |

`AcpServerConfig.hostPaths` по умолчанию — `HostPaths.posix`. Хост, который забыл задать стиль на Windows, получает поведение до `f24481a9`: `C:\…` → `-32602`. Это fail-closed, а не молчаливая порча путей.

Тест `absolute_cwd_test.dart` из `f24481a9` проверяет `C:\` без настройки. Он переписывается на `hostPaths: HostPaths.windows`, а для умолчания добавляется отказ.

**`LocalExecutionEnv`.**
- Методы принимают только пути ядра. Ветка `_hostAbsolute` удаляется.
- Конструктор принимает `cwd` хоста (`Directory.current.path`, `Directory.systemTemp…`) или ядра (начинается с `/`; так приходит из `localEnv(cwd)`). Это единственное место с двумя формами. Причина: хосты и тесты передают путь ОС, а сервер — путь ядра. Правило проверяемо: на Windows путь ядра всегда начинается с `/`, а путь хоста, который принимает `toCore`, — никогда.
- Пробный вызов фабрики с `/` (spec agent-acp-server «Локальное окружение сессии от хоста») по-прежнему без побочных эффектов: `LocalExecutionEnv(cwd: '/')` только запоминает `cwd`.
- Путь, для которого `toHost == null`, даёт `FileError(unsupported)` / `ExecError(spawnFailed, 'path is not representable on this host')` до обращения к диску.
- Новый параметр `hostPaths` (по умолчанию `localHostPaths`) — шов теста вместо скрытого `io.Platform.isWindows`.

**Данные.** Журналы, созданные сборками этой ветки после `f24481a9` на Windows, имеют `SessionHeader.cwd` в форме хоста и слаг от неё. Новые сессии той же папки ложатся в другой каталог. При `session/load` такой сессии с `cwd` запроса один раз запишется `codelab.cwd_changed`. Миграции нет: до `f24481a9` создать сессию на Windows было нельзя, выпущенных журналов такого вида нет.

### D7. Стиль — путей хоста агента, а не формы строки

Сервер не угадывает стиль по виду `cwd` («есть буква диска — значит Windows»). Причины:
- на POSIX-агенте `C:\proj` превратился бы в настоящий путь `/c/proj` его машины. Это подмена смысла и сюрприз безопасности: клиент на другой машине указывал бы каталоги агента, сам того не зная;
- `cwd` в ACP — каталог там, где работает агент (или клиент, если `fs/*` идут через клиента; это тот же хост для stdio и встроенного режима).

Хосты:
- `apps/codelab_agent` — `localHostPaths`;
- `codelab_embedded`:
  - `EmbeddedAgentConfig.hostPaths` в web-безопасном бареле, по умолчанию `HostPaths.posix` — web-профиль работает с `MemoryExecutionEnv` в путях ядра;
  - `localEmbeddedAgentOpener` (`io.dart`) и `scriptedEmbeddedAgentOpener` (`testing.dart`) — `localHostPaths`, потому что сценарный открыватель работает с настоящим `LocalExecutionEnv`.

`localHostPaths` — верхнеуровневая константа-геттер в `codelab_agent_io` (`io.Platform.isWindows ? HostPaths.windows : HostPaths.posix`). Отдельный класс не нужен.

Агент и клиент на разных ОС (`serve --ws`) этим не решаются и не ломаются: `cwd` проверяется по ОС агента.

### D8. Клиент — отдельный change `unify-client-host-paths`

Решение Q5. Правка клиента вынесена в change `unify-client-host-paths`: `relativeToRoot` и `ToolRowFormatter._relative` в `codelab_client_core`, `path` в kit, `kitAllowlist`, правило сторожа для kit и приёмка отображения путей в desktop и CLI. Там же записано, почему стиль места вызова берётся по форме `cwd` сессии, хотя D7 угадывание на агенте запрещает.

Связь с этим change: клиенту нужны исходящие пути в форме хоста (D6), поэтому тот change идёт после этапа 1. Пока его нет, на Windows строка инструмента покажет абсолютный путь `C:\proj\…` вместо относительного. Это только отображение: containment и открытие файла от него не зависят.

### D9. Тесты и падения на Windows

- **Таблица.** `packages/dart/codelab_agent_core/test/env/host_paths_cases.dart` — одна таблица `(стиль, вход, ожидание)` по D3: оба стиля, регистр диска, `/` и `\`, UNC, `\\?\`, `..`, `C:demo`, `/foo` и `/c/proj` на Windows, `C:\proj` на POSIX. Таблица гоняется в `host_paths_test.dart` вместе со свойством круга. Это чистые функции, поэтому тест одинаков на Linux (CI) и на Windows.
- **Сервер.** Тесты с `hostPaths: HostPaths.windows`, fake runtime и `MemoryExecutionEnv` в путях ядра (`/c/proj`) идут на Linux: перевод на границе не зависит от ОС процесса.
- **Сквозной тест.** `codelab_embedded/test/host_paths_session_test.dart` создаёт сессию сценарного открывателя во `Directory.systemTemp.createTempSync()` с `cwd` в форме ОС. Сценарий: `read` и `write` относительного пути, ответ `session/list`, путь в `ToolCallLocation`. На Linux тест проверяет, что POSIX не сломан, на Windows — всю цепочку. Тестов с `@TestOn('windows')` минимум: только там, где нужен настоящий `dart:io` Windows (`realpath` диска, `trusted_projects` в `ConfigLoader`).
- **Связь с существующими падениями.** По отчёту пользователя на Windows падают 75 тестов `codelab_agent_io/test/project` и 79 conformance `codelab_agent_acp` (`cwd does not exist: …`). Часть из них — этот класс багов: `cwd` в форме хоста в ядре, `home` вне корня. Они должны уйти после этапов 1–2. Другая часть — собственные допущения тестов (`'$dir/x'`, `/tmp`, `sh -c`, `chmod`). Change снимает базовую линию на Windows до этапа 1, после этапа 1 и после этапа 2 (задачи 0.2, 3.5, 4.5) и называет оставшиеся категории с числами. Чинить их в этом change не нужно, если они не про пути на границе. Джоб Windows в CI и починка тестов с допущениями POSIX — отдельный будущий change (решение Q4).

### D10. Наблюдаемость

- Отказ `cwd` — лог `acp.cwd.rejected` уровня `info` с `reason` (имя `HostPathRejection`) и методом. Сам путь в лог не пишется: в нём имя пользователя (`C:\Users\<имя>`), а для диагностики хватает причины.
- Непредставимый исходящий путь — `acp.path.unrepresentable` уровня `warning` с полем и `session_id`, без пути.

### D11. Пакеты, направление зависимостей, сторож, граф

- **Схема ADR-0002 не меняется:** `codelab_agent_core` (core), `codelab_agent_io` (io), `codelab_agent_acp` (acp), мосты `codelab_setup` и `codelab_embedded`. Клиентские пакеты в этом change не меняются.
- **Направление прежнее:** acp → core, io → core, мосты → agent_*. Новых рёбер между пакетами монорепо нет.
- **Сторож:**
  - `coreAllowlist` += `path`;
  - в `rules.dart` — одно правило `package:path/` с `exclude` для ядра;
  - spec workspace-architecture — MODIFIED;
  - kit — в `unify-client-host-paths`.
- **Граф `README.md`** не меняется: внешние пакеты на нём не показаны.
- **Web-безопасность:** `codelab_agent_core`, `codelab_agent_acp` и основной барель `codelab_embedded` остаются без `dart:io`. `path` web-безопасен. После этапа 1 запускается `melos run web-compile`.

### D12. Внешний ориентир: публичная документация Claude Code

Источник — публичная документация Claude Code (`code.claude.com/docs`), не его код: реализация закрыта, и ниже только то, что в документации написано. Страницы `errors.md`, `settings-reference.md` и часть `troubleshoot-install.md` при сверке прочитаны не полностью.

Что совпадает с решениями этого change:
- **Сравнение путей в POSIX-форме.** Правила разрешений на Windows нормализуют путь перед сопоставлением: `C:\Users\alice` → `/c/Users/alice` (`permissions.md`, «How path patterns match»). Это та же форма, что `toCore` (D1, D3), и довод за POSIX-инвариант ядра: сравнение и containment выполняются в одной форме, а не в формате хоста.
- **UNC не принимается как рабочий каталог.** Документация запрещает добавлять `\\server\share` (хост может получить учётные данные) и советует подключить шару к букве диска (`--add-dir Z:\`); чтение по UNC требует отдельного разрешения, которое не снимают ни allow-правила, ни hooks, ни auto mode (`permissions.md`, «Working directories», «Network paths»). Это довод за Q1: отклонять UNC в этом change, а не поддерживать его.

Что у Claude Code строже, чем в этом change, и вынесено за его рамки:
- **Симлинки и junction.** Проверяются и запрошенный путь, и файл, на который он указывает, включая directory junction на Windows: allow срабатывает, только если подходят оба пути, deny — если подходит любой (`permissions.md`, «Symlinks»). `BoundedEnv` проверяет только реальный путь (§4.4 документа ядра). Усиление containment — отдельный change, к границе путей хоста оно не относится.

Где документация молчит, ориентира нет, решения остаются собственными (D3, D4):
- принимаемые формы путей файловых инструментов и требование абсолютных путей;
- перевод путей между формами Windows и POSIX в Bash-инструменте;
- регистр диска и символов, поведение `..` в правилах;
- выбор начального `cwd` процесса оболочки на Windows.

### D13. Внешний ориентир: открытый проект OpenCode

Источник — исходный код `sst/opencode` (HEAD `1de8c049`, 2026-12-01), прочитанный субагентом; код не запускался, наш автор его построчно не перепроверял. Код проекта не копируется (`AGENTS.md` §5): берутся только идеи. Если реализация позже близко воспроизведёт его алгоритм, источник указывается в комментарии и добавляется запись в `THIRD_PARTY_NOTICES.md`.

Как решено там:
- **Нет единого внутреннего вида.** Работают нативные пути хоста через `node:path`; мост `FSUtil.windowsPath` односторонний, только на входе: переписывает `/c/x`, `/cygdrive/c/x`, `/mnt/c/x` в `C:/x`, буква диска — заглавная. Ветки `process.platform === "win32"` разбросаны по десяткам мест.
- **Containment лексический:** `FSUtil.contains` через `path.relative` с отказом на `..` и на абсолютный результат; регистр сравнивает `path.win32.relative`. Выход за cwd и проект — запрос разрешения `external_directory`. `realpath` проверяется только при чтении файла по HTTP API; в остальных инструментах нет.
- **Оболочка** на Windows: `pwsh`, `powershell`, Git Bash, `cmd.exe`; `cygpath` нет, пути между формами в командах не переводятся.
- **Модель видит нативный путь хоста** (`Working directory: C:\…`).
- **UNC** разбирается `path.win32` и не отклоняется; `\\?\` не обрабатывается; диск без корня (`C:sub`) отклоняется.

Сравнение с решениями этого change:

| | OpenCode | этот change |
|---|---|---|
| Внутренний вид | нативный путь хоста | POSIX `/c/proj` (D1, D3) |
| Перевод | односторонний, на входе | двусторонний, один модуль |
| Ветвление по ОС | `win32` во многих местах | только в `HostPaths` |
| UNC и `\\?\` | UNC принимается | отклоняются (решение Q1) |
| Регистр диска | повышается | понижается, сегменты не меняются (D4) |
| Что видит модель | `C:\proj` | `/c/proj` (решение Q3) |

Что совпадает с нашими решениями: отказ на `C:sub` (`driveRelative`, D3). Что ценно как идея: `contains` через `relative` с проверкой `..` и абсолютного результата; в нашем ядре эту роль уже играет `isInside` по сегментам (D5), поэтому замены не требуется. Хостовые защиты — `realpath` в `BoundedEnv` (§4.4) и сохранение регистра сегментов (D4) — в этом change уже есть и из OpenCode не заимствуются.

Расхождения сознательные: единая граница вместо ветвления по ОС и отказ от UNC. Не проверено: что `write` и `edit` OpenCode делают с путями (субагент их детально не читал).

## Risks / Trade-offs

- **[Ослабление containment]** → Вход отклоняется, если перевод неоднозначен (UNC, `\\?\`, `/foo`, `C:demo`). Регистр сегментов сохраняется, поэтому `BoundedEnv` сравнивает строже, а не мягче (D4). Таблица `BoundedEnv` с путями `/c/…` уже есть в spec agent-execution-env («Пути Windows после приведения») и остаётся.
- **[`resolveSymbolicLinks` на Windows вернёт `\\?\…` или UNC]** → `toCore` отклонит такой путь. `realpath` сессии тогда — ошибка, а не тихий путь вне корня. Поведение Dart на junction и сетевых дисках не проверено. Это покрывают сквозной тест на Windows (D9) и решение Q1 (UNC отклоняется).
- **[Доверие начнёт работать]** → После этапа 2 `trusted_projects` на Windows станут совпадать: из «никогда не доверен» (fail-closed) проект перейдёт в «доверен, если записан». Это задуманное поведение §15.3, но оно расширяет права проектной конфигурации. Сценарий spec проверяет совпадение по каноническим путям ядра и несовпадение соседнего каталога `C:\proj_evil`.
- **[Хост забыл `hostPaths`]** → Умолчание `posix` даёт `-32602` на Windows (D6), ошибка видна сразу.
- **[Модель видит `/c/proj`, а оболочка — `cmd.exe`]** → Команды `exec` с путями ядра на Windows могут не работать. Это не регресс этапа: сейчас файловые инструменты, по-видимому, не работают вовсе (Why). Временно принято (решение Q3), решение — отдельный будущий change.
- **[Race, отмена, поздние события]** → Перевод — синхронная чистая функция на входе запроса и при проекции. Новых подписок, таймеров и состояний нет. Отказ `cwd` происходит до `createSession`, сессия не создаётся, поэтому поздних событий нет. `AcpClientExecutionEnv` с непредставимым путём не отправляет запрос, и ждать ответа или отменять нечего.
- **[Forward compatibility ACP]** → Методы, поля и коды не добавляются. `-32602` уже используется для `cwd`, меняется только текст сообщения для UNC.
- **[Пересечение дельт с `align-cross-cutting-specs`]** → Тот change тоже меняет (MODIFIED) требование «Автоматический сторож границ пакетов» и переписывает его структуру. Тот change, что архивируется вторым, переносит свои правки поверх текста первого (задача 7.3). Смысловых противоречий нет: этот change добавляет `path` в allowlist ядра и одно правило импорта. Третий change, который меняет то же требование, — `unify-client-host-paths` (allowlist и правило kit).
- **[Разница с `codelab_acp_protocol`]** → Протокол считает UNC абсолютным, агент на Windows его отклоняет. Это ограничение агента: оно записывается строкой §13.15, а протокольная проверка не меняется.

## Migration Plan

1. Этап 1 (ядро, сервер, `LocalExecutionEnv`, хосты) — одним PR: пока сервер не переводит `cwd`, удалять ветку `_hostAbsolute` нельзя.
2. Этап 2 — отдельным PR после этапа 1.
3. Клиент — change `unify-client-host-paths`, после этапа 1, независимо от этапа 2.

Откат каждого этапа — revert PR. Формат данных не меняется, кроме слага журналов на Windows (D6).

## Принятые решения по открытым вопросам

Решения пользователя, 2026-12-01:

- **Q1. UNC и `\\?\` как `cwd` на Windows** — отклоняются в этом change: `-32602` с сообщением `cwd is not supported: UNC and device paths`, строка §13.15 (D3, D6; задачи 0.1, 7.3). Поддержка UNC — отдельный будущий change.
- **Q2. `/c/proj` как `cwd` на Windows-хосте** — отклоняется как `rootRelative` (D3; сценарий «Отказы cwd на Windows-хосте»).
- **Q3. Пути, которые видит модель** — временно принято: модель видит `/c/proj`, оболочка — `cmd.exe` (proposal, «Не входит»; Risks). Пути хоста для модели и вопрос оболочки — отдельный будущий change.
- **Q4. Windows в CI и тесты с допущениями POSIX** — в этом change не делаются. Остаются таблица кейсов путей на Linux (чистые функции, задача 1.3) и базовая линия на Windows (задачи 0.2, 3.5, 4.5). Джоб Windows и починка тестов — отдельный будущий change.
- **Q5. Клиент** — выделен в change `unify-client-host-paths`, который идёт после этапа 1 (D8). Туда ушли дельта `acp-client-kit`, `path` и `kitAllowlist` для kit, правило сторожа для kit, задачи клиента и приёмка отображения путей. Здесь остались ручная приёмка работы агента на Windows (задача 4.6) и базовая линия.
- **Q6. R5 change `add-agent-remote-exec`** — здесь не правится, его обновит исполнитель того change. При архивации пересечение проверяет задача 7.4.
