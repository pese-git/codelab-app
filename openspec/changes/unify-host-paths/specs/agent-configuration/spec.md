## ADDED Requirements

### Requirement: Пути хоста в доверии и корне проекта
Адаптеры `codelab_agent_io` и моста `codelab_setup` SHALL переводить пути хоста в пути ядра только через `HostPaths` (capability agent-execution-env, «Перевод путей хоста и ядра»; design.md change `unify-host-paths`, D6), а обратно для `dart:io` — через `HostPaths.toHost`. Это касается канонических `trusted_projects`, канонического корня проекта, `home` и `userHome` загрузчика файлов проекта, корней навыков и путей PERM-11; ядро SHALL сравнивать их с каноническим `cwd` сессии в путях ядра.

#### Scenario: Доверенный проект на Windows
- **WHEN** на Windows `config.yaml` содержит `trusted_projects: ['C:\work\proj']`, каталог существует, а сессия открывается с `cwd` `C:\work\proj`
- **THEN** `CoreConfig.trustedProjects` содержит `/c/work/proj`, проект доверенный, и `.codelab/config.yaml` проекта применяется (`config_loader_windows_test.dart`, `@TestOn('windows')`)

#### Scenario: Соседний каталог не доверяется
- **WHEN** на Windows `trusted_projects` содержит `C:\work\proj`, а сессия открывается с `cwd` `C:\work\proj_evil`
- **THEN** проект недоверенный, проектные слои подчиняются правилам доверия §15.3

#### Scenario: Домашний каталог агента в форме хоста
- **WHEN** загрузчик файлов проекта на Windows получает `home` `C:\Users\x\.codelab` и `userHome` `C:\Users\x`, а в `C:\Users\x\.codelab\prompts\review.md` есть шаблон
- **THEN** шаблон загружен без диагностики `outside_root` (`project_files_windows_home_test.dart`)

#### Scenario: Корни навыков и пути PERM-11 в форме ядра
- **WHEN** на Windows `$CODELAB_HOME` — `C:\Users\x\.codelab`, а `skills.extra_roots` содержит `C:\skills`
- **THEN** корни навыков — `/c/Users/x/.codelab/skills` и `/c/skills`, а `agentConfigPathsFor` даёт пути `/c/Users/x/.codelab/…`

### Requirement: Пути PERM-11 без пропуска
Пути конфигурации агента для политики разрешений (`agentConfigPathsFor`, `sessionSkillRootsFor`) SHALL переводиться в пути ядра fail-closed (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»): если `HostPaths.toCore` отклоняет каноническую форму пути (`realpath` по самому глубокому существующему предку дал, например, UNC), в список SHALL попадать лексическая форма — `toCore` от абсолютного пути без разбора ссылок; элемент НЕ SHALL отбрасываться. Если `toCore` отклоняет и лексическую форму (`$CODELAB_HOME`, `HOME`/`USERPROFILE` или абсолютный корень навыков — UNC или путь с недопустимым сегментом), сборка хоста SHALL завершаться `ConfigUsageException` с ключом источника, а НЕ SHALL продолжаться без защиты этого пути. `AgentConfigScope.canonicalForm` в ядре SHALL сохранять лексическую форму защищаемого пути рядом с канонической и при `Err` от `realpath` (поведение закрепляется, код не меняется).

#### Scenario: Каноническая форма непредставима
- **WHEN** на Windows `$CODELAB_HOME` — `C:\Users\x\.codelab`, а каталог `C:\Users\x\.codelab\skills` — junction, `resolveSymbolicLinks` которого даёт `\\server\share\skills`
- **THEN** `agentConfigPathsFor` содержит `/c/Users/x/.codelab/skills` (лексическая форма), элемент не пропущен, исключения нет (`agent_config_paths_test.dart`: выбор формы «каноническая → лексическая → `ConfigUsageException`» — чистая функция с `HostPaths.windows`, таблица идёт на любой ОС; настоящий junction — ручная приёмка, задача 4.12)

#### Scenario: Домашний каталог агента непредставим
- **WHEN** выбор формы пути PERM-11 с `HostPaths.windows` получает для `CODELAB_HOME` каноническую и лексическую формы `\\server\share\.codelab`
- **THEN** результат — `ConfigUsageException` с ключом `CODELAB_HOME`, и `agentConfigPathsFor` её пробрасывает: хост не собирается, защита конфигурации не пропускается молча

#### Scenario: Лексическая форма PERM-11 при ошибке realpath
- **WHEN** `AgentConfigScope.resolve` получает защищаемый путь `/c/proj/.codelab/config.local.yaml` и фейковый `PathResolver`, у которого `realpath` любого пути даёт `Err(FileError(unsupported))`
- **THEN** область защищает `/c/proj/.codelab/config.local.yaml` и его предков, в том числе `/c/proj/.codelab` и `/c/proj`; запись по этому пути остаётся вызовом PERM-11 (вопрос человеку, в `autopilot` — отказ), как без ошибки (`agent_config_paths_test.dart` ядра, характеризационный)

### Requirement: Неподдерживаемый элемент trusted_projects
Элемент `trusted_projects`, который `HostPaths.toCore` отклоняет, НЕ SHALL делать проект доверенным. Загрузчик (`ConfigLoader`) SHALL обрабатывать каждый строковый элемент глобального слоя в таком порядке (design.md change `unify-host-paths`, D6 «Доверие: порядок перевода»):
1. раскрыть `~` и `~/…`;
2. перевести строку шага 1 `HostPaths.toCore` — до любого обращения к файловой системе;
3. только если шаг 2 дал `Ok`, раскрыть ссылки исходной строки шага 1 (`resolveSymbolicLinks`); несуществующий путь остаётся путём ядра шага 2;
4. перевести результат шага 3 `HostPaths.toCoreResolved`.

Отказ шага 2 с причиной `unc`, `device` или `invalidSegment` (capability agent-execution-env, «Путь хоста Windows в путь ядра») SHALL отбрасывать элемент с предупреждением `config.trusted_projects.unsupported_path` (текст `ignored: UNC and device paths are not supported` или `ignored: invalid Windows path segment`), и конфигурация из-за этого НЕ SHALL становиться невалидной. Любой другой отказ шага 2 (путь от корня текущего диска, от текущего каталога диска, относительный, пустой) SHALL давать проблему `expected an absolute path` с ключом `trusted_projects[i]`. В обоих случаях загрузчик НЕ SHALL обращаться к файловой системе по этому элементу: существующий каталог, до которого строка дошла бы от текущего каталога процесса или текущего диска, доверенным не становится. Отказ шага 4 SHALL отбрасывать элемент с тем же предупреждением `config.trusted_projects.unsupported_path` (fail-closed). Отклонённый элемент НЕ SHALL попадать в `CoreConfig.trustedProjects`.

#### Scenario: UNC в trusted_projects
- **WHEN** на Windows `trusted_projects` содержит `\\server\share\proj` или `\\?\C:\proj`
- **THEN** загрузка валидна, есть предупреждение `config.trusted_projects.unsupported_path` с текстом `ignored: UNC and device paths are not supported`, и ни один проект по этому элементу не доверенный

#### Scenario: Путь без корня диска в trusted_projects
- **WHEN** на Windows `trusted_projects` содержит `\work` или `C:work`
- **THEN** загрузка даёт проблему `expected an absolute path` с ключом `trusted_projects[0]`, как для относительного пути, и проект по этому элементу не доверенный

#### Scenario: Существующий каталог от текущего диска не доверяется
- **WHEN** на Windows `trusted_projects` содержит `C:work` и `\work`, текущий каталог процесса — `C:\cur`, а каталоги `C:\cur\work` и `C:\work` существуют
- **THEN** загрузка даёт проблемы `expected an absolute path` с ключами `trusted_projects[0]` и `trusted_projects[1]`, ссылки этих элементов не раскрываются, и сессии с `cwd` `C:\cur\work` и `C:\work` недоверенные (порядок шагов — `canonicalTrustedEntry` с `HostPaths.windows` и фейковым `resolve`, который записывает вызовы: вызовов нет, тест идёт на Linux; настоящие каталоги — `config_loader_windows_test.dart`, `@TestOn('windows')`)

#### Scenario: Префикс устройства существующего каталога не доверяется
- **WHEN** на Windows `trusted_projects` содержит `\\?\C:\proj`, а каталог `C:\proj` существует
- **THEN** элемент отброшен с `config.trusted_projects.unsupported_path` до раскрытия ссылок, `CoreConfig.trustedProjects` не содержит `/c/proj`, и сессия с `cwd` `C:\proj` недоверенная (фейковый `resolve` не вызван — Linux; настоящий каталог — `config_loader_windows_test.dart`)

#### Scenario: Относительный путь существующего каталога на POSIX
- **WHEN** на POSIX `trusted_projects` содержит `proj`, а каталог `proj` существует в текущем каталоге процесса
- **THEN** загрузка даёт проблему `expected an absolute path` с ключом `trusted_projects[0]`, каталог не раскрывается и доверенным не становится (`config_loader_test.dart`, настоящий каталог, Linux)

#### Scenario: Ссылка доверенного проекта ведёт на UNC
- **WHEN** на Windows `trusted_projects` содержит `C:\proj`, а `resolveSymbolicLinks` этого каталога возвращает `\\server\share\proj`
- **THEN** элемент отброшен с `config.trusted_projects.unsupported_path`, `CoreConfig.trustedProjects` не содержит ни `/c/proj`, ни пути UNC (`canonicalTrustedEntry` с фейковым `resolve`, Linux)

### Requirement: Корень загрузки конфигурации в форме хоста
`ConfigLoader.load(cwd:)` SHALL принимать путь хоста. `FileConfigSource.load()` SHALL передавать ему `cwd` хоста, с которым источник создан. `FileConfigSource.loadForProject(canonicalCwd)` получает от рантайма путь ядра и SHALL переводить его `HostPaths.toHost` до вызова загрузчика; если `toHost` возвращает `null`, загрузчик НЕ SHALL вызываться, а результат SHALL содержать проблему `the project folder is not representable on this host` без пути, чтобы рантайм отказал сессии (`ProjectConfigException`), а не открыл её без проектного слоя. Корень проекта, который загрузчик передаёт ядру (`projectRoot`), SHALL быть путём ядра: результат `resolveSymbolicLinks` переводится `toCoreResolved`, лексический откат — `toCore`; отказ SHALL давать проблему загрузки, а не корень в форме хоста (design.md change `unify-host-paths`, D6 «Форма `cwd` загрузчика конфигурации»).

#### Scenario: Проектный слой папки сессии на Windows
- **WHEN** `FileConfigSource` с `hostPaths: HostPaths.windows` получает `loadForProject('/c/work/proj')`
- **THEN** загрузчик вызывается с `cwd` `C:\work\proj` и читает `C:\work\proj\.codelab\config.yaml` (`file_config_source_test.dart` с фейковым `ConfigLoader`, который записывает `cwd`, — Linux; чтение настоящего файла — `@TestOn('windows')`)

#### Scenario: Непредставимая папка сессии
- **WHEN** `FileConfigSource` с `hostPaths: HostPaths.windows` получает `loadForProject('/server/share/proj')`
- **THEN** загрузчик не вызывается, результат без `config` и с проблемой `the project folder is not representable on this host`, а рантайм отказывает сессии `ProjectConfigException`, а не открывает её без проектного `permissions.deny`

### Requirement: Абсолютный путь файла конфигурации по стилю хоста
Абсолютность путей `CODELAB_CONFIG`, `--config`, `codelabHome` писателя конфигурации и списка наблюдаемых файлов SHALL определяться одной функцией `isAbsoluteConfigPath` по `HostPaths` хоста: путь абсолютный, если `toCore` даёт `Ok` (design.md change `unify-host-paths`, D6 «`isAbsoluteConfigPath`»). На Windows `C:\…` и `C:/…` SHALL оставаться абсолютными, на POSIX — только `/…`. Цель символической ссылки проектного слоя, которую `toCore` отклоняет как UNC, устройство или путь с недопустимым сегментом, SHALL отклонять слой (`ConfigLinkException`, проблема загрузки или ошибка записи), а НЕ SHALL приклеиваться к пройденному пути как относительная (design.md change `unify-host-paths`, D6 «Пути хоста, которые остаются вне `HostPaths`»).

#### Scenario: Путь Windows в CODELAB_CONFIG на POSIX
- **WHEN** на POSIX `CODELAB_CONFIG` равен `C:\x.yaml`, и запускается `codelab-agent serve`
- **THEN** код `64`, stderr содержит `CODELAB_CONFIG must be an absolute path`, файл `C:\x.yaml` в текущем каталоге не читается

#### Scenario: Путь Windows в CODELAB_CONFIG на Windows
- **WHEN** `isAbsoluteConfigPath` с `HostPaths.windows` получает `C:\cfg\a.yaml`, `C:/cfg/a.yaml`, `\\server\share\a.yaml` и `C:\cfg\nul.yaml`
- **THEN** первые два — абсолютные, последние два — нет (`config_loader_test.dart`, Linux)

#### Scenario: Ссылка проектного слоя на UNC
- **WHEN** на Windows `C:\proj\.codelab\config.yaml` — символическая ссылка с целью `\\server\share\config.yaml`, и загрузчик или писатель разрешает этот слой
- **THEN** слой отклонён `ConfigLinkException` (у загрузчика — проблема с путём слоя, без цели ссылки), а цель не читается и не пишется (`config_link_containment_test.dart`, `@TestOn('windows')`: символические ссылки нужны настоящие)
