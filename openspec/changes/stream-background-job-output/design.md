## Context

### Как устроено сейчас

Сверено с веткой `feature/add-background-jobs-terminal` (коммит `15d2327e`, итерация 3 `add-background-jobs` реализована, но не влита) и с `develop` (`f257739c`, итерации 1–2 влиты).

- **Порт ядра.** `BackgroundShell.spawn` → `BackgroundProcess` с `kind` (`local | terminal`), `pid`, `terminalId`, `chunks`, `exited`, `snapshot()`, `kill()`, `release()` (`codelab_agent_core/lib/src/env/background_shell.dart`). Ядро решает о фоновом режиме один раз при открытии сессии по `baseEnv is BackgroundShell` (design.md `add-background-jobs`, D3, D12).
- **`JobManager`.** Он владеет обоими видами задач и выбирает путь по `process.kind`:
  - `local` — вывод потоком `chunks`, выход из `exited`, остановка `_stop` (дерево процессов, удержание слота при сбое `kill()`, D4);
  - `terminal` — `TerminalMirror`: опрос `snapshot()` (`terminal/output`) по таймеру `pollInterval`, якорь, внеочередной опрос перед `read` и `kill(model)`, остановка `_stopTerminal` (`kill → финальный snapshot → release` в одном `killTimeout`, D15.3). `exited` терминального процесса несёт только `ExecExit.lost()` (D15.2).
  - Позиции вывода — байты UTF-8 исходного потока, кольцо `jobs.buffer_bytes` (D7 `add-background-jobs`). Наружу ядра `JobManager` не виден: его держит сессия (`agent_runtime.dart`, создание при открытии) и отдаёт только инструментам через `ToolServices.jobs`. `JobKillReason` в коде — `model`, `sessionClose`, `timeout`; `user` и текст `The background command was stopped by the user.` есть только в целевой архитектуре (§17.9.2.2, §17.9.6).
- **Встроенный агент.** `assembleEmbeddedAgent` (`codelab_embedded/lib/src/assemble.dart`) передаёт `AcpServerConfig.localEnv` для `embedded-*`. В ветке `localEnv` `AcpAgentServer._wire` ставит env сессии `localEnv(cwd)` целиком: `fs/*` и `terminal/*` не уходят (embedded-agent «Локальное исполнение и containment»), `execOnHost: true`. Фоновые задачи — `kind: local`.
- **`serve` без `--local-exec`.** При `terminal: true` env — `AcpClientBackgroundEnv` (`codelab_agent_acp/lib/src/acp_client_env.dart`), иначе `AcpClientExecutionEnv` и лог `acp.session.background_off`. Флага `--local-exec` в бинаре ещё нет (change `add-agent-remote-exec`).
- **Мост сессии.** `SessionBridge` держит один `sink` соединения на сессию; `detach` при `detachGrace` = 0 отменяет ход, `reattach` при `session/load` другого соединения переносит сессию на него (`session_bridge.dart`). Фоновый вызов мост узнаёт по `JobStarted` (D15.5 `add-background-jobs`).
- **Расширения CodeLab.** Согласуются в `initialize` через `_meta.codelab` capability-объектов (`15-Extensibility.md`, «Advertising Custom Capabilities»):
  - клиент объявляет `clientCapabilities._meta.codelab` (`codelab_client_acp/lib/src/domain/codelab_extensions.dart`: `tasks`, `subagents`, `subagentToolCalls`, `usage`, `sessionActions`);
  - агент отвечает `agentCapabilities._meta.codelab`; `sessionActions` — только если его объявил клиент (`agent_server.dart`, `sessionActionsConsent`);
  - методы — `_codelab/*` (`_codelab/session/usage`, `_codelab/session/usage/ledger`, `_codelab/session/rename|archive|delete`);
  - номер `seq` для идемпотентности уже есть у `_codelab/session/usage` (`docs/architecture/streaming.md` §10).
  - Модели `CreateTerminalRequest` и `CreateTerminalResponse` в `codelab_acp_protocol` уже несут `_meta` (`lib/src/acp/terminal.dart`), `ToolCallUpdate` — тоже.
- **Резерв доски.** `_codelab/jobs/update|list|output|kill`, capability `jobs`/`jobBoard` и `_meta.codelab.job` зарезервированы за `add-subagent-board` (§13.12, §17.9.11, `12-3-desktop-display.md` A15 п. 3: «Kill» — `_codelab/jobs/kill`, хвост — `_codelab/jobs/output`). Папки change ещё нет.
- **Терминал клиента** (`IoTerminalProcessRunner`, `codelab_client_io`; порт — `codelab_client_acp/lib/src/domain/terminal_access.dart`):
  - копит вывод в буфер и на каждый `terminal/output` отдаёт его целиком (`utf8.decode` всего буфера до `outputByteLimit`);
  - `kill`, `release`, disconnect и `dispose` сигналят только самому процессу (Q2 change `add-client-process-shutdown-on-exit`);
  - процесс получает всё окружение клиента (REV-29, issue #506; исправляет `add-os-sandbox-decision`);
  - containment `cwd` лексический.
- **UI клиента.** Блок `{"type":"terminal","terminalId"}` в `tool_call` клиент в `develop` **не показывает** живым терминалом: `ToolCallTerminal` разбирается только инспектором (`codelab_client_core/lib/src/inspector/inspector_projection.dart`) и политикой риска. Живого вывода фоновой команды в UI нет ни у встроенного агента, ни у внешнего.
- **Change `show-terminal-output-in-tool-call` (STO, PR #628, ветка `feature/show-terminal-output-in-tool-call`, сверено 2026-12-14 по `git show`).** Показывает живой вывод терминала клиента в строке вызова: снимок `TerminalOutput` в `AcpSession.terminals` (хвост ≤ 65 536 символов, `truncated`, `running | exited`, `released`, привязка к вызову только по живому кадру), порт `TerminalProcessHandle.changes` и `outputTail`, хранение вывода в `IoTerminalProcessRunner` кусками, склейка публикаций 100 мс на сессию, `ToolCallView.terminals` (`TerminalOutputView.available | unavailable`), очистка `terminalDisplayText` (требование acp-client-kit «Очистка текста терминала»: ESC-последовательности, `\r` с посимвольной перезаписью, `\b`, C0/C1/DEL, bidi U+202A–U+202E и U+2066–U+2069), блок `CodeLabToolCallTerminal` в `CodeLabToolCallRow` (`codelab_ui`) с заголовками «Running», «Exited with code N», «Terminated by SIGNAL», «Output unavailable», «Earlier output omitted». Агентскую сторону STO не меняет. Решение пользователя 2026-12-14 (Q16): STO вливается первым, этот change перебазируется на него.
- **Change `show-embedded-exec-output` (SEEO, документы в той же ветке, коммит `8bc442b3`; кода ещё нет).** Встроенный агент с `EmbeddedAgentConfig.execThroughClient: true` и клиентом, объявившим `terminal`, исполняет `exec` (обычный и фоновый) через `terminal/*` клиента по `InProcessAcpLink`: составной env `ClientShellOverlayEnv` (файлы — `localEnv`, shell — `AcpClientBackgroundEnv`), задачи `kind: terminal`, зеркало и опрос итерации 3; процесс запускает раннер хоста из моста (`hostProcessLauncher`, ENV-6, ENV-5), раннер терминалов выбирается на соединение (`TerminalRunnerSource`). Локально встроенный агент исполняет, если `execThroughClient: false` (сценарный открыватель `test-scenario`), клиент не объявил `terminal` или `permissions.exec_sandbox: required` (SEEO D12). Composition root desktop и CLI включают `execThroughClient`. Решение пользователя 2026-12-14 (Q15): SEEO остаётся, прежнее решение этого change Q8 снимается.
- **Маскирование.** `SecretRedactor` (`codelab_client_acp/lib/src/domain/secret_redaction.dart`) уже маскирует текст строк вызовов (`ToolRowFormatter`) и кадры инспектора. Терминал пользователя (`integrated-terminal`) показывает вывод как есть с предупреждением. Вывод инструментов на проводе не маскируется (R8-1 `add-background-jobs`, D9).
- **`LocalExecutionEnv`** (`codelab_agent_io`): окружение по allowlist ENV-6, остановка дерева через `ps` по абсолютным путям, `pid` для восстановления сирот (D13), `stdin` фонового процесса закрыт.
- **UI-isolate.** Встроенный агент работает в isolate приложения (решение 7.8). `InProcessAcpLink` копирует дерево JSON каждого сообщения.
- **ACP.** В `10-Terminal.md` нет уведомлений клиента о выводе терминала; `CreateTerminalResponse` несёт только `terminalId`. Способа, которым агент показывает клиенту вывод процесса **на своей машине**, ACP не даёт, кроме текста `tool_call_update` (`08-Tool Calls.md`).

### Запрос

Первая редакция change описывала вариант В: фон встроенного агента через `terminal/*` клиента с опросом `terminal/output`. 2026-12-12 пользователь выбрал вариант Г: единый путь через `terminal/*`, расширение потока клиент → агент, опрос в запасе (решения Q1–Q7 ниже).

**2026-12-13 пользователь уточнил потребности** (решение пользователя):
1. Видеть вывод фонового `exec` в UI клиента у встроенного агента.
2. Видеть вывод в UI, когда агент удалённый (`serve --ws` или `--stdio`) с `--local-exec` и процесс идёт на машине агента: клиент `terminal/*` там создать не может.

Одного `terminal/*` для этого недостаточно. Change получает вторую модель владения — **модель B: процесс у агента, вывод стримится клиенту**, а модель A (терминал клиента) остаётся для внешних агентов без `--local-exec`. B заменяла прежнюю итерацию 2 варианта Г (встроенный агент на терминал клиента; D16, решение пользователя 2026-12-13, Q8).

**2026-12-14 пользователь пересмотрел решение по сверке с STO и SEEO** (решения Q15–Q18):
1. SEEO остаётся: встроенный агент при `execThroughClient` и `terminal` клиента идёт через `terminal/*` клиента (модель A, `kind: terminal`). Решение Q8 «встроенный агент только локально» снимается. Модель B остаётся там, где процесс у агента: `serve --local-exec` (по `--ws` и `--stdio`) и встроенный агент, исполняющий локально (без `execThroughClient`, клиент без `terminal`, обязательная песочница).
2. STO вливается первым; показ вывода `kind: terminal` и «голого» блока `terminal` — его (`ToolCallView.terminals`, `CodeLabToolCallTerminal`). Свой источник «терминал клиента» в представлении этого change не нужен: от модели A остаётся только действие остановки.
3. Вывод модели B показывается через `ToolCallView` рядом с `terminals`, той же карточкой `codelab_ui`; хранение — в `ClientWorkspace`.
4. Очистка текста — единое правило STO с сохранением потокового состояния; маскирования нет (Q13).

Два механизма после этого не дублируют друг друга: процесс у клиента — терминал ACP и показ STO (с потоком `terminalEvents` для агента), процесс у агента — расширение `background`; общие у них только остановка пользователем (`_codelab/background/kill`) и карточка в UI.

## Goals / Non-Goals

**Goals**
- Пользователь видит живой вывод фоновой команды в UI клиента CodeLab при любом месте исполнения процесса: на машине клиента (модель A — показ STO) и на машине агента (модель B — этот change; `serve --local-exec`, встроенный агент с локальным исполнением).
- Пользователь может остановить фоновую команду из UI в обеих моделях; модель узнаёт об этом уведомлением.
- Модель A: вывод и выход терминала клиента приходят агенту сразу, без опроса и без передачи всего буфера (итерация 2) — у `serve` без `--local-exec` и у встроенного агента через терминал клиента (SEEO).
- Состояние корректно при дублях, повторах, поздних событиях и переподключении на обеих сторонах (`AGENTS.md` §9).
- Восстановление сирот задач `kind: local` после сбоя сохраняется (D13 `add-background-jobs`); сироты `kind: terminal` встроенного агента — SEEO D9, Q6.
- Чужой клиент без расширений получает прежнее поведение: внешний режим итерации 3, вывод — через `job_output` модели.
- Методы и поля самого ACP не меняются (`AGENTS.md` §3.4); `docs/protocols/acp/` не меняется.

**Non-Goals**
- Интерактивный терминал (PTY, ввод, resize) для фоновых команд ни в модели A, ни в модели B.
- Перенос файлов, листинга и поиска встроенного агента на клиента (D1, вариант Д).
- Перенос `exec` встроенного агента на терминал клиента, раннер хоста, выбор раннера на соединение, правило песочницы — делает SEEO (D16); этот change их не повторяет.
- Показ блока `terminal` в строке вызова, снимки терминалов, порт `changes`/`outputTail`, очистка текста — делает STO; этот change их переиспользует (D17, D20).
- Удаление опроса итерации 3: он нужен чужим клиентам.
- Окружение `terminal/create` (П2) и остановка дерева у клиента (П3, change `add-client-process-tree-termination`) — отдельные changes, этот change их не ждёт (D16); у встроенного агента их закрывает раннер хоста SEEO.
- Доска задач `_codelab/jobs/*`, `/tasks`, drain `codelab -p` (`add-subagent-board`); согласование с ней — D19.
- Показ вывода фоновых задач во вкладке панели Terminal или на доске: место показа — строка (карточка) вызова `exec` (решение пользователя 2026-12-13, Q9), та же, что у STO (Q17).
- Вывод фоновых команд в CLI (`apps/codelab_cli`): CLI не объявляет `background` (решение пользователя 2026-12-13, Q10).
- Переключатель стороны исполнения фона на сессию или на профиль подключения: сторону задаёт флаг `--local-exec` при запуске агента (D12).

## Decisions

### D1. Варианты и решение

Решение пользователя (Q1, 2026-12-12) — вариант Г. **Пересмотрено 2026-12-13, решение пользователя:** к Г добавлена модель B (D13), а прежняя итерация 2 варианта Г снята (D16, Q8). **Пересмотрено 2026-12-14, решение пользователя (Q15):** встроенный агент на терминал клиента всё-таки переносится — но change SEEO, а не этим change; таблица ниже теперь описывает выбор для встроенного агента **при локальном исполнении** (сценарный открыватель, клиент без `terminal`, обязательная песочница), а в desktop и CLI по умолчанию встроенный агент идёт моделью A по SEEO. Б, В и Д ниже — рассмотренные и отвергнутые альтернативы.

- **(Б) Оставить как есть.** Встроенный агент запускает фон локально, `serve` — через терминал клиента с опросом. Отвергнуто: нет живого вывода в UI, внешний режим с задержкой опроса.
- **(В) `terminal/*` и опрос** (первая редакция). Встроенный агент переходит на терминал клиента и опрос `terminal/output`. Отвергнуто: доминирован Г.
- **(Г) `terminal/*` и расширение потока клиент → агент с опросом в запасе** — принято для модели A (итерация 2 этого change, D4–D6).
- **(Г+B) Г для модели A и поток вывода агент → клиент для модели B** — принято 2026-12-13, этот документ.
- **(Д) Всё исполнение встроенного агента через клиента.** Отвергнуто: повторяет отклонённую альтернативу (а) D4 `add-embedded-agent-mode`, ломает `exec` в каталоге навыка (D17 `add-agent-skills`), отдаёт будущую песочницу записи клиенту.

**Сравнение для встроенного агента** (порядок критериев — `AGENTS.md` §2). Столбец «прежняя итерация 2 Г» — снятое решение, «B» — новое:

| Критерий | Б | прежняя итерация 2 Г | B (D13–D16) |
|---|---|---|---|
| 1. Окружение процесса | allowlist ENV-6 | окружение клиента до П2 | allowlist ENV-6 |
| 1. Песочница записи | применима | неприменима (Q6) | применима |
| 1. Containment `cwd` | `BoundedEnv` | `BoundedEnv`, корень, клиент | `BoundedEnv` |
| 2. ACP | без `terminal/*` | методы ACP и `_codelab/terminal/*` | `_codelab/background/*` и `_meta` по `15-Extensibility.md` |
| 4. JOB-3 (дерево процессов) | да | только корень до П3 | да |
| 4. Сирота после сбоя app | завершается | завершается (`pid` из расширения) | завершается (как сейчас) |
| 7. Живой вывод в UI | нет | да (после работы `[desktop]`) | да (после работы `[desktop]`) |
| 7. Вывод в UI при `serve --local-exec` | нет | нет | да |
| 7. Остановка из UI | нет | нет | да (D14) |
| 8. Нагрузка UI-isolate | — | приращение | приращение (≤ 64 КиБ на 50 мс на задачу) |
| 9. Режимы фона встроенного агента | 1 | 2 (терминал клиента, локальный) | 1 (локальный) |
| 9. Ворота | — | П2, П3, Q6 | нет |

**Решение: Г+B, поверх STO и вместе с SEEO.** Порядок работ (решения пользователя 2026-12-13, Q12, и 2026-12-14, Q16):
1. **Итерация 1 — модель B: вывод процесса агента в UI и остановка из UI** (`background`, D13–D15, D17, D21). Процесс у агента: `serve --local-exec`, встроенный агент с локальным исполнением. Для модели A (`serve` без `--local-exec`, встроенный агент по SEEO) итерация 1 даёт только остановку из UI: вывод показывает STO. Ветка перебазируется на STO после его merge (П4).
2. **Итерация 2 — модель A: поток терминала клиента** (`terminalEvents`, D4–D6). Убирает опрос `terminal/output` у `serve` без `--local-exec` и у встроенного агента по SEEO: задержку до `jobs.poll_interval` и сериализацию до `jobs.buffer_bytes` JSON на каждом опросе (у встроенного агента — в UI-isolate, вопрос Q8 SEEO). Нужна агенту, а не UI: UI модели A — показ STO. Может быть отложена без влияния на итерацию 1 (Q12; приоритет — открытый вопрос Q20).

Итерации независимы: B не использует `terminalEvents`, и наоборот.

Принятая цена:
- два расширения в разных направлениях: `terminalEvents` (клиент → агент) и `background` (агент → клиент);
- третий способ получения вывода в `JobManager` (опрос остаётся ради чужих клиентов);
- новый публичный доступ хоста к задачам сессии в ядре (D15);
- второе представление в `ToolCallView` рядом с `terminals` STO (D17) и кнопка остановки в строке вызова (D21).

### D2. Где идёт фоновый процесс

**Пересмотрено 2026-12-13, решение пользователя.** Прежний «единый путь через `terminal/*` для встроенного агента и `serve`» заменён двумя моделями (D13). **Пересмотрено 2026-12-14 (Q15):** через `terminal/*` клиента фон идёт у `serve` без `--local-exec` с клиентом, объявившим `terminal`, и у встроенного агента по SEEO (`execThroughClient`, `terminal` клиента, песочница не обязательна). Выбор env делает сервер при открытии сессии (`add-background-jobs` D15.1, SEEO D2); этот change его не меняет.

- Управление процессом модели A — только методы ACP:
  - `terminal/create` (`command` оболочки, `args: ["-c", <команда>]`, `cwd`, `env`, `outputByteLimit = jobs.buffer_bytes`);
  - `terminal/kill`;
  - `terminal/release` ровно один раз (JOB-8);
  - `terminal/wait_for_exit` для фона не вызывается.
- Клиент модели A запускает процесс (у встроенного агента — раннером хоста SEEO D4), держит containment `cwd`. Блок `{"type":"terminal","terminalId"}` — первым в финальном `tool_call_update` вызова, давшего `JobStarted` (D15.5 `add-background-jobs`); показ — STO.
- `serve --local-exec` и встроенный агент с локальным исполнением запускают фон в `localEnv` (`kind: local`). Вывод в UI — модель B.
- Чем агент получает вывод терминала клиента — потоком (D4) или опросом (D5) — решает согласование `terminalEvents`.

### D3. Env сессии встроенного агента — по SEEO

**Пересмотрено 2026-12-13:** поле `AcpServerConfig.backgroundViaClientTerminal`, обёртка env `_LocalEnvWithClientBackground`, проверка `cwd` вне корня до `terminal/create` и лог `acp.session.background_local` сняты вместе с прежней итерацией 2 (D16). **Пересмотрено 2026-12-14, решение пользователя (Q15):** ту же задачу решает SEEO — `AcpServerConfig.shellThroughClient`, `ClientShellOverlayEnv`, `requireLocalShell`, лог `acp.session.execution` (SEEO D2, D3, D12). Этот change env сессии не выбирает и полей `AcpServerConfig` не добавляет; модель определяется `kind` задачи, которую дал выбранный env:

| Env сессии встроенного агента (SEEO) | `kind` фоновой задачи | Модель | Вывод в UI | Остановка из UI |
|---|---|---|---|---|
| `ClientShellOverlayEnv` (`execThroughClient`, клиент объявил `terminal`, песочница не обязательна) | `terminal` | A | STO по блоку `terminal` | `_codelab/background/kill`, если согласован `background` |
| `localEnv(cwd)` (`execThroughClient: false`, клиент без `terminal`, `requireLocalShell` → `true`) | `local` | B | `_codelab/background/*`, если согласован `background` | то же |

- `serve --local-exec` — `localEnv(cwd)` без `shellThroughClient` (`add-agent-remote-exec`): модель B.
- Регрессионный тест «под `localEnv` без `shellThroughClient` ни одного `terminal/*` даже при согласованном `terminalEvents`» остаётся (задача 2.10a, D12). С `shellThroughClient` и `terminal` — наоборот, `terminal/*` ожидаемы, и `terminalEvents` к ним применяется (задача 2.10c).
- До merge SEEO в коде есть только вторая строка таблицы; требования этого change, которые ссылаются на `execThroughClient`, проверяются после него (П5).

Прежние альтернативы (поле ядра `SessionHostPorts.background`, выбор по `localEnv && terminal`, общая обёртка в ядре) теряют предмет.

### D4. Расширение `terminalEvents` (модель A): поток вывода и выхода от клиента

По `15-Extensibility.md`: имена с `_`, данные — в `_meta` типов ACP, поддержка объявляется в `_meta` capability-объектов, неизвестное уведомление получатель игнорирует. Методы ACP не меняются, корневых полей нет.

**Согласование** — по образцу `sessionActions`:
- клиент CodeLab объявляет `clientCapabilities._meta.codelab.terminalEvents: {"version": 1}`, только если поддерживает поток. Объявление требует и `clientCapabilities.terminal: true`;
- агент отвечает `agentCapabilities._meta.codelab.terminalEvents: {"version": 1}`, только если ключ объявил клиент. Версия — целое JSON-число `1` (правило D9 change `add-subagents-and-tasks`: не `1.0`, не `"1"`);
- согласованным расширение считается, только если ключ есть у обеих сторон. Иначе работает запасной путь (D5).

**Подписка на терминал.** Поток идёт не для всех терминалов соединения, а только для запрошенных. Обычный `exec` через терминал клиента ждёт `terminal/wait_for_exit` и в потоке не нуждается.
- Агент кладёт в `terminal/create` фоновой задачи `_meta.codelab.terminalEvents: {"stream": "<id>"}`. `stream` — строка, которую агент выдаёт (`IdGenerator`, PKG-6) и регистрирует **до** отправки запроса. Почему не `terminalId`: уведомление может обработаться раньше, чем продолжение `await` ответа `terminal/create` запишет `terminalId`. Ключ, известный заранее, убирает эту гонку.
- **`pid` в ответе `terminal/create` — убран, решение пользователя 2026-12-13 (Q11).** Единственным потребителем `pid` клиента было восстановление сирот встроенного агента на терминале клиента (прежний D7). С модели B встроенный агент держит процесс сам, а `pid` внешнего клиента в пробу не идёт (решение Q4). Поэтому версия 1 `pid` не несёт: ответ `terminal/create` не меняется. Добавить его позже можно необязательным полем без смены `version`.

**Уведомления клиент → агент** (Custom Notifications, без `id`):

```json
{"jsonrpc":"2.0","method":"_codelab/terminal/output",
 "params":{"sessionId":"…","terminalId":"…","stream":"…","offset":0,"text":"…"}}
{"jsonrpc":"2.0","method":"_codelab/terminal/exit",
 "params":{"sessionId":"…","terminalId":"…","stream":"…","outputBytes":1234,
           "exitStatus":{"exitCode":0,"signal":null}}}
```

- `offset` — смещение начала `text` в байтах UTF-8 всего вывода процесса (stdout и stderr в порядке поступления, как в буфере терминала), с 0, до усечения `outputByteLimit`. `text` содержит только целые символы: незавершённая последовательность UTF-8 переносится в следующее уведомление.
- `exitStatus` — тип ACP `TerminalExitStatus` (`17-Schema.md`) без изменений.
- `outputBytes` — полный объём вывода. Клиент шлёт `exit` после того, как дочитал вывод: правило «вывод дочитывается после кода выхода, не дольше 2 с» `IoTerminalProcessRunner` и после последнего `output` этого терминала.
- Клиент объединяет вывод одного терминала: не чаще одного `output` в 50 мс и не больше 64 КиБ `text` на уведомление. Так поток dev-сервера не превращается в тысячи сообщений.
- **Источник отправки — порт STO, без второго буфера** (пересмотрено 2026-12-14, Q16). Отправитель в `AcpClientApplication` подписан на `TerminalProcessHandle.changes` (сигнал STO) и держит только курсор `sent`; текст читает новым методом порта `outputSince(offset, maxBytes)` → `({int from, String text, int total})`: целые символы буфера адаптера с байтовой позиции `offset` (не раньше начала буфера), не больше `maxBytes` байт, `total` — полный объём вывода. Адаптер STO уже хранит вывод кусками (`outputTail` за O(`maxBytes`)); `outputSince` читает из той же структуры за O(`maxBytes`) и держит абсолютную позицию начала буфера. Это тот же приём, что у отправителя агента (D14: курсор, сигнал без данных, срез из кольца).
- **Пропуск при вытеснении буфера.** Если буфер `outputByteLimit` (у фоновой задачи агент ставит его равным `jobs.buffer_bytes`) вытеснил позицию `sent`, срез начинается с начала буфера: `offset` следующего `output` больше `sent`, агент добавляет строку о потере (ниже). Прежнее правило «клиент не отбрасывает вывод потока» снимается: оно требовало второй, неограниченной очереди рядом с буфером STO; вытеснение наступает, только если клиент отстал больше чем на `jobs.buffer_bytes`, — тот же предел, что у кольца агента.
- Поток терминала кончается после `exit` или `terminal/release` (что раньше), а также при разрыве соединения. После этого уведомлений по `stream` нет.
- Снимок STO для показа и поток для агента читают один handle независимо и друг другу не мешают (как `terminal/output` и снимок, D10 STO).

**Приём у агента (идемпотентность, `AGENTS.md` §9):**
- Реестр потоков — у `ClientRequests` соединения: `stream → процесс`. Он очищается при `disconnected`. Уведомление с неизвестным `stream`, чужим `sessionId`, `terminalId`, не совпавшим с ответом `terminal/create`, или неверной формы игнорируется. Лог `acp.terminal.event_dropped` (debug, `reason`, без текста).
- Процесс хранит `received` — сколько байт уже принято:
  - `offset + bytes(text) <= received` — дубль или повтор, отбрасывается;
  - `offset < received` — перекрытие, принимается только хвост после `received`;
  - `offset > received` — пропуск: буфер терминала клиента вытеснил ещё не отправленный вывод (выше) или клиент ошибся. В поток задачи идёт строка `[Note: some output was dropped by the client terminal before this point.]`. Это тот же текст, что у `TerminalMirror`; константа ядра экспортируется из бареля, текст для модели живёт в ядре (D15.2 (в) `add-background-jobs`). Лог `acp.terminal.stream_gap` (warning, без текста), затем приём продолжается.
- `exit` применяется один раз: повтор игнорируется. Если `outputBytes > received`, перед выходом добавляется та же строка о потере. Поздний `output` после `exit` отбрасывается.
- Вывод и выход после терминального состояния задачи отбрасывает `JobManager` (D4 `add-background-jobs`, «чанки после терминального состояния»).
- Размер: `text` больше 64 КиБ или `offset` не целое ≥ 0 — уведомление неверной формы, игнорируется. Данные клиента — недоверенный ввод. Агенту они дают только вывод своего терминала и выход, ничего больше.

**Переподключение.** Терминал и его поток принадлежат соединению, которое его создало (D15 `add-background-jobs`). При разрыве клиент завершает терминалы, а реестр потоков соединения очищается. Задача переходит в `lost` (`exited` → `ExecExit.lost()`). Новое соединение потоки не наследует и не возобновляет. Двойной подписки нет по построению: `stream` уникален на `terminal/create`, а повторного `create` для живой задачи не бывает.

**Почему смещение в байтах, а не номер сообщения.** Байтовая позиция совпадает с моделью позиций `JobManager` (D7 `add-background-jobs`: байты UTF-8 исходного потока). Она даёт и проверку дублей, и проверку перекрытия при объединении сообщений. Номер `seq` (как у `usage`) различал бы сообщения, но не их содержимое: у снимков `usage` каждое сообщение — полное состояние, а здесь — приращение.

**Время старта процесса.** Решение Q7: `startedAt` в расширение не добавляется.

**Имя.** Методы `_codelab/terminal/output` и `_codelab/terminal/exit`, ключ `terminalEvents` (решение Q5). Резерв пространства `_codelab/terminal/*` (направление клиент → агент) записан в §13.12 (задача 0.3). `_codelab/jobs/*` и `_meta.codelab.job` — за `add-subagent-board`.

**Альтернативы.**
- (а) Уведомление `_codelab/terminal/started` с `pid`. Отвергнуто; `pid` в версии 1 не передаётся вовсе (выше).
- (б) Поток для всех терминалов соединения. Отвергнуто: обычный `exec` получал бы лишние сообщения.
- (в) Номер `seq` вместо `offset`. Отвергнуто выше.
- (г) `_meta` в `session/update` вместо своего метода. Отвергнуто: `session/update` — направление агент → клиент.
- (д) Запрос с ответом вместо уведомления (обратное давление). Отвергнуто: клиент ждал бы агента на каждом куске вывода.
- (е) Поток байт порта `TerminalProcessHandle` (прежняя редакция D4) и своя очередь отправителя без потерь. Отвергнуто 2026-12-14: после STO у порта уже есть сигнал `changes` и хранение кусками; второй поток данных рядом с ним — второй источник правды о выводе (альтернатива (б) D3 STO), а очередь без предела нарушает `streaming.md` §12.

### D5. Запасной путь модели A: опрос итерации 3

Если `terminalEvents` не согласован (чужой клиент, клиент CodeLab до этого change), фоновые задачи внешнего режима работают ровно как в итерации 3:
- `TerminalMirror`, опрос `terminal/output` раз в `jobs.poll_interval`, внеочередной опрос перед `job_output` с `id` и перед `job_kill`;
- якорь, заметки, `job.output_gap`;
- остановка `kill → финальный output → release` (D15–D15.6 `add-background-jobs`).

Встроенный агент по SEEO использует этот путь, пока `terminalEvents` не согласован (до итерации 2 — всегда): зеркало опрашивает `terminal/output` раз в `jobs.poll_interval` в UI-isolate (риск и замер — SEEO Q8, задача 5.5). Итерация 2 снимает опрос и у него.

### D6. Порт `BackgroundProcess` и `JobManager`: источник данных

Порт тот же, кроме одного признака. Он нужен `JobManager`, чтобы выбрать источник вывода не по `kind` (где исполняется), а по тому, как приходят данные:

```dart
enum BackgroundOutputSource { stream, poll }
abstract interface class BackgroundProcess {
  BackgroundEnvKind get kind;              // local | terminal — где исполняется; журнал, текст уведомления
  BackgroundOutputSource get outputSource; // новое: stream | poll
  // pid, terminalId, chunks, exited, snapshot(), kill(), release() — как в D3/D15.2 add-background-jobs
}
```

| | `local` | `terminal`, `stream` (расширение) | `terminal`, `poll` (запасной путь) |
|---|---|---|---|
| `outputSource` | `stream` | `stream` | `poll` |
| `pid` | pid процесса | `null` (пересмотр 2026-12-13, D4) | `null` |
| `chunks` | чанки пайпов | `text` принятых `_codelab/terminal/output` после проверки `offset`; закрывается перед завершением `exited` | пустой поток |
| `exited` | код или сигнал | `exitStatus` из `_codelab/terminal/exit` после последнего `output`; `ExecExit.lost()` при разрыве | только `ExecExit.lost()` |
| `snapshot()` | не вызывается | не вызывается менеджером; `terminal/output` по-прежнему доступен | `terminal/output` |
| `kill()` | дерево | `terminal/kill` | `terminal/kill` |
| `release()` | отписка | `terminal/release` ровно один раз | то же |

**Как это выражает `JobManager`.**
- `outputSource == stream` — путь локальной задачи: подписка на `chunks`, выход из `exited`, сброс остатка до финального перехода. Таймера опроса и `TerminalMirror` нет. Клиент шлёт `exit` после последнего `output`, процесс закрывает `chunks` раньше, чем завершает `exited`, а менеджер, как у локальной задачи, дочитывает `chunks` до конца.
- **Дочитывание `chunks`** (уточнено исправлениями ревью итерации 1; действует уже для `local`). Закрытие потока может прийти на несколько ходов цикла событий позже `exited` (процесс-обёртка, `BackgroundProcess` итерации 2), поэтому «один ход цикла событий» прежней реализации хвост терял. Менеджер ждёт закрытия `chunks` (`onDone` подписки), но не дольше `killTimeout` по `Clock` (PKG-6): молчащий незакрытый поток не держит `kill` и `closeAll`. Если `kill()` бросил или не уложился в `killTimeout`, процесс может быть жив, и хвост не ждётся вовсе. Только после этого приёмник закрывается (`finish`), а `exit` потока уходит клиенту с полным выводом; чанк после закрытия не приходит (`AGENTS.md` §9).
- `outputSource == poll` — путь итерации 3 без изменений.
- **Остановка** зависит от `kind`, а не от источника:
  - `local` — `_stop` (D4);
  - `terminal` — один срок `killTimeout` на `terminal/kill`, ожидание итога и ожидание ответа `terminal/release`; `terminal/release` уходит ровно один раз; слот освобождается после `release` (D15.3).
  - Ожидание итога при `stream` — завершение `exited` (уведомление `exit`) в пределах срока, без финального `terminal/output`. При `poll` — финальный `snapshot()`.
- **Внеочередного опроса** перед `job_output` и `job_kill` при `stream` нет.
- `lost`, уведомления, журнал, `ownerPid` — без изменений.

**Альтернативы.**
- (а) Выбирать путь по `kind` и `snapshot()`. Отвергнуто: `kind` нужен журналу и тексту уведомления, а источник вывода — другое свойство.
- (б) Типизированный поток событий со смещениями вместо `chunks`. Отвергнуто: меняет используемую сигнатуру порта и всех его реализаций.
- (в) Отдельный тип процесса без `snapshot()`. Отвергнуто: `snapshot()` у потокового терминала по-прежнему корректен.

### D7. Жизненный цикл и восстановление

**Пересмотрено 2026-12-13, решение пользователя.** Прежние пункты о `kind: terminal` с `pid` у встроенного агента сняты вместе с итерацией 2 (D16). **Пересмотрено 2026-12-14 (Q15):** жизненный цикл `kind: terminal` встроенного агента задаёт SEEO (D9: остановка дерева раннером хоста при закрытии, `lost` при разрыве, сироты после сбоя — follow-up Q6 SEEO); этот change его не меняет.

- **Модель A** (`serve` без `--local-exec`, встроенный агент по SEEO): при разрыве соединения реестр потоков очищается, задачи с потоком и с опросом переходят в `lost`, процессы завершает клиент. После сбоя клиента исход восстановления — `unknown` (решение Q4). Запись `job` — `kind: terminal` без `pid` и `procStart`, как в итерации 3.
- **Модель B** (`serve --local-exec`, встроенный агент с локальным исполнением): жизненный цикл задачи не меняется — `kind: local`, остановка дерева при закрытии сессии, восстановление сирот по `pid` (D13 `add-background-jobs`). Поток вывода в UI — только наблюдение: его разрыв задачу не трогает (D14, «Переподключение»).
- **Остановка пользователем** (D14, `_codelab/background/kill`) — `JobKillReason.user`: итоговая запись `job` с `killedBy: "user"`, уведомление модели `The background command was stopped by the user.` (§17.9.6), в отличие от `job_kill` модели (`notice: false`).
- Формат записи `job` не меняется: значение `killedBy: "user"` уже есть в целевой схеме §17.9.10.

### D8. Фикстуры, драйвер, тесты

Модель A (итерация 2):
- `acp/tool-exec-background-terminal` (`agent-serve`, клиент без `terminalEvents`) остаётся — запасной путь.
- Новая `acp/tool-exec-background-terminal-stream` (`agent-serve`, клиент объявил `terminalEvents`): `initialize` с ключом у обеих сторон; `terminal/create` с `_meta.codelab.terminalEvents.stream`; ответ без `_meta`; уведомления `_codelab/terminal/output` (в том числе дубль и перекрытие) и `_codelab/terminal/exit`; ни одного `terminal/output` до `job_kill`, один `terminal/release`.
- `acp/initialize-codelab-extensions` (роль `client`) получает ключ `terminalEvents`.

Модель B (итерация 1):
- Новая `acp/tool-exec-background-local-stream` (`embedded-cli`, `bypass`, клиент объявил `background`):
  - `initialize` с ключом `background` у обеих сторон;
  - финальный `tool_call_update` фонового `exec` с `_meta.codelab.background: {"jobId", "kind": "local"}`, ни одного `terminal/*`;
  - уведомления `_codelab/background/output` с `offset` 0 и далее;
  - запрос клиента `_codelab/background/kill` → ответ `{"state":"killed"}`, затем `_codelab/background/exit` с `state: "killed"`, `killedBy: "user"`;
  - следующий ход модели начинается с уведомления `stopped by the user` (кадров ленты оно не даёт, JOB-11).
- `acp/tool-exec-background-local` **не меняется**: клиент без `background` — ни одного `_codelab/background/*` и `_meta.codelab.background`. Прежняя правка её `setup.clientCapabilities` (итерация 2) снята.
- Прежняя фикстура `acp/tool-exec-background-embedded` снята (D16).
- Фикстура клиентской стороны (`conformance:client`) для модели B — та же `acp/tool-exec-background-local-stream`: клиент принимает `_meta.codelab.background` и уведомления, `_stateChecks` проверяют представление вывода (D17), дубль и перекрытие не удваивают текст.
- Сценарный открыватель `test-scenario` и `conformance:embedded` открывают встроенного агента без `execThroughClient` (SEEO D3), поэтому фикстура `embedded-cli` по-прежнему даёт `kind: local`. Встроенный агент через терминал клиента с `background` (метка `kind: "terminal"`, остановка через `terminal/kill`) проверяется тестом `codelab_embedded`, а не фикстурой (задача 1.9a, после SEEO).

**Кто играет:**
- `conformance:agent` (`codelab_agent_acp/test/conformance_test.dart`): `_FixtureBackgroundEnv` отдаёт заданные чанки; `FakeClock` и `SequentialIdGenerator` делают id задачи, `stream` и объединение 50 мс детерминированными.
- `conformance:client`: фейковый терминал (модель A) и сценарный агент (модель B).
- **Драйвер `test-scenario`.** Правило `add-background-jobs` (фон через терминал клиента, профиль хоста `agent-serve`) остаётся. Добавляется второе: фикстура, у которой клиент объявляет `_meta.codelab.background`, а сценарий модели вызывает `exec` с `run_in_background: true`, пропускается для `codelab-agent` и `embedded` с причиной `background output stream depends on the harness clock and job ids`: настоящие процессы и системные часы дают другое разбиение вывода. `acp/tool-exec-background-local` (без `background`) драйвер по-прежнему играет.

Тесты на `server_harness`: `serve --local-exec` (сервер с `localEnv`, `detachGrace` = 0, два соединения) — задача 2.10a (модель A не задевает локальный фон) и задачи 1.7 и 1.9 (модель B: догон после `session/load` другого соединения).

### D9. Безопасность модели A (`AGENTS.md` §10)

- **Разрешения.** Политика остаётся на стороне агента: фоновый запуск — уровень `exec`, тот же шаблон, критические команды, запрет в `plan` (JOB-1). Клиент своего гейта на `terminal/create` не вводит — явное исключение §10 для `terminal/*`. Уведомления расширения ничего не разрешают.
- **Containment.** `BoundedEnv` агента, затем проверка клиента. Ослабления нет.
- **Недоверенный ввод.** Уведомления клиента проверяются по форме, размеру, `stream`, `sessionId` и `terminalId` (D4). Вывод в модель — как раньше: кольцо, `job_output` по доверию задачи, уведомление в ограде `source="exec"` (JOB-6).
- **Окружение процесса** терминала клиента — у внешнего клиента окружение клиента до П2; у встроенного агента по SEEO — раннер хоста с allowlist ENV-6 (SEEO D4, D6). Итерация 2 (модель A) этого не меняет: процесс запускает тот же раннер.
- **Песочница записи** (решение Q6): процесс терминала клиента под неё не попадает; для модели A это принято. Встроенный агент при `permissions.exec_sandbox: required` исполняет локально с песочницей (SEEO D12) — это модель B этого change.
- Логи `acp.terminal.*` и `job.*` — без текста вывода, команды и `cwd`.

Безопасность модели B — D18.

### D10. П3: остановка дерева процессов терминала клиента

Расширение П3 не решает: завершение дерева — поведение клиента по `terminal/kill`, ему не нужно ни согласование, ни новые поля.

**Решение Q3** остаётся: П3 — отдельный change `[client]` `add-client-process-tree-termination` с общим пакетом без стороны `codelab_process` (ADR-0002; правило сторожа, allowlist, граф `README.md`, строка `AGENTS.md` §5 — в том change). Временная мера «агент завершает дерево по `pid`» не берётся.

**Уточнено 2026-12-14:** решение Q3 «отдельный change» выполнено — change `add-client-process-tree-termination` заведён (рабочее имя было `add-client-terminal-process-tree`, пакет — `codelab_process`, а не `codelab_process_io`), ведётся в ветке `feature/add-client-process-tree-termination` и в `develop` ещё не влит. Состав, потребители пакета и сроки — по его proposal, этот change их не задаёт.

**Пересмотрено 2026-12-13, решение пользователя:** П3 больше не ворота этого change (D16). Для модели A внешнего клиента он по-прежнему нужен ради JOB-3 и остаётся рекомендованным отдельным change; у встроенного агента по SEEO дерево завершает раннер хоста (SEEO D4).

### D11. Пакеты, зависимости, сторож, граф

- Новых пакетов нет (ADR-0002).
- `codelab_agent_core` `[agent]`:
  - модель A: `BackgroundOutputSource` в порту, путь `stream` в `JobManager`, экспорт текста заметки о потере;
  - модель B: доступ хоста к задачам сессии (D15), `JobKillReason.user` и его текст уведомления, `killedBy: "user"` в записи `job`.
- `codelab_agent_acp` `[agent]`:
  - модель A: согласование `terminalEvents`, `_meta` в `terminal/create`, реестр потоков в `ClientRequests`, `_codelab/terminal/*` в `_onNotification`;
  - модель B: согласование `background`, `_meta.codelab.background` в проекции, отправитель потока на сессию (курсор по кольцу, объединение), догон после `session/load`, запрос `_codelab/background/kill`.
- `codelab_embedded` `[agent]`: кода не меняет; тесты модели B над встроенным агентом с локальным исполнением и (после SEEO) тест метки `kind: "terminal"` и остановки при `execThroughClient`.
- `codelab_client_acp` `[client]`:
  - модель A: ключ `terminalEvents`, член порта `TerminalProcessHandle.outputSince` (рядом с `changes` и `outputTail` STO), отправитель уведомлений на `changes`;
  - модель B: ключ `background` (объявляется только по решению хоста, D17), маршрутизация `_codelab/background/output|exit` сырыми `params` (образец `UsageNotification`), запрос `_codelab/background/kill`.
- `codelab_client_core` `[client]`: состояние вывода модели B в `ClientWorkspace` (идемпотентность по `offset`, хвост и пределы STO, потоковая очистка по правилу STO — D17, D20), проекция в `ToolCallView.backgroundOutput` и `ToolCallView.canStopBackground` рядом с `terminals` STO, действие «остановить» для обеих моделей.
- `codelab_client_io` `[client]`: `IoTerminalProcessRunner.outputSince` на хранении кусками STO (модель A, итерация 2).
- `codelab_ui` `[desktop]`: действие остановки в `CodeLabToolCallRow`/`CodeLabToolCallTile`; блок вывода — существующий `CodeLabToolCallTerminal` STO, нового виджета нет (D21).
- `apps/codelab_desktop` `[desktop]`: маппер `ToolCallView.backgroundOutput` → `CodeLabToolCallTerminal`, кнопка «Stop» (ARB), флаг хоста `background` (Q9, Q17); цвета SGR — Q9a.
- `apps/codelab_cli` `[client]`: правило пропуска драйвера (D8); показ — Q10.
- `codelab_acp_testing` `[protocol]`: фикстуры; `FakeTerminalProcessHandle.outputSince` (итерация 2). `codelab_acp_protocol` не меняется: `_meta` у `CreateTerminalRequest`, `CreateTerminalResponse`, `ToolCallUpdate` и `ToolCall` уже есть; расширения CodeLab разбираются вне пакета (`docs/architecture/acp-boundary.md`).
- Направление зависимостей прежнее (`codelab_client_io → codelab_client_acp`, `codelab_client_core → codelab_client_acp`, `apps → codelab_client_core`, `codelab_ui` без внутренних зависимостей — типы кита заполняет маппер app), клиенты не импортируют `package:codelab_agent_*`. Новых импортов между пакетами нет — правила сторожа в `codelab_architecture_tests/test/support/rules.dart` не нужны, граф в `README.md` не меняется. Allowlist ядра (PKG-2) и `pubspec.yaml` не меняются.
- **Ломающее изменение порта** (итерация 2): `TerminalProcessHandle.outputSince` — третий новый член порта после `changes` и `outputTail` STO; реализации в репозитории (адаптер IO, `FakeTerminalProcessHandle`, фейки тестов `codelab_client_acp`, перечислены в D11 STO) обновляются в той же задаче, внешних реализаций нет.
- `codelab_client_acp`, `codelab_client_core`, `codelab_agent_acp`, основной барель `codelab_embedded` остаются web-безопасными: новый код — чистый Dart. На web процессов нет, фона нет, поток не идёт.

### D12. Удалённый агент: где исполняется фон и как вывод попадает в UI

Решение пользователя (2026-12-12): сторону исполнения задаёт флаг `--local-exec` при запуске агента (`add-agent-remote-exec`), а не сессия и не объявление клиента. **Дополнено 2026-12-13, решение пользователя:** вывод фона на машине агента показывается в UI моделью B.

| Запуск агента | Клиент | Где идёт процесс | Env, `kind` | Вывод агенту | Вывод в UI клиента | Отключение клиента | Сбой владельца |
|---|---|---|---|---|---|---|---|
| `serve --ws --local-exec`, `serve --stdio --local-exec` | любой | машина агента | `LocalExecutionEnv`, `kind: local` | пайпы | модель B, если согласован `background`; иначе только `job_output` модели | `--ws`: ход отменён, сессия открыта, задачи работают, `session/load` нового соединения возвращает их и догоняет поток (D14). `--stdio`: конец процесса, задачи остановлены | восстановление по `pid` на машине агента |
| `serve --ws`/`--stdio` без `--local-exec` | объявил `terminal` | машина клиента | `AcpClientBackgroundEnv`, `kind: terminal`, `pid` — `null` | `terminalEvents` согласован — поток (D4); иначе опрос (D5) | модель A: показ STO по блоку `terminal` (D17) | задачи — `lost` | `unknown` (Q4) |
| то же | не объявил `terminal` | — | — | — | — | фона нет: `acp.session.background_off` | — |
| встроенный агент `embedded-*`, `execThroughClient` (desktop, CLI по SEEO), песочница не обязательна | объявил `terminal` (раннер хоста из моста) | машина пользователя, процесс клиента (раннер хоста) | `ClientShellOverlayEnv` SEEO, `kind: terminal` | как у `serve` без `--local-exec` | модель A: показ STO | клиент завершает терминалы (SEEO D9), задачи — `lost` | follow-up SEEO Q6 |
| встроенный агент `embedded-*`: `execThroughClient: false` (сценарный открыватель), клиент без `terminal` или `exec_sandbox: required` | любой | машина пользователя, процесс агента | `localEnv`, `kind: local` | пайпы | модель B, если согласован `background` | закрытие клиентского конца → остановка задач (как сейчас) | восстановление по `pid` |

- Флаг общий для `fs/*` и `terminal/*`: смешанного режима «файлы у клиента, фон у агента» нет.
- Удалённому агенту с собственным рабочим каталогом `--local-exec` нужно указывать явно, вместе с `--workspace-root`. Агент сторону исполнения сам не угадывает (D2 `add-agent-remote-exec`).
- Под `--local-exec --ws` сервер слушает только loopback; удалённый клиент — через `ssh -L`, обратный прокси с TLS или `ssh host codelab-agent serve --stdio --local-exec` (D3 `add-agent-remote-exec`). Модель B работает по любому из этих транспортов: поток — обычные кадры соединения.
- Согласование `terminalEvents` от режима исполнения не зависит: под `--local-exec` ключ может быть согласован, но агент не отправляет `terminal/create`. Уведомление `_codelab/terminal/*` без запроса имеет неизвестный `stream` и игнорируется. Регрессионный тест — задача 2.10a.
- Требование `add-background-jobs` «Проекция фоновых команд» этот change не переписывает. Пункт «при `localEnv` `terminal/*` клиенту не отправляются» уточняет SEEO (`shellThroughClient`); этот change опирается на его редакцию.

**Где это гарантируется в коде.** Сверено с `15d2327e`. `agent_server.dart:637-664` — ветка `localEnv` в `_Connection._wire`: env сессии — `localEnv(cwd)` целиком, `clientEnv` не создаётся, выход до выбора `AcpClientBackgroundEnv`. `assemble.dart:145-146` — `localEnv` только для `embedded-*`. `agent_host.dart:467-482` — бинарь без `localEnv` до задачи 7.1 `add-agent-remote-exec`. `session_bridge.dart:647-665` — `detach` при `Duration.zero` отменяет только ход.

### D13. Две модели владения фоновым процессом

Решение пользователя 2026-12-13; уточнено 2026-12-14 (Q15, Q16).

| | Модель A — терминал клиента | Модель B — процесс у агента |
|---|---|---|
| Владелец процесса | клиент (`terminal/create`; у встроенного агента — раннер хоста SEEO) | агент (`LocalExecutionEnv`) |
| `kind` задачи | `terminal` | `local` |
| Когда | `serve` без `--local-exec`, клиент объявил `terminal`; встроенный агент по SEEO | `serve --local-exec`; встроенный агент с локальным исполнением (D3) |
| Вывод агенту | `_codelab/terminal/*` (D4) или опрос (D5) | пайпы процесса |
| Вывод в UI | снимок терминала STO (`ToolCallView.terminals`) | `_codelab/background/output` агент → клиент (D14) → `ToolCallView.backgroundOutput` (D17) |
| Выход в UI | снимок терминала STO | `_codelab/background/exit` (D14) |
| Остановка из UI | `_codelab/background/kill` (D14) — через агента | `_codelab/background/kill` |
| Привязка к карточке | блок `terminal` в `content` и `_meta.codelab.background` | `_meta.codelab.background` |
| Ввод, resize | нет (ACP `terminal/*` не даёт) | нет (D18) |
| Клиент без расширения | видит блок `terminal` (показ STO), агент — опрос | только `job_output` модели в ленте |

Модель выбирает не клиент и не UI, а место исполнения: агент запускает процесс там, где задаёт хост (D12, D3). Клиент узнаёт модель по `_meta.codelab.background.kind` (D17).

**Почему два механизма не дублируют друг друга.** Процесс у клиента виден клиенту сам — показ STO по ACP `terminal/*`, расширение нужно только агенту (`terminalEvents`) и для остановки (`background/kill`). Процесс у агента клиенту не виден — ACP способа нет (D14, альтернативы (а), (б)), поэтому поток `background`. Один процесс никогда не идёт обоими путями: отправитель `background` ведёт только `kind: local` (D14), а у `kind: local` нет терминала клиента. Общие у механизмов только путь остановки, правило очистки текста (D20) и карточка в UI (D21).

**Почему остановка из UI идёт через агента и в модели A.** Клиент мог бы убить свой терминал сам, но тогда агент увидел бы выход с сигналом (`exited`), а не остановку пользователем: модель не получила бы текст `stopped by the user`, `max_running` и журнал считали бы иначе. Один путь остановки для обеих моделей — `JobManager.kill(user)`.

### D14. Расширение `background` (модель B): вывод и выход агент → клиент, остановка клиент → агент

По `15-Extensibility.md`: методы с `_`, данные в `_meta` типов ACP, поддержка объявляется в `_meta` capability-объектов. Методы ACP не меняются, корневых полей нет.

**Согласование** — по образцу `sessionActions`:
- клиент CodeLab объявляет `clientCapabilities._meta.codelab.background: {"version": 1}`, только если хост клиента показывает вывод (D17); объявление от `terminal` не зависит;
- агент отвечает `agentCapabilities._meta.codelab.background: {"version": 1}`, только если клиент объявил ключ с `version`, равным целому JSON-числу `1`. От режима фона сессий ответ не зависит: режим решается при открытии сессии;
- согласовано — только при ключе у обеих сторон. Без согласования агент не шлёт `_codelab/background/*` и `_meta.codelab.background`, а на запрос `_codelab/background/kill` отвечает `-32601`.

**Привязка к вызову.** При согласовании агент добавляет `_meta.codelab.background` к кадрам вызова `exec`, запустившего задачу (мост узнаёт его по `JobStarted`, D15.5 `add-background-jobs`):
- живой финальный `tool_call_update` — `{"jobId": "<id>", "kind": "local" | "terminal"}`;
- `tool_call` реплея `session/load` — то же и `"state"` — статус последней записи `job` (`running`, `exited`, `killed`, `timed_out`, `lost`, `interrupted`).

`kind: "terminal"` идёт рядом с блоком `terminal` в `content`: вывод клиент показывает снимком своего терминала (STO), а `jobId` нужен для остановки. Это касается и встроенного агента по SEEO: env с shell через клиента даёт `kind: terminal`, мост узнаёт вызов по `JobStarted` так же. Отдельной проводки для SEEO агенту не нужно.

**Уведомления агент → клиент** (только для `kind: local`):

```json
{"jsonrpc":"2.0","method":"_codelab/background/output",
 "params":{"sessionId":"…","toolCallId":"call_5","jobId":"job_…","offset":0,"text":"…"}}
{"jsonrpc":"2.0","method":"_codelab/background/exit",
 "params":{"sessionId":"…","toolCallId":"call_5","jobId":"job_…","state":"killed",
           "killedBy":"user","exitCode":null,"signal":"SIGTERM","outputBytes":18342}}
```

- `offset` — позиция начала `text` в байтах UTF-8 вывода задачи: та же позиция, что у `JobManager` (D7 `add-background-jobs`). `text` — целые символы.
- `state` — `exited`, `killed` или `timed_out` (у локальной задачи `lost` не бывает); `killedBy` — при `killed`; `exitCode`, `signal` — как в записи `job`; `outputBytes` — полный объём вывода. Клиент модели B `outputBytes` для `truncated` не использует: пропуск виден только по `offset` (D17).
- **Порядок.** Первое `output` задачи уходит после кадра с `_meta.codelab.background` этой задачи; `exit` — после последнего `output` задачи и не раньше итоговой записи `job` (`JobSettled`). Порядок держит одна исходящая очередь соединения (ACP-3).
- **Объединение и предел.** На задачу и соединение — не чаще одного `output` в 50 мс по `Clock` агента и не больше 64 КиБ `text`. Отправитель держит только курсор `sent` и читает из кольца `JobManager` (D15). Если кольцо вытеснило позицию `sent`, отправитель переходит к началу кольца: в следующем `output` `offset > sent`, и клиент видит пропуск. Память агента не растёт сверх кольца, критичных событий поток не содержит: `exit` не отбрасывается никогда (`streaming.md` §14).
- **Чужая сессия.** Поток сессии идёт только соединению, к которому сессия сейчас привязана (`SessionBridge.sink`).

**Переподключение и догон (`AGENTS.md` §9).**
- Поток — только наблюдение. Разрыв соединения задачу не трогает (модель B); курсоры соединения выбрасываются.
- После ответа на `session/load` (сессия привязана к этому соединению) агент для каждой задачи сессии, которую держит `JobManager` (`kind: local`, работающей или завершённой в этом процессе), шлёт вывод с начала кольца кусками по правилам выше, затем `exit`, если задача завершена. Задачи, известные только по журналу (завершены до перезапуска агента, `interrupted`), потока не получают: их итог несёт `state` в `_meta.codelab.background` реплея.
- Условие догона задачи — её метка уже ушла этому клиенту (порядок «метка → `output`», ACP-3). Метка уходит живым кадром или реплеем этого `session/load`: мост запоминает `toolCallId`, метки которых реплей отдал соединению, и догон берёт и задачу, запущенную при прежнем соединении без согласия `background` (тогда живая метка не уходила). Без этого её `output` и `exit` не пришли бы никогда (исправление ревью итерации 1). Задача без записи `job` меткой не снабжена и в догон не попадает. Догон запускается из `after` ответа, когда реплей и ответ уже в очереди; при `jobs > 0` пишется `acp.background.catch_up` (`observability.md` §35).
- После `session/new` догона нет: задач ещё нет.
- Двойной подписки нет: у сессии один `sink`, при `reattach` курсоры строятся заново.

**Запрос клиент → агент** `_codelab/background/kill` `{sessionId, jobId}` → `{"state": "<wire>"}`:
- работает для задач обеих моделей: `JobManager.kill(jobId, JobKillReason.user)` — дерево у `local`, `terminal/kill` и `terminal/release` у `terminal`;
- ответ — после остановки (не дольше `killTimeout`): `{"state": "killed"}`; задача уже завершена — её состояние без действий (идемпотентно); гонка с `job_kill` модели — побеждает первый, второй получает уже итоговое состояние;
- `exit` остановленной задачи уходит после ответа: отправитель придерживает его, а удержание снимает `Reply.after` роутера, когда ответ уже в исходящей очереди (тот же механизм, что у догона `session/load`; прежнее снятие удержания отдельным событием цикла заменено исправлениями ревью итерации 1);
- допустим во время хода и вне его; разрешения не спрашивает: это действие пользователя, уменьшающее, а не расширяющее то, что делает агент;
- ошибки: расширение не согласовано — `-32601`; сессия не привязана к этому соединению — `-32002`; `jobId` не из задач сессии в памяти или неверная форма — `-32602` с `data.codelab.reason: "unknownJob"` или без причины для формы;
- лог `acp.background.kill` (info: `session_id`, `job_id`, `state`); отказ — `acp.background.kill_rejected` (warning: `reason` ∈ `not_negotiated`, `session_not_found`, `unknown_job`; `session_id` и `job_id` — кроме `not_negotiated`); отказ по форме параметров не журналируется (`observability.md` §35).

**Имя.** Пространство `_codelab/background/*`, ключ `background`, поле `_meta.codelab.background`. Проверено 2026-12-13: в `openspec/`, `docs/architecture/` и §13.12 пересечений нет (совпадение слова `background` только в теме оформления `app-settings`). Резерв записан в §13.12 (задача 0.3). `_codelab/jobs/*` не используется (`add-subagent-board`); пересечение по смыслу с `_codelab/jobs/kill` и `/output` — D19.

**Альтернативы.**
- (а) Вывод текстом в `tool_call_update` вызова `exec` (стандартный ACP, без расширения). Отвергнуто: `tool_call_update` после `completed` — вне хода и вне жизни вызова; `content` заменяет коллекцию целиком (`08-Tool Calls.md`) — на каждый кусок пришлось бы слать весь вывод; клиенты без CodeLab увидели бы растущую карточку вне хода. Придумывать такую семантику ACP запрещено (§3.4).
- (б) Агент создаёт «виртуальный терминал» `{"type":"terminal"}` с собственным `terminalId`. Отвергнуто: `terminalId` по ACP выдаёт клиент в ответе `terminal/create`; подмена — изобретение семантики ACP.
- (в) Опрос клиентом (`_codelab/background/read` с `offset`). Отвергнуто: возвращает задержку и нагрузку опроса, которые убирает D4 в обратном направлении.
- (г) Отдельные ключи для вывода и для остановки. Отвергнуто: остановка без вывода и вывод без остановки UI не нужны; один ключ проще согласовать.
- (д) `_meta.codelab.job` доски вместо `_meta.codelab.background`. Отвергнуто: ключ зарезервирован за `add-subagent-board` с другой формой `{id, state, exitCode}` по `JobSettled`; см. D19.

### D15. Ядро: доступ хоста к фоновым задачам сессии

`JobManager` закрыт в сессии. Адаптеру ACP нужны список задач, чтение вывода с позиции, сигнал «вывод изменился» и остановка пользователем. Отдавать сам `JobManager` хосту нельзя: у него `start`, `restoreFromJournal`, `acknowledgeNotice` — это владение, а не наблюдение.

```dart
// codelab_agent_core, рабочие имена; экспорт из бареля
final class SessionBackgroundJobs {           // тонкая обёртка над JobManager сессии
  List<JobSnapshot> list();                   // задачи в памяти, как job_output без id
  JobOutputSlice slice(JobId id, {required int from, required int maxBytes});
                                              // {from: фактическое начало ≥ начала кольца, text: целые символы, total}
  Stream<JobId> get outputChanged;            // сигнал без данных, по образцу noticesChanged
  Future<JobSnapshot> stopByUser(JobId id);   // JobManager.kill(id, JobKillReason.user)
}
// AgentSession.backgroundJobs → SessionBackgroundJobs? (null без фонового режима)
```

- **Сигнал и чтение вместо потока данных.** Отправитель ACP сам берёт срез с курсора. Медленный потребитель не копит данные в ядре: кольцо уже ограничено `jobs.buffer_bytes`. Тот же приём, что `noticesChanged` + `pendingNotices`.
- Завершение задачи адаптер узнаёт из `JobSettled` в потоке событий (уже приходит мосту, итерация 2 `add-background-jobs`).
- `JobKillReason.user` (§17.9.2.2): уведомление ставится (`The background command was stopped by the user.`, §17.9.6), запись `killedBy: "user"`. Курсор модели `stopByUser` и `slice` не двигают.
- `slice` не добавляет заметок о потере: пропуск виден по `from`, текст для человека строит клиент (D17).
- **Стоимость среза — O(`maxBytes`), а не O(кольца)** (исправление ревью итерации 1). Отправитель берёт срез до 50 мс на задачу, а кольцо — до `jobs.buffer_bytes` (1 МиБ). Поэтому `JobOutputSink` ищет кусок с позицией бинарным поиском по началу куска и склеивает только куски, нужные срезу, с запасом в 4 байта на последний символ UTF-8.

**Почему обёртка, а не методы `AgentSession`.** Четыре связанных метода одной ответственности; `null` без фонового режима выражает «у сессии нет задач» одним значением (§13: стабильная граница пакета, не «на вырост»). Имя без `Manager`/`Service`.

**Альтернативы.**
- (а) Вывод задач в `Agent.emit` (событие `JobOutput`). Отвергнуто: `emit` ждёт подписчиков (журнал, D13.3); каждый кусок вывода шёл бы через писатель и всех подписчиков.
- (б) `Stream<JobOutputChunk>` с данными. Отвергнуто: без обратного давления копит память у медленного соединения.
- (в) Публичный `AgentSession.jobs` → `JobManager`. Отвергнуто выше.

### D16. Встроенный агент на терминале клиента — change SEEO, не этот change

**История.** 2026-12-13 (Q8) пользователь снял прежнюю итерацию 2 варианта Г: встроенный агент исполнял фон только локально и показывал вывод моделью B. **2026-12-14 решение пользователя (Q15): Q8 снимается, SEEO остаётся.** Встроенный агент с `execThroughClient` и `terminal` клиента идёт через `terminal/*` клиента — обычный и фоновый `exec` (SEEO D1–D8). Этот change встроенного агента на терминал клиента не переносит и ничего из SEEO не повторяет.

**Почему пересмотр не ломает модель B.**
1. Потребность (2) — вывод процесса на машине агента (`serve --local-exec`) — моделью A не решается вовсе, поэтому модель B нужна независимо от SEEO.
2. У встроенного агента остаются случаи локального исполнения, где модель B — единственный путь вывода в UI: обязательная песочница записи (SEEO D12, `exec_sandbox: required` — именно тогда пользователь хочет, чтобы процесс шёл у агента), клиент без `terminal`, сценарный открыватель без `execThroughClient`.
3. Механизмы не пересекаются по процессу (D13, «Почему два механизма не дублируют друг друга»): SEEO даёт `kind: terminal`, а отправитель `background` ведёт только `kind: local`.

**Что SEEO закрывает из прежней итерации 2 Г** (поэтому в этом change этого нет):

| Прежняя итерация 2 Г этого change | Чем закрыто в SEEO |
|---|---|
| `AcpServerConfig.backgroundViaClientTerminal`, обёртка env | `AcpServerConfig.shellThroughClient`, `ClientShellOverlayEnv` (D2) |
| П2 — окружение процесса с секретами клиента | раннер хоста из моста, allowlist ENV-6 (D4–D6) |
| П3 — дерево процессов | раннер хоста, `terminateTree` (D4) |
| Q6 — песочница записи | при `exec_sandbox: required` — локально с песочницей (D12) |
| `pid` клиента в записи `kind: terminal`, восстановление сирот | follow-up SEEO Q6; признак владельца D9 |
| фикстура `acp/tool-exec-background-embedded` | не нужна: сценарный открыватель без флага, путь проверяют тесты пакетов SEEO |

**Что этот change добавляет к SEEO.**
- Остановку задачи встроенного агента из UI: `_meta.codelab.background: {jobId, kind: "terminal"}` на финальном кадре и `_codelab/background/kill` → `terminal/kill` и `terminal/release` (D14) — без отдельной проводки (мост узнаёт вызов по `JobStarted`).
- Итерацию 2 (`terminalEvents`): вместо опроса зеркала раз в 5 с с сериализацией до 1 МиБ JSON в UI-isolate — поток приращений (D4). Это ответ на риск SEEO «Задержка и нагрузка зеркала» (Q8 SEEO); приоритет итерации 2 — открытый вопрос Q20.

**Возражения.**
- **Два пути вывода в UI** (снимок терминала STO и поток агента). Ответ: у процессов разные владельцы; единые у них карточка (D21), правило очистки (D20) и путь остановки (D13).
- **У встроенного агента два режима фона** (`kind: terminal` по SEEO и `kind: local` при песочнице или без `terminal`). Ответ: это решение SEEO (D12), а не этого change; модель B лишь даёт второму режиму вывод в UI.
- **Нагрузка на UI-isolate** у встроенного агента в модели B: поток через `InProcessAcpLink`. Ответ: ≤ 64 КиБ на 50 мс на задачу, `max_running` 4; в модели A по SEEO без итерации 2 нагрузка выше (опрос всего буфера).

**Что не меняется в артефактах change по сравнению с редакцией 2026-12-13:** снятые тогда требования и задачи прежней итерации 2 Г не возвращаются — их предмет теперь в SEEO. Требования этого change, где встречается `execThroughClient` (embedded-agent, agent-acp-server), опираются на редакцию SEEO и проверяются после его merge (П5).

### D17. Клиент: состояние вывода модели B, привязка к вызову и `ToolCallView`

**Пересмотрено 2026-12-14, решения пользователя Q16, Q17.** Показ модели A (блок `terminal` с меткой `kind: "terminal"` или без неё) — целиком STO: снимок в `AcpSession.terminals`, `ToolCallView.terminals`. Собственный источник «терминал клиента» в представлении этого change снимается: от модели A клиенту этого change нужно только знать, можно ли остановить задачу.

**Хранение — `ClientWorkspace`** (`codelab_client_core`, владелец клиентского состояния; Cubit-ы app только отображают его). Вывод модели B не выводится из `AcpSession` (его несут отдельные уведомления), поэтому — по образцу `usage` — ядро клиента ведёт его рядом с сессией (`SessionHandle`) и переживает `session/load`: реплей пересобирает ходы, а догон агента сливается с принятым по `offset`.

**Что даёт вызов `exec`** (по кадрам вызова, без разбора текста):

| Кадры вызова | `ToolCallView.terminals` (STO) | `ToolCallView.backgroundOutput` (этот change) | `ToolCallView.canStopBackground` |
|---|---|---|---|
| `_meta.codelab.background.kind: "local"` | пусто | представление потока `_codelab/background/*` по `jobId` | `true`, пока задача не завершена и `background` согласован |
| `_meta.codelab.background.kind: "terminal"` и блок `terminal` | снимок STO | `null` | `true`, пока снимок не `exited` (или, без снимка, `state` реплея — `running`) и `background` согласован |
| только блок `terminal` (агент без `background`) | снимок STO | `null` | `false`: агент не согласовал остановку, а убийство терминала в обход агента запрещено (D13) |
| ничего из этого | пусто | `null` | `false` |

Остановку вызывает `ClientWorkspace.stopBackgroundJob(sessionId, toolCallId)`: `jobId` берётся из метки вызова, UI его не знает.

**`ToolCallView.backgroundOutput`** — та же форма, что у `TerminalOutputView` STO, без `terminalId`:
- `available` — `text` (очищенный, D20), `truncated`, `status` (`TerminalStatusView` STO: `running` | `exited(exitCode, signal)`; у `killed`/`timed_out` — сигнал из `exit`);
- `unavailable` — вывода нет и не будет: метка пришла из реплея со `state`, отличным от `running`, а ни одного `output` и `exit` по задаче не принято (задача из журнала, `interrupted`).
Отдельная форма вместо `TerminalOutputView` с фиктивным `terminalId` — потому что `terminalId` в модели B нет, а подставлять `jobId` в поле с семантикой ACP нельзя (§7).

**Идемпотентность** (`AGENTS.md` §9, `streaming.md` §6–§8):
- состояние — на пару (`sessionId`, `jobId`): `received`, хвост текста, признак выхода;
- дубль и перекрытие по `offset` отбрасываются;
- **пропуск** (`offset > received`) — пересмотрено 2026-12-14: принятый до пропуска текст отбрасывается, представление получает `truncated: true` («Earlier output omitted» STO), потоковое состояние очистки сбрасывается (D20). Прежний типизированный элемент «вывод пропущен» в середине текста снимается: у карточки STO нет такого элемента, а пропуск возникает, только когда клиент отстал на целое кольцо агента — показанный до него текст к этому моменту и так старше хвоста. Альтернатива — открытый вопрос Q19;
- `exit` применяется один раз; `output` после `exit` и события незнакомой или закрытой в клиенте сессии игнорируются; кадры прежнего поколения соединения отсеивает существующий `_bindTransport`;
- после `session/load` догон агента сливается с уже принятым по `offset` без удвоения.

**Пределы — числа STO** (D6 STO; `streaming.md` §12–§13): хвост ≤ 65 536 символов UTF-16 на задачу, при обрезке первая неполная строка отбрасывается и ставится `truncated`; не больше 32 представлений завершённых задач на сессию (старшее вытесняется, вызов получает `unavailable`); всё состояние сессии удаляется при её закрытии в клиенте. Прежний буфер 1 МиБ снимается: показ всё равно ограничен хвостом STO. Числа не копируются (исправление ревью итерации 1): предел завершённых задач — `AcpClientApplication.maxReleasedTerminalOutputs`, окно публикации по умолчанию — `AcpClientApplication.defaultTerminalOutputInterval` (параметр `ClientWorkspace(backgroundOutputInterval:)` нужен тестам).

**Очередь на время `session/load`.** Пока сессия перезагружается, уведомления её задач ждут в очереди сессии и применяются после загрузки. Очередь ограничена объёмом, а не числом событий (исправление ревью итерации 1): 1024 события по 64 КиБ дали бы 64 МиБ на сессию. Предел — 2 МиБ на загружаемую сессию, цена события — байты текста плюс 512 (у `exit` — 512, поток `exit` тоже не растёт без предела). Лишнее отбрасывается с `background.dropped` (`reason: pending_overflow`, `observability.md` §35); недостающий вывод клиент затем видит пропуском по `offset` (`truncated`). Очередь удаляется вместе с загрузкой и закрытием сессии.

**`outputBytes` не ставит `truncated`** (исправление ревью итерации 1, Q23 (б) снят). `truncated` дают только пропуск по `offset` и обрезка хвоста, как требует acp-client-kit «Вывод фоновых задач в клиенте». Расхождение `outputBytes` в `exit` с принятым объёмом — диагностика агента, клиент его не показывает. Если вывод был потерян, клиент уже увидел пропуск по `offset`.

**Инкрементальность проекции** (исправление ревью итерации 1, `streaming.md` §12). Вывод публикуется до 10 раз в секунду, поэтому работа на публикацию не должна зависеть от длины ленты:
- метки `kind: "local"` вызовов хода кэшируются по идентичности объекта хода (как `_terminalIdsOf` STO). Ход перечитывается, только когда владелец заменил его объект, а не на каждый `session/update`;
- проектор хода запоминает `jobId` меток своих вызовов, согласование и представления этих задач (сравнение по значению). Ход перепроецируется, только если изменилось именно это; вывод чужой задачи его не трогает. Равенство инкрементальной проекции и проекции с нуля сохраняется;
- Cubit desktop сравнивает только живые задачи ленты (`canStopBackground`): обход с конца прекращается, когда найдены все известные задачи.

**Публикация — правило STO** (D5, D7 STO): изменения вывода публикуются не чаще раза в 100 мс на сессию (первое — сразу), `exit` — сразу; публикация, в которой изменился только вывод фоновых задач, даёт новый `SessionView.revision`, но не меняет `status`, не делает сессию непрочитанной и не пишет снимок восстановления. Таймер окна отменяется при закрытии сессии и `dispose`. Публичное поле `SessionView.backgroundOutputs` не вводится: UI получает вывод только через `ToolCallView` (один путь, D21).

**Без маскирования** (решение пользователя 2026-12-13, Q13). `SecretRedactor` к выводу не применяется — так же, как к снимкам STO и терминалу пользователя (`integrated-terminal`). `offset` и `received` — по исходным байтам. Риск и компенсация — D18.

**Объявление.** `codelabClientExtensionsMeta` получает ключ `background` только по флагу хоста. Desktop включает его вместе с UI (задача 1.17); CLI его не объявляет (решение пользователя 2026-12-13, Q10). Так агент не шлёт поток клиенту, который его не покажет.

**Альтернативы.**
- (а) Отдельное поле `SessionView.backgroundOutputs` и соединение со строкой в app (реализация до 2026-12-14). Отвергнуто: соединение двух представлений делали бы app и CLI каждый сам (довод D2 STO), а у desktop появился бы второй путь к строке вызова.
- (б) Хранить вывод модели B в `AcpSession.terminals` ядром `codelab_client_acp`. Отвергнуто: это снимки терминалов клиента с семантикой ACP `terminal/*` (`released`, `terminalId` клиента); поток агента — расширение, которое разбирает клиентское ядро (`acp-boundary.md`, «Расширения фоновых задач»).
- (в) Свой источник «терминал клиента» в представлении этого change (прежняя редакция). Отвергнуто решением Q16: дублировал бы снимок STO.

### D18. Безопасность и ограничения модели B

- **Только просмотр и остановка.** Ввода (`stdin` фонового процесса закрыт, §17.9.3), resize и PTY нет. Методов `_codelab/background/input|resize` версия 1 не вводит.
- **Остановка** — только задач сессии, привязанной к этому соединению (D14). Разрешения не нужны: действие сужает работу агента. Решение одного `jobId` к другому не применяется (§10).
- **Секреты.**
  - Окружение процесса — allowlist ENV-6: секреты агента (`CODELAB_SECRET_*`, ключи провайдеров) в процесс не попадают, вывести их он не может.
  - Логи `acp.background.*` и `job.*` — без текста вывода, команды и `cwd` (§16). Кадры `_codelab/background/*` в инспекторе подчиняются существующей политике payload (`ProtocolPayloadPolicy`, `SecretRedactor`): в release полный payload не пишется.
  - Вывод не маскируется ни на проводе, ни при показе в UI (решение пользователя 2026-12-13, Q13): это тот же вывод, что видит модель и что несёт `tool_call` обычного `exec` (R8-1); `offset` считается по исходным байтам; модели A и B показываются одинаково.
  - **Принятый риск:** секреты, которые выведет сам процесс (например, `cat .env`, отладочная печать токена), попадают в UI как есть. Компенсация: окружение процесса — allowlist ENV-6, поэтому секреты агента процесс вывести не может; пользователь видит то же, что увидел бы, запустив команду в обычном терминале. Логи и диагностика текста вывода не содержат (выше).
- **Пределы.** 64 КиБ на уведомление, не чаще 50 мс на задачу и соединение, курсор по кольцу без очереди (D14); у клиента — хвост 65 536 символов и 32 завершённых представления на сессию, публикация не чаще 100 мс (D17, числа STO). Пределы — константы версии 1, а не ключи конфигурации: проектный слой недоверенной папки на них не влияет.
- **Недоверенный проект и недоверенный вывод.**
  - Запуск фоновой команды в недоверенной папке проходит политику разрешений, как и сейчас (JOB-1); модель B её не обходит и новых действий агенту не даёт.
  - Вывод — данные процесса, недоверенные для клиента: клиентское ядро отдаёт UI простой текст по единому правилу очистки STO (D20): escape-последовательности (OSC 52, OSC 8, CSI) удаляются, `\r` и `\b` исполняются как перезапись в пределах строки, C0 (кроме `\n`, `\t`), DEL, C1 и символы bidi удаляются. Цвета SGR в этом change не показываются (решение пользователя 2026-12-13, Q9a).
  - Данные агента клиент проверяет по форме: `offset` — целое ≥ 0, `text` ≤ 64 КиБ, известные `sessionId` и `jobId`; иное — игнорируется с диагностикой без текста.
- **Forward compatibility.** Неизвестные поля уведомлений и `_meta.codelab.background` игнорируются; новые `state` клиент показывает как завершение (`exited` без кода); новая версия — новое значение `version`.

### D19. Согласование с доской `add-subagent-board`

Резерв доски содержит `_codelab/jobs/kill` (`killedBy: user`) и `_codelab/jobs/output` (`offset`, `tail`), а также `_meta.codelab.job: {id, state, exitCode}` на `tool_call_update` по `JobSettled` (§17.9.11). Модель B вводит раньше остановку пользователем и поток вывода. Два метода на одно действие неоднозначны (ACP-2; образец — коллизия `rename`, D16 change `add-session-management-actions`).

**Принято — решение пользователя 2026-12-13 (Q14):** одно действие — один метод.
- Остановку задачи пользователем доска делает через `_codelab/background/kill`; `_codelab/jobs/kill` из резерва снимается. `reason: "drain"` для headless добавляется позже необязательным параметром без смены версии.
- Хвост вывода доска берёт из потока `_codelab/background/output` (у `kind: local`) или из терминала клиента (у `kind: terminal`); `_codelab/jobs/output` остаётся в резерве только для чтения с произвольной позиции, если он понадобится.
- Итог задачи для строки доски — `_codelab/jobs/update` (снимки), для карточки — `_codelab/background/exit` и `state` реплея; `_meta.codelab.job` доска пересматривает сама.

Согласование отмечено в §13.12 рядом с резервом (записано 2026-12-13): резерв `add-subagent-board` нужно скорректировать — убрать `_codelab/jobs/kill`. Сам change `add-subagent-board` этот change не создаёт и не правит; корректировку резерва вносит он при создании (задача 0.3 этого change лишь фиксирует требование).

### D20. Очистка текста — единое правило STO с потоковым состоянием

**Решение пользователя 2026-12-14 (Q18).** Правило очистки одно на клиент — требование acp-client-kit «Очистка текста терминала» change STO (`terminalDisplayText`, D8 STO): удаление CSI, OSC и прочих `ESC x`; `\r\n` → `\n`; одиночный `\r` — возврат в начало строки с посимвольной перезаписью и сохранением остатка; `\b` — шаг назад в пределах строки; удаление C0 (кроме `\t`, `\n`), DEL, C1 и bidi U+202A–U+202E, U+2066–U+2069. Цвета не сохраняются. Этот change своего правила не вводит: прежний перечень D18 («C0/C1 и escape-последовательности») заменён ссылкой.

**Почему нужно потоковое состояние.** STO чистит хвост снимка целиком при каждой проекции: снимок — весь текст терминала. Вывод модели B приходит приращениями `≤ 64 КиБ`, и последовательность (`ESC ]52;…`), `\r\n` или перезапись строки после `\r` может разорваться границей уведомления. Поэтому очистка модели B держит состояние между кусками одной задачи:
- незавершённая на конце куска последовательность ESC продолжается в следующем куске, а не отбрасывается (у STO она отбрасывается, потому что конец снимка — конец известного текста);
- `\r` в конце куска оставляет курсор в начале последней строки хвоста: первые символы следующего куска перезаписывают её посимвольно; `\r` и `\n` на границе кусков дают `\n`;
- пропуск (`offset > received`) и обрезка хвоста сбрасывают состояние: потерянные байты могли быть серединой последовательности.

**Критерий эквивалентности** (проверяемый, задача 1.12a): для кусков одной задачи без пропусков текст представления равен `terminalDisplayText` от их конкатенации, кроме незавершённой на конце последовательности, которую представление держит до следующего куска и не показывает.

**Одна реализация.** Таблицы и разбор правил живут в одном месте `codelab_client_core` (`terminal_text.dart` STO); потоковая форма — это состояние разбора поверх тех же правил, а `terminalDisplayText` — её вызов на одном куске с отбрасыванием хвоста. Две независимые реализации (прежний `TerminalTextSanitizer` этого change и `terminalDisplayText` STO) не допускаются: правила разошлись бы при первой правке.

**Альтернативы.**
- (а) Хранить сырой текст и чистить весь хвост при каждой проекции, как STO. Отвергнуто: пропуск и обрезка требуют знать, где кончается непрерывный кусок, а сырой хвост с оборванной последовательностью в начале STO лечит выравниванием по строке, что для потока даёт мерцание первой строки при каждом окне.
- (б) Оставить свой разборщик. Отвергнуто решением Q18.

### D21. Desktop: одна карточка вызова для обеих моделей

**Решение пользователя 2026-12-14 (Q17).** Вывод модели B показывается в строке вызова `exec` тем же блоком `CodeLabToolCallTerminal` STO (`codelab_ui`), что и терминал клиента: заголовки «Running», «Exited with code N», «Terminated by SIGNAL», «Output unavailable», пометка «Earlier output omitted», три последние строки под свёрнутой строкой работающей задачи, до 16 строк с прокруткой в раскрытой (D9 STO). Новая карточка и новый атом не вводятся.

- **Маппер** `apps/codelab_desktop` (`ui_mappers.dart`): `ToolCallView.backgroundOutput` → ещё один `CodeLabToolCallTerminal` в `CodeLabToolCallRow.terminals` после терминалов STO (на практике у вызова есть только один из двух); тексты — существующие ARB STO.
- **Остановка.** `CodeLabToolCallRow` получает действие остановки (`onStop` и подпись) — одна кнопка на строку, видна при `ToolCallView.canStopBackground`; нажатие вызывает `ClientWorkspace.stopBackgroundJob` через Cubit. После успешного ответа кнопка остаётся неактивной (`stopping`) до `exit`: Cubit снимает признак, когда задача перестала быть останавливаемой, иначе между ответом и `exit` кнопка мигнула бы активной (исправление ревью итерации 1). После ошибки кнопка снова активна. После выхода процесса кнопка пропадает, потому что `canStopBackground` становится `false`. Кнопка — существующий атом `CodeLabButton` (`CodeLabButtonEmphasis.subtle`), а не `Button` Fluent напрямую (исправление ревью итерации 1). Ошибка остановки (`-32602 unknownJob`, разрыв) строку не меняет и показывается существующим каналом ошибок действий рабочего места; текст кнопки — новый ключ ARB «Stop». Виджет решения не принимает: доступность приходит готовой (§10 `AGENTS.md`: виджет не решает, что опасно; здесь — что доступно).
- Кнопка относится к строке, а не к блоку вывода: у модели A вывод — снимок STO, а остановка — действие агента над задачей вызова.
- Режимы ленты и правило «изменение вывода не меняет тег статуса и не раскрывает строку» — STO без изменений.

**Альтернативы.** (а) Своя карточка фоновой задачи (прежняя задача 1.17). Отвергнуто решением Q17: два вида одной строки. (б) Кнопка внутри `CodeLabToolCallTerminal`. Отвергнуто: блок терминала STO — данные, а у вызова с одной кнопкой их может быть несколько.

## Пересечения с активными changes

| Change | Пересечение | Решение |
|---|---|---|
| `add-background-jobs` (итерация 3 в `feature/add-background-jobs-terminal`) | внешний режим, `TerminalMirror`, требования `agent-sessions` «Записи job…», `cli-scenario-driver` «Команда test-scenario»; `JobKillReason`; фикстура `acp/tool-exec-background-local` | П1: итерация 3 влита, `add-background-jobs` архивирован раньше этого change. MODIFIED написаны поверх его текста |
| `show-terminal-output-in-tool-call` (STO, PR #628) | показ блока `terminal`, снимки, порт `changes`/`outputTail`, `ToolCallView.terminals`, очистка текста, `CodeLabToolCallTerminal`, склейка 100 мс | П4: STO вливается первым, ветка этого change перебазируется на него (Q16). Показ модели A — STO; модель B идёт тем же `ToolCallView` и той же карточкой (D17, D21), очистка — правило STO (D20), поток `terminalEvents` клиента — на порте STO (D4) |
| `show-embedded-exec-output` (SEEO; документы в ветке STO, кода нет) | встроенный агент через `terminal/*` клиента, раннер хоста, раннер на соединение, `shellThroughClient`, `requireLocalShell` | П5 для задач, где встречается `execThroughClient` (1.9a, 2.10c). Этот change ничего из SEEO не повторяет (D16); добавляет остановку из UI и поток `terminalEvents` к его `kind: terminal`. SEEO Q8 (нагрузка опроса) — довод за итерацию 2 (Q20). Порядок merge SEEO и этого change не важен для итерации 1: агентская часть этого change от env не зависит (метка по `JobStarted`, отправитель только `kind: local`) |
| `add-os-sandbox-decision` | окружение `terminal/create` | модель A внешнего клиента; не ворота (D16); у встроенного агента — раннер хоста SEEO |
| `add-client-process-tree-termination` (заведён, не влит; D10) | `terminal/kill` завершает дерево | модель A внешнего клиента; не ворота (D16) |
| `add-exec-os-write-sandbox` | песочница в `LocalExecutionEnv`; правило SEEO D12 | при `exec_sandbox: required` встроенный агент исполняет локально с песочницей — это модель B, и вывод в UI даёт этот change |
| `add-agent-remote-exec` | `--local-exec`: `localEnv` у `serve`; событие `acp.session.execution` (общее с SEEO) | фон `serve --local-exec` — `kind: local`, вывод в UI — модель B (D12); регрессионный тест — задача 2.10a; описание флага — в том change |
| `add-subagent-board` (папки ещё нет) | `_codelab/jobs/*`, `_meta.codelab.job`; «Kill» и хвост вывода задачи | имена этого change — `_codelab/terminal/*` и `_codelab/background/*`; одно действие — один метод: остановка через `_codelab/background/kill`, `_codelab/jobs/kill` из резерва доски убирается (D19, решение пользователя 2026-12-13, Q14) |
| `add-final-response-guardrails`, `add-interrupted-turn-resume` | меняют `agent-acp-server` «Расширения протокола этапа 4» | эта дельта перечень не трогает (ADDED-требования расширений); перечень — §13.12 (задача 0.3) |
| `add-terminal-keys-and-isolate` | терминал пользователя (PTY) | не пересекается: вывод фоновых задач показывается в строке вызова `exec`, а не в панели Terminal (Q9) |
| `harden-exec-cwd-tracking` | проверка критических путей | не меняется |

## Исправления ревью итерации 1

Исправления двойного ревью итерации 1 внесены в код ветки, но ещё не закоммичены (сверено с рабочим деревом 2026-12-15). Требований они не меняют: код приведён к спецификациям, а решения уточнены там, где описывали реализацию неточно.

| Исправление | Где описано |
|---|---|
| догон после `session/load` для задачи, чья живая метка не уходила (прежнее соединение без согласия), — по меткам реплея этого соединения | D14, «Переподключение и догон» |
| `exit` остановленной задачи после ответа `_codelab/background/kill` — через `Reply.after` | D14, запрос `kill` |
| логи `acp.background.kill_rejected`, `acp.background.catch_up` | D14; `observability.md` §35 |
| дочитывание `chunks` до закрытия потока с ожиданием по `Clock` (не дольше `killTimeout`) | D6, «Дочитывание `chunks`» |
| срез `JobOutputSink` за O(`maxBytes`) | D15 |
| кэш меток по ходам, перепроецирование только затронутых ходов, сравнение живых задач в Cubit | D17, «Инкрементальность проекции» |
| константы STO без копий (`maxReleasedTerminalOutputs`, `defaultTerminalOutputInterval`) | D17, «Пределы» |
| очередь сессии на время `session/load` ограничена объёмом (2 МиБ, цена события — байты + 512) | D17, «Очередь на время `session/load`»; `observability.md` §35 |
| `outputBytes` не ставит `truncated` | D17; Q23 (б) снят |
| кнопка остановки — `CodeLabButton`; `stopping` держится до `exit` | D21 |

Проверки после исправлений ещё не перепрогнаны (задачи 1.18, 3.3).

## Risks / Trade-offs

- **[Гонки и поздние события, модель A]** `stream` регистрируется до `terminal/create`; дубли и перекрытия снимает `offset`; `exit` один раз; разрыв — `lost`. Отправитель клиента подписан на `changes` handle своего поколения: поздний сигнал процесса прежнего соединения не отправляется (правило поколений STO D5).
- **[Гонки и поздние события, модель B]** Первое `output` после кадра привязки, `exit` после последнего `output` и после `JobSettled` — одна исходящая очередь. Догон после `session/load` сливается по `offset`. Курсоры живут с соединением, у сессии один `sink`: двойной подписки нет. Гонка `_codelab/background/kill` ↔ выход процесса ↔ `job_kill` модели — побеждает первый переход `JobManager` (D4 `add-background-jobs`), остальные получают итоговое состояние. У клиента таймер окна публикации отменяется при закрытии сессии и `dispose` (правило STO).
- **[Отмена]** `session/cancel` задачи не трогает (JOB-3); поток идёт и вне хода. Ответ `_codelab/background/kill` ждёт остановки не дольше `killTimeout`.
- **[Поток dev-сервера]** Курсор по кольцу и объединение ограничивают и память, и число сообщений; часть вывода может быть пропущена в UI — клиент показывает «Earlier output omitted» (D17). В модели A (итерация 2) пропуск при вытеснении буфера `outputByteLimit` агент видит строкой о потере (D4).
- **[Секреты в UI]** Вывод показывается без маскирования (решение пользователя 2026-12-13, Q13): секрет, выведенный процессом, виден в UI. Компенсация — окружение ENV-6 (у модели B — `LocalExecutionEnv`, у встроенного агента в модели A — раннер хоста SEEO) и равенство с обычным терминалом (D18); логи без текста.
- **[Нагрузка UI-isolate]** Модель B: ≤ 64 КиБ на 50 мс на задачу через `InProcessAcpLink`, публикация в клиенте ≤ 10 раз в секунду на сессию. Модель A встроенного агента до итерации 2 — опрос зеркала SEEO (до 1 МиБ JSON раз в 5 с на задачу) — риск SEEO, снимаемый итерацией 2 (Q20).
- **[Встроенный агент: `session/load` при живом терминале]** Реплей STO не привязывает снимки (D4 STO): после `session/load` сессии с работающей задачей `kind: terminal` строка показывает «Output unavailable», хотя процесс жив; остановка при этом доступна (метка реплея `state: running`). Это поведение STO; вопрос Q21.
- **[Модель A: кнопка Stop после `session/load` без снимка]** (найдено ревью итерации 1, 2026-12-14; к подтверждению пользователем.) Без снимка терминала STO доступность остановки `kind: terminal` берётся из `state` метки реплея (D17). Выход процесса по каналу `background` для `kind: terminal` не приходит, поэтому кнопка Stop остаётся до следующего реплея, даже если процесс уже завершился; нажатие получает итоговое состояние задачи (ответ `_codelab/background/kill` по уже завершённой задаче). Связано с Q21.
- **[Незавершённая OSC скрывает вывод]** (найдено ревью итерации 1; к подтверждению пользователем.) Потоковая очистка (D20) удерживает незавершённую ESC-последовательность до её конца. Процесс, напечатавший начало OSC без `BEL`/`ST`, скрывает весь последующий вывод задачи до конца потока. Правило общее со STO (`terminalDisplayText` отбрасывает незавершённую последовательность в конце), отдельного правила для модели B нет; вопрос Q23.
- **[`truncated` по `outputBytes` из `exit`]** (найдено ревью итерации 1.) **Убрано** исправлениями ревью: реализация 1.13a (`f48f5a10`) ставила `truncated`, если `outputBytes` в `_codelab/background/exit` больше принятого. Требование `acp-client-kit` «Вывод фоновых задач в клиенте» такого признака не задаёт: `truncated` дают пропуск по `offset` и обрезка хвоста (D17, Q19). Теперь код совпадает с требованием, вопрос Q23 (б) снят.
- **[Очередь сессии во время `session/load`]** Недоверенный агент может прислать много уведомлений, пока сессия загружается. Очередь ограничена объёмом — 2 МиБ на сессию, лишнее отбрасывается с диагностикой и показывается пропуском (D17). Прежний предел в 1024 события давал до 64 МиБ.
- **[Потомки терминальной задачи, модель A]** Пока не влит `add-client-process-tree-termination` (П3, D10), `terminal/kill` клиента завершает только корень процесса: потомки живы (JOB-3 для модели A выполняется частично). И после П3 остаётся случай, который он не покрывает: корень вышел сам до остановки (`sh -c "cmd &"`), `kill()` вышедшего процесса — no-op, и потомки продолжают работать. Для фоновой команды это заметный остаток. Модель B (`local`) и встроенный агент по SEEO (раннер хоста) дерево завершают. Смягчение: кнопка Stop в UI обещает остановку задачи, а не дерева; ограничение указывается в документации режима (задача 3.1). Основа change П3 устарела (построен до `add-background-jobs`, не учитывает `terminateTree` в `kill()` фоновой задачи): его нужно перебазировать на `develop` до реализации.
- **[Два расширения]** Общие правила `offset` и объединения описаны один раз (`streaming.md`, задача 0.4).
- **[Пересечение с доской]** Снято решением Q14 (D19): один метод остановки; резерв доски корректируется при создании `add-subagent-board`.
- **[Перебазирование на STO]** Реализованный клиентский код этого change (задачи 1.11, 1.13) пересекается с STO в `acp_client_application.dart`, `domain_models.dart`, `client_workspace.dart`, проекции транскрипта; перебазирование — задача 0.5, переделка — 1.12a/1.13a.
- **[Forward compatibility]** Неизвестные ключи `_meta.codelab` и уведомления игнорируются (`15-Extensibility.md`). Чужой агент, получивший ключи клиента CodeLab, их игнорирует; агент CodeLab шлёт поток только после согласования.
- **[Web]** Процессов нет, фона нет; `codelab_client_core` и `codelab_client_acp` остаются без IO-импортов.
- **[Allowlist ядра PKG-2]** Не меняется.

## Migration Plan

- **Порядок merge** (решение пользователя 2026-12-14, Q16): STO → перебазирование ветки этого change на `develop` с STO (задача 0.5) → итерация 1 этого change. SEEO может влиться до или после итерации 1; задачи 1.9a и 2.10c ждут SEEO (П5).
- **Итерация 1 (модель B и остановка).** Агент CodeLab начинает отвечать ключом `background`; клиент объявляет его только с UI (desktop — задача 1.17; CLI не объявляет, Q10). До этого поведение прежнее. Старый агент с новым клиентом: ключа нет, вывод модели A — показ STO, модели B — только `job_output`. Записи `job` не меняют формат, добавляется значение `killedBy: "user"` (оно уже есть в целевой схеме §17.9.10). Как его читает ядро до этого change (журнал, открытый старой версией после отката), закрепляет задача 1.3: запись не теряется и открытие не падает; если старый разборщик падает на незнакомом значении — это риск отката, о нём сообщается пользователю до PR.
- **Итерация 2 (модель A).** Клиент CodeLab начинает объявлять `terminalEvents`, агент CodeLab — отвечать и просить поток. Старый клиент с новым агентом и новый клиент со старым агентом работают по опросу. Порт `TerminalProcessHandle` получает `outputSince` — ломающее для внешних реализаций, в репозитории их обновляет та же задача. Откат — откат PR.
- Временных флагов нет (ядро `AGENTS.md` §3 (г)).

## Решения по открытым вопросам

Решения Q1–Q7 — решение пользователя от 2026-12-12; пометка «пересмотрено 2026-12-13» — решение пользователя о модели B; «пересмотрено 2026-12-14» — решение пользователя по сверке с STO и SEEO.

- **Q1. Вариант.** Решение пользователя (2026-12-12): вариант Г двумя итерациями. **Пересмотрено 2026-12-13:** модель B (итерация 1) и Г для модели A (итерация 2). **Пересмотрено 2026-12-14:** встроенный агент на терминал клиента переносит SEEO (Q15; D1, D16).
- **Q2. Встроенный агент и клиент без `terminal`.** Решение пользователя (2026-12-12): локальный запасной путь. **Пересмотрено 2026-12-13:** локальный путь — единственный у встроенного агента. **Пересмотрено 2026-12-14 (Q15):** у встроенного агента два режима по SEEO — через терминал клиента (`execThroughClient` и `terminal`) и локально (без флага, клиент без `terminal`, обязательная песочница); локальный режим — модель B этого change (D3). Capability `backgroundJobs` встроенных профилей задаёт SEEO и `add-background-jobs`, этот change её не меняет.
- **Q3. П3 — дерево процессов терминала клиента.** Решение пользователя (2026-12-12): отдельный change `[client]` `add-client-process-tree-termination` с пакетом `codelab_process`; временной меры агента нет. **Пересмотрено 2026-12-13:** П3 не ворота этого change, нужен модели A внешнего клиента (D10); у встроенного агента дерево завершает раннер хоста SEEO. **Уточнено 2026-12-14:** решение выполнено — change заведён (рабочее имя было `add-client-terminal-process-tree`); состав и сроки — по его proposal (D10).
- **Q4. Сирота после сбоя app.** Решение пользователя (2026-12-12): у встроенного агента восстановление сохраняется; у `serve` без `--local-exec` — `unknown`. Задачи `kind: local` восстанавливаются, как сейчас (D7); сироты `kind: terminal` встроенного агента — SEEO D9 и follow-up SEEO Q6.
- **Q5. Имя расширения модели A.** Решение пользователя (2026-12-12): `_codelab/terminal/output`, `_codelab/terminal/exit`, ключ `terminalEvents`. `_codelab/jobs/*` — за `add-subagent-board`. Имя модели B — `_codelab/background/*` (D14; решение пользователя 2026-12-13).
- **Q6. Песочница записи.** Решение пользователя (2026-12-12): процесс терминала клиента вне песочницы — принято для модели A. **Пересмотрено 2026-12-13:** модель B песочницей охватывается. **Пересмотрено 2026-12-14:** у встроенного агента правило SEEO D12 — при `exec_sandbox: required` локально с песочницей, то есть моделью B.
- **Q7. Время старта в расширении.** Решение пользователя (2026-12-12): не входит. Без изменений.
- **Q8. Прежняя итерация 2 варианта Г.** Решение пользователя (2026-12-13): снимается; встроенный агент использует модель B. **Снято решением пользователя 2026-12-14 (Q15):** встроенный агент с `execThroughClient` идёт через терминал клиента по SEEO; модель B — для локального исполнения (D3, D16).
- **Q9. Место показа вывода в desktop.** Решение пользователя (2026-12-13): строка (карточка) вызова `exec`; не вкладка панели Terminal и не доска. **Уточнено 2026-12-14 (Q17):** та же строка и тот же блок `CodeLabToolCallTerminal`, что у STO; связь — `ToolCallView` (D17, D21).
- **Q9a. Цвета SGR.** Решение пользователя (2026-12-13): в этом change не показываются — простой текст (D20, совпадает с Q3 STO).
- **Q10. Вывод в CLI.** Решение пользователя (2026-12-13): в этом change не показывается; CLI не объявляет ключ `background` (D17).
- **Q11. `pid` в `terminalEvents`.** Решение пользователя (2026-12-13): убран из версии 1; добавить позже можно необязательным полем без смены `version` (D4).
- **Q12. Порядок итераций.** Решение пользователя (2026-12-13): сначала модель B (итерация 1), поток модели A (`terminalEvents`) — итерация 2, может быть отложен (D1). Приоритет итерации 2 после SEEO — Q20.
- **Q13. Маскирование показа вывода.** Решение пользователя (2026-12-13): не маскировать — `SecretRedactor` к выводу в UI не применяется, как и у снимков STO и терминала пользователя. Остаются: логи без текста вывода (§16), очистка по правилу STO (D20), пределы размера и частоты. Принятый риск и компенсация — D18.
- **Q14. Остановка на доске.** Решение пользователя (2026-12-13): доска `add-subagent-board` останавливает задачи через `_codelab/background/kill`; `_codelab/jobs/kill` убирается из её резерва (D19).
- **Q15. SEEO и модель B.** Решение пользователя (2026-12-14): SEEO остаётся; Q8 снимается. Встроенный агент при `execThroughClient` идёт через `terminal/*` клиента (`kind: terminal`); модель B — где процесс у агента: `serve --local-exec` и встроенный агент без shell через клиента (D3, D16).
- **Q16. Порядок merge и показ модели A.** Решение пользователя (2026-12-14): STO вливается первым, ветка этого change перебазируется на него. Показ `kind: terminal` и «голого» блока `terminal` — STO (`ToolCallView.terminals`, `CodeLabToolCallTerminal`); источник «терминал клиента» в представлении этого change снимается, от модели A остаётся только доступность остановки (D17).
- **Q17. UI модели B.** Решение пользователя (2026-12-14): вывод модели B — через `ToolCallView` рядом с `terminals`, одна карточка `codelab_ui`; хранение — в `ClientWorkspace` (D17, D21; дельта `agent-workbench-ui`).
- **Q18. Очистка текста.** Решение пользователя (2026-12-14): единое правило STO (`\r` с перезаписью, `\b`, удаление bidi U+202A–U+202E и U+2066–U+2069), потоковое состояние между кусками сохраняется; маскирования нет (Q13) (D20).

## Open Questions

Предложенные ответы действуют до решения пользователя; ни один не блокирует итерацию 1.

- **Q19. Пропуск в выводе модели B.** Предложено (D17): на пропуске (`offset > received`) отбросить принятый ранее текст и показать «Earlier output omitted» — единая форма с карточкой STO, без новых строк ARB. Альтернатива: сохранить маркер «вывод пропущен» посреди текста (как в реализации 1.13) — нужна новая строка в `CodeLabToolCallTerminal` или сегменты в `ToolCallView.backgroundOutput`. Подтвердить вариант.
- **Q20. Приоритет итерации 2.** После SEEO опрос зеркала идёт у встроенного агента — профиля по умолчанию — в UI-isolate (до 1 МиБ JSON раз в 5 с на задачу; SEEO Q8, замер 5.5). Итерация 2 снимает его. Предложено: оставить итерацию 2 вторым PR, но начать её сразу после итерации 1, а решение SEEO Q8 принимать по замеру 5.5 с учётом итерации 2. Альтернатива: сделать итерацию 2 первой.
- **Q21. Живой терминал после `session/load` у встроенного агента.** STO не привязывает снимки реплея (D4 STO): строка работающей задачи `kind: terminal` после `session/load` показывает «Output unavailable». Привязать снимок по `_meta.codelab.background.jobId` нельзя без знания `terminalId` задачи на клиенте (в метке его нет), а добавлять `terminalId` в метку — новое поле расширения. Предложено: принять поведение STO в этом change; при необходимости — отдельный change (поле `terminalId` в `_meta.codelab.background` версии 1 как необязательное). Дополнение ревью итерации 1 (к подтверждению пользователем): в том же случае кнопка Stop остаётся до следующего реплея и после выхода процесса (Risks, «Модель A: кнопка Stop после `session/load` без снимка»).
- **Q23. Расхождения, найденные ревью итерации 1** (к подтверждению пользователем; решения о приемлемости архитектор не принимает). (а) Незавершённая OSC скрывает вывод фоновой задачи до конца потока. Правило общее со STO; нужно принять его или поменять правило очистки для обоих потребителей отдельным решением. (б) **Снят:** `truncated` по `outputBytes` из `exit` убран из реализации. Требование acp-client-kit «Вывод фоновых задач в клиенте» ставит `truncated` только по пропуску `offset` и обрезке хвоста, и код с ним теперь совпадает (D17, Risks).
- **Q22. Числа STO для модели B.** Предложено (D17): хвост 65 536 символов вместо 1 МиБ, 32 завершённых представления на сессию, окно публикации 100 мс — те же константы, что у STO, в одном месте. Подтвердить.
