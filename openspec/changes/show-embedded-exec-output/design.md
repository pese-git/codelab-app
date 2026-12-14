# Design — show-embedded-exec-output

## Контекст

Код сверен с веткой `feature/show-terminal-output-in-tool-call` (9aef1e26): итерация 3 `add-background-jobs` и change `show-terminal-output-in-tool-call` поверх неё.

**Как исполняет встроенный агент.** `assembleEmbeddedAgent` для профилей `embedded-*` передаёт `services.localEnv` в `AcpServerConfig.localEnv` (`codelab_embedded/lib/src/assemble.dart`). Env сессии — `BoundedEnv(LocalExecutionEnv)`, а `terminal/*` клиенту не уходят, даже если клиент объявил `terminal` (embedded-agent «Локальное исполнение и containment»; D4 `add-embedded-agent-mode`). D4 называет и последствие: «в app встроенный агент не показывает встроенный терминал ACP: вывод `exec` приходит текстом результата вызова». `agent-core-architecture` §10.4 даёт встроенным профилям `shellExec: transport local`, §17.9.8 — отображение «текст в `tool_call`». Фон при `localEnv` — `local` (D15.1 `add-background-jobs`: «при `localEnv` выбор не делается»).

**Внешний режим уже умеет всё нужное.** `AcpClientExecutionEnv` и `AcpClientBackgroundEnv` (`codelab_agent_acp/lib/src/acp_client_env.dart`) выполняют обычный и фоновый `exec` через `terminal/*`. Блок терминала встраивается через `onTerminal`, а итоговый кадр фонового вызова повторяет блок (D15.5). Зеркало `terminal/output` даёт `job_output` и `job_kill` (D15.3). Выбор env фонового режима делается при `session/new` и `session/load` по `clientCapabilities.terminal` (D15.1). Клиент показывает снимок терминала, привязанный к вызову, в том числе после конца хода (change `show-terminal-output-in-tool-call`, D1–D10).

**Клиентская сторона терминала.** Раннер — один на приложение: `AcpClientApplication` получает `TerminalProcessRunner` в конструкторе и объявляет `terminal: _terminalProcessRunner != null` (`acp_client_application.dart`). В desktop это `bind<TerminalProcessRunner>()` → `IoTerminalProcessRunner` (`app/app_scope.dart`). `IoTerminalProcessRunner` (`codelab_client_io/lib/src/platform/terminal_process_runner.dart`) запускает `Process.start(..., environment: env.isEmpty ? null : env)` и наследует окружение приложения целиком. Containment `cwd` клиент проверяет до запуска (`AGENTS.md` §10, исключение `terminal/*`). При отключении и `dispose` клиент завершает процессы (acp-terminal-client).

**Локальное исполнение хоста.** `LocalExecutionEnv` (`codelab_agent_io/lib/src/env/local_execution_env.dart`) строит минимальное окружение и `cwd` общим кодом для `exec` и `spawn` (ENV-6), закрывает `stdin` и останавливает дерево процессов `terminateTree` (ENV-5). Порт сессии `BoundedEnv` ограничивает `cwd` корнем сессии (ENV-2) до любого исполнения.

**Решения пользователя (2026-12-11).** Q2 и Q3 прежней редакции приняты. Расширения `_codelab/jobs/*` допустимы при совместимости с upstream ACP, но пользователь выбрал вариант (а′): встроенный агент выполняет `exec` через `terminal/*` клиента по тому же `InProcessAcpLink`, а раннер приходит из моста поверх защищённого окружения хоста. От (а′) отказываться можно только при блокере по `AGENTS.md` §2, приоритеты 1–3 (D1, «Проверка на блокер»).

## Решения

### D1. Вариант (а′): `terminal/*` клиента по `InProcessAcpLink`, процесс запускает хост

Рассмотренные варианты:
- **(а)** `terminal/*` клиента с `IoTerminalProcessRunner`. Отвергнут: процесс наследует окружение приложения, а во встроенном режиме это окружение процесса агента с переменными, которые конфиг подставляет в ключи провайдеров (`${env:…}`). Нарушение ENV-6, приоритет 1.
- **(а′)** — выбран. То же, но раннер терминалов встроенного профиля — из моста, по правилам `LocalExecutionEnv` (D4–D7).
- **(б)** Боковой канал моста в клиентский слой без ACP. Отвергнут: второй вход в состояние ленты (§7) и конкуренция с доской задач (§14).
- **(в)** Живой текст в `tool_call_update` при локальном исполнении плюс срез расширения `_codelab/jobs/*` для фона (прежняя редакция). Альтернатива (ниже).
- **(г)** Поздний `tool_call_update` вне хода без расширения. Отвергнут: ACP такое не определяет, клиент отбрасывает (§3.4).

**Сравнение (а′) и (в) с `_codelab/jobs/*`:**

| | (а′) | (в) + `_codelab/jobs/*` |
|---|---|---|
| Провод | только ACP: `terminal/*`, блок `terminal` | ACP плюс методы расширения `_codelab/jobs/update`, `_codelab/jobs/output` (совместимы с `15-Extensibility.md`: имя с `_`, объявление в `_meta` capability) |
| Встроенный режим | обычный и фоновый вывод, «Exited with code N», вывод после хода — готовым клиентом | обычный — текстовым хвостом; фон — новым клиентским опросом и привязкой задачи к строке |
| `--local-exec` | не помогает: агент на другой машине | помогает |
| Сторонние клиенты | не затрагиваются | без расширения работают как раньше |
| Изоляция команд | ENV-6 и ENV-5 сохраняются раннером хоста; второй рубеж PERM-11: при `exec_sandbox: required` — локально с песочницей (D12), при `auto` — без неё; уборка сирот после сбоя — follow-up (Q6) | всё локально, гарантии без изменений |
| Архитектура | пересмотр D4 `add-embedded-agent-mode`, §10.4, §17.9.8; составной env сервера | по плану §17.9.11; `add-subagent-board` переиспользует |
| Объём | средний: env сервера, раннер хоста, раннер на соединение, composition root ×2 | больше: модели расширения, обработчики агента, опрос и состояние клиента, фикстуры |
| Нагрузка | зеркало опрашивает `terminal/output` раз в 5 с: до `jobs.buffer_bytes` (1 МиБ) JSON в UI-isolate (Q8) | опрос хвоста ≤ 16 Ki символов |

**Проверка на блокер по §2, приоритеты 1–3.**
- **Безопасность (1).** ENV-6 и ENV-5 сохраняются раннером хоста (D4). Containment двойной: `BoundedEnv` ядра до запроса и проверка `cwd` клиента (§10). Разрешения не меняются: агент спрашивает `session/request_permission` до `terminal/create`. Песочница записи ОС (`add-exec-os-write-sandbox`) ещё не влита. Сегодняшняя защита PERM-11 для `exec` — текстовая эвристика ядра, и она работает до запроса одинаково при любом env. Регресса относительно влитого кода нет. Конфликт с активным change снят правилом D12: при `exec_sandbox: required` — локальное исполнение.
- **Корректность ACP (2).** Агент зовёт `terminal/*`, только когда клиент объявил `terminal` («If `terminal` is `false` or not present, the Agent MUST NOT attempt to call any terminal methods», `10-Terminal.md`). Как клиент запускает процесс, ACP не определяет.
- **Целостность данных (3).** При сбое процесса приложения дерево команды через терминал клиента не найдёт восстановление задач (Q6). Это процессы, а не пользовательские данные. Прежняя гарантия `local` (проверка и остановка сироты при следующем открытии) теряется. Компенсация — D9; полная уборка — follow-up change (Q6).

Блокера нет: (а′) принимается.

**Альтернатива (в) с `_codelab/jobs/*`** остаётся в архитектуре (§17.9.11) как часть доски задач. Если (а′) придётся откатить, это путь отката. Совместимость с upstream описана при обсуждении: методы с `_` («The protocol reserves any method name starting with an underscore (`_`) for custom extensions»); неизвестное уведомление игнорируется («implementations SHOULD ignore unrecognized notifications»); неизвестный запрос — `-32601` («it should respond with the standard "Method not found" error»); объявление в `_meta` capability («Implementations SHOULD use the `_meta` field in capability objects to advertise support»); без корневых полей («MUST NOT add any custom fields at the root of a type»).

### D2. Составной env сервера: файлы локально, shell через клиента

`AcpServerConfig` получает `bool shellThroughClient` (по умолчанию `false`). Действует только вместе с `localEnv`; без `localEnv` — `HostWiringException` при создании сервера (поле бессмысленно, а молчаливое игнорирование скрыло бы ошибку проводки).

При `session/new` и `session/load` сессии, не открытой в сервере:
- `localEnv` задан, `shellThroughClient: true`, `link.capabilities.terminal == true` → env сессии — внутренний `ClientShellOverlayEnv(local: localEnv(cwd), shell: AcpClientBackgroundEnv(link, …))`: `Shell.exec` и `BackgroundShell.spawn` — от env клиента, остальное — от локального env. Лог `acp.session.execution {session_id, exec: "client"}`;
- `localEnv` задан, `shellThroughClient: true`, но хост сообщил, что для этого `cwd` песочница записи обязательна (D12), → `localEnv(cwd)`, лог `acp.session.execution {session_id, exec: "local", reason: "sandbox_required"}`. Это правило проверяется первым, до `terminal`;
- иначе — как сейчас: `localEnv(cwd)`, лог `acp.session.execution {session_id, exec: "local", reason}` (`reason`: `client_no_terminal` или отсутствует при `shellThroughClient: false`).

Почему обёртка по образцу `ListingOverlayEnv`. Возможности env ядро определяет по `is` (`DirectoryListing`, `BinaryFiles`, `PathResolver`, `BackgroundShell`; D3 `add-background-jobs`). Обёртка переносит каждую от того env, который её реализует. Подключаемых возможностей нет: обёртка — закрытый класс `codelab_agent_acp`, барель не меняется. `ExecSandboxShell` обёртка не переносит: команды идут через клиента, и песочницы у них нет. Когда песочница обязательна, обёртка не строится вовсе (D12).

`reattach` сессии соединением без `terminal`: решение принято при открытии, `spawn` уже отвечает `shellUnavailable` (D15.1). Обычный `exec` у `AcpClientExecutionEnv` ведёт себя так же (agent-acp-server «Клиент без терминала»).

Фон: `AcpClientBackgroundEnv` реализует `BackgroundShell`, и решение ядра о фоновом режиме (`baseEnv is BackgroundShell`) включает его. Задачи получают `kind: terminal`. Зеркало, `lost` при разрыве, итоговый кадр с блоком терминала и `job_kill` — по D15 без изменений.

Альтернатива — флаг в профиле хоста `shellExec: transport client`. Отвергнута: env сессии строит сервер по capability соединения, а профиль ядра соединения не видит. Сужение профиля остаётся как есть (`shellExec` включён).

### D3. Встроенный агент: `EmbeddedAgentConfig.execThroughClient`

`EmbeddedAgentConfig.execThroughClient` (по умолчанию `false`). `assembleEmbeddedAgent` для `embedded-*` передаёт `shellThroughClient: execThroughClient` вместе с `localEnv`. Composition root desktop и CLI задают `true` (D8). Сценарный открыватель по умолчанию — `false`: фикстуры корпуса с профилем `embedded-cli` (например `acp/tool-exec-background-local`) не меняются, а новый путь проверяют тесты пакета (tasks.md 1.x).

Почему флаг, а не всегда «через клиента». Корректность пути зависит от клиентской половины (D6): если клиент объявляет `terminal` с раннером, наследующим окружение приложения, (а′) превращается в (а). Включение — согласованное решение composition root, который проводит обе половины. Обе половины отказоустойчивы порознь: агент без флага исполняет локально, а клиент без раннера моста объявляет `terminal: false` (D6).

### D4. Запуск процесса хоста (`codelab_agent_io`, `codelab_embedded/io.dart`)

`codelab_agent_io` получает `startHostProcess({command, args, env, cwd, hostPaths, environment})`. Это запуск по форме `terminal/create` (`command` + `args`, без оболочки сверху) общим кодом `LocalExecutionEnv`:
- окружение: минимальный базовый набор из `environment` хоста плюс явный `env` запроса (ENV-6), без наследования окружения процесса;
- `cwd` — абсолютный, переведённый `hostPaths`; `stdin` закрыт;
- остановка `kill()` — дерево процессов: `terminateTree`, SIGTERM, затем SIGKILL (ENV-5), с теми же сроками, что у `LocalExecutionEnv`;
- результат — `HostProcess {Stream<List<int>> stdout, stderr; Future<({int? exitCode, String? signal})> exit; Future<void> kill(); int pid}`.

Своей проверки containment у функции нет: `cwd` уже проверил клиент (§10), а до него `BoundedEnv` ядра.

Мост: основной барель `codelab_embedded` экспортирует чистый интерфейс `EmbeddedProcessLauncher` (`start(...) → Future<EmbeddedProcess>`) без `dart:io`. `io.dart` даёт `hostProcessLauncher({environment, hostPaths})` поверх `startHostProcess`. Окружение и пути — те же, что у `localEmbeddedAgentOpener` (один экземпляр `localHostPaths`, правило `unify-host-paths` D6, D7). Клиенты не импортируют `package:codelab_agent_*` (§5): раннер приходит из моста.

Альтернатива — запускать через `LocalExecutionEnv.spawn`. Отвергнута: `spawn` принимает строку команды и сам оборачивает её в `shell -c`, а `terminal/create` уже несёт `command: shell, args: ["-c", cmd]`. Двойная оболочка изменила бы quoting и экранирование.

### D5. Почему мост, а не `codelab_client_io`

`codelab_client_io` не может зависеть от `codelab_agent_io` (allowlist сторожа, сторона клиента). Правила ENV-6 и ENV-5 принадлежат исполнению агента. Мост (ADR-0002) — единственное разрешённое место, где клиент получает возможности агентской стороны. Основной барель остаётся web-безопасным: реализация — в `io.dart`, импорт которого разрешён только composition root и тестам (`AGENTS.md` §5).

### D6. Раннер терминалов на соединение (`codelab_client_acp`, `codelab_client_core`)

- `AcpClientApplication.connect(transport, {TerminalProcessRunner? terminalRunner})`. Раннер соединения заменяет раннер конструктора на время поколения. `clientCapabilities.terminal` в `initialize` этого соединения = раннер есть. `terminal/create` использует раннер поколения, в котором пришёл запрос. Поздний запрос старого поколения отбрасывается до раннера (существующее правило поколений), поэтому процесс нового раннера для старого агента не стартует.
- Kit: необязательный интерфейс `TerminalRunnerSource` для `TransportResolver` (`TerminalProcessRunner? terminalRunnerFor(ConnectionProfile profile)`). Он проверяется по `is`, поэтому существующие резолверы не ломаются. `ClientWorkspace.connect` передаёт раннер в `connect`.
- **Отказоустойчивость:** для `EmbeddedProfile` без раннера от резолвера kit передаёт `terminal: false`, а не раннер приложения. Встроенный агент тогда исполняет команды сам. Подставить `IoTerminalProcessRunner` встроенному агенту нельзя ни по ошибке проводки, ни по умолчанию. Внешние профили без `TerminalRunnerSource` — раннер приложения, как сейчас.

Альтернатива — обязательный член `TransportResolver`. Отвергнута: ломает всех реализаторов ради одного профиля. Правило «встроенный без раннера → `false`» даёт ту же защиту.

### D7. `IoTerminalProcessRunner` с внедряемым запуском (`codelab_client_io`)

`IoTerminalProcessRunner({TerminalProcessStart? start})`. `TerminalProcessStart` — функция запуска, возвращающая `TerminalProcessIo` (`stdout`, `stderr`, `exit`, `kill`). По умолчанию это `Process.start` с `kill` SIGTERM → SIGKILL, как сейчас. Буфер кусками, `outputByteLimit`, `outputTail`, `changes`, `waitForExit` и `kill` с контрактом ~2 с остаются одной реализацией (D3 change `show-terminal-output-in-tool-call`). Composition root адаптирует `EmbeddedProcess` моста к `TerminalProcessIo`: это одна тонкая функция в `lib/app/` desktop и в composition root CLI.

Почему не своя реализация `TerminalProcessHandle` в app: буфер, обрезка по границе UTF-8 и хвост за O(maxBytes) — нетривиальная логика с тестами. Копия в двух приложениях стала бы вторым источником ошибок.

### D8. Composition root

- **Desktop** (`apps/codelab_desktop/lib/app/`): `localEmbeddedAgentOpener(..., execThroughClient: true)`; `EmbeddedTransportResolver` реализует `TerminalRunnerSource` и для `EmbeddedProfile` отдаёт `IoTerminalProcessRunner(start: <адаптер hostProcessLauncher>)`. Раннер приложения (`bind<TerminalProcessRunner>`) остаётся для внешних профилей.
- **CLI** (`apps/codelab_cli/lib/src/composition_root.dart`, `embedded_transport_resolver.dart`): то же. CLI печатает вызов строкой, вывода не печатает (D11 change `show-terminal-output-in-tool-call`), но путь исполнения у встроенного агента в app и CLI одинаков (решение Q7).
- `test-scenario --agent embedded` (`scriptedEmbeddedAgentOpener`) — без флага (D3).

### D9. Процессы при сбое и закрытии

- **Обычное закрытие** (Disconnect, «Restart agent», выход из app): клиент завершает свои терминалы (`_killAllTerminalProcesses`, acp-terminal-client «Завершение активных процессов при disconnect/dispose»; change `add-client-process-shutdown-on-exit`). Раннер хоста останавливает дерево (D4). Задачи агента — `lost` (D15.4), уведомление при следующем открытии сессии.
- **Сбой процесса приложения:** дерево команды может пережить приложение. Агент `pid` не знает (`terminal/create` отвечает только `terminalId`), поэтому восстановление `job.recovery` его не найдёт: у записи `kind: terminal` проверки процесса нет. Компенсация в этом change: раннер хоста ставит процессу признак владельца так же, как `LocalExecutionEnv` для `local` (если механизм `ownerPid` D13.8 переносим на запуск D4 без новой записи журнала). Реестр процессов хоста с уборкой после падения — follow-up change (Q6).

### D10. Наблюдаемость

- `acp.session.execution {session_id, exec: local | client, reason?}` (info) при сборке сессии сервера (D2). То же событие вводит change `add-agent-remote-exec`; если он вольётся раньше, поле `exec` и правило переиспользуются, а не дублируются.
- Клиент пишет `Started terminal process via terminal/create` (диагностика `application.terminal`, info) с `command` и `cwd`. У встроенного агента `command` — оболочка (`/bin/sh`), команда модели — в `args`. Задача 4.4 проверяет, что `args` и `env` в запись не попадают. Если попадают — маскировать (`observability.md` §8).
- Вывод команд в журнал не пишется. Журнал задач (`job.start {kind: terminal}`) — как в итерации 3.

### D11. Пакеты, зависимости, сторож, граф

| Пакет (ADR-0002) | Слой | Изменение | Исполнитель |
|---|---|---|---|
| `codelab_agent_io` | agent/io | `startHostProcess`, общий код окружения и остановки с `LocalExecutionEnv` | `[agent]` |
| `codelab_agent_acp` | agent/acp | `AcpServerConfig.shellThroughClient`, `requireLocalShell` (D12), `ClientShellOverlayEnv`, `acp.session.execution` | `[agent]` |
| `codelab_embedded` | мост | `EmbeddedAgentConfig.execThroughClient`, `EmbeddedProcessLauncher` (основной барель), `hostProcessLauncher` (`io.dart`) | `[agent]` |
| `codelab_client_acp` | client/acp | раннер на соединение в `connect`, `terminal` по наличию раннера | `[client]` |
| `codelab_client_io` | client/io | внедряемый `TerminalProcessStart` | `[client]` |
| `codelab_client_core` | client/core | `TerminalRunnerSource`, правило для `EmbeddedProfile` | `[client]` |
| `apps/codelab_cli` | app | composition root, резолвер | `[client]` |
| `apps/codelab_desktop` | app | composition root, резолвер | `[desktop]` |

Не меняются: `codelab_acp_protocol`, `codelab_acp_transports`, `codelab_acp_testing`, `codelab_agent_core`, `codelab_agent_mcp`, `codelab_setup`, `codelab_ui`, сайт.

**Зависимости.** Новых рёбер нет: `codelab_embedded → codelab_agent_io` уже есть (allowlist `embeddedAllowlist`), а приложения уже зависят от `codelab_embedded` и `codelab_client_io`. `pubspec.yaml` не меняются; allowlist PKG-2 ядра не затронут (ядро не меняется).

**Сторож.** Новое правило в `rules.dart` не нужно. Импорт `package:codelab_embedded/io.dart` уже ограничен composition root и тестами. Основной барель моста не должен тянуть `dart:io` (существующее правило), и `EmbeddedProcessLauncher` — чистый интерфейс.

**Граф в `README.md`** не меняется.

**Public API.** Неломающие добавления: `AcpServerConfig.shellThroughClient`, `AcpServerConfig.requireLocalShell`, `EmbeddedAgentConfig.execThroughClient`, `EmbeddedProcessLauncher`, `hostProcessLauncher`, `startHostProcess`, `TerminalRunnerSource`, `TerminalProcessStart`/`TerminalProcessIo`, именованный параметр `connect`.

### D12. Обязательная песочница записи: встроенный агент исполняет локально (решение Q5)

Правило: при `permissions.exec_sandbox: required` встроенный агент исполняет `exec` (обычный и фоновый) локально, через `LocalExecutionEnv` с песочницей. При `auto` — через терминал клиента, без песочницы. При `off` — тоже через клиента. Причина: защищаемые пути и снятие защиты по одобренному `toolCallId` (PERM-4, PERM-11) не передать через `terminal/create`. Пользователь, который потребовал песочницу, получает её полностью, а не частично.

Механизм:
- `AcpServerConfig` получает необязательную функцию `bool Function(String cwd)? requireLocalShell`. Сервер не разбирает конфигурацию, решение даёт хост. Сервер вызывает функцию при выборе env сессии (D2) с путём ядра `cwd` до проверки `terminal`; `true` → `localEnv(cwd)` и `reason: "sandbox_required"`;
- `codelab_embedded` задаёт функцию по действующему значению `permissions.exec_sandbox` для папки сессии: тот же снимок конфигурации, что получает сессия (`services.projectConfig` / `configSource`); проектный слой может только ужесточать (`add-exec-os-write-sandbox`). Значение `required` → `true`;
- решение принимается при открытии сессии, как решение о фоновом режиме (D3 `add-background-jobs`). Ключ `exec_sandbox` требует перезапуска (`add-exec-os-write-sandbox`), поэтому перезагрузка конфигурации открытую сессию не переключает.

**Условие и точка проверки до merge песочницы.** Пока `add-exec-os-write-sandbox` не влит, ключа `permissions.exec_sandbox` в схеме нет. `codelab_embedded` функцию тогда не задаёт (`null`), и правило не действует: при `execThroughClient` команды идут через клиента. Точка проверки — этот change или `add-exec-os-write-sandbox`, тот, который вольётся вторым:
- если этот change вольётся первым, задача 1.10 заводит функцию и тест сервера на ней (без песочницы). `add-exec-os-write-sandbox` получает задачу: задать функцию в `codelab_embedded` по ключу и тест сценария embedded-agent «Обязательная песочница — локальное исполнение»;
- если песочница вольётся первой, задача 1.10 этого change делает и проводку в `codelab_embedded` по существующему ключу.

Сама песочница в этом change не реализуется.

Альтернативы — статическая защита сессии в раннере хоста без снятия и передача снятия внутри процесса между половинами моста — отвергнуты (прежняя редакция Q5): первая противоречит PERM-11 (одобрение снимает защиту для `toolCallId`), вторая — внепротокольная связь (§7).

## Связь с другими changes

- **`show-terminal-output-in-tool-call`** — база показа; этот change начинается от его ветки.
- **`add-background-jobs`** (итерация 3) — env клиента с фоном, зеркало, D15.5. Правило D15.1 «при `localEnv` выбор не делается» уточняется D2 этого change.
- **`add-exec-os-write-sandbox`** — правило D12; точка проверки — тот change, который вольётся вторым.
- **`add-agent-remote-exec`** — общее событие `acp.session.execution` (D10). Живой текст при локальном исполнении — follow-up change (Q4).
- **`add-subagent-board`** (план) — `_codelab/jobs/*` остаются для доски (D1).

## Документация

`codelab-architect` вместе с кодом:
- `docs/architecture/proposals/agent-core-architecture.md` §10.4 (`embedded-*`: shell через клиента при `execThroughClient` и `terminal`) и §13.1 (`AcpServerConfig.shellThroughClient`);
- `agent-core/17-9-background-commands.md` §17.9.8 — строка встроенного режима;
- `dart-agent-and-clients/09-12-stage-7-embedded.md` — исполнение и раннер хоста;
- `docs/architecture/permissions.md` — исключение `terminal/*` во встроенном режиме и раннер хоста.

Исполнитель задачи правит `packages/dart/codelab_embedded/AGENTS.md` §1 («Профили `embedded-*` исполняют файлы и команды сами»). `docs-writer` — пользовательская документация desktop, CLI и `docs/user/`.

## Риски

- **Второй рубеж PERM-11 (песочница записи ОС).** Защищаемые пути и снятие защиты для одобренного `toolCallId` не передать через `terminal/create`, а `_meta` выдумывать нельзя. Компенсация (D12): при `exec_sandbox: required` встроенный агент исполняет локально с песочницей. При `auto` и `off` команды через клиента идут без песочницы, только с первым рубежом — текстовой проверкой ядра до запроса. Остаточный риск при `auto` пользователь принял (Q5).
- **Процессы-сироты после сбоя приложения** (`job.recovery` не видит `kind: terminal`). Компенсация: остановка дерева при обычном закрытии и признак владельца (D9). **Follow-up:** отдельный change — реестр процессов хоста с уборкой после падения (Q6).
- **Задержка и нагрузка зеркала.** `job_output` видит вывод фоновой задачи с задержкой до `jobs.poll_interval` (5 с), кроме внеочередного опроса перед `job_output` с `id`. Каждый опрос сериализует буфер терминала до `jobs.buffer_bytes` (1 МиБ) в JSON в UI-isolate (в одном isolate с агентом). Компенсация: опрос раз в 5 с на задачу, лимит слотов задач. Замер — задача 5.5, решение по числам — Q8.
- **Гонки и поздние события (§9, §12).** Раннер на соединение привязан к поколению (D6): поздний `terminal/create` старого агента отбрасывается. `lost` при разрыве (D15.4), release и выход процесса (D5 change `show-terminal-output-in-tool-call`) — существующие правила.
- **Permissions и containment (§10).** Разрешение спрашивает агент до `terminal/create`. `cwd` проверяют дважды. Клиентского одобрения нет — исключение `terminal/*` §10; во встроенном режиме клиент и агент — один процесс, поэтому проверка клиента — повторная, а не независимая.
- **ENV-6.** Держится только при раннере моста. Отказоустойчивость D6 (встроенный без раннера → `terminal: false`) и D3 (флаг выключен по умолчанию). Тест на переменную окружения приложения, не попадающую в процесс (задача 1.2).
- **Журналы.** Команда модели в `args` диагностики клиента — проверка 4.4.
- **Forward compatibility ACP.** Не затронута: только существующие методы и поля.
- **Web-безопасность.** Основной барель моста получает только чистый интерфейс; `web-compile` в проверках.
- **Allowlist ядра (PKG-2).** Не затронут.

## Открытые вопросы — решения

- **Q1. Фоновый `exec` встроенного агента — решено (пользователь, 2026-12-11): вариант (а′)** (D1). `_codelab/jobs/*` — альтернатива и часть будущей доски.
- **Q2. Числа живого текста — принято (пользователь, 2026-12-11):** хвост 16 384 символа, окно 100 мс, без пометки «Earlier output omitted». Применяется к работе Q4.
- **Q3. Итог обычного `exec` — принято (пользователь, 2026-12-11):** после завершения строка показывает текст результата. При (а′) так и есть: итоговый кадр обычного `exec` заменяет `content` текстом (Q1 change `show-terminal-output-in-tool-call`), и блок «Exited with code N» остаётся только у фоновых.
- **Q4. Живой текст при локальном исполнении — принято (пользователь, 2026-12-11):** прежние D2–D5 (накопленный хвост в `ToolCallProgress`, `ToolCallView.liveOutput`) выносятся в отдельный малый follow-up change с числами Q2. В этом change их нет.
- **Q5. Песочница записи ОС — принято (пользователь, 2026-12-11):** при `exec_sandbox: required` — локальное исполнение с песочницей, при `auto` — терминал клиента без песочницы (D12).
- **Q6. Сироты после сбоя — принято (пользователь, 2026-12-11):** реестр процессов хоста с уборкой после падения — отдельный follow-up change. Здесь — только компенсация D9.
- **Q7. CLI — принято (пользователь, 2026-12-11):** встроенный агент CLI идёт тем же путём, что desktop (D8; tasks.md раздел 3).
- **Q8. Опрос зеркала.** Оставить `jobs.poll_interval` 5 с и `jobs.buffer_bytes` 1 МиБ для встроенного агента или уменьшить буфер для профилей `embedded-*` после замера 5.5?
