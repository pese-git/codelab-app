## MODIFIED Requirements

### Requirement: Доступ к настройкам агента
`resolveSettingsAccess` SHALL определять, может ли клиент читать и писать конфиг агента профиля (design.md change `add-provider-setup-ui`, D5):
- встроенный агент — `EditableSettings`;
- stdio-профиль с `remoteCwd` — `NotManaged(agentName)` независимо от имени программы, без чтения локального конфига проекта;
- stdio-профиль без `remoteCwd`, у команды которого базовое имя `codelab-agent` (параметр `command`), — `EditableSettings`. Самоназвание агента из `initialize` МОЖЕТ только опровергнуть это решение, когда клиенту оно доступно; в этой версии его в `WorkspaceState` нет, и решение принимается по команде (design.md change `add-provider-setup-ui`, D5). `CODELAB_HOME` берётся из `env` профиля, иначе из окружения клиента; файл `--config` из аргументов — только для чтения;
- stdio-профиль с другой командой — `NotManaged(agentName)`, где `agentName` — базовое имя команды;
- WebSocket-профиль — `RemoteReadOnly(endpoint)`.

Цели записи `EditableSettings` SHALL быть только `ConfigTarget.user()` и `ConfigTarget.projectLocal(cwd)`. `projectLocal` SHALL предлагаться, только если известна папка проекта. Слой 3 и файл `--config` SHALL быть только для чтения (SETUP-3).

#### Scenario: Доступ по профилю (согласовано пользователем 2026-11-06)
- **WHEN** `resolveSettingsAccess` вызывается для встроенного агента, для команды `/usr/local/bin/codelab-agent serve --stdio`, для `python -m other` и для `wss://box:7420`
- **THEN** результаты — `EditableSettings`, `EditableSettings`, `NotManaged('python')` и `RemoteReadOnly(wss://box:7420)`

#### Scenario: Цели без проектного слоя
- **WHEN** `EditableSettings` построен с папкой проекта и с файлом `--config /etc/team.yaml`
- **THEN** цели записи — `user` и `projectLocal(<папка>)`; `project` и `/etc/team.yaml` среди них нет
