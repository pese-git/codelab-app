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

### Requirement: Неподдерживаемый элемент trusted_projects
Элемент `trusted_projects`, который `HostPaths.toCore` отклоняет, НЕ SHALL делать проект доверенным. Путь от корня текущего диска или от текущего каталога диска SHALL давать проблему `expected an absolute path` с ключом `trusted_projects[i]`. UNC и `\\?\` SHALL отбрасываться с предупреждением `config.trusted_projects.unsupported_path`, и конфигурация из-за этого НЕ SHALL становиться невалидной.

#### Scenario: UNC в trusted_projects
- **WHEN** на Windows `trusted_projects` содержит `\\server\share\proj` или `\\?\C:\proj`
- **THEN** загрузка валидна, есть предупреждение `config.trusted_projects.unsupported_path` с текстом `ignored: UNC and device paths are not supported`, и ни один проект по этому элементу не доверенный

#### Scenario: Путь без корня диска в trusted_projects
- **WHEN** на Windows `trusted_projects` содержит `\work` или `C:work`
- **THEN** загрузка даёт проблему `expected an absolute path` с ключом `trusted_projects[0]`, как для относительного пути, и проект по этому элементу не доверенный
