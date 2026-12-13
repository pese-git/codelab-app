## MODIFIED Requirements

### Requirement: Умолчания агента на странице «General»: доступ и строки
Блок «Agent defaults» SHALL вычислять доступ так же, как «Providers», «MCP servers» и «Agents & modes»: `resolveSettingsAccess` для профиля текущего подключения, без подключения — для профиля по умолчанию; папка — папка сессии в фокусе, иначе выбранный проект, иначе без папки (требование «Доступ к настройкам агента на страницах Providers и MCP servers»). Смена подключения или папки SHALL перечитывать доступ и снимок. Снимок и запись SHALL идти через `AgentConfigStore` сессии страницы, строки — через `settingFieldsOf` моста `codelab_setup` (spec client-agent-setup «Состав моста codelab_setup для настройки агента»).

Блок SHALL показывать строки ключей реестра со `scope: shared` из разделов реестра Budget, Agent, Subagents, Background jobs и Logging, кроме ключей, у которых есть своя страница: `budget.max_steps`, `budget.max_tokens`, `budget.max_cost`, `budget.max_duration`, `compaction.enabled`, ключи `subagents.*`, `jobs.enabled` и `logging.level`. Остальные ключи раздела `jobs` (`jobs.max_running`, `jobs.max_duration`, `jobs.buffer_bytes`, `jobs.poll_interval`, `jobs.log_max_bytes`) имеют `scope: fileOnly` и на странице не показываются (change `add-background-jobs`, D12). Ключи `agent.default_model`, `providers.*` («Providers»), `permissions.mode`, `agent.effort` («Agents & modes»), `mcp.servers` («MCP servers»), `permissions.deny`, `permissions.tools` (будущая «Permissions & tools») и `trusted_projects` (граница доверия) НЕ SHALL показываться на «General» (design.md, D2). Ключ реестра `scope: shared`, который не отнесён ни к «General», ни к странице-владельцу, SHALL ронять тест классификации, а не появляться на странице сам.

Строки SHALL группироваться по разделу реестра в порядке Budget, Agent, Subagents, Background jobs, Logging; внутри раздела — в порядке реестра. Над каждой непустой группой SHALL быть подзаголовок раздела на языке интерфейса (`Budget`, `Agent`, `Subagents`, `Background jobs`, `Logging`) с ключом `settings-general-agent-group-<section>` (`budget`, `agent`, `subagents`, `background-jobs`, `logging`; пробел в имени раздела заменяется `-`). Строка SHALL показывать подпись ключа на языке интерфейса, ключ (`budget.max_steps`), итоговое значение (`SettingFieldView.displayValue`; для незаданного ключа без умолчания — `Not set`), источник `default`, `user`, `project`, `local`, `config` или `env` и тег `shared`. Ключ с `restartRequired` SHALL нести пометку `(applies after restart)`. Ключ строки — `settings-general-agent-row-<key>`. Описание строки НЕ SHALL обрезаться: при нехватке ширины оно переносится. Ключ SHALL переноситься только после `.` или `_` и SHALL быть доступен скринридеру целиком одной меткой.

Над блоком SHALL быть InfoBar уровня `info` `settings-general-shared-info`: `Shared with the codelab CLI. Rows marked shared come from the agent's settings registry and are saved to <home>/config.yaml; codelab /settings shows them too.`, где `<home>` — `$CODELAB_HOME` с `~` вместо домашнего каталога.

Для `RemoteReadOnly` и `NotManaged` блок НЕ SHALL читать локальный конфиг, НЕ SHALL показывать строк и InfoBar `settings-general-shared-info` и SHALL показывать InfoBar уровня `warning` `settings-general-agent-read-only`: `Read-only: this agent runs on <scheme://host:port>. Change its settings on that host: codelab config set.` или `Agent settings are managed by <agentName>.` (SETUP-2). Остальные блоки страницы при этом SHALL работать.

Если `config.yaml` не разбирается или нарушает схему, блок SHALL показывать проблемы загрузчика с путём ключа (`settings-general-agent-unreadable`) и НЕ SHALL предлагать запись. Пока снимок загружается, блок SHALL показывать индикатор загрузки, а остальные блоки страницы — работать.

#### Scenario: Строки из своего подмножества
- **WHEN** встроенный агент подключён, `$CODELAB_HOME/config.yaml` задаёт `budget.max_steps: 80` и `permissions.mode: ask`
- **THEN** блок показывает строку `settings-general-agent-row-budget.max_steps` со значением `80` и источником `user`, строку `settings-general-agent-row-compaction.enabled` со значением `true` и источником `default`; строк `permissions.mode`, `agent.effort`, `agent.default_model`, `trusted_projects` нет

#### Scenario: Новый ключ реестра без решения
- **WHEN** в реестр добавлен ключ `scope: shared`, который не отнесён ни к «General», ни к странице-владельцу
- **THEN** тест классификации ключей страницы падает и называет ключ

#### Scenario: Одинаковые подписи в разных группах
- **WHEN** встроенный агент подключён, и пользователь открывает «General»
- **THEN** строка `settings-general-agent-row-budget.max_steps` стоит под подзаголовком `settings-general-agent-group-budget` (`Budget`), а строка `settings-general-agent-row-subagents.max_steps` — под `settings-general-agent-group-subagents` (`Subagents`); на русском подзаголовки — «Бюджет» и «Субагенты»

#### Scenario: Узкое окно не обрезает описания и ключи
- **WHEN** app работает на русском, ширина области страницы соответствует окну 760 px, и пользователь открывает «General»
- **THEN** описание строки `settings-general-reopen-last-project` показано целиком, включая «Применится при следующем запуске», описания строк ключей не обрезаны многоточием, ключ `subagents.heartbeat_interval` разорван только после `.` или `_`, переполнения нет

#### Scenario: Пометка перезапуска
- **WHEN** блок показывает `logging.level`
- **THEN** строка несёт `(applies after restart)`

#### Scenario: WebSocket-агент
- **WHEN** окно подключено к профилю `wss://devbox:7420/acp`, а в локальном `$CODELAB_HOME/config.yaml` есть `budget.max_steps: 80`
- **THEN** блок показывает `settings-general-agent-read-only` с `wss://devbox:7420` без `/acp`, строк и `settings-general-shared-info` нет, локальный файл не читался, а строка «Language» и раздел «About» доступны

#### Scenario: Битый конфиг
- **WHEN** `$CODELAB_HOME/config.yaml` не разбирается как YAML
- **THEN** блок показывает `settings-general-agent-unreadable` и не показывает редакторов; файл не изменён

#### Scenario: Фоновые команды на General
- **WHEN** встроенный агент подключён, и пользователь открывает «General»
- **THEN** строка `settings-general-agent-row-jobs.enabled` («Background commands», на русском «Фоновые команды») со значением `true`, источником `default`, переключателем и пометкой `(applies after restart)` стоит под подзаголовком `settings-general-agent-group-background-jobs` (`Background jobs`, на русском «Фоновые задачи») после группы Subagents и перед Logging; строк `jobs.max_running`, `jobs.max_duration`, `jobs.buffer_bytes`, `jobs.poll_interval`, `jobs.log_max_bytes` нет
