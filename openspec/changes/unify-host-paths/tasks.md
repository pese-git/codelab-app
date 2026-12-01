Порядок: 0 → 1 → 2 → 3 (этап 1, один PR; design.md, «Migration Plan») → 4 (этап 2) → 6 → 7. Раздел 5 (клиент) вынесен в change `unify-client-host-paths` (решение Q5), который идёт после этапа 1.

TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2): задачи идут парами «красный тест → реализация». Красный тест пары коммитится отдельно до кода, но только по явной просьбе пользователя (`CLAUDE.md`, «Процесс»). Исключения:
- характеризационные тесты (1.5, 1.8) — до кода, но они зелёные сразу (исключение (а));
- ручная приёмка на Windows (4.6) — приёмочные ворота, а не цикл разработки (исключение (б)).

Тесты чистых функций и сервера идут на любой ОС. `@TestOn('windows')` — только там, где нужен настоящий `dart:io` Windows. Все команды — через `fvm`.

Исполнители по меткам:
- `[agent]` — `agent-core-engineer`: `codelab_agent_core`, `codelab_agent_io`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent`. Задачи в `codelab_agent_acp` (зона `acp-protocol-engineer`) тоже помечены `[agent]`: это ACP-проекция агента. Оркестратор показывает разбиение пользователю до старта;
- `[client]` — `client-engineer` и `[desktop]` — `desktop-engineer`: здесь только ручная приёмка работы агента (4.6), кода клиента в этом change нет;
- правила сторожа правит инженер, чью границу меняет задача (`CLAUDE.md`).

## 0. Документы и базовая линия

- [ ] 0.1 `[agent]` Документ ядра до кода (архитектор, после одобрения change; «сначала документ», `codelab_agent_core/AGENTS.md`):
  - `docs/architecture/proposals/agent-core/04-execution-env.md`:
    - §4.3 — `LocalExecutionEnv` принимает только пути ядра, параметр `hostPaths`;
    - §4.4 — шаг 2 алгоритма: ошибка `realpath` существующего префикса — `outsideWorkspace`, а не лексическая проверка (D6 «Ошибка `realpath`»);
    - новый §4.4.1 «Пути хоста» — таблица D3 с правилом недопустимого сегмента в обе стороны и `toCoreResolved`, D4 (регистр), круг, список границ D6;
  - `13-acp-adapter.md`:
    - §13.4 и §13.5 — шаг `cwd` через `hostPaths.toCore`, отказ при ошибке `realpath` существующего `cwd`, тексты `-32602`, лог `acp.cwd.rejected`;
    - §13.7 — исходящие пути через `toHost`;
    - §13.15 — строку «`cwd` только POSIX» заменить строкой «UNC и `\\?\` как `cwd` на Windows-хосте — `-32602`» (решение Q1);
  - `16-non-mvp-and-open-questions.md`:
    - вопрос §16.3 о путях Windows перенести в таблицу решений §16.2 со ссылкой на change и решения Q1–Q4;
    - в §16.3 добавить открытые темы будущих changes: поддержка UNC (Q1), пути хоста для модели и оболочка Windows (Q3), джоб Windows в CI и тесты с допущениями POSIX (Q4);
  - `01-layers-and-packages.md` §1.2 — PKG-2 с `path` и правилом «только `host_paths.dart`»;
  - `docs/architecture/platform-integration.md`:
    - §11 — `HostPaths` вместо `toHostPath`/`toCorePath`, «только явные контексты `package:path`»;
    - §45 — список веток Windows;
  - `packages/dart/codelab_agent_core/AGENTS.md` — PKG-2.
- [ ] 0.2 `[agent]` Базовая линия на Windows до этапа 1. Запустить `fvm dart test` в `packages/dart/codelab_agent_io`, `codelab_agent_acp` (включая `conformance_test.dart`), `codelab_agent_core` и `codelab_embedded` на Windows. Записать в этот файл (раздел «Базовая линия» ниже) число падений по пакетам и категории:
  - путь хоста в ядре;
  - `home` вне корня;
  - допущения POSIX самого теста (`'$dir/x'`, `/tmp`, `sh -c`, `chmod`);
  - прочее.

  Числа пользователя (75 в `codelab_agent_io/test/project`, 79 conformance) — ориентир, их нужно перепроверить после `f7630a3f`.

## 1. Ядро: модуль `HostPaths` и отказ при ошибке `realpath` (spec agent-execution-env «Перевод путей хоста и ядра», «Путь хоста Windows в путь ядра», «Путь хоста POSIX в путь ядра», «Путь ядра в путь хоста», MODIFIED «Граница рабочей папки BoundedEnv»; spec agent-configuration «Пути PERM-11 без пропуска»; design.md, D1–D3, D6 «Ошибка `realpath`»)

- [ ] 1.1 `[agent]` Красный тест сторожа, `packages/dart/codelab_architecture_tests` (spec workspace-architecture, сценарии «package:path в ядре вне модуля путей хоста» и «path в зависимостях ядра»; kit — change `unify-client-host-paths`):
  - сканер на временном пакете с правилом `PackageRule('…/codelab_agent_core', forbidden: ['package:path/'], exclude: ['src/env/host_paths.dart'], sealExclude: false)`: импорт из `lib/src/tools/x.dart` — нарушение, из `lib/src/env/host_paths.dart` — нет;
  - `coreAllowlist` содержит `path`.
- [ ] 1.2 `[agent]` Реализация 1.1:
  - правило в `test/support/rules.dart` с комментарием-ссылкой на D2;
  - `coreAllowlist` += `path` в `pubspec_allowlist_test.dart`.
- [ ] 1.3 `[agent]` Красные тесты, `packages/dart/codelab_agent_core/test/env/`:
  - `host_paths_cases.dart` — одна таблица `(стиль, метод, вход, ожидание)` из сценариев «Путь с корнем диска», «Отказы с причиной в порядке проверок» (в том числе `\\.\C:\x`, `//?/C:/x`, `\\?` без хвоста → `device`; `\??\C:\x` → `rootRelative`; `Ä:\x` → `notAbsolute`), «Недопустимый сегмент пути хоста», «Результат realpath ОС» (`toCoreResolved`: `\\?\C:\x`, `\\?\UNC\s\sh\x`, `\\?\Volume{…}\x`), «Путь Windows на POSIX-хосте»; символ U+0000 в таблице — через `'\u0000'`, а пути с `\` — raw-строками `r'…'`, чтобы запись совпадала с буквальной формой сценариев;
  - строки `toHost` из сценариев «Обратный перевод Windows и круг», «Сегмент, который Win32 читает иначе» (`/c/proj/a\..\..\x`, `/c/proj/x.`, `/c/proj/x `, `/c/proj/f:s`, `/c/proj/CON`, `/c/proj/nul.txt`, `/c/proj/a<NUL>b`, `/c/proj//x`, `/c/proj/../x`, `/C/proj` → `null`), «Обратный перевод POSIX»; зарезервированные имена — каждое из списка D3 в двух регистрах, с расширением и с пробелом перед расширением;
  - `host_paths_test.dart` гоняет таблицу и проверяет свойство круга на всех `Ok`-строках `toCore`. Чистые функции — тест идёт на Linux.
- [ ] 1.4 `[agent]` Реализация 1.3:
  - `path: ^1.9.0` в `dependencies` ядра (комментарий: PKG-2, change `unify-host-paths`, D2);
  - `lib/src/env/host_paths.dart` — `HostPaths` (`toCore`, `toCoreResolved`, `toHost`), `HostPathError`, `HostPathRejection` (с `invalidSegment`) на `p.windows`/`p.posix`, без верхнеуровневых функций `package:path`; префиксы устройств и UNC проверяются до `p.windows`; одна функция «недопустимый сегмент» для `toCore` (после нормализации) и `toHost` (D3); комментарий у списка зарезервированных имён — источник (документация Win32) и почему список шире обычного (fail-closed);
  - экспорт из `lib/codelab_agent_core.dart`;
  - doc-комментарии по-русски «почему / для чего / как» со ссылками на D1–D4 и §4.4.1.

  Затем `fvm dart run melos run guard` и `fvm dart run melos run web-compile`.
- [ ] 1.5 `[agent]` Характеризационный тест `test/util/posix_path_differential_test.dart` (сценарий «Дифференциальная проверка нормализации ядра»; D5): `normalizePath` против `p.posix.normalize(p.posix.join(...))`. Код `posix_path.dart` не меняется. Тест зелёный сразу; если он красный, нашлось расхождение — остановиться и сообщить, а не править `normalizePath` молча.
- [ ] 1.6 `[agent]` Красные тесты `packages/dart/codelab_agent_core/test/env/bounded_env_test.dart` (spec agent-execution-env, MODIFIED «Граница рабочей папки BoundedEnv», сценарии «Ошибка realpath существующего пути» и «Ошибка realpath корня»; D6 «Ошибка `realpath`»). Фейк с `PathResolver` (по образцу `test/env/resolving_env.dart`), где `stat` пути `Ok`, а `realpath` — `Err(FileError(unsupported))`: чтение существующего файла и запись нового файла под таким каталогом — `outsideWorkspace`, внутренний env операцию не получает; то же при ошибке `realpath` корня; цель с рабочим `realpath` принимается. Идёт на любой ОС.
- [ ] 1.7 `[agent]` Реализация 1.6: `_Guard._resolve` в `lib/src/env/bounded_env.dart` возвращает `String?` — `null`, если `stat(prefix)` прошёл, а `realpath(prefix)` вернул `Err`; `check` и `target` (корни только для чтения) считают `null` отказом. Подъём к предку при `Err` от `stat` не меняется. Doc-комментарий `_resolve` — почему откат к лексическому пути стал fail-open (D6). Затем весь набор тестов ядра: если фейк в существующих тестах отдаёт `Err` от `realpath` для существующего пути и опирался на лексический откат, исправляется фейк, а не правило; каждый такой случай перечислить в отчёте задачи.
- [ ] 1.8 `[agent]` Характеризационный тест `test/permissions/agent_config_paths_test.dart` (spec agent-configuration, сценарий «Лексическая форма PERM-11 при ошибке realpath»): `AgentConfigScope.resolve` с фейковым `PathResolver`, у которого `realpath` всегда `Err(unsupported)`, защищает лексическую форму пути и её предков. Код `canonicalForm` не меняется; тест зелёный сразу, красный — остановиться и сообщить.

## 2. ACP-сервер (spec agent-acp-server «Стиль путей хоста ACP-сервера», «Входящий cwd — путь ядра», «Отказ во входящем cwd», «Исходящие пути в форме хоста», «Непредставимый исходящий путь»; design.md, D6, D7, D10)

- [ ] 2.1 `[agent]` Красные тесты, `packages/dart/codelab_agent_acp/test/host_paths_server_test.dart` (fake runtime, `MemoryExecutionEnv` в путях ядра `/c/proj`, идёт на любой ОС). Сценарии:
  - «cwd Windows на Windows-хосте»;
  - «Две записи одной папки»;
  - «session/load и session/list с cwd Windows»;
  - «Отказы cwd на Windows-хосте» (в том числе `invalidSegment`) и «Отказ cwd в session/list» — с проверкой лога `acp.cwd.rejected` без пути;
  - «realpath существующего cwd не удался» — `localEnv` возвращает фейк с `PathResolver`: `stat` каталога `Ok`, `realpath` — `Err(unsupported)`; ответ `-32602` `cwd is not supported: cannot resolve real path`, `createSession` не вызван, лог с `reason: realpath`;
  - «Умолчание POSIX».

  `absolute_cwd_test.dart` (из `f24481a9`) переписать: `C:\…` принимается только с `hostPaths: HostPaths.windows`, без него — `-32602`.
- [ ] 2.2 `[agent]` Реализация 2.1:
  - `AcpServerConfig.hostPaths` (по умолчанию `HostPaths.posix`);
  - `_checkCwd` и `_sessionList` переводят `cwd` через `toCore` и дальше передают путь ядра в runtime, `localEnv`/`localListing`, `stat`/`realpath`;
  - `_isAbsolute` удалить;
  - `_checkCwd`: ошибка `realpath(cwd)` при `stat(cwd)`, который вернул каталог, — `-32602` `cwd is not supported: cannot resolve real path`, а не `stat` по `cwd` как есть и открытие сессии (D6 «Ошибка `realpath`»);
  - тексты `-32602` по D6, лог `acp.cwd.rejected`.

  Allowlist `codelab_agent_acp` не меняется, `dart:io` не появляется.
- [ ] 2.3 `[agent]` Красные тесты исходящих путей. Сценарии «Исходящие пути в форме хоста», «Файлы и команды через клиента в форме хоста», «Непредставимый путь не уходит клиенту» (в том числе `writeText` по пути с `\` в сегменте — `fs/write_text_file` не отправлен), «Непредставимый путь в проекции», а также `SessionInfo.cwd` в «Две записи одной папки». Инвентаризация: найти в `event_projection.dart`, `session_bridge.dart`, `replay.dart` и проекции расширений `_codelab/*` все поля-пути, идущие клиенту, перечислить их в этой задаче и покрыть тестом каждый вид.
- [ ] 2.4 `[agent]` Реализация 2.3:
  - `toHost` в проекции, `SessionInfo.cwd`, `AcpClientExecutionEnv` (`_absolute` от `cwd` ядра, затем `toHost`; `null` → `FileError(unsupported)`/`ExecError(spawnFailed)` без запроса);
  - лог `acp.path.unrepresentable`.

  Затем `fvm dart run melos run conformance:agent` и `protocol-conformance`.

## 3. `LocalExecutionEnv`, перевод в адаптерах, хосты (spec agent-execution-env, MODIFIED «LocalExecutionEnv пакета codelab_agent_io»; spec agent-configuration «Пути PERM-11 без пропуска»; design.md, D3, D6, D7)

- [ ] 3.1 `[agent]` Красные тесты, `packages/dart/codelab_agent_io/test/local_execution_env_test.dart` с параметром `hostPaths: HostPaths.windows` (идут на любой ОС: до диска дело не доходит или путь заведомо не существует). Сценарии:
  - «Путь хоста в методе окружения не принимается» — однозначно `Err(FileError(unsupported))`;
  - «Сегмент с обратной косой чертой не выходит за корень» — `writeText('/c/proj/a\..\..\x', …)`, `/c/proj/x.`, `/c/proj/f:s`, `/c/proj/nul.txt`;
  - «Обход PERM-11 через сегмент Windows не создаёт файл» — `/c/proj/.codelab\config.local.yaml` и `/c/proj/.codelab/config.local.yaml.`;
  - «Непредставимый путь ядра»;
  - «Конструктор принимает обе формы cwd».

  «Без обращения к диску» проверяется перехватом `dart:io` (`IOOverrides`): ни одного создания `File`/`Directory`/`Link` и запуска процесса. Тест из `ebe11690` переписать под новое правило.

  Там же, `packages/dart/codelab_agent_io/test/config/agent_config_paths_test.dart` — красные тесты выбора формы пути PERM-11 (сценарии «Каноническая форма непредставима», «Домашний каталог агента непредставим»): чистая функция «каноническая форма → лексическая → `ConfigUsageException`» с `HostPaths.windows`, таблицей на любой ОС.
- [ ] 3.2 `[agent]` Реализация 3.1:
  - `LocalExecutionEnv({required cwd, hostPaths = localHostPaths, …})`;
  - ветку `_hostAbsolute` удалить;
  - `localHostPaths` в `codelab_agent_io` (экспорт из бареля);
  - `realpath` — через `hostPaths.toCoreResolved`, отказ — `Err(FileError(unsupported, path))`;
  - в `agent_config_paths.dart` — чистая функция выбора формы пути PERM-11 (D6 «Ошибка `realpath`»): `agentConfigPathsFor` и `sessionSkillRootsFor` при отказе `toCore` канонической формы берут лексическую `toCore(File(p).absolute.path)`, при отказе обеих бросают `ConfigUsageException` с ключом источника; элемент не отбрасывается.

  Механическая миграция вызовов `toCorePath`/`toHostPath` на `HostPaths` (поведение для абсолютных путей ОС то же; отказ `toCore` — `FileError(unsupported)` или диагностика входа):
  - `agent_config_paths.dart`, `stdio_process_transport.dart`, `skill_roots.dart`, `project_files_loader.dart`;
  - `codelab_setup`: `extensions_host_paths.dart`, `agent_extensions_reader.dart`.

  Затем удалить `lib/src/env/host_path.dart`, его экспорт и `test/host_path_test.dart`: его кейсы уже есть в таблице 1.3. Существующие тесты пакетов зелёные на Linux.
- [ ] 3.3 `[agent]` Красный сквозной тест `packages/dart/codelab_embedded/test/host_paths_session_test.dart`, сценарным открывателем:
  - `cwd` — `Directory.systemTemp.createTempSync().path` как есть, в форме ОС;
  - сценарий модели — `read` и `write` относительного пути;
  - проверки: файл записан на диск, `ToolCallLocation.path` и `SessionInfo.cwd` в форме ОС, слаг журнала от пути ядра.

  На Linux тест проверяет, что POSIX не сломан. На Windows он красный до 3.4 (и, по чтению кода, до 2.2).
- [ ] 3.4 `[agent]` Реализация 3.3:
  - `EmbeddedAgentConfig.hostPaths` (по умолчанию `HostPaths.posix`, web-безопасный барель);
  - `localEmbeddedAgentOpener` и `scriptedEmbeddedAgentOpener` передают `localHostPaths`;
  - `apps/codelab_agent` `agent_host.dart` — `AcpServerConfig(hostPaths: localHostPaths)`.

  Тест хоста бинаря: сервер собран со стилем ОС процесса.
- [ ] 3.5 `[agent]` Проверки этапа 1 (`AGENTS.md` §21):
  - `fvm dart format --set-exit-if-changed` изменённых файлов;
  - `fvm dart analyze` в `codelab_agent_core`, `codelab_agent_acp`, `codelab_agent_io`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent`;
  - тесты этих пакетов;
  - `melos run` `guard`, `web-compile`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`;
  - на Windows — 3.3 и тесты пакетов из 0.2, числа записать в «Базовую линию».

## 4. Этап 2: входы адаптеров (spec agent-configuration «Пути хоста в доверии и корне проекта», «Неподдерживаемый элемент trusted_projects»; design.md, D6)

- [ ] 4.1 `[agent]` Красные тесты `ConfigLoader`:
  - на любой ОС, швом `platform: 'windows'` и несуществующими путями (`C:\work\proj` остаётся как записан, затем `toCore`): `CoreConfig.trustedProjects` содержит `/c/work/proj`; `\\server\share\proj` даёт предупреждение `config.trusted_projects.unsupported_path`; `\work` и `C:work` дают проблему `expected an absolute path` (сценарии «UNC в trusted_projects», «Путь без корня диска в trusted_projects»);
  - `config_loader_windows_test.dart` с `@TestOn('windows')` — сценарии «Доверенный проект на Windows» и «Соседний каталог не доверяется» на настоящих каталогах.
- [ ] 4.2 `[agent]` Реализация 4.1: `_withCanonicalTrust`, `_canonicalEntry` и `_canonical` (корень проекта) переводят результат `dart:io` через `HostPaths.toCore`. `isAbsoluteConfigPath` — по `HostPaths` стиля `platform` (поведение для `CODELAB_CONFIG` на POSIX прежнее). Если `trusted_projects` начнут совпадать, проверить сценарий соседнего каталога (design.md, Risks «Доверие начнёт работать»).
- [ ] 4.3 `[agent]` Красный тест `ProjectFilesLoader` со швом `hostPaths: HostPaths.windows`: `home`/`userHome` в форме хоста переводятся в путь ядра. Сценарии «Домашний каталог агента в форме хоста» и «Корни навыков и пути PERM-11 в форме ядра». `project_files_windows_home_test.dart` из `f7630a3f` перевести на шов, чтобы он шёл и на Linux.
- [ ] 4.4 `[agent]` Реализация 4.3: `_corePathOrNull` из `f7630a3f` заменить вызовом `HostPaths` из параметра конструктора (по умолчанию `localHostPaths`). Корни навыков `skills.extra_roots` — тем же путём.
- [ ] 4.5 `[agent]` Проверки этапа 2 — как 3.5 для `codelab_agent_io`, `codelab_setup`, `codelab_embedded`. Базовая линия на Windows после этапа 2: числа и оставшиеся категории в «Базовую линию». Если остались падения из-за пути на границе, они входят в change. Падения из-за допущений POSIX самих тестов в этом change не чинятся: джоб Windows в CI и их починка — отдельный будущий change (решение Q4).
- [ ] 4.6 Ручная приёмка работы агента на Windows (пользователь; не `test:e2e:app:*`, они только в `release/*`), после этапов 1–2:
  - `[desktop]` desktop со встроенным агентом: открыть проект `C:\…` и создать сессию; попросить прочитать и изменить файл — инструменты `read` и `edit` срабатывают, файл на диске изменён; список сессий после перезапуска показывает сессию этой папки;
  - `[client]` CLI: `codelab` в каталоге проекта, встроенный агент — ход с `read` и `edit`; `codelab -p` с относительным путём в промпте;
  - `[desktop]` проект на подключённом сетевом диске (`net use Z: \\server\share`, проект `Z:\proj`): ожидается `-32602` `cwd is not supported: cannot resolve real path` и сообщение об ошибке в UI, а не открытая сессия. Записать, что вернул `resolveSymbolicLinks` (лог отладки или проба `fvm dart`): UNC, `\\?\UNC\…` или `Z:\…`; если не UNC — сообщить архитектору, ожидание сценария пересматривается;
  - `[desktop]` junction наружу: в проекте `mklink /J out C:\elsewhere` — попросить прочитать и записать `out/a.txt` (модель видит пути ядра, Q3); ожидается отказ `outsideWorkspace`, файл в `C:\elsewhere` не создан. Junction внутрь проекта (`mklink /J docs C:\proj\site\docs`) — запись `docs/new.md` проходит;
  - `[desktop]` попросить записать `a\..\..\x.txt` и `nul.txt` в проекте: ожидается ошибка инструмента (`unsupported`), файлов вне проекта и устройств не затронуто.

  Код desktop и CLI здесь не меняется. Отображение путей в строке инструмента и переход к месту вызова принимаются в change `unify-client-host-paths`. До него строка инструмента может показывать абсолютный путь `C:\…` (design.md, D8), это не дефект этого change.


## 5. Клиент — вынесен в change `unify-client-host-paths`

Решение Q5 (design.md, D8). Kit, `kitAllowlist`, правило сторожа для kit и приёмка отображения путей в desktop и CLI — задачи 1.x–3.x того change. Тот change начинается после этапа 1 (разделы 1–3 этого файла). Номер раздела оставлен, чтобы ссылки на разделы 6 и 7 не сдвигались.

## 6. Документация пакетов (исполнитель — `docs-writer` по `.claude/skills/codelab-docs/SKILL.md`, проверка фактов — `architecture-reviewer`)

- [ ] 6.1 `[agent]` `packages/dart/codelab_agent_core`: `README.md`, `doc/01-overview.md` (`util/`/`env/` — `HostPaths`), `doc/02-assembly-and-hosts.md` (хост задаёт `hostPaths`).
- [ ] 6.2 `[agent]` `packages/dart/codelab_agent_io`:
  - `README.md` (строка `LocalExecutionEnv`, `localHostPaths`);
  - `doc/01-overview.md` («Пути ядра — POSIX»), `doc/02-environment-and-processes.md`, `doc/03-config-loading.md` (`trusted_projects` на Windows), `doc/07-project-files.md`, `doc/12-testing.md` (шов `hostPaths`, `@TestOn('windows')`), `doc/13-troubleshooting.md`.
- [ ] 6.3 `[agent]` `packages/dart/codelab_agent_acp`: `doc/01-structure.md` (шаг `_checkCwd`), `doc/05-extending-and-troubleshooting.md` (`cwd must be an absolute path` на Windows, новое сообщение UNC, `hostPaths`).
- [ ] 6.4 `[agent]` `packages/dart/codelab_embedded`: `README.md`/`doc/` — `EmbeddedAgentConfig.hostPaths`.
- [ ] 6.6 `[agent]` `docs/user/configuration.md` — `trusted_projects` на Windows (форма `C:\…`, UNC не поддерживается); `docs/ops/codelab-home.md` — сверить и править, только если описание путей Windows меняется.

## 7. Проверка change и архивация

- [ ] 7.1 `[agent]` `openspec validate unify-host-paths --strict` (CLI `openspec`).
- [ ] 7.2 `[agent]` Ревью: `architecture-reviewer` и `acp-safety-reviewer`. Containment (сегменты, которые Win32 читает иначе, ошибка `realpath` — отказ), PERM-11 без пропуска, отказы до IO, отсутствие пути в логах, PKG-2/PKG-3, web-безопасность.
- [ ] 7.3 `[agent]` При архивации (только по просьбе пользователя):
  - Purpose `openspec/specs/agent-acp-server/spec.md` — отклонение «`cwd` принимается только POSIX-путём» заменить отклонением «UNC и `\\?\` как `cwd` на Windows-хосте — `-32602`» (Purpose дельтой не меняется);
  - сценарий «Пути Windows после приведения» spec agent-execution-env остаётся;
  - если `align-cross-cutting-specs` или `unify-client-host-paths` архивирован раньше, дельту `specs/workspace-architecture/spec.md` переписать поверх их текста требования «Автоматический сторож границ пакетов». Сохранить только правки этого change: строку ядра с PKG-2 (`path`) и правилом `package:path/`, два сценария. Иначе архивация откатит их правки.
- [ ] 7.4 `[agent]` Напоминание при архивации (решение Q6): проверить пересечения с активными changes.
  - `add-agent-remote-exec`: его R5 (`design.md`) описывает отказ `C:\proj` и приём `/c/proj` на Windows — после этого change наоборот. Здесь R5 не правится: сообщить пользователю и исполнителю того change, если он ещё не архивирован.
  - `align-cross-cutting-specs`: дельта требования сторожа (см. 7.3).

## Базовая линия

Заполняется в 0.2, 3.5, 4.5: пакет, число падений на Windows, категории.

| Пакет | До этапа 1 | После этапа 1 | После этапа 2 | Остаток (категория) |
|---|---|---|---|---|
| `codelab_agent_io` | | | | |
| `codelab_agent_acp` (включая conformance) | | | | |
| `codelab_agent_core` | | | | |
| `codelab_embedded` | | | | |
