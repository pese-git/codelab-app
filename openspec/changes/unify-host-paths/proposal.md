## Why

На Windows desktop со встроенным агентом не создавал сессию. В ветке `feature/acp-agent-windows-absolute-cwd` исправлены три бага одного класса «путь хоста Windows доходит до кода, который ждёт путь ядра»:

1. `codelab_agent_acp/lib/src/agent_server.dart` — `_isAbsolute` принимал только `/…`, `C:\…` получал `-32602 cwd must be an absolute path` (`f24481a9`);
2. `codelab_agent_io/lib/src/env/local_execution_env.dart` — `_host` склеивал `C:\…` с `cwd` окружения как относительный путь, `cwd does not exist` (`ebe11690`);
3. `codelab_agent_io/lib/src/project/project_files_loader.dart` — `home`/`userHome` вида `C:\Users\x/.codelab` считались вне корня, `outside_root` (`f7630a3f`).

Каждая правка — латка по месту. Правило «что такое абсолютный путь Windows» теперь записано шестью регулярками и ветками: `_isAbsolute` сервера, `_hostAbsolute` `LocalExecutionEnv`, `_drive` в `host_path.dart`, `isAbsoluteConfigPath` загрузчика конфигурации, `isAbsolutePath` ядра (`codelab_agent_core/lib/src/config/key_path.dart`), два `_isAbsolutePath` в `codelab_acp_protocol` (`fs.dart`, `terminal.dart`). Они уже расходятся: `isAbsoluteConfigPath` не знает UNC, `_isAbsolute` сервера знает, а `isAbsolutePath` ядра считает абсолютными `\work` и `C:demo` и режет пути по `\` даже на POSIX. Рядом — знание формы Windows вне общего места: `topWindows` в `skill_roots.dart` и разбор разделителей в `config_link_containment.dart`.

При чтении кода (запуском не проверено) нашлись и другие места того же класса:

- ACP-сервер передаёт `cwd` в ядро как пришёл: `SessionSpec.cwd = 'C:\proj'`. Корень `BoundedEnv` тогда — `normalizePath('/', 'C:\proj')` = `/C:\proj` (один сегмент). `LocalExecutionEnv._host` переводит его в `\C:\proj`, а относительный путь инструмента — в `\C:\proj\lib\a.dart`. Похоже, файловые инструменты на Windows не работают и после трёх правок. Заголовок журнала и слаг каталога сессий тоже строятся от формы хоста: `C:\proj` и `c:/proj` попадают в разные каталоги журналов.
- Исходящие пути ACP (`ToolCallLocation.path`, `Diff.path`, пути `fs/*` и `cwd` в `terminal/create` у `AcpClientExecutionEnv`) уходят в форме ядра `/c/proj/a.dart`. Клиент на Windows не находит их внутри `cwd` сессии `C:\proj`. ACP требует абсолютные пути (`docs/protocols/acp/protocol/01-Overview.md`: «All file paths in the protocol MUST be absolute»), а `/c/proj` на Windows — путь от корня текущего диска, а не абсолютный.
- `ConfigLoader` канонизирует `trusted_projects` и корень проекта через `dart:io` и оставляет их в форме хоста. Ядро сравнивает их лексически с каноническим `cwd` сессии в форме ядра, поэтому на Windows проект, по-видимому, никогда не доверенный. Это fail-closed, но конфигурация проекта не работает.
- Тот же `ConfigLoader` раскрывает элемент `trusted_projects` (`resolveSymbolicLinksSync`) **до** проверки, что это абсолютный путь. Существующий каталог по строке `C:work` или `\work` на Windows раскрывается от текущего каталога процесса и становится доверенным, `\\?\C:\proj` — тоже, хотя UNC и устройства должны отбрасываться. На POSIX так же доверяется относительный `proj`; это было и до правок 1–3. Это fail-open (приоритет 1).
- `FileConfigSource.loadForProject` получает от рантайма путь ядра (`/c/work/proj`) и отдаёт его `dart:io` как есть. На Windows это `\c\work\proj` от корня текущего диска: проектный `.codelab/config.yaml` папки сессии читается не оттуда, и сессия теряет проектный `permissions.deny`.
- После перевода на `HostPaths` конструктор `LocalExecutionEnv` отвечает `ArgumentError` на путь, который не переводится, а хост вызывает его с `Directory.current.path`. Без отдельной проверки хоста запуск агента из UNC-каталога ронял бы процесс без диагностики.
- `toHost` всегда пишет букву диска заглавной, а клиентская проверка containment `fs/*` (`codelab_client_acp`, `resolveWithinWorkingDirectory`) сравнивает строки с учётом регистра. Клиент с `cwd` `c:\proj` отклонил бы `fs/write_text_file` с `C:\proj\a.dart`.

Правка `f24481a9` изменила наблюдаемое поведение без спецификации. Purpose `agent-acp-server` и таблица отклонений §13.15 документа ядра всё ещё говорят, что `cwd` принимается только POSIX-путём. Молча менять спецификацию под код ЗАПРЕЩЕНО (`AGENTS.md` §17), поэтому change это поведение узаконивает и уточняет.

Открытый вопрос §16.3 документа ядра («достаточно ли `toCorePath` для `cwd` из ACP и слага каталога сессий — до поддержки Windows-хоста») ждал как раз этого момента. Change его закрывает.

## What Changes

Изменение поэтапное: сначала граница, потом входы адаптеров. Массового рефакторинга нет (`AGENTS.md` §19). Точечные правки клиента (бывший этап 3) вынесены в отдельный change `unify-client-host-paths` (решение Q5); он идёт после этапа 1 этого change.

**Этап 1. Граница хоста — один модуль перевода.**
- Новый модуль `HostPaths` в `codelab_agent_core` (`lib/src/env/host_paths.dart`), чистый Dart на `package:path`. Варианты `HostPaths.posix` и `HostPaths.windows` (spec agent-execution-env, ADDED «Перевод путей хоста и ядра»):
  - `toCore(hostPath)` → `Result<String, HostPathError>`: строгая проверка и перевод в путь ядра;
  - `toHost(corePath)` → `String?`: `null`, если путь ядра на этом хосте непредставим, в том числе если его сегмент Win32 прочитал бы иначе, чем ядро (`/c/proj/a\..\..\x`, `/c/proj/x.`, `/c/proj/nul.txt`). Это fail-closed: ядро режет путь только по `/`, а Win32 считает `\` разделителем, поэтому без отказа запись нового файла вышла бы за корень сессии и обошла бы PERM-11;
  - `toCoreResolved(osPath)` — разбор результата `resolveSymbolicLinks` (префикс `\\?\` перед буквой диска снимается, UNC и тома без буквы отклоняются).
- Правила Windows таблицей. Принимаются `C:\…` и `C:/…` в любом регистре буквы и со смешанными разделителями. Отклоняются с причиной: `C:demo`, `\foo` и `/foo` (в том числе `/c/proj` из ACP — решение Q2), UNC `\\server\share`, `\\?\…`, `\\.\…` (решение Q1), пустая строка, символ `<NUL>` (U+0000), сегменты, которые Win32 понял бы иначе, чем ядро (`\` внутри сегмента, `:`, завершающие точка и пробел, зарезервированные имена устройств — `invalidSegment`).
- `HostPaths` — единственное место, где путь хоста становится путём ядра и обратно. Регулярки и ветки из правок 1–3 удаляются, `toCorePath`/`toHostPath` из `host_path.dart` тоже: их заменяет `HostPaths`.
- `codelab_agent_core` получает прямую зависимость `path` (PKG-2: `{http, meta, collection, async, crypto, path}`). `path` уже входит в транзитивное замыкание ядра (`http` → `http_parser` → `source_span` → `path`), своих зависимостей у него нет, `dart:io` он не импортирует. Сторож разрешает `package:path/` в ядре только файлу `host_paths.dart` (spec workspace-architecture, MODIFIED).
- ACP-сервер (`codelab_agent_acp`) получает стиль путей хоста полем `AcpServerConfig.hostPaths` (по умолчанию `HostPaths.posix`). Его allowlist не меняется, `dart:io` в пакете не появляется. Сервер переводит (spec agent-acp-server, ADDED «Стиль путей хоста ACP-сервера», «Входящий cwd — путь ядра», «Отказ во входящем cwd», «Исходящие пути в форме хоста», «Непредставимый исходящий путь»):
  - входящий `cwd` `session/new`, `session/load`, `session/list` → путь ядра; отказ → `-32602`;
  - исходящие пути `SessionInfo.cwd`, `ToolCallLocation.path`, `Diff.path` (в том числе в `session/request_permission` и при повторе истории), пути `fs/*` и `cwd` `terminal/create` → путь хоста. Путь под корнем сессии берёт букву диска в регистре `cwd` клиента (design.md, D14), остальные — заглавную букву `toHost`.
- Хосты проверяют свой рабочий каталог до сборки: UNC, устройство или недопустимый сегмент — код `64` бинаря и `EmbeddedAgentConfigException` встроенного агента с причиной, а не `ArgumentError` (spec agent-binary, embedded-agent; design.md, D6 «Рабочий каталог хоста»). Хост берёт стиль путей один раз и передаёт тот же экземпляр серверу, окружению и адаптерам (D7).
- Ядро, журналы, слаг, фабрики `localEnv`/`localListing` и методы `ExecutionEnv` получают только пути ядра. `LocalExecutionEnv` больше не принимает путь хоста в методах. Конструктор принимает `cwd` хоста или ядра, а непредставимый путь даёт `FileError(unsupported)` до обращения к диску (spec agent-execution-env, MODIFIED «LocalExecutionEnv пакета codelab_agent_io»).
- Ошибка `realpath` существующего пути больше не заменяется лексическим путём: `BoundedEnv` отклоняет такую цель `outsideWorkspace`, ACP-сервер — такой `cwd` (`-32602`), а пути PERM-11 при отказе канонической формы остаются в лексической (spec agent-execution-env, MODIFIED «Граница рабочей папки BoundedEnv»; spec agent-acp-server «Отказ во входящем cwd»; spec agent-configuration «Пути PERM-11 без пропуска»; design.md, D6 «Ошибка `realpath`»). Иначе после перевода UNC в `unsupported` junction на UNC внутри корня прошёл бы проверку лексически.
- Хосты задают стиль явно: `apps/codelab_agent` и `codelab_embedded` (`io.dart` и `testing.dart`) берут `localHostPaths` из `codelab_agent_io` (`io.Platform.isWindows`).

**Этап 2. Входы адаптеров `codelab_agent_io` и `codelab_setup`.** `$CODELAB_HOME` и `HOME` в `ProjectFilesLoader`, корни навыков, `trusted_projects` и корень проекта `ConfigLoader`, пути PERM-11 (`agentConfigPathsFor`), `cwd` stdio-сервера MCP, пути расширений `codelab_setup` — только через `HostPaths` (spec agent-configuration, ADDED «Пути хоста в доверии и корне проекта»). Кроме того:
- элемент `trusted_projects` проверяется `toCore` **до** обращения к диску, потом раскрывается и переводится `toCoreResolved` (spec agent-configuration «Неподдерживаемый элемент trusted_projects»; design.md, D6 «Доверие: порядок перевода»);
- `isAbsolutePath` ядра сужается до путей ядра `/…`, `pathComponents` режет только по `/` (design.md, D6 «Абсолютный путь внутри ядра»);
- `FileConfigSource.loadForProject` переводит путь ядра `toHost` до чтения файлов, непредставимый путь — отказ сессии (spec agent-configuration «Корень загрузки конфигурации в форме хоста»);
- `isAbsoluteConfigPath` — по стилю хоста: на POSIX `C:\…` больше не абсолютный (spec agent-configuration «Абсолютный путь файла конфигурации по стилю хоста»);
- `topWindows` в `skill_roots.dart` заменяется правилом `HostPaths`; `config_link_containment.dart` остаётся на путях хоста с обоснованием, но цель ссылки UNC или устройства отклоняется (design.md, D6 «Пути хоста, которые остаются вне `HostPaths`»).

**Клиент — в change `unify-client-host-paths`.** `relativeToRoot` и деталь строки инструмента в `codelab_client_core`, зависимость `path` и allowlist kit, а также ручная приёмка отображения путей в desktop и CLI. Этот change клиента не меняет. Ручная приёмка того, что встроенный агент на Windows работает (сессия, `read`, `edit`, список сессий), остаётся здесь (задача 4.12).

**Ядро остаётся POSIX-only.** `normalizePath`/`isInside`/`relativeTo` на `p.posix` не переводятся: выгода мала, а риск в примитиве containment есть (design.md, D5). Вместо этого добавляется дифференциальный тест против `p.posix.normalize`.

**Тесты.** Одна таблица кейсов `host_paths_cases.dart` — чистые функции, идёт на Linux и на Windows. Тесты сервера с `HostPaths.windows` тоже идут на Linux (fake runtime и `MemoryExecutionEnv` в путях ядра). Сквозной тест сессии во временном каталоге (`codelab_embedded`, сценарный открыватель) на Linux проверяет POSIX, на Windows — всю цепочку.

## Не входит

- **Пути, которые видит модель.** Промпт и результаты инструментов показывают путь ядра (`/c/proj`), инструменты принимают пути ядра, а оболочка на Windows остаётся `cmd.exe`. Это временно принято (решение Q3). Пути хоста для модели, перевод аргументов инструментов `C:\…` и вопрос оболочки — отдельный будущий change.
- **Оболочка и процессы Windows**: `cmd.exe` против `/bin/sh`, `taskkill`, `terminal/create` с `/bin/sh` для клиента на Windows. К путям это не относится.
- **Поддержка UNC и `\\?\`** — в change они отклоняются (решение Q1), поддержка — отдельный будущий change. Это касается и проекта на подключённом сетевом диске (`Z:\proj`): `realpath` разрешает его в UNC, и сессия получает `-32602` (design.md, Risks).
- **Клиент** (`codelab_client_core`, allowlist kit, отображение путей в desktop и CLI) — change `unify-client-host-paths` (решение Q5).
- **Сравнение без учёта регистра** сегментов кроме буквы диска и **короткие имена 8.3** (`PROGRA~1`): `HostPaths` их не распознаёт; существующий путь раскрывает `realpath` (`BoundedEnv`, PERM-11), как и сейчас.
- **Поддержка** зарезервированных имён устройств (`CON`, `nul.txt`) и альтернативных потоков NTFS (`f:s`): такие сегменты не поддерживаются, а отклоняются в обе стороны — `toCore` даёт `invalidSegment`, `toHost` — `null` (design.md, D3).
- **Агент и клиент на разных ОС** (`serve --ws` на Linux, клиент на Windows): `cwd` проверяется по ОС агента, путь `C:\…` на POSIX-хосте — `-32602`, как до `f24481a9`.
- **`codelab_acp_protocol`**: `_isAbsolutePath` в `fs.dart` и `terminal.dart` проверяет запросы агента к клиенту на уровне протокола, не зная ОС. Это другая граница, и она не меняется.
- **Джоб Windows в CI** (spec testing-quality, «Непрерывная интеграция») — отдельный будущий change (решение Q4).
- **Починка тестов, которые падают на Windows из-за собственных допущений POSIX** (`'$dir/x'`, `/tmp`, `sh -c`) — отдельный будущий change (решение Q4). Этот change только снимает базовую линию до и после и называет оставшиеся категории (design.md, D9).
- **Массовая замена** `split('/')`, `startsWith('/')`, `lastIndexOf('/')`. Многие из них — не пути ФС (slash-команды, id моделей) или пути kit, которые по контракту POSIX и относительны (`normalizeRelativePath`).

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-execution-env` — ADDED «Перевод путей хоста и ядра», «Путь хоста Windows в путь ядра», «Путь хоста POSIX в путь ядра», «Путь ядра в путь хоста»; MODIFIED «Граница рабочей папки BoundedEnv»: ошибка `realpath` существующего префикса — `outsideWorkspace`, а не лексическая проверка; MODIFIED «LocalExecutionEnv пакета codelab_agent_io»: методы принимают только пути ядра, непредставимый путь (в том числе с недопустимым сегментом) даёт `unsupported`, `realpath` — через `toCoreResolved`, `toCorePath`/`toHostPath` заменены `HostPaths`.
- `agent-acp-server` — ADDED «Стиль путей хоста ACP-сервера», «Входящий cwd — путь ядра», «Отказ во входящем cwd», «Исходящие пути в форме хоста» (с буквой диска корня сессии, D14), «Непредставимый исходящий путь». Purpose правится при архивации (задача 7.4): известное отклонение «`cwd` принимается только POSIX-путём» заменяется отклонением «UNC-`cwd` на Windows — `-32602`».
- `agent-configuration` — ADDED «Пути хоста в доверии и корне проекта», «Пути PERM-11 без пропуска», «Неподдерживаемый элемент trusted_projects» (порядок шагов), «Корень загрузки конфигурации в форме хоста», «Абсолютный путь файла конфигурации по стилю хоста».
- `agent-binary` — ADDED «Рабочий каталог бинаря вне модели путей».
- `agent-project-context` — MODIFIED «Граница чтения файлов проекта»: сценарий «Висячая ссылка в корне» — `outside_root` вместо молчания (следствие D6 «Ошибка `realpath`»).
- `embedded-agent` — ADDED «Папка запуска встроенного агента вне модели путей».
- `workspace-architecture` — MODIFIED «Автоматический сторож границ пакетов»: `path` в PKG-2, `package:path/` в ядре — только в `host_paths.dart`. Allowlist kit меняет change `unify-client-host-paths`.

## Impact

- **Пакеты:**
  - `codelab_agent_core` — новый модуль, зависимость `path`, экспорт `HostPaths`; `BoundedEnv` (`_Guard._resolve`: ошибка `realpath` — отказ); `key_path.dart` (`isAbsolutePath` — только `/…`, `pathComponents` — только `/`);
  - `codelab_agent_acp` — `AcpServerConfig.hostPaths`, перевод на границе, `_checkCwd` (ошибка `realpath` существующего `cwd` — `-32602`, `request_id` в логе), буква диска корня сессии (D14), `AcpClientExecutionEnv`, шлюз разрешений и повтор истории;
  - `codelab_agent_io` — `LocalExecutionEnv`, `localHostPaths`, пути PERM-11 без пропуска (`agent_config_paths.dart`), порядок доверия и форма `cwd` в `ConfigLoader`/`FileConfigSource`, `isAbsoluteConfigPath`, `skill_roots.dart`, цель ссылки в `config_link_containment.dart`, адаптеры этапа 2; `host_path.dart` и экспорт `toCorePath`/`toHostPath` удаляются;
  - `codelab_setup` — пути расширений;
  - `codelab_embedded` — `EmbeddedAgentConfig.hostPaths`, открыватели, проверка папки запуска;
  - `apps/codelab_agent` — хост: один экземпляр стиля, проверка рабочего каталога (код `64`);
  - `codelab_architecture_tests` — allowlist ядра и правило импорта `package:path/` в ядре.
- **Направление зависимостей не меняется.** Новых пакетов нет. `codelab_agent_acp` по-прежнему без `dart:io` и без новых зависимостей. Граф в `README.md` не меняется: `path` — внешний пакет, на графе пакетов монорепо его нет.
- **Публичный API.** Удаляются `toCorePath`/`toHostPath` из бареля `codelab_agent_io`: потребители — только `codelab_agent_io` и `codelab_setup`, оба в change. Добавляются `HostPaths`, `HostPathError`, `HostPathRejection` (ядро), `AcpServerConfig.hostPaths`, `EmbeddedAgentConfig.hostPaths`, `localHostPaths`.
- **Поведение и протокол.** ACP-методы, поля и состояния не меняются. Меняются:
  - какие `cwd` принимает агент на Windows-хосте: `C:\…` — да, `/c/…` — нет;
  - сообщения `-32602` для UNC и устройств, недопустимого сегмента и неразрешимого `realpath` существующего `cwd`;
  - ошибка `realpath` существующего пути — отказ (`outsideWorkspace`, `-32602`), а не лексическая проверка;
  - как следствие, висячая ссылка внутри корня отклоняется `outsideWorkspace` для любой операции; висячий `AGENTS.md`/`CLAUDE.md` даёт предупреждение `outside_root` вместо молчания (design.md, D6 «Ошибка `realpath`»);
  - форма исходящих путей на Windows-хосте, в том числе регистр буквы диска (D14);
  - запуск хоста из UNC-каталога — код `64` или `EmbeddedAgentConfigException`.
  На POSIX-хосте поведение прежнее, кроме трёх сужений fail-closed: относительный элемент `trusted_projects` существующего каталога — проблема `expected an absolute path` (раньше он раскрывался от текущего каталога и доверялся); `CODELAB_CONFIG=C:\x.yaml` — код `64`; `samePath` больше не считает `/x/a\b` и `/x/a/b` одним путём.
- **Данные.** Журналы, созданные сборками этой ветки на Windows, лежат в слаге от формы хоста и с заголовком `cwd` в форме хоста. До `f24481a9` сессию на Windows создать было нельзя, выпущенных журналов такого вида нет, поэтому миграции нет (design.md, D6).
- **Активный change `add-agent-remote-exec`.** Его R5 опирается на «сервер на Windows принимает `cwd` только формой ядра `/c/proj`». После этого change форма хоста `C:\proj` принимается, а `/c/proj` отклоняется. Корни `--workspace-root` там уже приводятся `toCorePath`, после переименования — `HostPaths.toCore`. Текст R5 здесь не правится, его обновит исполнитель того change (решение Q6). При архивации пересечение проверяется задачей 7.5.
- **Активный change `align-cross-cutting-specs`** тоже меняет требование «Автоматический сторож границ пакетов» (spec workspace-architecture). Тот change, что архивируется вторым, переносит дельту поверх текста первого (задачи 7.4, 7.5). То же требование меняет и `unify-client-host-paths`.
- **Документы** (задачи 0.x): `docs/architecture/proposals/agent-core/04-execution-env.md` §4.3–§4.4, `13-acp-adapter.md` §13.4, §13.5, §13.15, `16-non-mvp-and-open-questions.md` §16.2–§16.3, `01-layers-and-packages.md` §1.2 и §1.5 (PKG-2), `docs/architecture/platform-integration.md` §11, §45, `packages/dart/codelab_agent_core/AGENTS.md` (PKG-2), `packages/dart/codelab_agent_io/AGENTS.md`, README и `doc/` затронутых пакетов (`docs-writer`).
