# Tasks — show-embedded-exec-output

## Исполнители

- `[agent]` — `codelab_agent_io` (`startHostProcess`), `codelab_agent_acp` (`shellThroughClient`, `requireLocalShell`, составной env), `codelab_embedded` (`execThroughClient`, `EmbeddedProcessLauncher`, `hostProcessLauncher`) — раздел 1.
- `[client]` — `codelab_client_acp` (раннер на соединение), `codelab_client_io` (внедряемый запуск), `codelab_client_core` (`TerminalRunnerSource`), `apps/codelab_cli` (composition root, резолвер, тесты CLI; решение Q7) — разделы 2, 3; задача 4.4 при необходимости маскирования.
- `[desktop]` — `apps/codelab_desktop` (composition root) — раздел 4.
- `[protocol]`, `[site]` — задач нет: протокол, фикстуры и сайт не меняются (design.md D3, D11).

Документацию без метки выполняет исполнитель, указанный в задаче: `codelab-architect` (`docs/architecture/`) или `docs-writer` (продуктовые документы).

TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2): красный тест — отдельная задача до кода. Задача реализации ссылается на свой красный тест. Коммит красного теста — отдельно и только по просьбе пользователя. Синхронизация в тестах — событиями, `Completer` и кадрами; `Future.delayed` не используется (`docs/architecture/testing.md` §20). Тест, который зелёный с первого запуска, — тест-страж; это отмечается в задаче.

База: ветка `feature/show-embedded-exec-output` от `feature/show-terminal-output-in-tool-call`. Pull request в `develop` — после merge этого change и итерации 3 `add-background-jobs`.

Порядок: 0 → 1 и 2 параллельно → 3 и 4 → 5 (документация, замер) → 6 (проверки) → 7 (ревью).

## 0. Решения

- [x] 0.1 `codelab-architect`: Q1 (вариант (а′)), Q2–Q7 решены пользователем 2026-12-11 и записаны в design.md.
- [ ] 0.2 `codelab-architect`: Q8 — по замеру 5.5; до него текущие значения `jobs.poll_interval` и `jobs.buffer_bytes`.

## 1. Агентская сторона `[agent]`

- [ ] 1.1 Красный тест `packages/dart/codelab_agent_io/test/env/start_host_process_test.dart` на настоящих процессах (Dart VM):
  - переменная процесса теста вне минимального набора в процесс не попадает, а `env` запроса — попадает;
  - `stdin` закрыт (`cat` завершается);
  - `kill()` завершает дерево (дочерний `sleep 600`) в срок ENV-5, `exit` сообщает сигнал;
  - `command` + `args` исполняются без дополнительной оболочки (`args: ['-c', 'echo "$0"']`).

  Ссылка: spec embedded-agent «Запуск процесса хоста для клиента» («Окружение приложения не наследуется», «Остановка дерева»), design.md D4.
- [ ] 1.2 Реализация 1.1: `startHostProcess` в `codelab_agent_io` на общем коде окружения, `cwd` и `terminateTree` с `LocalExecutionEnv` (вынести закрытые помощники, без копии); экспорт через барель `codelab_agent_io`. Doc-комментарии по-русски (почему, для чего, как). Закрывает 1.1.
- [ ] 1.3 Красный тест `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart` на `server_harness`:
  - `localEnv` + `shellThroughClient` + клиент с `terminal`: `read` без `fs/*`, `exec` через `terminal/create`/`wait_for_exit`/`output`/`release`, лог `acp.session.execution {exec: client}`;
  - фон: `run_in_background` в схеме, задача `kind: terminal`, итоговый кадр с блоком терминала первым;
  - клиент без `terminal` → локально, `reason: client_no_terminal`;
  - `shellThroughClient` без `localEnv` → `HostWiringException`;
  - `cwd` команды вне корня → `outsideWorkspace` без `terminal/create`.

  Ссылка: spec agent-acp-server «Shell через клиента при локальных файлах» (все сценарии), design.md D2, D10.
- [ ] 1.4 Реализация 1.3: `AcpServerConfig.shellThroughClient`, закрытый `ClientShellOverlayEnv` (возможности по `is` — от своего env, по образцу `ListingOverlayEnv`), выбор в сборке портов сессии, `acp.session.execution` (если `add-agent-remote-exec` уже влит — его событие и правило). Закрывает 1.3.
- [ ] 1.5 Красный тест `packages/dart/codelab_embedded/test/exec_through_client_test.dart` на `scriptedEmbeddedAgentOpener` с `execThroughClient: true` и тестовым ACP-клиентом `test/support/acp_client.dart`, отвечающим на `terminal/*`: сценарии «Команда через терминал клиента», «Фоновая команда через терминал клиента», «Клиент без terminal»; без флага — прежний сценарий «Файлы без fs/* клиента» (страж). Ссылка: spec embedded-agent «Локальное исполнение и containment», design.md D3.
- [ ] 1.6 Реализация 1.5: `EmbeddedAgentConfig.execThroughClient` (по умолчанию `false`), передача в `AcpServerConfig.shellThroughClient` в `assemble.dart`, параметр открывателей `localEmbeddedAgentOpener` и `scriptedEmbeddedAgentOpener`. Закрывает 1.5.
- [ ] 1.7 Красный тест `packages/dart/codelab_embedded/test/host_process_launcher_test.dart` (VM) и правка `test/web_smoke/main.dart` (импорт `EmbeddedProcessLauncher` из основного бареля): поведение 1.1 через `hostProcessLauncher` с `environment` и `hostPaths` открывателя. Ссылка: spec embedded-agent «Запуск процесса хоста для клиента» (все сценарии), design.md D4, D5.
- [ ] 1.8 Реализация 1.7: интерфейсы `EmbeddedProcessLauncher` и `EmbeddedProcess` (основной барель, без `dart:io`) и `hostProcessLauncher` (`io.dart`, `src/io/`). Правка `packages/dart/codelab_embedded/AGENTS.md` §1 (профили и исполнение). Закрывает 1.7.

- [ ] 1.9 Красный тест в `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart`: сценарии «Обязательная песочница — локальное исполнение» и «Песочница не обязательна» (`requireLocalShell` — функция теста; решение при открытии сессии не меняется у открытой). Ссылка: spec agent-acp-server «Shell через клиента при локальных файлах», design.md D12.
- [ ] 1.10 Реализация 1.9: `AcpServerConfig.requireLocalShell`, проверка первой в выборе env, `reason: sandbox_required`. Проводка в `codelab_embedded` — по условию D12: если `add-exec-os-write-sandbox` уже влит, функция по действующему `permissions.exec_sandbox` папки сессии и тест сценария embedded-agent «Обязательная песочница — локальное исполнение» (красный → проводка); иначе функция в мосте не задаётся, а `codelab-architect` добавляет в tasks.md `add-exec-os-write-sandbox` задачу проводки со ссылкой на этот сценарий. Закрывает 1.9.
- [ ] 1.11 Тест-страж `packages/dart/codelab_embedded/test/exec_through_client_test.dart`: сценарий «Песочница auto — через клиента» (без ключа `exec_sandbox` — через `terminal/create`). Ссылка: spec embedded-agent «Локальное исполнение и containment», design.md D12.

## 2. Клиентское ядро и kit `[client]`

- [ ] 2.1 Красный тест `packages/dart/codelab_client_acp/test/application/terminal_runner_per_connection_test.dart` на `FakeAcpTransport` и `FakeTerminalProcessRunner`: сценарии «Раннер соединения», «Соединение без раннера», «Поздний terminal/create прежнего поколения». Ссылка: spec acp-terminal-client «Раннер терминалов на соединение», design.md D6.
- [ ] 2.2 Реализация 2.1: `connect(transport, {TerminalProcessRunner? terminalRunner})`, раннер поколения, `terminal` в `initialize` по нему. Закрывает 2.1.
- [ ] 2.3 Красный тест `packages/dart/codelab_client_io/test/platform/terminal_process_runner_start_test.dart`: `IoTerminalProcessRunner(start: …)` с фейковым `TerminalProcessIo` — вывод, `outputByteLimit`, `outputTail`, `changes`, `kill` → `kill` запуска, выход; без `start` — существующие тесты (страж). Ссылка: design.md D7.
- [ ] 2.4 Реализация 2.3: `TerminalProcessStart`, `TerminalProcessIo`, параметр `start` (по умолчанию `Process.start`). Закрывает 2.3.
- [ ] 2.5 Красный тест `packages/dart/codelab_client_core/test/workspace/terminal_runner_source_test.dart`: сценарии «Встроенный профиль с раннером моста», «Встроенный профиль без раннера», «Внешний профиль» (с `reconnect`). Ссылка: spec acp-client-kit «Раннер терминалов профиля», design.md D6.
- [ ] 2.6 Реализация 2.5: `TerminalRunnerSource` (барель kit), передача раннера в `connect`/`reconnect`, правило `EmbeddedProfile`. Закрывает 2.5.

## 3. CLI `[client]` (`apps/codelab_cli`)

- [ ] 3.1 Красный тест резолвера встроенного профиля CLI: реализует `TerminalRunnerSource`, отдаёт раннер на адаптере `hostProcessLauncher`; открыватель вызывается с `execThroughClient: true`. Ссылка: spec codelab-cli «Команды встроенного агента в CLI», design.md D8.
- [ ] 3.2 Реализация 3.1 в `composition_root.dart` и `embedded_transport_resolver.dart` (адаптер `EmbeddedProcess` → `TerminalProcessIo`). Закрывает 3.1.
- [ ] 3.3 Сквозной тест: `test:e2e:cli:embedded` — сценарий «Команда в headless» (сценарий модели с `exec`). Красный до 1.6 и 3.2.
- [ ] 3.4 Тест CLI: фоновая команда встроенного агента в REPL/headless — после ответа агента процесс жив до `job_kill` или выхода CLI; выход CLI завершает дерево процессов (раннер хоста). Синхронизация — по кадрам и выходу процесса. Ссылка: spec codelab-cli «Команды встроенного агента в CLI», design.md D8, D9.
- [ ] 3.5 Тест-страж REPL и TUI: кадры терминала встроенного агента не печатают вывода и лишних строк (требование «Вывод терминала вызова в CLI» change `show-terminal-output-in-tool-call`).

## 4. Desktop `[desktop]` (`apps/codelab_desktop`)

- [ ] 4.1 Красный тест `apps/codelab_desktop/test/app/embedded_transport_resolver_test.dart` (существующий файл): резолвер отдаёт раннер для `EmbeddedProfile` и `null` для других; открыватель получает `execThroughClient: true`. Ссылка: spec agent-workbench-ui «Вывод команд встроенного агента», design.md D8.
- [ ] 4.2 Реализация 4.1: `EmbeddedTransportResolver implements TerminalRunnerSource`, адаптер `hostProcessLauncher` → `TerminalProcessIo` в `lib/app/`, флаг в composition root. Раннер приложения (`bind<TerminalProcessRunner>`) не меняется. Закрывает 4.1.
- [ ] 4.3 Тест ленты (виджет или интеграционный на VM со сценарным открывателем, если есть шов): обычная и фоновая команда встроенного агента дают блок «Running», фоновая — после конца хода. Ссылка: spec agent-workbench-ui «Вывод команд встроенного агента» (оба сценария).
- [ ] 4.4 Проверить диагностику `Started terminal process via terminal/create` (`codelab_client_acp`): в записи нет `args` и `env`. Если есть — красный тест и маскирование (`observability.md` §8) `[client]`. Ссылка: design.md D10.
- [ ] 4.5 Ручная проверка (локальный запуск app разработчиком, не CI). Встроенный агент: обычная команда с выводом раз в секунду; `flutter run -d chrome` в фоне — вывод в строке после ответа агента, `job_output` модели работает; закрытие app завершает процессы. Результат — в описание pull request.

## 5. Документация и замер

- [ ] 5.1 `codelab-architect`: документы раздела «Документация» design.md (§10.4, §13.1, §17.9.8, `09-12-stage-7-embedded.md`, `permissions.md`). После 1.4 и 2.6.
- [ ] 5.2 `docs-writer`: `apps/codelab_desktop/doc/`, `apps/codelab_cli/doc/`, `docs/user/` — вывод команд встроенного агента; где исполняются команды и с каким окружением. Раздел выпуска — по proposal.md.
- [ ] 5.3 `codelab-architect`: записать в design.md решение Q8 по замеру 5.5.
- [ ] 5.4 `[agent]` Тест-страж: существующие фикстуры профилей `embedded-*` (`conformance:embedded`, `test-scenario --agent embedded`) проходят без правки (флаг по умолчанию `false`, D3).
- [ ] 5.5 `[agent]` Замер (Q8): фоновая задача встроенного агента с непрерывным выводом до `jobs.buffer_bytes` — задержка цикла событий UI-isolate на опросе `terminal/output`. Числа, машина и режим сборки — в design.md.
- [ ] 5.6 `codelab-architect`: завести follow-up changes и сослаться на них в design.md: живой текстовый хвост при локальном исполнении (Q4, числа Q2); реестр процессов хоста с уборкой после падения (Q6).

## 6. Проверки (`AGENTS.md` §21)

- [ ] 6.1 `fvm dart format --set-exit-if-changed` для изменённых файлов.
- [ ] 6.2 `fvm dart analyze` в `codelab_agent_io`, `codelab_agent_acp`, `codelab_embedded`, `codelab_client_acp`, `codelab_client_io`, `codelab_client_core`, `apps/codelab_cli`; `fvm flutter analyze` в `apps/codelab_desktop`. Изменён публичный API — ещё и зависимые пакеты.
- [ ] 6.3 Тесты изменённых пакетов (`fvm dart test`; `fvm flutter test` в desktop).
- [ ] 6.4 Melos: `conformance:agent`, `conformance:client` (раннер клиента), `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile` (`codelab_embedded`, `codelab_client_acp`, `codelab_client_core`), `guard` (новые импорты `codelab_embedded/io.dart` в composition root).
- [ ] 6.5 `openspec validate show-embedded-exec-output --strict`.
- [ ] 6.6 Если изменены опубликованные документы и установлен Node — `cd site && npm ci && npm run verify`.

## 7. Ревью

- [ ] 7.1 `architecture-reviewer`: D1–D11, ADR-0002 и §5 (раннер только из моста), отказоустойчивость D3 и D6, комментарии и тесты.
- [ ] 7.2 `acp-safety-reviewer`: ENV-6 и ENV-5 раннера хоста, containment и §10, привязка раннера к поколению, журналы (4.4), правило песочницы D12, сироты (D9), нагрузка (5.5).
