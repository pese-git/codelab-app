## MODIFIED Requirements

### Requirement: Локальное исполнение и containment
В профилях `embedded-app-desktop` и `embedded-cli` файлы встроенного агента SHALL исполняться через `LocalExecutionEnv` хоста (`AcpServerConfig.localEnv`), даже если клиент объявил `fs`: `fs/*` клиенту НЕ SHALL отправляться (design.md change `add-embedded-agent-mode`, D4).

Команды (`exec`, обычный и фоновый) SHALL исполняться:
- через `LocalExecutionEnv` хоста с песочницей записи, если действующее для папки сессии значение `permissions.exec_sandbox` — `required` (design.md change `show-embedded-exec-output`, D12), — даже при `execThroughClient` и `terminal` клиента;
- иначе через `LocalExecutionEnv` хоста, если стиль путей хоста — Windows (`EmbeddedAgentConfig.hostPaths.isWindows`, D13): оболочки по стилю хоста у команд через клиента нет;
- иначе через `terminal/*` клиента, если хост открыл агента с `EmbeddedAgentConfig.execThroughClient: true` и клиент соединения объявил `terminal: true` (D2, D3);
- иначе — через `LocalExecutionEnv` хоста, и `terminal/*` клиенту НЕ SHALL отправляться.

Пока ключа `permissions.exec_sandbox` в схеме конфигурации нет (change `add-exec-os-write-sandbox` не влит), первое правило не действует: мост не задаёт `AcpServerConfig.requireLocalShell`. Проводку и сценарий «Обязательная песочница — локальное исполнение» добавляет тот из двух changes, который вольётся вторым (D12). Реализацию песочницы это требование не задаёт.

При исполнении через `terminal/*` клиента `exec` с `cwd` в каталоге загруженного навыка вне рабочей папки SHALL отклоняться инструментом `exec` с подсказкой, без `terminal/create` (D2, `execOnHost: false`); при локальном исполнении такой `cwd` допустим, как раньше (capability `agent-skills`, Q17, Q23).

`execThroughClient` по умолчанию SHALL быть `false`. Каждый путь и каталог команды SHALL ограничиваться корнем `cwd` сессии через `BoundedEnv` ядра (ENV-2) при любом способе исполнения. Выход за корень SHALL давать результат инструмента с ошибкой `outsideWorkspace`, без чтения, записи, запроса `terminal/*` и запуска процесса.

#### Scenario: Файлы без fs/* клиента
- **WHEN** клиент объявил `fs.readTextFile`, `fs.writeTextFile` и `terminal`, а сценарий модели в профиле `embedded-cli` с режимом `bypass` и `execThroughClient: false` зовёт `read` и `exec` в `cwd` сессии
- **THEN** клиент не получает ни одного запроса `fs/*` и `terminal/*`, а результаты вызовов содержат содержимое файла и вывод команды

#### Scenario: Команда через терминал клиента
- **WHEN** агент открыт с `execThroughClient: true`, клиент объявил `fs.readTextFile` и `terminal`, а сценарий модели в режиме `bypass` зовёт `read` и `exec` с командой `echo hi`
- **THEN** `read` исполняется без `fs/*`; для `exec` клиент получает `terminal/create` с `cwd` сессии, вызов получает кадр `tool_call_update` с блоком `{"type":"terminal","terminalId"}`, затем `terminal/wait_for_exit`, `terminal/output` и `terminal/release`, а результат вызова содержит `hi`

#### Scenario: Фоновая команда через терминал клиента
- **WHEN** агент открыт с `execThroughClient: true`, клиент объявил `terminal`, а сценарий модели зовёт `exec` с `run_in_background: true`
- **THEN** клиент получает `terminal/create`, итоговый кадр вызова — `completed` с `content`, где блок терминала стоит первым, а ход завершается, пока процесс работает (design.md change `add-background-jobs`, D15.5)

#### Scenario: Клиент без terminal
- **WHEN** агент открыт с `execThroughClient: true`, а клиент не объявил `terminal`
- **THEN** `exec` исполняется локально без `terminal/*`, лог `acp.session.execution` с `exec: "local"` и `reason: "client_no_terminal"`

#### Scenario: Обязательная песочница — локальное исполнение
- **WHEN** ключ `permissions.exec_sandbox` существует (change `add-exec-os-write-sandbox` влит), конфигурация папки сессии задаёт `required`, агент открыт с `execThroughClient: true`, клиент объявил `terminal`, и модель зовёт `exec`
- **THEN** команда исполняется локально под песочницей, клиент не получает `terminal/*`, лог `acp.session.execution` с `exec: "local"`, `reason: "sandbox_required"`

#### Scenario: Песочница auto — через клиента
- **WHEN** тот же агент, а `permissions.exec_sandbox` — `auto` (или ключа нет)
- **THEN** `exec` идёт через `terminal/create`, песочница к процессу не применяется

#### Scenario: Хост Windows — команды локально
- **WHEN** агент открыт с `execThroughClient: true` и `hostPaths: HostPaths.windows`, клиент объявил `terminal`, и модель зовёт `exec`
- **THEN** команда исполняется локально без `terminal/*`, лог `acp.session.execution` с `exec: "local"` и `reason: "host_shell_unsupported"`

#### Scenario: Скрипт навыка при исполнении через клиента
- **WHEN** агент открыт с `execThroughClient: true`, клиент объявил `terminal`, в сессии загружен навык из каталога вне `cwd`, и модель зовёт `exec` с `cwd` в каталоге навыка
- **THEN** вызов завершается ошибкой инструмента с подсказкой запустить скрипт по абсолютному пути из рабочей папки, запроса `terminal/create` нет, ход продолжается

#### Scenario: Путь вне рабочей папки
- **WHEN** сценарий модели зовёт `read` с путём `../outside.txt` или через symlink, указывающий наружу `cwd`, или `exec` с `cwd` вне корня
- **THEN** вызов завершается ошибкой `outsideWorkspace`, файл снаружи не прочитан, запроса `terminal/create` нет, ход продолжается

## ADDED Requirements

### Requirement: Запуск процесса хоста для клиента
Основной барель `codelab_embedded` SHALL экспортировать чистый интерфейс `EmbeddedProcessLauncher` без `dart:io`. `package:codelab_embedded/io.dart` SHALL давать `hostProcessLauncher({environment, hostPaths})`. Он запускает процесс по форме `terminal/create` (`command`, `args`, `env`, `cwd`) кодом `codelab_agent_io` (`startHostProcess`), общим с `LocalExecutionEnv` (design.md change `show-embedded-exec-output`, D4, D5):
- `cwd` — путь ОС в проводной форме `terminal/create`; путь, непредставимый по `hostPaths` (не абсолютный, UNC, устройство, недопустимый сегмент; на Windows — путь ядра `/c/…`), SHALL отклоняться ошибкой запуска без запуска процесса;
- код выхода SHALL отдаваться сырым (`EmbeddedProcess.exitCode: Future<int>`, как `Process.exitCode`); толкование кода (сигнал на POSIX, NTSTATUS на Windows) — правило клиента `terminalStateFromExitCode`, второе правило мост НЕ SHALL вводить;
- окружение процесса — минимальный базовый набор из `environment` плюс явный `env` запроса; окружение процесса хоста целиком НЕ SHALL наследоваться (ENV-6);
- `stdin` закрыт;
- остановка SHALL завершать дерево процессов: SIGTERM, затем SIGKILL (ENV-5);
- оболочка поверх `command` НЕ SHALL добавляться.

Клиенты SHALL получать запуск только через мост; `package:codelab_agent_io` они не импортируют.

#### Scenario: Окружение приложения не наследуется
- **WHEN** тестовый процесс хоста имеет переменную `CODELAB_TEST_SECRET_VAR=x`, не входящую в минимальный набор, а `hostProcessLauncher` с `environment` этого процесса запускает `sh -c 'echo ${CODELAB_TEST_SECRET_VAR:-none}; echo $FOO'` с `env: {FOO: bar}`
- **THEN** вывод — `none` и `bar`

#### Scenario: Остановка дерева
- **WHEN** запущенный процесс породил дочерний `sleep 600`, и вызывается остановка
- **THEN** оба процесса завершены не позже срока ENV-5, `exitCode` на POSIX отрицательный (номер сигнала), и раннер клиента показывает `signal` по правилу `terminalStateFromExitCode`

#### Scenario: Непредставимый cwd
- **WHEN** `hostProcessLauncher` получает относительный `cwd` или, при `HostPaths.windows`, `cwd` вида `/c/proj` или `\\srv\share`
- **THEN** запуск завершается ошибкой, процесс не создаётся

#### Scenario: Основной барель без dart:io
- **WHEN** выполняется `melos run web-compile`
- **THEN** точка входа `codelab_embedded/test/web_smoke/main.dart`, импортирующая `EmbeddedProcessLauncher` из основного бареля, компилируется в JS и Wasm
