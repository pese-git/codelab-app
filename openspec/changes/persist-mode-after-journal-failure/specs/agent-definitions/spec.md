## ADDED Requirements

### Requirement: Выбор агента с незаписанным режимом
Если последняя запись `mode_change` не удалась, `setAgent` с допустимым именем SHALL сначала записать текущий режим сессии (design.md change `persist-mode-after-journal-failure`, D3). Повторный сбой SHALL завершать вызов ошибкой, агент при этом остаётся прежним. `setAgent` с именем текущего агента SHALL делать только эту запись, без второй `config_change`.

#### Scenario: Повтор после сбоя записи режима
- **WHEN** при `setAgent('reviewer')` (определение с `mode: plan`) не удалась запись `mode_change`, хранилище снова работает, и `setAgent('reviewer')` вызывается ещё раз
- **THEN** второй вызов завершается успешно, в журнале одна запись `config_change` агента и `mode_change plan`

#### Scenario: Агент без режима после сбоя записи
- **WHEN** запись `mode_change` при `setMode(plan)` не удалась, хранилище снова работает, и выбирается агент без `mode` в определении
- **THEN** журнал содержит `mode_change plan` раньше `config_change` агента, после `loadSession` режим — `plan`

## MODIFIED Requirements

### Requirement: Восстановление агента при загрузке
`loadSession` SHALL восстанавливать агента по последней записи `config_change` с `optionId: "agent"` на активной ветке. Если определения с таким именем нет, агент SHALL быть `default` с логом `agent.definition.missing {session_id, agent}` и записью `config_change {optionId: "agent", value: "default"}` (как `session.model.not_restored` дописывает `model_change`); режим и модель восстанавливаются из своих записей, как без агента.

База восстановленного агента — режим и модель из записей до выбора агента; режим базы, мягче режима конфигурации сессии, SHALL зажиматься до него: запись `mode_change` не различает явный выбор пользователя и прежний конфиг, и при неразличимости база не мягче конфига (fail-closed, D11).

Если после последней записи `config_change` с `optionId: "agent"` на активной ветке нет ни одной `mode_change`, а режим определения строже восстановленного и не мягче режима конфигурации сессии, сессия SHALL получить режим определения, дописать `mode_change` и лог `agent.mode.restored {session_id, agent, journal, mode}` уровня warning, где `journal` — восстановленный режим, `mode` — применённый (design.md change `persist-mode-after-journal-failure`, D4). В остальных случаях режим SHALL оставаться восстановленным. Сбой этой записи НЕ SHALL мешать открыть сессию: режим определения действует.

#### Scenario: Агент восстановлен
- **WHEN** сессия с выбранным `reviewer` закрывается и открывается `loadSession` в новом рантайме с тем же определением
- **THEN** `agent == "reviewer"`, первый запрос к модели содержит секцию профиля и только инструменты из списка

#### Scenario: Определение удалено
- **WHEN** перед загрузкой файл `reviewer.md` удалён
- **THEN** `agent == "default"`, лог `agent.definition.missing`, журнал дописан записью `config_change {optionId: "agent", value: "default"}`, сессия открыта; повторная загрузка того же журнала лога `agent.definition.missing` не пишет

#### Scenario: База зажата полом конфига
- **WHEN** журнал содержит `mode_change bypass`, затем выбор `reviewer` (`mode: plan`), режим конфигурации сессии при загрузке — `standard`, и после `loadSession` вызывается `setAgent('default')`
- **THEN** режим сессии `standard`, а не `bypass`

#### Scenario: Потерянная запись режима агента
- **WHEN** журнал содержит `config_change {optionId: "agent", value: "reviewer"}` без последующей `mode_change`, определение `reviewer` задаёт `mode: plan`, а восстановленный режим — `standard`
- **THEN** после `loadSession` режим сессии и политики — `plan`, журнал дополнен `mode_change plan`, в логе есть `agent.mode.restored`

#### Scenario: Режим, выбранный пользователем после агента
- **WHEN** в журнале после выбора `reviewer` (`mode: plan`) есть `mode_change plan`, затем `mode_change standard`
- **THEN** после `loadSession` режим — `standard`, лога `agent.mode.restored` нет

#### Scenario: Режим, отклонённый при выборе
- **WHEN** режим конфигурации — `standard`, пользователь выбрал `bypass`, затем агента с `mode: accept-edits`, и режим агента не применён (`agent.mode.not_applied`)
- **THEN** после `loadSession` режим — `bypass`, лога `agent.mode.restored` нет

#### Scenario: Сбой записи при восстановлении режима
- **WHEN** запись режима агента потеряна, и при `loadSession` хранилище возвращает ошибку на `mode_change`
- **THEN** сессия открыта в режиме определения, следующая загрузка применяет то же правило
