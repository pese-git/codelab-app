## ADDED Requirements

### Requirement: Пути хоста в доверии и корне проекта
Адаптеры `codelab_agent_io` и моста `codelab_setup` SHALL переводить пути хоста в пути ядра только через `HostPaths` (capability agent-execution-env, «Перевод путей хоста и ядра»; design.md change `unify-host-paths`, D6), а обратно для `dart:io` — через `HostPaths.toHost`. Это касается канонических `trusted_projects`, канонического корня проекта, `home` и `userHome` загрузчика файлов проекта, вида и пути корней навыков (`skill_root_entry.dart` ядра получает вариант `HostPaths` от вызывающего) и путей PERM-11; ядро SHALL сравнивать их с каноническим `cwd` сессии в путях ядра.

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
Пути конфигурации агента для политики разрешений (`agentConfigPathsFor`, `sessionSkillRootsFor`) SHALL переводиться в пути ядра fail-closed (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»). Каноническая форма (результат `resolveSymbolicLinks` по самому глубокому существующему предку, на Windows возможно с префиксом `\\?\`) SHALL переводиться `HostPaths.toCoreResolved`, лексическая (абсолютный путь без разбора ссылок) — `HostPaths.toCore`. Если отклонена каноническая форма (например, `realpath` дал UNC), в список SHALL попадать лексическая; элемент НЕ SHALL отбрасываться. Если отклонена и лексическая форма (`$CODELAB_HOME`, `HOME`/`USERPROFILE` или абсолютный корень навыков — UNC или путь с недопустимым сегментом), сборка хоста SHALL завершаться `ConfigUsageException` с ключом источника, а НЕ SHALL продолжаться без защиты этого пути. Бинарь `codelab-agent` SHALL сообщать это исключение как ошибку использования (код `64`, лог `serve.usage`), а открыватель встроенного агента — как `EmbeddedAgentConfigException` с проблемой источника, до создания ресурсов агента; текст НЕ SHALL содержать путь (design.md, D6 «Ошибка пути PERM-11 у хоста»).

Корни навыков сессии, которые загрузчик файлов проекта считает при открытии сессии (`sessionRoots`), НЕ SHALL терять защиту из-за одного непредставимого элемента: элемент, у которого отклонены обе формы, SHALL попадать в список как есть с диагностикой `unresolved_root` уровня `warning`, а остальные корни сессии SHALL сохраняться; загрузчик НЕ SHALL бросать исключение, из-за которого рантайм открыл бы сессию без корней навыков сессии (design.md, D6 «Ошибка `realpath`»). `AgentConfigScope.canonicalForm` в ядре SHALL сохранять лексическую форму защищаемого пути рядом с канонической и при `Err` от `realpath` (поведение закрепляется, код не меняется).

#### Scenario: Каноническая форма непредставима
- **WHEN** на Windows `$CODELAB_HOME` — `C:\Users\x\.codelab`, а каталог `C:\Users\x\.codelab\skills` — junction, `resolveSymbolicLinks` которого даёт `\\server\share\skills`
- **THEN** `agentConfigPathsFor` содержит `/c/Users/x/.codelab/skills` (лексическая форма), элемент не пропущен, исключения нет (`agent_config_paths_test.dart`: выбор формы «каноническая → лексическая → `ConfigUsageException`» — чистая функция с `HostPaths.windows`, таблица идёт на любой ОС; настоящий junction — ручная приёмка, задача 4.12)

#### Scenario: Домашний каталог агента непредставим
- **WHEN** выбор формы пути PERM-11 с `HostPaths.windows` получает для `CODELAB_HOME` каноническую и лексическую формы `\\server\share\.codelab`
- **THEN** результат — `ConfigUsageException` с ключом `CODELAB_HOME`, и `agentConfigPathsFor` её пробрасывает: хост не собирается, защита конфигурации не пропускается молча

#### Scenario: Каноническая форма с префиксом устройства
- **WHEN** выбор формы пути PERM-11 с `HostPaths.windows` получает каноническую форму `\\?\C:\Users\x\.codelab\config.yaml` и лексическую `C:\Users\x\.codelab\config.yaml`
- **THEN** результат — `/c/Users/x/.codelab/config.yaml` из канонической формы (`toCoreResolved` снимает `\\?\`), а не откат к лексической из-за отказа `device` (`agent_config_paths_test.dart`, идёт на любой ОС)

#### Scenario: Непредставимый путь PERM-11 у бинаря
- **WHEN** `AgentHost.build` с `HostPaths.windows` получает конфигурацию, у которой `agentConfigPathsFor` бросает `ConfigUsageException` (например, `skills.extra_roots` содержит `C:\skills\nul`)
- **THEN** сборка завершается `UsageError` с текстом исключения, `codelab-agent serve` выходит с кодом `64` и логом `serve.usage`, а не `serve.failed`; путь в тексте не повторяется

#### Scenario: Непредставимый путь PERM-11 у встроенного агента
- **WHEN** `localEmbeddedAgentOpener` с `HostPaths.windows` открывает агента с той же конфигурацией
- **THEN** открытие завершается `EmbeddedAgentConfigException` с проблемой источника `skills.extra_roots`, а не сырым `ConfigUsageException`; HTTP-клиент, журналы и источник конфигурации к этому моменту не созданы

#### Scenario: Непредставимый корень навыков сессии
- **WHEN** загрузчик файлов проекта с `HostPaths.windows` считает корни навыков сессии `/c/proj`, а `skills.extra_roots` папки содержит `C:\skills\nul` (абсолютный элемент с недопустимым сегментом; после «Вида элемента skills.extra_roots по стилю хоста» — так же `\\server\share\skills`)
- **THEN** `SkillFiles.sessionRoots` содержит `/c/proj/.codelab/skills`, `/c/proj/.agents/skills` и элемент `C:\skills\nul` как есть, есть диагностика `unresolved_root` уровня `warning`, исключения нет, и политика сессии защищает корни проекта (`project_files_loader_test.dart` или тест `sessionRoots`, идёт на любой ОС)

### Requirement: Вид элемента skills.extra_roots по стилю хоста
Вид элемента `skills.extra_roots` (абсолютный, `~`/`~/…`, относительный) SHALL определяться по `HostPaths` хоста, а не регулярным выражением (design.md change `unify-host-paths`, D6 «Вид корня навыков»): элемент абсолютный, если `HostPaths.toCore` даёт `Ok` или отказ с причиной, отличной от `notAbsolute` и `empty`; относительный — если отказ `notAbsolute` и элемент не начинается с `~` и не содержит `://`. Функции `isAbsoluteSkillRoot` и `isRelativeSkillRoot` ядра SHALL получать вариант `HostPaths` от вызывающего обязательным параметром; ядро НЕ SHALL выбирать стиль само. `skillsListEdit` моста `codelab_setup` SHALL принимать стиль от вызывающего; без него SHALL действовать `HostPaths.posix`, при котором путь Windows считается относительным (лишний отказ, а не лишнее согласие). Абсолютный элемент, который `toCore` отклоняет, SHALL обрабатываться правилом «Пути PERM-11 без пропуска», а НЕ SHALL приклеиваться к `cwd` сессии. Загрузчик файлов проекта НЕ SHALL читать такой элемент как корень навыков — в том числе когда строка элемента совпадает с путём ядра (`/c/skills` на Windows — `rootRelative`): элемент SHALL помечаться непредставимым диагностикой `unresolved_root` уровня `warning` (одна на элемент) и не попадать в список читаемых корней (design.md, D6 «Чтение абсолютного корня, который `toCore` отверг»).

#### Scenario: UNC в extra_roots на Windows
- **WHEN** на Windows глобальный конфиг задаёт `skills.extra_roots: ['\\server\share\skills']` (в YAML — с экранированием), и хост собирает агента
- **THEN** элемент абсолютный, `agentConfigPathsFor` бросает `ConfigUsageException` с ключом `skills.extra_roots`, бинарь выходит с кодом `64`, встроенный агент — `EmbeddedAgentConfigException`; элемент не приклеивается к `cwd` сессии (`isAbsoluteSkillRoot` с `HostPaths.windows`, тест идёт на Linux)

#### Scenario: Виды элемента по стилю
- **WHEN** `isAbsoluteSkillRoot` и `isRelativeSkillRoot` получают `C:\skills`, `\\server\share\s`, `\work`, `.claude/skills`, `~/s` с `HostPaths.windows` и `C:\skills`, `/opt/s`, `.claude/skills` с `HostPaths.posix`
- **THEN** с `HostPaths.windows` абсолютны `C:\skills`, `\\server\share\s` и `\work`, относителен `.claude/skills`, `~/s` — ни то ни другое; с `HostPaths.posix` абсолютен `/opt/s`, а `C:\skills` и `.claude/skills` — относительны (`skill_root_entry_test.dart`)

#### Scenario: Корень навыков в форме ядра на Windows не читается
- **WHEN** загрузчик файлов проекта с `HostPaths.windows` строит план корней навыков, а `skills.extra_roots` содержит `/c/skills` (элемент абсолютный по `isAbsoluteSkillRoot`, `toCore` отвергает его как `rootRelative`)
- **THEN** корень `/c/skills` не читается (окружение не получает обращений к `/c/skills`, навыки из `C:\skills` не загружены), есть ровно одна диагностика `unresolved_root` уровня `warning` с путём `/c/skills`, остальные корни читаются (`project_files_loader_test.dart`, идёт на Linux)

#### Scenario: Стиль skillsListEdit по умолчанию
- **WHEN** `skillsListEdit` моста `codelab_setup` вызывают без `hostPaths` для выдачи согласия на элемент `skills.extra_roots` `C:\skills` у недоверенного проекта
- **THEN** стиль — `HostPaths.posix`, элемент считается относительным, и выдача отклоняется `SkillsListUntrustedProject` (fail-closed), а не разрешается; io-часть моста передаёт `localHostPaths` явно. Умолчание — временное решение этапа 2: вызов desktop без стиля исправляет change `unify-client-host-paths` (design.md change `unify-host-paths`, D6 «`skillsListEdit`: необязательный стиль»)

### Requirement: Папка проекта пользователя вне модели путей
Функции, которые канонизируют папку проекта, заданную пользователем или клиентом (`projectTrustAt`, `loadProjectExtensions` в `codelab_agent_io`, `agentDefinitionRowsAt` в `codelab_setup`), SHALL проверять папку `HostPaths.toCore` до создания `LocalExecutionEnv` (design.md change `unify-host-paths`, D6 «Папка пользователя в адаптерах»). Отказ SHALL давать результат «проект недоверенный, без канонизации»: файлы проекта не читаются, текст причины — `the working directory is not supported: <причина>` без пути; исключение `ArgumentError` НЕ SHALL доходить до вызывающего. `realpath` папки SHALL вызываться с путём ядра.

#### Scenario: Папка UNC в config check и настройках
- **WHEN** `projectTrustAt` и `loadProjectExtensions` с `HostPaths.windows` получают папку `\\server\share\proj`
- **THEN** исключения нет, проект недоверенный, файлы проекта не читаются, причина — `the working directory is not supported: UNC and device paths`, а не имя типа `ArgumentError` (тест идёт на Linux)

#### Scenario: Канонизация папки по пути ядра
- **WHEN** `projectTrustAt` с `HostPaths.windows` получает папку `C:\work\proj`, а раскрытие ссылок ОС (подменено `IOOverrides`) возвращает `C:\work\proj`
- **THEN** канонический `cwd` — `/c/work/proj`: `realpath` вызван с путём ядра, а не с путём хоста (тест идёт на Linux)

#### Scenario: Лексическая форма PERM-11 при ошибке realpath
- **WHEN** `AgentConfigScope.resolve` получает защищаемый путь `/c/proj/.codelab/config.local.yaml` и фейковый `PathResolver`, у которого `realpath` любого пути даёт `Err(FileError(unsupported))`
- **THEN** область защищает `/c/proj/.codelab/config.local.yaml` и его предков, в том числе `/c/proj/.codelab` и `/c/proj`; запись по этому пути остаётся вызовом PERM-11 (вопрос человеку, в `autopilot` — отказ), как без ошибки (`agent_config_paths_test.dart` ядра, характеризационный)

### Requirement: Неподдерживаемый элемент trusted_projects
Элемент `trusted_projects`, который `HostPaths.toCore` отклоняет, НЕ SHALL делать проект доверенным. Загрузчик (`ConfigLoader`) SHALL обрабатывать каждый строковый элемент глобального слоя в таком порядке (design.md change `unify-host-paths`, D6 «Доверие: порядок перевода»):
1. раскрыть `~` и `~/…`;
2. перевести строку шага 1 `HostPaths.toCore` — до любого обращения к файловой системе;
3. только если шаг 2 дал `Ok`, раскрыть ссылки исходной строки шага 1 (`resolveSymbolicLinks`); при любой ошибке раскрытия (каталога нет, нет доступа) элемент остаётся лексическим путём ядра шага 2 — осознанное решение: лексический элемент совпадает только с каноническим `cwd` того же пути и доверия не расширяет (design.md, D6 «Лексический путь при ошибке `resolve` — осознанно терпимо»);
4. перевести результат шага 3 `HostPaths.toCoreResolved`.

Отказ шага 2 с причиной `unc`, `device` или `invalidSegment` (capability agent-execution-env, «Путь хоста Windows в путь ядра») SHALL отбрасывать элемент с предупреждением `config.trusted_projects.unsupported_path` (текст `ignored: UNC and device paths are not supported` или `ignored: invalid Windows path segment`), и конфигурация из-за этого НЕ SHALL становиться невалидной. Любой другой отказ шага 2 (путь от корня текущего диска, от текущего каталога диска, относительный, пустой) SHALL давать проблему `expected an absolute path` с ключом `trusted_projects[i]`. В обоих случаях загрузчик НЕ SHALL обращаться к файловой системе по этому элементу: существующий каталог, до которого строка дошла бы от текущего каталога процесса или текущего диска, доверенным не становится. Отказ шага 4 SHALL отбрасывать элемент с тем же предупреждением `config.trusted_projects.unsupported_path` (fail-closed); текст — по причине, как у шага 2, а для прочих причин (результат ОС не абсолютен) — `ignored: the resolved path is not an absolute path`. Отклонённый элемент НЕ SHALL попадать в `CoreConfig.trustedProjects`.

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
Абсолютность путей `CODELAB_CONFIG`, `--config`, `codelabHome` писателя конфигурации и списка наблюдаемых файлов SHALL определяться одной функцией `isAbsoluteConfigPath` по `HostPaths` хоста: путь абсолютный, если `toCore` даёт `Ok` (design.md change `unify-host-paths`, D6 «`isAbsoluteConfigPath`»). На Windows `C:\…` и `C:/…` SHALL оставаться абсолютными, на POSIX — только `/…`. Вид цели символической ссылки проектного слоя SHALL определять одна чистая функция `linkTargetKind(target, HostPaths)` — `absolute`, `relative` или `unsupported` (design.md change `unify-host-paths`, D6 «Цель ссылки проектного слоя»). Цель `unsupported` SHALL отклонять слой (`ConfigLinkException('unsupported symbolic link target')`: проблема загрузки или ошибка записи) и НЕ SHALL приклеиваться ни к пройденному пути, ни к корню диска. С `HostPaths.windows` цель SHALL быть `unsupported`, если `toCore` отклоняет её с причиной `unc`, `device`, `invalidSegment`, `rootRelative` (`\foo`, `/foo`), `driveRelative` (`C:foo`), `empty` или `nul`, а также если её первый сегмент без учёта регистра — `UNC` или `Volume{…}` (формы, в которых `Link.targetSync` отдаёт цель NT `\??\UNC\server\share\x` и `\??\Volume{guid}\x` после снятия `\??\`), хотя `toCore` считает такие строки относительными. `absolute` — цель, которую `toCore` принимает; `relative` — отказ `notAbsolute` без правил выше. С `HostPaths.posix` правила `UNC` и `Volume{…}` НЕ SHALL действовать, и поведение на POSIX НЕ SHALL меняться. Ложный отказ относительной ссылки в каталог с именем `UNC` или `Volume{…}` и отказ цели от корня текущего диска допустимы (fail-closed).

#### Scenario: Путь Windows в CODELAB_CONFIG на POSIX
- **WHEN** на POSIX `CODELAB_CONFIG` равен `C:\x.yaml`, и запускается `codelab-agent serve`
- **THEN** код `64`, stderr содержит `CODELAB_CONFIG must be an absolute path`, файл `C:\x.yaml` в текущем каталоге не читается

#### Scenario: Путь Windows в CODELAB_CONFIG на Windows
- **WHEN** `isAbsoluteConfigPath` с `HostPaths.windows` получает `C:\cfg\a.yaml`, `C:/cfg/a.yaml`, `\\server\share\a.yaml` и `C:\cfg\nul.yaml`
- **THEN** первые два — абсолютные, последние два — нет (`config_loader_test.dart`, Linux)

#### Scenario: Ссылка проектного слоя на UNC
- **WHEN** на Windows `C:\proj\.codelab\config.yaml` — символическая ссылка с целью `\\server\share\config.yaml`, и загрузчик или писатель разрешает этот слой
- **THEN** слой отклонён `ConfigLinkException` (у загрузчика — проблема с путём слоя, без цели ссылки), а цель не читается и не пишется, хотя `Link.targetSync` отдаёт цель как `UNC\server\share\config.yaml` (`config_link_containment_test.dart`, `@TestOn('windows')`: символические ссылки нужны настоящие)

#### Scenario: Относительная ссылка в каталог UNC на Windows
- **WHEN** на Windows `C:\proj\.codelab\config.yaml` — символическая ссылка с относительной целью `UNC\config.yaml` (каталог с именем `UNC` рядом со слоем)
- **THEN** слой отклонён `ConfigLinkException('unsupported symbolic link target')`, как ссылка на UNC: по строке цели эти случаи неразличимы, отказ — безопасная сторона; на POSIX цель `UNC/config.yaml` по-прежнему относительная

#### Scenario: Цель ссылки от корня текущего диска на Windows
- **WHEN** на Windows `C:\proj\.codelab\config.yaml` — символическая ссылка с целью `\shared\config.yaml` (или `/shared/config.yaml`, или `C:shared\config.yaml`), и загрузчик или писатель разрешает этот слой
- **THEN** слой отклонён `ConfigLinkException('unsupported symbolic link target')`; цель не приклеивается к `C:\proj\.codelab`, загрузчик не читает и писатель не пишет ни `C:\proj\.codelab\shared\config.yaml`, ни файл от корня текущего диска

#### Scenario: Вид цели ссылки по стилю хоста
- **WHEN** `linkTargetKind` получает с `HostPaths.windows` цели `C:\x\config.yaml`, `C:/x/config.yaml`, `config.yaml`, `..\shared\config.yaml`, `\foo`, `/foo`, `C:foo`, `\\server\share\x`, `\\?\C:\x`, `UNC\server\share\x`, `unc/server/share/x`, `Volume{0a1b2c3d-0000-0000-0000-000000000000}\x`, `C:\a\nul`, а с `HostPaths.posix` — `/x/config.yaml`, `config.yaml`, `UNC/x`, `Volume{0a1b}/x`
- **THEN** с `HostPaths.windows` первые две — `absolute`, следующие две — `relative`, остальные — `unsupported`; с `HostPaths.posix` `/x/config.yaml` — `absolute`, остальные — `relative` (таблица идёт на Linux)
