## Why

Change `add-client-process-shutdown-on-exit` (архив 2026-11-13) ограничил завершение клиентских процессов эскалацией `SIGTERM` → 2 с → `SIGKILL`, но сигналы получает только корень:

- `IoTerminalProcessRunner.kill()` (`codelab_client_io`) — процесс команды ACP `terminal/*`;
- `StdioAcpTransport.close()` (`codelab_acp_transports`) — процесс внешнего stdio-агента.

Потомки корня сигналов не получают. Команда агента `npm run dev`, `sh -c "server & wait"` или обёртка `npx` запускает внуков. Когда корень умирает, внуки переходят к init и продолжают работать: после `terminal/kill`, после закрытия транспорта при Reconnect и после выхода из app. Это остаточный риск прежнего change («Потомки `terminal/*` и stdio-агента», вопрос Q2). Пользователь решил вынести его в отдельный change, это он.

Это расходится с требованиями и документами:
- ACP `terminal/kill` «terminates a command» (`docs/protocols/acp/protocol/10-Terminal.md`, «Killing Commands»), а команда продолжает работать в потомках;
- `docs/architecture/platform-integration.md` §23: после закрытия приложения сирот быть не должно;
- spec `acp-terminal-client` «Завершение активных процессов при disconnect/dispose»: при disconnect не должно оставаться висящих дочерних процессов.

Обход дерева уже есть у агента: `terminateTree`, `descendantsOf` и `terminatePids` в `codelab_agent_io/lib/src/env/process_tree.dart` (`agent-core-architecture` §4.6). Им останавливаются `exec`, `kill()` фоновой задачи и stdio-серверы MCP, а помощники файла использует ещё и проба процессов `LocalProcessProbe` (change `add-background-jobs`, архив 2026-12-13). Клиенты не могут его импортировать: `codelab_agent_*` запрещён клиентам allowlist сторожа, а `codelab_acp_transports` не может зависеть ни от агента, ни от `codelab_client_io`.

Часть недостатков агентской реализации, известных при подготовке change, исправил change `add-background-jobs` (D13.9): `ps` ищется по абсолютным путям, а не по `PATH`; каждый запуск `ps` ограничен 2 с; при отказе снимка корень всё равно останавливается по handle (`SIGTERM` → пауза → `SIGKILL`), `exec` и закрытие MCP исключения не бросают и пишут `exec.tree_walk_failed` / `mcp.server.tree_walk_failed`. Остались недостатки: потомкам при раннем выходе корня сразу уходит `SIGKILL`; сигнал по pid из снимка не сверяет, тот ли это процесс (у MCP снимок используется через 7 с и больше); на Windows `taskkill` запускается по имени, а не по абсолютному пути. Пользователь решил (2026-11-13, Q3) перевести клиент и агента на одну реализацию в этом change.

## What Changes

- **Новый пакет без стороны `packages/dart/codelab_process`** (ADR-0002) с `ProcessTree`. Пакет — чистый Dart с `dart:io`, зависит только от `meta`, пакетов `codelab_*` не знает. Его используют `codelab_acp_transports` (только `lib/src/io/`), `codelab_client_io` и `codelab_agent_io` (design.md, D1, D10).
- **Алгоритм (POSIX).**
  1. Снимок `ps -A -o pid=,ppid=,lstart=` (`LC_ALL=C`) берётся, пока корень жив.
  2. `SIGTERM` уходит всему дереву одним проходом.
  3. Срок `grace` общий для дерева: ожидание выхода корня и опрос оставшихся потомков.
  4. Повторный снимок ловит новых потомков.
  5. `SIGKILL` получают все выжившие. Кода выхода после него не ждут.

  Потомок получает тот же срок, что и корень, даже если корень вышел раньше (D2). Процесс в дереве — пара (pid, время старта): перед каждым `SIGTERM` и `SIGKILL` пара сверяется по чтению таблицы того же прохода, иначе сигнала нет (D7). Сигналы никогда не получают pid ≤ 1, свой процесс и его предки; обход защищён от циклов, неполное чтение (нет корня или своего pid) — отказ (D2).
- **Клиент.** `terminal/kill` снимает дерево в начале `kill()`: по D4 прежнего change живой корень — его предусловие. `StdioAcpTransport.close` снимает дерево до закрытия stdin. Потомки агента, пережившие его выход по EOF, получают `SIGTERM` → 2 с → `SIGKILL` (D3; решение пользователя, Q1).
- **Агент (D9).** `LocalExecutionEnv.exec`, `kill()` фоновой задачи `LocalExecutionEnv` и MCP `StdioProcessTransport.close` переходят на `ProcessTree` с прежними сроками: 2 с у `exec` и фоновой задачи; EOF 2 с и 5 с у MCP. Из `codelab_agent_io/lib/src/env/process_tree.dart` уходят только `terminateTree(Process)` и `descendantsOf`; помощники пробы процессов остаются в `codelab_agent_io` (решение пользователя 2026-12-14, Q4). Наблюдаемые изменения агента:
  - потомок получает остаток срока вместо немедленного `SIGKILL`, когда корень вышел раньше;
  - `ps` при остановке `exec`, фоновой задачи и MCP ограничен 500 мс вместо 2 с с общим бюджетом на операцию (проба процессов сохраняет 2 с; решение пользователя 2026-12-14, Q5);
  - сигнал потомку — только после сверки пары (pid, время старта); при отказе повторного снимка `SIGKILL` получает только корень;
  - на Windows `taskkill.exe` — по абсолютному пути с пределом 2 с; его отказ даёт `exec.tree_walk_failed`, а у `kill()` фоновой задачи — ошибку, `job.kill_failed` и занятый до выхода процесса слот;
  - `kill()` фоновой задачи при отказе снимка завершается типизированной ошибкой вместо `ProcessException`;
  - запасное ожидание кода после `SIGKILL` у MCP ограничено 9 с от начала закрытия, чтобы закрытие укладывалось в 10 с.

  Остановка корня без снимка, логи `exec.tree_walk_failed` и `mcp.server.tree_walk_failed`, ошибка `kill()` фоновой задачи при отказе снимка и поиск `ps` по абсолютным путям сохраняются (requirement «Остановка своего процесса без обхода дерева» spec `agent-execution-env`).
- **Пределы не растут.** Каждый вызов `ps` ограничен 500 мс; чтения до `SIGTERM` и по сроку делят один бюджет 500 мс на операцию, опрос не выходит за срок, после первого отказа `ps` в этой операции больше не вызывается, а снимок `failed`, переданный в `terminate`, не вызывает `ps` вовсе. Худший случай:
  - клиент: `kill()` ≤ 2,5 с, `close(timeout: 2 с)` ≤ 4,5 с — в пределах 5 с выхода; `close()` — ≤ `timeout` + 2,5 с;
  - агент: ENV-5 (5 с) и 10 с закрытия MCP соблюдаются (D4).
- **Поиск и отказ `ps`.** `ps` запускается по абсолютному пути — первому существующему из `/bin/ps`, `/usr/bin/ps` (правило `add-background-jobs`, D13.9, мера 3, теперь и для клиента; решение пользователя 2026-12-14, Q6 — на NixOS и Guix клиент теряет обход потомков). Отказ чтения — потомки сигналов этого и следующих проходов не получают, корень — получает, без исключения, итог `snapshot: failed` (D5). **Windows** — `%SystemRoot%\System32\taskkill.exe /T /F` при живом корне, иначе завершение корня средствами `dart:io` (D6); тот же абсолютный путь получает проба процессов агента.
- **Гонки.** Сохраняются `kill()` вышедшего процесса как no-op и мемоизированный `close` с сокращаемым сроком EOF (D4 и D13 прежнего change). Сигнал потомку уходит только после сверки пары (pid, время старта) по чтению того же прохода (D7).
- **Журнал клиента без секретов** (D8; решение пользователя, Q2). Новые события с полями `descendants`, `killed`, `snapshot`:
  - `terminal_process_tree_terminated` — пишет `IoTerminalProcessRunner(logger:)`;
  - `stdio_agent_tree_terminated` — пишет composition root через обратный вызов `StdioAcpTransport(config, onTreeTerminated:)`, если были сигналы или снимок не получен.
- **Сторож (D10).**
  - `package:codelab_process/` добавляется в `webUnsafe`;
  - новое правило пакета: без Flutter и без `package:codelab_`;
  - allowlist `codelab_process = {meta}`;
  - `codelab_process` добавляется в allowlist `codelab_client_io` и `codelab_agent_io`;
  - новый обратный allowlist: от `codelab_process` зависят только `codelab_acp_transports`, `codelab_client_io` и `codelab_agent_io`.
- **ACP.** Новых методов, полей и состояний нет. Статус выхода terminal-процесса по-прежнему выводится из кода выхода корня (D14 прежнего change).

## Не входит

- Потомки корня, который уже вышел сам до начала завершения (`sh -c "sleep 600 &"`), и потомки stdio-агента или MCP-сервера, упавшего до `close`. Их связь с корнем теряется в момент выхода корня, восстановить её снимком нельзя. Остаточный риск (Risks).
- Процессы, которые сами ушли из дерева: двойной `fork`, `setsid`, `nohup … &` у вышедшего родителя. Это намеренный уход, как `disown` у терминала пользователя (`platform-integration.md` §23).
- Смена сроков `grace` агента (`exec` и фоновая задача 2 с, MCP 2 + 5 с) и новые события журнала агента.
- Проба процессов `LocalProcessProbe` (восстановление сирот по pid из журнала, change `add-background-jobs`): её контракт и помощники в `codelab_agent_io` не меняются (Q4); меняется только запуск `taskkill` по абсолютному пути (D6).
- Аварийное завершение app (крах, `SIGKILL` самому app): обработчик выхода не вызывается, как и раньше.
- Терминал пользователя (панель Terminal, PTY): у него своя модель `hangUp` → `kill`, а потомков завершает ядро через сеанс PTY.
- Укорочение grace встроенного агента (Q3 прежнего change) — отдельный change.

## Capabilities

### New Capabilities

- `process-tree-termination`: пакет `codelab_process` — снимок дерева, идентичность процесса парой (pid, время старта), защищённые pid, переданный снимок, алгоритм завершения, бюджет вызовов `ps`, отказ снимка, Windows, итог без идентифицирующих данных.

### Modified Capabilities

- `acp-terminal-client`: изменено «Принудительное завершение terminal-процесса» — сигналы получает дерево потомков; событие `terminal_process_tree_terminated`; отказ снимка; Windows.
- `agent-transports`: изменено «Stdio transport» — снимок до EOF, сигналы дереву, потомки, пережившие выход агента по EOF, обратный вызов `onTreeTerminated`.
- `agent-execution-env`: изменены «LocalExecutionEnv пакета codelab_agent_io» (завершение дерева через `codelab_process`, общий срок потомков), «Фоновый запуск в LocalExecutionEnv» (`kill()` через `ProcessTree`), «Проба процессов ОС» (правило поиска `ps` действует в `ProcessTree`, `taskkill` пробы по абсолютному пути, помощники остаются в `codelab_agent_io`) и «Остановка своего процесса без обхода дерева» (отказ снимка — итог `ProcessTree`, предел и бюджет `ps`, отказ `taskkill` на Windows, типизированная ошибка `kill()`).
- `agent-mcp-client`: изменено «stdio-транспорт MCP» — закрытие через `codelab_process`, одна ветка завершения дерева с общим сроком потомков, сверка пары, верхняя граница ожидания кода после `SIGKILL`.
- `workspace-architecture`: изменены «Границы пакетов monorepo» (новый пакет) и «Автоматический сторож границ пакетов» (правило `codelab_process`, `webUnsafe`, allowlist, обратный allowlist; текст allowlist ядра приведён к коду — `path`).

## Impact

- **Новый пакет `packages/dart/codelab_process`**: `pubspec.yaml`, `AGENTS.md`, `README.md`, `doc/`, `lib/`, `test/`; своего `analysis_options.yaml` нет — пакет наследует корневой, как остальные пакеты `packages/dart/`; член `workspace:` корневого `pubspec.yaml`.
- **`packages/dart/codelab_acp_transports`**: зависимость `codelab_process`; `StdioAcpTransport` — снимок до EOF, сигналы дереву, необязательный параметр `onTreeTerminated` (совместимо); тесты `test/io/`; `AGENTS.md` §2.
- **`packages/dart/codelab_client_io`**:
  - зависимость `codelab_process`;
  - `IoTerminalProcessRunner({Logger? logger})` — `const` сохраняется;
  - `ioTransportResolver({SecretSource? secrets, Logger? logger})` и функция обратного вызова журнала для фабрик app;
  - `AGENTS.md` §2.
- **`packages/dart/codelab_agent_io`**: зависимость `codelab_process`; `env/local_execution_env.dart` (`exec` и `_LocalBackgroundProcess.kill()`, типизированная ошибка `kill()`), `mcp/stdio_process_transport.dart`; из `env/process_tree.dart` уходят `terminateTree(Process)` и `descendantsOf`, помощники пробы остаются (Q4); `env/process_probe.dart` — `taskkill` по абсолютному пути; `AGENTS.md` §2.
- **`packages/dart/codelab_client_acp`**: только doc-комментарий порта `TerminalProcessHandle.kill()`.
- **`packages/dart/codelab_architecture_tests`**: `rules.dart`, `pubspec_allowlist_test.dart`.
- **Приложения**: `apps/codelab_desktop/lib/app/app_scope.dart` и `apps/codelab_cli/lib/src/composition_root.dart` — проводка логгера. Новых зависимостей у приложений нет.
- **Не меняются**: `codelab_client_core`, `codelab_embedded`, `codelab_setup`, `codelab_agent_core`, `codelab_agent_acp`, `codelab_agent_mcp`, `apps/codelab_agent`.
- **Документы**:
  - корневой `AGENTS.md` §5 и `README.md` (граф) — задачи;
  - продуктовая документация пакетов (`README.md` и `doc/` `codelab_acp_transports`, `codelab_client_io`, `codelab_client_acp`, `codelab_agent_io`, `codelab_agent_core`, `codelab_agent_mcp`, `apps/codelab_desktop`, нового пакета) — задачи `docs-writer`;
  - `docs/architecture/platform-integration.md` («Где в коде», §22–§23, §45), `concurrency.md` («Где в коде», §19, §46), `observability.md` §35 и §40, `layers-and-dependencies.md` («Где в коде», §2, §35, §42, §53), `technology-stack.md` §14, `proposals/agent-core/01-layers-and-packages.md` (allowlist `codelab_agent_io`), `proposals/agent-core/04-execution-env.md` (§4.2, §4.6), `06-tools.md`, `17-9-background-commands.md` — обновлены при подготовке change и сверены с `develop` после `add-background-jobs`.
