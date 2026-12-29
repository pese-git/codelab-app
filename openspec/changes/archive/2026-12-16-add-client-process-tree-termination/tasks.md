Задачи кода идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2): сначала красный тест, затем код. В скобках — требование спецификации и сценарий или решение design.md. Красный тест коммитится отдельно до кода; коммит — только по просьбе пользователя.

Метки исполнителей:
- `[protocol]` — `packages/dart/codelab_acp_transports`, а также новый пакет `packages/dart/codelab_process` и сторож `packages/dart/codelab_architecture_tests` (общий нижний слой, не принадлежит ни клиенту, ни агенту);
- `[client]` — `packages/dart/codelab_client_io`, doc-комментарий в `packages/dart/codelab_client_acp`, `apps/codelab_cli`;
- `[agent]` — `packages/dart/codelab_agent_io`;
- `[desktop]` — `apps/codelab_desktop` (`lib/app/`, `test/app/`).

Продуктовую документацию пакетов (`README.md`, `doc/`) ведёт `docs-writer` (шаг 2а `/implement`, `CLAUDE.md`); метки для него в наборе нет, поэтому задача 8.5 помечена «`docs-writer`».

Порядок:
- 1 (пакет и его тесты) и 2 (сторож) — первыми;
- 3, 4 и 5 зависят от 1 и идут параллельно;
- 6 и 7 зависят от 4.3–4.4 (параметры `logger`, `onTreeTerminated` и функция журнала);
- 8.2–8.3 — вместе с 1 (`AGENTS.md`, `README.md`); 8.5 — после 3–5, по diff;
- 10 — последним.

Один PR в `develop` из `feature/add-client-process-tree-termination`.

Все тесты процессов — на Dart VM с реальными `/bin/sh`, `testOn: '!windows'`. Pid внука пишется в файл во временной папке. «Процесс мёртв» проверяется отсутствием pid в `ps -A -o pid=`: внук не ребёнок теста (D11).

## 1. Пакет `codelab_process` `[protocol]`

- [x] 1.1 `[protocol]` Каркас пакета `packages/dart/codelab_process` (D1, D10):
  - `pubspec.yaml` (`name: codelab_process`, `resolution: workspace`, `dependencies: meta`, `dev_dependencies: lints, test`);
  - своего `analysis_options.yaml` не создавать: как остальные пакеты `packages/dart/`, пакет наследует корневой `analysis_options.yaml`;
  - пустой барель `lib/codelab_process.dart` с doc-комментарием библиотеки (§15);
  - `AGENTS.md` пакета: назначение, границы (без Flutter, без `package:codelab_`, только `meta`), кто импортирует (`codelab_acp_transports` из `lib/src/io/`, `codelab_client_io`, `codelab_agent_io`), внутри `lib/` импорты только относительные (правило сторожа `package:codelab_` запрещает и самоимпорт `package:codelab_process/`), тесты на реальных процессах.

  Член `workspace:` корневого `pubspec.yaml`, затем `fvm dart run melos bootstrap`.
- [x] 1.2 `[protocol]` Красный модульный тест `packages/dart/codelab_process/test/process_tree_test.dart` через шов конструктора `ProcessTree` с внедрённым чтением таблицы, запуском `taskkill`, своим pid и признаком платформы (process-tree-termination «Завершение дерева дочерних процессов», сценарии «Чужой pid не получает сигнал», «Защищённые pid», «Цикл в таблице», «Неполное чтение», «Переданный снимок не получен», «Снимок взят до EOF, корень жив», «Утилита снимка недоступна», «Утилита снимка зависает», «Бюджет делится между чтениями», «Windows»; D2–D7):
  - разбор вывода `pid ppid lstart` (пробелы, пустые и мусорные строки, отрицательные pid и ppid, нераспознанное время старта — строка отброшена), обход в ширину, корень не входит в потомков;
  - цикл (родителем корня записан его потомок) — обход конечен, потомки без повторов;
  - неполное чтение: корень жив, а его pid нет; нет своего pid → `snapshot: failed`, потомки без сигналов;
  - защищённые pid: pid 1, свой pid и pid предка среди потомков корня — сигналов не получают;
  - **чужой pid:** член снимка (P, T1), в чтении перед `SIGTERM` — (P, T2) → ни `SIGTERM`, ни `SIGKILL` P, дети P не в повторном снимке; то же, когда пара меняется только перед `SIGKILL`;
  - переданный снимок: `failed` → ни одного вызова `ps`, сигналы только корню; `ok` при живом корне → новое чтение, новые дети корня в составе; `ok` при вышедшем корне → корень без сигналов; снимок другого корня → `ArgumentError`;
  - нет `ps` ни по одному пути из списка, отказ запуска и ненулевой код `ps` → `snapshot: failed`, `descendants: 0`, корень получает `SIGTERM`, исключения нет;
  - `ps`, положенный первым в `PATH`, не запускается: берётся первый существующий из `/bin/ps`, `/usr/bin/ps` (`add-background-jobs`, D13.9, мера 3); чтение идёт с `LC_ALL=C`;
  - бюджет: `ps` не уложился в 500 мс → принудительно завершён, в этой операции больше не вызывается, итог `failed`, `terminate` ≤ ~`grace` + 0,5 с; чтение до `SIGTERM` 300 мс и зависший повторный снимок → его срок 200 мс; вызов опроса не выходит за срок `grace`;
  - отказ только повторного снимка → `SIGKILL` получает только корень (если не вышел), потомки — нет, итог `failed`;
  - Windows: запускается `%SystemRoot%\System32\taskkill.exe /T /F /PID`; пустой, относительный или с `..` `SystemRoot` и отсутствующий файл → отказ без запуска; отказ `taskkill` при живом корне → `Process.kill` корню, `snapshot: failed`; ненулевой код при вышедшем корне — не отказ; `snapshot()` → `unsupported`.
- [x] 1.3 `[protocol]` Красный тест на реальных процессах в том же пакете (сценарии «Внук игнорирует SIGTERM», «Потомку не сокращают срок», «Потомок, рождённый после SIGTERM», «Корень уже вышел, снимок взят раньше», «Срок задаёт вызывающий»; D2, D3, D7):
  - `sh -c 'sh -c "trap \"\" TERM; while :; do sleep 1; done" & echo $! > pid; wait'`: через ~2 с внук мёртв, итог `descendants ≥ 1`, `killed ≥ 1`, `snapshot: ok`;
  - корень и потомок выходят по `SIGTERM` → `terminate` раньше 2 с, `killed: 0`;
  - потомок с `trap 'sleep 1; exit 0' TERM` при мгновенно вышедшем корне не получает `SIGKILL`;
  - ребёнок, порождённый обработчиком `SIGTERM` корня, получает `SIGKILL`;
  - снимок взят до выхода корня → сигналы только живому потомку, вышедшим — нет;
  - `grace: 5 с` → `SIGKILL` через ~5 с.
- [x] 1.4 `[protocol]` Реализация `lib/src/process_tree.dart`, экспорт из `lib/codelab_process.dart`:
  - `ProcessTree` (`const ProcessTree()` и конструктор `@visibleForTesting`), `snapshot(rootPid, {limit})` (по ревью 2026-12-16 — `snapshot(Process root, {limit})`, задача 1.5), `terminate(root, {snapshot, grace})`;
  - значения `ProcessTreeSnapshot` (члены — пары pid и время старта, статус), `ProcessTreeTermination`;
  - чтение `ps -A -o pid=,ppid=,lstart=` с `LC_ALL=C`; `ps` — по абсолютному пути (первый существующий из `/bin/ps`, `/usr/bin/ps`), не по `PATH`; разбор времени старта — по правилу `parseLstart` пробы (`codelab_agent_io/lib/src/env/process_probe.dart`, код проекта), сравнение пар — по нормализованной строке `lstart`;
  - обход с множеством посещённых; неполное чтение — отказ; защищённые pid (≤ 1, свой, предки) исключены;
  - сверка пары по чтению того же прохода перед `SIGTERM` и `SIGKILL`; повторный снимок — от сверенных членов; корень — по handle, пока код выхода не получен;
  - `ps` и `taskkill` — через `Process.start` со сроком и `SIGKILL` по превышению; общий бюджет 500 мс на чтения вне `grace`, срок опроса `min(500 мс, остаток)`, после первого отказа `ps` в операции больше не вызывается;
  - Windows: `%SystemRoot%\System32\taskkill.exe` с проверкой `SystemRoot` (абсолютный путь с буквой диска, без `..`, файл существует); путь и отказы закреплены тестом шва (`test/process_tree_test.dart`, группа Windows), а в doc-комментарии `_taskkillPath` — пометка «Открыто» про форму вызова `CreateProcessW` (D6; проверка — 1.4a);
  - монотонные часы срока, опрос 100 мс.

  Отправная точка — `codelab_agent_io/lib/src/env/process_tree.dart` (код проекта): `psSearchPaths`/`firstExistingTool`, `runTool`, `processParents`, `terminateTree(Process)`; предел — 500 мс вместо `toolRunTimeout` 2 с (D4, Q5). Doc-комментарии по `AGENTS.md` §15: почему снимок до выхода корня, почему общий срок дерева (D2), почему пара (pid, время старта) и сверка перед каждым проходом (D7), почему отказ снимка не исключение и почему без сверки потомку нет сигнала (D5), бюджет `ps` (D4), кто вызывает и с каким `grace`. 1.2 и 1.3 зелёные.

- [ ] 1.4a `[protocol]` Проверить, как `dart:io` (`Process.start` без `runInShell`) передаёт абсолютный путь `taskkill.exe` в `CreateProcessW`: `lpApplicationName` или командная строка, нет ли поиска по текущему каталогу и `PATH`, кавычки при пробелах в `SystemRoot` (D6). Без Windows и исходников SDK не проверено; выполняется ручной проверкой 9.2. По итогу: заменить пометку «Открыто» в doc-комментарии `_taskkillPath` (`packages/dart/codelab_process/lib/src/process_tree.dart`) на результат; если поведение зависит от формы пути — добавить тест шва и поправить код; итог записать в `design.md` (D6).
- [x] 1.5 `[protocol]` Красный тест, затем реализация: снимок вышедшего корня (ревью 2026-12-16; process-tree-termination «Завершение дерева дочерних процессов», абзац «Снимок», сценарии «Корень вышел до снимка», «Корень вышел за время снимка»; D3, D7 «Снимок вышедшего корня»):
  - `test/process_tree_test.dart` через шов таблицы: корень вышел (код выхода получен), его pid в таблице — у чужого процесса с детьми → `snapshot(root)` не вызывает чтение, `ok` без потомков, `terminate(root, snapshot:)` не шлёт сигналов, `descendants: 0`, `killed: 0`; корень выходит во время чтения (чтение шва завершает корень и отдаёт таблицу с его pid и детьми) → чтение отброшено, `ok` без потомков, сигналов нет;
  - `lib/src/process_tree.dart`: `snapshot(Process root, {limit})` вместо `snapshot(int rootPid, {limit})`; выход корня — по handle (`_RootExit`); для вышедшего корня чтения нет; после чтения выход проверяется снова; doc-комментарий (§15): почему handle, а не pid, и почему `ok`, а не `failed`.

  Прежние тесты 1.2 и 1.3 зелёные после перевода вызовов `snapshot` на handle.

  Отмечено при архивации 2026-12-16 по коду PR #639: `ProcessTree.snapshot(Process root, {limit})` с `_RootExit` (`packages/dart/codelab_process/lib/src/process_tree.dart`), тест «корень вышел за время чтения» в `test/process_tree_test.dart`; 3.2а и 5.2а, зависящие от 1.5, были отмечены раньше.

## 2. Сторож и allowlist `[protocol]`

- [x] 2.1 `[protocol]` Красные тесты `packages/dart/codelab_architecture_tests` (workspace-architecture «Автоматический сторож границ пакетов», сценарии «Клиентский слой импортирует пакет процессов», «Пакет процессов знает сторону», «Пакет процессов в зависимостях вне обратного allowlist»; workspace-architecture «Границы пакетов monorepo», сценарий «Пакет завершения дерева процессов»; D10):
  - негативные примеры сканера: `package:codelab_process/` в основном бареле транспорта и в `codelab_client_core` — нарушения, в `lib/src/io/` транспорта — нет;
  - `package:codelab_client_acp/` из `codelab_process/lib/` — нарушение;
  - `pubspec_allowlist_test.dart`: allowlist `codelab_process = {meta}`; обратный allowlist — `codelab_process` в `apps/codelab_desktop/pubspec.yaml` (пример-строка) — нарушение, у трёх разрешённых пакетов — нет;
  - `package_naming_test.dart` видит новый член workspace.
- [x] 2.2 `[protocol]` `test/support/rules.dart`:
  - `'package:codelab_process/'` в `webUnsafe` (комментарий: почему — пакет `dart:io` по назначению, D10);
  - `PackageRule('packages/dart/codelab_process', forbidden: ['package:flutter/', 'package:codelab_'])`.

  `test/pubspec_allowlist_test.dart`:
  - `processAllowlist`, тест пакета;
  - `codelab_process` в `clientIoAllowlist` и `ioAllowlist`;
  - `processDependents` и тест по всем членам workspace (`workspaceMembers`).

  Doc-комментарии констант (§15) со ссылкой на D10. 2.1 зелёный. Пока 3–5 не сделаны, зависимостей ещё нет — обратный allowlist зелёный и так.

## 3. Stdio-транспорт `[protocol]`

- [x] 3.1 `[protocol]` Красный тест `packages/dart/codelab_acp_transports/test/io/stdio_acp_transport_close_test.dart` (agent-transports «Stdio transport», сценарии «Внук агента игнорирует SIGTERM», «Потомок переживает выход агента по EOF», «Агент выходит по закрытию stdin», «Снимок потомков агента не получен», «Сбой обратного вызова не мешает закрытию»; D3, D5, D8):
  - агент `sh -c` игнорирует EOF и `SIGTERM`, у него внук `trap '' TERM` → после `close(timeout: 200 мс)` оба мертвы, `close` ≤ ~3 с;
  - агент выходит по EOF, его фоновый внук игнорирует EOF и `SIGTERM` → внук мёртв, `close` ≤ ~`timeout` + 2,5 с, `onTreeTerminated` получил `descendants ≥ 1`;
  - агент без потомков выходит по EOF → `onTreeTerminated` не вызван;
  - снимок до EOF — отказ (необязательный `@visibleForTesting` параметр `ProcessTree` транспорта) → `ps` вызван один раз, агент получает `SIGTERM` и `SIGKILL`, `onTreeTerminated` получил `snapshot: failed`;
  - `onTreeTerminated` бросает → `close` без исключения, состояние `closed`;
  - прежние сценарии D3/D13 («Повторное закрытие с меньшим пределом», «Закрытие во время запуска») зелёные.
- [x] 3.2 `[protocol]` `codelab_acp_transports`:
  - зависимость `codelab_process` в `pubspec.yaml`;
  - `StdioAcpTransport` (`lib/src/io/stdio_acp_transport.dart`): снимок `ProcessTree.snapshot(pid, limit: min(500 мс, остаток дедлайна EOF))` в `_close` после ожидания `start` и до `stdin.close()`; в `_waitForProcessExit` вместо `process.kill()` / `SIGKILL` корню — `ProcessTree.terminate(process, snapshot:)`; после выхода по EOF — `terminate` со снимком для живых потомков; снимок `failed` передаётся в `terminate` как есть; `_termSent` ставится до первого сигнала, как сейчас;
  - необязательный параметр `onTreeTerminated` (D8): вызов, если были сигналы или `snapshot: failed`; исключение ловится; необязательный `@visibleForTesting` параметр `ProcessTree`.

  Doc-комментарии `close`, `_waitForProcessExit` и конструктора (§15): без устаревшего «только корень»; почему обратный вызов, а не `AcpTransportEvent`. 3.1 зелёный, `web_safe_barrel_test.dart` зелёный.
- [x] 3.2а `[protocol]` После 1.5: `StdioAcpTransport._takeSnapshot` (`lib/src/io/stdio_acp_transport.dart`) — `ProcessTree.snapshot(process, limit: …)` вместо `snapshot(process.pid, …)`; тесты 3.1 зелёные (сценарий «Потомок переживает выход агента по EOF» не меняется: снимок берётся до `stdin.close()`, корень ещё жив).
- [x] 3.3 `[protocol]` `packages/dart/codelab_acp_transports/AGENTS.md` §2: зависимость `codelab_process` (пакет без стороны, `dart:io`), импорт только из `lib/src/io/`; основной барель её не видит (`webUnsafe`, D10).

## 4. Адаптеры клиента `[client]`

- [x] 4.1 `[client]` Красный тест `packages/dart/codelab_client_io/test/platform/terminal_process_runner_kill_test.dart` (acp-terminal-client «Принудительное завершение terminal-процесса», сценарии «Внук игнорирует SIGTERM», «Дерево выходит по SIGTERM раньше срока», «Потомок получает полный срок после выхода корня», «Повторное завершение», «Параллельные kill и release»; D2, D3, D7):
  - команда `sh -c '… trap "" TERM … & echo $! > pid; wait'` → после `kill()` корень и внук мертвы, `kill()` ≤ ~3 с, `state` — `exited` с `signal: SIGTERM` (код выхода корня, D14 прежнего change);
  - дерево выходит по `SIGTERM` → `kill()` раньше 2 с;
  - повторный `kill()` после выхода — no-op, без сигналов и без нового снимка;
  - два параллельных `kill()` → один `Future`;
  - прежние сценарии («Процесс игнорирует SIGTERM», «Процесс обрабатывает SIGTERM и выходит с кодом») зелёные.
- [x] 4.2 `[client]` Реализация:
  - зависимость `codelab_process` в `pubspec.yaml` `codelab_client_io`;
  - `_IoTerminalProcessHandle._terminate()` (`lib/src/platform/terminal_process_runner.dart`) — `ProcessTree().terminate(_process)`; проверка `_exitCodeReceived` и мемоизация `_killing` — как сейчас. Если change `show-embedded-exec-output` уже влит, запуск внедряется (`TerminalProcessStart`, его D7): остановка запуска по умолчанию живёт в `_DartProcessIo.kill()`, а `_terminate()` только делегирует `TerminalProcessIo.kill()`. Тогда `ProcessTree` ставится в `_DartProcessIo.kill()`, мемоизация и no-op вышедшего процесса остаются в handle;
  - doc-комментарий `kill()`: убрать «только сам процесс команды, не его потомки (Q2)», сослаться на D2/D3/D7 этого change;
  - doc-комментарий порта `TerminalProcessHandle.kill()` в `packages/dart/codelab_client_acp/lib/src/domain/terminal_access.dart`: «процесс команды и его потомки; не позже ~3 s»;
  - `packages/dart/codelab_client_io/AGENTS.md` §2: allowlist с `codelab_process`.

  4.1 зелёный.
- [x] 4.3 `[client]` Красный тест, затем реализация: `IoTerminalProcessRunner({Logger? logger})`, `const` сохраняется (acp-terminal-client «Принудительное завершение terminal-процесса», сценарии «Журнал без идентифицирующих данных», «Таблицу процессов снять не удалось»; D8):
  - событие `terminal_process_tree_terminated {descendants, killed, snapshot}`, компонент `client`, уровень `info`, при `failed` — `warning`;
  - в контексте нет pid, команды, аргументов, `cwd`;
  - без логгера событий нет, поведение то же;
  - сбой логгера не мешает завершению.

  Для `snapshot: failed` у адаптера — необязательный `@visibleForTesting` параметр `ProcessTree`; без него сценарий проверяется в 1.2.
- [x] 4.4 `[client]` Красный тест `packages/dart/codelab_client_io/test/transport/`, затем реализация (agent-transports «Stdio transport», обратный вызов и событие; D8):
  - `ioTransportResolver(secrets:, logger:)` создаёт `StdioAcpTransport` с `onTreeTerminated`, который пишет `stdio_agent_tree_terminated {descendants, killed, snapshot}` (компонент `transport`, при `failed` — `warning`) без pid и аргументов профиля;
  - та же функция журнала (`stdioTreeLogger(Logger)`) экспортируется для фабрик app, чтобы app не зависел от `codelab_process` напрямую.

  Реализация — `lib/src/transport/io_transport_resolver.dart`, doc-комментарии обновить.

## 5. Агент `[agent]`

- [x] 5.1 `[agent]` Красные тесты `packages/dart/codelab_agent_io` (agent-execution-env «LocalExecutionEnv пакета codelab_agent_io», сценарий «Потомок получает остаток срока»; «Фоновый запуск в LocalExecutionEnv», сценарий «Потомок фоновой задачи получает остаток срока»; «Остановка своего процесса без обхода дерева», сценарии «exec по таймауту без ps», «Фоновая задача без ps», «MCP-сервер без ps», «Фоновая задача на Windows при отказе taskkill»; agent-mcp-client «stdio-транспорт MCP», сценарии «Потомок переживает выход сервера по EOF», «Сервер не выходит по EOF»; D4, D9):
  - `test/env/`: потомок с `trap 'sleep 1; exit 0' TERM` при мгновенно вышедшем корне завершается сам, `exec` → `aborted` в пределах ENV-5;
  - `test/env/local_background_shell_test.dart`: тот же потомок при `kill()` фоновой задачи не получает `SIGKILL`, `kill()` ≤ 5 с;
  - `test/mcp/stdio_process_transport_test.dart`: потомок сервера, переживший его выход по EOF, мёртв, `close()` ≤ 10 с; сервер, игнорирующий EOF и `SIGTERM`, при зависающем `ps` (шов `ProcessTree`) — `close()` ≤ 10 с; снимок до EOF `failed` передаётся в завершение, `ps` вызван один раз;
  - тесты без `ps` — `local_execution_env_tree_walk_log_test.dart`, `local_background_shell_no_ps_test.dart`, `test/mcp/stdio_process_transport_no_ps_test.dart`, группа «exec по таймауту без ps» `test/env/process_tree_test.dart`, а если change `show-embedded-exec-output` уже влит — и `start_host_process_tree_walk_log_test.dart` (шов `ps:` у `startHostProcess`; ожидание — корень остановлен, `kill()` не бросает, один `exec.tree_walk_failed` без полей в логгер `startHostProcess`) — переводятся со шва `ps:` на необязательный `@visibleForTesting` параметр `ProcessTree` у `LocalExecutionEnv` и `StdioProcessTransport`; ожидания прежние: корень остановлен, `exec.tree_walk_failed` / один `mcp.server.tree_walk_failed`, `exec` и `close()` без исключения; `kill()` фоновой задачи — с типизированной ошибкой, а не `ProcessException`;
  - Windows (шов платформы `ProcessTree`): отказ `taskkill` при `kill()` фоновой задачи → корень завершён, `kill()` с типизированной ошибкой, `exec.tree_walk_failed`;
  - прежние сценарии («Процесс игнорирует SIGTERM», «Отмена убивает внуков», «kill завершает внука», «Сервер не выходит по EOF») — в наборе и зелёные после 5.2.
- [x] 5.2 `[agent]` Перевод на `codelab_process` (D9):
  - зависимость `codelab_process` в `pubspec.yaml` (`# allowlist §1.2` — расширение этим change);
  - `lib/src/env/local_execution_env.dart`, `exec` (~строка 347): `terminateTree(process, ps: _ps)` → `ProcessTree.terminate(process)` (`grace` 2 с); `snapshot: failed` → `_logTreeWalkFailed`, как сейчас;
  - `lib/src/env/local_execution_env.dart`, `_LocalBackgroundProcess._terminate` (~строка 564): `terminateTree(_process, ps: _ps)` → `ProcessTree.terminate(_process)` (`grace` 2 с); `snapshot: failed` → `_logTreeWalkFailed` и типизированная ошибка из `kill()` (`final class TreeWalkFailed implements Exception` в `lib/src/env/`, рабочее имя, не экспортируется барелем, без текста ОС, пути `ps` и pid; менеджер пишет `job.kill_failed`), мемоизация `_killing` прежняя; doc-комментарии `spawn` и `kill()` («через `terminateTree`») обновить;
  - `lib/src/mcp/stdio_process_transport.dart`: `descendantsOf` → `snapshot` (до `stdin.close()`), `terminateTree` + `terminatePids` → одна `terminate(process, snapshot: family, grace: _exitAfterTerm)`; ожидание кода после `SIGKILL` — до `_exitAfterKill`, но не позже 9 с от начала закрытия (D4); `_exitAfterEof`, запасной `_complete(null)` и один лог `mcp.server.tree_walk_failed` на закрытие — как сейчас;
  - если change `show-embedded-exec-output` уже влит: `lib/src/env/host_process.dart`, `HostProcess.kill()` — `terminateTree(_process)` → `ProcessTree.terminate(_process)` (`grace` 2 с). Ошибку не бросать, как сейчас: вызывающий — раннер терминалов клиента. `snapshot: failed` → `exec.tree_walk_failed` без полей в логгер, переданный `startHostProcess(logger:)` / `hostProcessLauncher(logger:)` (так уже пишет `HostProcess.kill()` после итерации 2 change `show-embedded-exec-output`, его design.md D4 «Логгер запуска», D14); шов `@visibleForTesting String? ps` у `startHostProcess` заменяется параметром `ProcessTree`. Событие клиента `terminal_process_tree_terminated` (4.3) раннер хоста не пишет: при внедрённом запуске `kill` делегирует `HostProcess.kill()`, а событие — у запуска по умолчанию. Так срок `kill` раннера хоста встроенного агента сводится к «не позже ~3 s» (design.md `show-embedded-exec-output`, D14; spec `acp-terminal-client` «Принудительное завершение terminal-процесса» — оговорку про ~6 s в требовании снять при сведении дельт). Тест — `codelab_agent_io/test/env/start_host_process_test.dart` (дерево остановлено, `ps` зависает через шов → `kill()` ≤ ~2,5 с). Без этого пункта 5.3 удалила бы `terminateTree(Process)`, которую использует `startHostProcess`;
  - шов `@visibleForTesting String? ps` у `LocalExecutionEnv` и `StdioProcessTransport` заменяется параметром `ProcessTree`;
  - doc-комментарии всех мест (§15): ссылка на D9, общий срок потомков, сверка пары.

  5.1 зелёный.
- [x] 5.2а `[agent]` После 1.5: `StdioProcessTransport._shutdown` (`lib/src/mcp/stdio_process_transport.dart`) — `_tree.snapshot(_process)` вместо `_tree.snapshot(_process.pid)`; тесты 5.1 MCP зелёные. Упавший до `close` сервер даёт снимок `ok` без потомков, лог `mcp.server.tree_walk_failed` не пишется.
- [x] 5.3 `[agent]` Удалить из `lib/src/env/process_tree.dart` только `terminateTree(Process)` и `descendantsOf` и их тесты (группа «terminateTree(Process) без снимка таблицы» `test/env/process_tree_test.dart`; сценарии перенесены в 1.2–1.3). Помощники пробы (`runTool`, `processParents`, `childrenOf`, `terminatePids`, `firstExistingTool`, `psSearchPaths`, `killSearchPaths`, `psExecutable`, `killExecutable`) и их тесты остаются в файле (решение Q4); doc-комментарий файла — «помощники пробы процессов», ссылка на D9. `process_probe_test.dart` и `process_probe_seams_test.dart` зелёные. Проверить, что вызовов `terminateTree(Process)` и `descendantsOf` не осталось (`exec`, `kill()` фоновой задачи, MCP), а файл не экспортирован барелем и не используется `codelab_embedded`, `codelab_setup`, `apps/codelab_agent` (`codegraph_callers`/поиск). `packages/dart/codelab_agent_io/AGENTS.md` §2: allowlist с `codelab_process`. Все тесты `codelab_agent_io` зелёные.
- [x] 5.4 `[agent]` Красный тест, затем реализация: `taskkill` пробы по абсолютному пути (agent-execution-env «Проба процессов ОС», сценарий «taskkill пробы по абсолютному пути»; D6):
  - `process_probe_seams_test.dart`: шов платформы и окружения пробы (внутренний API `src/`, публичный `LocalProcessProbe()` без аргументов) — при `SystemRoot = C:\Windows` запускается `C:\Windows\System32\taskkill.exe`, при пустом или недопустимом `SystemRoot` — ничего не запускается, вызов завершается ошибкой;
  - `lib/src/env/process_probe.dart` (~строка 112): `Process.run('taskkill', …)` → запуск по абсолютному пути с проверкой `SystemRoot` тем же правилом, что в `ProcessTree`; срок запуска — `runTool` пробы (2 с); doc-комментарий (§15): почему не по имени.

## 6. Composition root desktop `[desktop]`

- [x] 6.1 `[desktop]` Тест в `apps/codelab_desktop/test/app/` (по образцу существующих тестов проводки root scope): `TerminalProcessRunner` в scope — `IoTerminalProcessRunner` с логгером клиента; фабрики `_createStdioTransport` и `_createDefaultTransport` передают `onTreeTerminated` из `stdioTreeLogger` (D8).
- [x] 6.2 `[desktop]` `apps/codelab_desktop/lib/app/app_scope.dart`: `bind<TerminalProcessRunner>()` с логгером; фабрики stdio-транспорта с обратным вызовом. Зависимость от `codelab_process` в `pubspec.yaml` app не добавляется. 6.1 зелёный.

## 7. Composition root CLI `[client]`

- [x] 7.1 `[client]` Тест `apps/codelab_cli` (существующий тест composition root): `IoTerminalProcessRunner` и `ioTransportResolver` получают логгер CLI (`CliLogger`; при `--verbose` события видны в stderr, без pid и аргументов) (D8).
- [x] 7.2 `[client]` `apps/codelab_cli/lib/src/composition_root.dart`: передать логгер. 7.1 зелёный.

## 8. Документы и списки пакетов

- [x] 8.1 `docs/architecture/` — обновлены при подготовке change:
  - `platform-integration.md` («Где в коде», §22–§23, §45), `concurrency.md` («Где в коде», §19, §46), `observability.md` §35 и §40;
  - `layers-and-dependencies.md` («Где в коде», §2, §35, §42, §53 — таблица пакетов агента и раздел пакета), `technology-stack.md` §14;
  - `proposals/agent-core/01-layers-and-packages.md` — allowlist `codelab_agent_io`; `proposals/agent-core/04-execution-env.md` §4.2 и §4.6 — общий срок дерева, пара (pid, время старта), бюджет и отказ `ps`, `taskkill` по абсолютному пути; `06-tools.md` (текст таймаута `exec`), `17-9-background-commands.md` (помощники пробы).
- [x] 8.2 `[protocol]` Корневой `AGENTS.md` §5: `codelab_process/` в дереве `packages/dart/`; пункт «Назначение пакетов» (пакет без стороны, `dart:io`, кто импортирует, `package:codelab_process/` web-небезопасен, правило сторожа). Делается вместе с 1.1.
- [x] 8.3 `[protocol]` `README.md`: строка таблицы пакетов, узел и рёбра mermaid-графа (`transports`, `client_io`, `agent_io` → `process`), класс узла, пояснение ребра. Делается вместе с 1.1 и 2.2 (`README.md`: «граф обновляется вместе с правилом сторожа»).
- [x] 8.4 При архивации change ссылки документов на прежний путь change в `openspec/changes/` перевести на путь архива. В `design.md` архивного `add-client-process-shutdown-on-exit` ничего не менять.

  Выполнено 2026-12-16: ссылки `docs/architecture/` и архивных changes переведены на `openspec/changes/archive/2026-12-16-add-client-process-tree-termination/`. Ссылки в `AGENTS.md`, `README.md` и `doc/` пакетов и в корневом `README.md` правит оркестратор вне зоны архитектора.
- [x] 8.5 `docs-writer` — продуктовая документация, описывающая завершение процессов (стандарт `.claude/skills/codelab-docs/SKILL.md`; список сверен поиском `terminateTree|descendantsOf|terminatePids|SIGKILL|taskkill|потомк` по `README.md` и `doc/` пакетов и приложений):
  - новый пакет: `packages/dart/codelab_process/README.md` и `doc/` (алгоритм, пара (pid, время старта), бюджет `ps`, отказ снимка, Windows, ограничение NixOS/Guix — Q6, кто импортирует);
  - `codelab_acp_transports`: `doc/01-design.md` (диаграмма и текст закрытия stdio), `doc/02-extending-and-troubleshooting.md` (устранение неполадок закрытия, `snapshot: failed`, NixOS/Guix);
  - `codelab_client_io`: `README.md` (строка `IoTerminalProcessRunner`, параметр `logger`), `doc/01-overview.md` (зависимость `codelab_process`, `stdioTreeLogger`);
  - `codelab_client_acp`: `doc/03-agent-requests-fs-terminal.md` (`kill` и `release` — дерево процессов), `doc/02-connection-and-turns.md` (~строка 367, сроки завершения), `doc/execution-on-client.md` (~строки 223, 233);
  - `codelab_agent_io`: `README.md`, `doc/01-overview.md` (состав `env/`), `doc/02-environment-and-processes.md` (`process_tree.dart` сужен до помощников пробы, `ProcessTree`, типизированная ошибка `kill()`, `taskkill` пробы), `doc/08-mcp-stdio.md` (шаги закрытия, предел 9 с ожидания кода), `doc/12-testing.md` (шов `ProcessTree` вместо `ps:`), `doc/13-troubleshooting.md` (таблица отказа снимка);
  - `codelab_agent_core`: `doc/algorithms/execution-sides.md`, `doc/algorithms/mcp.md` (~строки 823, 1093);
  - `codelab_agent_mcp`: `doc/03-streamable-http.md` (~строка 27, закрытие stdio-сервера);
  - `apps/codelab_desktop/doc/07-embedded-agent-and-connections.md` (~строка 137, эскалация при закрытии транспорта — дереву).

  Перед правкой повторить поиск по diff реализации: если код назвал сущности иначе (`TreeWalkFailed`, `stdioTreeLogger`), документы следуют коду.

  Отмечено при архивации 2026-12-16: документы перечня изменены в PR #639 (merge `e57db38b`), включая новые `packages/dart/codelab_process/README.md` и `doc/01-algorithm.md`.

## 9. Ручная проверка

- [x] 9.1 `[desktop]` macOS, сборка `--profile` (не `test:e2e:app:*`; D11). Внешний stdio-агент (`codelab-agent serve --stdio` или фикстура) выполняет `terminal/create` с `sh -c "sleep 600 & wait"`. Затем:
  - `terminal/kill` → `ps -o pid,ppid,command -A`: `sleep 600` нет;
  - повторить с Cmd+Q вместо `terminal/kill`: app вышел ≤ 6 с, сирот нет, в журнале `terminal_process_tree_terminated`;
  - встроенный агент: `exec` `sh -c "sleep 600 & wait"` посреди хода, Cmd+Q — сирот нет;
  - встроенный агент: фоновая задача `sh -c "sleep 600 & wait"`, остановка пользователем или `job_kill` — сирот нет.

  Итог записать в `design.md` (раздел D11), как в прежнем change.

- [ ] 9.2 `[protocol]` Windows (x64; машина разработчика или `workflow_dispatch` по явной просьбе пользователя, §21), задача 1.4a. Сейчас код закреплён только тестом шва (`codelab_process/test/process_tree_test.dart`, группа Windows) и пометкой «Открыто» в doc-комментарии `_taskkillPath`; поведение `CreateProcessW` не проверено. Проверить:
  - в рабочем каталоге процесса и в первом каталоге `PATH` лежит подложенный `taskkill.exe`, который пишет метку в файл; `ProcessTree().terminate` живого корня `cmd /c "ping -n 600 127.0.0.1 >nul"` с потомком — метки нет, дерево завершено, итог `snapshot: unsupported`;
  - `SystemRoot` с пробелом в пути (каталог-копия `System32\taskkill.exe`, если доступно) — запуск по полному пути без усечения по пробелу, либо отказ с `snapshot: failed`, но не запуск другого файла;
  - способ передачи пути (`lpApplicationName` или командная строка) — по исходникам `dart:io` (`runtime/bin/process_win.cc`) той версии SDK, что в `.fvmrc`.

  Итог — в `design.md` (D6) и в doc-комментарий `_taskkillPath` (1.4a). Условием merge в `develop` проверка не является (§21); до неё остаточный риск записан в Risks.

## 10. Проверка затронутого (`AGENTS.md` §21)

Выполнено `check-runner` перед PR #639: format, analyze, тесты затронутых пакетов, `guard`, conformance, `web-compile`, `openspec validate --strict`; CI PR #639 зелёный.

- [x] 10.1 `fvm dart run melos bootstrap` после 1.1 и после добавления зависимостей в 3.2, 4.2 и 5.2.
- [x] 10.2 `fvm dart format --set-exit-if-changed` изменённых Dart-файлов.
- [x] 10.3 `fvm dart analyze`:
  - в `codelab_process`, `codelab_acp_transports`, `codelab_client_io`, `codelab_client_acp`, `codelab_agent_io`, `codelab_architecture_tests`;
  - публичный API меняется совместимо — ещё в зависимых: `codelab_agent_acp`, `codelab_embedded`, `codelab_setup`, `apps/codelab_agent`, `apps/codelab_cli`;
  - `fvm flutter analyze` в `apps/codelab_desktop`.
- [x] 10.4 Тесты:
  - `fvm dart test` в `codelab_process`, `codelab_acp_transports`, `codelab_client_io`, `codelab_agent_io`, `codelab_architecture_tests`;
  - тесты `codelab_client_acp`, использующие `terminal/*` и `dispose`;
  - тесты `codelab_embedded`, задевающие `exec` и MCP;
  - тесты composition root `apps/codelab_cli`;
  - `fvm flutter test test/app/` в `apps/codelab_desktop`.
- [x] 10.5 `fvm dart run melos run guard`: новый пакет, `pubspec.yaml` трёх пакетов, правила и allowlist.
- [x] 10.6 `fvm dart run melos run protocol-conformance` и `fvm dart run melos run conformance:client`: меняются stdio-транспорт и клиентский ACP-адаптер `terminal/*`. `conformance:agent` и `conformance:embedded`: меняются `exec` и MCP в `codelab_agent_io`, через которые проходит агентская сторона.
- [x] 10.7 `fvm dart run melos run test:e2e:cli:dart-agent` и `test:e2e:cli:embedded`: меняются `apps/codelab_cli`, stdio-транспорт и `codelab_agent_io` встроенного агента.
- [x] 10.8 `fvm dart run melos run web-compile`: `codelab_embedded` и `codelab_setup` транзитивно получают `codelab_process` через `codelab_agent_io`; проверить, что web-точки входа его не достигают. `test:e2e:app:*` не запускается: только `release/*`. Полный `melos run check` — только по просьбе пользователя.
- [x] 10.9 `openspec validate add-client-process-tree-termination --strict`; если изменены опубликованные документы и установлен Node — `cd site && npm ci && npm run verify`.
