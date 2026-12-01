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
- **THEN** `agentConfigPathsFor` содержит `/c/Users/x/.codelab/skills` (лексическая форма), элемент не пропущен, исключения нет (`agent_config_paths_test.dart`: выбор формы «каноническая → лексическая → `ConfigUsageException`» — чистая функция с `HostPaths.windows`, таблица идёт на любой ОС; настоящий junction — ручная приёмка, задача 4.6)

#### Scenario: Домашний каталог агента непредставим
- **WHEN** выбор формы пути PERM-11 с `HostPaths.windows` получает для `CODELAB_HOME` каноническую и лексическую формы `\\server\share\.codelab`
- **THEN** результат — `ConfigUsageException` с ключом `CODELAB_HOME`, и `agentConfigPathsFor` её пробрасывает: хост не собирается, защита конфигурации не пропускается молча

#### Scenario: Лексическая форма PERM-11 при ошибке realpath
- **WHEN** `AgentConfigScope.resolve` получает защищаемый путь `/c/proj/.codelab/config.local.yaml` и фейковый `PathResolver`, у которого `realpath` любого пути даёт `Err(FileError(unsupported))`
- **THEN** область защищает `/c/proj/.codelab/config.local.yaml` и его предков, в том числе `/c/proj/.codelab` и `/c/proj`; запись по этому пути остаётся вызовом PERM-11 (вопрос человеку, в `autopilot` — отказ), как без ошибки (`agent_config_paths_test.dart` ядра, характеризационный)

### Requirement: Неподдерживаемый элемент trusted_projects
Элемент `trusted_projects`, который `HostPaths.toCore` отклоняет, НЕ SHALL делать проект доверенным. Путь от корня текущего диска или от текущего каталога диска SHALL давать проблему `expected an absolute path` с ключом `trusted_projects[i]`. UNC, `\\?\` и элемент с недопустимым сегментом (`invalidSegment`, capability agent-execution-env, «Путь хоста Windows в путь ядра») SHALL отбрасываться с предупреждением `config.trusted_projects.unsupported_path` (текст `ignored: UNC and device paths are not supported` или `ignored: invalid Windows path segment`), и конфигурация из-за этого НЕ SHALL становиться невалидной.

#### Scenario: UNC в trusted_projects
- **WHEN** на Windows `trusted_projects` содержит `\\server\share\proj` или `\\?\C:\proj`
- **THEN** загрузка валидна, есть предупреждение `config.trusted_projects.unsupported_path` с текстом `ignored: UNC and device paths are not supported`, и ни один проект по этому элементу не доверенный

#### Scenario: Путь без корня диска в trusted_projects
- **WHEN** на Windows `trusted_projects` содержит `\work` или `C:work`
- **THEN** загрузка даёт проблему `expected an absolute path` с ключом `trusted_projects[0]`, как для относительного пути, и проект по этому элементу не доверенный
