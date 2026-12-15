## Why

Change `show-terminal-output-in-tool-call` показывает живой вывод команды в строке вызова `exec`, если агент встроил в вызов терминал клиента (`{"type":"terminal","terminalId"}`). Для фоновой команды вывод виден и после завершения вызова и хода (D10 того change). Встроенный агент — профиль по умолчанию (`codelab_embedded`, `embedded-app-desktop`, `embedded-cli`) — команды исполняет сам: `AcpServerConfig.localEnv`, `terminal/*` клиенту не уходят (`codelab_embedded/lib/src/assemble.dart`; embedded-agent «Локальное исполнение и containment»; D4 `add-embedded-agent-mode`). Поэтому в desktop со встроенным агентом строка `exec` вывода не показывает — ни у обычной команды, ни у фоновой (`flutter run -d chrome`). Видны только текст результата и отдельные вызовы `job_output`.

Средствами ACP показать вывод локального процесса агента вне хода нельзя. Протокол определяет такой показ только для терминала, созданного клиентом (`10-Terminal.md`). Встроенный агент уже говорит с клиентом по ACP через `InProcessAcpLink`. Решение пользователя: встроенный агент выполняет `exec` через `terminal/*` клиента по этому каналу. Клиент тогда владеет терминалом, а готовый клиентский показ работает без новых методов ACP. Сам процесс запускает не `IoTerminalProcessRunner` с окружением приложения, а раннер хоста из моста `codelab_embedded`, построенный по правилам `LocalExecutionEnv`: минимальное окружение (ENV-6) и остановка дерева процессов (ENV-5).

Меняются наблюдаемое поведение (вывод в строке, кадры встроенного агента на проводе), принятая архитектура встроенного режима (D4 `add-embedded-agent-mode`, `agent-core-architecture` §10.4, §17.9.8) и public API (`AcpServerConfig`, `EmbeddedAgentConfig`, `io.dart` моста, раннер терминалов в kit). Поэтому нужен OpenSpec change (`AGENTS.md` §17).

## What Changes

- **Shell встроенного агента через клиента** (`codelab_agent_acp`, design.md D2, D3). Новое поле `AcpServerConfig.shellThroughClient`. Если оно задано вместе с `localEnv`, а клиент объявил `terminal: true`, env сессии составной: файлы, листинг, `realpath` и бинарные файлы — из `localEnv(cwd)`, а `exec` и фоновый `spawn` — через `terminal/*` клиента (`AcpClientExecutionEnv`, `AcpClientBackgroundEnv` итерации 3 `add-background-jobs`). Клиент без `terminal` — команды по-прежнему локально. Разрешения (`session/request_permission`), `BoundedEnv` и PERM-* не меняются.
- **Мост `codelab_embedded`** (D4, D5). `EmbeddedAgentConfig.execThroughClient` (по умолчанию `false`) включает это поле для профилей `embedded-*`. `io.dart` даёт `hostProcessLauncher(...)` — запуск процесса хоста по правилам `LocalExecutionEnv`: минимальное окружение плюс явный `env` запроса, дерево процессов при остановке. Основной барель даёт только чистый интерфейс запуска и остаётся web-безопасным. Сам запуск — в `codelab_agent_io` (`startHostProcess`), с общим кодом окружения и остановки, без копии.
- **Раннер терминалов на соединение** (`codelab_client_acp`, `codelab_client_io`, `codelab_client_core`, D6, D7). Раннер `terminal/*` выбирается при `connect` вместе с транспортом. Резолвер профиля МОЖЕТ дать свой раннер; встроенный профиль без раннера из моста объявляет `terminal: false`, и агент тогда исполняет команды сам. Так подмена раннера на `IoTerminalProcessRunner` с окружением приложения невозможна. `IoTerminalProcessRunner` получает внедряемый запуск процесса, поэтому буфер, `outputByteLimit`, `outputTail`, `changes` и `kill` остаются в одной реализации.
- **Composition root desktop и CLI** (D8). Встроенный режим открывается с `execThroughClient: true`, а резолвер встроенного профиля отдаёт раннер поверх `hostProcessLauncher`.
- **Показ** — без нового кода: обычный и фоновый `exec` встроенного агента получают блоки терминала, и строка вызова показывает «Running», «Exited with code N» и вывод после конца хода (change `show-terminal-output-in-tool-call`, D9, D10). `job_output` и `job_kill` работают через зеркало `terminal/output` итерации 3.
- **Обязательная песочница** (D12). `AcpServerConfig.requireLocalShell(cwd)`: при `permissions.exec_sandbox: required` встроенный агент исполняет команды локально с песочницей, при `auto` — через клиента. Пока песочница не влита, функция не задаётся.
- **Наблюдаемость** (D10). `acp.session.execution {session_id, exec: local | client, reason?}` при сборке сессии сервера, если включён `shellThroughClient`. Команды и вывод в журнал не попадают. Диагностика клиента о запуске `terminal/create` больше не содержит `args` (там текст команды модели).
- **Ревью итерации 1** (D2, D4, D6, D9, D13, D14). Хост Windows исполняет команды встроенного агента локально (`reason: host_shell_unsupported`), как до change. Процесс хоста отдаёт сырой код выхода, а толкует его одно правило клиента. Выбор раннера соединения — одно значение `TerminalRunnerChoice` вместо пары «раннер + флаг». `exec` с `cwd` в каталоге навыка при исполнении через клиента отклоняется с подсказкой. Срок `kill` раннера хоста уточнён в контракте.

### Для раздела выпуска `CHANGELOG.md`

- Со встроенным агентом строка команды показывает её вывод по мере появления и код выхода. Фоновые команды (dev-сервер, `flutter run`) показывают живой вывод и после ответа агента. Команды по-прежнему запускаются с минимальным окружением и ограничены папкой проекта.

## Не входит

- **ACP.** Новых методов, полей, состояний и semantics нет. Агент зовёт `terminal/*`, только если клиент объявил `terminal` (`10-Terminal.md`, «Checking Support»). То, как клиент запускает процесс, — деталь реализации клиента.
- **Расширение `_codelab/jobs/*`** (`agent-core-architecture` §17.9.11, change `add-subagent-board`). Остаётся альтернативой (design.md D1) и частью будущей доски задач.
- **Живой текстовый вывод при локальном исполнении** (накопленный хвост в `tool_call_update`, `ToolCallView.liveOutput`; прежние D2–D5 этого change). Встроенному агенту больше не нужен. Нужен `codelab-agent serve --local-exec` и сторонним агентам; follow-up — отдельный малый change (design.md Q4).
- **Реализация песочницы записи ОС** (change `add-exec-os-write-sandbox`). Этот change задаёт только правило выбора: при `permissions.exec_sandbox: required` встроенный агент исполняет `exec` локально, при `auto` — через терминал клиента (design.md D12).
- **Восстановление процессов-сирот после сбоя приложения** для задач через терминал клиента — follow-up change (реестр процессов хоста, design.md Q6).
- **`codelab-agent serve --local-exec`** не меняется: там агент на другой машине.
- **Web.** На web раннера нет, клиент `terminal` не объявляет, и встроенный агент без shell, как сейчас.
- **Windows.** Команды встроенного агента на хосте Windows остаются локальными (`cmd /d /s /c`), вывод — текстом результата. Оболочка и `cwd` по стилю хоста для команд через клиента — follow-up change (design.md D13).
- **Признак владельца процессов раннера хоста** (`ownerPid`) не переносится; уборка после сбоя — follow-up Q6 (design.md D9).
- **`codelab_ui`, ARB, сайт** — без изменений.
