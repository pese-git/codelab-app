## ADDED Requirements

### Requirement: Shell через клиента при локальных файлах
`AcpServerConfig` SHALL иметь поле `shellThroughClient` (по умолчанию `false`; design.md change `show-embedded-exec-output`, D2). Если оно `true` без `localEnv`, создание сервера SHALL давать `HostWiringException`.

`AcpServerConfig` SHALL иметь необязательную функцию `requireLocalShell(cwd)` (design.md change `show-embedded-exec-output`, D12).

При `session/new` и `session/load` сессии, не открытой в сервере, с `localEnv` и `shellThroughClient: true` env сессии SHALL выбираться по правилам ниже, по порядку; первое сработавшее решает (D2, D13):
1. `requireLocalShell` задана и для пути ядра `cwd` возвращает `true` → `localEnv(cwd)`, `reason: "sandbox_required"`;
2. стиль путей хоста — Windows (`AcpServerConfig.hostPaths.isWindows`) → `localEnv(cwd)`, `reason: "host_shell_unsupported"`;
3. соединение не объявило `clientCapabilities.terminal: true` → `localEnv(cwd)`, `reason: "client_no_terminal"`;
4. иначе файлы, листинг, `realpath` и бинарные файлы SHALL исполняться через `localEnv(cwd)`, а `exec` и фоновый запуск — через `terminal/*` этого соединения: тем же env клиента с фоновой возможностью, что без `localEnv` (design.md change `add-background-jobs`, D15.1). Запросы `fs/*` при этом НЕ SHALL отправляться.

Решение SHALL приниматься при открытии сессии в сервере и НЕ SHALL меняться у открытой сессии.

При правиле 4 сервер SHALL сообщать ядру, что команды сессии исполняются не на машине агента (`SessionHostPorts.execOnHost: false`): `exec` с `cwd` в каталоге загруженного навыка вне рабочей папки SHALL отклоняться инструментом `exec` до env и без `terminal/create` (capability `agent-skills`, «Сопутствующие файлы и скрипты навыка»; design.md change `add-agent-skills`, Q23). При правилах 1–3 — `execOnHost: true`, как без поля.

При `shellThroughClient: true` сервер SHALL писать `acp.session.execution {session_id, exec, reason?}` уровня info один раз при открытии сессии в сервере (не при `reattach`): `exec` — `client` (правило 4) или `local` с `reason` правила 1–3. При `shellThroughClient: false` этого события поле НЕ SHALL добавлять (D2, D10). Команды, пути и аргументы в запись НЕ SHALL попадать. Новых методов, полей и состояний ACP поле НЕ SHALL добавлять; ответ `initialize` не меняется.

#### Scenario: Файлы локально, команда через клиента
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: true`, клиент объявил `fs.readTextFile` и `terminal`, а сценарий модели в режиме `bypass` зовёт `read` и `exec`
- **THEN** клиент не получает `fs/*` и получает `terminal/create` для `exec`; лог `acp.session.execution` с `exec: "client"`

#### Scenario: Фоновый режим включается env клиента
- **WHEN** тот же сервер открывает сессию с `jobs.enabled: true`
- **THEN** схема `exec` сессии содержит `run_in_background`, фоновая задача получает `kind: terminal`, итоговый кадр вызова несёт блок терминала первым

#### Scenario: Поле без localEnv
- **WHEN** хост создаёт сервер с `shellThroughClient: true` без `localEnv`
- **THEN** создание завершается `HostWiringException`

#### Scenario: Клиент без терминала
- **WHEN** сервер с `localEnv` и `shellThroughClient: true`, а клиент не объявил `terminal`, и модель зовёт `exec`
- **THEN** команда исполняется через `localEnv`, запросов `terminal/*` нет, лог `acp.session.execution` с `exec: "local"`, `reason: "client_no_terminal"`

#### Scenario: Обязательная песочница — локальное исполнение
- **WHEN** сервер создан с `localEnv`, `shellThroughClient: true` и `requireLocalShell`, возвращающей `true` для `cwd` сессии, клиент объявил `terminal`, а модель зовёт `exec`
- **THEN** команда исполняется через `localEnv`, запросов `terminal/*` нет, лог `acp.session.execution` с `exec: "local"`, `reason: "sandbox_required"`

#### Scenario: Песочница не обязательна
- **WHEN** тот же сервер, но `requireLocalShell` возвращает `false` (или не задана)
- **THEN** `exec` идёт через `terminal/create`, лог `acp.session.execution` с `exec: "client"`

#### Scenario: Хост Windows — локально
- **WHEN** сервер создан с `localEnv`, `shellThroughClient: true` и `hostPaths: HostPaths.windows`, клиент объявил `terminal`, `requireLocalShell` не задана, а модель зовёт `exec`
- **THEN** команда исполняется через `localEnv`, запросов `terminal/*` нет, лог `acp.session.execution` с `exec: "local"`, `reason: "host_shell_unsupported"`

#### Scenario: Каталог навыка при исполнении через клиента
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: true`, клиент объявил `terminal`, в сессии загружен навык с каталогом вне `cwd`, а модель зовёт `exec` с `cwd` в каталоге навыка
- **THEN** вызов завершается ошибкой инструмента с подсказкой запустить скрипт по абсолютному пути из рабочей папки, запроса `terminal/create` нет

#### Scenario: Без поля события нет
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: false`, и клиент создаёт сессию
- **THEN** env сессии — `localEnv(cwd)`; записи `acp.session.execution` с полем `reason` нет, а без change `add-agent-remote-exec` (событие на каждую сессию) нет и самой записи
