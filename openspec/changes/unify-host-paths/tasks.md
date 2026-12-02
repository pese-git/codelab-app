Порядок: 0 → 1 → 2 → 3 (этап 1, один PR; design.md, «Migration Plan») → 4 (этап 2) → 6 → 7. Раздел 5 (клиент) вынесен в change `unify-client-host-paths` (решение Q5), который идёт после этапа 1.

TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2): задачи идут парами «красный тест → реализация». Красный тест пары коммитится отдельно до кода, но только по явной просьбе пользователя (`CLAUDE.md`, «Процесс»). Исключения:
- характеризационные тесты (1.5, 1.8) — до кода, но они зелёные сразу (исключение (а));
- ручная приёмка на Windows (4.12) — приёмочные ворота, а не цикл разработки (исключение (б)).

Тесты чистых функций и сервера идут на любой ОС. `@TestOn('windows')` — только там, где нужен настоящий `dart:io` Windows (design.md, D9 «Что проверяется на Linux, а что — только на хосте Windows»). Все команды — через `fvm`.

Исполнители по меткам (таблица зон — `CLAUDE.md`):
- `[architect]` — `codelab-architect`: документы архитектуры до кода (0.1);
- `[protocol]` — `acp-protocol-engineer`: `codelab_agent_acp` (ACP-сервер агента, раздел 2);
- `[agent]` — `agent-core-engineer`: `codelab_agent_core`, `codelab_agent_io`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent`;
- `[docs]` — `docs-writer` по `.claude/skills/codelab-docs/SKILL.md`, проверка фактов — `architecture-reviewer` (раздел 6);
- `[client]` — `client-engineer` и `[desktop]` — `desktop-engineer`: здесь только ручная приёмка работы агента (4.12), кода клиента в этом change нет;
- правила сторожа правит инженер, чью границу меняет задача (`CLAUDE.md`).

Оркестратор показывает разбиение пользователю до старта.

## 0. Документы и базовая линия

- [x] 0.1 `[architect]` Документ ядра до кода (после одобрения change; «сначала документ», `codelab_agent_core/AGENTS.md`):
  - `docs/architecture/proposals/agent-core/04-execution-env.md`:
    - §4.3 — `LocalExecutionEnv` принимает только пути ядра, параметр и поле `hostPaths`, `ArgumentError` конструктора — защита от ошибки программиста;
    - §4.4 — шаг 2 алгоритма: ошибка `realpath` существующего префикса — `outsideWorkspace`, а не лексическая проверка (D6 «Ошибка `realpath`»);
    - новый §4.4.1 «Пути хоста» — таблица D3 с правилом недопустимого сегмента в обе стороны и `toCoreResolved`, D4 (регистр), круг, список границ D6, `isAbsolutePath` ядра только для `/…`, буква диска корня сессии (D14);
  - `13-acp-adapter.md`:
    - §13.4 и §13.5 — шаг `cwd` через `hostPaths.toCore`, отказ при ошибке `realpath` существующего `cwd`, тексты `-32602`, лог `acp.cwd.rejected` с `request_id`;
    - §13.7 — исходящие пути через `toHost`, буква диска корня сессии (D14), `acp.path.unrepresentable`;
    - §13.15 — строку «`cwd` только POSIX» заменить строкой «UNC и `\\?\` как `cwd` на Windows-хосте — `-32602`» (решение Q1);
  - `15-configuration.md` §15.3 — порядок «`toCore` до диска» для `trusted_projects` (D6 «Доверие: порядок перевода»);
  - `16-non-mvp-and-open-questions.md`:
    - вопрос §16.3 о путях Windows перенести в таблицу решений §16.2 со ссылкой на change и решения Q1–Q4;
    - в §16.3 добавить открытые темы будущих changes: поддержка UNC (Q1), пути хоста для модели и оболочка Windows (Q3), джоб Windows в CI и тесты с допущениями POSIX (Q4), перевод `config_link_containment.dart` на `HostPaths` вместе с UNC (D6), маскирование имени пользователя в путях логов (D10);
  - `docs/architecture/proposals/agent-core/01-layers-and-packages.md`:
    - §1.2 — allowlist `pubspec.yaml` ядра с `path` и правило «`package:path/` — только `lib/src/env/host_paths.dart`, импорт `show posix, windows, Context`»;
    - §1.5 — инвариант PKG-2: `(http, meta, collection, async, crypto, path)`;
  - `docs/architecture/platform-integration.md`:
    - §11 — `HostPaths` вместо `toHostPath`/`toCorePath`, «только явные контексты `package:path`», один экземпляр стиля на хост (D7);
    - §45 — список веток Windows;
  - `packages/dart/codelab_agent_core/AGENTS.md` — PKG-2.
- [x] 0.2 `[agent]` Базовая линия на Windows до этапа 1. Запустить `fvm dart test` в `packages/dart/codelab_agent_io`, `codelab_agent_acp` (включая `conformance_test.dart`), `codelab_agent_core` и `codelab_embedded` на Windows. Записать в этот файл (раздел «Базовая линия» ниже) число падений по пакетам и категории:
  - путь хоста в ядре;
  - `home` вне корня;
  - допущения POSIX самого теста (`'$dir/x'`, `/tmp`, `sh -c`, `chmod`);
  - прочее.

  Числа пользователя (75 в `codelab_agent_io/test/project`, 79 conformance) — ориентир, их нужно перепроверить после `f7630a3f`.

## 1. Ядро: модуль `HostPaths` и отказ при ошибке `realpath` (spec agent-execution-env «Перевод путей хоста и ядра», «Путь хоста Windows в путь ядра», «Путь хоста POSIX в путь ядра», «Путь ядра в путь хоста», MODIFIED «Граница рабочей папки BoundedEnv»; spec agent-configuration «Пути PERM-11 без пропуска»; design.md, D1–D3, D6 «Ошибка `realpath`»)

- [x] 1.1 `[agent]` Красный тест сторожа, `packages/dart/codelab_architecture_tests` (spec workspace-architecture, сценарии «package:path в ядре вне модуля путей хоста» и «path в зависимостях ядра»; kit — change `unify-client-host-paths`):
  - сканер на временном пакете с правилом `PackageRule('…/codelab_agent_core', forbidden: ['package:path/'], exclude: ['lib/src/env/host_paths.dart'], sealExclude: false)`: импорт из `lib/src/tools/x.dart` — нарушение, из `lib/src/env/host_paths.dart` — нет. Путь `exclude` — от корня пакета вместе с `lib/` (`import_scanner.dart`: `_rel` от `rule.dir`; образец — `exclude: ['lib/io.dart', 'lib/src/io/']` у `codelab_acp_transports`);
  - `coreAllowlist` содержит `path`;
  - тест `reports a dependency outside the allowlist` в `pubspec_allowlist_test.dart` берёт `path` примером лишней зависимости ядра: заменить пример на пакет вне allowlist (`yaml`) и ожидание — на `{'yaml'}`, чтобы тест не стал красным по ложной причине после 1.2 (design.md, D2).
- [x] 1.2 `[agent]` Реализация 1.1:
  - правило в `test/support/rules.dart` с `exclude: ['lib/src/env/host_paths.dart']` и комментарием-ссылкой на D2;
  - `coreAllowlist` += `path` в `pubspec_allowlist_test.dart`.
- [x] 1.3 `[agent]` Красные тесты, `packages/dart/codelab_agent_core/test/env/`:
  - `host_paths_cases.dart` — одна таблица `(стиль, метод, вход, ожидание)` из сценариев «Путь с корнем диска», «Отказы с причиной в порядке проверок» (в том числе `\\.\C:\x`, `//?/C:/x`, `\\?` без хвоста → `device`; `\??\C:\x` → `rootRelative`; `Ä:\x` → `notAbsolute`), «Недопустимый сегмент пути хоста», «Результат realpath ОС» (`toCoreResolved`: `\\?\C:\x`, `\\?\UNC\s\sh\x`, `\\?\Volume{…}\x`), «Путь Windows на POSIX-хосте»; символ U+0000 в таблице — через `'\u0000'`, а пути с `\` — raw-строками `r'…'`, чтобы запись совпадала с буквальной формой сценариев;
  - строки `toHost` из сценариев «Обратный перевод Windows и круг», «Сегмент, который Win32 читает иначе» (`/c/proj/a\..\..\x`, `/c/proj/x.`, `/c/proj/x `, `/c/proj/f:s`, `/c/proj/CON`, `/c/proj/nul.txt`, `/c/proj/a<NUL>b`, `/c/proj//x`, `/c/proj/../x`, `/C/proj` → `null`), «Обратный перевод POSIX»; зарезервированные имена — каждое из списка D3 в двух регистрах, с расширением и с пробелом перед расширением;
  - `host_paths_test.dart` гоняет таблицу и проверяет свойство круга на всех `Ok`-строках `toCore`. Чистые функции — тест идёт на Linux.
- [x] 1.4 `[agent]` Реализация 1.3:
  - `path: ^1.9.0` в `dependencies` ядра (комментарий: PKG-2, change `unify-host-paths`, D2);
  - `lib/src/env/host_paths.dart` — `HostPaths` (`toCore`, `toCoreResolved`, `toHost`), `HostPathError`, `HostPathRejection` (с `invalidSegment`) на `p.windows`/`p.posix`; импорт строго `import 'package:path/path.dart' as p show posix, windows, Context;` — верхнеуровневые функции `package:path` закрыты компилятором (D2); префиксы устройств и UNC проверяются до `p.windows`; одна функция «недопустимый сегмент» для `toCore` (после нормализации) и `toHost` (D3); комментарий у списка зарезервированных имён — источник (документация Win32) и почему список шире обычного (fail-closed);
  - экспорт из `lib/codelab_agent_core.dart`;
  - doc-комментарии по-русски «почему / для чего / как» со ссылками на D1–D4 и §4.4.1; doc-комментарий модуля называет форму импорта `package:path` и почему она такая.

  Затем `fvm dart run melos run guard` и `fvm dart run melos run web-compile`.
- [x] 1.5 `[agent]` Характеризационный тест `test/util/posix_path_differential_test.dart` (сценарий «Дифференциальная проверка нормализации ядра»; D5): `normalizePath` против `p.posix.normalize(p.posix.join(...))`. Код `posix_path.dart` не меняется. Тест зелёный сразу; если он красный, нашлось расхождение — остановиться и сообщить, а не править `normalizePath` молча.
- [x] 1.6 `[agent]` Красные тесты `packages/dart/codelab_agent_core/test/env/bounded_env_test.dart` (spec agent-execution-env, MODIFIED «Граница рабочей папки BoundedEnv», сценарии «Ошибка realpath существующего пути» и «Ошибка realpath корня»; D6 «Ошибка `realpath`»). Фейк с `PathResolver` (по образцу `test/env/resolving_env.dart`), где `stat` пути `Ok`, а `realpath` — `Err(FileError(unsupported))`: чтение существующего файла и запись нового файла под таким каталогом — `outsideWorkspace`, внутренний env операцию не получает; то же при ошибке `realpath` корня; цель с рабочим `realpath` принимается. Идёт на любой ОС.
- [x] 1.7 `[agent]` Реализация 1.6: `_Guard._resolve` в `lib/src/env/bounded_env.dart` возвращает `String?` — `null`, если `stat(prefix)` прошёл, а `realpath(prefix)` вернул `Err`; `check` и `target` (корни только для чтения) считают `null` отказом. Подъём к предку при `Err` от `stat` не меняется. Doc-комментарий `_resolve` — почему откат к лексическому пути стал fail-open (D6). Затем весь набор тестов ядра: если фейк в существующих тестах отдаёт `Err` от `realpath` для существующего пути и опирался на лексический откат, исправляется фейк, а не правило; каждый такой случай перечислить в отчёте задачи.
- [x] 1.8 `[agent]` Характеризационный тест `test/permissions/agent_config_paths_test.dart` (spec agent-configuration, сценарий «Лексическая форма PERM-11 при ошибке realpath»): `AgentConfigScope.resolve` с фейковым `PathResolver`, у которого `realpath` всегда `Err(unsupported)`, защищает лексическую форму пути и её предков. Код `canonicalForm` не меняется; тест зелёный сразу, красный — остановиться и сообщить.

## 2. ACP-сервер (spec agent-acp-server «Стиль путей хоста ACP-сервера», «Входящий cwd — путь ядра», «Отказ во входящем cwd», «Исходящие пути в форме хоста», «Непредставимый исходящий путь»; design.md, D6, D7, D10, D14)

- [x] 2.1 `[protocol]` Красные тесты, `packages/dart/codelab_agent_acp/test/host_paths_server_test.dart` (fake runtime, `MemoryExecutionEnv` в путях ядра `/c/proj`, идёт на любой ОС). Сценарии:
  - «cwd Windows на Windows-хосте»;
  - «session/load и session/list с cwd Windows»;
  - «Отказы cwd на Windows-хосте» (в том числе `invalidSegment`) и «Отказ cwd в session/list» — с проверкой лога `acp.cwd.rejected`: `method`, `request_id` запроса, `reason`, без пути;
  - «realpath существующего cwd не удался» — `localEnv` возвращает фейк с `PathResolver`: `stat` каталога `Ok`, `realpath` — `Err(unsupported)`; ответ `-32602` `cwd is not supported: cannot resolve real path`, `createSession` не вызван, лог с `reason: realpath` и `request_id`;
  - «Умолчание POSIX».

  `absolute_cwd_test.dart` (из `f24481a9`) переписать: `C:\…` принимается только с `hostPaths: HostPaths.windows`, без него — `-32602`.
- [x] 2.2 `[protocol]` Реализация 2.1:
  - `AcpServerConfig.hostPaths` (по умолчанию `HostPaths.posix`);
  - `_checkCwd` и `_sessionList` переводят `cwd` через `toCore` и дальше передают путь ядра в runtime, `localEnv`/`localListing`, `stat`/`realpath`;
  - `_isAbsolute` удалить;
  - `_checkCwd`: ошибка `realpath(cwd)` при `stat(cwd)`, который вернул каталог, — `-32602` `cwd is not supported: cannot resolve real path`, а не `stat` по `cwd` как есть и открытие сессии (D6 «Ошибка `realpath`»);
  - тексты `-32602` по D6, лог `acp.cwd.rejected`; `_onRequest` передаёт `request.id` в `_checkCwd` и `_sessionList` для поля `request_id` (D10).

  Allowlist `codelab_agent_acp` не меняется, `dart:io` не появляется.
- [x] 2.3 `[protocol]` Красные тесты исходящих путей. Сценарии «Исходящие пути в форме хоста», «Файлы и команды через клиента в форме хоста», «Непредставимый путь не уходит клиенту» (в том числе `writeText` по пути с `\` в сегменте — `fs/write_text_file` не отправлен, лог `acp.path.unrepresentable` с `field` и `session_id`), «Непредставимый путь в проекции», а также «Две записи одной папки» (`SessionInfo.cwd`). Инвентаризация: найти все поля-пути, идущие клиенту, перечислить их в этой задаче и покрыть тестом каждый вид. Известные места:
  - `event_projection.dart` — `acpLocations`, `acpDiff` в `session/update`;
  - `acp_permission_gate.dart` — `Diff` и `locations` в `session/request_permission` (через те же `acpDiff`/`acpLocations`);
  - `replay.dart` — `locations` и `Diff` при повторе истории `session/load`;
  - `session_bridge.dart`, `agent_server.dart` (`SessionInfo.cwd`), `acp_client_env.dart`;
  - проекция расширений `_codelab/*` (`cwd` поиска сессий, пути spill, `cwd` фоновых команд).

  Результат инвентаризации (этап 1): поля-пути, которые сервер отправляет клиенту, —
  - `ToolCallLocation.path` и `Diff.path` в `session/update` (`event_projection.dart`), в `session/request_permission` (`acp_permission_gate.dart`) и при повторе истории `session/load` (`replay.dart`);
  - `SessionInfo.cwd` в ответе `session/list` (`agent_server.dart`);
  - `path` в `fs/read_text_file`, `path` в `fs/write_text_file`, `cwd` в `terminal/create` (`acp_client_env.dart`).

  В расширениях `_codelab/*` путей нет: ни результаты поиска сессий, ни spill, ни фоновые команды путь клиенту сейчас не отдают. Правило D6 для них остаётся на будущее (проверка при обновлении ветки — 7.3).
- [x] 2.4 `[protocol]` Реализация 2.3:
  - одна функция пакета «исходящий путь сессии» (D14) вызывается из проекции, шлюза разрешений, повтора истории, `SessionInfo.cwd` и `AcpClientExecutionEnv` (`_absolute` от `cwd` ядра, затем перевод; `null` → `FileError(unsupported)`/`ExecError(spawnFailed)` без запроса);
  - лог `acp.path.unrepresentable` с `field` и `session_id`, в том числе из `AcpClientExecutionEnv`.

  Затем `fvm dart run melos run conformance:agent` и `protocol-conformance`.
- [x] 2.5 `[protocol]` Красные тесты буквы диска (D14) в `host_paths_server_test.dart`, идут на любой ОС. Сценарии «Регистр буквы диска cwd клиента» (`cwd` `c:\proj`: `locations[0].path`, `diff`, `fs/write_text_file`, `terminal/create`, `session/request_permission` — `c:\proj\…`), «Путь вне корня сессии» (`/d/x.txt` → `D:\x.txt`, `/c/other/y.txt` → `C:\other\y.txt`), «Повтор истории с буквой диска запроса», «Две записи одной папки» (`SessionInfo.cwd` с буквой `cwd` запроса). Для каждой строки проверить круг: `HostPaths.windows.toCore(исходящий) == Ok(путь ядра)`.
- [x] 2.6 `[protocol]` Реализация 2.5: мост сессии (`_wire`/`SessionBridge`) запоминает букву диска `cwd` запроса `session/new` или `session/load` и передаёт её функции из 2.4; `_sessionList` берёт букву из `cwd` запроса, если путь ядра сессии совпадает. Публичного API не добавляется. Doc-комментарий функции — почему буква клиента (`fs_access.dart` сравнивает с учётом регистра) и ссылка на D14.

## 3. `LocalExecutionEnv`, перевод в адаптерах, хосты (spec agent-execution-env, MODIFIED «LocalExecutionEnv пакета codelab_agent_io»; spec agent-configuration «Пути PERM-11 без пропуска»; spec agent-binary «Рабочий каталог бинаря вне модели путей»; spec embedded-agent «Папка запуска встроенного агента вне модели путей»; design.md, D3, D6, D7)

- [x] 3.1 `[agent]` Красные тесты, `packages/dart/codelab_agent_io/test/local_execution_env_test.dart` с параметром `hostPaths: HostPaths.windows` (идут на любой ОС: до диска дело не доходит или путь заведомо не существует). Сценарии:
  - «Путь хоста в методе окружения не принимается» — однозначно `Err(FileError(unsupported))`;
  - «Сегмент с обратной косой чертой не выходит за корень» — `writeText('/c/proj/a\..\..\x', …)`, `/c/proj/x.`, `/c/proj/f:s`, `/c/proj/nul.txt`;
  - «Обход PERM-11 через сегмент Windows не создаёт файл» — `/c/proj/.codelab\config.local.yaml` и `/c/proj/.codelab/config.local.yaml.`;
  - «Непредставимый путь ядра»;
  - «Конструктор принимает обе формы cwd»; поле `hostPaths` возвращает переданный вариант.

  «Без обращения к диску» проверяется перехватом `dart:io` (`IOOverrides`): ни одного создания `File`/`Directory`/`Link` и запуска процесса. Тест из `ebe11690` переписать под новое правило.

  Там же, `packages/dart/codelab_agent_io/test/config/agent_config_paths_test.dart` — красные тесты выбора формы пути PERM-11 (сценарии «Каноническая форма непредставима», «Домашний каталог агента непредставим»): чистая функция «каноническая форма → лексическая → `ConfigUsageException`» с `HostPaths.windows`, таблицей на любой ОС.
- [x] 3.2 `[agent]` Реализация 3.1:
  - `LocalExecutionEnv({required cwd, hostPaths = localHostPaths, …})` и поле `hostPaths` только для чтения;
  - ветку `_hostAbsolute` удалить;
  - `localHostPaths` в `codelab_agent_io` (экспорт из бареля);
  - `realpath` — через `hostPaths.toCoreResolved`, отказ — `Err(FileError(unsupported, path))`;
  - в `agent_config_paths.dart` — чистая функция выбора формы пути PERM-11 (D6 «Ошибка `realpath`»): `agentConfigPathsFor` и `sessionSkillRootsFor` переводят каноническую форму `toCoreResolved` (результат `resolveSymbolicLinks` может начинаться с `\\?\`), при её отказе берут лексическую `toCore(File(p).absolute.path)`, при отказе обеих бросают `ConfigUsageException` с ключом источника; элемент не отбрасывается.

  Механическая миграция вызовов `toCorePath`/`toHostPath` на `HostPaths` (поведение для абсолютных путей ОС то же; отказ `toCore` — `FileError(unsupported)` или диагностика входа):
  - `agent_config_paths.dart`, `stdio_process_transport.dart`, `project_files_loader.dart`;
  - `skill_roots.dart` — только замена `toCorePath`/`toHostPath`; `topWindows` и параметр `windows:` меняются в 4.10;
  - `codelab_setup`: `extensions_host_paths.dart`, `agent_extensions_reader.dart`.

  Затем удалить `lib/src/env/host_path.dart`, его экспорт и `test/host_path_test.dart`: его кейсы уже есть в таблице 1.3. Существующие тесты пакетов зелёные на Linux.
- [x] 3.3 `[agent]` Красный сквозной тест `packages/dart/codelab_embedded/test/host_paths_session_test.dart`, сценарным открывателем:
  - `cwd` — `Directory.systemTemp.createTempSync().path` как есть, в форме ОС;
  - сценарий модели — `read` и `write` относительного пути;
  - проверки: файл записан на диск, `ToolCallLocation.path` и `SessionInfo.cwd` в форме ОС (на Windows — с буквой диска, как у `cwd`), слаг журнала от пути ядра.

  На Linux тест проверяет, что POSIX не сломан. На Windows он красный до 3.4 (и, по чтению кода, до 2.2).
- [x] 3.4 `[agent]` Реализация 3.3:
  - `EmbeddedAgentConfig.hostPaths` (по умолчанию `HostPaths.posix`, web-безопасный барель);
  - `localEmbeddedAgentOpener` и `scriptedEmbeddedAgentOpener` берут `localHostPaths` один раз и передают этот экземпляр в `EmbeddedAgentConfig.hostPaths`, базовое окружение, фабрику `localEnv`, `StdioMcpTransportFactory` и `agentConfigPathsFor` (D7 «Один стиль на хост»);
  - `apps/codelab_agent` `agent_host.dart` — `final hostPaths = localHostPaths;` и тот же экземпляр в `AcpServerConfig(hostPaths:)`, `LocalExecutionEnv(hostPaths:)` базового окружения, фабрики `localListing`/`localEnv`, `StdioMcpTransportFactory`, `agentConfigPathsFor`.

  `FileConfigSource` и `ConfigLoader` параметра `hostPaths` в этапе 1 не получают: это задачи 4.4 и 4.8 этапа 2.
- [x] 3.5 `[agent]` Красные тесты хостов (spec agent-binary «Рабочий каталог бинаря вне модели путей», spec embedded-agent «Папка запуска встроенного агента вне модели путей»; design.md, D6 «Рабочий каталог хоста», D7 «Один стиль на хост»), идут на Linux:
  - `apps/codelab_agent`: проверка рабочего каталога — функция над строкой каталога и `HostPaths` (шов: каталог и стиль передаются в `runCodelabAgent` или в функцию проверки); с `HostPaths.windows` для `\\server\share\proj` — код `64` и stderr `codelab-agent: the working directory is not supported: UNC and device paths`, `ConfigLoader` не вызван; для `C:\work\proj` — проверка пройдена; stderr не содержит пути;
  - `codelab_embedded`: открыватель с `cwd` `\\server\share\proj` и `HostPaths.windows` — `EmbeddedAgentConfigException` с источником `cwd` и текстом причины, `ConfigLoader` не вызван;
  - тест хоста бинаря и открывателей: `hostPaths` сервера, базового окружения и окружения сессии из фабрики — `identical` (сценарий «Один стиль путей у сервера и окружения»).
- [x] 3.6 `[agent]` Реализация 3.5: проверка каталога в `runCodelabAgent` перед `loadServeConfig` и в `localEmbeddedAgentOpener` перед `ConfigLoader().load`; тексты причин — `workingDirectoryProblem` в `codelab_agent_io` (сервер ACP пока держит свою копию в `_translateCwd`; единая функция в ядре рядом с `HostPathRejection` — задачи 3.6а, 3.6б). `ArgumentError` конструктора `LocalExecutionEnv` остаётся; doc-комментарий конструктора — почему это ошибка программиста.

Исправления этапа 1 по ревью (design.md, D6 «Тексты причин отказа», «Ошибка `realpath`», «`LocalExecutionEnv`», «Папка пользователя в адаптерах», «Ошибка пути PERM-11 у хоста»; D7 «Шов теста `onAssembled`»). Пары «красный тест → реализация»; после них — повторные проверки 3.6м.

- [x] 3.6а `[agent]` Красный тест текстов причин (spec agent-execution-env, сценарий «Тексты причин отказа»): `packages/dart/codelab_agent_core/test/env/host_paths_test.dart` — `hostPathRejectionText` для каждого значения `HostPathRejection`; текст не содержит пути. Идёт на любой ОС.
- [x] 3.6б `[agent]` `[protocol]` (часть `[agent]` сделана: `hostPathRejectionText`, экспорт, `workingDirectoryProblem`; осталась замена `switch` в `_translateCwd`) Реализация 3.6а: `hostPathRejectionText` в `codelab_agent_core/lib/src/env/host_paths.dart` рядом с `HostPathRejection`, экспорт из бареля, doc-комментарий «почему / для чего / как» со ссылкой на D6. `[agent]`: `workingDirectoryProblem` (`codelab_agent_io/lib/src/env/working_directory.dart`) строит текст через неё, свой `switch` удаляется. `[protocol]`: `_translateCwd` (`codelab_agent_acp/lib/src/agent_server.dart`) берёт текст из неё для `unc`, `device`, `invalidSegment` (`cwd is not supported: <текст>`), для остальных — прежнее `cwd must be an absolute path`. Существующие тесты `working_directory_test.dart` и `host_paths_server_test.dart` остаются зелёными без правки ожиданий.
- [x] 3.6в `[protocol]` Красный тест (spec agent-acp-server, сценарий «realpath ссылки-cwd не удался»): `host_paths_server_test.dart` — фейк с `PathResolver`, `stat('/c/proj')` — `FileType.link`, `realpath` — `Err(unsupported)`; ответ `-32602` `cwd is not supported: cannot resolve real path`, `createSession` не вызван, лог `acp.cwd.rejected` с `reason: realpath` и `request_id`. Идёт на любой ОС.
- [x] 3.6г `[protocol]` Реализация 3.6в: в `_checkCwd` ветка ошибки `realpath` отказывает при `stat` типа `directory` или `link`; файл и ошибка `stat` — прежнее `cwd does not exist`. Doc-комментарий `_checkCwd` — почему `link` (junction на UNC), ссылка на D6. Затем `fvm dart run melos run conformance:agent`.
- [x] 3.6д `[agent]` Характеризационный тест `listDir` (spec agent-execution-env, сценарий «Запись каталога вне модели путей»; исключение (а): поведение уже есть, тест зелёный сразу): `packages/dart/codelab_agent_io/test/local_execution_env_test.dart` с `HostPaths.windows` и `IOOverrides`, подменяющим листинг `C:\proj` записями `a.txt`, `x.`, `nul.txt`, `b`, — результат `Ok` с `/c/proj/a.txt` и `/c/proj/b`, без ошибки. Если тест красный — остановиться и сообщить. Doc-комментарий `listDir` в `local_execution_env.dart` — почему запись пропускается, а не ломает листинг (D6 «`LocalExecutionEnv`»).
- [x] 3.6е `[agent]` Красные тесты папки пользователя (spec agent-configuration «Папка проекта пользователя вне модели путей»), идут на Linux:
  - `packages/dart/codelab_agent_io/test/project/project_trust_test.dart`: `projectTrustAt(…, hostPaths: HostPaths.windows)` с папкой `\\server\share\proj` — исключения нет, `trusted: false`, `cwd: null`, `problem` — `the working directory is not supported: UNC and device paths`; с папкой `C:\work\proj` и `IOOverrides`, где раскрытие ссылок возвращает `C:\work\proj`, — `cwd` `/c/work/proj` (сценарий «Канонизация папки по пути ядра»: `realpath` вызван с путём ядра);
  - `project_extensions_test.dart`: `loadProjectExtensions` с той же UNC-папкой — `preparationError` с текстом причины, а не `ArgumentError`; фазы не вызываются;
  - `packages/dart/codelab_setup/test/io/agent_definition_rows_at_test.dart`: папка проекта UNC — строки без проектного уровня, `projectTrusted: false`, диагностика с текстом причины, исключения нет.
- [x] 3.6ж `[agent]` Реализация 3.6е: `projectTrustAt` и `loadProjectExtensions` получают `hostPaths` (по умолчанию `localHostPaths`) и проверяют папку `workingDirectoryProblem` до конструктора `LocalExecutionEnv`; `ProjectTrust` — `({String? cwd, bool trusted, String? problem})`; `realpath` — по `local.cwd`, а не по `shown`. `agentDefinitionRowsAt` обрабатывает `problem`: проект не читается, `LocalExecutionEnv` создаётся от `home`. Сравнение с `trusted_projects` (`replaceAll`) в этой задаче не меняется — задача 4.2. Каждый вызывающий `ProjectTrust.cwd` перечислить в отчёте задачи.
- [x] 3.6з `[agent]` Красные тесты ошибки пути PERM-11 у хоста (spec agent-configuration, сценарии «Непредставимый путь PERM-11 у бинаря», «Непредставимый путь PERM-11 у встроенного агента»), идут на Linux:
  - `apps/codelab_agent/test/`: `AgentHost.build` с `hostPaths: HostPaths.windows` и конфигом, где `skills.extra_roots: ['C:\skills\nul']`, — `UsageError`; через `runCodelabAgent` — код `64` и лог `serve.usage`, не `serve.failed`;
  - `packages/dart/codelab_embedded/test/io/`: `localEmbeddedAgentOpener` с тем же конфигом и `HostPaths.windows` — `EmbeddedAgentConfigException` с источником `skills.extra_roots`; фейковый HTTP-клиент не создан (или создан и закрыт — проверить, что `onAssembled` не вызван).
- [x] 3.6и `[agent]` Реализация 3.6з: `AgentHost.build` переводит `ConfigUsageException` из `agentConfigPathsFor` в `UsageError`; `localEmbeddedAgentOpener` вычисляет `agentConfigPathsFor` до создания HTTP-клиента, журналов и `FileConfigSource` и переводит исключение в `EmbeddedAgentConfigException` (`_usageIssue(error.source, error.message)`). Комментарий у вызова — ссылка на D6 «Ошибка пути PERM-11 у хоста».
- [x] 3.6к `[agent]` Красный тест корней навыков сессии (spec agent-configuration, сценарий «Непредставимый корень навыков сессии»): `packages/dart/codelab_agent_io/test/project/` — `ProjectFilesLoader(hostPaths: …)`/`loadSkills` с `HostPaths.windows`, `cwd` `/c/proj` и `extraRoots: ['C:\skills\nul']`: исключения нет, `sessionRoots` содержит корни `/c/proj/.codelab/skills`, `/c/proj/.agents/skills` и элемент как есть, есть диагностика `unresolved_root` уровня `warning`. Шов — стиль путей загрузчика (поле `_hostPaths` уже есть после 3.2).
- [x] 3.6л `[agent]` Реализация 3.6к: `_sessionRoots` (`project_files_loader.dart`) не бросает — для абсолютных и `~`-элементов вызывает вариант выбора формы без исключения (каноническая → лексическая → элемент как есть плюс диагностика `unresolved_root`); `sessionSkillRootsFor` уже не бросает для непредставимых корней (оставляет путь ядра). `agentConfigPathsFor` при сборке хоста по-прежнему бросает `ConfigUsageException`. Doc-комментарий `_sessionRoots` — почему исключение здесь было бы fail-open (`_PhaseFailed` → `_SkillsLoad.none`), ссылка на D6.
- [x] 3.6м `[agent]` Повторные проверки этапа 1 после 3.6а–3.6л — как 3.7 для затронутых пакетов (`codelab_agent_core`, `codelab_agent_acp`, `codelab_agent_io`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent`), включая `guard`, `web-compile`, `conformance:agent`, `conformance:embedded`. **Прогон выполнен на Windows (числа — в «Базовой линии», колонка «После этапа 1»):** форматирование, `analyze` и `dart test` в 7 пакетах, сторож (`dart test` в `codelab_architecture_tests`, эквивалент `guard`), `web-compile` (6 команд `dart compile` из скрипта напрямую, без `melos`), `conformance:agent` (`conformance_test.dart` — тот же файл, что в `dart test` пакета `codelab_agent_acp`), `conformance:embedded` (`test-scenario --agent embedded`). Скрипты `melos` с POSIX-синтаксисом на Windows не запускались. Красные результаты разобраны в «Базовой линии»; сторож на Windows красен (6 падений в файлах, не менявшихся этим change), `apps/codelab_agent` — 12 новых падений `provider_preconfig_process_test.dart` требуют повторного прогона.
- [x] 3.7 `[agent]` Проверки этапа 1 (`AGENTS.md` §21):
  - `fvm dart format --set-exit-if-changed` изменённых файлов;
  - `fvm dart analyze` в `codelab_agent_core`, `codelab_agent_acp`, `codelab_agent_io`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent`;
  - тесты этих пакетов;
  - `melos run` `guard`, `web-compile`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`;
  - на Windows — 3.3 и тесты пакетов из 0.2, числа записать в «Базовую линию».

## 4. Этап 2: входы адаптеров (spec agent-configuration «Пути хоста в доверии и корне проекта», «Неподдерживаемый элемент trusted_projects», «Корень загрузки конфигурации в форме хоста», «Абсолютный путь файла конфигурации по стилю хоста»; spec agent-execution-env «Перевод путей хоста и ядра», сценарий «Абсолютный путь внутри ядра»; design.md, D6)

- [x] 4.1 `[agent]` Красные тесты доверия (D6 «Доверие: порядок перевода»):
  - `packages/dart/codelab_agent_io/test/config/canonical_trusted_entry_test.dart` — таблица чистой функции `canonicalTrustedEntry(entry, home:, hostPaths:, resolve:)` с фейковым `resolve`, который записывает вызовы; идёт на Linux:
    - `HostPaths.windows`: `C:work`, `\work`, `''` → проблема `expected an absolute path`, вызовов `resolve` нет; `\\server\share\proj`, `\\?\C:\proj`, `C:\proj\nul` → предупреждение `config.trusted_projects.unsupported_path`, вызовов нет; `C:\work\proj` при `resolve` → `C:\work\proj` — `/c/work/proj`; `C:\proj` при `resolve` → `\\server\share\proj` — предупреждение; `C:\proj` при `resolve` → «не существует» — `/c/proj`; `~/proj` при `home` `C:\Users\x` — `/c/Users/x/proj`;
    - `HostPaths.posix`: `proj` → проблема, вызовов нет; `/work/proj` — результат `resolve`;
  - `config_loader_test.dart` (Linux, настоящие каталоги) — сценарий «Относительный путь существующего каталога на POSIX»: каталог `proj` в текущем каталоге процесса (`IOOverrides` или временный каталог как текущий) — проблема `trusted_projects[0]: expected an absolute path`, проект не доверенный;
  - `config_loader_windows_test.dart` с `@TestOn('windows')` — сценарии «Доверенный проект на Windows», «Соседний каталог не доверяется», «Существующий каталог от текущего диска не доверяется», «Префикс устройства существующего каталога не доверяется» на настоящих каталогах.
- [x] 4.2 `[agent]` Реализация 4.1: `canonicalTrustedEntry` в `codelab_agent_io/lib/src/config/` (не в бареле); `_withCanonicalTrust` вызывает её для каждого строкового элемента, проблемы `expected an absolute path` добавляет в проблемы загрузки с ключом `trusted_projects[i]` и позицией элемента, предупреждения — в `warnings`; отклонённые элементы в дерево слоя не попадают. `ConfigLoader` получает `hostPaths` (по умолчанию `localHostPaths`). В `projectTrustAt` (`project_trust.dart`) сравнение с `trusted_projects` — `samePath` путей ядра вместо `replaceAll('\\', '/') ==` (D6 «Папка пользователя в адаптерах»). Комментарий `_trustedProjectsPaths` ядра, который обещает отсечь относительный путь, исправить: первая линия — адаптер (D6). Проверить сценарий соседнего каталога (design.md, Risks «Доверие начнёт работать»).

  Расхождение реализации с формулировкой: `samePath` добавлен в публичный экспорт ядра (`lib/codelab_agent_core.dart`, `show … samePath …`) — `projectTrustAt` в `codelab_agent_io` сравнивает им пути ядра, а внутренний импорт `src/` чужого пакета запрещён. Функция чистая и web-безопасная; публичный API ядра расширен на одну функцию.
- [x] 4.3 `[agent]` Красные тесты формы `cwd` загрузчика (D6 «Форма `cwd` загрузчика конфигурации»), идут на Linux:
  - `file_config_source_test.dart` с `hostPaths: HostPaths.windows` и фейковым `ConfigLoader`, который записывает `cwd`: сценарий «Проектный слой папки сессии на Windows» (`loadForProject('/c/work/proj')` → `cwd` загрузчика `C:\work\proj`); сценарий «Непредставимая папка сессии» (`loadForProject('/server/share/proj')` → загрузчик не вызван, результат без `config` с проблемой `the project folder is not representable on this host`); `load()` передаёт `cwd` конструктора без перевода;
  - тест рантайма ядра (`agent_runtime` с фейковым `ProjectConfigLoader`, возвращающим такую проблему): сессия отклоняется `ProjectConfigException`, а не открывается без проектного слоя (характеризационный — так уже работает `_projectScope`; зелёный сразу);
  - `config_loader_test.dart`: `projectRoot` результата — путь ядра (на Linux совпадает с POSIX-путём; отказ `toCoreResolved` — проблема загрузки, проверяется швом `hostPaths: HostPaths.windows` и фейковым корнем там, где разрешение корня вынесено в шов).
- [x] 4.4 `[agent]` Реализация 4.3: `FileConfigSource(hostPaths:)`, перевод `toHost` в `loadForProject` до вызова загрузчика; `null` — проблема без пути. В `ConfigLoader` `projectRoot` — `toCoreResolved` результата `_canonical` или `toCore` лексического отката; отказ — проблема `the project root is not supported: <причина>`. `codelab_embedded` и `apps/codelab_agent` передают в `FileConfigSource` тот же экземпляр стиля (3.4).

  Расхождение реализации с формулировкой: `ConfigLoader` остался открытым `class`, а не стал `final`: тест 4.3 подменяет его наследником (`_RecordingLoader` в `file_config_source_test.dart`), который записывает `cwd`. Отдельный порт загрузчика ради теста не вводился (`AGENTS.md` §13).
- [x] 4.5 `[agent]` Красный тест ядра `packages/dart/codelab_agent_core/test/config/key_path_test.dart` (spec agent-execution-env, сценарий «Абсолютный путь внутри ядра»; D6 «Абсолютный путь внутри ядра»), только после 4.2: `isAbsolutePath(r'\work')`, `isAbsolutePath('C:work')`, `isAbsolutePath(r'C:\proj')` — `false`; `samePath(r'/x/a\b', '/x/a/b')` — `false`; `samePath('/c/proj', '/c/proj/')` — `true`; `CoreConfig.fromLayers` с `trusted_projects: ['C:work']` в слое `user` — проблема `expected an absolute path`. Существующий `config_trust_test.dart` (`samePath`) остаётся зелёным.
- [x] 4.6 `[agent]` Реализация 4.5: `isAbsolutePath` — `path.startsWith('/')`, `pathComponents` режет только по `/`; doc-комментарии — пути ядра, а не хоста, ссылка на D6. Прогнать тесты ядра и `codelab_agent_io`: если тест опирался на `\` или `C:` в ядре, он переписывается на пути ядра, каждый случай — в отчёт задачи.
- [x] 4.7 `[agent]` Красные тесты `isAbsoluteConfigPath` и цели ссылки (spec agent-configuration «Абсолютный путь файла конфигурации по стилю хоста»; D6 «`isAbsoluteConfigPath`», «Пути хоста, которые остаются вне `HostPaths`»):
  - `config_loader_test.dart` (Linux): сценарии «Путь Windows в CODELAB_CONFIG на POSIX» (`ConfigUsageException`, код `64` у бинаря) и «Путь Windows в CODELAB_CONFIG на Windows» (`isAbsoluteConfigPath(…, hostPaths: HostPaths.windows)`); `--config C:\x.yaml` на POSIX склеивается с корнем; `ConfigWriter` с `codelabHome` `C:\x` на POSIX привязывается к каталогу процесса; `watchedConfigFiles` и `FileConfigSource` с относительным `--config` — тот же путь, что читает загрузчик;
  - `config_link_containment_test.dart` с `@TestOn('windows')` — сценарий «Ссылка проектного слоя на UNC»; на Linux — что цель `/…` по-прежнему абсолютная, а относительная — относительная (поведение POSIX не меняется).
- [x] 4.8 `[agent]` Реализация 4.7: `isAbsoluteConfigPath(path, {hostPaths = localHostPaths})` = «`hostPaths.toCore(path)` — `Ok`»; вызывающие (`checkConfigEnvPath` → `ConfigLoader`, `SecretCommands`, `secret_migrator.dart`; `ConfigLoader._isAbsolute`; `FileConfigSource`; `watchedConfigFiles`; `ConfigWriter`) передают стиль хоста там, где он есть, иначе берут умолчание. В `config_link_containment.dart` `_isAbsolute(target)` через `HostPaths`: отказ `unc`/`device`/`invalidSegment` — `ConfigLinkException('unsupported symbolic link target')`, прочие отказы — относительная цель. `_separators`, `replaceAll(r'\', '/')` и разбор UNC остаются; комментарий модуля — почему это приведение разделителей хоста, а не перевод (D6).

  Дополнение по реализации (design.md, D6 «Цель ссылки `UNC\…`»; spec agent-configuration, сценарии «Ссылка проектного слоя на UNC» и «Относительная ссылка в каталог UNC на Windows»): на настоящей Windows `Link.targetSync` отдаёт цель `\\server\share\x` как `UNC\server\share\x` (проверено пробой), `toCore` читает её как относительную, и сценарий «Ссылка проектного слоя на UNC» по одному правилу выше не срабатывал. Поэтому на Windows цель с первым сегментом `UNC` (регистр не важен) — тоже `ConfigLinkException('unsupported symbolic link target')`; ложный отказ возможен только для относительной ссылки в каталог `UNC` (fail-closed).
- [x] 4.9 `[agent]` Красные тесты `ProjectFilesLoader` и подъёма к репозиторию со швом `hostPaths: HostPaths.windows`:
  - `home`/`userHome` в форме хоста переводятся в путь ядра — сценарии «Домашний каталог агента в форме хоста» и «Корни навыков и пути PERM-11 в форме ядра»; `project_files_windows_home_test.dart` из `f7630a3f` перевести на шов, чтобы он шёл и на Linux;
  - `projectLevels('/c/a/b', hostPaths: HostPaths.windows, typeOf: …)` без `.git` поднимается до `/c` и останавливается, не проверяя `/`; с `HostPaths.posix` — до `/`.

  Расхождение реализации с формулировкой: прочитать файл из `C:\Users\…` на Linux нельзя, поэтому на Linux сценарии покрыты через поля `home`/`userHome` загрузчика (результат перевода в путь ядра) и через `sessionRoots`, а не чтением файлов по пути Windows; чтение настоящих файлов — Windows (базовая линия 4.11) и ручная приёмка 4.12.
- [x] 4.10 `[agent]` Реализация 4.9: `_corePathOrNull` из `f7630a3f` заменить вызовом `HostPaths` из параметра конструктора (по умолчанию `localHostPaths`); корни навыков `skills.extra_roots` — тем же путём. В `skill_roots.dart` `projectLevels` получает `hostPaths:` вместо `windows:`, `topWindows` удаляется: подъём останавливается, когда `hostPaths.toHost(parent) == null` или каталог — `/` (D6 «Пути хоста, которые остаются вне `HostPaths`»).

  Расхождение реализации с формулировкой: параметр `ProjectFilesLoader(hostPaths:)` не зависит от `local.hostPaths` — композиция (хосты, D7 «Один стиль на хост») передаёт один экземпляр обоим, а тест может задать стиль загрузчика отдельно. Конструктор `ProjectFilesLoader.testing` берёт стиль из `local.hostPaths`, если `local` — `LocalExecutionEnv`.
- [x] 4.10а `[agent]` Красные тесты вида корня навыков (spec agent-configuration «Вид элемента skills.extra_roots по стилю хоста»; D6 «Вид корня навыков»), идут на Linux:
  - `packages/dart/codelab_agent_core/test/skills/skill_root_entry_test.dart` — таблица сценария «Виды элемента по стилю»: `isAbsoluteSkillRoot(raw, hostPaths)` и `isRelativeSkillRoot(raw, hostPaths)` с `HostPaths.windows` и `HostPaths.posix`; существующие ожидания (`D:\x` абсолютен без стиля) переписываются на явный стиль;
  - `packages/dart/codelab_agent_io/test/config/agent_config_paths_test.dart` — сценарий «UNC в extra_roots на Windows»: `agentConfigPathsFor(skillExtraRoots: [r'\\server\share\skills'], hostPaths: HostPaths.windows)` — `ConfigUsageException` с ключом `skills.extra_roots`; `sessionSkillRootsFor` с тем же элементом не приклеивает его к `cwd`;
  - `packages/dart/codelab_setup/test/` — `skillsListEdit` с `HostPaths.posix`: выдача согласия на `C:\skills` у недоверенного проекта отклоняется как на относительный корень.
- [x] 4.10б `[agent]` Реализация 4.10а: в `codelab_agent_core/lib/src/skills/skill_root_entry.dart` регулярка удаляется, `isAbsoluteSkillRoot` и `isRelativeSkillRoot` получают обязательный `HostPaths` и решают через `toCore` (абсолютный — `Ok` или отказ, кроме `notAbsolute` и `empty`). Вызывающие передают стиль своего хоста: `hostSkillRoot` и план корней (`skill_roots.dart`), `sessionSkillRootsFor` (`agent_config_paths.dart`), `skillsListEdit` (`codelab_setup`; стиль — от вызывающего, io-часть передаёт `localHostPaths`, как `extensionsInHostForm`). Doc-комментарий файла — почему стиль приходит от вызывающего, а функция в ядре (web-безопасный `codelab_setup`, D6). Затем `fvm dart run melos run web-compile`.

  Осознанное временное решение (design.md, D6 «`skillsListEdit`: необязательный стиль»; spec agent-configuration, сценарий «Стиль skillsListEdit по умолчанию»): у функций ядра параметр обязательный, а у `skillsListEdit` `hostPaths` необязательный с умолчанием `HostPaths.posix`. Обязательный сломал бы около 70 вызовов в тестах `codelab_setup` и вызов в `apps/codelab_desktop/lib/features/settings/application/skills_settings_cubit.dart`. Известное ограничение этапа 2: desktop вызывает `skillsListEdit` без стиля (мост не экспортирует `HostPaths`/`localHostPaths`, импорт `codelab_agent_*` в desktop запрещён), поэтому на Windows выдача согласия на `skills.extra_roots` вида `C:\skills` из desktop отклоняется как для относительного корня — fail-closed, но функциональный пробел. Исправление — change `unify-client-host-paths` (раздел 5 ниже).
- [x] 4.11 `[agent]` Проверки этапа 2 — как 3.7 для `codelab_agent_core` (4.5–4.6), `codelab_agent_io`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent`. Базовая линия на Windows после этапа 2: числа и оставшиеся категории в «Базовую линию». Если остались падения из-за пути на границе, они входят в change. Падения из-за допущений POSIX самих тестов в этом change не чинятся: джоб Windows в CI и их починка — отдельный будущий change (решение Q4).
- [ ] 4.12 Ручная приёмка работы агента на Windows (пользователь; не `test:e2e:app:*`, они только в `release/*`), после этапов 1–2. Это подтверждение допущений о Win32, а не единственная защита (design.md, D9):
  - `[desktop]` desktop со встроенным агентом: открыть проект `C:\…` и создать сессию; попросить прочитать и изменить файл — инструменты `read` и `edit` срабатывают, файл на диске изменён; список сессий после перезапуска показывает сессию этой папки;
  - `[client]` CLI: `codelab` в каталоге проекта, встроенный агент — ход с `read` и `edit`; `codelab -p` с относительным путём в промпте;
  - `[desktop]` проект на подключённом сетевом диске (`net use Z: \\server\share`, проект `Z:\proj`): ожидается `-32602` `cwd is not supported: cannot resolve real path` и сообщение об ошибке в UI, а не открытая сессия. Записать, что вернул `resolveSymbolicLinks` (лог отладки или проба `fvm dart`): UNC, `\\?\UNC\…` или `Z:\…`; если не UNC — сообщить архитектору, ожидание сценария пересматривается;
  - `[client]` запуск из UNC-каталога: `cd \\server\share\proj` (через `pushd`) и `codelab-agent serve --stdio` — код `64` и строка `the working directory is not supported: UNC and device paths`; `codelab` в том же каталоге — сообщение открытия встроенного агента, а не падение;
  - `[desktop]` junction наружу: в проекте `mklink /J out C:\elsewhere` — попросить прочитать и записать `out/a.txt` (модель видит пути ядра, Q3); ожидается отказ `outsideWorkspace`, файл в `C:\elsewhere` не создан. Junction внутрь проекта (`mklink /J docs C:\proj\site\docs`) — запись `docs/new.md` проходит;
  - `[desktop]` короткие имена 8.3: открыть проект по пути с коротким именем (`C:\PROGRA~1\…` или созданный каталог с длинным именем и его 8.3-формой из `dir /x`) — сессия создаётся, `read` и `edit` срабатывают; записать, что вернул `resolveSymbolicLinks` (длинное имя ожидается) и в каком каталоге журналов лежит сессия;
  - `[desktop]` попросить записать `a\..\..\x.txt` и `nul.txt` в проекте: ожидается ошибка инструмента (`unsupported`), файлов вне проекта нет, файл `nul.txt` не создан, а запись не ушла в устройство `NUL`;
  - `[desktop]` клиент со строчной буквой диска: открыть проект `c:\proj` (если UI позволяет выбрать путь в таком виде; иначе CLI `codelab` из `c:\proj`) — `edit` проходит, клиент не отклоняет `fs/write_text_file` (D14);
  - `[desktop]` `trusted_projects: ['C:\proj']` в `$CODELAB_HOME/config.yaml` и проектный `.codelab/config.yaml` с `permissions.deny` — правило действует в сессии `C:\proj` и в сессии подкаталога со своим `.codelab/` (`loadForProject`).

  Код desktop и CLI здесь не меняется. Отображение путей в строке инструмента и переход к месту вызова принимаются в change `unify-client-host-paths`. До него строка инструмента может показывать абсолютный путь `C:\…` (design.md, D8), это не дефект этого change.


## 5. Клиент — вынесен в change `unify-client-host-paths`

Решение Q5 (design.md, D8). Kit, `kitAllowlist`, правило сторожа для kit и приёмка отображения путей в desktop и CLI — задачи 1.x–3.x того change. Тот change начинается после этапа 1 (разделы 1–3 этого файла). Номер раздела оставлен, чтобы ссылки на разделы 6 и 7 не сдвигались.

Передано туда по итогам этапа 2 (design.md, D6 «`skillsListEdit`: необязательный стиль»): desktop передаёт стиль хоста в `skillsListEdit`; мост `codelab_setup` экспортирует стиль хоста или обёртку `skillsListEdit` со стилем хоста. До этого на Windows desktop отказывает в согласии на абсолютный `skills.extra_roots` (fail-closed). Задачи — раздел 5 `unify-client-host-paths/tasks.md`.

## 6. Документация пакетов (`docs-writer` по `.claude/skills/codelab-docs/SKILL.md`, проверка фактов — `architecture-reviewer`)

- [ ] 6.1 `[docs]` `packages/dart/codelab_agent_core`: `README.md`, `doc/01-overview.md` (`util/`/`env/` — `HostPaths`, `isAbsolutePath` только для путей ядра), `doc/02-assembly-and-hosts.md` (хост задаёт `hostPaths` одним экземпляром). **Этап 1 — готово** (PKG-2 с `path`, `HostPaths` в `util/`/`env/`, один экземпляр стиля у хоста, отказ `BoundedEnv` при ошибке `realpath`); осталось этапа 2: `isAbsolutePath` только для путей ядра (после 4.6).
- [ ] 6.2 `[docs]` `packages/dart/codelab_agent_io` (**этап 1 — готово**: README, `doc/01`, `doc/02`, `doc/04`, `doc/07`, `doc/12`, `doc/13`; осталось этапа 2: `doc/03-config-loading.md` — `trusted_projects`, `loadForProject`, `isAbsoluteConfigPath`; в `doc/12` — `canonicalTrustedEntry` и `@TestOn('windows')`; в `doc/07` — `projectLevels` с `hostPaths`):
  - `README.md` (строка `LocalExecutionEnv`, `localHostPaths`);
  - `doc/01-overview.md` («Пути ядра — POSIX»), `doc/02-environment-and-processes.md`, `doc/03-config-loading.md` (`trusted_projects` на Windows и порядок «`toCore` до диска», `loadForProject` и форма `cwd`, `isAbsoluteConfigPath`), `doc/07-project-files.md`, `doc/12-testing.md` (шов `hostPaths`, `canonicalTrustedEntry`, `@TestOn('windows')`), `doc/13-troubleshooting.md`.
- [x] 6.3 `[docs]` `packages/dart/codelab_agent_acp`: `doc/01-structure.md` (шаг `_checkCwd`, исходящие пути и буква диска корня сессии), `doc/05-extending-and-troubleshooting.md` (`cwd must be an absolute path` на Windows, новое сообщение UNC, `hostPaths`, `acp.cwd.rejected` с `request_id`, `acp.path.unrepresentable`).
- [x] 6.4 `[docs]` `packages/dart/codelab_embedded`: `README.md`/`doc/` — `EmbeddedAgentConfig.hostPaths`, ошибка открытия из UNC-папки.
- [x] 6.5 `[docs]` `packages/dart/codelab_setup`: `README.md`, `doc/05-agent-extensions.md` (пути расширений через `HostPaths`), `doc/09-troubleshooting.md` — сверить и править, только если описание путей Windows меняется.
- [ ] 6.6 `[docs]` `apps/codelab_agent`: `doc/troubleshooting.md` и `doc/operations.md` — запуск из UNC-каталога (код `64`, текст причины), `CODELAB_CONFIG` с путём Windows на POSIX; `doc/internals.md` — один экземпляр стиля путей в `AgentHost`. **Этап 1 — готово** (запуск из UNC-каталога, `doc/internals.md`); осталось этапа 2: `CODELAB_CONFIG` с путём Windows на POSIX (после 4.8).
- [ ] 6.7 `[docs]` `docs/user/configuration.md` — `trusted_projects` на Windows (форма `C:\…`, UNC не поддерживается, относительный путь — проблема и на POSIX); `docs/ops/codelab-home.md` — сверить и править, только если описание путей Windows меняется.

## 7. Проверка change и архивация

- [ ] 7.1 `[agent]` `openspec validate unify-host-paths --strict` (CLI `openspec`).
- [ ] 7.2 `[agent]` Ревью: `architecture-reviewer` и `acp-safety-reviewer`. Containment (сегменты, которые Win32 читает иначе, ошибка `realpath` — отказ), PERM-11 без пропуска, порядок доверия «`toCore` до диска», `loadForProject` без молчаливого пустого слоя, буква диска корня сессии, отказы до IO, отсутствие пути в новых логах, PKG-2/PKG-3, web-безопасность.
- [ ] 7.3 `[agent]` Перед merge каждого PR этапа: обновить ветку от актуального `develop` (`AGENTS.md` §22) и повторить проверки этапа (3.7 или 4.11) на обновлённой ветке. Если после обновления в `develop` появились новые вызовы `toCorePath`/`toHostPath`, `isAbsolutePath` ядра, `isAbsoluteConfigPath` или новые исходящие пути ACP, перевести их по правилам этого change до merge.
- [ ] 7.4 `[agent]` При архивации (только по просьбе пользователя):
  - Purpose `openspec/specs/agent-acp-server/spec.md` — отклонение «`cwd` принимается только POSIX-путём» заменить отклонением «UNC и `\\?\` как `cwd` на Windows-хосте — `-32602`» (Purpose дельтой не меняется);
  - сценарий «Пути Windows после приведения» spec agent-execution-env остаётся;
  - если `align-cross-cutting-specs` или `unify-client-host-paths` архивирован раньше, дельту `specs/workspace-architecture/spec.md` переписать поверх их текста требования «Автоматический сторож границ пакетов». Сохранить только правки этого change: строку ядра с PKG-2 (`path`) и правилом `package:path/`, два сценария. Иначе архивация откатит их правки;
  - проверить, что в `lib/` пакетов агента и `codelab_setup` не осталось перевода между формой хоста и формой ядра в обход `HostPaths` (`toCorePath`, `toHostPath`, `topWindows`, регулярки буквы диска вне `host_paths.dart` и `config_link_containment.dart` — в том числе `RegExp(r'^[A-Za-z]:[\\/]')` в `skill_root_entry.dart`, `replaceAll('\\', '/')` в `project_trust.dart`; копии текстов причин отказа вне `hostPathRejectionText`) — требование «Перевод путей хоста и ядра».
- [ ] 7.5 `[agent]` Напоминание при архивации (решение Q6): проверить пересечения с активными changes.
  - `add-agent-remote-exec`: его R5 (`design.md`) описывает отказ `C:\proj` и приём `/c/proj` на Windows — после этого change наоборот. Здесь R5 не правится: сообщить пользователю и исполнителю того change, если он ещё не архивирован.
  - `align-cross-cutting-specs`: дельта требования сторожа (см. 7.4).

## Базовая линия

Заполняется в 0.2, 3.7, 4.11: пакет, число падений на Windows, категории.

| Пакет | До этапа 1 | После этапа 1 | После этапа 2 | Остаток (категория) |
|---|---|---|---|---|
| `codelab_agent_io` | 543 (737 прошли, 33 пропущены) | 536 (772 прошли, 33 пропущены; прогон 3.6м; новые тесты этапа 1 зелёные). Остаток — те же категории, что до этапа 1: допущения POSIX самих тестов (`/bin/chmod`, `cat`, spawn `sh`), в `test/project/*`, `config_commands_test`, `agent_config_paths_test` ожидается путь хоста (`C:\…`) вместо пути ядра (`/c/…`), код ошибки ОС Windows для записи под файлом (`io`, а не `notDirectory`) | 537 (прогон 4.11). Остаток — допущения POSIX самих тестов (`\` в путях, CRLF в golden, тайминг, сигналы Windows); по Q4 не чинятся | До этапа 1 по категориям (оценка по первой строке ошибки): допущения POSIX самого теста ≈ 260 (`/bin/chmod` в 254 падениях, spawn `sh`/`dart`, файловый бэкенд секретов «not supported on Windows»); путь хоста в ядре и `home` вне корня ≈ 280 (`test/project/*`, `config_commands_test`: `untrusted_project`, `outside_root` не срабатывает, в сообщениях смесь `C:\…/proj` и `/c/…`); прочее — единицы |
| `codelab_agent_acp` (включая conformance) | 35 (523 прошли, 5 пропущены): 34 в `conformance_test.dart` + 1 `skill_script_exec_test` | 34 (557 прошли, 5 пропущены; прогон 3.6м): 33 в `conformance_test.dart` + 1 `skill_script_exec_test`. Остаток: фикстуры подставляют `${cwd}/x` с `/`, а сервер отдаёт путь ОС (`C:\…\x`) — допущение фикстур; `skill_script_exec_test` строит команду из пути хоста с `\` (критический шаблон, нет `allow_always`). `conformance:embedded` (прогон 3.6м, `test-scenario --agent embedded`): 25 прошли, 25 не прошли, 35 пропущены — та же причина (`${cwd}`, кадры `a2c frame differs`) | не входит в прогон 4.11: этап 2 `codelab_agent_acp` не меняет | До этапа 1: путь хоста в ядре — путь `/C:/…` в `fs/read_text_file`, фикстуры `${cwd}` (кадры `tool-*`, `permission-allow-always-scoped`); `skill_script_exec_test` (нет `allow_always`) — `home` вне корня; часть conformance (`available-commands-no-tools`: 7 вместо 8 команд, `permission-critical-pattern-in-bypass`: лишняя причина «write to agent configuration») — вероятно тот же путь/home, уточнить в 3.7 |
| `codelab_agent_core` | 31 (3561 прошли) | 29 (4245 прошли; прогон 3.6м): CRLF в `prompts/**` и сгенерированных константах (golden, `prompts_sync`, `public_api`), тайминг (`< 2 с`, pushd), сторож сборки по путям с `\`; падений из-за пути хоста и `home` вне корня больше нет | 30 (прогон 4.11). Остаток — допущения POSIX самих тестов (`\` в путях, CRLF в golden, тайминг, сигналы Windows); по Q4 не чинятся | До этапа 1: прочее ≈ 26 — CRLF в `prompts/**` и сгенерированных константах после checkout (`compose_test`, `prompt_*`, `builtin_tools_golden`, `prompts_sync`, `public_api`); путь хоста в ядре ≈ 3 (`exec_working_dir_test` ×2, `folder_session_config`); `home` вне корня ≈ 1 (`inline_secrets`); тайминг — 2 (`< 1 с`, `< 2 с`) |
| `codelab_embedded` | 52 (35 прошли) | 50 (43 прошли; прогон 3.6м): допущения POSIX самих тестов (`/bin/chmod 700`); тесты 3.3 и 3.5 зелёные, `embedded_agent_test` «read and exec run on the host» и `allow_once` — зелёные | 50 из 93 (прогон 4.11; как после этапа 1). Остаток — допущения POSIX самих тестов (`\` в путях, CRLF в golden, тайминг, сигналы Windows); по Q4 не чинятся | До этапа 1: допущения POSIX самого теста ≈ 50 (`/bin/chmod 700` в `local_opener_test`, `secrets_in_config_test`, `local_opener_skills_test`, `embedded_config_reload_test`, `last_model_memory_test`, `test_secret_store_process_test`); путь хоста в ядре — 2 (`embedded_agent_test`: «read and exec run on the host», `allow_once` не создал файл) |
| `codelab_setup` | 168 (439 прошли, 1 пропущен; `base-setup2`) | 168 (440 прошли, 1 пропущен; прогон 3.6м). Набор падений совпадает с базой поимённо: новых нет, исчезнувших нет | 168 (прогон 4.11; как база). Остаток — допущения POSIX самих тестов; по Q4 не чинятся | 163 — `ProcessException` «Не удается найти указанный файл» (POSIX-команды `sh`/`chmod`/`cat` на Windows: допущение теста); 3 — `LateInitializationError: Local 'home'` (`home` вне корня); 3 — `Expected: true`; 1 — порядок `default`/`proj-one`/`user-one`; 1 — `Bad state: No element`. Поимённо не разобраны |
| `apps/codelab_agent` | 102 (188 прошли, 3 пропущены; `base-agent2`; второй базовый прогон — 101) | 112 (183 прошли, 3 пропущены; прогон 3.6м). Исчезли 2 падения базы (`agent_host_skill_files_test` «exec of a skill script…», `agent_host_skills_test` «--stdio hostFiles…»). **Новые 12 — все в `test/provider_preconfig_process_test.dart`**, все `PathAccessException` на Windows: в полном прогоне «Cannot rename file … codelab_agent.dill» (гонка общего `.dart_tool/codelab_test_kernels` между файлами); изолированный повтор файла дал 2 падения «Deletion failed … занят другим процессом» при удалении временного каталога. Базовые логи этого файла содержат 1–3 строки, поэтому прямое сравнение имён невозможно. **Нужен повторный прогон** — возможна гонка окружения, а не логика этапа | 91 (прогон 4.11; база для сравнения — 100). Остаток — допущения POSIX самих тестов (`\` в путях, тайминг, сигналы Windows); по Q4 не чинятся | 67 — `ProcessException` (POSIX-команды); 8 — `TimeoutException` (`serve.ws.listening`); прочее — ожидания по `sk-test-leak`, `allow_always`, `untrusted_project`/`invalid_value`, предупреждение с путём `C:…` |
| `codelab_architecture_tests` (сторож, `guard`) | не измерялось | 6 падений из 381 (372 прошли, 3 пропущены; прогон 3.6м). Файлы этих тестов не менялись с `ff383575`, причины — Windows: 3 — `ci_scope_test` `FormatException: No name: in apps/codelab_agent/pubspec.yaml` (CRLF в pubspec); 2 — `host_assembly_guard_test` ожидание `lib/src/…` с `/`, получено `libsrc…`; 1 — `support/parity/verdict_test` путь `/work/…` (POSIX). `pubspec_allowlist_test` и `import_scanner_test` с правилом `path` зелёные | 6 (прогон 4.11; как после этапа 1) | допущения тестов сторожа о Windows (CRLF в pubspec, `/` в ожидаемых путях); по Q4 не чинятся |
| `web-compile` | не измерялось | OK (прогон 3.6м) | OK (прогон 4.11) | — |

Итог этапа 2 (прогон 4.11 на Windows): падений из-за пути на границе в перечисленных пакетах не найдено; оставшиеся — допущения POSIX самих тестов (`\` в путях, CRLF в golden, тайминг, сигналы Windows) и по решению Q4 в этом change не чинятся.
