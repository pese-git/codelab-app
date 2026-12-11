## ADDED Requirements

### Requirement: Shell через клиента при локальных файлах
`AcpServerConfig` SHALL иметь поле `shellThroughClient` (по умолчанию `false`; design.md change `show-embedded-exec-output`, D2). Если оно `true` без `localEnv`, создание сервера SHALL давать `HostWiringException`.

При `session/new` и `session/load` сессии, не открытой в сервере, с `localEnv` и `shellThroughClient: true` env сессии SHALL выбираться так:
- если соединение объявило `clientCapabilities.terminal: true`, файлы, листинг, `realpath` и бинарные файлы SHALL исполняться через `localEnv(cwd)`, а `exec` и фоновый запуск — через `terminal/*` этого соединения: тем же env клиента с фоновой возможностью, что без `localEnv` (design.md change `add-background-jobs`, D15.1). Запросы `fs/*` при этом НЕ SHALL отправляться;
- иначе env сессии SHALL быть `localEnv(cwd)`, как без поля.

`AcpServerConfig` SHALL иметь необязательную функцию `requireLocalShell(cwd)` (design.md change `show-embedded-exec-output`, D12). Если она задана и для пути ядра `cwd` возвращает `true`, env сессии SHALL быть `localEnv(cwd)` при любом `terminal` клиента: эта проверка SHALL идти первой. Решение SHALL приниматься при открытии сессии в сервере и НЕ SHALL меняться у открытой сессии.

Сервер SHALL писать `acp.session.execution {session_id, exec, reason?}` уровня info: `exec` — `client` или `local`; `reason: "sandbox_required"` — по `requireLocalShell`, `reason: "client_no_terminal"` — если поле включено, а клиент `terminal` не объявил. Команды, пути и аргументы в запись НЕ SHALL попадать. Новых методов, полей и состояний ACP поле НЕ SHALL добавлять; ответ `initialize` не меняется.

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
