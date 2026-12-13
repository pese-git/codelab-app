## ADDED Requirements

### Requirement: Разрешения фоновых команд
Запуск фоновой команды (`exec` с `run_in_background: true`) SHALL проходить политику разрешений до исполнения тем же путём, что обычный `exec` (JOB-1; design.md change `add-background-jobs`, D6):
- уровень `tierOf` — `exec`;
- `permissionPattern` — тот же, что у обычного `exec` с той же командой; параметр `run_in_background` в шаблон НЕ SHALL входить. Поэтому «разрешить всегда» обычного `exec npm run dev` разрешает и фоновый запуск той же команды, и наоборот;
- критические шаблоны (требование «Критические шаблоны команд») и критические пути правок конфигурации агента SHALL проверяться так же, как у обычного `exec`;
- в режиме `plan` запуск SHALL отклоняться с причиной `plan mode: changes are not allowed`;
- заголовок запроса SHALL быть `Run in background: <command>`.

`job_output` и `job_kill` SHALL иметь уровень `read`: в `standard`, `accept-edits`, `bypass` и `plan` они исполняются без запроса, в `ask` — с запросом по таблице режимов. Решение о запуске фоновой команды SHALL применяться только к её `toolCallId` (PERM-4): одобрение запуска не одобряет другие вызовы.

#### Scenario: Тот же вопрос, что у exec
- **WHEN** в режиме `standard` модель вызывает `exec {"command":"npm run dev","run_in_background":true}`
- **THEN** gate получает один запрос с заголовком `Run in background: npm run dev` и вариантами «разрешить всегда» для шаблона `npm run dev` (`exec_background_permission_test.dart`)

#### Scenario: Общее «разрешить всегда»
- **WHEN** пользователь выбрал «разрешить всегда» для обычного `exec npm run dev`, и затем модель запускает ту же команду с `run_in_background: true`
- **THEN** второй вызов исполняется без запроса

#### Scenario: Критическая команда в фоне
- **WHEN** в режиме `bypass` модель запускает в фоне команду, совпадающую с критическим шаблоном
- **THEN** gate получает запрос, как у обычного `exec` с той же командой

#### Scenario: Режим plan
- **WHEN** в режиме `plan` модель запускает фоновую команду, затем вызывает `job_output` и `job_kill` для задачи, запущенной до смены режима
- **THEN** запуск отклонён с причиной `plan mode: changes are not allowed` без запроса к gate; `job_output` и `job_kill` исполнены без запроса
