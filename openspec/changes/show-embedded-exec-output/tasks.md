# Tasks — show-embedded-exec-output

## Исполнители

- `[agent]` — `codelab_agent_io` (`startHostProcess`), `codelab_agent_acp` (`shellThroughClient`, `requireLocalShell`, составной env), `codelab_embedded` (`execThroughClient`, `EmbeddedProcessLauncher`, `hostProcessLauncher`) — раздел 1.
- `[client]` — `codelab_client_acp` (раннер на соединение, `TerminalRunnerChoice`, диагностика `terminal/create`), `codelab_client_io` (внедряемый запуск), `codelab_client_core` (`TerminalRunnerSource`), `apps/codelab_cli` (composition root, резолвер, тесты CLI; решение Q7) — разделы 2, 3.
- `[desktop]` — `apps/codelab_desktop` (composition root) — раздел 4.
- `[protocol]`, `[site]` — задач нет: протокол, фикстуры и сайт не меняются (design.md D3, D11).

Документацию без метки выполняет исполнитель, указанный в задаче: `codelab-architect` (`docs/architecture/`) или `docs-writer` (продуктовые документы).

TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2): красный тест — отдельная задача до кода. Задача реализации ссылается на свой красный тест. Коммит красного теста — отдельно и только по просьбе пользователя. Синхронизация в тестах — событиями, `Completer` и кадрами; `Future.delayed` не используется (`docs/architecture/testing.md` §20). Тест, который зелёный с первого запуска, — тест-страж; это отмечается в задаче.

База: ветка `feature/show-embedded-exec-output` от `develop`: change `show-terminal-output-in-tool-call` (архив 2026-12-15) и итерация 3 `add-background-jobs` (архив 2026-12-13) уже в `develop`. Pull request — в `develop`.

Порядок: 0 → 1 и 2 параллельно (включая 1.12–1.21 и 2.7–2.11 по ревью итерации 1) → 3 и 4 → 5 (документация, замер) → 6 (проверки) → 7 (ревью).

**Блокер включения флага.** Задачи 3.2 и 4.2 включают `execThroughClient: true` в composition root CLI и desktop. Они НЕ начинаются, пока не закрыты 1.13 (хост Windows — локально, D13), 1.15 (`cwd` запуска — путь ОС, D4), 1.17 (сырой код выхода, D4), 2.8 (`TerminalRunnerChoice`, D6) и 2.10 (диагностика `terminal/create` без `args`, D10). Плюс условие журналирования обхода дерева (3.2, 4.2). Ревью 7.1 и 7.2 проверяет порядок.

## 0. Решения

- [x] 0.1 `codelab-architect`: Q1 (вариант (а′)), Q2–Q7 решены пользователем 2026-12-11 и записаны в design.md.
- [ ] 0.2 `codelab-architect`: Q8 — по замеру 5.5; до него текущие значения `jobs.poll_interval` и `jobs.buffer_bytes`.

## 1. Агентская сторона `[agent]`

- [x] 1.1 Красный тест `packages/dart/codelab_agent_io/test/env/start_host_process_test.dart` на настоящих процессах (Dart VM):
  - переменная процесса теста вне минимального набора в процесс не попадает, а `env` запроса — попадает;
  - `stdin` закрыт (`cat` завершается);
  - `kill()` завершает дерево (дочерний `sleep 600`) в срок ENV-5, `exit` сообщает сигнал;
  - `command` + `args` исполняются без дополнительной оболочки (`args: ['-c', 'echo "$0"']`).

  Ссылка: spec embedded-agent «Запуск процесса хоста для клиента» («Окружение приложения не наследуется», «Остановка дерева»), design.md D4.
- [x] 1.2 Реализация 1.1: `startHostProcess` в `codelab_agent_io` на общем коде окружения, `cwd` и `terminateTree` с `LocalExecutionEnv` (вынести закрытые помощники, без копии); экспорт через барель `codelab_agent_io`. Doc-комментарии по-русски (почему, для чего, как). Закрывает 1.1.
- [x] 1.3 Красный тест `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart` на `server_harness`:
  - `localEnv` + `shellThroughClient` + клиент с `terminal`: `read` без `fs/*`, `exec` через `terminal/create`/`wait_for_exit`/`output`/`release`, лог `acp.session.execution {exec: client}`;
  - фон: `run_in_background` в схеме, задача `kind: terminal`, итоговый кадр с блоком терминала первым;
  - клиент без `terminal` → локально, `reason: client_no_terminal`;
  - `shellThroughClient` без `localEnv` → `HostWiringException`;
  - `cwd` команды вне корня → `outsideWorkspace` без `terminal/create`.

  Ссылка: spec agent-acp-server «Shell через клиента при локальных файлах» (все сценарии), design.md D2, D10.
- [x] 1.4 Реализация 1.3: `AcpServerConfig.shellThroughClient`, закрытый `ClientShellOverlayEnv` (возможности по `is` — от своего env, по образцу `ListingOverlayEnv`), выбор в сборке портов сессии, `acp.session.execution` (если `add-agent-remote-exec` уже влит — его событие и правило). Закрывает 1.3.
- [x] 1.5 Красный тест `packages/dart/codelab_embedded/test/exec_through_client_test.dart` на `scriptedEmbeddedAgentOpener` с `execThroughClient: true` и тестовым ACP-клиентом `test/support/acp_client.dart`, отвечающим на `terminal/*`: сценарии «Команда через терминал клиента», «Фоновая команда через терминал клиента», «Клиент без terminal»; без флага — прежний сценарий «Файлы без fs/* клиента» (страж). Ссылка: spec embedded-agent «Локальное исполнение и containment», design.md D3.
- [x] 1.6 Реализация 1.5: `EmbeddedAgentConfig.execThroughClient` (по умолчанию `false`), передача в `AcpServerConfig.shellThroughClient` в `assemble.dart`, параметр открывателей `localEmbeddedAgentOpener` и `scriptedEmbeddedAgentOpener`. Закрывает 1.5.
- [x] 1.7 Красный тест `packages/dart/codelab_embedded/test/host_process_launcher_test.dart` (VM) и правка `test/web_smoke/main.dart` (импорт `EmbeddedProcessLauncher` из основного бареля): поведение 1.1 через `hostProcessLauncher` с `environment` и `hostPaths` открывателя. Ссылка: spec embedded-agent «Запуск процесса хоста для клиента» (все сценарии), design.md D4, D5.
- [x] 1.8 Реализация 1.7: интерфейсы `EmbeddedProcessLauncher` и `EmbeddedProcess` (основной барель, без `dart:io`) и `hostProcessLauncher` (`io.dart`, `src/io/`). Правка `packages/dart/codelab_embedded/AGENTS.md` §1 (профили и исполнение). Закрывает 1.7.

- [x] 1.9 Красный тест в `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart`: сценарии «Обязательная песочница — локальное исполнение» и «Песочница не обязательна» (`requireLocalShell` — функция теста; решение при открытии сессии не меняется у открытой). Ссылка: spec agent-acp-server «Shell через клиента при локальных файлах», design.md D12.
- [x] 1.10 Реализация 1.9: `AcpServerConfig.requireLocalShell`, проверка первой в выборе env, `reason: sandbox_required`. Проводка в `codelab_embedded` — по условию D12: если `add-exec-os-write-sandbox` уже влит, функция по действующему `permissions.exec_sandbox` папки сессии и тест сценария embedded-agent «Обязательная песочница — локальное исполнение» (красный → проводка); иначе функция в мосте не задаётся, а `codelab-architect` добавляет в tasks.md `add-exec-os-write-sandbox` задачу проводки со ссылкой на этот сценарий. Закрывает 1.9. Песочница не влита: мост функцию не задаёт; задача проводки записана в `openspec/changes/add-exec-os-write-sandbox/tasks.md` 3.9–3.10 (2026-12-15, design.md D12 «Состояние на 2026-12-15»).
- [x] 1.11 Тест-страж `packages/dart/codelab_embedded/test/exec_through_client_test.dart`: сценарий «Песочница auto — через клиента» (без ключа `exec_sandbox` — через `terminal/create`). Ссылка: spec embedded-agent «Локальное исполнение и containment», design.md D12.

### Находки ревью итерации 1 (design.md, «Ревью итерации 1»)

- [x] 1.8a `[agent]` `packages/dart/codelab_embedded/AGENTS.md` §1, строка «Профили `embedded-*` исполняют файлы и команды сами (`AcpServerConfig.localEnv`, D4); `fs/*` и `terminal/*` клиенту не уходят»: противоречит абзацу про `execThroughClient`. Новая формулировка: файлы — всегда хост; команды — хост, кроме `execThroughClient` с `terminal` у клиента (не Windows, не `exec_sandbox: required`). Файл правил — зона инженера пакета, не `docs-writer`.
- [x] 1.12 `[agent]` Красный тест `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart`: сценарий «Хост Windows — локально» — сервер с `localEnv`, `shellThroughClient: true`, `hostPaths: HostPaths.windows`, клиент с `terminal`; `exec` без `terminal/*`, лог `{exec: local, reason: host_shell_unsupported}`; при `requireLocalShell → true` на том же сервере — `reason: sandbox_required` (порядок правил). Ссылка: spec agent-acp-server «Shell через клиента при локальных файлах», design.md D2 (правила 1–4), D13.
- [x] 1.13 `[agent]` Реализация 1.12: правило 2 в выборе исполнения `_wire` (`agent_server.dart`) по `_server.config.hostPaths.isWindows`, между `requireLocalShell` и `terminal`; doc-комментарий `AcpServerConfig.shellThroughClient` — четыре правила и ссылка на D13. `Platform.isWindows` не используется (§11). Закрывает 1.12. Выполнено; тест — `shell_through_client_test.dart`, группа «хост Windows».

  Сценарий embedded-agent «Хост Windows — команды локально» покрыт серверным тестом (группа «хост Windows» `shell_through_client_test.dart`): мост не принимает решения сам, а передаёт `EmbeddedAgentConfig.hostPaths` в `AcpServerConfig.hostPaths` (`assemble.dart`) и `execThroughClient` в `shellThroughClient`; один стиль путей у открывателя и сервера проверяет `codelab_embedded/test/io/local_opener_host_paths_test.dart` («Один стиль путей у сервера и окружения»). Сквозная проверка через мост — 7.3.
- [x] 1.14 `[agent]` Красный тест `cwd` запуска хоста: модульный тест закрытой чистой функции перевода `cwd` (рабочее имя `hostWorkingDirectory(String cwd, HostPaths hostPaths) → String?`, `lib/src/env/host_process.dart`, не экспортируется барелем; тест через `src/`): POSIX — `/tmp/x` → `/tmp/x`, `rel/x` → `null`; Windows — `C:\proj` → `C:\proj`, `c:/proj/a` → `C:\proj\a`, `/c/proj` → `null`, `\\srv\share` → `null`, `\\?\C:\x` → `null`, `C:\proj\nul.txt` → `null`. VM-тест `start_host_process_test.dart`: относительный `cwd` → `ProcessException`, процесс не создан. Ссылка: spec embedded-agent «Запуск процесса хоста для клиента», сценарий «Непредставимый cwd»; design.md D4.
- [x] 1.15 `[agent]` Реализация 1.14: `startHostProcess` переводит `cwd` как путь ОС — `hostPaths.toCore(cwd)`, затем `hostPaths.toHost(core)`; отказ — `ProcessException` без запуска. Исправить doc-комментарий («путь ядра или ОС» → путь ОС в проводной форме `terminal/create`). Закрывает 1.14.
- [x] 1.16 `[agent]` Красный тест формы выхода (переписать ожидания 1.1 и 1.7, design.md D4 «Форма выхода — сырой код»):
  - `codelab_agent_io/test/env/start_host_process_test.dart`: обычный выход — `await process.exitCode == 0`; после `kill()` на POSIX — `exitCode < 0` (`-15` или `-9`), поля `signal` нет;
  - `codelab_embedded/test/host_process_launcher_test.dart`: то же через `hostProcessLauncher`;
  - `codelab_embedded/test/web_smoke/main.dart`: фейковый `EmbeddedProcess` — `Future<int> get exitCode async => 0`, ожидание `await process.exitCode` (компиляция в JS и Wasm — `web-compile`).

  Ссылка: spec embedded-agent «Запуск процесса хоста для клиента», сценарий «Остановка дерева»; spec acp-terminal-client «Принудительное завершение terminal-процесса» (одно правило вывода статуса).
- [x] 1.17 `[agent]` Реализация 1.16: `HostProcess.exitCode` и `EmbeddedProcess.exitCode` — `Future<int>` (код `Process.exitCode` без перевода); поле `exit` с записью `({int? exitCode, String? signal})` и перевод `'SIG${-code}'` удаляются. Doc-комментарии: толкует код только клиент (`terminalStateFromExitCode`), отрицательный код на Windows — NTSTATUS. Закрывает 1.16.
- [x] 1.18 `[agent]` Тест-страж (код уже ставит `execOnHost: clientEnv == null`, ожидается зелёный с первого запуска): `packages/dart/codelab_embedded/test/exec_through_client_test.dart` — сценарий «Скрипт навыка при исполнении через клиента» (навык из каталога вне `cwd`, `exec` с `cwd` в каталоге навыка → ошибка инструмента с подсказкой, без `terminal/create`); при `execThroughClient: false` тот же вызов исполняется локально. В `codelab_agent_acp/test/shell_through_client_test.dart` — сценарий «Каталог навыка при исполнении через клиента». Тесты: `codelab_embedded/test/io/exec_through_client_skill_test.dart` (навыки пользователя читает только настольный открыватель, сценарный их не читает — файл не `exec_through_client_test.dart`) и группа «каталог навыка» в `shell_through_client_test.dart`. Ссылка: spec embedded-agent и agent-acp-server (сценарии о каталоге навыка), design.md D2 «`execOnHost` при исполнении через клиента»; capability `agent-skills` (Q23 (а)).
- [x] 1.19 `[agent]` Тест-страж правила лога (код уже пишет событие только при `shellThroughClient: true`): `shell_through_client_test.dart` — сценарий «Без поля события нет»; событие пишется один раз при `session/new`/`session/load`, не при `reattach`. Ссылка: spec agent-acp-server, design.md D2, D10.
- [x] 1.20 `[agent]` Тест-страж восстановления (D9): задача `kind: terminal`, открытая через клиента, после пересоздания агента без закрытия соединения (имитация сбоя) восстанавливается по журналу: запись — `interrupted`, `job.recovery` — `unknown`, уведомление модели с фразой «It ran in the client terminal; its state is unknown.», задача не перезапущена, проба процессов не вызывается (фейковый `ProcessProbe`, `probe.calls == 0`). Не `lost`: `lost` (D15.4) — переход живой задачи при разрыве соединения, а не результат восстановления после сбоя (исправлено по повторному ревью итерации 1, M1). Если такой тест уже есть в `add-background-jobs` для внешнего режима — ссылка на него вместо нового и отметка в задаче. **Выполнено ссылкой:** `packages/dart/codelab_agent_core/test/runtime/job_recovery_test.dart`, «kind terminal: фраза `state is unknown`, проба не вызывалась, запись interrupted, задача не перезапущена» (`probe.calls == 0`); восстановление работает по журналу и не зависит от env сессии. Нового теста нет. Ссылка: design.md D9 «Признак владельца не переносится».
- [x] 1.21 `[agent]` Тесты-стражи порядка правил (NIT повторного ревью итерации 1, код не меняется): в `packages/dart/codelab_agent_acp/test/shell_through_client_test.dart`, группа «хост Windows»:
  - клиент без `terminal` при `hostPaths: HostPaths.windows` и `shellThroughClient: true` → `reason: host_shell_unsupported`, а не `client_no_terminal` (правило 2 раньше правила 3);
  - при правиле 2 (`host_shell_unsupported`) `execOnHost: true`: `exec` с `cwd` в каталоге навыка вне `cwd` не отклоняется инструментом `exec` (как без поля, `execInReadOnlyRoots`) и исполняется локально, без `terminal/*`.

  Ожидаются зелёными с первого запуска. Ссылка: spec agent-acp-server «Shell через клиента при локальных файлах», design.md D2 (правила 1–4, «`execOnHost` при исполнении через клиента»), D13.

## 2. Клиентское ядро и kit `[client]`

- [x] 2.1 Красный тест `packages/dart/codelab_client_acp/test/application/terminal_runner_per_connection_test.dart` на `FakeAcpTransport` и `FakeTerminalProcessRunner`: сценарии «Раннер соединения», «Соединение без раннера», «Поздний terminal/create прежнего поколения». Ссылка: spec acp-terminal-client «Раннер терминалов на соединение», design.md D6.
- [x] 2.2 Реализация 2.1: `connect(transport, {TerminalProcessRunner? terminalRunner})` (сигнатура заменена 2.8: `connect(transport, {TerminalRunnerChoice terminal})`), раннер поколения, `terminal` в `initialize` по нему. Закрывает 2.1.
- [x] 2.3 Красный тест `packages/dart/codelab_client_io/test/platform/terminal_process_runner_start_test.dart`: `IoTerminalProcessRunner(start: …)` с фейковым `TerminalProcessIo` — вывод, `outputByteLimit`, `outputTail`, `changes`, `kill` → `kill` запуска, выход; без `start` — существующие тесты (страж). Ссылка: design.md D7.
- [x] 2.4 Реализация 2.3: `TerminalProcessStart`, `TerminalProcessIo`, параметр `start` (по умолчанию `Process.start`). Закрывает 2.3.
- [x] 2.5 Красный тест `packages/dart/codelab_client_core/test/workspace/terminal_runner_source_test.dart`: сценарии «Встроенный профиль с раннером моста», «Встроенный профиль без раннера», «Внешний профиль» (с `reconnect`). Ссылка: spec acp-client-kit «Раннер терминалов профиля», design.md D6.
- [x] 2.6 Реализация 2.5: `TerminalRunnerSource` (барель kit), передача раннера в `connect`/`reconnect`, правило `EmbeddedProfile`. Закрывает 2.5.

### Находки ревью итерации 1

- [x] 2.7 `[client]` Красный тест `TerminalRunnerChoice` (design.md D6 «Форма выбора — закрытая иерархия»):
  - `codelab_client_acp/test/application/terminal_runner_per_connection_test.dart` переписать на `connect(t, terminal: ConnectionTerminalRunner(b))` и `ReconnectCommand(terminal: …)`; новый сценарий «Явно без терминалов»: клиент с раннером A, `connect(t, terminal: const NoTerminalRunner())` → `initialize` с `terminal: false`, `terminal/create` агента → ошибка, A не вызван;
  - `codelab_client_core/test/workspace/terminal_runner_source_test.dart`: наблюдаемое поведение через настоящий `AcpClientBackend` поверх `AcpClientApplication` и `FakeAcpTransport` (без бэкенда-шпиона) для трёх сценариев, через `connect` и `reconnect`: `clientCapabilities.terminal` в `initialize` (`true` — раннер моста или приложения, `false` — встроенный профиль без раннера, в том числе источник вернул `null`) и какой раннер исполнил `terminal/create` (раннер моста, раннер приложения или ни один — ответ с ошибкой). Выбор `ConnectionTerminalRunner` / `NoTerminalRunner` / `ApplicationTerminalRunner` проверяется по этим следствиям, а не по аргументу вызова.

  Ссылка: spec acp-terminal-client «Раннер терминалов на соединение» (все сценарии), spec acp-client-kit «Раннер терминалов профиля».
- [x] 2.8 `[client]` Реализация 2.7:
  - `sealed class TerminalRunnerChoice` и `ApplicationTerminalRunner`, `ConnectionTerminalRunner(runner)`, `NoTerminalRunner` в `codelab_client_acp/lib/src/domain/terminal_access.dart`, экспорт барелем; doc-комментарии по `AGENTS.md` §15 со ссылкой на D6;
  - `AcpClientApplication.connect(transport, {closeTimeout, TerminalRunnerChoice terminal = const ApplicationTerminalRunner()})`; `_runnerFor` — исчерпывающий `switch` по выбору; параметры `terminalRunner` и `withoutTerminal` удалить;
  - `ReconnectCommand`: поле `@Default(ApplicationTerminalRunner()) TerminalRunnerChoice terminal` вместо `terminalRunner` и `withoutTerminal`; `application_models.freezed.dart` — `fvm dart run build_runner build --delete-conflicting-outputs` в пакете (вручную не править);
  - `AgentBackend.connect(transport, {TerminalRunnerChoice terminal = const ApplicationTerminalRunner()})`, `AcpClientBackend`;
  - `DefaultClientWorkspace._terminalChoice → TerminalRunnerChoice`; все реализаторы `AgentBackend` в тестах (`workspace_failure_text_test.dart` и прочие — найти поиском `implements AgentBackend`).

  Закрывает 2.7.
- [x] 2.9 `[client]` Красный тест `packages/dart/codelab_client_acp/test/application/` (файл тестов `terminal/create`): сценарий «Команда оболочки не попадает в диагностику» — `terminal/create` с `args: ['-c', 'TOKEN=abc123 ./deploy']` и `env`; запись `Started terminal process via terminal/create.` есть, в контексте нет ключей `args` и `env`, ни одно значение не содержит `abc123`. Ссылка: spec acp-terminal-client «Диагностика запуска terminal-процесса без аргументов команды», design.md D10. **Блокер 3.2 и 4.2.**
- [x] 2.10 `[client]` Реализация 2.9: `acp_client_application.dart`, `_recordDiagnostic` после регистрации терминала — удалить `'args': createRequest.args` из `context`. Маскирование вместо удаления не применять (D10). Проверить поиском, что `args`/`env` запроса `terminal/create` не попадают и в другие записи `application.terminal`. Закрывает 2.9. **Блокер 3.2 и 4.2.**
- [x] 2.11 `[client]` Doc-комментарии срока `kill` (design.md D14, без изменения поведения): `TerminalProcessHandle.kill()` в `codelab_client_acp/lib/src/domain/terminal_access.dart` и `TerminalProcessIo.kill()` в `codelab_client_io/lib/src/platform/terminal_process_runner.dart` — срок `Future` задаёт запуск: по умолчанию ~2 с (только корень); раннер хоста моста — дерево, обычно ~2 с, при зависшей утилите снимка до ~6 с; ссылка на spec acp-terminal-client «Принудительное завершение terminal-процесса» и change `add-client-process-tree-termination`.

## 3. CLI `[client]` (`apps/codelab_cli`)

- [ ] 3.1 Красный тест резолвера встроенного профиля CLI: реализует `TerminalRunnerSource`, отдаёт раннер на адаптере `hostProcessLauncher`; открыватель вызывается с `execThroughClient: true`; `environment` и `hostPaths` у `hostProcessLauncher` — те же значения, что получил открыватель (один источник в composition root, D4, D5); адаптер отдаёт `exit` как `process.exitCode` без перевода (D4). Ссылка: spec codelab-cli «Команды встроенного агента в CLI», design.md D8.
- [ ] 3.2 Реализация 3.1 в `composition_root.dart` и `embedded_transport_resolver.dart` (адаптер `EmbeddedProcess` → `TerminalProcessIo`: `exit => process.exitCode`, D4). Закрывает 3.1. **Не начинать до закрытия 1.13, 1.15, 1.17, 2.8, 2.10** (блокер выше). **Условие журналирования (LOW ревью безопасности итерации 1, риск D14):** ошибка обхода дерева в `HostProcess.kill` сейчас глотается без записи. До включения флага выполнено одно из двух: влит `add-client-process-tree-termination` (единый `ProcessTree` с событием `exec.tree_walk_failed`), либо `hostProcessLauncher` получил логгер или колбэк, и при отказе снимка пишется событие `exec.tree_walk_failed` без полей (без команды, `args`, `env` и текста ошибки — D10). Иначе задача не начинается.
- [ ] 3.3 Сквозной тест: `test:e2e:cli:embedded` — сценарий «Команда в headless» (сценарий модели с `exec`). Красный до 1.6 и 3.2.
- [ ] 3.4 Тест CLI: фоновая команда встроенного агента в REPL/headless — после ответа агента процесс жив до `job_kill` или выхода CLI; выход CLI завершает дерево процессов (раннер хоста). Плюс сценарий acp-terminal-client «Раннер хоста встроенного агента завершает дерево» на адаптере composition root (3.2): `terminal/create` с командой, породившей дочерний `sleep 600`, затем `terminal/kill` → корень и потомок завершены, `terminal/wait_for_exit` — `exitCode: null`, `signal: SIGTERM` или `SIGKILL`. Синхронизация — по кадрам и выходу процесса. Ссылка: spec codelab-cli «Команды встроенного агента в CLI», spec acp-terminal-client «Принудительное завершение terminal-процесса», сценарий «Раннер хоста встроенного агента завершает дерево»; design.md D4, D8, D9.
- [ ] 3.5 Тест-страж REPL и TUI: кадры терминала встроенного агента не печатают вывода и лишних строк (требование «Вывод терминала вызова в CLI» change `show-terminal-output-in-tool-call`).

## 4. Desktop `[desktop]` (`apps/codelab_desktop`)

- [ ] 4.1 Красный тест `apps/codelab_desktop/test/app/embedded_transport_resolver_test.dart` (существующий файл): резолвер отдаёт раннер для `EmbeddedProfile` и `null` для других; открыватель получает `execThroughClient: true`; `environment` и `hostPaths` у `hostProcessLauncher` — те же, что у открывателя (D4, D5); адаптер отдаёт `exit` как `process.exitCode` (D4). VM-тест адаптера `lib/app/` по сценарию acp-terminal-client «Раннер хоста встроенного агента завершает дерево» (дочерний `sleep 600`, `terminal/kill` → дерево завершено, `exitCode: null`, `signal` по правилу вывода статуса). Ссылка: spec agent-workbench-ui «Вывод команд встроенного агента», spec acp-terminal-client «Принудительное завершение terminal-процесса», design.md D4, D8.
- [ ] 4.2 Реализация 4.1: `EmbeddedTransportResolver implements TerminalRunnerSource`, адаптер `hostProcessLauncher` → `TerminalProcessIo` в `lib/app/` (`exit => process.exitCode`, D4), флаг в composition root. Раннер приложения (`bind<TerminalProcessRunner>`) не меняется. Закрывает 4.1. **Не начинать до закрытия 1.13, 1.15, 1.17, 2.8, 2.10** (блокер выше). **Условие журналирования (LOW ревью безопасности итерации 1, риск D14):** ошибка обхода дерева в `HostProcess.kill` сейчас глотается без записи. До включения флага выполнено одно из двух: влит `add-client-process-tree-termination` (единый `ProcessTree` с событием `exec.tree_walk_failed`), либо `hostProcessLauncher` получил логгер или колбэк, и при отказе снимка пишется событие `exec.tree_walk_failed` без полей (без команды, `args`, `env` и текста ошибки — D10). Иначе задача не начинается.
- [ ] 4.3 Тест ленты (виджет или интеграционный на VM со сценарным открывателем, если есть шов): обычная и фоновая команда встроенного агента дают блок «Running», фоновая — после конца хода. Ссылка: spec agent-workbench-ui «Вывод команд встроенного агента» (оба сценария).
- 4.4 Перенесена в 2.9–2.10: ревью подтвердило `args` в контексте диагностики; решение — удалить поле (design.md D10). Задача — блокер 3.2 и 4.2.
- [ ] 4.5 Ручная проверка (локальный запуск app разработчиком, не CI). Встроенный агент: обычная команда с выводом раз в секунду; `flutter run -d chrome` в фоне — вывод в строке после ответа агента, `job_output` модели работает; закрытие app завершает процессы. Результат — в описание pull request.

## 5. Документация и замер

- [ ] 5.1 `codelab-architect`: документы раздела «Документация» design.md (§10.4, §13.1, §17.9.8, `09-12-stage-7-embedded.md`, `permissions.md`). После 1.4 и 2.6.
- [ ] 5.2 `docs-writer`: `apps/codelab_desktop/doc/`, `apps/codelab_cli/doc/`, `docs/user/` — вывод команд встроенного агента; где исполняются команды и с каким окружением. Раздел выпуска — по proposal.md.
- [ ] 5.3 `codelab-architect`: записать в design.md решение Q8 по замеру 5.5.
- [ ] 5.4 `[agent]` Тест-страж: существующие фикстуры профилей `embedded-*` (`conformance:embedded`, `test-scenario --agent embedded`) проходят без правки (флаг по умолчанию `false`, D3).
- [ ] 5.5 `[agent]` Замер (Q8): фоновая задача встроенного агента с непрерывным выводом до `jobs.buffer_bytes` — задержка цикла событий UI-isolate на опросе `terminal/output`. Числа, машина и режим сборки — в design.md.
- [ ] 5.6 `codelab-architect`: завести follow-up changes и сослаться на них в design.md: живой текстовый хвост при локальном исполнении (Q4, числа Q2); реестр процессов хоста с уборкой после падения (Q6; признак владельца — там же, D9); оболочка и `cwd` по стилю хоста для команд через клиента на Windows (D13, вариант (б)).
- [ ] 5.7 `docs-writer` (шаг 2а `/implement`, до pull request; стандарт `.claude/skills/codelab-docs/SKILL.md`), продуктовая документация пакетов по diff разделов 1–2:
  - `packages/dart/codelab_embedded/doc/01-tests-recipes-troubleshooting.md` (строка таблицы «клиент не получает `fs/*` и `terminal/*`», ~332): при `execThroughClient` команды идут `terminal/*` клиента, кроме Windows и `exec_sandbox: required`; `acp.session.execution` и его `reason`; README пакета — `execThroughClient`, `EmbeddedProcessLauncher`, `hostProcessLauncher`;
  - `packages/dart/codelab_agent_acp/README.md` и `doc/` (`03-projection-and-client-requests.md`, `05-extending-and-troubleshooting.md`): `AcpServerConfig.shellThroughClient`, `requireLocalShell`, четыре правила выбора, `acp.session.execution`;
  - `packages/dart/codelab_agent_io/doc/02-environment-and-processes.md`: `startHostProcess`/`HostProcess` (окружение ENV-6, остановка ENV-5, `cwd` — путь ОС, сырой `exitCode`);
  - `packages/dart/codelab_client_io/README.md`: `IoTerminalProcessRunner(start:)`, `TerminalProcessStart`, `TerminalProcessIo`, срок `kill` (D14);
  - `packages/dart/codelab_client_acp/doc/03-agent-requests-fs-terminal.md`: раннер на соединение, `TerminalRunnerChoice`, диагностика без `args`, `terminalEvents` при раннере соединения;
  - `packages/dart/codelab_client_core/doc/03-connection.md`: `TerminalRunnerSource` и правило `EmbeddedProfile`.

  `codelab_embedded/AGENTS.md` правит `[agent]` (1.8a). После правки — `cd site && npm ci && npm run verify`, если установлен Node (6.6).

## 6. Проверки (`AGENTS.md` §21)

- [ ] 6.1 `fvm dart format --set-exit-if-changed` для изменённых файлов.
- [ ] 6.2 `fvm dart analyze` в `codelab_agent_io`, `codelab_agent_acp`, `codelab_embedded`, `codelab_client_acp`, `codelab_client_io`, `codelab_client_core`, `apps/codelab_cli`; `fvm flutter analyze` в `apps/codelab_desktop`. Изменён публичный API — ещё и зависимые пакеты.
- [ ] 6.3 Тесты изменённых пакетов (`fvm dart test`; `fvm flutter test` в desktop).
- [ ] 6.4 Melos: `conformance:agent`, `conformance:client` (раннер клиента), `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile` (`codelab_embedded`, `codelab_client_acp`, `codelab_client_core`), `guard` (новые импорты `codelab_embedded/io.dart` в composition root).
- [ ] 6.5 `openspec validate show-embedded-exec-output --strict`; если правились — `add-exec-os-write-sandbox`, `add-agent-remote-exec`, `add-client-process-tree-termination`.
- [ ] 6.6 Если изменены опубликованные документы и установлен Node — `cd site && npm ci && npm run verify`.

## 7. Ревью

- [ ] 7.1 `architecture-reviewer`: D1–D14, ADR-0002 и §5 (раннер только из моста), отказоустойчивость D3 и D6 (`TerminalRunnerChoice` без невозможных состояний), порядок блокеров 3.2/4.2, комментарии и тесты. Проверить в composition root CLI и desktop: адаптер `EmbeddedProcess` → `TerminalProcessIo` отдаёт `exit => process.exitCode` без перевода (D4); резолвер встроенного профиля реализует `TerminalRunnerSource`; `environment` и `hostPaths` у `hostProcessLauncher` взяты из того же экземпляра (значения), что передан `localEmbeddedAgentOpener`, а не вычислены второй раз.
- [ ] 7.2 `acp-safety-reviewer`: ENV-6 и ENV-5 раннера хоста, containment и §10, форма `cwd` запуска (D4), хост Windows (D13), привязка раннера к поколению, журналы (D10, 2.9–2.10), правило песочницы D12 и его задача в `add-exec-os-write-sandbox`, `execOnHost` (D2), сироты (D9), срок `kill` (D14), нагрузка (5.5). Перед включением флага (3.2, 4.2) проверить условие журналирования: влит `add-client-process-tree-termination` либо `hostProcessLauncher` пишет `exec.tree_walk_failed` без полей при отказе обхода дерева в `HostProcess.kill`.
- [ ] 7.3 `architecture-reviewer`: сценарий embedded-agent «Хост Windows — команды локально» через мост. Сейчас покрыт серверным тестом (1.12, 1.13) и проверкой одного стиля путей открывателя и сервера (`local_opener_host_paths_test.dart`). Когда появится composition root (3.2, 4.2), решить и записать в design.md D13: либо сквозной тест в `codelab_embedded/test/exec_through_client_test.dart` — открыватель с `execThroughClient: true` и `hostPaths: HostPaths.windows`, клиент с `terminal`, `exec` без `terminal/*`, лог `{exec: local, reason: host_shell_unsupported}`; у `scriptedEmbeddedAgentOpener` параметра `hostPaths` сейчас нет — добавить его как шов теста (`[agent]`, по образцу `localEmbeddedAgentOpener(hostPaths:)`) или вести тест в `test/io/` на `localEmbeddedAgentOpener`; либо зафиксировать, что серверного теста достаточно, потому что мост решения не принимает и только передаёт `hostPaths` и флаг.
