# embedded-agent Specification

## Purpose
Встроенный режим Dart-агента (этап 7): ядро работает в процессе клиента, без дочернего процесса, и общается с ним по ACP через `InProcessAcpLink` (`codelab_acp_transports`). Мост `codelab_embedded` (ADR-0002) даёт web-безопасный основной барель (`createEmbeddedAgent`, `EmbeddedAgentOpener`, `EmbeddedAgentConfigException`), `io.dart` с `localEmbeddedAgentOpener` для composition root клиентов и `testing.dart` со сценарным открывателем для тестов и `codelab test-scenario`. Встроенный агент собирается по профилям хостов `embedded-app-desktop` и `embedded-cli` из того же конфига 8.5 и секретов 8.9, что и `codelab-agent`, исполняет локально под `BoundedEnv` и спрашивает одобрения через `session/request_permission`. Решение о нагрузке на UI-isolate — «Решение 7.8» (остаётся `InProcessAcpLink`, разбор журнала — в `Isolate.run`). Решения — `design.md` архивного change `add-embedded-agent-mode` (D1–D13).
## Requirements
### Requirement: Пакет codelab_embedded и его точки входа
Встроенный агент SHALL собираться пакетом `packages/dart/codelab_embedded` — мостом между сторонами без префикса стороны (ADR-0002; design.md, D1). У пакета три точки входа (D2):
- основной барель `package:codelab_embedded/codelab_embedded.dart` SHALL экспортировать `createEmbeddedAgent`, `EmbeddedAgent`, `EmbeddedAgentConfig`, `EmbeddedHostServices`, `EmbeddedAgentOpener`, `EmbeddedAgentConfigException`, а из ядра — только `Logger` и `LogLevel`. Он НЕ SHALL транзитивно тянуть `dart:io`, `dart:isolate`, `package:codelab_agent_io/` и `package:codelab_acp_transports/io.dart`;
- `package:codelab_embedded/io.dart` SHALL давать `localEmbeddedAgentOpener` для настольных хостов;
- `package:codelab_embedded/testing.dart` SHALL давать `scriptedEmbeddedAgentOpener` (требование «Сценарий модели для тестов»).

Основной барель НЕ SHALL ссылаться на файлы `lib/io.dart`, `lib/src/io/`, `lib/testing.dart` и `lib/src/testing/`. Пакет НЕ SHALL зависеть от `codelab_client_*` и Flutter.

#### Scenario: Основной барель собирается для web
- **WHEN** выполняется `fvm dart run melos run web-compile`
- **THEN** точка входа `packages/dart/codelab_embedded/test/web_smoke/main.dart` компилируется в JavaScript и в WebAssembly без ошибок. Она импортирует только основной барель `codelab_embedded`, `package:codelab_agent_core/codelab_agent_core.dart`, `package:codelab_agent_core/testing.dart` и `package:http/http.dart` и вызывает `createEmbeddedAgent` с профилем `embedded-cli`, суженным до памяти (`shellExec` и `sessionPersistence` выключены), на `MemoryExecutionEnv` (design.md, D3). Компиляция доказывает, что основной барель `codelab_embedded` не тянет `dart:io`

#### Scenario: dart:io в основном бареле
- **WHEN** файл `packages/dart/codelab_embedded/lib/src/agent.dart` импортирует `dart:io` или `package:codelab_agent_io/`
- **THEN** `fvm dart run melos run guard` падает и называет файл, строку и URI

### Requirement: Сборка встроенного агента
`createEmbeddedAgent(config:, services:)` SHALL собирать ядро только через `buildAgentCore` (HOST-6). Профиль хоста SHALL браться как `HostProfile.of(config.hostProfile)`, суженный ключами `profile.<hostProfile>.*` конфигурации. Соединение SHALL быть парой `InProcessAcpLink`: агентский конец обслуживает `AcpAgentServer`, клиентский возвращается как `EmbeddedAgent.clientTransport` (design.md, D2, D6). Конфигурация сервера:
- `agentInfo` — `name: codelab-agent`, `title: CodeLab Agent`, версия пакета (D4);
- `detachGrace` — ноль;
- для профилей `embedded-*` — `localEnv` (требование «Локальное исполнение и containment»).

`createEmbeddedAgent` SHALL принимать только профили `embedded-*`: иной профиль (в том числе `agent-serve`) SHALL завершать возвращённый `Future` ошибкой `HostWiringException` до создания ресурсов, без синхронного исключения (D2, D8).

В `lib/` пакета НЕ SHALL встречаться `ToolRegistry(`, `Agent(` и `AgentRuntime(`. Методов, полей и состояний ACP встроенный режим НЕ SHALL добавлять.

#### Scenario: Ход через встроенного агента
- **WHEN** тест открывает агента `scriptedEmbeddedAgentOpener` со сценарием «ответить текстом `hello`» и профилем `embedded-cli`, а затем через `clientTransport` выполняет `initialize`, `session/new` с временным `cwd` и `session/prompt`
- **THEN** клиент получает `agent_message_chunk` с `hello` и ответ `session/prompt` с `stopReason: end_turn`, а `initialize` возвращает `agentInfo.name == "codelab-agent"`

#### Scenario: Профиль agent-serve через основной барель
- **WHEN** хост вызывает `createEmbeddedAgent` с `hostProfile: agent-serve`
- **THEN** вызов возвращает `Future`, который завершается `HostWiringException`; ядро, пара транспортов и сервер не создаются

#### Scenario: Ручная сборка ядра запрещена
- **WHEN** файл в `packages/dart/codelab_embedded/lib/` содержит `AgentRuntime(`
- **THEN** `host_assembly_guard_test.dart` падает и называет файл и строку

### Requirement: Конфигурация и секреты встроенного агента
`localEmbeddedAgentOpener` SHALL загружать конфигурацию загрузчиком `ConfigLoader` из `codelab_agent_io` (задача 8.5): `cwd` — папка проекта из `open`, окружение — окружение процесса хоста. Своего загрузчика у пакета НЕ SHALL быть (design.md, D5). При невалидном конфиге открыватель SHALL бросать `EmbeddedAgentConfigException` со всеми проблемами загрузчика. Текст исключения SHALL содержать строки `<location>: [<key>: ]<message>` в форме `config check` и последней строкой подсказку `Configure the embedded agent in <home>/config.yaml; check it with: codelab config check`, где `<home>` — `codelabHomeOf(environment)` (design.md, D5; D13, п. 2). Значения секретов и подставленных переменных НЕ SHALL в него попадать. Сетевые клиенты и процессы до этой точки НЕ SHALL создаваться.

Предупреждения загрузчика открыватель SHALL писать в лог и тогда, когда конфиг невалиден, — до броска исключения, как бинарь (design.md change `add-agent-configuration`, D16). Профиль хоста открыватель SHALL проверять первым шагом, до загрузки конфига и создания ресурсов (design.md, D2). Окружение процесса открыватель SHALL брать только из своего параметра `environment`: из него же — окружение процессов `exec` и MCP-серверов stdio.

Резолвер секретов SHALL быть один на агента и строиться только через `openHostSecrets` из `codelabHomeOf(environment)`, окружения, `HostSettings.secretsBackend` и признака отладки. Его SHALL получать и функция модели, и `AgentCoreServices.secrets` (design.md change `add-agent-secret-store`, D15). Функцию модели из `CoreConfig` (ключи провайдеров, шаблоны заголовков, маршруты) SHALL строить та же публичная функция `codelab_agent_core`, что у `codelab-agent serve`; своей проекции конфига у пакета НЕ SHALL быть (design.md, D1, в).

Переменная `CODELAB_TEST_SECRET_STORE=<каталог>` SHALL выбирать бэкенд `file` с путём `<каталог>/secrets.yaml` (`backend.id == "file"`, причина выбора `test store`) только в сборке с `--dart-define=CODELAB_ALLOW_TEST_SECRETS=true`. В обычной сборке она НЕ SHALL читаться. Разбор переменной и проверка define SHALL жить в `codelab_agent_io` рядом с загрузчиком (design.md, D5).

#### Scenario: Ключ провайдера из secrets.yaml
- **WHEN** временный `CODELAB_HOME` содержит `config.yaml` с провайдером `openai-compatible` на адресе `MockClient` теста, `api_key_secret: codelab/p` и `secrets.backend: file`, а `secrets.yaml` (права `0600`) — значение `codelab/p`; открыватель получает этот `CODELAB_HOME` и проводит ход
- **THEN** запрос к провайдеру несёт заголовок `Authorization: Bearer <значение>`, а ни одна запись лога и ни одно событие клиента не содержат значения

#### Scenario: Невалидный конфиг
- **WHEN** проектный `.codelab/config.yaml` содержит `budget.max_steps: 0`, и открыватель вызывается для этого `cwd`
- **THEN** бросается `EmbeddedAgentConfigException`, текст которого называет файл, строку и ключ `budget.max_steps`; HTTP-клиент не создан, ни один процесс не запущен

#### Scenario: Нет конфигурации
- **WHEN** `CODELAB_HOME` пуст, и открыватель вызывается
- **THEN** бросается `EmbeddedAgentConfigException` с проблемой загрузчика и подсказкой `Configure the embedded agent in <home>/config.yaml; check it with: codelab config check`

#### Scenario: Нет ключа провайдера
- **WHEN** конфиг валиден и задаёт провайдера модели по умолчанию с `api_key_secret: codelab/p`, а секрет не задан ни в одном бэкенде
- **THEN** открыватель возвращает агента без исключения; первый `session/prompt` завершается ошибкой провайдера, текст которой называет `codelab/p` и не содержит значения, как у `codelab-agent serve` (D13, п. 2)

#### Scenario: Тестовое хранилище только в тестовой сборке
- **WHEN** процесс собран с `-DCODELAB_ALLOW_TEST_SECRETS=true`, окружение содержит `CODELAB_TEST_SECRET_STORE=<tmp>/s`, а `<tmp>/s/secrets.yaml` (права `0600`) — ключ провайдера
- **THEN** ход использует этот ключ, `secrets.backend.selected` называет бэкенд `file`; без define та же переменная даёт `config.env.unknown`, и каталог не читается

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

### Requirement: Разрешения во встроенном режиме
Встроенный агент SHALL спрашивать одобрение тем же `session/request_permission` через клиентский конец (`AcpPermissionGate`), что и внешний агент. Решение SHALL применяться только к своему `toolCallId` (PERM-4). Пакет НЕ SHALL принимать извне `PermissionGate` или режим разрешений через основной барель и `io.dart`. Режим новой сессии задаёт профиль или `permissions.mode` конфига (HOST-7), а `autopilot` через конфиг недоступен (CFG-4).

#### Scenario: Отказ клиента
- **WHEN** в режиме `standard` сценарий модели зовёт `write`, а клиент отвечает на `session/request_permission` вариантом `reject_once`
- **THEN** файл не изменён, вызов завершается отказом с причиной, ход продолжается

#### Scenario: Одобрение клиента
- **WHEN** тот же вызов `write` одобрен вариантом `allow_once`
- **THEN** файл записан в `cwd` сессии, следующий вызов `write` с другим `toolCallId` снова спрашивает

### Requirement: Жизненный цикл встроенного агента
`EmbeddedAgent.dispose()` SHALL быть идемпотентным и устойчивым к ошибкам своих шагов: ошибка одного шага НЕ SHALL отменять следующие, а `closed` SHALL завершаться в любом случае (design.md, D6). Он SHALL выполнить `AcpAgentServer.shutdown` и только после этого:
- освободить runtime, MCP-серверы сессий и созданный хостом HTTP-клиент;
- закрыть агентский конец.

`shutdown` отвечает на новые запросы `-32603`, переводит ожидающие разрешения в `cancelled` → отказ, отменяет ходы и дожидается `TurnEnded`, дописывает журнал.

Закрытие клиентского конца клиентом SHALL запускать тот же `dispose`. `EmbeddedAgent.closed` SHALL завершаться после него.

Необработанная ошибка асинхронной работы агента или завершение `serve` с ошибкой SHALL перехватываться зоной агента. На первую такую ошибку агент SHALL:
- записать `embedded.agent.failed {error_class}` уровня `error`, без текста ошибки;
- закрыть агентский конец, чтобы клиентский перешёл в `failed` с кодом `disconnected`;
- выполнить `dispose`.

Вторая и последующие ошибки зоны, а также ошибки, пришедшие во время уже начатой остановки (`dispose`, закрытие клиентом или отказ), НЕ SHALL запускать повторный отказ: агент SHALL записать `embedded.agent.late_error {error_class}` уровня `warning`, без текста ошибки. Сбой шага `dispose` SHALL записываться `embedded.agent.dispose_failed {step, error_class}` уровня `error`, без текста. Поля событий — snake_case; `error_class` — класс ошибки (design.md, D6).

Ошибка агента, в том числе поздняя, НЕ SHALL доходить до обработчика ошибок приложения. После `dispose` клиент НЕ SHALL получать кадров этого агента.

#### Scenario: dispose при ожидающем разрешении
- **WHEN** ход ждёт ответа на `session/request_permission` для `write`, и хост вызывает `dispose()`
- **THEN** вызов `write` завершается отказом, ход — `cancelled`, журнал сессии в `$CODELAB_HOME/sessions` содержит итоговую запись хода, клиентский транспорт в `failed` с `disconnected`, повторный `dispose()` завершается без ошибок

#### Scenario: Клиент закрыл соединение
- **WHEN** клиент вызывает `close()` своего конца во время хода
- **THEN** ход отменяется, `closed` завершается, MCP-процессы сессии остановлены

#### Scenario: Ошибка внутри агента
- **WHEN** тестовая функция модели бросает ошибку асинхронно вне `Future` хода
- **THEN** клиентский транспорт переходит в `failed` с `disconnected`, лог содержит `embedded.agent.failed` уровня `error` с единственным полем `error_class`, без текста ошибки, тестовый обработчик ошибок зоны приложения ничего не получает

#### Scenario: Поздняя ошибка не запускает повторный отказ
- **WHEN** после первой ошибки в зоне агента, пока идёт остановка, тестовая функция модели асинхронно бросает вторую ошибку
- **THEN** лог содержит ровно одно `embedded.agent.failed` и одно `embedded.agent.late_error` уровня `warning` с единственным полем `error_class`, без текста ошибки; `dispose` выполнен один раз, `closed` завершён, тестовый обработчик ошибок зоны приложения ничего не получает

### Requirement: Сценарий модели для тестов
`scriptedEmbeddedAgentOpener` (`package:codelab_embedded/testing.dart`) SHALL открывать агента со сценарием модели — блоком `llm` формата фикстур (`agent-core-architecture` §14). Разбор сценария и слой провайдеров сценария SHALL быть тем же кодом `codelab_agent_io`, что у `codelab-agent serve --llm-script` (design.md, D8). Только этот открыватель SHALL принимать профиль `agent-serve` (файлы и команды через клиента, как у бинаря по stdio) и тестовый режим разрешений. Основной барель и `io.dart` НЕ SHALL принимать функцию модели или сценарий.

#### Scenario: Сценарий бинаря и встроенного агента разбирается одинаково
- **WHEN** один и тот же файл `test/e2e/llm_scripts/*.json` разбирается для `codelab-agent serve --llm-script` и для `scriptedEmbeddedAgentOpener`
- **THEN** оба получают одинаковый список моделей сценария, а невалидный файл даёт одинаковый текст ошибки с путём поля

### Requirement: Нагрузка встроенного агента на UI-isolate
Пакет SHALL содержать замер `benchmark/stream_latency_benchmark.dart`. Он прогоняет ход с 10 000 чанков ответа через встроенного агента и клиентскую проекцию `ClientWorkspace` в одном isolate и печатает p50, p99 и максимум задержки цикла событий (design.md, D11). По умолчанию источник чанков — режим `sse`: настоящий слой провайдера над поддельным HTTP-ответом SSE, одно событие на элемент потока. Справочные режимы — `--mode=scripted` (сценарий модели), `--burst=N` (N событий на элемент потока) и `--no-client` (без клиентской проекции). Критерии SHALL применяться к режиму `sse` с клиентской проекцией. Решение по критериям SHALL фиксироваться в design.md change с числами, машиной и режимом сборки:
- p99 > 8 мс или максимум > 50 мс — ядро переносится в отдельный isolate (`IsolateAcpLink`);
- иначе остаётся `InProcessAcpLink`.

Разбор журнала JSONL при `session/load` в `dart:io`-хостах SHALL выполняться через `Isolate.run`, с тем же реплеем, что до переноса.

#### Scenario: Замер печатает метрики
- **WHEN** запускается `fvm dart run packages/dart/codelab_embedded/benchmark/stream_latency_benchmark.dart` без аргументов
- **THEN** вывод содержит режим `sse`, число чанков `10000`, `burst: 1`, признак клиентской проекции, p50, p99 и максимум задержки в миллисекундах и время хода

#### Scenario: Справочные режимы замера
- **WHEN** замер запускается с `--mode=scripted`, `--burst=N` или `--no-client`
- **THEN** вывод называет режим, `burst` и признак клиентской проекции, а метрики печатаются в том же формате

#### Scenario: Реплей после переноса разбора
- **WHEN** журнал с 1000 записей открывается хранилищем с разбором в `Isolate.run` и с разбором на месте
- **THEN** снимок загрузки совпадает: заголовок, записи, лист, отчёт о ремонте, карантин `.corrupt` и переписанный журнал. Кадры реплея `session/load` строятся из снимка детерминированно, поэтому совпадают и они

### Requirement: Перезагрузка конфига встроенного агента
`localEmbeddedAgentOpener` SHALL после успешной загрузки конфигурации передавать ядру `FileConfigSource` папки проекта и `modelsFor` над той же публичной функцией модели ядра и каталогом, что при открытии (design.md change `add-config-writer-and-reload`, D13). Источник получает окружение из параметра `environment` открывателя и `config.watch`/`config.poll_interval` из загруженного конфига. Начальные `streamFunction` и `services.models` SHALL браться из одного вызова `modelsFor`. Открыватель SHALL передавать `AgentCoreServices.agentConfigPaths` из той же функции `agentConfigPathsFor`, что строит список наблюдаемых файлов (PERM-11; design.md change `add-config-writer-and-reload`, D8). `scriptedEmbeddedAgentOpener` источник НЕ SHALL передавать.

`EmbeddedAgent.dispose()` SHALL закрывать источник отдельным шагом после освобождения runtime, в своём `try`. Сбой этого шага пишется `embedded.agent.dispose_failed {step: "config_source", error_class}`. После `dispose()` наблюдателей, таймеров опроса и сигналов источника НЕ SHALL оставаться. Если открытие сорвалось после создания источника, источник SHALL закрываться до проброса ошибки.

Невалидный конфиг при перезагрузке НЕ SHALL закрывать соединение и НЕ SHALL менять состояние клиента: агент продолжает работать на прежнем снимке (CFG-15).

#### Scenario: Правка из другого процесса
- **WHEN** встроенный агент открыт для папки проекта, и `codelab config set` в другом процессе добавляет модель в `$CODELAB_HOME/config.yaml`
- **THEN** клиентская сессия встроенного агента получает `config_option_update` с новой моделью без переподключения (`embedded_config_reload_test.dart`)

#### Scenario: dispose закрывает наблюдатель
- **WHEN** встроенный агент закрывается `dispose()`
- **THEN** источник закрыт, после этого правка файла не вызывает загрузок и событий, тест не находит активных таймеров `FakeClock` источника

#### Scenario: Новый ключ провайдера
- **WHEN** при `secrets.backend: file` страница настроек или `codelab secret set` заменяет значение `codelab/p` в `secrets.yaml`
- **THEN** следующий ход встроенного агента несёт новое значение ключа без перезапуска приложения

### Requirement: Признак секретов в файле конфига
`EmbeddedAgent` (основной барель `codelab_embedded`) SHALL предоставлять `bool get secretsInConfig` (решение пользователя 2026-11-04 R8-3, R8-4; design.md change `add-config-literal-secrets-and-migrate`, D8). `localEmbeddedAgentOpener` SHALL ставить `true`, если загрузка конфига дала хотя бы одно предупреждение `config.secret.in_file`; `scriptedEmbeddedAgentOpener` SHALL ставить `false`. Признак НЕ SHALL нести значения, пути ключей или тексты; предупреждения по-прежнему пишутся в логгер хоста. Старт встроенного агента такие предупреждения НЕ SHALL блокировать. Признак вычисляется при открытии и до переподключения не пересчитывается; скрытие предупреждения после переноса — забота рабочего места (capability `agent-workbench-ui`).

`package:codelab_embedded/io.dart` SHALL реэкспортировать движок переноса `SecretMigrator`, `SecretMigrationReport`, опции и пункты отчёта (`codelab_agent_io`) для composition root codelab-app. Мост уже зависит от `codelab_agent_io`, поэтому нового ребра графа и правила сторожа нет; основной барель `codelab_embedded.dart` их НЕ SHALL экспортировать (он web-безопасен).

#### Scenario: Литеральный ключ в конфиге
- **WHEN** временный `CODELAB_HOME` содержит `config.yaml` с провайдером модели по умолчанию и `api_key: sk-<30 символов>`, и вызывается `localEmbeddedAgentOpener` с профилем `embedded-cli`
- **THEN** агент открыт, `secretsInConfig == true`, логгер получил `config.secret.in_file` без значения

#### Scenario: Конфиг со ссылками
- **WHEN** провайдер задаёт `api_key_secret: codelab/p`
- **THEN** `secretsInConfig == false`

#### Scenario: Мигратор доступен через io.dart
- **WHEN** тест импортирует `package:codelab_embedded/io.dart` и вызывает `SecretMigrator` с `--dry-run` над временным `CODELAB_HOME` с литеральным `api_key`
- **THEN** отчёт содержит пункт для `providers.<id>.api_key` без значения; основной барель `SecretMigrator` не экспортирует (`melos run guard`, `web-compile` зелёные)

### Requirement: Состояние MCP-серверов для хоста
`EmbeddedAgent` SHALL предоставлять `mcpStatus(String sessionId)` поверх порта состояния MCP рантайма (spec agent-mcp-client «Поток состояний серверов сессии»; design.md change `add-provider-setup-ui`, D12): снимок сводок, поток изменений и переподключение сервера по имени. Для неизвестной или закрытой сессии результат SHALL быть `null`; для открытой сессии без MCP-серверов — порт с пустым снимком, который покажет серверы, появившиеся позже (решение Q18 design.md). Основной барель `codelab_embedded` SHALL реэкспортировать `McpServerSummary` и `McpServerState` без `dart:io`, чтобы хост не импортировал `package:codelab_agent_*` (PKG-4). После `dispose()` агента потоки SHALL быть закрыты.

Статус встроенного агента SHALL приходить только этим путём: хост НЕ SHALL разбирать текст `/mcp list` и НЕ SHALL отправлять промпт ради статуса (SETUP-11).

#### Scenario: Статус без промпта
- **WHEN** встроенный агент со сценарным MCP-сервером `github` открыл сессию `s1`, и хост вызывает `mcpStatus('s1')`
- **THEN** снимок содержит `github` в `connected` с числом инструментов, а журнал сессии и транспорт ACP не получили ни одного промпта

#### Scenario: Закрытие агента
- **WHEN** хост подписан на поток `mcpStatus('s1')`, и агент получает `dispose()`
- **THEN** поток завершается, ресурсы MCP освобождены

### Requirement: Проектный конфиг сессий встроенного агента
`localEmbeddedAgentOpener` SHALL передавать ядру порт `ProjectConfigLoader` — тот же `FileConfigSource`, что источник перезагрузки, с тем же окружением. Сессия вне папки открытия тогда получает конфигурацию и функцию модели своей папки (spec agent-runtime «Конфигурация сессии вне корня запуска»; design.md change `require-project-folder`, D21). Папка из `open` остаётся корнем запуска: из неё берутся ключи процесса (`HostSettings`: бэкенд секретов, журнал сессий, логи), а хранилище секретов и HTTP-клиент общие для всех сессий. `modelsFor` открывателя SHALL строить функцию модели и для сессий других папок. `scriptedEmbeddedAgentOpener` порт НЕ SHALL передавать.

#### Scenario: Сессия другой папки получает свои запреты
- **WHEN** встроенный агент открыт для `/A`, доверенный проект `/B` задаёт `permissions.tools.exec: deny`, и клиент создаёт сессию с `cwd: /B`
- **THEN** вызов `exec` в этой сессии запрещён правилом проекта `/B`

### Requirement: Версия встроенного агента для клиентов
Основной барель `package:codelab_embedded/codelab_embedded.dart` SHALL экспортировать константу `embeddedAgentVersion` — ту же строку, что встроенный агент передаёт в `agentInfo.version` ответа `initialize` (design.md change `add-app-general-page`, D11). Клиент SHALL брать версию встроенного агента для показа из этой константы, а не запускать агента и не дублировать строку у себя. Экспорт НЕ SHALL тянуть в основной барель `dart:io` и `package:codelab_agent_io/`.

#### Scenario: Константа совпадает с agentInfo
- **WHEN** тест открывает встроенного агента сценарным открывателем и выполняет `initialize`
- **THEN** `agentInfo.version` ответа равен `embeddedAgentVersion` из основного бареля

#### Scenario: Барель остаётся web-безопасным
- **WHEN** точка входа `packages/dart/codelab_embedded/test/web_smoke/main.dart` читает `embeddedAgentVersion`
- **THEN** `fvm dart run melos run web-compile` компилирует её в JavaScript и WebAssembly без ошибок

### Requirement: Папка запуска встроенного агента вне модели путей
`localEmbeddedAgentOpener` SHALL проверять `cwd` открывателя `HostPaths.toCore` варианта ОС до загрузки конфига, чтения секретов и создания окружения (design.md change `unify-host-paths`, D6 «Рабочий каталог хоста»). Отказ SHALL давать `EmbeddedAgentConfigException` с проблемой источника `cwd` и текстом `the working directory is not supported: <причина>` (причины — как у бинаря: `UNC and device paths`, `invalid Windows path segment`, `not an absolute path`), без пути, а НЕ SHALL давать `ArgumentError` конструктора `LocalExecutionEnv`. Открыватели SHALL передавать один экземпляр стиля путей в `EmbeddedAgentConfig.hostPaths`, базовое окружение, фабрику окружения сессии и адаптеры конфигурации (design.md, D7 «Один стиль на хост»).

#### Scenario: Папка запуска на UNC
- **WHEN** desktop или CLI на Windows открывает встроенного агента с `cwd` `\\server\share\proj`
- **THEN** открытие завершается `EmbeddedAgentConfigException`, в тексте `the working directory is not supported: UNC and device paths`, конфиг не читается, агент не создаётся (проверка — чистая функция с `HostPaths.windows`, тест идёт на Linux)

#### Scenario: Один стиль путей у сервера и окружения
- **WHEN** тест открывателя собирает встроенного агента
- **THEN** `hostPaths` сервера, базового окружения и окружения сессии из фабрики — один и тот же вариант (`identical`)

### Requirement: Встроенный агент останавливает фоновые задачи
`EmbeddedAgent.dispose()` и закрытие клиентского конца SHALL останавливать процессы фоновых задач всех сессий через закрытие сессий (capability `agent-runtime`, «Фоновые команды сессии»), в пределах существующего порядка остановки встроенного агента (design.md change `add-background-jobs`, D5).

#### Scenario: dispose при работающей задаче
- **WHEN** встроенный агент с настоящим `LocalExecutionEnv` запустил фоновую задачу `sh -c 'sleep 300'`, и хост вызывает `dispose()`
- **THEN** после завершения `dispose()` процесс задачи и его потомки не живы (`codelab_embedded`, Dart VM)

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

### Requirement: Вывод и остановка фоновых задач встроенного агента
Где исполняется фоновая команда встроенного агента, SHALL определять требование «Локальное исполнение и containment» в редакции change `show-embedded-exec-output`; этот change его не меняет (design.md change `stream-background-job-output`, D3, D16). Если клиент согласовал расширение `background`, вывод и остановка SHALL идти по требованию `agent-acp-server` «Расширение background на стороне агента» через `InProcessAcpLink` (D13, D14):
- **команды исполняются локально** (`execThroughClient: false`, клиент без `terminal`, обязательная песочница записи) — задача `kind: local`; вывод и выход SHALL идти клиенту уведомлениями `_codelab/background/output` и `_codelab/background/exit`, запросы `fs/*` и `terminal/*` клиенту НЕ SHALL отправляться;
- **команды исполняются через `terminal/*` клиента** (`execThroughClient` и `terminal` клиента) — задача `kind: terminal`; финальный кадр вызова SHALL нести `_meta.codelab.background` с `kind: "terminal"` рядом с блоком `terminal`, уведомления `_codelab/background/output` и `/exit` по задаче НЕ SHALL отправляться (вывод клиент показывает снимком своего терминала), а `_codelab/background/kill` SHALL останавливать задачу через `terminal/kill` и ровно один `terminal/release`.

Закрытие клиентского конца (Reconnect, выход клиента) и `EmbeddedAgent.dispose()` SHALL останавливать задачи `kind: local` прежним правилом локальной задачи и переводить задачи `kind: terminal` в `lost` (терминалы завершает клиент); поток `_codelab/background/*` после закрытия конца НЕ SHALL отправляться.

#### Scenario: Вывод фоновой задачи встроенного агента
- **WHEN** агент открыт без `execThroughClient`, клиент объявил `terminal` и `background`, а сценарий модели в профиле `embedded-cli` с режимом `bypass` вызывает `exec` с `run_in_background: true` для команды, которая печатает строку и продолжает работать
- **THEN** процесс запущен локально, запись `job` — `kind: "local"`; клиент получает финальный `tool_call_update` с `_meta.codelab.background` (`kind: "local"`) и затем `_codelab/background/output` с этой строкой; ни одного `terminal/*` и `fs/*` (`codelab_embedded`; фикстура `acp/tool-exec-background-local-stream`)

#### Scenario: Остановка из клиента встроенного агента
- **WHEN** задача из предыдущего сценария работает, и клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** процесс задачи и его потомок не живы, ответ `{"state": "killed"}`, затем `_codelab/background/exit` с `killedBy: "user"` (`codelab_embedded`, Dart VM, настоящий `LocalExecutionEnv`)

#### Scenario: Фоновая задача через терминал клиента
- **WHEN** агент открыт с `execThroughClient: true` (change `show-embedded-exec-output`), клиент объявил `terminal` и `background`, модель запускает фоновую задачу, а затем клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** финальный кадр вызова несёт блок `terminal` первым и `_meta.codelab.background` с `kind: "terminal"`; ни одного `_codelab/background/output` и `_codelab/background/exit`; на остановку клиент получает `terminal/kill` и ровно один `terminal/release`, ответ — `{"state": "killed"}`, итоговая запись `job` — `killedBy: "user"` (`codelab_embedded`, тестовый ACP-клиент, отвечающий на `terminal/*`)

#### Scenario: Закрытие клиентского конца
- **WHEN** встроенный агент с согласованным `background` и локальным исполнением ведёт работающую фоновую задачу, и клиент закрывает свой конец
- **THEN** задача остановлена, после закрытия конца ни одного `_codelab/background/*` не отправлено, ошибок отправки в лог не попало

### Requirement: Режим диагностики ошибок провайдера встроенного агента
`localEmbeddedAgentOpener` SHALL получить необязательный параметр `debugLlmErrors` (по умолчанию `false`), по образцу `debugSecrets`. Открыватель SHALL включать `CoreLlmServices.logProviderErrorBodies` у функции модели встроенного агента, только если `debugLlmErrors` равен `true` или параметр `environment` содержит `CODELAB_DEBUG_LLM_ERRORS=1` (capability `agent-llm`, «Тело HTTP-ошибки провайдера в режиме диагностики»; design.md change `log-provider-error-body`, D3, D11). Признак SHALL доходить до сервисов LLM каждого снимка конфигурации, в том числе после перезагрузки конфига. Остальные параметры открывателя НЕ SHALL меняться. Без параметра и переменной режим SHALL быть выключен в app и CLI в любой сборке. Если режим включён, открыватель SHALL писать в лог агента одну запись `llm.provider_error.body_enabled` уровня `warning`.

Записи `llm.provider_error` и `llm.provider_error.body` встроенного агента SHALL проходить существующее маскирование журнала клиента (`CodeLabEmbeddedLogger`, `CliEmbeddedLogger`) без изменений клиентов.

#### Scenario: Встроенный агент без переменной
- **WHEN** открыватель получает окружение без `CODELAB_DEBUG_LLM_ERRORS`, а `MockClient` провайдера отвечает на ход `400` с маркером в `metadata.raw`
- **THEN** лог агента содержит `llm.provider_error` без маркера, записей `llm.provider_error.body` и `llm.provider_error.body_enabled` нет

#### Scenario: Встроенный агент с переменной
- **WHEN** тот же ход, окружение содержит `CODELAB_DEBUG_LLM_ERRORS=1`
- **THEN** лог агента содержит одну запись `llm.provider_error.body_enabled` и запись `llm.provider_error.body` с маркером; события клиента и ответ `session/prompt` маркера не содержат

#### Scenario: Параметр открывателя
- **WHEN** открыватель вызван с `debugLlmErrors: true` и окружением без переменной
- **THEN** режим включён так же, как с `CODELAB_DEBUG_LLM_ERRORS=1`

#### Scenario: Режим переживает перезагрузку конфига
- **WHEN** с `CODELAB_DEBUG_LLM_ERRORS=1` конфиг перезагружается, и следующий ход получает `400`
- **THEN** запись `llm.provider_error.body` пишется и после перезагрузки

