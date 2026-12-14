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
- **UI клиента.** Блок `{"type":"terminal","terminalId"}` в `tool_call` клиент сейчас **не показывает** живым терминалом: `ToolCallTerminal` разбирается только инспектором (`codelab_client_core/lib/src/inspector/inspector_projection.dart`) и политикой риска. Живого вывода фоновой команды в UI нет ни у встроенного агента, ни у внешнего.
- **Маскирование.** `SecretRedactor` (`codelab_client_acp/lib/src/domain/secret_redaction.dart`) уже маскирует текст строк вызовов (`ToolRowFormatter`) и кадры инспектора. Терминал пользователя (`integrated-terminal`) показывает вывод как есть с предупреждением. Вывод инструментов на проводе не маскируется (R8-1 `add-background-jobs`, D9).
- **`LocalExecutionEnv`** (`codelab_agent_io`): окружение по allowlist ENV-6, остановка дерева через `ps` по абсолютным путям, `pid` для восстановления сирот (D13), `stdin` фонового процесса закрыт.
- **UI-isolate.** Встроенный агент работает в isolate приложения (решение 7.8). `InProcessAcpLink` копирует дерево JSON каждого сообщения.
- **ACP.** В `10-Terminal.md` нет уведомлений клиента о выводе терминала; `CreateTerminalResponse` несёт только `terminalId`. Способа, которым агент показывает клиенту вывод процесса **на своей машине**, ACP не даёт, кроме текста `tool_call_update` (`08-Tool Calls.md`).

### Запрос

Первая редакция change описывала вариант В: фон встроенного агента через `terminal/*` клиента с опросом `terminal/output`. 2026-12-12 пользователь выбрал вариант Г: единый путь через `terminal/*`, расширение потока клиент → агент, опрос в запасе (решения Q1–Q7 ниже).

**2026-12-13 пользователь уточнил потребности** (решение пользователя):
1. Видеть вывод фонового `exec` в UI клиента у встроенного агента.
2. Видеть вывод в UI, когда агент удалённый (`serve --ws` или `--stdio`) с `--local-exec` и процесс идёт на машине агента: клиент `terminal/*` там создать не может.

Одного `terminal/*` для этого недостаточно. Change получает вторую модель владения — **модель B: процесс у агента, вывод стримится клиенту**, а модель A (терминал клиента) остаётся для внешних агентов без `--local-exec`. B заменяет прежнюю итерацию 2 варианта Г (встроенный агент на терминал клиента): она снята (D16, решение пользователя 2026-12-13, Q8).

## Goals / Non-Goals

**Goals**
- Пользователь видит живой вывод фоновой команды в UI клиента CodeLab при любом месте исполнения процесса: на машине клиента (модель A) и на машине агента (модель B; встроенный агент, `serve --local-exec`).
- Пользователь может остановить фоновую команду из UI; модель узнаёт об этом уведомлением.
- Модель A: вывод и выход терминала клиента приходят агенту сразу, без опроса и без передачи всего буфера (итерация 2).
- Состояние корректно при дублях, повторах, поздних событиях и переподключении на обеих сторонах (`AGENTS.md` §9).
- Восстановление сирот встроенного агента после сбоя app сохраняется (D13 `add-background-jobs`).
- Чужой клиент без расширений получает прежнее поведение: внешний режим итерации 3, вывод — через `job_output` модели.
- Методы и поля самого ACP не меняются (`AGENTS.md` §3.4); `docs/protocols/acp/` не меняется.

**Non-Goals**
- Интерактивный терминал (PTY, ввод, resize) для фоновых команд ни в модели A, ни в модели B.
- Перенос обычного `exec`, файлов, листинга и поиска встроенного агента на клиента (D1, вариант Д).
- Фон встроенного агента через терминал клиента (прежняя итерация 2 варианта Г) — снят (D16, решение пользователя 2026-12-13, Q8).
- Удаление опроса итерации 3: он нужен чужим клиентам.
- Окружение `terminal/create` (П2) и остановка дерева у клиента (П3, change `add-client-terminal-process-tree`) — отдельные changes, этот change их больше не ждёт (D16).
- Доска задач `_codelab/jobs/*`, `/tasks`, drain `codelab -p` (`add-subagent-board`); согласование с ней — D19.
- Показ вывода фоновых задач во вкладке панели Terminal или на доске: место показа — карточка вызова `exec` (решение пользователя 2026-12-13, Q9).
- Вывод фоновых команд в CLI (`apps/codelab_cli`): CLI не объявляет `background` (решение пользователя 2026-12-13, Q10).
- Переключатель стороны исполнения фона на сессию или на профиль подключения: сторону задаёт флаг `--local-exec` при запуске агента (D12).

## Decisions

### D1. Варианты и решение

Решение пользователя (Q1, 2026-12-12) — вариант Г. **Пересмотрено 2026-12-13, решение пользователя:** к Г добавлена модель B (D13), а прежняя итерация 2 варианта Г снята (D16, Q8). Б, В и Д ниже — рассмотренные и отвергнутые альтернативы.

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

**Решение: Г+B.** Порядок работ (решение пользователя 2026-12-13, Q12):
1. **Итерация 1 — модель B: вывод процесса агента в UI** (`background`, D13–D15, D17). Встроенный агент и `serve --local-exec`. Закрывает обе потребности пользователя.
2. **Итерация 2 — модель A: поток терминала клиента** (`terminalEvents`, D4–D6). Улучшает итерацию 3 `add-background-jobs` для `serve` без `--local-exec`. Нужна агенту (задержка выхода и вывода), а не UI: UI модели A берёт вывод из своего терминала (D17). Может быть отложена без влияния на итерацию 1.

Прежняя итерация 2 варианта Г (встроенный агент на терминал клиента) снята (D16, Q8). Итерации независимы: B не использует `terminalEvents`, и наоборот.

Принятая цена:
- два расширения в разных направлениях: `terminalEvents` (клиент → агент) и `background` (агент → клиент);
- третий способ получения вывода в `JobManager` (опрос остаётся ради чужих клиентов);
- новый публичный доступ хоста к задачам сессии в ядре (D15);
- новое представление вывода в клиентском ядре и живой вывод в карточке `exec` в desktop (D17, Q9).

### D2. Где идёт фоновый процесс

**Пересмотрено 2026-12-13, решение пользователя.** Прежний «единый путь через `terminal/*` для встроенного агента и `serve`» заменён двумя моделями (D13). Через `terminal/*` клиента фон идёт только у `serve` без `--local-exec` с клиентом, объявившим `terminal`.

- Управление процессом модели A — только методы ACP:
  - `terminal/create` (`command` оболочки, `args: ["-c", <команда>]`, `cwd`, `env`, `outputByteLimit = jobs.buffer_bytes`);
  - `terminal/kill`;
  - `terminal/release` ровно один раз (JOB-8);
  - `terminal/wait_for_exit` для фона не вызывается.
- Клиент модели A запускает процесс, держит containment `cwd`. Блок `{"type":"terminal","terminalId"}` — первым в финальном `tool_call_update` вызова, давшего `JobStarted` (D15.5 `add-background-jobs`).
- Встроенный агент и `serve --local-exec` запускают фон в `localEnv` (`kind: local`), как сейчас. Вывод в UI — модель B.
- Чем агент получает вывод терминала клиента — потоком (D4) или опросом (D5) — решает согласование `terminalEvents`.

### D3. Env сессии встроенного агента — без изменений

**Пересмотрено 2026-12-13, решение пользователя: поле `AcpServerConfig.backgroundViaClientTerminal`, обёртка env `_LocalEnvWithClientBackground`, проверка `cwd` вне корня до `terminal/create` и лог `acp.session.background_local` сняты вместе с итерацией 2 (D16).**

- Env сессии встроенного агента — `localEnv(cwd)` целиком, как до этого change, при любом `clientCapabilities.terminal`. Фоновые задачи — `kind: local`.
- `serve --local-exec` — то же (`add-agent-remote-exec`).
- Разведения встроенного агента и `--local-exec` больше не нужно: оба исполняют фон у себя и оба показывают вывод моделью B. Регрессионный тест «под `localEnv` ни одного `terminal/*` даже при согласованном `terminalEvents`» остаётся (задача 2.10a, D12).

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
- Клиент НЕ отбрасывает вывод потока. Буфер `outputByteLimit` для `terminal/output` и UI живёт отдельно и усекается, как раньше. Очередь потока ограничена исходящей очередью соединения, как любые `session/update`.
- Поток терминала кончается после `exit` или `terminal/release` (что раньше), а также при разрыве соединения. После этого уведомлений по `stream` нет.

**Приём у агента (идемпотентность, `AGENTS.md` §9):**
- Реестр потоков — у `ClientRequests` соединения: `stream → процесс`. Он очищается при `disconnected`. Уведомление с неизвестным `stream`, чужим `sessionId`, `terminalId`, не совпавшим с ответом `terminal/create`, или неверной формы игнорируется. Лог `acp.terminal.event_dropped` (debug, `reason`, без текста).
- Процесс хранит `received` — сколько байт уже принято:
  - `offset + bytes(text) <= received` — дубль или повтор, отбрасывается;
  - `offset < received` — перекрытие, принимается только хвост после `received`;
  - `offset > received` — пропуск: на упорядоченном транспорте без потерь его не бывает, это ошибка клиента. В поток задачи идёт строка `[Note: some output was dropped by the client terminal before this point.]`. Это тот же текст, что у `TerminalMirror`; константа ядра экспортируется из бареля, текст для модели живёт в ядре (D15.2 (в) `add-background-jobs`). Лог `acp.terminal.stream_gap` (warning, без текста), затем приём продолжается.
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

### D5. Запасной путь модели A: опрос итерации 3

Если `terminalEvents` не согласован (чужой клиент, клиент CodeLab до этого change), фоновые задачи внешнего режима работают ровно как в итерации 3:
- `TerminalMirror`, опрос `terminal/output` раз в `jobs.poll_interval`, внеочередной опрос перед `job_output` с `id` и перед `job_kill`;
- якорь, заметки, `job.output_gap`;
- остановка `kill → финальный output → release` (D15–D15.6 `add-background-jobs`).

Встроенный агент этого пути не использует (D3, D16).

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

**Пересмотрено 2026-12-13, решение пользователя.** Прежние пункты о `kind: terminal` с `pid` у встроенного агента сняты вместе с итерацией 2 (D16).

- **Модель A** (`serve` без `--local-exec`): при разрыве соединения реестр потоков очищается, задачи с потоком и с опросом переходят в `lost`, процессы завершает клиент. После сбоя клиента исход восстановления — `unknown` (решение Q4). Запись `job` — `kind: terminal` без `pid` и `procStart`, как в итерации 3.
- **Модель B** (встроенный агент, `serve --local-exec`): жизненный цикл задачи не меняется — `kind: local`, остановка дерева при закрытии сессии, восстановление сирот по `pid` (D13 `add-background-jobs`). Поток вывода в UI — только наблюдение: его разрыв задачу не трогает (D14, «Переподключение»).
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

**Кто играет:**
- `conformance:agent` (`codelab_agent_acp/test/conformance_test.dart`): `_FixtureBackgroundEnv` отдаёт заданные чанки; `FakeClock` и `SequentialIdGenerator` делают id задачи, `stream` и объединение 50 мс детерминированными.
- `conformance:client`: фейковый терминал (модель A) и сценарный агент (модель B).
- **Драйвер `test-scenario`.** Правило `add-background-jobs` (фон через терминал клиента, профиль хоста `agent-serve`) остаётся. Добавляется второе: фикстура, у которой клиент объявляет `_meta.codelab.background`, а сценарий модели вызывает `exec` с `run_in_background: true`, пропускается для `codelab-agent` и `embedded` с причиной `background output stream depends on the harness clock and job ids`: настоящие процессы и системные часы дают другое разбиение вывода. `acp/tool-exec-background-local` (без `background`) драйвер по-прежнему играет.

Тесты на `server_harness`: `serve --local-exec` (сервер с `localEnv`, `detachGrace` = 0, два соединения) — задача 2.10a (модель A не задевает локальный фон) и задачи 1.7 и 1.9 (модель B: догон после `session/load` другого соединения).

### D9. Безопасность модели A (`AGENTS.md` §10)

- **Разрешения.** Политика остаётся на стороне агента: фоновый запуск — уровень `exec`, тот же шаблон, критические команды, запрет в `plan` (JOB-1). Клиент своего гейта на `terminal/create` не вводит — явное исключение §10 для `terminal/*`. Уведомления расширения ничего не разрешают.
- **Containment.** `BoundedEnv` агента, затем проверка клиента. Ослабления нет.
- **Недоверенный ввод.** Уведомления клиента проверяются по форме, размеру, `stream`, `sessionId` и `terminalId` (D4). Вывод в модель — как раньше: кольцо, `job_output` по доверию задачи, уведомление в ограде `source="exec"` (JOB-6).
- **Окружение процесса** терминала клиента — окружение клиента до П2. Итерация 2 (модель A) этого не меняет: клиент и сейчас запускает процесс.
- **Песочница записи** (решение Q6): процесс терминала клиента под неё не попадает; для модели A это принято. Встроенный агент после снятия прежней итерации 2 Г идёт через `LocalExecutionEnv` и песочницей охватывается.
- Логи `acp.terminal.*` и `job.*` — без текста вывода, команды и `cwd`.

Безопасность модели B — D18.

### D10. П3: остановка дерева процессов терминала клиента

Расширение П3 не решает: завершение дерева — поведение клиента по `terminal/kill`, ему не нужно ни согласование, ни новые поля.

**Решение Q3** остаётся: П3 — отдельный change `[client]` `add-client-terminal-process-tree` с общим пакетом `codelab_process_io` (ADR-0002; потребители `codelab_agent_io` и `codelab_client_io`; правило сторожа, allowlist, граф `README.md`, строка `AGENTS.md` §5 — в том change). Временная мера «агент завершает дерево по `pid`» не берётся.

**Пересмотрено 2026-12-13, решение пользователя:** П3 больше не ворота этого change (прежней итерации 2 Г на терминале клиента нет, D16). Для модели A он по-прежнему нужен ради JOB-3 и остаётся рекомендованным отдельным change.

### D11. Пакеты, зависимости, сторож, граф

- Новых пакетов нет (ADR-0002).
- `codelab_agent_core` `[agent]`:
  - модель A: `BackgroundOutputSource` в порту, путь `stream` в `JobManager`, экспорт текста заметки о потере;
  - модель B: доступ хоста к задачам сессии (D15), `JobKillReason.user` и его текст уведомления, `killedBy: "user"` в записи `job`.
- `codelab_agent_acp` `[agent]`:
  - модель A: согласование `terminalEvents`, `_meta` в `terminal/create`, реестр потоков в `ClientRequests`, `_codelab/terminal/*` в `_onNotification`;
  - модель B: согласование `background`, `_meta.codelab.background` в проекции, отправитель потока на сессию (курсор по кольцу, объединение), догон после `session/load`, запрос `_codelab/background/kill`.
- `codelab_embedded` `[agent]`: кода не меняет; тесты модели B над встроенным агентом.
- `codelab_client_acp` `[client]`:
  - модель A: ключ `terminalEvents`, порт `TerminalProcessHandle` с потоком байт, отправка уведомлений;
  - модель B: ключ `background` (объявляется только по решению хоста, D17), маршрутизация `_codelab/background/output|exit` сырыми `params` (образец `UsageNotification`), запрос `_codelab/background/kill`.
- `codelab_client_core` `[client]`: представление вывода фоновой задачи (D17): выбор источника, идемпотентный буфер по `offset`, простой текст без escape-последовательностей, действие «остановить».
- `codelab_client_io` `[client]`: `IoTerminalProcessRunner` отдаёт поток байт (модель A).
- `apps/codelab_desktop` `[desktop]`: живой вывод и кнопка остановки в карточке вызова `exec` (Q9); цвета SGR — Q9a.
- `apps/codelab_cli` `[client]`: правило пропуска драйвера (D8); показ — Q10.
- `codelab_acp_testing` `[protocol]`: фикстуры. `codelab_acp_protocol` не меняется: `_meta` у `CreateTerminalRequest`, `CreateTerminalResponse`, `ToolCallUpdate` и `ToolCall` уже есть; расширения CodeLab разбираются вне пакета (`docs/architecture/acp-boundary.md`).
- Направление зависимостей прежнее, клиенты не импортируют `package:codelab_agent_*`. Новых импортов между пакетами нет — правила сторожа в `codelab_architecture_tests/test/support/rules.dart` не нужны, граф в `README.md` не меняется. Allowlist ядра (PKG-2) и `pubspec.yaml` не меняются.
- `codelab_client_acp`, `codelab_client_core`, `codelab_agent_acp`, основной барель `codelab_embedded` остаются web-безопасными: новый код — чистый Dart. На web процессов нет, фона нет, поток не идёт.

### D12. Удалённый агент: где исполняется фон и как вывод попадает в UI

Решение пользователя (2026-12-12): сторону исполнения задаёт флаг `--local-exec` при запуске агента (`add-agent-remote-exec`), а не сессия и не объявление клиента. **Дополнено 2026-12-13, решение пользователя:** вывод фона на машине агента показывается в UI моделью B.

| Запуск агента | Клиент | Где идёт процесс | Env, `kind` | Вывод агенту | Вывод в UI клиента | Отключение клиента | Сбой владельца |
|---|---|---|---|---|---|---|---|
| `serve --ws --local-exec`, `serve --stdio --local-exec` | любой | машина агента | `LocalExecutionEnv`, `kind: local` | пайпы | модель B, если согласован `background`; иначе только `job_output` модели | `--ws`: ход отменён, сессия открыта, задачи работают, `session/load` нового соединения возвращает их и догоняет поток (D14). `--stdio`: конец процесса, задачи остановлены | восстановление по `pid` на машине агента |
| `serve --ws`/`--stdio` без `--local-exec` | объявил `terminal` | машина клиента | `AcpClientBackgroundEnv`, `kind: terminal`, `pid` — `null` | `terminalEvents` согласован — поток (D4); иначе опрос (D5) | модель A: свой терминал клиента по `terminalId` (D17) | задачи — `lost` | `unknown` (Q4) |
| то же | не объявил `terminal` | — | — | — | — | фона нет: `acp.session.background_off` | — |
| встроенный агент `embedded-*` | любой | машина пользователя, процесс агента | `localEnv`, `kind: local` | пайпы | модель B, если согласован `background` | закрытие клиентского конца → остановка задач (как сейчас) | восстановление по `pid` |

- Флаг общий для `fs/*` и `terminal/*`: смешанного режима «файлы у клиента, фон у агента» нет.
- Удалённому агенту с собственным рабочим каталогом `--local-exec` нужно указывать явно, вместе с `--workspace-root`. Агент сторону исполнения сам не угадывает (D2 `add-agent-remote-exec`).
- Под `--local-exec --ws` сервер слушает только loopback; удалённый клиент — через `ssh -L`, обратный прокси с TLS или `ssh host codelab-agent serve --stdio --local-exec` (D3 `add-agent-remote-exec`). Модель B работает по любому из этих транспортов: поток — обычные кадры соединения.
- Согласование `terminalEvents` от режима исполнения не зависит: под `--local-exec` ключ может быть согласован, но агент не отправляет `terminal/create`. Уведомление `_codelab/terminal/*` без запроса имеет неизвестный `stream` и игнорируется. Регрессионный тест — задача 2.10a.
- Требование `add-background-jobs` «Проекция фоновых команд» больше **не** переписывается этим change (прежний MODIFIED снят вместе с `backgroundViaClientTerminal`): пункт «при `localEnv` `terminal/*` клиенту не отправляются» остаётся верным.

**Где это гарантируется в коде.** Сверено с `15d2327e`. `agent_server.dart:637-664` — ветка `localEnv` в `_Connection._wire`: env сессии — `localEnv(cwd)` целиком, `clientEnv` не создаётся, выход до выбора `AcpClientBackgroundEnv`. `assemble.dart:145-146` — `localEnv` только для `embedded-*`. `agent_host.dart:467-482` — бинарь без `localEnv` до задачи 7.1 `add-agent-remote-exec`. `session_bridge.dart:647-665` — `detach` при `Duration.zero` отменяет только ход.

### D13. Две модели владения фоновым процессом

Решение пользователя 2026-12-13.

| | Модель A — терминал клиента | Модель B — процесс у агента |
|---|---|---|
| Владелец процесса | клиент (`terminal/create`) | агент (`LocalExecutionEnv`) |
| `kind` задачи | `terminal` | `local` |
| Когда | `serve` без `--local-exec`, клиент объявил `terminal` | встроенный агент; `serve --local-exec` |
| Вывод агенту | `_codelab/terminal/*` (D4) или опрос (D5) | пайпы процесса |
| Вывод в UI | свой терминал клиента по `terminalId` | `_codelab/background/output` агент → клиент (D14) |
| Выход в UI | свой терминал клиента | `_codelab/background/exit` (D14) |
| Остановка из UI | `_codelab/background/kill` (D14) — через агента | `_codelab/background/kill` |
| Привязка к карточке | блок `terminal` в `content` и `_meta.codelab.background` | `_meta.codelab.background` |
| Ввод, resize | нет (ACP `terminal/*` не даёт) | нет (D18) |
| Клиент без расширения | видит блок `terminal` (если умеет), агент — опрос | только `job_output` модели в ленте |

Модель выбирает не клиент и не UI, а место исполнения: агент запускает процесс там, где задаёт хост (D12). Клиент узнаёт модель по `_meta.codelab.background.kind` (D17).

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

`kind: "terminal"` идёт рядом с блоком `terminal` в `content`: вывод клиент берёт из своего терминала, а `jobId` нужен для остановки.

**Уведомления агент → клиент** (только для `kind: local`):

```json
{"jsonrpc":"2.0","method":"_codelab/background/output",
 "params":{"sessionId":"…","toolCallId":"call_5","jobId":"job_…","offset":0,"text":"…"}}
{"jsonrpc":"2.0","method":"_codelab/background/exit",
 "params":{"sessionId":"…","toolCallId":"call_5","jobId":"job_…","state":"killed",
           "killedBy":"user","exitCode":null,"signal":"SIGTERM","outputBytes":18342}}
```

- `offset` — позиция начала `text` в байтах UTF-8 вывода задачи: та же позиция, что у `JobManager` (D7 `add-background-jobs`). `text` — целые символы.
- `state` — `exited`, `killed` или `timed_out` (у локальной задачи `lost` не бывает); `killedBy` — при `killed`; `exitCode`, `signal` — как в записи `job`; `outputBytes` — полный объём вывода.
- **Порядок.** Первое `output` задачи уходит после кадра с `_meta.codelab.background` этой задачи; `exit` — после последнего `output` задачи и не раньше итоговой записи `job` (`JobSettled`). Порядок держит одна исходящая очередь соединения (ACP-3).
- **Объединение и предел.** На задачу и соединение — не чаще одного `output` в 50 мс по `Clock` агента и не больше 64 КиБ `text`. Отправитель держит только курсор `sent` и читает из кольца `JobManager` (D15). Если кольцо вытеснило позицию `sent`, отправитель переходит к началу кольца: в следующем `output` `offset > sent`, и клиент видит пропуск. Память агента не растёт сверх кольца, критичных событий поток не содержит: `exit` не отбрасывается никогда (`streaming.md` §14).
- **Чужая сессия.** Поток сессии идёт только соединению, к которому сессия сейчас привязана (`SessionBridge.sink`).

**Переподключение и догон (`AGENTS.md` §9).**
- Поток — только наблюдение. Разрыв соединения задачу не трогает (модель B); курсоры соединения выбрасываются.
- После ответа на `session/load` (сессия привязана к этому соединению) агент для каждой задачи сессии, которую держит `JobManager` (`kind: local`, работающей или завершённой в этом процессе), шлёт вывод с начала кольца кусками по правилам выше, затем `exit`, если задача завершена. Задачи, известные только по журналу (завершены до перезапуска агента, `interrupted`), потока не получают: их итог несёт `state` в `_meta.codelab.background` реплея.
- После `session/new` догона нет: задач ещё нет.
- Двойной подписки нет: у сессии один `sink`, при `reattach` курсоры строятся заново.

**Запрос клиент → агент** `_codelab/background/kill` `{sessionId, jobId}` → `{"state": "<wire>"}`:
- работает для задач обеих моделей: `JobManager.kill(jobId, JobKillReason.user)` — дерево у `local`, `terminal/kill` и `terminal/release` у `terminal`;
- ответ — после остановки (не дольше `killTimeout`): `{"state": "killed"}`; задача уже завершена — её состояние без действий (идемпотентно); гонка с `job_kill` модели — побеждает первый, второй получает уже итоговое состояние;
- допустим во время хода и вне его; разрешения не спрашивает: это действие пользователя, уменьшающее, а не расширяющее то, что делает агент;
- ошибки: расширение не согласовано — `-32601`; сессия не привязана к этому соединению — `-32002`; `jobId` не из задач сессии в памяти или неверная форма — `-32602` с `data.codelab.reason: "unknownJob"` или без причины для формы;
- лог `acp.background.kill` (info: `session_id`, `job_id`, `state`).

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

**Почему обёртка, а не методы `AgentSession`.** Четыре связанных метода одной ответственности; `null` без фонового режима выражает «у сессии нет задач» одним значением (§13: стабильная граница пакета, не «на вырост»). Имя без `Manager`/`Service`.

**Альтернативы.**
- (а) Вывод задач в `Agent.emit` (событие `JobOutput`). Отвергнуто: `emit` ждёт подписчиков (журнал, D13.3); каждый кусок вывода шёл бы через писатель и всех подписчиков.
- (б) `Stream<JobOutputChunk>` с данными. Отвергнуто: без обратного давления копит память у медленного соединения.
- (в) Публичный `AgentSession.jobs` → `JobManager`. Отвергнуто выше.

### D16. Прежняя итерация 2 варианта Г (встроенный агент на терминал клиента) снята

**Принято — решение пользователя 2026-12-13 (Q8):** встроенный агент и `serve --local-exec` используют модель B; прежняя итерация 2 снимается целиком; модель A остаётся для внешних агентов без `--local-exec`.

**Почему.**
1. Потребность (2) — вывод процесса на машине агента — моделью A не решается вовсе, значит модель B нужна в любом случае. Встроенный агент — частный случай той же ситуации: процесс у агента.
2. С B встроенному агенту не нужен терминал клиента: пользовательская ценность прежней итерации 2 (живой вывод) достигается без переноса процесса.
3. Снимаются ворота и цена прежней итерации 2:
   - П2 (окружение с секретами клиента) — процесс остаётся на allowlist ENV-6;
   - П3 (дерево процессов) — `LocalExecutionEnv` уже завершает дерево (JOB-3);
   - Q6 (песочница записи) — процесс остаётся под будущей песочницей;
   - два режима фона встроенного агента (Q2) — остаётся один;
   - `backgroundViaClientTerminal`, обёртка env, `cwd` вне корня, `pid` клиента в журнале, правка восстановления — не нужны;
   - регрессия Reconnect (`killed` → `lost`) не наступает.
4. ACP не нарушается: встроенный агент по-прежнему не шлёт `fs/*` и `terminal/*` (embedded-agent «Локальное исполнение и containment» без изменений).

**Возражения (изложены честно).**
- **Цель «один интерфейс, как ACP» (запрос 2026-12-12) не достигается:** путей вывода в UI два (свой терминал клиента и поток агента). Ответ: потребность (2) показывает, что один `terminal/*` её и не мог достичь; единым остаётся представление в клиенте (D17) и путь остановки (D13).
- **Два расширения в противоположных направлениях** (`terminalEvents` и `background`) — больше контрактов и фикстур. Ответ: у них разные владельцы процесса; общий у них только формат `offset` и пределы объединения. После B ценность итерации 1 — только задержка вывода и выхода для модели у `serve` без `--local-exec`; поэтому она идёт второй итерацией и может быть отложена (Q12).
- **Нагрузка на UI-isolate** у встроенного агента: поток идёт через `InProcessAcpLink` с копированием JSON. Ответ: ≤ 64 КиБ на 50 мс на задачу, `max_running` 4; та же оценка, что у итерации 2 с потоком.
- **Модель B только просмотр.** Ответ: модель A через ACP `terminal/*` тоже не даёт ввода и resize; потери нет.
- **UI нужно строить в любом случае:** клиент сейчас не показывает и блок `terminal`. Это работа `[client]`/`[desktop]` для обеих моделей (D17).

Возражений, которые перевешивают, не найдено.

**Что снимается в артефактах change:** задачи прежней итерации 2 Г (бывшие 2.1–2.17), требование `agent-acp-server` «Фон через терминал клиента при локальном исполнении хоста», MODIFIED «Проекция фоновых команд», MODIFIED `agent-runtime` «Capability backgroundJobs» (`{acp-terminal, local}` → остаётся `{local}`), MODIFIED `embedded-agent` «Локальное исполнение и containment» и «Встроенный агент останавливает фоновые задачи», ADDED «Фоновые команды встроенного агента через терминал клиента», пункты `agent-sessions` о `pid` у `kind: terminal` и восстановлении такой записи, фикстура `acp/tool-exec-background-embedded`. Предусловия П2 и П3 больше не ворота.

### D17. Клиент: источник вывода для UI и привязка к карточке

Представление живёт в `codelab_client_core` (владелец клиентского состояния; Cubit-ы app только отображают его), UI получает готовую модель.

**Выбор источника для вызова `exec`** (по кадрам вызова, без разбора текста):

| Что пришло в кадрах вызова | Источник вывода | Остановка из UI |
|---|---|---|
| `_meta.codelab.background.kind: "local"` | поток `_codelab/background/*` по `jobId` | `_codelab/background/kill` |
| `_meta.codelab.background.kind: "terminal"` и блок `terminal` | свой терминал клиента по `terminalId` (порт `TerminalProcessHandle`, поток байт итерации 2) | `_codelab/background/kill` |
| только блок `terminal` (агент без `background`) | свой терминал клиента по `terminalId` | нет: агент не согласовал остановку, а убийство терминала в обход агента запрещено (D13) |
| ничего из этого | живого вывода нет; итог — из ответа модели и `job_output` в ленте | нет |

**Идемпотентность у клиента** (`AGENTS.md` §9, `streaming.md` §6–§8):
- состояние вывода — на пару (`sessionId`, `jobId`): `received`, ограниченный буфер текста, признак выхода;
- дубль и перекрытие по `offset` отбрасываются, пропуск (`offset > received`) даёт типизированный элемент «вывод пропущен» — текст пометки локализует UI;
- `exit` применяется один раз; `output` после `exit` и события незнакомой или закрытой в клиенте сессии игнорируются; кадры прежнего поколения соединения отсеивает существующий `_bindTransport`;
- после `session/load` догон агента сливается с уже принятым по `offset` без удвоения;
- буфер — последние 1 МиБ на задачу (`streaming.md` §12–§13: владелец, предел, очистка при закрытии сессии в клиенте); отрезанное начало — тот же элемент «вывод пропущен».

**Без маскирования** (решение пользователя 2026-12-13, Q13). Текст показывается как есть, `SecretRedactor` к нему не применяется — так же, как к терминалу клиента модели A и терминалу пользователя (`integrated-terminal`). Буфер и `offset` — по исходным байтам. Риск и компенсация — D18.

**Объявление.** `codelabClientExtensionsMeta` получает ключ `background` только по флагу хоста. Desktop включает его вместе с UI (задача 1.17); CLI его не объявляет (решение пользователя 2026-12-13, Q10). Так агент не шлёт поток клиенту, который его не покажет.

**Место показа в UI — карточка вызова `exec` в ленте** (решение пользователя 2026-12-13, Q9). Карточка вызова, запустившего задачу, показывает живой вывод, пропуски, состояние выхода и кнопку «Остановить», если действие доступно. Карточку и представление связывает `_meta.codelab.background.jobId` кадров этого вызова (для модели A без `background` — `terminalId` блока `terminal`). Вкладка панели Terminal (`integrated-terminal` остаётся только для PTY пользователя) и раздел будущей доски для этого не используются. Цвета SGR — открытый подпункт Q9a; до ответа — простой текст по D18.

### D18. Безопасность и ограничения модели B

- **Только просмотр и остановка.** Ввода (`stdin` фонового процесса закрыт, §17.9.3), resize и PTY нет. Методов `_codelab/background/input|resize` версия 1 не вводит.
- **Остановка** — только задач сессии, привязанной к этому соединению (D14). Разрешения не нужны: действие сужает работу агента. Решение одного `jobId` к другому не применяется (§10).
- **Секреты.**
  - Окружение процесса — allowlist ENV-6: секреты агента (`CODELAB_SECRET_*`, ключи провайдеров) в процесс не попадают, вывести их он не может.
  - Логи `acp.background.*` и `job.*` — без текста вывода, команды и `cwd` (§16). Кадры `_codelab/background/*` в инспекторе подчиняются существующей политике payload (`ProtocolPayloadPolicy`, `SecretRedactor`): в release полный payload не пишется.
  - Вывод не маскируется ни на проводе, ни при показе в UI (решение пользователя 2026-12-13, Q13): это тот же вывод, что видит модель и что несёт `tool_call` обычного `exec` (R8-1); `offset` считается по исходным байтам; модели A и B показываются одинаково.
  - **Принятый риск:** секреты, которые выведет сам процесс (например, `cat .env`, отладочная печать токена), попадают в UI как есть. Компенсация: окружение процесса — allowlist ENV-6, поэтому секреты агента процесс вывести не может; пользователь видит то же, что увидел бы, запустив команду в обычном терминале. Логи и диагностика текста вывода не содержат (выше).
- **Пределы.** 64 КиБ на уведомление, не чаще 50 мс на задачу и соединение, курсор по кольцу без очереди (D14); клиентский буфер 1 МиБ на задачу (D17). Пределы — константы версии 1, а не ключи конфигурации: проектный слой недоверенной папки на них не влияет.
- **Недоверенный проект и недоверенный вывод.**
  - Запуск фоновой команды в недоверенной папке проходит политику разрешений, как и сейчас (JOB-1); модель B её не обходит и новых действий агенту не даёт.
  - Вывод — данные процесса, недоверенные для клиента: клиентское ядро отдаёт UI простой текст; управляющие символы C0/C1, кроме `\n` и `\t`, и escape-последовательности (OSC 52, OSC 8, движение курсора) не исполняются. Цвета SGR в этом change не показываются (решение пользователя 2026-12-13, Q9a).
  - Данные агента клиент проверяет по форме: `offset` — целое ≥ 0, `text` ≤ 64 КиБ, известные `sessionId` и `jobId`; иное — игнорируется с диагностикой без текста.
- **Forward compatibility.** Неизвестные поля уведомлений и `_meta.codelab.background` игнорируются; новые `state` клиент показывает как «завершено»; новая версия — новое значение `version`.

### D19. Согласование с доской `add-subagent-board`

Резерв доски содержит `_codelab/jobs/kill` (`killedBy: user`) и `_codelab/jobs/output` (`offset`, `tail`), а также `_meta.codelab.job: {id, state, exitCode}` на `tool_call_update` по `JobSettled` (§17.9.11). Модель B вводит раньше остановку пользователем и поток вывода. Два метода на одно действие неоднозначны (ACP-2; образец — коллизия `rename`, D16 change `add-session-management-actions`).

**Принято — решение пользователя 2026-12-13 (Q14):** одно действие — один метод.
- Остановку задачи пользователем доска делает через `_codelab/background/kill`; `_codelab/jobs/kill` из резерва снимается. `reason: "drain"` для headless добавляется позже необязательным параметром без смены версии.
- Хвост вывода доска берёт из потока `_codelab/background/output` (у `kind: local`) или из терминала клиента (у `kind: terminal`); `_codelab/jobs/output` остаётся в резерве только для чтения с произвольной позиции, если он понадобится.
- Итог задачи для строки доски — `_codelab/jobs/update` (снимки), для карточки — `_codelab/background/exit` и `state` реплея; `_meta.codelab.job` доска пересматривает сама.

Согласование отмечено в §13.12 рядом с резервом (записано 2026-12-13): резерв `add-subagent-board` нужно скорректировать — убрать `_codelab/jobs/kill`. Сам change `add-subagent-board` этот change не создаёт и не правит; корректировку резерва вносит он при создании (задача 0.3 этого change лишь фиксирует требование).

## Пересечения с активными changes

| Change | Пересечение | Решение |
|---|---|---|
| `add-background-jobs` (итерация 3 в `feature/add-background-jobs-terminal`) | внешний режим, `TerminalMirror`, требования `agent-sessions` «Записи job…», `cli-scenario-driver` «Команда test-scenario»; `JobKillReason`; фикстура `acp/tool-exec-background-local` | П1: итерация 3 влита, `add-background-jobs` архивирован раньше этого change. MODIFIED написаны поверх его текста |
| `add-os-sandbox-decision` | окружение `terminal/create` | модель A, внешний режим; больше не ворота (D16) |
| `add-client-terminal-process-tree` (будущий, D10) | `terminal/kill` завершает дерево | модель A; больше не ворота (D16) |
| `add-exec-os-write-sandbox` | песочница в `LocalExecutionEnv` | модель B ею охватывается; блокировка прежней итерации 2 Г (Q6) снята вместе с ней |
| `add-agent-remote-exec` | `--local-exec`: `localEnv` у `serve` | фон `serve --local-exec` — `kind: local`, вывод в UI — модель B (D12); регрессионный тест — задача 2.10a; описание флага — в том change |
| `add-subagent-board` (папки ещё нет) | `_codelab/jobs/*`, `_meta.codelab.job`; «Kill» и хвост вывода задачи | имена этого change — `_codelab/terminal/*` и `_codelab/background/*`; одно действие — один метод: остановка через `_codelab/background/kill`, `_codelab/jobs/kill` из резерва доски убирается (D19, решение пользователя 2026-12-13, Q14) |
| `add-final-response-guardrails`, `add-interrupted-turn-resume` | меняют `agent-acp-server` «Расширения протокола этапа 4» | эта дельта перечень не трогает (ADDED-требования расширений); перечень — §13.12 (задача 0.3) |
| `add-terminal-keys-and-isolate` | терминал пользователя (PTY) | не пересекается: вывод фоновых задач показывается в карточке `exec`, а не в панели Terminal (Q9) |
| `harden-exec-cwd-tracking` | проверка критических путей | не меняется |

## Risks / Trade-offs

- **[Гонки и поздние события, модель A]** `stream` регистрируется до `terminal/create`; дубли и перекрытия снимает `offset`; `exit` один раз; разрыв — `lost`.
- **[Гонки и поздние события, модель B]** Первое `output` после кадра привязки, `exit` после последнего `output` и после `JobSettled` — одна исходящая очередь. Догон после `session/load` сливается по `offset`. Курсоры живут с соединением, у сессии один `sink`: двойной подписки нет. Гонка `_codelab/background/kill` ↔ выход процесса ↔ `job_kill` модели — побеждает первый переход `JobManager` (D4 `add-background-jobs`), остальные получают итоговое состояние.
- **[Отмена]** `session/cancel` задачи не трогает (JOB-3); поток идёт и вне хода. Ответ `_codelab/background/kill` ждёт остановки не дольше `killTimeout`.
- **[Поток dev-сервера]** Курсор по кольцу и объединение ограничивают и память, и число сообщений; часть вывода может быть пропущена в UI — клиент это показывает.
- **[Секреты в UI]** Вывод показывается без маскирования (решение пользователя 2026-12-13, Q13): секрет, выведенный процессом, виден в UI. Компенсация — окружение ENV-6 и равенство с обычным терминалом (D18); логи без текста.
- **[Нагрузка UI-isolate]** ≤ 64 КиБ на 50 мс на задачу через `InProcessAcpLink`.
- **[Два расширения]** Общие правила `offset` и объединения описаны один раз (`streaming.md`, задача 0.4).
- **[Пересечение с доской]** Снято решением Q14 (D19): один метод остановки; резерв доски корректируется при создании `add-subagent-board`.
- **[Forward compatibility]** Неизвестные ключи `_meta.codelab` и уведомления игнорируются (`15-Extensibility.md`). Чужой агент, получивший ключи клиента CodeLab, их игнорирует; агент CodeLab шлёт поток только после согласования.
- **[Web]** Процессов нет, фона нет.
- **[Allowlist ядра PKG-2]** Не меняется.

## Migration Plan

- **Итерация 1 (модель B).** Агент CodeLab начинает отвечать ключом `background`; клиент объявляет его только с UI (desktop — задача 1.17; CLI не объявляет, Q10). До этого поведение прежнее. Старый агент с новым клиентом: ключа нет, вывод — только `job_output`. Записи `job` не меняют формат, добавляется значение `killedBy: "user"` (оно уже есть в целевой схеме §17.9.10). Как его читает ядро до этого change (журнал, открытый старой версией после отката), не проверено: задача 1.3 закрепляет, что запись не теряется и открытие не падает; если старый разборщик падает на незнакомом значении — это риск отката, о нём сообщается пользователю до PR.
- **Итерация 2 (модель A).** Клиент CodeLab начинает объявлять `terminalEvents`, агент CodeLab — отвечать и просить поток. Старый клиент с новым агентом и новый клиент со старым агентом работают по опросу. Откат — откат PR.
- Временных флагов нет (ядро `AGENTS.md` §3 (г)).

## Решения по открытым вопросам

Решения Q1–Q7 — решение пользователя от 2026-12-12; пометка «пересмотрено 2026-12-13» — решение пользователя о модели B.

- **Q1. Вариант.** Решение пользователя (2026-12-12): вариант Г двумя итерациями. **Пересмотрено 2026-12-13, решение пользователя:** модель B (итерация 1) и Г для модели A (итерация 2); прежняя итерация 2 Г снята (Q8, Q12; D1, D16).
- **Q2. Встроенный агент и клиент без `terminal`.** Решение пользователя (2026-12-12): локальный запасной путь. **Пересмотрено 2026-12-13, решение пользователя:** локальный путь — единственный у встроенного агента при любом клиенте; capability `backgroundJobs` встроенных профилей остаётся `{local}` (D3, D16).
- **Q3. П3 — дерево процессов терминала клиента.** Решение пользователя (2026-12-12): отдельный change `[client]` `add-client-terminal-process-tree` с пакетом `codelab_process_io`; временной меры агента нет. **Пересмотрено 2026-12-13:** П3 больше не ворота этого change, остаётся нужным модели A (D10).
- **Q4. Сирота после сбоя app.** Решение пользователя (2026-12-12): у встроенного агента восстановление сохраняется; у `serve` без `--local-exec` — `unknown`. С моделью B встроенный агент восстанавливает свои `kind: local` задачи, как сейчас (D7).
- **Q5. Имя расширения модели A.** Решение пользователя (2026-12-12): `_codelab/terminal/output`, `_codelab/terminal/exit`, ключ `terminalEvents`. `_codelab/jobs/*` — за `add-subagent-board`. Имя модели B — `_codelab/background/*` (D14; принято вместе с Q8 и Q14, решение пользователя 2026-12-13).
- **Q6. Песочница записи.** Решение пользователя (2026-12-12): процесс терминала клиента вне песочницы — принято для модели A. **Пересмотрено 2026-12-13:** блокировка прежней итерации 2 Г снимается вместе с ней; модель B песочницей охватывается.
- **Q7. Время старта в расширении.** Решение пользователя (2026-12-12): не входит. Без изменений.
- **Q13. Маскирование показа вывода модели B.** Решение пользователя (2026-12-13): не маскировать — `SecretRedactor` к выводу в UI не применяется, как и у модели A и терминала пользователя. Остаются: логи без текста вывода (§16), простой текст без escape-последовательностей, пределы размера и частоты. Принятый риск и компенсация — D18.
- **Q9. Место показа вывода в desktop.** Решение пользователя (2026-12-13): карточка вызова `exec`, связь по `_meta.codelab.background.jobId`; не вкладка панели Terminal и не доска (D17). Цвета SGR — Q9a.

- **Q8. Прежняя итерация 2 варианта Г.** Решение пользователя (2026-12-13): снимается; встроенный агент и `serve --local-exec` используют модель B; ворота П2, П3 и Q6 к этому change не относятся (D16).
- **Q9a. Цвета SGR.** Решение пользователя (2026-12-13): в этом change не показываются — простой текст по D18.
- **Q10. Вывод в CLI.** Решение пользователя (2026-12-13): в этом change не показывается; CLI не объявляет ключ `background` (D17).
- **Q11. `pid` в `terminalEvents`.** Решение пользователя (2026-12-13): убран из версии 1; добавить позже можно необязательным полем без смены `version` (D4).
- **Q12. Порядок итераций.** Решение пользователя (2026-12-13): сначала модель B (итерация 1), поток модели A (`terminalEvents`) — итерация 2, может быть отложен (D1).
- **Q14. Остановка на доске.** Решение пользователя (2026-12-13): доска `add-subagent-board` останавливает задачи через `_codelab/background/kill`; `_codelab/jobs/kill` убирается из её резерва (D19).

## Open Questions

Открытых вопросов нет.
