# Design — show-embedded-exec-output

## Контекст

Код сверен с веткой `feature/show-terminal-output-in-tool-call` (9aef1e26): итерация 3 `add-background-jobs` и change `show-terminal-output-in-tool-call` поверх неё. Оба теперь в `develop` (`add-background-jobs` — архив 2026-12-13, `show-terminal-output-in-tool-call` — архив 2026-12-15); ветка этого change идёт от `develop`.

**Ревью итерации 1 (2026-12-15).** Двойное ревью реализации разделов 1 и 2 дало находки, решённые здесь до правок кода: хост Windows (D13), форма выхода процесса хоста (D4), правило лога `acp.session.execution` (D2, D10), выбор раннера соединения без невозможного состояния (D6), `execOnHost` при исполнении через клиента (D2), признак владельца (D9), срок `kill` (D14), аргументы команды в диагностике клиента (D10), связь с песочницей (D12). Задачи — tasks.md 1.12–1.20, 2.7–2.11; блокеры включения флага — разделы 3 и 4.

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
| Нагрузка | с клиентом CodeLab — поток `terminalEvents` (`outputSource: stream`), без периодического опроса; запасной путь (клиент без `terminalEvents`) — опрос `terminal/output` раз в 5 с, до `jobs.buffer_bytes` (1 МиБ) JSON в UI-isolate: замер 5.5 — обработчик ~28 мс на опрос (AOT, оценка сверху), решение Q8 — значения не меняются | опрос хвоста ≤ 16 Ki символов |

**Проверка на блокер по §2, приоритеты 1–3.**
- **Безопасность (1).** ENV-6 и ENV-5 сохраняются раннером хоста (D4). Containment двойной: `BoundedEnv` ядра до запроса и проверка `cwd` клиента (§10). Разрешения не меняются: агент спрашивает `session/request_permission` до `terminal/create`. Песочница записи ОС (`add-exec-os-write-sandbox`) ещё не влита. Сегодняшняя защита PERM-11 для `exec` — текстовая эвристика ядра, и она работает до запроса одинаково при любом env. Регресса относительно влитого кода нет. Конфликт с активным change снят правилом D12: при `exec_sandbox: required` — локальное исполнение.
- **Корректность ACP (2).** Агент зовёт `terminal/*`, только когда клиент объявил `terminal` («If `terminal` is `false` or not present, the Agent MUST NOT attempt to call any terminal methods», `10-Terminal.md`). Как клиент запускает процесс, ACP не определяет.
- **Целостность данных (3).** При сбое процесса приложения дерево команды через терминал клиента не найдёт восстановление задач (Q6). Это процессы, а не пользовательские данные. Прежняя гарантия `local` (проверка и остановка сироты при следующем открытии) теряется. Компенсация — D9; полная уборка — follow-up change (Q6).

Блокера нет: (а′) принимается.

**Альтернатива (в) с `_codelab/jobs/*`** остаётся в архитектуре (§17.9.11) как часть доски задач. Если (а′) придётся откатить, это путь отката. Совместимость с upstream описана при обсуждении: методы с `_` («The protocol reserves any method name starting with an underscore (`_`) for custom extensions»); неизвестное уведомление игнорируется («implementations SHOULD ignore unrecognized notifications»); неизвестный запрос — `-32601` («it should respond with the standard "Method not found" error»); объявление в `_meta` capability («Implementations SHOULD use the `_meta` field in capability objects to advertise support»); без корневых полей («MUST NOT add any custom fields at the root of a type»).

### D2. Составной env сервера: файлы локально, shell через клиента

`AcpServerConfig` получает `bool shellThroughClient` (по умолчанию `false`). Действует только вместе с `localEnv`; без `localEnv` — `HostWiringException` при создании сервера (поле бессмысленно, а молчаливое игнорирование скрыло бы ошибку проводки).

При `session/new` и `session/load` сессии, не открытой в сервере, с `localEnv` и `shellThroughClient: true` правила проверяются по порядку, первое сработавшее решает:
1. хост сообщил, что для этого `cwd` песочница записи обязательна (D12), → `localEnv(cwd)`, лог `acp.session.execution {session_id, exec: "local", reason: "sandbox_required"}`;
2. хост Windows (`AcpServerConfig.hostPaths.isWindows`, D13) → `localEnv(cwd)`, лог `{exec: "local", reason: "host_shell_unsupported"}`;
3. клиент не объявил `terminal` → `localEnv(cwd)`, лог `{exec: "local", reason: "client_no_terminal"}`;
4. иначе env сессии — внутренний `ClientShellOverlayEnv(local: localEnv(cwd), shell: AcpClientBackgroundEnv(link, …))`: `Shell.exec` и `BackgroundShell.spawn` — от env клиента, остальное — от локального env. Лог `{exec: "client"}`.

При `shellThroughClient: false` (или без `localEnv`) выбора нет: env прежний, и лог `acp.session.execution` этот change **не пишет**. Решение ревью (2026-12-15): прежняя редакция требовала `exec: "local"` без `reason` и при выключенном флаге. Принята редакция кода. Причины: без флага поведение сессии не меняется, а событие для всех сессий и хостов (с полем `listing`) вводит change `add-agent-remote-exec` (его D10). Дублировать это правило частично (только ветка `localEnv`) значило бы получить два разных правила одного события до слияния. Тот change, который вольётся вторым, сводит их: событие пишется на каждую сессию по правилу `add-agent-remote-exec`, поле `reason` этого change сохраняется (страж правила — tasks.md 1.19; сведение — задача 4.3 в tasks.md `add-agent-remote-exec`).

**`execOnHost` при исполнении через клиента.** В ветке `localEnv` сервер ставил `SessionHostPorts.execOnHost: true`: команды шли на машине агента, и рантайм разрешал `exec` с `cwd` в каталоге загруженного навыка вне рабочей папки (`execInReadOnlyRoots`; design.md change `add-agent-skills`, D5, D17, Q23). Через клиента такой `cwd` недопустим: клиент ограничивает `cwd` `terminal/create` рабочей папкой сессии (`AGENTS.md` §10). Поэтому при правиле 4 `execOnHost: false`, как у env клиента без `localEnv`. Наблюдаемое следствие для встроенного агента с `execThroughClient`: `exec` с `cwd` в каталоге навыка отклоняется инструментом `exec` до env и до запроса клиенту, ошибкой с подсказкой запустить скрипт по абсолютному пути из рабочей папки (agent-skills «Сопутствующие файлы и скрипты навыка», Q23 (а); agent-execution-env, `execInReadOnlyRoots`). При правилах 1–3 `execOnHost: true`, как раньше. Чтение файлов навыка не меняется: его делает `readOnlyFs` хоста. Тест-страж — tasks.md 1.18.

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
- `cwd` — путь ОС в проводной форме `terminal/create.cwd`: его сервер получил из пути ядра (`SessionPaths`), а клиент проверил на containment. Функция проверяет форму fail-closed: `hostPaths.toCore(cwd)` (отказ — абсолютность, UNC, устройство, недопустимый сегмент), затем `hostPaths.toHost(core)` — каталог запуска. Отказ — `ProcessException` без запуска. Путь ядра (`/c/proj`) на Windows НЕ принимается: прежняя редакция кода переводила `cwd` только `toHost`, то есть ждала путь ядра, и на Windows отклоняла бы любой `cwd` клиента (решение ревью; D13). На POSIX обе формы совпадают. Перевод — закрытая чистая функция с модульным тестом обоих стилей (tasks.md 1.14);
- `stdin` закрыт;
- остановка `kill()` — дерево процессов: `terminateTree`, SIGTERM, затем SIGKILL (ENV-5), с теми же сроками, что у `LocalExecutionEnv` (срок `Future` — D14);
- результат — `HostProcess {Stream<List<int>> stdout, stderr; Future<int> exitCode; Future<void> kill(); int pid}`.

**Форма выхода — сырой код (решение ревью, 2026-12-15).** Прежняя редакция отдавала `({int? exitCode, String? signal})` с `signal: 'SIG${-code}'`. Это второе правило толкования кода рядом с единым правилом клиента `terminalStateFromExitCode` (`codelab_client_io/lib/src/platform/terminal_process_runner.dart`; D14 change `add-client-process-shutdown-on-exit`). Оно расходится с ним в двух местах: имена сигналов (`SIGTERM` вместо `SIG15`) и Windows, где отрицательный код — NTSTATUS, а не сигнал. `TerminalProcessIo.exit` клиента — уже `Future<int>`, так что адаптер в composition root без сырого кода всё равно собирал бы код обратно. Поэтому `HostProcess.exitCode` и `EmbeddedProcess.exitCode` — `Future<int>` ровно как `Process.exitCode` из `dart:io` (отрицательный на POSIX — номер сигнала). Толкует его только клиент (`posix: !Platform.isWindows`): агент и клиент — один процесс, ОС одна. Адаптер composition root: `exit => process.exitCode`. Альтернатива — оставить запись и научить адаптер переводить её обратно в код — отвергнута: два правила и обратный перевод без пользы.

Своей проверки containment у функции нет: `cwd` уже проверил клиент (§10), а до него `BoundedEnv` ядра. Проверка формы выше — не containment, а отказ на непредставимом пути.

Мост: основной барель `codelab_embedded` экспортирует чистый интерфейс `EmbeddedProcessLauncher` (`start(...) → Future<EmbeddedProcess>`) без `dart:io`. `io.dart` даёт `hostProcessLauncher({environment, hostPaths, logger})` поверх `startHostProcess`. Окружение и пути — те же, что у `localEmbeddedAgentOpener` (один экземпляр `localHostPaths`, правило `unify-host-paths` D6, D7). Клиенты не импортируют `package:codelab_agent_*` (§5): раннер приходит из моста.

**Логгер запуска (итерация 2, условие журналирования 3.2 и 4.2).** `startHostProcess(…, Logger? logger)` и `hostProcessLauncher(…, Logger? logger)`: если `HostProcess.kill()` не смог снять дерево (нет `ps` из списка путей, ошибка, срок), корень всё равно остановлен по handle, ошибка не пробрасывается (вызывающий — раннер клиента), а в логгер пишется `exec.tree_walk_failed` уровня `warning` без полей, без текста ошибки и стека — то же событие и та же форма, что у `LocalExecutionEnv` (D13.9 `add-background-jobs`). `logger: null` — события нет. Composition root передаёт логгер агента: desktop — `CodeLabEmbeddedLogger` (журнал приложения, `EmbeddedHostWiring`), CLI — логгер встроенного агента `CliEmbeddedLogger` (виден при `--verbose` или в списке событий, как остальные события агента). Тест — `codelab_agent_io/test/env/start_host_process_tree_walk_log_test.dart` (шов `@visibleForTesting String? ps`, как у `LocalExecutionEnv`).

**`hostPaths` по умолчанию (решение 2026-12-15, отклонение исполнителя итерации 2).** CLI получает `localHostPaths` только через `codelab_setup/io.dart`, а его импорт разрешён сторожем лишь в `apps/codelab_cli/lib/src/run.dart` (`rules.dart`, правило `add-agent-configuration` D14). Исполнитель 3.2 поэтому вычислил стиль в composition root CLI: `Platform.isWindows ? HostPaths.windows : HostPaths.posix`. Это второе место выбора стиля по `Platform` рядом с `localHostPaths` (`AGENTS.md` §11; `unify-host-paths` D7: стиль выбирается один раз). Решение: `hostProcessLauncher({required environment, HostPaths? hostPaths, Logger? logger})`, без `hostPaths` — `localHostPaths`, ровно как `localEmbeddedAgentOpener(hostPaths: …)` (`hostPaths ?? localHostPaths`, `local_opener.dart`). Composition root CLI не передаёт `hostPaths` ни открывателю, ни запуску: оба берут один и тот же `final` `localHostPaths` (`identical`), и строка с `Platform.isWindows` удаляется. Desktop может и дальше передавать `localHostPaths` явно (`EmbeddedHostWiring`, `lib/app/` вправе импортировать `codelab_setup/io.dart`). Отвергнуто: (1) оставить вычисление в CLI — второе правило выбора стиля и `Platform.isWindows` в composition root; (2) разрешить CLI-composition root импорт `codelab_setup/io.dart` — расширение правила сторожа ради одного значения, которое мост и так знает; (3) реэкспорт `localHostPaths` из `codelab_embedded/io.dart` — лишний публичный символ при той же гарантии. Задачи — tasks.md 3.6–3.7.

Альтернатива — запускать через `LocalExecutionEnv.spawn`. Отвергнута: `spawn` принимает строку команды и сам оборачивает её в `shell -c`, а `terminal/create` уже несёт `command: shell, args: ["-c", cmd]`. Двойная оболочка изменила бы quoting и экранирование.

### D5. Почему мост, а не `codelab_client_io`

`codelab_client_io` не может зависеть от `codelab_agent_io` (allowlist сторожа, сторона клиента). Правила ENV-6 и ENV-5 принадлежат исполнению агента. Мост (ADR-0002) — единственное разрешённое место, где клиент получает возможности агентской стороны. Основной барель остаётся web-безопасным: реализация — в `io.dart`, импорт которого разрешён только composition root и тестам (`AGENTS.md` §5).

### D6. Раннер терминалов на соединение (`codelab_client_acp`, `codelab_client_core`)

- `AcpClientApplication.connect(transport, {Duration? closeTimeout, TerminalRunnerChoice terminal = const ApplicationTerminalRunner()})`. Выбор действует на время поколения соединения. `clientCapabilities.terminal` в `initialize` этого соединения = у выбора есть раннер. `terminal/create` использует раннер поколения, в котором пришёл запрос. Поздний запрос старого поколения отбрасывается до раннера (существующее правило поколений), поэтому процесс нового раннера для старого агента не стартует.
- Kit: необязательный интерфейс `TerminalRunnerSource` для `TransportResolver` (`TerminalProcessRunner? terminalRunnerFor(ConnectionProfile profile)`). Он проверяется по `is`, поэтому существующие резолверы не ломаются. `ClientWorkspace.connect` и `reconnect` переводят ответ источника в `TerminalRunnerChoice` и передают его в `connect` / `ReconnectCommand`.
- **Отказоустойчивость:** для `EmbeddedProfile` без раннера от резолвера kit передаёт `NoTerminalRunner` (`terminal: false`), а не раннер приложения. Встроенный агент тогда исполняет команды сам. Подставить `IoTerminalProcessRunner` встроенному агенту нельзя ни по ошибке проводки, ни по умолчанию. Внешние профили без `TerminalRunnerSource` — `ApplicationTerminalRunner`, как сейчас.

**Форма выбора — закрытая иерархия (решение ревью, 2026-12-15).** Первая реализация передавала пару `TerminalProcessRunner? terminalRunner` + `bool withoutTerminal` через `AcpClientApplication.connect`, `ReconnectCommand` и `AgentBackend.connect`. Пара допускает невозможное состояние «раннер задан и терминалов нет» (`AGENTS.md` §8), а одного `null` мало: «раннер приложения» и «без терминалов» — разные решения. Поэтому одно значение трёх вариантов, в `codelab_client_acp/lib/src/domain/terminal_access.dart` рядом с `TerminalProcessRunner`, экспорт барелем:

```dart
/// Чей раннер исполняет `terminal/*` соединения (D6).
sealed class TerminalRunnerChoice {
  const TerminalRunnerChoice();
}

/// Раннер конструктора `AcpClientApplication` (по умолчанию; как до change).
final class ApplicationTerminalRunner extends TerminalRunnerChoice {
  const ApplicationTerminalRunner();
}

/// Свой раннер соединения: заменяет раннер конструктора на поколение.
final class ConnectionTerminalRunner extends TerminalRunnerChoice {
  const ConnectionTerminalRunner(this.runner);
  final TerminalProcessRunner runner;
}

/// Соединение без терминалов: `clientCapabilities.terminal: false`, даже если
/// раннер конструктора есть (встроенный профиль без раннера моста).
final class NoTerminalRunner extends TerminalRunnerChoice {
  const NoTerminalRunner();
}
```

Сигнатуры:
- `AcpClientApplication.connect(AcpTransport transport, {Duration? closeTimeout, TerminalRunnerChoice terminal = const ApplicationTerminalRunner()})`;
- `ReconnectCommand({Duration? closeTimeout, AcpTransportFactory? transportFactory, @Default(ApplicationTerminalRunner()) TerminalRunnerChoice terminal})` — поля `terminalRunner` и `withoutTerminal` удаляются, `application_models.freezed.dart` пересобирается `build_runner`;
- `AgentBackend.connect(AcpTransport transport, {TerminalRunnerChoice terminal = const ApplicationTerminalRunner()})`, `AcpClientBackend` передаёт значение как есть;
- раннер поколения: `switch (choice) { ApplicationTerminalRunner() => _constructorTerminalRunner, ConnectionTerminalRunner(:final runner) => runner, NoTerminalRunner() => null }` — исчерпывающий `switch` без `default`;
- `DefaultClientWorkspace._terminalChoice(resolver, profile) → TerminalRunnerChoice`: раннер источника есть → `ConnectionTerminalRunner(r)`; иначе `EmbeddedProfile` → `NoTerminalRunner()`; иначе `ApplicationTerminalRunner()`.

Отвергнуто: зафиксировать флаг в D6 и spec — оставляет невозможное состояние в публичном API трёх типов; nullable-раннер с отдельным «пустым» раннером-заглушкой для `NoTerminalRunner` — объявлял бы `terminal: true` с раннером, который ничего не запускает (нарушение `10-Terminal.md`, «Checking Support»).

Альтернатива — обязательный член `TransportResolver`. Отвергнута: ломает всех реализаторов ради одного профиля. Правило «встроенный без раннера → `NoTerminalRunner`» даёт ту же защиту.

### D7. `IoTerminalProcessRunner` с внедряемым запуском (`codelab_client_io`)

`IoTerminalProcessRunner({TerminalProcessStart? start})`. `TerminalProcessStart` — функция запуска, возвращающая `TerminalProcessIo` (`stdout`, `stderr`, `exit`, `kill`). По умолчанию это `Process.start` с `kill` SIGTERM → SIGKILL, как сейчас. Буфер кусками, `outputByteLimit`, `outputTail`, `changes`, `waitForExit` и `kill` остаются одной реализацией (D3 change `show-terminal-output-in-tool-call`); срок `kill` при внедрённом запуске — D14. Composition root адаптирует `EmbeddedProcess` моста к `TerminalProcessIo`: это одна тонкая функция в `lib/app/` desktop и в composition root CLI.

Почему не своя реализация `TerminalProcessHandle` в app: буфер, обрезка по границе UTF-8 и хвост за O(maxBytes) — нетривиальная логика с тестами. Копия в двух приложениях стала бы вторым источником ошибок.

### D8. Composition root

- **Desktop** (`apps/codelab_desktop/lib/app/`): `localEmbeddedAgentOpener(..., execThroughClient: true)`; `EmbeddedTransportResolver` реализует `TerminalRunnerSource` и для `EmbeddedProfile` отдаёт `IoTerminalProcessRunner(start: <адаптер hostProcessLauncher>)`. Раннер приложения (`bind<TerminalProcessRunner>`) остаётся для внешних профилей.
- **CLI** (`apps/codelab_cli/lib/src/composition_root.dart`, `embedded_transport_resolver.dart`): то же. CLI печатает вызов строкой, вывода не печатает (D11 change `show-terminal-output-in-tool-call`), но путь исполнения у встроенного агента в app и CLI одинаков (решение Q7).
- `test-scenario --agent embedded` (`scriptedEmbeddedAgentOpener`) — без флага (D3).

**Реализация (итерация 2, сверено с рабочей копией 2026-12-15).**
- Desktop: `EmbeddedHostWiring` (`apps/codelab_desktop/lib/app/embedded_host_wiring.dart`) строит открыватель (`execThroughClient: true`) и `hostProcessLauncher` на одних `environment`, `localHostPaths` и логгере; `CodeLabEmbeddedAgentModule` передаёт `wiring.launcher` в `EmbeddedTransportResolver(processLauncher:)`. Адаптер `EmbeddedProcess` → `TerminalProcessIo` — `embedded_terminal_process.dart` (`exit => process.exitCode`). Шов тестов `embeddedOpener` заменяет только открыватель: запуск процессов хоста при этом остаётся настоящим.
- CLI: `buildCliRuntime` передаёт `processLauncher: hostProcessLauncher(environment:, logger: agentLogger)` в `EmbeddedTransportResolver`, а открывателю по умолчанию — `execThroughClient: true`; адаптер `_EmbeddedProcessIo` — в `embedded_transport_resolver.dart`. Стиль путей — по умолчанию моста (D4, «`hostPaths` по умолчанию»; до правки 3.7 — вычисление по `Platform.isWindows`).
- **Сценарная точка входа e2e CLI** (`apps/codelab_cli/test/e2e/support/embedded_cli_main.dart`) подставляет `scriptedEmbeddedAgentOpener` через шов `runCodelab(embeddedOpener:)` и включает `execThroughClient` только по `CODELAB_E2E_EXEC_THROUGH_CLIENT=1`; лог агента в stderr — по `CODELAB_E2E_AGENT_LOG=1`. Это согласуется с D3 (сценарный открыватель по умолчанию — `false`, остальные e2e и фикстуры не меняют путь) и D8 (рабочий бинарь включает флаг сам). Клиентская половина в e2e — настоящая: `processLauncher` composition root задаётся независимо от шва открывателя, поэтому сценарий «Команда в headless» (spec codelab-cli) проверяет рабочую проводку раннера, а флаг агента — переменная. То, что рабочий открыватель получает `execThroughClient: true`, проверяет отдельный тест composition root без шва (`apps/codelab_cli/test/composition_root_terminal_test.dart`: настоящий открыватель, лог `exec=client`). Остальные e2e без переменной идут прежним путём при проведённом раннере: агент без флага исполняет локально — отказоустойчивость половин (D3).

### D9. Процессы при сбое и закрытии

- **Обычное закрытие** (Disconnect, «Restart agent», выход из app): клиент завершает свои терминалы (`_killAllTerminalProcesses`, acp-terminal-client «Завершение активных процессов при disconnect/dispose»; change `add-client-process-shutdown-on-exit`). Раннер хоста останавливает дерево (D4). Задачи агента — `lost` (D15.4), уведомление при следующем открытии сессии.
- **Сбой процесса приложения:** дерево команды может пережить приложение. Агент `pid` не знает (`terminal/create` отвечает только `terminalId`), поэтому восстановление `job.recovery` его не найдёт: у записи `kind: terminal` проверки процесса нет. **Признак владельца не переносится (решение ревью, 2026-12-15).** Прежняя редакция предлагала ставить процессу раннера хоста признак владельца, «если механизм `ownerPid` D13.8 переносим без новой записи журнала». Он не переносим. `ownerPid` (D13.8 change `add-background-jobs`) — поле записей журнала задач `JobStarted`/`JobSettled`/`JobRecord`: pid процесса агента, владеющего задачей. Это не метка на процессе команды. Для `kind: terminal` агент pid команды не знает (`terminal/create` отвечает только `terminalId`), и проверке живости нечего проверять. Метка на самом процессе (переменная окружения, группа процессов) — уже реестр процессов хоста, то есть предмет follow-up Q6. Поэтому в этом change компенсация — только остановка дерева при обычном закрытии (выше). Задача `kind: terminal` после сбоя приложения не получает `lost`: `lost` (D15.4 `add-background-jobs`) — переход живой задачи при разрыве соединения, а после сбоя живого менеджера нет. Восстановление идёт по журналу задач при открытии сессии (`job_recovery.dart`): запись получает статус `interrupted`, `job.recovery` — `unknown`, проба процессов не вызывается (pid нет), задача не перезапускается; модель получает уведомление с фразой «It ran in the client terminal; its state is unknown.» (`job_notice_text.dart`). Дерево команды при этом может пережить приложение. Follow-up — реестр процессов хоста с уборкой после падения (Q6; tasks.md 5.6). Тест-страж восстановления `kind: terminal` (`interrupted`, `recovery: unknown`, проба не вызывалась) — tasks.md 1.20.

### D10. Наблюдаемость

- `acp.session.execution {session_id, exec: local | client, reason?}` (info) при сборке сессии сервера, только при `shellThroughClient: true` (D2). `reason`: `sandbox_required`, `host_shell_unsupported`, `client_no_terminal`. Пишется один раз на открытие сессии в сервере, не при `reattach`. То же событие для всех сессий вводит change `add-agent-remote-exec` (поля `exec`, `listing`); если он вольётся раньше, правило и поле `exec` переиспользуются, `reason` добавляется. Сведение — задачей того change, который вольётся вторым (D2).
- Клиент пишет `Started terminal process via terminal/create` (диагностика `application.terminal`, info). **Решение ревью (2026-12-15):** код (`acp_client_application.dart`, `_recordDiagnostic` после регистрации терминала) кладёт в контекст `args`. У встроенного агента `command` — оболочка (`/bin/sh`), а команда модели целиком — в `args[1]`. Значит, текст команды с возможными токенами (`curl -H "Authorization: …"`, `TOKEN=… ./deploy`) попадает в диагностику и вместе с ней в сохранённые сессии. `SecretRedactor` ловит только известные шаблоны. Это противоречит `observability.md` §12 (секретные значения, промпты) и правилу ядра §12.3 (тексты команд — только `debug`). Решение: поле `args` из контекста **удаляется**, а не маскируется. Маскирование шаблонами не гарантирует отсутствие секрета в произвольной команде, а для диагностики запуска достаточно `sessionId`, `terminalId`, `command` и `cwd`. `env` в контекст не попадал и не попадает. Правило действует для всех агентов, не только для встроенного: внешний агент тоже кладёт команду в `args`. Полный payload `terminal/create` остаётся только в трассировке протокола по политике payload (`observability.md` §11, §48а: `metadataOnly` в рабочей сборке). Задачи — tasks.md 2.9, 2.10 (блокер включения флага, разделы 3 и 4).
- Вывод команд в журнал не пишется. Журнал задач (`job.start {kind: terminal}`) — как в итерации 3.

### D11. Пакеты, зависимости, сторож, граф

| Пакет (ADR-0002) | Слой | Изменение | Исполнитель |
|---|---|---|---|
| `codelab_agent_io` | agent/io | `startHostProcess`, общий код окружения и остановки с `LocalExecutionEnv` | `[agent]` |
| `codelab_agent_acp` | agent/acp | `AcpServerConfig.shellThroughClient`, `requireLocalShell` (D12), `ClientShellOverlayEnv`, `acp.session.execution` | `[agent]` |
| `codelab_embedded` | мост | `EmbeddedAgentConfig.execThroughClient`, `EmbeddedProcessLauncher` (основной барель), `hostProcessLauncher` (`io.dart`) | `[agent]` |
| `codelab_client_acp` | client/acp | `TerminalRunnerChoice`, раннер на соединение в `connect`/`ReconnectCommand`, `terminal` по наличию раннера; диагностика `terminal/create` без `args` (D10) | `[client]` |
| `codelab_client_io` | client/io | внедряемый `TerminalProcessStart` | `[client]` |
| `codelab_client_core` | client/core | `TerminalRunnerSource`, правило для `EmbeddedProfile` | `[client]` |
| `apps/codelab_cli` | app | composition root, резолвер | `[client]` |
| `apps/codelab_desktop` | app | composition root, резолвер | `[desktop]` |

Не меняются: `codelab_acp_protocol`, `codelab_acp_transports`, `codelab_acp_testing`, `codelab_agent_core`, `codelab_agent_mcp`, `codelab_setup`, `codelab_ui`, сайт.

**Зависимости.** Новых рёбер нет: `codelab_embedded → codelab_agent_io` уже есть (allowlist `embeddedAllowlist`), а приложения уже зависят от `codelab_embedded` и `codelab_client_io`. `pubspec.yaml` не меняются; allowlist PKG-2 ядра не затронут (ядро не меняется).

**Сторож.** Новое правило в `rules.dart` не нужно. Импорт `package:codelab_embedded/io.dart` уже ограничен composition root и тестами. Основной барель моста не должен тянуть `dart:io` (существующее правило), и `EmbeddedProcessLauncher` — чистый интерфейс.

**Граф в `README.md`** не меняется.

**Public API.** Неломающие добавления: `AcpServerConfig.shellThroughClient`, `AcpServerConfig.requireLocalShell`, `EmbeddedAgentConfig.execThroughClient`, `EmbeddedProcessLauncher`/`EmbeddedProcess` (`exitCode: Future<int>`), `hostProcessLauncher({required environment, HostPaths? hostPaths, Logger? logger})` (D4), `startHostProcess({…, Logger? logger})`/`HostProcess`, `TerminalRunnerSource`, `TerminalProcessStart`/`TerminalProcessIo`, `TerminalRunnerChoice` с тремя вариантами, именованный параметр `terminal` у `AcpClientApplication.connect` и `AgentBackend.connect`, поле `terminal` у `ReconnectCommand`. Ломающее только для реализаторов `AgentBackend` вне kit (новый именованный параметр в переопределении); в репозитории это тестовые фейки — они правятся в задаче 2.8.

### D12. Обязательная песочница записи: встроенный агент исполняет локально (решение Q5)

Правило: при `permissions.exec_sandbox: required` встроенный агент исполняет `exec` (обычный и фоновый) локально, через `LocalExecutionEnv` с песочницей. При `auto` — через терминал клиента, без песочницы. При `off` — тоже через клиента. Причина: защищаемые пути и снятие защиты по одобренному `toolCallId` (PERM-4, PERM-11) не передать через `terminal/create`. Пользователь, который потребовал песочницу, получает её полностью, а не частично.

Механизм:
- `AcpServerConfig` получает необязательную функцию `bool Function(String cwd)? requireLocalShell`. Сервер не разбирает конфигурацию, решение даёт хост. Сервер вызывает функцию при выборе env сессии (D2) с путём ядра `cwd` до проверки `terminal`; `true` → `localEnv(cwd)` и `reason: "sandbox_required"`;
- `codelab_embedded` задаёт функцию по действующему значению `permissions.exec_sandbox` для папки сессии: тот же снимок конфигурации, что получает сессия (`services.projectConfig` / `configSource`); проектный слой может только ужесточать (`add-exec-os-write-sandbox`). Значение `required` → `true`;
- решение принимается при открытии сессии, как решение о фоновом режиме (D3 `add-background-jobs`). Ключ `exec_sandbox` требует перезапуска (`add-exec-os-write-sandbox`), поэтому перезагрузка конфигурации открытую сессию не переключает.

**Условие и точка проверки до merge песочницы.** Пока `add-exec-os-write-sandbox` не влит, ключа `permissions.exec_sandbox` в схеме нет. `codelab_embedded` функцию тогда не задаёт (`null`), и правило не действует: при `execThroughClient` команды идут через клиента. Точка проверки — этот change или `add-exec-os-write-sandbox`, тот, который вольётся вторым:
- если этот change вольётся первым, задача 1.10 заводит функцию и тест сервера на ней (без песочницы). `add-exec-os-write-sandbox` получает задачу: задать функцию в `codelab_embedded` по ключу и тест сценария embedded-agent «Обязательная песочница — локальное исполнение»;
- если песочница вольётся первой, задача 1.10 этого change делает и проводку в `codelab_embedded` по существующему ключу.

**Состояние на 2026-12-15.** Песочница не влита; задача 1.10 сделала функцию и тест сервера, мост функцию не задаёт. Задача проводки записана в `openspec/changes/add-exec-os-write-sandbox/tasks.md` (3.9, 3.10) со ссылкой на этот D12 и сценарий embedded-agent «Обязательная песочница — локальное исполнение». Там же — снятие оговорки «Пока ключа `permissions.exec_sandbox` нет» в требовании embedded-agent «Локальное исполнение и containment», если этот change уже архивирован. Без этой задачи при `exec_sandbox: required` после слияния песочницы команды встроенного агента молча шли бы через клиента без песочницы.

Сама песочница в этом change не реализуется.

### D13. Хост Windows: команды локально до оболочки по стилю хоста (решение ревью, 2026-12-15)

**Проблема.** `AcpClientExecutionEnv` и `AcpClientBackgroundEnv` шлют `terminal/create` с `command: "/bin/sh", args: ["-c", cmd]` (`acp_client_env.dart`), а `cwd` — в стиле ОС хоста (`SessionPaths`: `C:\proj`). На Windows `/bin/sh` нет, а запуск D4 в первой реализации ждал путь ядра. Итог при `execThroughClient` на Windows: каждый `exec` встроенного агента — ошибка запуска. Сейчас `LocalExecutionEnv` на Windows исполняет через `cmd /d /s /c` и работает. Приоритеты `AGENTS.md` §2 (корректность состояния выше UX) и правило «не ломать работающее» требуют сохранить это поведение.

**Варианты.**
- **(а) — выбран.** Сервер на хосте Windows (`AcpServerConfig.hostPaths.isWindows`) не строит составной env: `localEnv(cwd)`, `reason: "host_shell_unsupported"` (правило 2 D2). Встроенный агент на Windows ведёт себя как до change: вывод — текстом результата. Изменение — одна ветка выбора в сервере. Протокол, клиент и мост не меняются. Флаг `execThroughClient` в composition root остаётся одинаковым на всех ОС, без `Platform.isWindows` в feature-коде (§11).
- **(б)** Оболочка и `cwd` по стилю хоста: `cmd.exe /d /s /c` при `hostPaths.isWindows` в env клиента и путь ОС в запуске D4. Отвергнут для этого change. Он меняет команду `terminal/create` и для внешнего агента `codelab-agent serve` на Windows-хосте, требует проверки quoting `cmd` в связке «агент → клиент → `Process.start`» и приёмки на Windows-устройстве (`AGENTS.md` §21: только `release/*`). Это отдельная работа: follow-up change (tasks.md 5.6).

Проверка формы `cwd` в запуске D4 исправляется всё равно (путь ОС, fail-closed): процесс хоста не должен зависеть от того, что правило 2 его не вызывает.

**Как не включить флаг до исправления.** Задачи 3.2 и 4.2 (включение `execThroughClient: true` в composition root CLI и desktop) не начинаются, пока не закрыты 1.13 (правило Windows), 1.15 (`cwd` запуска), 1.17 (форма выхода), 2.8 (`TerminalRunnerChoice`) и 2.10 (диагностика без `args`). Это записано блокером в tasks.md (разделы 3 и 4) и проверяется ревью 7.1 и 7.2.

**Проверка правила Windows через мост (решение ревью 7.3, 2026-12-15): серверного теста достаточно, сквозной тест не нужен.** Решение о месте исполнения принимает только сервер (`AcpServerConfig.hostPaths.isWindows`, правило 2 D2); мост его не принимает, а лишь передаёт серверу `hostPaths` и флаг `execThroughClient`. Поэтому покрытие складывается из двух частей:
- правило — серверный тест «хост Windows» `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart` (группа «хост Windows (D13, задача 1.12)»: `exec` без `terminal/*`, лог `{exec: local, reason: host_shell_unsupported}`, приоритет над `client_no_terminal`, `execOnHost`);
- передача — мост отдаёт серверу и запуску D4 один экземпляр `HostPaths` (умолчание `hostPaths ?? localHostPaths` у `localEmbeddedAgentOpener` и `hostProcessLauncher`): `packages/dart/codelab_embedded/test/io/local_opener_host_paths_test.dart` (группа «one HostPaths instance for the server, the base env and the …» для `localEmbeddedAgentOpener` и `scriptedEmbeddedAgentOpener`) и desktop-тест `EmbeddedHostWiring` (`apps/codelab_desktop/test/app/embedded_terminal_runner_test.dart`: `environment`, `hostPaths` и логгер запуска — из одного источника).

Сквозной тест «открыватель с `hostPaths: HostPaths.windows` → `exec` без `terminal/*`» в `codelab_embedded` отвергнут: у `scriptedEmbeddedAgentOpener` нет параметра `hostPaths`, и его пришлось бы добавить как шов только ради теста, повторяющего серверную проверку (`AGENTS.md` §13: шов без второй реализации и без новой логики). Вариант на `localEmbeddedAgentOpener` в `test/io/` проверял бы то же правило сервера через настоящую конфигурацию и секреты без нового покрытия. Если мост когда-нибудь начнёт сам выбирать место исполнения (например, follow-up `add-host-style-client-shell`), сквозной тест появится вместе с этой логикой.

### D14. Срок `kill` при внедрённом запуске (решение ревью, 2026-12-15)

**Проблема.** Порт `TerminalProcessHandle.kill()` обещает: «`Future` завершается не позже чем через ~2 с» (`codelab_client_acp/lib/src/domain/terminal_access.dart`; D4 change `add-client-process-shutdown-on-exit`). После D7 `kill` делегируется `TerminalProcessIo.kill()`. Запуск по умолчанию (`Process.start`: SIGTERM → 2 с → SIGKILL корню) контракт держит. Раннер хоста зовёт `terminateTree` агента (`codelab_agent_io/lib/src/env/process_tree.dart`): снимок `ps` до SIGTERM (каждый запуск `ps` — до 2 с, `toolRunTimeout`), 2 с ожидания и повторный снимок. Обычно это ~2 с, а при зависшем `ps` — до ~6 с от вызова. Сроки ENV-5 (5 с после сигнала) соблюдаются, а «~2 с от вызова» — нет.

**Решение: уточнить контракт, срок не урезать.**
- Doc-комментарий `TerminalProcessHandle.kill()` и `TerminalProcessIo.kill()`: срок `Future` задаёт запуск. Запуск по умолчанию — ~2 с. Раннер хоста моста — сроки остановки дерева агента: обычно ~2 с, при зависшей утилите снимка — до ~6 с. Change `add-client-process-tree-termination` сводит оба к «не позже ~3 с» (`ProcessTree`, бюджет `ps` 500 мс). Задача — tasks.md 2.11 `[client]`.
- Обрезать `Future` по таймеру (`kill().timeout(2 s)`) отвергнуто. Обрезка оставила бы остановку дерева без владельца (§12: fire-and-forget без наблюдения). При выходе app (`concurrency.md` §46, общий предел 5 с) это обрывало бы SIGKILL потомкам, а без обрезки при пределе срабатывает `app.exit_timeout`, и app всё равно выходит.
- Регресса нет. Встроенный агент сейчас останавливает команды тем же `terminateTree` (`LocalExecutionEnv`), и худший случай при выходе app тот же. На Windows раннер хоста не вызывается (D13): ветка `taskkill` без предела не участвует.

**Связь с `add-client-process-tree-termination`** ([архив](../2026-12-16-add-client-process-tree-termination/design.md)). Тот change удаляет `terminateTree(Process)` из `codelab_agent_io` (его задача 5.3) и проверяет, что `codelab_embedded` её не использует. После этого change `startHostProcess` её использует. В tasks.md того change добавлены перевод `HostProcess.kill` на `ProcessTree.terminate` (`grace` 2 с) и уточнение: после D7 этого change остановка запуска по умолчанию живёт в `_DartProcessIo.kill()`, а не в `_IoTerminalProcessHandle._terminate()`.

**Журналирование отказа снимка (итерация 2).** Ревью безопасности итерации 1 (LOW) поставило условие включения флага (tasks.md 3.2, 4.2): либо влит `add-client-process-tree-termination`, либо `hostProcessLauncher` получает логгер и пишет `exec.tree_walk_failed` без полей. Выполнен второй вариант (D4, «Логгер запуска»). Поэтому диагностика раннера хоста от того change больше не зависит. Его событие клиента `terminal_process_tree_terminated` (задача 4.3 того change) раннер хоста и не дал бы: при внедрённом запуске `kill` раннера делегирует `TerminalProcessIo.kill()` → `HostProcess.kill()`, а событие пишет только запуск по умолчанию (`_DartProcessIo`). Когда тот change вольётся, `HostProcess.kill()` переходит на `ProcessTree.terminate`, а при `snapshot: failed` пишет то же `exec.tree_walk_failed` в тот же логгер; шов `ps:` теста заменяется параметром `ProcessTree` (записано в его tasks.md 5.1, 5.2).

Альтернативы — статическая защита сессии в раннере хоста без снятия и передача снятия внутри процесса между половинами моста — отвергнуты (прежняя редакция Q5): первая противоречит PERM-11 (одобрение снимает защиту для `toolCallId`), вторая — внепротокольная связь (§7).

## Связь с другими changes

- **`show-terminal-output-in-tool-call`** — база показа; архивирован 2026-12-15, в `develop`.
- **`add-background-jobs`** (итерация 3) — env клиента с фоном, зеркало, D15.5; архивирован 2026-12-13. Правило D15.1 «при `localEnv` выбор не делается» уточняется D2 этого change.
- **`add-exec-os-write-sandbox`** — правило D12; точка проверки — тот change, который вольётся вторым. Задачи проводки записаны в его tasks.md (3.9, 3.10).
- **`add-agent-remote-exec`** — общее событие `acp.session.execution` (D10). Сведение правил — задача 4.3 в его tasks.md. Живой текст при локальном исполнении — follow-up change (Q4).
- **`add-client-process-tree-termination`** ([архив](../2026-12-16-add-client-process-tree-termination/design.md)) — общий `ProcessTree`; перевод `HostProcess.kill` и место остановки по умолчанию (D14) записаны в его tasks.md (4.2, 5.2).
- **`add-subagent-board`** (план) — `_codelab/jobs/*` остаются для доски (D1).
- **`stream-background-job-output`** — поток `terminalEvents` снимает опрос `terminal/output` и у встроенного агента (Q8); его задачи 1.9a, 2.10c, 2.15 ждут этого change.

## Follow-up (tasks.md 5.6)

Каталоги changes под follow-up заранее не создаются: в проекте задача без своего change записывается строкой бэклога `docs/architecture/proposals/delivery-roadmap.md` §10.4 и получает change, когда её берут в работу (образец — строка «П3», ставшая `add-client-process-tree-termination`). Записаны три строки:

| Рабочее имя change | Исполнители | Откуда | Суть |
|---|---|---|---|
| `show-local-exec-live-output` | `[agent]`, `[client]`, `[desktop]` | Q4, числа Q2 | Живой текстовый хвост обычного `exec` при локальном исполнении (накопленный хвост в `ToolCallProgress`, `ToolCallView.liveOutput`; хвост 16 384 символа, окно 100 мс, без пометки «Earlier output omitted»). Нужен `serve --local-exec` и встроенному агенту в ветках D2, правила 1–3 (песочница `required`, хост Windows, клиент без `terminal`). Фон при локальном исполнении уже показывает модель B change `stream-background-job-output`; здесь — только обычный `exec` |
| `add-host-process-registry` | `[agent]`, `[client]` | Q6, D9 | Реестр процессов, запущенных раннером хоста, с уборкой деревьев после сбоя приложения при следующем запуске; признак владельца (аналог `ownerPid` D13.8 `add-background-jobs` для процесса команды, а не для записи журнала задач) — там же. Без него дерево `kind: terminal` после сбоя переживает приложение (D9) |
| `add-host-style-client-shell` | `[agent]`, `[client]` | D13, вариант (б) | Оболочка и `cwd` по стилю хоста для команд через `terminal/*` клиента: `cmd.exe /d /s /c` при `hostPaths.isWindows`, путь ОС в запуске D4; снимает правило 2 D2 (`host_shell_unsupported`). Меняет `terminal/create` и внешнего `codelab-agent serve` на Windows-хосте; quoting `cmd` в связке «агент → клиент → `Process.start`», приёмка на Windows в `release/*` |

## Перед слиянием и при архивации

- **Оговорки о ветке в архитектурных документах.** Перед merge `feature/show-embedded-exec-output` в `develop` (или, если не успели, при архивации change) убрать оговорки вида «реализован в ветке `feature/show-embedded-exec-output`, в `develop` не влит» и привести статус к «влит в `develop`, PR #…»: `docs/architecture/proposals/agent-core/17-9-background-commands.md` (~802, ~876), `docs/architecture/proposals/dart-agent-and-clients/09-12-stage-7-embedded.md` (~226), `docs/architecture/proposals/delivery-roadmap.md` (~676). Исполнитель — `codelab-architect`; задача — tasks.md 8.1.
- **Наблюдение, вне scope (follow-up, не блокер): клиентский containment `cwd` лексический.** `resolveWithinWorkingDirectory` (`packages/dart/codelab_client_acp/lib/src/domain/fs_access.dart:81`) нормализует путь лексически и symlink не разрешает: `cwd` внутри рабочей папки, указывающий symlink-ом наружу, проходит клиентскую проверку. Doc-комментарий функции называет это принятым остаточным риском, а архивный `openspec/changes/archive/2026-09-04-add-acp-fs-client-support/design.md` (строки 37, 47) требует отклонять «symlink за пределы cwd» канонизацией (`resolveSymbolicLinksSync`) — код и решение расходятся. Для встроенного агента это не дыра: первый рубеж — `BoundedEnv` агента (разрешает symlink, `agent-core-architecture` §4.4) до `terminal/create`, а проверка клиента во встроенном режиме — повторная (раздел «Риски», «Permissions и containment»). Для внешнего агента клиентская проверка — единственный компенсирующий контроль исключения `terminal/*` и `fs/*` (`AGENTS.md` §10), поэтому её сверка с §10 («выход за пределы ДОЛЖЕН отклоняться») — отдельная задача: строка бэклога или change по клиентскому containment. Этот change поведение проверки не меняет. Задача — tasks.md 8.2.

## Документация

`codelab-architect` вместе с кодом:
- `docs/architecture/proposals/agent-core-architecture.md` §10.4 (`embedded-*`: shell через клиента при `execThroughClient` и `terminal`) и §13.1 (`AcpServerConfig.shellThroughClient`);
- `agent-core/17-9-background-commands.md` §17.9.8 — строка встроенного режима;
- `dart-agent-and-clients/09-12-stage-7-embedded.md` — исполнение и раннер хоста;
- `docs/architecture/permissions.md` — исключение `terminal/*` во встроенном режиме и раннер хоста.

**Сделано 2026-12-15 (tasks.md 5.1), сверено с кодом итераций 1–2:** §10.4 (`10-core-assembly-and-profiles.md`: строки `shellExec` и `backgroundJobs` `embedded-*`, абзац «Команды встроенного агента через терминал клиента»); §13.1 (`13-acp-adapter.md`: поля `shellThroughClient`, `requireLocalShell`, `hostPaths`, таблица четырёх правил с `reason`, `ClientShellOverlayEnv`, `execOnHost`, `acp.session.execution`), §13.9 (раннер хоста для `terminal/*` встроенного агента), §13.12.1 (модели A/B по правилам §13.1); §17.9.8 (абзац о встроенном агенте через терминал клиента, Q8); `09-12-stage-7-embedded.md` (пересмотр D4 `add-embedded-agent-mode`: `EmbeddedProcessLauncher`, `hostProcessLauncher` с логгером, `TerminalRunnerSource`, `TerminalRunnerChoice`, `IoTerminalProcessRunner(start:)`, диагностика без `args`, сырой `exitCode`, срок `kill`); `permissions.md` (раздел 2, «Встроенный агент и `terminal/*`»; раздел 58). Follow-up — строки бэклога `delivery-roadmap.md` §10.4 (раздел «Follow-up» выше).

Исполнитель задачи правит `packages/dart/codelab_embedded/AGENTS.md` §1 («Профили `embedded-*` исполняют файлы и команды сами»: строка противоречит новому абзацу про `execThroughClient`, tasks.md 1.8a). `docs-writer` — продуктовая документация пакетов (README и `doc/` `codelab_embedded`, `codelab_agent_acp`, `codelab_agent_io`, `codelab_client_io`, `codelab_client_acp`, `codelab_client_core`; tasks.md 5.7) и пользовательская документация desktop, CLI и `docs/user/` (5.2).

## Риски

- **Второй рубеж PERM-11 (песочница записи ОС).** Защищаемые пути и снятие защиты для одобренного `toolCallId` не передать через `terminal/create`, а `_meta` выдумывать нельзя. Компенсация (D12): при `exec_sandbox: required` встроенный агент исполняет локально с песочницей. При `auto` и `off` команды через клиента идут без песочницы, только с первым рубежом — текстовой проверкой ядра до запроса. Остаточный риск при `auto` пользователь принял (Q5).
- **Процессы-сироты после сбоя приложения** (`job.recovery` не видит `kind: terminal`). Компенсация: только остановка дерева при обычном закрытии; признак владельца не переносится (D9). **Follow-up:** отдельный change — реестр процессов хоста с уборкой после падения (Q6).
- **Хост Windows** (D13). Встроенный агент на Windows исполняет локально (`host_shell_unsupported`) и вывода в строке не показывает, как до change. Пользователь Windows не получает улучшения до follow-up (оболочка по стилю хоста).
- **Скрипты навыков** (D2, `execOnHost`). При исполнении через клиента `exec` с `cwd` в каталоге навыка вне рабочей папки отклоняется с подсказкой. Модели, привыкшие к локальному исполнению, получат ошибку инструмента вместо запуска. Подсказка ведёт к пути, который работает (абсолютный путь скрипта, `cwd` рабочей папки).
- **Срок `kill` раннера хоста** (D14). До перевода на `ProcessTree` при зависшем `ps` — до ~6 с вместо ~2 с. При выходе app срабатывает `app.exit_timeout`.
- **Отказ снимка дерева у раннера хоста журналируется** (итерация 2; D4 «Логгер запуска», D14). `HostProcess.kill` не пробрасывает ошибку снимка, но пишет `exec.tree_walk_failed` без полей в логгер агента, переданный composition root, — как `LocalExecutionEnv`. От `terminal_process_tree_terminated` change `add-client-process-tree-termination` диагностика не зависит. Остаток: в CLI событие видно только при `--verbose` или в списке событий (как все события встроенного агента); в desktop — в журнале приложения.
- **Задержка и нагрузка зеркала** (замер 5.5, решение Q8). С клиентом CodeLab (desktop, CLI) зеркала нет: клиент с раннером объявляет `terminalEvents`, и фоновая задача идёт путём `outputSource: stream` без периодического и внеочередного опроса (change `stream-background-job-output`, D6; проверка в связке со встроенным агентом — его задачи 2.10c и 2.15). Запасной путь опросом остаётся для клиента без `terminalEvents`: задержка `job_output` до `jobs.poll_interval` (5 с) и сериализация буфера до `jobs.buffer_bytes` (1 МиБ) в JSON в isolate агента и клиента. Его стоимость измерена (Q8): ~28 мс работы на опрос, ≤ 4 задач (`jobs.max_running`) — до ~0,1 с за 5 с, то есть 1–2 пропущенных кадра 60 Гц на опрос. Не измерены Windows, слабое железо и UI-isolate Flutter; ручная проверка 4.5 смотрит на заметные подтормаживания.
- **Гонки и поздние события (§9, §12).** Раннер на соединение привязан к поколению (D6): поздний `terminal/create` старого агента отбрасывается. `lost` при разрыве (D15.4), release и выход процесса (D5 change `show-terminal-output-in-tool-call`) — существующие правила.
- **Permissions и containment (§10).** Разрешение спрашивает агент до `terminal/create`. `cwd` проверяют дважды. Клиентского одобрения нет — исключение `terminal/*` §10; во встроенном режиме клиент и агент — один процесс, поэтому проверка клиента — повторная, а не независимая.
- **ENV-6.** Держится только при раннере моста. Отказоустойчивость D6 (встроенный без раннера → `terminal: false`) и D3 (флаг выключен по умолчанию). Тест на переменную окружения приложения, не попадающую в процесс (задача 1.2).
- **Журналы.** Команда модели в `args` диагностики клиента подтверждена ревью; `args` удаляется из контекста (D10, tasks.md 2.9–2.10, блокер включения флага).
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
- **Q8. Опрос зеркала — решено (`codelab-architect`, 2026-12-15, по замеру 5.5): значения не меняются.** `jobs.poll_interval` остаётся 5 с, `jobs.buffer_bytes` — 1 МиБ; отдельного значения для профилей `embedded-*` нет. Поведение не меняется, поэтому решение принято без вопроса пользователю; пересмотреть его может пользователь.

  **Замер.** Стенд `packages/dart/codelab_embedded/benchmark/terminal_mirror_poll_benchmark.dart`, вне CI и вне `melos run check`: настоящий встроенный агент (`scriptedEmbeddedAgentOpener`, `execThroughClient: true`), клиент без `_meta.codelab.background` и `terminalEvents` (запасной путь опросом), процесс с непрерывным выводом (`yes`) через `hostProcessLauncher`, клиент-заглушка отвечает на `terminal/output` последним 1 МиБ вывода; таймер 1 мс в том же isolate показывает задержку цикла событий.

  | Режим | Обработчик опроса у клиента-заглушки | Макс. задержка таймера вокруг опроса | p50 / p99 между опросами | Ответ |
  |---|---|---|---|---|
  | AOT (`dart compile exe`, критерий) | 28–29 мс (один опрос — 21 мс) | 25–35 мс; один выброс 73 мс в первом из двух прогонов | 1,0 / 1,1–1,2 мс | ≈ 1 МиБ |
  | JIT (`dart run`, справочно) | 12–23 мс | 16–37 мс; один выброс 330 мс (причина не исследована) | — | ≈ 1 МиБ |

  Машина: Apple M1 Max, macOS arm64, Dart 3.13.0. Ограничения: клиент — заглушка, а не `TerminalProcessRunner` (мост от клиентских пакетов не зависит); сборка ответа в заглушке — заметная часть 28 мс, поэтому число — оценка сверху для агентской стороны и проводки пары. Windows и слабое железо не мерялись. Выводов про UI-isolate Flutter (растеризация, сборка кадра) замер не даёт.

  **Почему значения не меняются.**
  1. *Путь опроса в рабочей паре не используется.* `AcpClientApplication` объявляет `_meta.codelab.terminalEvents`, когда у соединения есть раннер (`codelabClientExtensionsMetaFor(terminal: runner != null)`), а при `execThroughClient` раннер есть всегда (D6, D8). `AcpClientBackgroundEnv` внутри `ClientShellOverlayEnv` просит поток по тем же capability соединения (`terminalEventsConsent(_link.capabilities)`), и `JobManager` для `outputSource: stream` не заводит ни зеркала, ни таймера опроса (`job_manager.dart`; change `stream-background-job-output`, D6). Замеренный путь — запасной, для клиента без расширения; у встроенного агента такой клиент — только тесты и стенд. Связка «встроенный агент + поток» закрепляется тестом 2.10c и повторным замером 2.15 change `stream-background-job-output` (ждут этого change).
  2. *Даже на запасном пути стоимость приемлема.* ~28 мс (оценка сверху) раз в 5 с на задачу — ~0,6 % времени isolate; при `jobs.max_running` 4 — до ~0,1 с за 5 с. Это 1–2 пропущенных кадра 60 Гц на опрос, но не блокировка. Выброс 73 мс — единичный, в первом из двух прогонов AOT (причина не исследована); выброс 330 мс получен в JIT, который в релизе не используется (релиз Flutter — AOT).
  3. *Уменьшение буфера дорого обходится.* `jobs.buffer_bytes` задаёт и `outputByteLimit` терминала клиента (§17.9.8): меньший буфер урезал бы и историю `job_output` модели, и хвост, который пользователь видит в строке вызова. Отдельное значение для `embedded-*` — новая семантика конфигурации ради пути, который в рабочей паре не работает. Удлинение `poll_interval` ухудшает задержку `job_output` на запасном пути, укорочение — нагрузку.

  **Когда пересмотреть** (вопрос пользователю): если повторный замер 2.15 change `stream-background-job-output` покажет на пути потока задержку больше кадра (16 мс) или ручная проверка 4.5 (а позже — приёмка `release/*` на Windows) покажет заметные подтормаживания UI при фоновой команде с непрерывным выводом.
