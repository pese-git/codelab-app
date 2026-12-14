Задачи кода идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2): сначала красный тест, затем код. В скобках — требование спецификации и сценарий или решение design.md. Красный тест коммитится отдельно до кода; коммит — только по просьбе пользователя.

Метки исполнителей:
- `[protocol]` — `packages/dart/codelab_acp_transports`, а также новый пакет `packages/dart/codelab_process` и сторож `packages/dart/codelab_architecture_tests` (общий нижний слой, не принадлежит ни клиенту, ни агенту);
- `[client]` — `packages/dart/codelab_client_io`, doc-комментарий в `packages/dart/codelab_client_acp`, `apps/codelab_cli`;
- `[agent]` — `packages/dart/codelab_agent_io`;
- `[desktop]` — `apps/codelab_desktop` (`lib/app/`, `test/app/`).

Порядок:
- 1 (пакет и его тесты) и 2 (сторож) — первыми;
- 3, 4 и 5 зависят от 1 и идут параллельно;
- 6 и 7 зависят от 4.3–4.4 (параметры `logger`, `onTreeTerminated` и функция журнала);
- 8 — вместе с 1 (`AGENTS.md`, `README.md`);
- 10 — последним.

Один PR в `develop` из `feature/add-client-process-tree-termination`.

Все тесты процессов — на Dart VM с реальными `/bin/sh`, `testOn: '!windows'`. Pid внука пишется в файл во временной папке. «Процесс мёртв» проверяется отсутствием pid в `ps -A -o pid=`: внук не ребёнок теста (D11).

## 1. Пакет `codelab_process` `[protocol]`

- [ ] 1.1 `[protocol]` Каркас пакета `packages/dart/codelab_process` (D1, D10):
  - `pubspec.yaml` (`name: codelab_process`, `resolution: workspace`, `dependencies: meta`, `dev_dependencies: lints, test`);
  - `analysis_options.yaml` по образцу соседних чистых Dart-пакетов;
  - пустой барель `lib/codelab_process.dart` с doc-комментарием библиотеки (§15);
  - `AGENTS.md` пакета: назначение, границы (без Flutter, без `package:codelab_`, только `meta`), кто импортирует (`codelab_acp_transports` из `lib/src/io/`, `codelab_client_io`, `codelab_agent_io`), тесты на реальных процессах.

  Член `workspace:` корневого `pubspec.yaml`, затем `fvm dart run melos bootstrap`.
- [ ] 1.2 `[protocol]` Красный модульный тест `packages/dart/codelab_process/test/process_tree_test.dart` через шов конструктора `ProcessTree` с внедрённым чтением таблицы, запуском `taskkill` и признаком платформы (process-tree-termination «Завершение дерева дочерних процессов», сценарии «Утилита снимка недоступна», «Утилита снимка зависает», «Windows»; D4–D6):
  - разбор вывода `pid ppid` (пробелы, пустые и мусорные строки), обход в ширину, корень не входит в потомков;
  - нет `ps` ни по одному пути из списка, отказ запуска и ненулевой код `ps` → `snapshot: failed`, `descendants: 0`, корень получает `SIGTERM`, исключения нет;
  - `ps`, положенный первым в `PATH`, не запускается: берётся первый существующий из `/bin/ps`, `/usr/bin/ps` (`add-background-jobs`, D13.9, мера 3);
  - `ps` не уложился в 500 мс → принудительно завершён, в этой операции больше не вызывается, итог `failed`, `terminate` ≤ ~2,5 с;
  - отказ только повторного снимка → `SIGKILL` получают члены первого снимка;
  - Windows: `taskkill /T /F /PID` при живом корне; отказ `taskkill` → `Process.kill` корню, `snapshot: failed`; `snapshot()` → `unsupported`.
- [ ] 1.3 `[protocol]` Красный тест на реальных процессах в том же пакете (сценарии «Внук игнорирует SIGTERM», «Потомку не сокращают срок», «Потомок, рождённый после SIGTERM», «Корень уже вышел, снимок взят раньше», «Срок задаёт вызывающий»; D2, D3, D7):
  - `sh -c 'sh -c "trap \"\" TERM; while :; do sleep 1; done" & echo $! > pid; wait'`: через ~2 с внук мёртв, итог `descendants ≥ 1`, `killed ≥ 1`, `snapshot: ok`;
  - корень и потомок выходят по `SIGTERM` → `terminate` раньше 2 с, `killed: 0`;
  - потомок с `trap 'sleep 1; exit 0' TERM` при мгновенно вышедшем корне не получает `SIGKILL`;
  - ребёнок, порождённый обработчиком `SIGTERM` корня, получает `SIGKILL`;
  - снимок взят до выхода корня → сигналы только живому потомку, вышедшим — нет;
  - `grace: 5 с` → `SIGKILL` через ~5 с.
- [ ] 1.4 `[protocol]` Реализация `lib/src/process_tree.dart`, экспорт из `lib/codelab_process.dart`:
  - `ProcessTree` (`const ProcessTree()` и конструктор `@visibleForTesting`), `snapshot`, `terminate(root, {snapshot, grace})`;
  - значения `ProcessTreeSnapshot`, `ProcessTreeTermination`;
  - `ps` — по абсолютному пути (первый существующий из `/bin/ps`, `/usr/bin/ps`), не по `PATH`;
  - `ps` и `taskkill` — через `Process.start` с пределом и `SIGKILL` по превышению; после превышения `ps` в операции больше не вызывается;
  - монотонные часы срока, опрос 100 мс.

  Отправная точка — `codelab_agent_io/lib/src/env/process_tree.dart` (код проекта): `psSearchPaths`/`firstExistingTool`, `runTool`, `processParents`, `terminateTree(Process)`; предел — 500 мс вместо `toolRunTimeout` 2 с (D4, Q5). Doc-комментарии по `AGENTS.md` §15: почему снимок до выхода корня, почему общий срок дерева (D2), почему отказ снимка не исключение (D5), кто вызывает и с каким `grace`. 1.2 и 1.3 зелёные.

## 2. Сторож и allowlist `[protocol]`

- [ ] 2.1 `[protocol]` Красные тесты `packages/dart/codelab_architecture_tests` (workspace-architecture «Автоматический сторож границ пакетов», сценарии «Клиентский слой импортирует пакет процессов», «Пакет процессов знает сторону», «Пакет процессов в зависимостях вне обратного allowlist»; workspace-architecture «Границы пакетов monorepo», сценарий «Пакет завершения дерева процессов»; D10):
  - негативные примеры сканера: `package:codelab_process/` в основном бареле транспорта и в `codelab_client_core` — нарушения, в `lib/src/io/` транспорта — нет;
  - `package:codelab_client_acp/` из `codelab_process/lib/` — нарушение;
  - `pubspec_allowlist_test.dart`: allowlist `codelab_process = {meta}`; обратный allowlist — `codelab_process` в `apps/codelab_desktop/pubspec.yaml` (пример-строка) — нарушение, у трёх разрешённых пакетов — нет;
  - `package_naming_test.dart` видит новый член workspace.
- [ ] 2.2 `[protocol]` `test/support/rules.dart`:
  - `'package:codelab_process/'` в `webUnsafe` (комментарий: почему — пакет `dart:io` по назначению, D10);
  - `PackageRule('packages/dart/codelab_process', forbidden: ['package:flutter/', 'package:codelab_'])`.

  `test/pubspec_allowlist_test.dart`:
  - `processAllowlist`, тест пакета;
  - `codelab_process` в `clientIoAllowlist` и `ioAllowlist`;
  - `processDependents` и тест по всем членам workspace (`workspaceMembers`).

  Doc-комментарии констант (§15) со ссылкой на D10. 2.1 зелёный. Пока 3–5 не сделаны, зависимостей ещё нет — обратный allowlist зелёный и так.

## 3. Stdio-транспорт `[protocol]`

- [ ] 3.1 `[protocol]` Красный тест `packages/dart/codelab_acp_transports/test/io/stdio_acp_transport_close_test.dart` (agent-transports «Stdio transport», сценарии «Внук агента игнорирует SIGTERM», «Потомок переживает выход агента по EOF», «Агент выходит по закрытию stdin», «Сбой обратного вызова не мешает закрытию»; D3, D8):
  - агент `sh -c` игнорирует EOF и `SIGTERM`, у него внук `trap '' TERM` → после `close(timeout: 200 мс)` оба мертвы, `close` ≤ ~3 с;
  - агент выходит по EOF, его фоновый внук игнорирует EOF и `SIGTERM` → внук мёртв, `close` ≤ ~`timeout` + 2,5 с, `onTreeTerminated` получил `descendants ≥ 1`;
  - агент без потомков выходит по EOF → `onTreeTerminated` не вызван;
  - `onTreeTerminated` бросает → `close` без исключения, состояние `closed`;
  - прежние сценарии D3/D13 («Повторное закрытие с меньшим пределом», «Закрытие во время запуска») зелёные.
- [ ] 3.2 `[protocol]` `codelab_acp_transports`:
  - зависимость `codelab_process` в `pubspec.yaml`;
  - `StdioAcpTransport` (`lib/src/io/stdio_acp_transport.dart`): снимок `ProcessTree.snapshot` в `_close` после ожидания `start` и до `stdin.close()`, внутри дедлайна EOF; в `_waitForProcessExit` вместо `process.kill()` / `SIGKILL` корню — `ProcessTree.terminate(process, snapshot:)`; после выхода по EOF — `terminate` для живых потомков снимка; `_termSent` ставится до первого сигнала, как сейчас;
  - необязательный параметр `onTreeTerminated` (D8): вызов, если были сигналы; исключение ловится.

  Doc-комментарии `close`, `_waitForProcessExit` и конструктора (§15): без устаревшего «только корень»; почему обратный вызов, а не `AcpTransportEvent`. 3.1 зелёный, `web_safe_barrel_test.dart` зелёный.

## 4. Адаптеры клиента `[client]`

- [ ] 4.1 `[client]` Красный тест `packages/dart/codelab_client_io/test/platform/terminal_process_runner_kill_test.dart` (acp-terminal-client «Принудительное завершение terminal-процесса», сценарии «Внук игнорирует SIGTERM», «Дерево выходит по SIGTERM раньше срока», «Потомок получает полный срок после выхода корня», «Повторное завершение», «Параллельные kill и release»; D2, D3, D7):
  - команда `sh -c '… trap "" TERM … & echo $! > pid; wait'` → после `kill()` корень и внук мертвы, `kill()` ≤ ~3 с, `state` — `exited` с `signal: SIGTERM` (код выхода корня, D14 прежнего change);
  - дерево выходит по `SIGTERM` → `kill()` раньше 2 с;
  - повторный `kill()` после выхода — no-op, без сигналов и без нового снимка;
  - два параллельных `kill()` → один `Future`;
  - прежние сценарии («Процесс игнорирует SIGTERM», «Процесс обрабатывает SIGTERM и выходит с кодом») зелёные.
- [ ] 4.2 `[client]` Реализация:
  - зависимость `codelab_process` в `pubspec.yaml` `codelab_client_io`;
  - `_IoTerminalProcessHandle._terminate()` (`lib/src/platform/terminal_process_runner.dart`) — `ProcessTree().terminate(_process)`; проверка `_exitCodeReceived` и мемоизация `_killing` — как сейчас;
  - doc-комментарий `kill()`: убрать «только сам процесс команды, не его потомки (Q2)», сослаться на D2/D3 этого change;
  - doc-комментарий порта `TerminalProcessHandle.kill()` в `packages/dart/codelab_client_acp/lib/src/domain/terminal_access.dart`: «процесс команды и его потомки; не позже ~3 s»;
  - `packages/dart/codelab_client_io/AGENTS.md` §2: allowlist с `codelab_process`.

  4.1 зелёный.
- [ ] 4.3 `[client]` Красный тест, затем реализация: `IoTerminalProcessRunner({Logger? logger})`, `const` сохраняется (acp-terminal-client «Принудительное завершение terminal-процесса», сценарии «Журнал без идентифицирующих данных», «Таблицу процессов снять не удалось»; D8):
  - событие `terminal_process_tree_terminated {descendants, killed, snapshot}`, компонент `client`, уровень `info`, при `failed` — `warning`;
  - в контексте нет pid, команды, аргументов, `cwd`;
  - без логгера событий нет, поведение то же;
  - сбой логгера не мешает завершению.

  Для `snapshot: failed` у адаптера — необязательный `@visibleForTesting` параметр `ProcessTree`; без него сценарий проверяется в 1.2.
- [ ] 4.4 `[client]` Красный тест `packages/dart/codelab_client_io/test/transport/`, затем реализация (agent-transports «Stdio transport», обратный вызов и событие; D8):
  - `ioTransportResolver(secrets:, logger:)` создаёт `StdioAcpTransport` с `onTreeTerminated`, который пишет `stdio_agent_tree_terminated {descendants, killed, snapshot}` (компонент `transport`) без pid и аргументов профиля;
  - та же функция журнала (`stdioTreeLogger(Logger)`) экспортируется для фабрик app, чтобы app не зависел от `codelab_process` напрямую.

  Реализация — `lib/src/transport/io_transport_resolver.dart`, doc-комментарии обновить.

## 5. Агент `[agent]`

- [ ] 5.1 `[agent]` Красные тесты `packages/dart/codelab_agent_io` (agent-execution-env «LocalExecutionEnv пакета codelab_agent_io», сценарий «Потомок получает остаток срока»; «Фоновый запуск в LocalExecutionEnv», сценарий «Потомок фоновой задачи получает остаток срока»; «Остановка своего процесса без обхода дерева», сценарии «exec по таймауту без ps», «Фоновая задача без ps», «MCP-сервер без ps»; agent-mcp-client «stdio-транспорт MCP», сценарий «Потомок переживает выход сервера по EOF»; D9):
  - `test/env/`: потомок с `trap 'sleep 1; exit 0' TERM` при мгновенно вышедшем корне завершается сам, `exec` → `aborted` в пределах ENV-5;
  - `test/env/local_background_shell_test.dart`: тот же потомок при `kill()` фоновой задачи не получает `SIGKILL`, `kill()` ≤ 5 с;
  - `test/mcp/stdio_process_transport_test.dart`: потомок сервера, переживший его выход по EOF, мёртв, `close()` ≤ 10 с;
  - тесты без `ps` — `local_execution_env_tree_walk_log_test.dart`, `local_background_shell_no_ps_test.dart`, `test/mcp/stdio_process_transport_no_ps_test.dart`, группа «exec по таймауту без ps» `test/env/process_tree_test.dart` — переводятся со шва `ps:` на необязательный `@visibleForTesting` параметр `ProcessTree` у `LocalExecutionEnv` и `StdioProcessTransport`; ожидания прежние: корень остановлен, `exec.tree_walk_failed` / один `mcp.server.tree_walk_failed`, `exec` и `close()` без исключения, `kill()` фоновой задачи — с ошибкой;
  - прежние сценарии («Процесс игнорирует SIGTERM», «Отмена убивает внуков», «kill завершает внука», «Сервер не выходит по EOF») — в наборе и зелёные после 5.2.
- [ ] 5.2 `[agent]` Перевод на `codelab_process` (D9):
  - зависимость `codelab_process` в `pubspec.yaml` (`# allowlist §1.2` — расширение этим change);
  - `lib/src/env/local_execution_env.dart`, `exec` (~строка 347): `terminateTree(process, ps: _ps)` → `ProcessTree.terminate(process)` (`grace` 2 с); `snapshot: failed` → `_logTreeWalkFailed`, как сейчас;
  - `lib/src/env/local_execution_env.dart`, `_LocalBackgroundProcess._terminate` (~строка 564): `terminateTree(_process, ps: _ps)` → `ProcessTree.terminate(_process)` (`grace` 2 с); `snapshot: failed` → `_logTreeWalkFailed` и ошибка из `kill()` (менеджер пишет `job.kill_failed`), мемоизация `_killing` прежняя; doc-комментарии `spawn` и `kill()` («через `terminateTree`») обновить;
  - `lib/src/mcp/stdio_process_transport.dart`: `descendantsOf` → `snapshot`, `terminateTree` + `terminatePids` → одна `terminate(process, snapshot: family, grace: _exitAfterTerm)`; `_exitAfterEof`, `_exitAfterKill`, запасной `_complete(null)` и один лог `mcp.server.tree_walk_failed` на закрытие — как сейчас;
  - шов `@visibleForTesting String? ps` у `LocalExecutionEnv` и `StdioProcessTransport` заменяется параметром `ProcessTree`;
  - doc-комментарии всех мест (§15): ссылка на D9, общий срок потомков.

  5.1 зелёный.
- [ ] 5.3 `[agent]` Удалить из `lib/src/env/process_tree.dart` `terminateTree(Process)` и `descendantsOf` и их тесты (группа «terminateTree(Process) без снимка таблицы» `test/env/process_tree_test.dart`; сценарии перенесены в 1.2–1.3). Помощники пробы (`runTool`, `processParents`, `childrenOf`, `terminatePids`, `firstExistingTool`, `psSearchPaths`, `killSearchPaths`, `psExecutable`, `killExecutable`) и их тесты — по ответу на Q4 (design.md): либо остаются в файле, либо переходят в `codelab_process` отдельной парой «тест → реализация» в разделе 1; `process_probe_test.dart` и `process_probe_seams_test.dart` зелёные в любом варианте. Проверить, что вызовов `terminateTree(Process)` не осталось (`exec`, `kill()` фоновой задачи, MCP), а файл не экспортирован барелем и не используется `codelab_embedded`, `codelab_setup`, `apps/codelab_agent` (`codegraph_callers`/поиск). `packages/dart/codelab_agent_io/AGENTS.md` §2: allowlist с `codelab_process`. Все тесты `codelab_agent_io` зелёные.

## 6. Composition root desktop `[desktop]`

- [ ] 6.1 `[desktop]` Тест в `apps/codelab_desktop/test/app/` (по образцу существующих тестов проводки root scope): `TerminalProcessRunner` в scope — `IoTerminalProcessRunner` с логгером клиента; фабрики `_createStdioTransport` и `_createDefaultTransport` передают `onTreeTerminated` из `stdioTreeLogger` (D8).
- [ ] 6.2 `[desktop]` `apps/codelab_desktop/lib/app/app_scope.dart`: `bind<TerminalProcessRunner>()` с логгером; фабрики stdio-транспорта с обратным вызовом. Зависимость от `codelab_process` в `pubspec.yaml` app не добавляется. 6.1 зелёный.

## 7. Composition root CLI `[client]`

- [ ] 7.1 `[client]` Тест `apps/codelab_cli` (существующий тест composition root): `IoTerminalProcessRunner` и `ioTransportResolver` получают логгер CLI (`CliLogger`; при `--verbose` события видны в stderr, без pid и аргументов) (D8).
- [ ] 7.2 `[client]` `apps/codelab_cli/lib/src/composition_root.dart`: передать логгер. 7.1 зелёный.

## 8. Документы и списки пакетов

- [x] 8.1 `docs/architecture/` — обновлены при подготовке change:
  - `platform-integration.md` §22–§23, `concurrency.md` §46, `observability.md` §35 и §40;
  - `layers-and-dependencies.md` §53, `technology-stack.md` §14;
  - `proposals/agent-core/01-layers-and-packages.md` — allowlist `codelab_agent_io`; `proposals/agent-core/04-execution-env.md` §4.6 — общий срок дерева и отказ `ps`.
- [ ] 8.2 `[protocol]` Корневой `AGENTS.md` §5: `codelab_process/` в дереве `packages/dart/`; пункт «Назначение пакетов» (пакет без стороны, `dart:io`, кто импортирует, `package:codelab_process/` web-небезопасен, правило сторожа). Делается вместе с 1.1.
- [ ] 8.3 `[protocol]` `README.md`: строка таблицы пакетов, узел и рёбра mermaid-графа (`transports`, `client_io`, `agent_io` → `process`), класс узла, пояснение ребра. Делается вместе с 1.1 и 2.2 (`README.md`: «граф обновляется вместе с правилом сторожа»).
- [ ] 8.4 При архивации change ссылки документов из `openspec/changes/add-client-process-tree-termination/` перевести на путь архива. В `design.md` архивного `add-client-process-shutdown-on-exit` ничего не менять.

## 9. Ручная проверка

- [ ] 9.1 `[desktop]` macOS, сборка `--profile` (не `test:e2e:app:*`; D11). Внешний stdio-агент (`codelab-agent serve --stdio` или фикстура) выполняет `terminal/create` с `sh -c "sleep 600 & wait"`. Затем:
  - `terminal/kill` → `ps -o pid,ppid,command -A`: `sleep 600` нет;
  - повторить с Cmd+Q вместо `terminal/kill`: app вышел ≤ 6 с, сирот нет, в журнале `terminal_process_tree_terminated`;
  - встроенный агент: `exec` `sh -c "sleep 600 & wait"` посреди хода, Cmd+Q — сирот нет;
  - встроенный агент: фоновая задача `sh -c "sleep 600 & wait"`, остановка пользователем или `job_kill` — сирот нет.

  Итог записать в `design.md` (раздел D11), как в прежнем change.

## 10. Проверка затронутого (`AGENTS.md` §21)

- [ ] 10.1 `fvm dart run melos bootstrap` после 1.1 и после добавления зависимостей в 3.2, 4.2 и 5.2.
- [ ] 10.2 `fvm dart format --set-exit-if-changed` изменённых Dart-файлов.
- [ ] 10.3 `fvm dart analyze`:
  - в `codelab_process`, `codelab_acp_transports`, `codelab_client_io`, `codelab_client_acp`, `codelab_agent_io`, `codelab_architecture_tests`;
  - публичный API меняется совместимо — ещё в зависимых: `codelab_agent_acp`, `codelab_embedded`, `codelab_setup`, `apps/codelab_agent`, `apps/codelab_cli`;
  - `fvm flutter analyze` в `apps/codelab_desktop`.
- [ ] 10.4 Тесты:
  - `fvm dart test` в `codelab_process`, `codelab_acp_transports`, `codelab_client_io`, `codelab_agent_io`, `codelab_architecture_tests`;
  - тесты `codelab_client_acp`, использующие `terminal/*` и `dispose`;
  - тесты `codelab_embedded`, задевающие `exec` и MCP;
  - тесты composition root `apps/codelab_cli`;
  - `fvm flutter test test/app/` в `apps/codelab_desktop`.
- [ ] 10.5 `fvm dart run melos run guard`: новый пакет, `pubspec.yaml` трёх пакетов, правила и allowlist.
- [ ] 10.6 `fvm dart run melos run protocol-conformance` и `fvm dart run melos run conformance:client`: меняются stdio-транспорт и клиентский ACP-адаптер `terminal/*`. `conformance:agent` и `conformance:embedded`: меняются `exec` и MCP в `codelab_agent_io`, через которые проходит агентская сторона.
- [ ] 10.7 `fvm dart run melos run test:e2e:cli:dart-agent` и `test:e2e:cli:embedded`: меняются `apps/codelab_cli`, stdio-транспорт и `codelab_agent_io` встроенного агента.
- [ ] 10.8 `fvm dart run melos run web-compile`: `codelab_embedded` и `codelab_setup` транзитивно получают `codelab_process` через `codelab_agent_io`; проверить, что web-точки входа его не достигают. `test:e2e:app:*` не запускается: только `release/*`. Полный `melos run check` — только по просьбе пользователя.
- [ ] 10.9 `openspec validate add-client-process-tree-termination --strict`.
