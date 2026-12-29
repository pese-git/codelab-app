# agent-binary Specification

## Purpose
Бинарь `codelab-agent` (`apps/codelab_agent`): Dart-агент как отдельный процесс для внешних ACP-клиентов — Zed, Claude Code, codelab-app по stdio и удалённых клиентов по WebSocket. Команда `serve --stdio | --ws` собирает ядро в профиле `agent-serve` через `buildAgentCore` и обслуживает соединения `AcpAgentServer`; минимальный конфиг — флаги и переменные окружения (провайдер, модели, режим разрешений, логи; полный конфиг — этап 8), ключ провайдера и токен WebSocket в логи не попадают. Тестам клиентов бинарь даёт детерминированную модель `--llm-script` вместо провайдера (`agent-core-architecture` §15.6; `dart-agent-and-clients` §9.9). По умолчанию на обоих транспортах агент обращается к клиенту за чтением и записью файлов и выполнением команд через терминал. С флагом `--local-exec` агент работает с файлами и выполняет команды на своей машине. Оператор задаёт хотя бы один корень рабочих папок через `--workspace-root`. Запросы разрешений по-прежнему получает клиент.
## Requirements
### Requirement: Команда serve
Бинарь `codelab-agent` (`apps/codelab_agent`) SHALL обслуживать ACP-клиентов командой `serve` ровно с одним транспортом: `--stdio` или `--ws`. Ядро SHALL собираться только через `buildAgentCore` в профиле `agent-serve` (HOST-6), сервер — `AcpAgentServer` пакета `codelab_agent_acp`.

- `serve --stdio`: одно соединение через `StdioServerAcpTransport` на stdin/stdout процесса; сервер получает `localListing` на `LocalExecutionEnv`, поэтому `ls` и `search` включены; `detachGrace` — ноль (отсоединение stdio — конец процесса).
- `serve --ws [--host <host>] [--port <port>] [--token-env <VAR>]`: по умолчанию `127.0.0.1:8765` и `CODELAB_AGENT_TOKEN`; каждое принятое подключение — отдельное соединение того же сервера через `WebSocketServerAcpTransport`; без `--local-exec` capability `fileListing` выключена с причиной, `localListing` не передаётся; `detachGrace` — ноль, как у stdio: закрытие WebSocket посреди хода отменяет ход (для MVP ход без клиента не может исполнять `fs/*` и `terminal/*`; возобновление хода после переподключения — после MVP).
- `--local-exec --workspace-root <dir>…` с любым из транспортов: сервер получает `localEnv` и `workspaceRoots` вместо `localListing`, файлы и команды исполняет процесс агента (requirement «Локальное исполнение в serve»); `detachGrace` остаётся нулём.

stdout в режиме `--stdio` SHALL нести только кадры JSON-RPC: одно сообщение — одна строка UTF-8 (R-13).

#### Scenario: Ответ на initialize по stdio
- **WHEN** в stdin процесса `codelab-agent serve --stdio --llm-script test/llm_scripts/hello.json` записана строка `{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}`
- **THEN** в stdout приходит одна строка с ответом `id: 1` и `protocolVersion: 1`, а в stdout нет ничего, кроме строк JSON-RPC

#### Scenario: Ход до конца по stdio
- **WHEN** клиент процесса выполняет `initialize`, `session/new` и `session/prompt` со сценарием `hello.json`
- **THEN** приходят `agent_message_chunk` с текстом `hello` и ответ `stopReason: end_turn`

#### Scenario: Два транспорта сразу
- **WHEN** бинарь запущен с `serve --stdio --ws` или с `serve` без транспорта
- **THEN** процесс завершается с кодом `64` и текстом ошибки использования в stderr, сервер не стартует

#### Scenario: Закрытие WebSocket посреди хода отменяет ход
- **WHEN** клиент `serve --ws` закрывает соединение во время `session/prompt`, а затем новое соединение загружает сессию через `session/load` и отправляет `session/prompt`
- **THEN** прежний ход отменён без ожидания переподключения, ожидающие разрешения получили `cancelled`, и новый `session/prompt` выполняется, а не отклоняется как занятой сессией

### Requirement: Аутентификация WebSocket
`serve --ws` SHALL требовать Bearer-токен при HTTP upgrade (R-12, документ ядра §13.3). Токен — значение переменной окружения из `--token-env`; пустая или отсутствующая переменная — ошибка использования, код `64`. Запрос без upgrade SHALL получать `426`; upgrade без заголовка `Authorization: Bearer <token>` или с неверным токеном — `401` с `WWW-Authenticate: Bearer` до обмена ACP. Сравнение токена SHALL идти за постоянное время, токен НЕ SHALL попадать в лог. Путь запроса НЕ SHALL проверяться: один процесс — один endpoint, маршрут клиента и сервера совпадает (DF-07). Не-loopback `--host` SHALL давать предупреждение в лог; с `--local-exec` не-loopback `--host` SHALL быть ошибкой использования (requirement «Локальное исполнение в serve»; design.md change `add-agent-remote-exec`, D3).

#### Scenario: Подключение без токена
- **WHEN** клиент открывает WebSocket без заголовка `Authorization`
- **THEN** сервер отвечает `401` до upgrade, ни одного кадра ACP не отправляется

#### Scenario: Неверный токен
- **WHEN** клиент открывает WebSocket с `Authorization: Bearer wrong`
- **THEN** сервер отвечает `401`, а запись лога `serve.ws.unauthorized` не содержит ни присланного, ни верного токена

#### Scenario: Верный токен
- **WHEN** клиент `WebSocketAcpTransport` подключается с верным токеном к пути `/acp`
- **THEN** upgrade проходит, и `initialize` получает ответ

### Requirement: Сценарий --llm-script
Флаг `--llm-script <file.json>` SHALL заменять провайдера `ScriptedStreamFunction` из файла `{"llm": {"model": {...}, "steps": [...]}}` — формата блока `llm` фикстуры (документ ядра §14.7). Флаг SHALL быть скрыт в справке. Провайдер — `scripted`; модели каталога — `scripted/<id>` для каждого `--model`, без `--model` — модель из `llm.model`. Шаги SHALL быть общими для всех сессий процесса и расходоваться по порядку запросов, а новый процесс SHALL начинать их с первого шага; `${cwd}` SHALL подставляться рабочей папкой сессии запроса — в том числе сессии, загруженной `session/load`, — `${sessionId}` — её id. Невалидный файл — ошибка использования, код `64`, с путём поля.

Без флага `--sessions-dir` сессии SHALL храниться в памяти: capability `sessionPersistence` сужена, `initialize` объявляет `loadSession: false` без `sessionCapabilities.list`.

Скрытый в справке флаг `--sessions-dir <path>` SHALL включать журнал сессий на диске: `JsonlSessionStore` с корнем `<path>`, capability `sessionPersistence` включена, `initialize` объявляет `loadSession: true` и `sessionCapabilities.list`, а сессии, созданные одним процессом, SHALL отдаваться `session/list` и загружаться `session/load` следующим процессом с тем же `<path>`.

С `--llm-script` бинарь НЕ SHALL создавать и читать `$CODELAB_HOME` ни с `--sessions-dir`, ни без него.

#### Scenario: Рабочая папка сессии в ответе
- **WHEN** сценарий отвечает `cwd was: ${cwd}`, а клиент создаёт сессию с `cwd: "/work/demo"`
- **THEN** `agent_message_chunk` несёт `cwd was: /work/demo`

#### Scenario: Ничего не пишется в CODELAB_HOME
- **WHEN** бинарь с `--llm-script` и `CODELAB_HOME=<tmp>` проводит ход
- **THEN** каталог `<tmp>` не создан, а `initialize` объявляет `loadSession: false`

#### Scenario: Сессии сценария переживают перезапуск процесса
- **WHEN** процесс с `--llm-script` и `--sessions-dir <dir>` создаёт сессию в `<cwd>` и проводит ход, затем завершается, и новый процесс с теми же флагами получает `session/list` с `cwd: <cwd>`
- **THEN** `initialize` нового процесса объявляет `loadSession: true` и `sessionCapabilities.list`, список содержит id прежней сессии, `session/load` повторяет её историю, `$CODELAB_HOME` не создан

#### Scenario: Рабочая папка загруженной сессии
- **WHEN** новый процесс с `--sessions-dir <dir>` загружает `session/load` сессию прошлого процесса из `<cwd>`, а сценарий отвечает `cwd was: ${cwd}`
- **THEN** `agent_message_chunk` хода в этой сессии несёт `cwd was: <cwd>`

### Requirement: Логи бинаря
Логи SHALL идти в stderr и в файл JSON Lines по §12.3.1 документа ядра, если файл задан (флаг сильнее переменной, переменная сильнее конфига): `--log-file`, `CODELAB_LOG_FILE` или явно заданный ключ `logging.file` конфига. Файл: каталоги `0700`, файл `0600`, дописывание. Путь в stdout (`-`, `/dev/stdout`, `/dev/fd/1`, `/proc/self/fd/1`) и неоткрываемый путь — ошибка использования, код `64`. Файл лога по умолчанию (`$CODELAB_HOME/logs/agent.log`) без явного ключа НЕ SHALL создаваться (design.md change `add-agent-configuration`, OQ5 (а), решение пользователя 2026-10-29). Уровень — `--log-level`, `CODELAB_LOG_LEVEL`, затем `logging.level`; по умолчанию `info`.

#### Scenario: Лог в файл
- **WHEN** бинарь запущен с `--log-file <tmp>/agent.log` и проводит ход
- **THEN** файл содержит записи JSON Lines с ключами `ts`, `level`, `event` первыми, права файла — `0600`

#### Scenario: Лог в stdout запрещён
- **WHEN** бинарь запущен с `--log-file /dev/stdout`
- **THEN** процесс завершается с кодом `64` и текстом `--log-file cannot point to stdout: stdout carries the ACP protocol`

#### Scenario: Файл лога из конфига
- **WHEN** `config.yaml` задаёт `logging.file: <tmp>/a.log` и `logging.level: debug`, а флагов логов нет
- **THEN** записи уровня `debug` пишутся в `<tmp>/a.log` с правами `0600`; с флагом `--log-file <tmp>/b.log` пишется только `b.log`

### Requirement: Жизненный цикл процесса
Процесс SHALL завершаться безопасно через `AcpAgentServer.shutdown`: EOF stdin в режиме `--stdio` — код `0`; `SIGINT` — `130`; `SIGTERM` — `143` (где ОС его поддерживает); повторный сигнал во время завершения — немедленный выход с тем же кодом. Ошибка запуска вне ошибок использования (например, занятый порт) SHALL давать код `1` и текст в stderr.

#### Scenario: EOF во время хода
- **WHEN** stdin процесса закрывается, пока идёт ход
- **THEN** ход отменяется, журнал дописывается, процесс завершается с кодом `0`

#### Scenario: SIGTERM
- **WHEN** процессу `serve --ws` приходит `SIGTERM`
- **THEN** активные ходы отменяются, сокеты закрываются, код выхода — `143`

### Requirement: MCP-серверы в бинаре
`codelab-agent serve` SHALL собирать ядро с `AgentCoreServices.mcp`: `McpClientConnector` с stdio-транспортом `codelab_agent_io` и streamable HTTP на HTTP-клиенте хоста (design.md change `add-agent-mcp-client`, D3). HTTP-клиент один на процесс — тот же, что у LLM-провайдеров, — и закрывается при завершении хоста. Профиль `agent-serve` даёт capability `mcp` с транспортами `stdio` и `http`, поэтому `initialize` по `--stdio` объявляет `mcpCapabilities.http: true`.

Серверы SHALL приходить из двух источников: из `session/new.mcpServers` и из `mcp.servers` конфигурации (`CoreConfig.mcpServers`, `origin: config`) с таймаутом вызова `call_timeout` каждого сервера.

В `codelab-agent serve --ws` без `--local-exec` capability `mcp` SHALL быть выключена с причиной профиля: серверы клиента и серверы конфига пропускаются `mcp.server.skipped`, `initialize` объявляет `mcpCapabilities.http: false` — сознательное отступление от `03-Session Setup.md` (stdio MUST) ради безопасности: держатель токена WebSocket не должен запускать команды на машине агента (design.md change `add-agent-mcp-client`, D3). С `--local-exec` держатель токена уже исполняет команды на машине агента, поэтому capability `mcp` по WebSocket НЕ SHALL выключаться: серверы клиента и конфигурации подключаются так же, как по `--stdio`, а `initialize` объявляет `mcpCapabilities.http: true` (design.md change `add-agent-remote-exec`, D5, Q3). Завершение процесса агента (EOF stdin для `--stdio`, сигнал) SHALL закрывать сессии и тем самым завершать процессы stdio-серверов не позже 10 с.

#### Scenario: Реальный stdio-сервер
- **WHEN** `codelab-agent serve --stdio --llm-script <сценарий>` получает `session/new` с fake stdio-сервером (`fake_mcp_stdio_server.dart`), модель вызывает `mcp__fake__echo {"text":"hi"}`, клиент одобряет вызов
- **THEN** `tool_call_update` — `completed` с `hi`, а после закрытия stdin агента процесс сервера с записанным pid не жив не позже 10 с (E-02, R-24; `apps/codelab_agent/test/mcp_stdio_process_test.dart`)

#### Scenario: Сервер из конфигурации
- **WHEN** `codelab-agent serve --stdio --llm-script <сценарий> --config <tmp>/c.yaml`, где `c.yaml` объявляет fake stdio-сервер `fake`, получает `session/new` без `mcpServers`, а модель вызывает `mcp__fake__echo`
- **THEN** после одобрения `tool_call_update` — `completed` с `hi`, а после закрытия stdin процесс сервера не жив не позже 10 с (E-02, часть конфигурации; `apps/codelab_agent/test/config_mcp_servers_test.dart`)

#### Scenario: HTTP-сервер из конфигурации
- **WHEN** хост собран из конфига с сервером `type: http`, а HTTP-клиент хоста — `MockClient` над `FakeMcpServer`
- **THEN** инструмент сервера доступен модели с первого хода и вызывается (E-03, часть конфигурации; `apps/codelab_agent/test/agent_host_config_test.dart`)

#### Scenario: WS-профиль не запускает MCP-серверы
- **WHEN** `codelab-agent serve --ws` без `--local-exec` с stdio-сервером в `mcp.servers` конфига получает `session/new` со stdio-сервером в `mcpServers`
- **THEN** ответ успешен, ни один процесс сервера не запущен, лог `mcp.server.skipped` с причиной профиля для обоих, `initialize` этого соединения объявляет `mcpCapabilities.http: false`

#### Scenario: MCP по WebSocket с локальным исполнением
- **WHEN** `codelab-agent serve --ws --local-exec --workspace-root <tmp> --llm-script <сценарий> --config <tmp>/c.yaml`, где `c.yaml` объявляет fake stdio-сервер `fake`, получает `session/new` с `cwd: <tmp>` и без `mcpServers`, а модель вызывает `mcp__fake__echo`
- **THEN** `initialize` объявляет `mcpCapabilities.http: true`, после одобрения `tool_call_update` — `completed` с `hi`, а после `SIGTERM` процесс сервера не жив не позже 10 с

#### Scenario: Возможности MCP в initialize
- **WHEN** бинарь `serve --stdio` отвечает на `initialize`
- **THEN** `agentCapabilities.mcpCapabilities` — `{"http": true, "sse": false}`

### Requirement: Конфиг бинаря из файлов, окружения и флагов
`codelab-agent serve` SHALL собирать ядро из результата `ConfigLoader` (capability `agent-configuration`). Слои конфигурации:
- проектные слои — для корня запуска, канонического текущего каталога процесса;
- флаги и переменные этапа 4 — слои окружения и флагов:
  - `--provider openai-compatible|anthropic` и `--base-url <url>` задают провайдера с id `cli`. `api_key_env: CODELAB_API_KEY` SHALL ставиться, только если `CODELAB_API_KEY` задана и непуста: без неё запросы идут без ключа, как на этапе 4 (Ollama, LM Studio), и предупреждения `config.provider.key_missing` нет (решение пользователя 2026-10-30);
  - слой флагов SHALL заменять `providers.cli` целиком, а не сливаться с ним по полям: `headers`, `api_key_env`, `api_key_secret` и модели провайдера `cli` из файлов НЕ SHALL уходить на адрес `--base-url` (решение пользователя 2026-10-30);
  - повторяемый `--model <id>` (или `CODELAB_MODEL`) с `--provider` задаёт модели `cli/<id>`, первая — модель по умолчанию;
  - `--model <provider>/<model>` без `--provider` SHALL выбирать модель по умолчанию из конфига (`agent.default_model`); повтор `--model` без `--provider` — ошибка использования;
  - `--model <id>` без косой черты и без `--provider` — ошибка использования `--model needs <provider>/<model> without --provider`;
  - `--permission-mode` / `CODELAB_PERMISSION_MODE` — `permissions.mode`, `autopilot` — только флагом;
  - `--max-steps <n>` / `CODELAB_MAX_STEPS` — `budget.max_steps`; не целое `n ≥ 1` — ошибка использования (флаг) или проблема конфига (переменная);
  - `--config <path>` / `CODELAB_CONFIG` — дополнительный файл с приоритетом выше `config.local.yaml`, флаг сильнее переменной. `--config` МОЖЕТ быть относительным и разрешается от текущего каталога процесса. `CODELAB_CONFIG` SHALL быть абсолютным путём: относительный — ошибка использования, текст называет переменную `CODELAB_CONFIG` (решение пользователя 2026-10-30; относительный путь считался бы от корня проекта, а слой `--config` не подчиняется доверию CFG-3, и склонированный репозиторий обошёл бы его). Явно названный, но отсутствующий файл — проблема конфига `cannot read the file` с источником `--config` или `CODELAB_CONFIG` и код `64`.

Каталог моделей SHALL содержать модели всех провайдеров конфигурации, а запросы SHALL маршрутизироваться по провайдеру модели. Сессии SHALL храниться в `JsonlSessionStore` под `sessions.dir` (по умолчанию `$CODELAB_HOME/sessions`) с политикой `sessions.fsync`. Исключение — сценарий `--llm-script`: журнал SHALL вестись только по `--sessions-dir` (без него — в памяти), а явно заданные `sessions.dir` и `sessions.fsync` из `--config` НЕ SHALL применяться и SHALL давать по предупреждению `config.key.not_applied {key, source}` (решение пользователя 2026-10-30): сценарий не трогает `$CODELAB_HOME` и пользовательские журналы. Сужение `profile.agent-serve.*` SHALL применяться к профилю; расширение профиля SHALL быть ошибкой конфига.

Невалидный конфиг SHALL завершать процесс кодом `64` до старта транспорта. В stderr и в лог `serve.config.invalid` SHALL выводиться каждая проблема с файлом, строкой, столбцом и путём ключа. Отсутствие любой модели (ни провайдера с моделью в слоях конфига, ни `--provider` с `--model`, ни `--llm-script`) SHALL быть проблемой `agent.default_model: no model is configured; add a provider with at least one model` с событием `config.model.none`; провайдер с моделью без `agent.default_model` — валидный конфиг, модель новой сессии выбирается требованием `agent-runtime` «Модель новой сессии». Бинарь без `--llm-script` SHALL передавать ядру файловую память последней модели `$CODELAB_HOME/state/last-model.json` (`agent-runtime` «Последняя выбранная модель»). Неизвестная переменная `CODELAB_*` SHALL давать предупреждение в лог. Значения `CODELAB_API_KEY`, ключей из `api_key_env` и подстановок `${ENV}` НЕ SHALL попадать в лог, текст ошибок и строковое представление опций.

С `--llm-script` бинарь НЕ SHALL читать `$CODELAB_HOME/config.yaml`, проектные слои и не искать `codelab.toml`; `--config` SHALL читаться.

Ошибки использования SHALL завершать процесс кодом `64` с текстом в stderr: неизвестный флаг, неизвестный режим, `--provider` вместе с `--llm-script`, `--sessions-dir` без `--llm-script`, `--config` с расширением `.toml`, относительный `CODELAB_CONFIG`, `--model` без косой черты без `--provider`, повтор `--model` без `--provider`.

#### Scenario: Битый конфиг не доходит до первого хода
- **WHEN** `<cwd>/.codelab/config.yaml` содержит в строке 3 неизвестный ключ, а бинарь запускается `serve --stdio`
- **THEN** процесс завершается с кодом `64` до чтения stdin, stderr содержит `config.yaml:3:` и путь ключа (`codelab_agent_io/test/config/config_loader_test.dart: invalid config reports key path and line`; процессный тест бинаря)

#### Scenario: Флаги этапа 4 без файлов
- **WHEN** бинарь запущен с `--provider openai-compatible --base-url http://localhost:4000 --model gpt-5 --model gpt-4` в каталоге без файлов конфига
- **THEN** опция `model` новой сессии содержит `cli/gpt-5` и `cli/gpt-4`, текущее значение — `cli/gpt-5`

#### Scenario: Модель из конфига
- **WHEN** `config.yaml` объявляет провайдеров `openai` и `anthropic`, а бинарь запущен с `--model anthropic/claude-sonnet-4` без `--provider`
- **THEN** модель новой сессии — `anthropic/claude-sonnet-4`, опция `model` содержит модели обоих провайдеров, запрос уходит на `base_url` провайдера `anthropic`

#### Scenario: Провайдер флагов без ключа
- **WHEN** бинарь запущен с `--provider openai-compatible --base-url http://localhost:11434/v1 --model llama3` без `CODELAB_API_KEY` (во втором варианте — `CODELAB_API_KEY=""`)
- **THEN** загрузка успешна без предупреждения `config.provider.key_missing`, ход уходит на `base_url` без заголовка авторизации

#### Scenario: Флаги заменяют providers.cli целиком
- **WHEN** `$CODELAB_HOME/config.yaml` объявляет `providers.cli` с `base_url: https://a.example`, `headers.X-Token: "${T}"` и моделью `m1`, а бинарь запущен с `--provider openai-compatible --base-url http://localhost:4000 --model gpt-5`
- **THEN** запрос уходит на `http://localhost:4000` без заголовка `X-Token`, опция `model` содержит `cli/gpt-5` и не содержит `cli/m1`

#### Scenario: Ошибки --model без --provider
- **WHEN** бинарь запущен с `--model gpt` без `--provider`; во втором варианте — с `--model a/x --model b/y` без `--provider`
- **THEN** в обоих вариантах код `64` и текст ошибки использования в stderr до загрузки конфига

#### Scenario: Нет ни одной модели
- **WHEN** бинарь запущен `serve --stdio` без `--provider`, без `--llm-script`, а ни один слой не объявляет провайдера с моделью
- **THEN** код `64`, stderr содержит `agent.default_model: no model is configured; add a provider with at least one model`

#### Scenario: Провайдер без модели по умолчанию
- **WHEN** `config.yaml` объявляет только провайдера `gw` с моделью `m` без `agent.default_model`, а бинарь запущен `serve --stdio`
- **THEN** транспорт стартует, `session/new` возвращает опцию `model` с `currentValue` `gw/m`

#### Scenario: Относительный CODELAB_CONFIG
- **WHEN** бинарь запущен с `CODELAB_CONFIG=.codelab/extra.yaml`
- **THEN** код `64`, stderr называет `CODELAB_CONFIG` и требование абсолютного пути, файл не читается; тот же путь через `--config .codelab/extra.yaml` читается от текущего каталога процесса

#### Scenario: Явно названный файл отсутствует
- **WHEN** бинарь запущен с `--config <tmp>/missing.yaml`
- **THEN** код `64` до старта транспорта, stderr содержит `--config` и `cannot read the file`

#### Scenario: Журналы сценария не берутся из конфига
- **WHEN** бинарь запущен с `--llm-script hello.json --config <tmp>/c.yaml`, где `c.yaml` задаёт `sessions.dir: <tmp>/s` и `sessions.fsync: always`
- **THEN** каталог `<tmp>/s` не создаётся, журнал ведётся в памяти, лог содержит два `config.key.not_applied` с ключами `sessions.dir` и `sessions.fsync`; с `--sessions-dir <tmp>/d` журнал пишется в `<tmp>/d`

#### Scenario: Ключ не попадает в лог
- **WHEN** бинарь запущен с `CODELAB_API_KEY=sk-test-secret`, `--log-level debug` и `--log-file <tmp>`
- **THEN** ни stderr, ни файл лога не содержат строки `sk-test-secret`

#### Scenario: Провайдер вместе со сценарием
- **WHEN** бинарь запущен с `--provider anthropic --llm-script hello.json`
- **THEN** процесс завершается с кодом `64` и сообщением о взаимоисключающих флагах

#### Scenario: Каталог журналов без сценария
- **WHEN** бинарь запущен с `--provider anthropic --model claude --sessions-dir /tmp/sessions`
- **THEN** процесс завершается с кодом `64` и сообщением, что `--sessions-dir` требует `--llm-script`

#### Scenario: Сценарий не читает конфиг пользователя
- **WHEN** бинарь запущен с `--llm-script hello.json` и `CODELAB_HOME=<tmp>`, где `config.yaml` невалиден
- **THEN** ход проходит, каталог `<tmp>` не изменён

### Requirement: Подкоманда config бинаря
`codelab-agent config path|get|set|unset|check`, `codelab-agent provider add|list|remove` и `codelab-agent mcp add|list|remove` SHALL работать без запуска сервера, без открытия транспорта и без чтения stdin. Исключение — `provider add --api-key-stdin`: он читает ключ из stdin. Тексты, правила и коды выхода — общая реализация `ConfigCommands`, `ProviderCommands` и `McpServerCommands` (capability `agent-configuration`, требования «Подкоманда config check» и «Подкоманды записи и чтения конфига»). Флагов `serve` у этих команд нет; окружение, включая `CODELAB_CONFIG` и `CODELAB_PROVIDER_*`, учитывается.

Ошибкой использования с кодом `64` и справкой команды в stderr SHALL завершаться:
- `codelab-agent config`, `provider` или `mcp` без подкоманды;
- неизвестная подкоманда (в том числе `config migrate`);
- лишние или недостающие аргументы;
- ошибка разбора аргументов: неизвестный флаг, флаг без значения.

Присланные слова argv НЕ SHALL цитироваться в stderr у `config set`, `config unset`, `provider` и `mcp` (design.md change `add-config-writer-and-reload`, D6): ошибка разбора печатает фиксированную фразу `invalid arguments for config set` (`… config unset`, `… provider`, `… mcp`), неизвестная подкоманда и лишние аргументы — `unknown <cmd> arguments (<n>)`, где `<n>` — число лишних слов. У `config check|path|get` ошибка разбора МОЖЕТ печатать причину `package:args`.

Общая справка бинаря (`serveUsage`, печатается при ошибке использования `serve`) SHALL упоминать `config`, `provider` и `mcp`.

#### Scenario: Проверка без сервера
- **WHEN** запускается `codelab-agent config check` в каталоге с валидным `config.yaml`
- **THEN** stdout заканчивается `Config: valid`, код `0`, процесс не открывает транспорт ACP

#### Scenario: Запись без сервера
- **WHEN** запускается `codelab-agent config set budget.max_steps 10`
- **THEN** код `0`, `$CODELAB_HOME/config.yaml` содержит `max_steps: 10`, комментарии файла сохранены, транспорт ACP не открыт

#### Scenario: Неизвестная подкоманда
- **WHEN** запускается `codelab-agent config migrate` или `codelab-agent mcp frob`
- **THEN** код `64`, в stderr — справка соответствующей команды; файлы конфига не изменены

#### Scenario: Ошибка разбора аргументов config
- **WHEN** запускается `codelab-agent config check --bogus` или `codelab-agent config check --cwd` без значения
- **THEN** код `64`, stderr содержит причину и справку команды `config`, stdout пуст

#### Scenario: Ошибка разбора аргументов записи не цитирует argv
- **WHEN** запускается `codelab-agent config set budget.max_steps --sk-1`, `codelab-agent provider add gw --api-key sk-1` или `codelab-agent mcp frob`
- **THEN** код `64`, stdout пуст, stderr содержит соответственно `invalid arguments for config set`, `invalid arguments for provider`, `unknown mcp arguments (1)` и справку команды; ни `sk-1`, ни `frob` в stderr нет

#### Scenario: Общая справка называет подкоманды
- **WHEN** бинарь запущен с неизвестным флагом `serve`, например `codelab-agent serve --stdio --bogus`
- **THEN** код `64`, справка в stderr содержит `config`, `provider` и `mcp`

### Requirement: Файлы проекта в бинаре
`codelab-agent serve --stdio` SHALL передавать ядру `ProjectFilesLoader` из `codelab_agent_io` в `AgentCoreServices.projectFiles` (design.md change `add-agent-project-files`, D16). Пользовательская область — `$CODELAB_HOME` процесса. С `--llm-script` пользовательская область НЕ SHALL читаться, а проект SHALL считаться недоверенным (глобальный слой не читается); контекст проекта (`AGENTS.md` дерева `cwd`) SHALL читаться.

`codelab-agent serve --ws` без `--local-exec` НЕ SHALL передавать загрузчик (решение пользователя 2026-10-30; D2, D16): клиент WebSocket выбирает `cwd` и может быть на другой машине, а чтение шло бы с файловой системы машины агента и отдавало бы удалённому клиенту инструкции любого каталога этой машины. Поэтому по WebSocket не читаются ни файлы проекта (`AGENTS.md`/`CLAUDE.md`, `.codelab/prompts`, `.codelab/agents`), ни файлы `$CODELAB_HOME` (`AGENTS.md`, `prompts/`, `agents/`). Это сужение по транспорту, как у MCP (`mcp.server.skipped`, design.md change `add-agent-mcp-client`, D3): хост SHALL один раз при запуске писать событие `project_files.skipped` (info) с полями `transport: ws` и `reason: "project files are not read over WebSocket"`.

`codelab-agent serve --ws --local-exec` SHALL передавать загрузчик по тем же правилам, что `--stdio` (в том числе правила `--llm-script`), и НЕ SHALL писать `project_files.skipped`: `cwd` сессии ограничен корнями `--workspace-root`, которые задал оператор машины агента, а файлы и команды сессии и так исполняются на этой машине (design.md change `add-agent-remote-exec`, D2, D5).

#### Scenario: Шаблон пользователя
- **WHEN** `AgentHost.build` для `--stdio` получает временный `CODELAB_HOME` с `prompts/review.md` и создаёт сессию
- **THEN** `session.commands` содержит `review`

#### Scenario: Сценарий не читает CODELAB_HOME
- **WHEN** `serve --stdio --llm-script` запускается во временном `cwd` с `AGENTS.md`, а `CODELAB_HOME` содержит `prompts/review.md` и `AGENTS.md`
- **THEN** лог `project_context.loaded` называет только `AGENTS.md` из `cwd`, а `available_commands_update` после `session/new` содержит только встроенные команды сессии, без шаблона `review`

#### Scenario: WebSocket не читает файлы проекта
- **WHEN** `AgentHost.build` для `--ws` без `--local-exec` получает временный `CODELAB_HOME` с `AGENTS.md`, а сессия создаётся в `cwd` с `AGENTS.md`
- **THEN** `AgentCoreServices.projectFiles` равен `null`, системный промпт не содержит секции `project_context`, лог содержит одно событие `project_files.skipped` с `transport: ws` и не содержит `project_context.loaded`

#### Scenario: WebSocket с локальным исполнением читает файлы проекта
- **WHEN** `AgentHost.build` для `--ws --local-exec --workspace-root <tmp>` создаёт сессию в `<tmp>` с `AGENTS.md`
- **THEN** `AgentCoreServices.projectFiles` задан, системный промпт содержит секцию `project_context` с текстом файла, события `project_files.skipped` нет

### Requirement: Хранилище секретов в бинаре
`AgentHost.build` SHALL создавать одно хранилище по `secrets.backend` загруженного конфига и окружению процесса, а над ним — один `SecretResolver` на процесс. Резолвер SHALL передаваться в функцию модели (`createRoutedStreamFunction`) и в `AgentCoreServices.secrets` (design.md, D11).
- **`--debug-secrets`** — флаг `serve` без значения; он и `CODELAB_DEBUG_SECRETS=1` включают режим отладки резолвера (capability `agent-secrets`, «Диагностика обращений к секретам»). Режим НЕ SHALL менять уровень лога.
- **`secrets.backend: keychain`** — проблема конфигурации «not supported yet» (capability `agent-secrets`): `serve` завершается кодом `64` до старта транспорта.
- **`--llm-script`** SHALL использовать бэкенд `env` независимо от `secrets.backend`: `secrets.yaml` не читается, событие выбора — `secrets.backend.selected {backend: env, reason: forced by --llm-script}`.
- **`secrets.backend: file`** SHALL давать при каждом старте предупреждение `secrets.backend.plaintext {path}` в лог и stderr.
- **`serve --ws`** SHALL разрешать ключи провайдеров так же, как `--stdio`.

Значения секретов НЕ SHALL попадать в stdout, stderr, лог, журнал сессии и кадры ACP.

#### Scenario: Ключ провайдера из переменной переопределения
- **WHEN** `codelab-agent serve --stdio` запускается с конфигом `providers.p.api_key_secret: codelab/p`, `CODELAB_SECRET_CODELAB_P=sk-test-0123456789abcdef` и локальным HTTP-сервером провайдера в тесте
- **THEN** запрос к серверу несёт ключ, а stdout, stderr и файл лога не содержат `sk-test-0123456789abcdef`

#### Scenario: Секрет не задан — ошибка хода
- **WHEN** тот же конфиг без переменной, `secrets.backend: env`, клиент выполняет `session/prompt` с моделью `p/<model>`
- **THEN** ответ `session/prompt` — JSON-RPC ошибка, текст которой содержит `API key secret codelab/p is not set. Run: codelab secret set codelab/p`; процесс продолжает работать

#### Scenario: Режим отладки секретов
- **WHEN** тот же запуск с `--debug-secrets` и переменной `CODELAB_SECRET_CODELAB_P`
- **THEN** лог содержит `secrets.lookup` с `name: codelab/p`, `source: env`, `found: true` и не содержит значения

#### Scenario: Бэкенд file при старте
- **WHEN** `serve --stdio` запускается с глобальным `secrets.backend: file` во временном `CODELAB_HOME`
- **THEN** лог содержит `secrets.backend.plaintext` с путём `<CODELAB_HOME>/secrets.yaml`, файл не создан, процесс работает

#### Scenario: Сценарий не читает secrets.yaml
- **WHEN** `serve --stdio --llm-script <file>` запускается с `--config`, где `secrets.backend: file`, а в `CODELAB_HOME` лежит `secrets.yaml`
- **THEN** процесс стартует, ход сценария выполняется, файл не открывается, лог содержит `secrets.backend.selected` с `backend: env` и `reason: forced by --llm-script`

### Requirement: Подкоманда secret бинаря
`codelab-agent secret set|delete|list|migrate` SHALL работать без запуска сервера и без открытия транспорта. Тексты, правила и коды выхода даёт общая реализация `SecretCommands` (capability `agent-secrets`, «Подкоманды secret»). Разбор аргументов — `apps/codelab_agent/lib/src/cli/secret_cli.dart`. `codelab-agent secret` без подкоманды или с неизвестной подкомандой SHALL завершаться кодом `64`, сообщением `codelab-agent: secret needs a subcommand: set, delete, list or migrate` и справкой `secret` в stderr; ошибка разбора argv — кодом `64`, сообщением `codelab-agent: invalid arguments for secret` без присланных слов и справкой `secret`. Ошибки использования из `SecretCommands` (неверное имя, значение аргументом) бинарь SHALL дополнять справкой `secret`, ошибки значения — нет. Справка `secret` называет `codelab-agent`. Общая справка бинаря SHALL упоминать `secret set|delete|list|migrate`. Справка `secret` и справка `serve` (отдельного флага `--help` у `serve` нет: справка печатается в stderr при ошибке использования) SHALL содержать строку `Note: before 1.0, tool output, prompts and session logs are not redacted: secrets they contain reach the model provider and session files as is.` (решение пользователя 2026-11-04 R8-7; design.md change `add-config-literal-secrets-and-migrate`, D13). `secret migrate [--all | [--project] [--local]] [--cwd <dir>] [--dry-run] [--force]` SHALL разбираться в `secret_cli.dart` и вызывать `SecretCommands.migrate` (capability `agent-secrets`, «Подкоманда secret migrate»; design.md change `add-config-literal-secrets-and-migrate`, D7); `--project` и `--local` вместе допустимы; позиционные аргументы и `--all` вместе с любым из `--project`, `--local` — код `64`. stdin SHALL читаться только подкомандой `set`.

#### Scenario: Неизвестная подкоманда
- **WHEN** запускается `codelab-agent secret show codelab/openai`
- **THEN** код `64`, stderr содержит `secret needs a subcommand` и справку `secret`, не содержит `codelab/openai`, stdout пуст, хранилище не вызывалось

#### Scenario: list с бэкендом env
- **WHEN** запускается `codelab-agent secret list` с `secrets.backend: env` во временном `CODELAB_HOME`
- **THEN** первая строка stdout — `Backend: env`, код `0`

#### Scenario: Секрет из файла переносится
- **WHEN** `codelab-agent serve --stdio` с литеральным `providers.lm.api_key` стартует, а лог содержит `config.secret.in_file` с текстом `codelab secret migrate` без значения; затем выполняется `codelab-agent secret migrate` с `secrets.backend: file` и `serve` перезапускается
- **THEN** миграция — код `0`; после перезапуска предупреждения нет, а ход провайдера `lm` получает ключ из хранилища

#### Scenario: Предупреждение о 1.0 в справке
- **WHEN** запускаются `codelab-agent serve` без аргументов и `codelab-agent secret` без подкоманды
- **THEN** обе завершаются кодом `64`; stderr каждой со справкой содержит строку `Note: before 1.0, tool output, prompts and session logs are not redacted: secrets they contain reach the model provider and session files as is.`

### Requirement: Флаги предконфигурации провайдера
`codelab-agent serve` SHALL принимать `--provider-type <kind>` и `--provider-config <json | @путь>` (путь — относительно текущего каталога процесса). Они задают предконфигурацию провайдера слоем флагов по правилам capability `agent-configuration`, «Предконфигурация провайдера из окружения», и затеняют переменные `CODELAB_PROVIDER_*` (design.md change `add-config-writer-and-reload`, D3; CFG-12).

Ошибка использования, код `64`, до старта транспорта:
- задан только один из двух флагов;
- флаги сочетаются с `--provider` или `--base-url` (текст `--provider-type cannot be combined with --provider`);
- файл `@путь` не читается.

Значение `--provider-config` НЕ SHALL попадать в лог, stderr и строковое представление опций. Справка `serve` SHALL рекомендовать форму `@путь`: JSON в argv виден другим пользователям через `ps`. Литеральный секретный заголовок в JSON флага — проблема `inlineSecret` (capability `agent-configuration`, «Предконфигурация провайдера из окружения»).

Внутри слоя флагов предконфигурация SHALL применяться первой, `--model` — после неё.

#### Scenario: Флаги затеняют переменные
- **WHEN** окружение задаёт `CODELAB_PROVIDER_TYPE` и `CODELAB_PROVIDER_CONFIG` провайдера `env`, а запуск — `--provider-type anthropic --provider-config @p.json` с провайдером `a`
- **THEN** каталог содержит модели `a`, но не `env`; лог содержит `config.preconfig.shadowed {by: "flags"}`

#### Scenario: Сочетание с --provider
- **WHEN** запуск — `serve --stdio --provider openai-compatible --base-url http://x --model m --provider-type anthropic --provider-config '{…}'`
- **THEN** код `64` до чтения stdin, stderr содержит `--provider-type cannot be combined with --provider`

### Requirement: Перезагрузка конфига в serve
`codelab-agent serve --stdio` и `serve --ws` SHALL передавать ядру `FileConfigSource` корня запуска с окружением и флагами процесса и `modelsFor` над той же функцией модели и каталогом, что при старте (design.md change `add-config-writer-and-reload`, D13). Начальные `streamFunction` и `services.models` SHALL браться из одного вызова `modelsFor`. Оба хоста SHALL передавать `AgentCoreServices.agentConfigPaths` (PERM-11, D8). `serve --ws` SHALL собирать ядро с `configCommand: false`: команда `/config` по WebSocket не объявляется и не исполняется (R0-3), а перезагрузка по наблюдателю работает. При `config.watch: false` источник SHALL создаваться без наблюдателя. Со сценарием `--llm-script` источник НЕ SHALL передаваться. Источник SHALL закрываться после `runtime.dispose()` при остановке процесса.

#### Scenario: Правка конфига работающего агента
- **WHEN** `serve --stdio` работает с открытой сессией, и в `$CODELAB_HOME/config.yaml` добавляется модель провайдера
- **THEN** клиент получает `config_option_update` с новой моделью не позже 5 с, процесс не перезапускался (`config_reload_process_test.dart`)

#### Scenario: Битая правка
- **WHEN** в работающий `serve --stdio` приходит ручная правка с `budget.max_steps: 0`
- **THEN** клиент не получает кадров, лог содержит `config.reload.failed` с файлом, строкой и ключом, следующий ход работает по прежнему конфигу

#### Scenario: WebSocket без /config
- **WHEN** клиент подключается к `serve --ws` и создаёт сессию
- **THEN** `available_commands_update` не содержит `config` и `mcp`; промпт `/config check` получает ответ `Unknown command: /config. Run /help to list commands.` без запроса к модели (`agent_host_ws_commands_test.dart`; capability `agent-slash-commands`, «Неизвестная команда»)

#### Scenario: Сценарий без перезагрузки
- **WHEN** `serve --stdio --llm-script s.yaml` работает, и меняется `--config` файл
- **THEN** перезагрузки нет, команды `config` в `available_commands_update` нет

### Requirement: Флаги stdin у mcp add бинаря
`codelab-agent mcp add` SHALL разбирать флаги `--header-stdin <Name>`, `--header-scheme <Scheme>` и `--env-stdin <NAME>` и вызывать `McpServerCommands` (capability `agent-configuration`, «Значение заголовка или переменной mcp add из stdin»; design.md change `add-config-literal-secrets-and-migrate`, D11). Справка `mcp` SHALL перечислять эти флаги; stdin SHALL читаться только при одном из флагов `-stdin`. Ошибка разбора argv НЕ SHALL цитировать присланные слова.

#### Scenario: Переменная из stdin
- **WHEN** `secrets.backend: file`, вызывается `codelab-agent mcp add gh --type stdio --command gh-mcp --env-stdin GITHUB_TOKEN`, в stdin — значение токена
- **THEN** код `0`; хранилище содержит `codelab/mcp/gh/github_token`; файл содержит `GITHUB_TOKEN: '${secret:codelab/mcp/gh/github_token}'`; значение не напечатано

### Requirement: Проектный конфиг сессий в serve
`codelab-agent serve --stdio` (кроме прогона `--llm-script`) SHALL передавать ядру порт `ProjectConfigLoader` — источник `serveConfigSource` с теми же окружением, флагами, `--config` и закреплённым доверием. Сессия вне корня запуска тогда получает конфигурацию и функцию модели своей папки (флаги запуска входят в её слои) (spec agent-runtime «Конфигурация сессии вне корня запуска»; design.md change `require-project-folder`, D21). Корень запуска по-прежнему задаёт ключи процесса (`HostSettings`). `serve --ws` без `--local-exec` порт НЕ SHALL передавать: по WebSocket `cwd` называет клиент, а проектные файлы бинарь по WebSocket не читает (requirement «Файлы проекта в бинаре»; design.md, Q18 (a)); сессия вне корня получает `withoutProject` и лог `config.session.outside_root`, как раньше. `serve --ws --local-exec` (кроме прогона `--llm-script`) SHALL передавать порт так же, как `--stdio`: `cwd` сессии лежит внутри корней `--workspace-root` (design.md change `add-agent-remote-exec`, D5).

#### Scenario: serve обслуживает сессию другой папки
- **WHEN** `codelab-agent serve --stdio` запущен в `/A`, доверенный проект `/B` задаёт `budget.max_steps: 3`, и клиент создаёт сессию с `cwd: /B`
- **THEN** бюджет хода этой сессии — 3 шага, а флаги запуска (`--model`, `--provider`) по-прежнему действуют как слой флагов

#### Scenario: serve --ws не читает конфиг папки клиента
- **WHEN** `codelab-agent serve --ws` без `--local-exec` запущен в `/A`, доверенный проект `/B` на машине агента задаёт `budget.max_steps: 3`, и клиент создаёт сессию с `cwd: /B`
- **THEN** проектные слои `/B` не читаются: сессия получает `withoutProject`, лог `config.session.outside_root`

#### Scenario: serve --ws --local-exec читает конфиг папки сессии
- **WHEN** `codelab-agent serve --ws --local-exec --workspace-root /B` запущен в `/A`, доверенный проект `/B` задаёт `budget.max_steps: 3`, и клиент создаёт сессию с `cwd: /B`
- **THEN** бюджет хода этой сессии — 3 шага

### Requirement: Рабочий каталог бинаря вне модели путей
`codelab-agent serve` SHALL проверять текущий каталог процесса `HostPaths.toCore` варианта ОС (`localHostPaths`) до загрузки конфига, создания логгера и сборки ядра (design.md change `unify-host-paths`, D6 «Рабочий каталог хоста»). Отказ SHALL завершать процесс кодом `64` со строкой stderr `codelab-agent: the working directory is not supported: <причина>`, где причина — `UNC and device paths` для `unc` и `device`, `invalid Windows path segment` для `invalidSegment`, иначе `not an absolute path`. Путь в сообщение НЕ SHALL попадать. Процесс НЕ SHALL завершаться необработанным `ArgumentError` конструктора `LocalExecutionEnv`.

#### Scenario: Запуск из UNC-каталога
- **WHEN** на Windows `codelab-agent serve --stdio` запускается с текущим каталогом `\\server\share\proj`
- **THEN** код выхода `64`, stderr содержит `codelab-agent: the working directory is not supported: UNC and device paths`, конфиг не читается, транспорт не открывается (проверка — чистая функция над строкой каталога с `HostPaths.windows`, тест идёт на Linux; настоящий UNC-каталог — ручная приёмка, задача 4.12)

#### Scenario: Обычный каталог
- **WHEN** `codelab-agent serve --stdio` запускается из `C:\work\proj` на Windows или из `/work/proj` на POSIX
- **THEN** проверка проходит, и запуск идёт как раньше

### Requirement: Режим диагностики ошибок провайдера в бинаре
Флаг `serve --debug-llm-errors` (без значения) и переменная `CODELAB_DEBUG_LLM_ERRORS=1` SHALL включать `CoreLlmServices.logProviderErrorBodies` у сервисов LLM бинаря (capability `agent-llm`, «Тело HTTP-ошибки провайдера в режиме диагностики»; design.md change `log-provider-error-body`, D3). Без флага и переменной режим SHALL быть выключен. Режим НЕ SHALL менять уровень лога. Справка флага SHALL говорить, что тело ответа может содержать фрагменты запроса.

Записи `llm.provider_error` и `llm.provider_error.body` SHALL идти в те же приёмники, что весь лог бинаря: stderr и файл JSON Lines, если он задан `--log-file`, `CODELAB_LOG_FILE` или `logging.file` (requirement «Логи бинаря»). Своего файла режим НЕ SHALL создавать.

Если режим включён, бинарь SHALL при старте писать одну запись `llm.provider_error.body_enabled` уровня `warning` без полей со значениями.

Переменная `CODELAB_DEBUG_LLM_ERRORS` SHALL входить в список известных переменных загрузчика: она НЕ SHALL давать предупреждение `config.env.unknown`.

#### Scenario: Режим выключен по умолчанию
- **WHEN** `codelab-agent serve --stdio --log-level debug` проводит ход, на который провайдер отвечает `400` с маркером в `metadata.raw`
- **THEN** stderr содержит запись `llm.provider_error` и не содержит маркера; записи `llm.provider_error.body` нет

#### Scenario: Флаг включает тело
- **WHEN** тот же ход с `--debug-llm-errors` и уровнем лога по умолчанию (`info`)
- **THEN** stderr содержит одну запись `llm.provider_error.body_enabled` при старте и запись `llm.provider_error.body` с маркером после маскирования

#### Scenario: Тело в файле лога
- **WHEN** бинарь запущен с `--debug-llm-errors --log-file <tmp>/agent.log`, и провайдер отвечает `400`
- **THEN** `<tmp>/agent.log` (права `0600`) содержит строку JSON Lines с `"event":"llm.provider_error.body"`; других файлов в `$CODELAB_HOME/logs` не создано

#### Scenario: Переменная без предупреждения
- **WHEN** бинарь запущен с `CODELAB_DEBUG_LLM_ERRORS=1`
- **THEN** режим включён, записи `config.env.unknown` о `CODELAB_DEBUG_LLM_ERRORS` нет

### Requirement: Локальное исполнение в serve
`codelab-agent serve` SHALL принимать флаг `--local-exec` с любым транспортом (`--stdio` или `--ws`) и повторяемый флаг `--workspace-root <dir>` (design.md change `add-agent-remote-exec`, D1, D2). С `--local-exec` хост SHALL передавать серверу `AcpServerConfig.localEnv` — фабрику `LocalExecutionEnv` по `cwd` сессии — и `AcpServerConfig.workspaceRoots`, `shellThroughClient` SHALL оставаться `false`, а `localListing` НЕ SHALL передаваться. Тогда файлы, команды, листинг и поиск исполняет процесс агента, и запросы `fs/*` и `terminal/*` клиенту НЕ SHALL отправляться, даже если клиент их объявил (agent-acp-server «Локальное окружение сессии от хоста»). Gate сессии SHALL оставаться `AcpPermissionGate`: вопрос о разрешении уходит клиенту `session/request_permission`. Без `--local-exec` выбор стороны исполнения остаётся прежним.

Ошибки использования (код `64`, текст в stderr, до загрузки ядра и до старта транспорта):
- `--local-exec` без `--workspace-root`: `--local-exec needs at least one --workspace-root`;
- `--workspace-root` без `--local-exec`: `--workspace-root requires --local-exec`;
- корень, которого нет или который не каталог: `--workspace-root <путь>: not a directory`.

Относительный корень SHALL разрешаться от текущего каталога процесса. Каждый корень SHALL раскрываться (символические ссылки) и приводиться к виду путей ядра до передачи серверу.

`--local-exec --ws` SHALL слушать только loopback-адрес (design.md, D3):
- разбор флагов SHALL принимать `--host` только как `localhost` или литерал IP, у которого `InternetAddress.isLoopback` истинно (`127.0.0.0/8`, `::1`); иначе код `64` с текстом `--local-exec over --ws listens only on a loopback address; reach it through an SSH tunnel or a TLS reverse proxy` до загрузки ядра и привязки сокета. IPv4-адрес в IPv6-записи (`::ffff:127.0.0.1`) НЕ SHALL считаться loopback (fail closed);
- после привязки адрес сокета (`HttpServer.address`) SHALL проверяться ещё раз: если он не loopback (например, `localhost` разрешился иначе через `hosts`), сокет закрывается, процесс завершается с кодом `64` и тем же текстом, ни одно подключение не принимается.

С `--local-exec --ws` токен из `--token-env` SHALL быть не короче 32 байт в UTF-8; более короткий — код `64` с текстом `--local-exec over --ws needs a token of at least 32 bytes in <VAR>` (имя переменной, не значение) до привязки сокета. Токен — единственный барьер для локальных пользователей машины и для порта SSH-туннеля (design.md, D3).

С `--local-exec` по WebSocket сужения по транспорту НЕ SHALL применяться: capability `fileListing` и `mcp` остаются включёнными, ядро получает `ProjectFilesLoader` (`projectFiles`, `skillFiles`), `hostFiles` и, без `--llm-script`, порт `projectConfig`; событие `project_files.skipped` не пишется. Встроенная команда `/config` по WebSocket SHALL оставаться выключенной (`configCommand: false`), в том числе с `--local-exec` (design.md, D5).

При старте с `--local-exec` хост SHALL писать одно событие `serve.local_exec` уровня warning с полями `transport` и `workspace_roots` (раскрытые корни) (design.md, D10).

#### Scenario: Файлы и команды на машине агента по WebSocket
- **WHEN** `codelab-agent serve --ws --port 0 --local-exec --workspace-root <tmp> --llm-script <сценарий>` принимает клиента, который объявил `fs.readTextFile`, `fs.writeTextFile` и `terminal`, клиент создаёт сессию с `cwd: <tmp>`, а сценарий в режиме `bypass` зовёт `write` файла `a.txt`, `read` этого файла и `exec` `cat a.txt`
- **THEN** клиент не получает ни одного запроса `fs/*` и `terminal/*`, файл `<tmp>/a.txt` создан процессом агента, а вывод команды приходит текстом в `tool_call_update` вызова `exec`

#### Scenario: Вопрос о разрешении остаётся у клиента
- **WHEN** тот же сервер в режиме `standard` получает от сценария вызов `exec`
- **THEN** клиент получает `session/request_permission` с `toolCallId` вызова, процесс команды запускается только после `allow_once`, а после `reject_once` не запускается

#### Scenario: Листинг и поиск по WebSocket
- **WHEN** сервер `--ws --local-exec` отвечает на `initialize` и собирает сессию в корне
- **THEN** запись `host.plan` не содержит `fileListing` и `mcp` среди выключенных, инструменты сессии содержат `ls` и `search`, `initialize` объявляет `mcpCapabilities.http: true`, а события `project_files.skipped` нет

#### Scenario: Без корня
- **WHEN** бинарь запущен с `serve --ws --local-exec` без `--workspace-root`
- **THEN** процесс завершается с кодом `64` и текстом `--local-exec needs at least one --workspace-root`, сокет не открыт

#### Scenario: Корень без флага режима
- **WHEN** бинарь запущен с `serve --stdio --workspace-root <tmp>`
- **THEN** процесс завершается с кодом `64` и текстом `--workspace-root requires --local-exec`

#### Scenario: Не-loopback адрес
- **WHEN** бинарь запущен с `serve --ws --host 0.0.0.0 --local-exec --workspace-root <tmp>`
- **THEN** процесс завершается с кодом `64` и текстом `--local-exec over --ws listens only on a loopback address; reach it through an SSH tunnel or a TLS reverse proxy`, сокет не открыт

#### Scenario: IPv4 в IPv6-записи
- **WHEN** бинарь запущен с `serve --ws --host ::ffff:127.0.0.1 --local-exec --workspace-root <tmp>`
- **THEN** процесс завершается с кодом `64`, сокет не открыт

#### Scenario: Короткий токен
- **WHEN** бинарь запущен с `serve --ws --local-exec --workspace-root <tmp>`, а `CODELAB_AGENT_TOKEN` длиной 16 байт
- **THEN** процесс завершается с кодом `64` и текстом `--local-exec over --ws needs a token of at least 32 bytes in CODELAB_AGENT_TOKEN`, значение токена не попадает ни в stderr, ни в лог

#### Scenario: Режим по stdio
- **WHEN** `codelab-agent serve --stdio --local-exec --workspace-root <tmp> --llm-script <сценарий>` получает сессию с `cwd: <tmp>` от клиента без `fs` и `terminal`, а сценарий в режиме `bypass` зовёт `read` и `exec`
- **THEN** оба вызова завершаются успешно, в stdout нет запросов `fs/*` и `terminal/*`

#### Scenario: Предупреждение при старте
- **WHEN** бинарь стартует с `serve --ws --local-exec --workspace-root <tmp>`
- **THEN** лог содержит одно событие `serve.local_exec` уровня warning с `transport: ws` и `workspace_roots`, где есть раскрытый `<tmp>`, и не содержит значения токена

#### Scenario: Критическая правка конфигурации на машине агента
- **WHEN** в сессии `--ws --local-exec --workspace-root <tmp>` с `cwd` внутри корня модель в режиме `bypass` вызывает `write` для `.codelab/config.yaml`, а клиент отвечает `reject_once`
- **THEN** клиент получает `session/request_permission` с `toolCall._meta.codelab.critical: true`, файл на машине агента не меняется, запроса `fs/write_text_file` нет

#### Scenario: Завершение фоновой задачи при закрытии stdin
- **WHEN** `serve --stdio --local-exec --workspace-root <tmp>` запускает долгую команду с `run_in_background: true`, процесс записывает свой PID, затем клиент закрывает stdin
- **THEN** агент завершает работу, процесс фоновой задачи не жив не позднее чем через 5 с после закрытия stdin

#### Scenario: Разрыв во время команды
- **WHEN** клиент `--ws --local-exec` закрывает соединение, пока идёт обычный `exec` команды `sleep 60` без фонового запуска
- **THEN** ход отменяется без ожидания переподключения, процесс команды и его потомки завершены не позже 5 с после разрыва
