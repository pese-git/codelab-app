# Фоновые команды: сквозной разбор подсистемы

Глава собирает в одном месте всё, что относится к фоновым командам: `exec` с `run_in_background`, задачи `job_*`, чтение вывода, остановку, исполнение через `terminal/*` клиента и завершение дерева процессов. Подсистема живёт в восьми пакетах, и по одному пакету её не понять: ядро держит задачи, `codelab_agent_acp` переводит их в запросы к клиенту, клиентский слой запускает процессы и показывает вывод, `codelab_process` убирает потомков.

Справочные факты (текст каждого инструмента, поля записи журнала, все ключи `jobs`) лежат в профильных главах и здесь не повторяются. Эта глава отвечает на три вопроса: как части связаны, почему решения приняты так и что делать, когда нужно изменить подсистему или найти в ней сбой.

Нормы — спецификации [`agent-tools`](../../../../openspec/specs/agent-tools/spec.md), [`agent-runtime`](../../../../openspec/specs/agent-runtime/spec.md), [`agent-sessions`](../../../../openspec/specs/agent-sessions/spec.md), [`agent-execution-env`](../../../../openspec/specs/agent-execution-env/spec.md), [`agent-acp-server`](../../../../openspec/specs/agent-acp-server/spec.md), [`embedded-agent`](../../../../openspec/specs/embedded-agent/spec.md), [`acp-terminal-client`](../../../../openspec/specs/acp-terminal-client/spec.md), [`acp-client-kit`](../../../../openspec/specs/acp-client-kit/spec.md), [`process-tree-termination`](../../../../openspec/specs/process-tree-termination/spec.md). Проектный документ — [§17.9 «Фоновые команды»](../../../../docs/architecture/proposals/agent-core/17-9-background-commands.md).

## Словарь

| Термин | Что значит |
|---|---|
| Фоновая задача (job) | процесс, запущенный `exec` с `run_in_background: true`. Живёт между ходами, но не дольше сессии. Идентификатор — `job_` и 8 символов `[0-9a-z]` |
| `kind` | где работает процесс: `local` (процесс агента на машине агента) или `terminal` (терминал клиента ACP, `terminal/create`). Поле `BackgroundProcess.kind` |
| `outputSource` | как вывод попадает в менеджер: `stream` (поток `chunks`, выход — `exited`) или `poll` (опрос `terminal/output`). Менеджер выбирает путь по нему, а не по `kind` |
| Модель A | процесс принадлежит клиенту (`kind: terminal`). Клиент сам показывает вывод по ACP-блоку `terminal` |
| Модель B | процесс принадлежит агенту (`kind: local`). Клиент видит вывод только через расширение CodeLab `background` |
| `exec: client` | значение события `acp.session.execution`: встроенный агент отдаёт `exec` и фон клиенту по `terminal/*` (модель A). Включается `execThroughClient`; app и `codelab` включают его всегда, кроме `test-scenario --agent embedded` (`scriptedEmbeddedAgentOpener`, `execThroughClient: false`) |
| `lost` | состояние задачи в терминале клиента, соединение которого разорвано |
| `interrupted` | запись журнала для задачи, которую агент потерял при сбое. Живой менеджер это состояние не ставит |

## Из чего состоит

На схеме — основные зависимости из `pubspec.yaml` (сплошные стрелки) и обмен кадрами ACP между сторонами (пунктир). Сторона агента и сторона клиента друг от друга не зависят: их связывает только протокол.

```mermaid
flowchart TD
  subgraph agent["Сторона агента"]
    core["codelab_agent_core: ExecTool, JobOutputTool, JobKillTool, JobManager"]
    aio["codelab_agent_io: LocalExecutionEnv.spawn, LocalProcessProbe, startHostProcess"]
    aacp["codelab_agent_acp: AcpClientBackgroundEnv, расширения terminalEvents и background"]
  end
  subgraph client["Сторона клиента"]
    cacp["codelab_client_acp: реестр terminal/*, снимки вывода"]
    ccore["codelab_client_core: BackgroundOutputs, stopBackgroundJob"]
    cio["codelab_client_io: IoTerminalProcessRunner"]
  end
  emb["codelab_embedded: мост, execThroughClient, hostProcessLauncher"]
  proc["codelab_process: ProcessTree"]
  aio --> core
  aacp --> core
  aio --> proc
  cio --> proc
  cio --> cacp
  ccore --> cacp
  cio --> ccore
  emb --> core
  emb --> aacp
  emb --> aio
  aacp -.->|"terminal/*, _codelab/*"| cacp
```

Кто за что отвечает:

| Часть | Файлы | Ответственность |
|---|---|---|
| Инструменты | `codelab_agent_core`: `lib/src/tools/builtin/exec.dart`, `job_output.dart`, `job_kill.dart`, `job_format.dart` | схема и текст результата для модели; порядок «отказ → `spawn` → `start`»; ограда вывода по доверию задачи |
| Владелец задач | `lib/src/jobs/job_manager.dart` | `JobManager` — единственный владелец процессов сессии: лимит слотов, состояния, срок жизни, порядок остановки (итог в журнал → уведомление → `release`) |
| Остановка процесса | `jobs/job_stopper.dart`, `jobs/job_deadline.dart` | внутренний `JobStopper`: `kill()` и дочитывание вывода в пределах `killTimeout`, затем `release()` — у терминала в том же сроке, у локальной задачи без срока; `JobDeadline` — срок на `Clock` |
| Состояние задач и удержание | `jobs/managed_job.dart`, `jobs/job_store.dart`, `jobs/job_notice_queue.dart` | внутренние части `JobManager`: `ManagedJob` — изменяемое состояние одной задачи; `JobStore` — список задач, выданные `id`, ступени удержания вывода; `JobNoticeQueue` — очередь уведомлений и хвост вывода в них |
| Приём вывода | `jobs/job_output_sink.dart`, `jobs/terminal_poller.dart`, `jobs/terminal_mirror.dart` | сборка строк, кольцо `jobs.buffer_bytes` из сплошных байт, байтовые позиции, сжатие до хвоста; `TerminalPoller` — таймер и очередь опросов терминала, `TerminalMirror` — приращение между ответами |
| Порты | `lib/src/env/background_shell.dart` | `BackgroundShell`, `BackgroundProcess`, `BackgroundOutputSource`, `ExecExit`, `TerminalSnapshot` |
| Журнал и восстановление | `jobs/job_recovery.dart`, `session/records.dart` (`JobRecord`), `runtime/session_recovery.dart` (`recoverJobs`) | записи `job`, исход `interrupted`, уведомления из журнала |
| Доставка уведомлений модели | `runtime/session_job_notices.dart` | `SessionJobNotices`: `steer` идущего хода или место перед словами пользователя, подтверждение после записи, без потерь и дублей |
| Доступ хоста | `jobs/session_background_jobs.dart` | `list`, `lookup`, `contains`, `slice`, `outputChanged`, `stopByUser` — всё, что нужно адаптеру ACP |
| Локальный процесс | `codelab_agent_io`: `local_execution_env.dart` (`spawn`), `host_process.dart`, `process_probe.dart` | запуск, дерево процессов, проба для восстановления — [глава 02 `codelab_agent_io`](../../codelab_agent_io/doc/02-environment-and-processes.md#фоновый-запуск-spawn) |
| Терминал клиента | `codelab_agent_acp`: `acp_client_env.dart` (`AcpClientBackgroundEnv`), `terminal_events.dart`, `client_shell_overlay_env.dart` | `terminal/create`, `kill`, `release`, приём потока `_codelab/terminal/*` |
| Вывод и остановка из UI | `codelab_agent_acp`: `background_extension.dart`, `session_bridge.dart`, `agent_server.dart` | метка задачи в вызове, поток `_codelab/background/*`, запрос `_codelab/background/kill` |
| Клиентская половина | `codelab_client_acp` (реестр терминалов), `codelab_client_io` (`IoTerminalProcessRunner`), `codelab_client_core` (`background/`, `stopBackgroundJob`) | запуск процесса по `terminal/create`, снимок вывода, состояние карточки, кнопка «Stop» |
| Завершение дерева | `codelab_process` | `ProcessTree.snapshot` и `terminate` — [документ об алгоритме](../../codelab_process/doc/01-algorithm.md) |

## Принятые решения

Решения записаны в `design.md` пяти архивных changes. Здесь — то, что нужно знать, чтобы не сломать их при правке.

| Решение | Почему так | Где |
|---|---|---|
| Фон — параметр `exec`, а не отдельный инструмент | разрешения, критические шаблоны и «разрешить всегда» остаются одними; отдельный инструмент дал бы модели обход после отказа | [`add-background-jobs`, D2](../../../../openspec/changes/archive/2026-12-13-add-background-jobs/design.md) |
| Один владелец — `JobManager`; состояние меняется синхронно до первого `await` | первый переход выигрывает любую гонку (CON-005); процесс не остаётся без владельца ни на одном пути | `add-background-jobs`, D4 |
| Две фазы запуска: `startRefusal()` до `spawn`, `start()` после | не создавать процесс заведомо зря, но лимит перепроверяется, потому что между фазами был `await` | `add-background-jobs`, D4 |
| Задача не переживает сессию; `session/cancel` её не трогает | dev-сервер нужен между ходами; демоны без владельца запрещены (`AGENTS.md` §9, §12) | `add-background-jobs`, D5 |
| `job_output` и `job_kill` — уровень `read` | они видят только задачи своей сессии, запуск человек уже одобрил, остановка действие не расширяет | `add-background-jobs`, D6 |
| Вывод — кольцо в памяти, позиции в байтах UTF-8, курсор модели | ограниченная память, стабильные `next_offset`, чтение не теряет вывод при усечении | `add-background-jobs`, D7 |
| Кольцо — сплошные байты, а не объект на строку | объект на строку стоил около 80 байт кучи: на коротких строках (`yes`) кольцо 1 МиБ занимало десятки мегабайт, а `jobs.buffer_bytes` не ограничивал память | `bound-background-job-memory`, D2 |
| Три ступени удержания вывода: полное кольцо, хвост 16 КиБ, забытая задача | память вывода всей сессии выводится из `jobs.max_running` и не растёт с числом завершённых задач | `bound-background-job-memory`, D3, D8 |
| Уведомление ставит менеджер, удаляет `SessionJobNotices` после `MessageEnded` | недоставленное уведомление не теряется; агент ход сам не начинает (SUB-13) | `add-background-jobs`, D8 |
| Вывод не маскируется, логи без команды, `cwd` и вывода | фон ведёт себя как обычный `exec`; команда и вывод могут нести секреты | `add-background-jobs`, D9 |
| Журнал `job` и восстановление по пробе процессов | после сбоя агента процесс-сирота опознаётся парой (pid, время старта) и завершается только при доказательстве | `add-background-jobs`, D13 |
| Терминал клиента — тот же порт `BackgroundShell`, `kind: terminal` | модель видит одни и те же `exec`, `job_output`, `job_kill` | `add-background-jobs`, D15 |
| Две модели владения процессом (A и B) | процесс клиента клиенту виден по ACP сам; процесс агента клиенту не виден, ACP способа нет, поэтому нужно расширение | [`stream-background-job-output`, D13](../../../../openspec/changes/archive/2026-12-16-stream-background-job-output/design.md) |
| Поток `terminalEvents` вместо опроса, опрос — запасной путь | нет задержки до `jobs.poll_interval` и нет JSON до `jobs.buffer_bytes` на каждом опросе; чужие клиенты по-прежнему работают | `stream-background-job-output`, D4–D6 |
| Остановка из UI идёт через агента в обеих моделях | иначе агент увидел бы сигнал, а не остановку пользователем: модель не получила бы `stopped by the user`, а лимиты и журнал считали бы иначе | `stream-background-job-output`, D13, D14 |
| Хост видит задачи через `SessionBackgroundJobs`, а не `JobManager` | у менеджера есть `start`, `acknowledgeNotice`; хост наблюдает за задачами и может остановить их по запросу пользователя. Сигнал `outputChanged` без данных: медленный клиент не копит память | `stream-background-job-output`, D15 |
| Встроенный агент запускает процесс по `terminal/*`, но процесс стартует раннер хоста, а не запуск по умолчанию: `IoTerminalProcessRunner` с внедрённым запуском хоста (`hostProcessLauncher`) | иначе процесс унаследовал бы окружение приложения, а оно содержит значения для ключей провайдеров (ENV-6, приоритет 1) | [`show-embedded-exec-output`, D1, D4, D7](../../../../openspec/changes/archive/2026-12-16-show-embedded-exec-output/design.md) |
| Файлы — локально, команды — через клиента (`ClientShellOverlayEnv`) | клиент показывает терминал, а файлы и containment остаются у агента | `show-embedded-exec-output`, D2 |
| Локальное исполнение при обязательной песочнице, на Windows и без `terminal` у клиента | песочницу записи нельзя передать через `terminal/create`; на Windows у env клиента нет оболочки по стилю хоста | `show-embedded-exec-output`, D2, D12, D13 |
| Снимок вывода терминала — состояние ядра клиента, а не виджета | только ядро клиента знает, какой кадр живой, и отбрасывает поздние события | [`show-terminal-output-in-tool-call`, D1, D5, D10](../../../../openspec/changes/archive/2026-12-15-show-terminal-output-in-tool-call/design.md) |
| Новый пакет `codelab_process`, без стороны | завершение дерева нужно и клиенту, и агенту; пакет — лист графа | [`add-client-process-tree-termination`, D1](../../../../openspec/changes/archive/2026-12-16-add-client-process-tree-termination/design.md) |
| Один проход `SIGTERM`, общий срок, повторный снимок перед `SIGKILL`; пара (pid, время старта) | сначала родитель — дети уйдут к init и выпадут из обхода; pid мог быть переиспользован | `add-client-process-tree-termination`, D2, D7 |
| Отказ снимка не бросает исключение | корень всё равно получает `SIGTERM` и `SIGKILL`; потомков без сверки не трогаем | `add-client-process-tree-termination`, D5 |

## Как это работает

### Когда у сессии есть фон

`AgentRuntime` решает один раз при открытии корневой сессии. Фон включён, если одновременно:

1. в профиле хоста включены `HostCapability.backgroundJobs` и `shellExec`;
2. `jobs.enabled` не `false`;
3. env сессии реализует `BackgroundShell`;
4. `exec` в реестре — встроенный `ExecTool`.

Причина отказа пишется как `job.session_off` с `reason`: `config_disabled`, `env_unsupported` или `exec_replaced` (`_backgroundOffReason` в `lib/src/runtime/session_jobs.dart`). Если фон выключен профилем или нет `shellExec`, записи нет. У дочерних сессий (субагентов) фона нет никогда: `job_output` и `job_kill` не входят в набор ребёнка (`lib/src/subagents/child_tools.dart`, JOB-10).

Включённый фон меняет четыре вещи: в схеме `exec` появляется `run_in_background`, у `timeout` другой текст, в реестре регистрируются `job_output` и `job_kill`, в промпт добавляется секция `prompts/tools/exec_background.md`. Лимиты берутся из снимка `jobs`, взятого при открытии, поэтому `reloadConfig` открытую сессию не меняет.

### Запуск: обычный `exec` и фон

Модель выбирает режим параметром. Обычный `exec` держит ход до выхода процесса или таймаута (по умолчанию 120 с, не больше 3600 с). Автоматического перевода «обычный → фон» нет: после таймаута процесс убит, а текст результата подсказывает вызвать `exec` ещё раз с `run_in_background: true`.

```mermaid
sequenceDiagram
    participant model as Модель
    participant exec as ExecTool
    participant jm as JobManager
    participant env as Env сессии
    participant log as Журнал сессии
    Note over model,env: решение политики разрешений принято до execute, как у любого exec
    model->>exec: exec, run_in_background=false
    exec->>env: exec(command, ExecOptions: timeout, cancel, onOutput)
    env-->>exec: ExecResult или ExecError (timeout, aborted)
    exec-->>model: вывод и код выхода
    model->>exec: exec, run_in_background=true
    exec->>jm: startRefusal()
    jm-->>exec: null (слот свободен)
    exec->>env: BackgroundShell.spawn(command, BackgroundExecOptions)
    env-->>exec: BackgroundProcess
    exec->>jm: start(JobSpec, process)
    jm->>log: JobStarted, запись job running (durable)
    jm-->>exec: Ok(JobSnapshot)
    exec-->>model: Started background job job_xxxxxxxx
```

Что важно в порядке шагов (`ExecTool._startBackground`, `JobManager.start`):

- `startRefusal()` возвращает текст отказа, если сессия закрывается или занято `jobs.max_running` слотов. Процесс при этом не создаётся.
- `start()` повторяет проверку синхронно. При отказе он сам останавливает и отпускает процесс, id не выдаёт.
- Запись `running` попадает в журнал раньше результата `exec` (JOB-2): `start` ждёт `emit(JobStarted)`. Если агент упадёт сразу после запуска, у восстановления будет что искать.
- `timeout` фоновой команды — срок жизни задачи. Умолчание и предел — `jobs.max_duration`, а не 120 и 3600 с. Значение вне диапазона `1..max` исправляется с пометкой `[Note: timeout must be within 1..N seconds; using M.]`.

Пример вызова и результата. Идентификатор подставляет менеджер, здесь он условный:

```text
exec {"command": "flutter run -d macos", "run_in_background": true}
→ Started background job job_a1b2c3d4: flutter run -d macos. You will receive a notice when it exits. Use job_output to read its output and job_kill to stop it.
```

Ошибки этого пути — обычные результаты-ошибки, а не исключения: `Background commands are not available in this environment.` (нет менеджера или env без фона), `Background job limit reached: at most N run at once. Stop one with job_kill or wait for a notice.` (лимит), `Background commands are not available: the session is closing.` (закрытие).

### Чтение вывода: `job_output`

Вывод хранит `JobOutputSink`: процесс отдаёт сырые куски, а модели нужны целые строки и стабильные позиции. Строка без `\n` ждёт в остатке и сбрасывается при 4096 байтах или через 250 мс без новых кусков, чтобы был виден prompt dev-сервера. Кольцо `jobs.buffer_bytes` — одна кольцевая `Uint8List` без объекта на строку: ёмкость растёт удвоением от 4 КиБ до `jobs.buffer_bytes`, границы строк ищутся по `\n` в самих данных, а целые строки чанка кодируются в UTF-8 одним вызовом. Поэтому `jobs.buffer_bytes` ограничивает именно память кольца, а не число строк, и не зависит от их длины.

Вытеснение идёт с головы по такому правилу. Нужно освободить место до позиции `c`. Если ближайшее начало строки не дальше 4096 байт от `c`, начало кольца встаёт на него и строка вытесняется целиком. Иначе кольцо начинается ровно с `c`, сдвинутой до границы символа UTF-8: строка длиннее 4096 байт подрезается с головы, а не пропадает целиком. Недозаполнение кольца после вытеснения — не больше 4096 байт. Позиции — байты UTF-8 исходного потока, они не обнуляются при вытеснении.

```mermaid
sequenceDiagram
    participant model as Модель
    participant out as JobOutputTool
    participant jm as JobManager
    participant sink as JobOutputSink
    model->>out: job_output, id, wait_seconds
    out->>jm: lookup(id)
    out->>jm: read(id, offset, tailLines, wait, cancel)
    jm->>jm: у терминала в режиме poll: внеочередной опрос
    jm->>jm: ждать новый вывод, выход, срок или отмену
    jm->>sink: read(offset) или tail(N)
    sink-->>jm: JobOutputSlice: text, from, to, total, gaps
    jm-->>out: JobRead
    out->>out: усечение truncateHead, расчёт shownTo
    out->>jm: advanceCursor(id, shownTo), если не tail
    out-->>model: заголовок с next_offset и текст
```

Правила, которые легко сломать:

- `JobManager.read` курсор не двигает. Его двигает инструмент после усечения, и только вперёд: `next_offset` указывает на реально показанный конец, поэтому следующий вызов ничего не теряет.
- `tail` курсор не читает и не двигает. `offset` и `tail` вместе недопустимы (`preflight`).
- Хост (адаптер ACP) читает вывод через `SessionBackgroundJobs.slice` со своей позиции. Курсор модели он не трогает.
- Если позиция вытеснена из кольца, `job_output` пишет `[Note: output bytes a-b are no longer available.]`. Та же заметка предшествует хвосту у завершённой задачи со сжатым кольцом, а курсор модели, оказавшийся до начала хвоста, сдвигается за пропуск: вытесненный диапазон считается показанным.
- Что получает `job_output` и `job_kill` на каждой ступени удержания — в [таблице ниже](#память-вывода-ступени-удержания). Забытая задача для них — обычная неизвестная: `Unknown background job: <id>. Call job_output without id to list jobs.`; её нет и в списке без `id`.

Пример ответа (значения условные, формат из `job_output.dart`):

```text
job_output {"id": "job_a1b2c3d4", "wait_seconds": 10}
→ [job job_a1b2c3d4 running for 42.0 s; output bytes 0-118 of 118; next_offset=118]
  Launching lib/main.dart on macOS in debug mode...
  …
job_output {}
→ job_a1b2c3d4 running 57.3 s "flutter run -d macos"
```

Вывод задачи с `trust: untrusted` (сетевая команда по `isNetworkCommand`) инструмент сам огораживает `<untrusted-content source="exec">` после усечения (`jobResult`). Доверие вычисляется один раз при запуске.

### Остановка моделью: `job_kill`

```mermaid
sequenceDiagram
    participant model as Модель
    participant kill as JobKillTool
    participant jm as JobManager
    participant proc as BackgroundProcess
    participant log as Журнал сессии
    model->>kill: job_kill, id
    kill->>jm: lookup(id)
    kill->>jm: kill(id, model, cancel)
    jm->>jm: у терминала в режиме poll: внеочередной опрос
    jm->>jm: состояние running → killed, синхронно
    jm->>proc: kill()
    proc-->>jm: дерево остановлено (до 5 с)
    jm->>log: JobSettled, notice=false
    jm->>proc: release()
    jm-->>kill: JobSnapshot
    kill->>jm: read(id, tailLines 20)
    kill-->>model: Stopped background job, Last output
```

Если процесс вышел сам раньше вызова или истёк срок, `after.killedBy` не `model`, и ответ — `Background job <id> is not running (state: …).` Это гонка, а не ошибка: текст «Stopped» был бы неправдой. Уведомления о завершении после `job_kill` модели нет: итог она уже получила.

### Состояния задачи

```mermaid
stateDiagram-v2
  [*] --> running: JobManager.start
  running --> exited: процесс вышел сам, код или сигнал
  running --> killed: kill с причиной model, sessionClose или user
  running --> timedOut: истёк срок maxDuration
  running --> lost: терминал клиента потерян вместе с соединением
  exited --> [*]
  killed --> [*]
  timedOut --> [*]
  lost --> [*]
```

`JobState` (`lib/src/jobs/job_types.dart`) содержит ещё `interrupted`, но менеджер его не выставляет: он нужен для записи журнала после сбоя (см. ниже). Терминальные состояния не меняются, потому что `_settle` проверяет «ещё `running`?» и меняет состояние до первого `await`.

### Память вывода: ступени удержания

Состояния выше говорят, что случилось с процессом. Сколько памяти держит вывод задачи, определяет вторая ось — ступень удержания. Она меняется только у завершённых задач и не влияет на `JobState`.

```mermaid
stateDiagram-v2
  [*] --> full: start, кольцо до jobs.buffer_bytes
  full --> compacted: start другой задачи, колец полной ёмкости больше max_running
  full --> forgotten: завершённых больше 32, самая ранняя
  compacted --> forgotten: завершённых больше 32, самая ранняя
  forgotten --> [*]
```

| Ступень | Какие задачи | Память на задачу | Сколько |
|---|---|---|---|
| полное кольцо | работающие, останавливаемые и недавно завершённые | до `jobs.buffer_bytes` | вместе не больше `jobs.max_running` |
| сжатый хвост | завершённые, чьё кольцо сжато | не больше 16 КиБ (`JobManager.finishedTailBytes`) | вместе с полными не больше 32 завершённых |
| забыта | завершённые сверх 32 (`JobManager.maxFinishedJobs`) | ничего, кроме `id` в известных | без предела, десятки байт на `id` |

Правила:

- Сжатие идёт в `JobManager.start`, синхронно до регистрации новой задачи: пока колец полной ёмкости (с новой) больше `jobs.max_running`, сжимается кольцо самой ранней по `endedAt` завершённой задачи. Работающие и останавливаемые задачи не сжимаются: слот новой задачи уже проверен, поэтому подходящая завершённая найдётся. Сжатие пишет `job.output_compacted`.
- Забывание — одна идемпотентная функция удержания. Менеджер зовёт её при завершении остановки задачи, подтверждении уведомления, выходе процесса задачи со сбоем остановки и после чтения хвоста в `job_kill`; в `start` она не нужна. Забывается самая ранняя по `endedAt` завершённая задача, кроме закреплённых: той, чьё уведомление ещё в очереди (модели обещано `Use job_output to read more.`), и той, что держит слот (`job_kill` не смог остановить процесс, JOB-7: иначе лимит `jobs.max_running` обходился бы). Забывание пишет `job.forgotten`, `id` остаётся в известных, и менеджер не выдаст его снова.
- Константы 16 КиБ и 32 — не ключи конфигурации. Хвост больше хвоста уведомления (2 КиБ) и ответа `tail` в 20–40 строк, но меньше одного кадра `output` (64 КиБ): догон одним кадром. Число 32 совпадает с пределом клиента (`AcpClientApplication.maxReleasedTerminalOutputs`, [`codelab_client_core`](../../codelab_client_core/doc/07-transcript.md)): больше клиент всё равно не показал бы. Ядро от клиента не зависит, поэтому константа своя.
- При значениях по умолчанию (`max_running` 4, `buffer_bytes` 1 МиБ) кольца вывода сессии занимают не больше 4 МиБ полных колец и около 448 КиБ сжатых (28 хвостов по 16 КиБ), независимо от длины строк и числа задач. Плюс остаток строки без `\n` на работающую задачу и снимок на каждую задачу в памяти.

Что видят на каждой ступени:

| Обращение | Полное кольцо | Сжатый хвост | Забыта |
|---|---|---|---|
| `job_output` без `id` | строка задачи | строка задачи | строки нет |
| `job_output {"id"}` | вывод с курсора | заголовок, `[Note: output bytes a-b are no longer available.]`, хвост до 16 КиБ | `Unknown background job: …`, результат-ошибка |
| `job_output {"id","tail":N}` | последние строки | последние строки хвоста | как выше |
| `job_kill {"id"}` | `is not running (state: …)` | то же | `Unknown background job: …` |
| `SessionBackgroundJobs.contains` | `true` | `true` | `false` |
| `SessionBackgroundJobs.lookup` | снимок | снимок | `null` |
| догон после `session/load` | с начала кольца | с начала хвоста, `offset` больше 0 | не попадает |
| `_codelab/background/kill` | итоговое состояние | итоговое состояние | `-32602`, `unknownJob` |

Журнал и восстановление ступени не затрагивают: итоговая запись `job` пишется до уведомления и до сжатия, а восстановление читает только записи `running` и уведомления без `job_notice`.

Что получает модель при каждом исходе:

| Исход | Уведомление `job-notice` | Запись итога в журнал |
|---|---|---|
| `exited` | да | `exited` |
| `timedOut` | да | `timed_out` |
| `lost` | да | `lost` |
| `killed`, причина `model` | нет: итог показал `job_kill` | `killed`, `notice: false` |
| `killed`, причина `user` | да: `The background command was stopped by the user.` | `killed`, `killedBy: "user"` |
| `killed`, причина `sessionClose` | нет: доставлять некому | `killed`; уведомление придёт из журнала при следующем открытии |

### Уведомление о завершении

`JobManager` ставит уведомление в очередь (`pendingNotices`), `SessionJobNotices` (`lib/src/runtime/session_job_notices.dart`) доставляет его и подтверждает (`acknowledgeNotice`) только после того, как сообщение попало в транскрипт (`MessageEnded`). Обрыв хода уведомление не теряет.

- Идёт ход — `SessionJobNotices` передаёт сообщение в `steer`.
- Хода нет — уведомление ждёт, а `prompt()` вставит его перед словами пользователя (`takeLeading`). Агент ход сам не начинает.
- Сообщение — роль `user`, `origin: job_notice`. Блок `job-notice` составляет ядро и не огораживает, а хвост вывода (до 20 строк и 2048 байт) всегда идёт в `<untrusted-content source="exec">`: роль `user` весомее результата инструмента, и вывод даже доверенной команды не должен сойти за слова человека.

Текст формирует `formatJobNotice` (`lib/src/jobs/job_notice_text.dart`). Фразы статусов — контракт с моделью, их проверяют тесты.

### Исполнение через клиента: `exec: client`

Файлы встроенный агент читает и пишет сам, а `exec` и фон по умолчанию отдаёт клиенту. Решение принимает `AcpAgentServer` при открытии сессии (`session/new`, `session/load` не открытой сессии); первое сработавшее правило выигрывает:

```mermaid
flowchart TD
  start["открытие сессии, shellThroughClient включён"] --> r1{"requireLocalShell(cwd) = true?"}
  r1 -->|"да"| local1["exec: local, sandbox_required"]
  r1 -->|"нет"| r2{"хост Windows?"}
  r2 -->|"да"| local2["exec: local, host_shell_unsupported"]
  r2 -->|"нет"| r3{"клиент объявил terminal?"}
  r3 -->|"нет"| local3["exec: local, client_no_terminal"]
  r3 -->|"да"| client["exec: client, ClientShellOverlayEnv"]
```

Выбор пишется один раз на открытие как `acp.session.execution`. `requireLocalShell` задаёт хост; `codelab_embedded` её пока не задаёт, поэтому правило 1 не срабатывает. Подробности — [`codelab_agent_acp`, команды встроенного агента через клиента](../../codelab_agent_acp/doc/03-projection-and-client-requests.md#команды-встроенного-агента-через-клиента).

### Сторона исполнения в журнале

Событие `acp.session.execution` уровня `info` содержит `session_id` и появляется при создании моста через `session/new` или `session/load`. При повторной привязке моста запись не дублируется.

| Запуск | `exec` | `listing` |
|---|---|---|
| `serve --stdio` без флага | `client` | `local` |
| `serve --ws` без флага | `client` | `none` |
| `serve --local-exec` на обоих транспортах | `local` | `local` |
| Встроенный агент, команды через клиента | `client` | `local` |
| Встроенный агент, команды на хосте | `local` | `local` |

Поле `reason` появляется только при возврате к локальному исполнению с включённым `shellThroughClient` из-за требования песочницы (`sandbox_required`), Windows на хосте (`host_shell_unsupported`) или отсутствия терминала у клиента (`client_no_terminal`). Значение `exec: client` само по себе не гарантирует доступность фона.

С `--local-exec` на обоих транспортах агент запускает фон в `LocalExecutionEnv`, даже если клиент не объявил терминал.

Отдельно `codelab-agent serve --stdio` и `--ws` без `localEnv` дают сессии `AcpClientBackgroundEnv`, если клиент объявил `terminal` (тот же `AcpClientBackgroundEnv`, что лежит под `ClientShellOverlayEnv` при `exec: client`). Без `terminal` фона нет: `acp.session.background_off` с `reason: client_terminal_not_declared` и `job.session_off` с `reason: env_unsupported`.

#### Запуск фона в терминале клиента

```mermaid
sequenceDiagram
    participant jm as JobManager
    participant env as AcpClientBackgroundEnv
    participant cli as Клиент: реестр terminal
    participant run as Раннер процессов
    participant ui as Карточка вызова
    env->>cli: terminal/create: /bin/sh -c command, outputByteLimit, stream
    cli->>run: start(command, args, env, cwd)
    run-->>cli: процесс запущен
    cli-->>env: terminalId
    env-->>jm: BackgroundProcess, kind terminal, outputSource stream
    jm->>jm: start(): запись job running
    Note over env,ui: финальный tool_call_update вызова повторяет блок terminal
    cli-->>env: _codelab/terminal/output: stream, offset, text
    env-->>jm: chunks
    cli-->>ui: снимок вывода терминала
    cli-->>env: _codelab/terminal/exit
    env-->>jm: exited, ExecExit
```

- Агент просит поток, только если клиент согласовал `terminalEvents` (`terminalEventsConsent`): в `terminal/create` уходит `_meta.codelab.terminalEvents.stream`. Приёмник регистрируется до запроса: уведомление может прийти раньше, чем продолжение `await` ответа.
- `terminal/wait_for_exit` для фона не вызывается. Обычный `exec` через клиента, наоборот, идёт цепочкой `terminal/create → wait_for_exit → output → release` и убивает терминал по таймауту или отмене (`AcpClientExecutionEnv.exec`).
- Без согласия `terminalEvents` (`outputSource: poll`) менеджер ведёт `TerminalMirror`: опрашивает `terminal/output` по таймеру `jobs.poll_interval`, а также внеочередно перед `job_output` и перед остановкой моделью. Клиент отдаёт вывод целиком, поэтому приращение считается по длине и по якорю (последние ≤ 4096 байт переданного). Потеря начала даёт заметку `[Note: some output was dropped by the client terminal before this point.]` и лог `job.output_gap`.
- Разрыв соединения: `process.exited` завершается `ExecExit.lost()`, задача сразу получает `lost`, `terminal/*` после этого не уходят. Соединение может смениться при `reattach`, поэтому `AcpClientBackgroundEnv.spawn` запоминает запросы соединения, создавшего терминал.
- Блок `{"type":"terminal"}` в финальном `tool_call_update` вызова нужен потому, что `content` заменяет прежние блоки: без повтора клиент потерял бы живой вывод (`SessionBridge._takeTerminals`).

#### Процесс у агента (модель B) и расширение `background`

Если `exec: local` (Windows, нет `terminal`, обязательная песочница), процесс запускает сам агент, `kind: local`. Клиент его не видит, поэтому клиенту с согласием `background` (`_meta.codelab.background`, `version: 1`) агент шлёт:

- метку `_meta.codelab.background = {jobId, kind, state?}` в финальном `tool_call_update` вызова;
- `_codelab/background/output` — приращение вывода, не чаще одного раза в 50 мс на задачу и не больше 64 КиБ текста;
- `_codelab/background/exit` — итог, после последнего `output`, всегда.

`BackgroundOutputSender` держит только курсор на задачу и по сигналу `outputChanged` берёт срез из кольца: медленный клиент не копит память агента сверх `jobs.buffer_bytes`. Перед чтением среза и при очистке потоков отправитель вызывает `SessionBackgroundJobs.contains(id)`. Этот метод делегирует проверку `JobManager.contains(id)`. Менеджер проверяет наличие задачи в памяти без обращения к процессу и создания `JobSnapshot`. Если нужен сам снимок, используйте `lookup(id)`.

Пока работает таймер окна, менеджер может забыть задачу. Поэтому отправитель проверяет её заново при срабатывании таймера. Он также проверяет потоки при `started`, `settled` и `catchUp`. Срез забытой задачи он не запрашивает, поскольку `slice` для неизвестного идентификатора выбрасывает `StateError`. Неотправленный остаток вывода теряется. Если отправка разрешена, но `exit` завершённой задачи удержан до ответа на `_codelab/background/kill`, отправитель сохраняет поток до снятия удержания или сброса соединения. После снятия удержания он повторяет проверку. На активном соединении с разрешённой отправкой он удаляет поток и один раз передаёт `exit` по снимку `JobSettled`. Так состояние отправителя не растёт с числом задач сессии. После `session/load` отправитель «догоняет»: шлёт вывод с начала кольца (у сжатой задачи — с начала хвоста, `offset` больше 0), клиент сливает его с принятым по `offset` и показывает пропуск. Для задач `kind: terminal` отправитель вывода не ведёт: вывод показывает терминал клиента.

Протокол расширений — [`codelab_agent_acp`, главы 2 и 3](../../codelab_agent_acp/doc/03-projection-and-client-requests.md#расширение-background-вывод-и-остановка-фоновых-задач).

### Остановка пользователем

Кнопка «Stop» в карточке вызова доступна, когда `ToolCallView.canStopBackground` истинно. Остановка идёт через агента в обеих моделях.

```mermaid
sequenceDiagram
    participant ui as Карточка вызова
    participant ws as ClientWorkspace
    participant srv as AcpAgentServer
    participant br as SessionBridge
    participant jm as JobManager
    participant cli as Клиент: терминал
    ui->>ws: stopBackgroundJob(toolCallId)
    ws->>srv: _codelab/background/kill: sessionId, jobId
    srv->>br: stopBackgroundJob(jobId), удержать exit
    br->>jm: SessionBackgroundJobs.stopByUser(id)
    jm->>jm: running → killed, killedBy user
    jm->>cli: terminal/kill
    jm->>jm: уведомление в очередь для модели
    jm->>cli: terminal/release
    jm-->>br: JobSnapshot
    srv-->>ws: ответ: state killed
    Note over srv,ws: для kind local после ответа уходит _codelab/background/exit
```

`jobId` UI не знает: `ClientWorkspace.stopBackgroundJob` берёт его из метки вызова. Агент отвечает `-32601`, если расширение не согласовано, `-32602` для неверных параметров и неизвестной задачи (`data.codelab.reason: "unknownJob"`), `-32002`, если сессия неизвестна или привязана к другому соединению. Повторная остановка и остановка завершённой задачи возвращают итоговый снимок.

### Закрытие сессии, выход из приложения и дерево процессов

Задача не переживает сессию: `AgentSession.close` после отмены хода и закрытия субагентов вызывает `JobManager.closeAll`. Все `running`-задачи останавливаются параллельно с причиной `sessionClose`, не дольше 5 с (`killTimeout`) на задачу. После остановок `closeAll` отпускает кольца всех задач и очищает список. После этого `list()` возвращает пустой список, `contains(id)` — `false`, а `lookup(id)` — `null` для любого идентификатора. Для задачи в терминале клиента с опросом `terminal/release` завершает `exited` процесса пустым `ExecExit()`, иначе подписка на разрыв соединения держала бы менеджер, а через него закрытую сессию, до разрыва соединения; поздний `exited` снимок задачи не меняет. Такой же путь у `AgentRuntime.dispose` и у встроенного агента при Disconnect, Reconnect и выходе. Отсоединение клиента `--ws` сессию не закрывает: у сервера с `localEnv` локальные задачи продолжают работать, а задача в терминале клиента сразу становится `lost`.

Выход из app (Cmd+Q на macOS) обходит дерево виджетов, поэтому процессы закрывает `AppExitHandler`. Две ветки идут параллельно, порядка между ними нет:

```mermaid
sequenceDiagram
    participant os as Система
    participant exit as AppExitHandler
    participant life as CodeLabRootLifecycle
    participant app as AcpClientApplication
    participant run as Раннер клиента
    participant emb as Встроенный агент
    participant tree as ProcessTree
    os->>exit: onExitRequested
    exit->>life: closeRoot = dispose
    Note over life: упрощено: шаги cubits и workspace идут последовательно, шаг terminal — это `TerminalTabsCubit.closeAll` (вкладки терминала приложения: `hangUp`, через 3 с `kill`), отдельная ветка, не ACP terminal/*
    par ветка клиента
        life->>app: закрыть транспорт, затем dispose
        app->>run: handle.kill() каждому процессу terminal/*
        run->>tree: terminate
    and ветка встроенного агента
        life->>emb: закрыть агента, closeAll
        emb->>app: terminal/kill и release по InProcessAcpLink, kind terminal
        app->>run: kill
        emb->>tree: terminate, kind local
    end
    exit-->>os: AppExitResponse.exit, не позже exitTimeout 5 с
```

Обе ветки заканчиваются в `ProcessTree.terminate`. Порядок завершения дерева (POSIX):

1. Пока корень жив, снимается снимок потомков: одно чтение `ps -A -o pid=,ppid=,lstart=` не дольше 500 мс. Член дерева — пара (pid, время старта), а не pid.
2. Корень и потомки получают `SIGTERM` одним проходом.
3. Общий срок на всё дерево — 2 с от `SIGTERM`.
4. По сроку таблица читается ещё раз, выжившие получают `SIGKILL`.

На Windows пока корень жив вызывается `taskkill.exe /T /F /PID`, иначе корню — `Process.kill`. Отказ снимка (нет `ps`, ненулевой код, срок) исключения не бросает: корень останавливается, потомки без сверки не трогаются, а итог несёт `snapshot: failed`. Подробности и пределы (демонизация, `setsid`, NixOS) — [в документе пакета](../../codelab_process/doc/01-algorithm.md).

Выход из app ограничен: `AppExitHandler` ждёт `closeRoot` не дольше `exitTimeout` (5 с) и сброс журнала не дольше 500 мс. Не уложились — лог `app.exit_timeout` с именами незавершённых шагов, а ответ всё равно `exit`.

### Журнал и восстановление после сбоя

Менеджер пишет в журнал записи `job` (`JobRecord`): `running` при запуске (раньше результата `exec`) и итог при завершении (раньше постановки уведомления). Последняя запись с данным `jobId` по всем веткам выигрывает.

```mermaid
stateDiagram-v2
  [*] --> running: JobStarted, запись до результата exec
  running --> exited: итог процесса
  running --> killed: остановка
  running --> timed_out: истёк срок
  running --> lost: терминал клиента потерян
  running --> interrupted: при открытии сессии найдена сирота, исход в recovery
  exited --> [*]
  killed --> [*]
  timed_out --> [*]
  lost --> [*]
  interrupted --> [*]
```

`interrupted` пишет `SessionRecovery.recoverJobs` при `loadSession`, даже у сессии без фонового режима. Для каждой записи `running` ядро решает по порядку:

| Условие | Исход `recovery` |
|---|---|
| владелец записи (`ownerPid`) жив | запись не трогается, лог `job.recovery` с `action: owner_alive` |
| нет пробы, задача не локальная, другой `host`, нет `pid`, либо `pid` не больше 1 или равен pid агента | `unknown`, процесс не трогается |
| процесса с таким pid нет | `gone` |
| время старта не получено или не совпало с `procStart` | `left` без `pidConfirmed`: pid мог достаться чужому процессу |
| время совпало | дерево завершается; `killed`, если перепроверка доказала смерть, иначе `left` с `pidConfirmed: true` и `job.kill_failed` |

Модель получает уведомление `interrupted` с фразой `Its output is no longer available.` вместо хвоста. Журнал считается недоверенным входом (его мог подделать другой процесс), поэтому каждый шаг ограничен: не больше 64 записей `running` за открытие (`recoveryMaxRecords`), не больше 16 разных владельцев (`recoveryMaxOwners`), четыре задачи параллельно (`recoveryConcurrency`), завершение сироты до 7 с (`recoveryKillTimeout`), каждая проба до 5 с. Полный порядок, `ownerPid` и сценарии двух процессов на одном журнале — [глава 08](08-sessions-and-compaction.md#восстановление-после-сбоя).

Задача терминала клиента после сбоя получает `unknown`: терминал принадлежит клиенту, и агент его процесса не знает (`terminal/create` отвечает только `terminalId`). После закрытия соединения такая задача уже `lost`.

## Лимиты и таймауты

| Что | Значение | Где |
|---|---|---|
| одновременных задач | `jobs.max_running`: 4 по умолчанию, 1–16 | `JobsConfig`, схема |
| срок жизни задачи и предел `timeout` фона | `jobs.max_duration`: 8 ч по умолчанию, от 1 мин до 168 ч | `JobsConfig` |
| кольцо вывода одной задачи | `jobs.buffer_bytes`: 1 МиБ по умолчанию, 64 КиБ–16 МиБ; память кольца вместе со служебными структурами, ёмкость растёт по мере вывода | `JobsConfig` |
| колец полной ёмкости в сессии | не больше `jobs.max_running` (общий бюджет с работающими) | `JobManager` |
| хвост сжатого кольца завершённой задачи | 16 КиБ, `finishedTailBytes`, не ключ | `JobStore`, доступна как `JobManager.finishedTailBytes` |
| завершённых задач в памяти | 32, `maxFinishedJobs`, не ключ; самая ранняя забывается | `JobStore`, доступна как `JobManager.maxFinishedJobs` |
| порог вытеснения строки целиком | 4096 байт | `JobOutputSink` |
| период опроса терминала (режим `poll`) | `jobs.poll_interval`: 5 с, 1–60 с | `JobsConfig` |
| ожидание остановки одного процесса | `killTimeout`: 5 с (ENV-5) | `JobManager` |
| `wait_seconds` у `job_output` | 0–120 с | `JobOutputTool.parameters` |
| `tail` у `job_output` | 1–2000 строк | `JobOutputTool.parameters` |
| сброс строки без `\n` | 4096 байт или 250 мс тишины | `JobOutputSink` |
| хвост в уведомлении | 20 строк и 2048 байт | `JobManager` |
| хвост в ответе `job_kill` | 20 строк | `JobKillTool` |
| якорь зеркала терминала | 4096 байт | `TerminalMirror` |
| запросы к клиенту | `terminal/create` и `terminal/output` 30 с, `terminal/kill` и `terminal/release` 10 с | `AcpTimeouts` |
| поток `background` агент → клиент | не чаще одного `output` в 50 мс на задачу, до 64 КиБ текста | `background_extension.dart` |
| уведомление `terminalEvents` клиент → агент | `text` до 64 КиБ | `terminal_events.dart` |
| снимок вывода терминала в карточке | хвост до 65 536 символов, задаёт `terminalOutputTailLimit` (`terminal_output.dart`); освобождённых (`terminal/release`) терминалов хранится до 32 на сессию — `AcpClientApplication.maxReleasedTerminalOutputs` (`acp_client_application.dart`) | `codelab_client_acp` |
| дерево процессов | `SIGTERM`, общий срок 2 с, затем `SIGKILL`; чтение `ps` до 500 мс | `codelab_process` |
| выход из app | 5 с на закрытие и 500 мс на сброс журнала | `AppExitHandler` |

Ключи `jobs.*` и правила слоёв конфигурации — [глава 09](09-config-prompts-commands.md#фоновые-команды-jobs). `jobs.enabled` действует после перезапуска агента.

## Как работать с подсистемой

### Точки расширения

| Что нужно | Куда смотреть |
|---|---|
| новое место исполнения фоновых процессов | реализовать `BackgroundShell` и `BackgroundProcess` (`lib/src/env/background_shell.dart`); обёртки env (`BoundedEnv`, `ListingOverlayEnv`) пробрасывают порт, только если его реализует внутренний env (ENV-4). Выбрать `kind` и `outputSource`; `kill()` обязан быть идемпотентным и укладываться в 5 с, `release()` — вызываться ровно один раз |
| новое состояние или причина остановки | `JobState` и `JobKillReason` в `job_types.dart`, имена в журнале — расширения `JobStateWire` и `JobKillReasonWire`. `switch` в `formatJobNotice` и `jobStateWord` исчерпывающие: компилятор покажет места. Добавьте фразу в `job_notice_text.dart` и тесты |
| новый ключ `jobs.*` | схема и реестр настроек ядра ([глава 09](09-config-prompts-commands.md#фоновые-команды-jobs), [глава 11](11-extending.md)); значение попадает в `JobsConfig` и в снимок сессии |
| новая операция хоста над задачами | `SessionBackgroundJobs` (`session_background_jobs.dart`): добавляйте только наблюдение; владение (`start`, `acknowledgeNotice`) остаётся у менеджера |
| новое событие или метка для клиента | `codelab_agent_acp`: `session_bridge.dart`, `background_extension.dart`; рецепты — [глава 5 `codelab_agent_acp`](../../codelab_agent_acp/doc/05-extending-and-troubleshooting.md) |
| другой способ завершения дерева | `codelab_process`; потребители вызывают `ProcessTree.terminate`, срок и итог заданы пакетом |
| другое отображение вывода | `codelab_client_core`: `lib/src/background/`, проекция `ToolCallView.backgroundOutput` |

Правила, которые нельзя нарушать при правке:

- Не добавляйте `await` между проверкой `state == running` и сменой состояния: на этом держится «первый переход выигрывает».
- Не пишите в логи команду, `cwd`, вывод и тексты ошибок процесса (D9); допустимы id, состояние, коды, длительность, число байт.
- Не маскируйте вывод задачи на пути в кольцо: позиции `offset` — байты исходного потока.
- Не вводите на клиенте approval-гейт для `terminal/*`: компенсирующий контроль — containment `cwd` (`AGENTS.md` §10).
- Не импортируйте `package:codelab_agent_*` из приложений: агентскую сторону клиенты получают через `codelab_embedded` и `codelab_setup` (`AGENTS.md` §5).

### Тесты

Нужные тесты запускайте из каталога пакета через `fvm dart test <файл или каталог>`.

| Что проверить | Где |
|---|---|
| менеджер: состояния, гонки, лимиты, кольцо, уведомления | `codelab_agent_core/test/jobs/` (`job_manager_test.dart`, `job_output_sink_test.dart`, `job_notice_text_test.dart`) |
| терминальная задача: опрос, якорь, остановка, поток | `test/jobs/job_manager_terminal_test.dart`, `job_manager_stream_terminal_test.dart`, `terminal_mirror_test.dart` |
| инструменты | `test/tools/exec_background_test.dart`, `exec_background_schema_test.dart`, `job_output_test.dart`, `job_kill_test.dart`; стенд — `job_tools_rig.dart` с `FakeBackgroundProcess` |
| разрешения фона | `test/permissions/exec_background_permission_test.dart` |
| сессия: уведомления, закрытие, журнал, восстановление | `test/runtime/background_jobs_session_test.dart`, `job_notice_test.dart`, `session_job_notices_test.dart`, `job_session_close_test.dart`, `job_recovery_test.dart`, `job_recovery_owner_budget_test.dart`, `job_recovery_protected_test.dart` |
| локальный `spawn`, дерево, проба | `codelab_agent_io/test/env/local_background_shell_test.dart`, `process_probe_test.dart`, `local_execution_env_tree_budget_test.dart` |
| env клиента, поток терминала, расширение `background` | `codelab_agent_acp/test/background_terminal_test.dart`, `background_jobs_test.dart`, `background_extension_test.dart`, `terminal_events_test.dart`, `shell_through_client_test.dart` |
| клиентское состояние вывода | `codelab_client_core/test/background/`, `codelab_client_acp/test/application/background_extension_test.dart` |
| раннер и дерево на клиенте | `codelab_client_io/test/platform/terminal_process_runner_kill_test.dart` |
| алгоритм дерева | `codelab_process/test/process_tree_test.dart` (швы), `process_tree_real_test.dart` (реальные процессы, только POSIX) |
| сквозные сценарии | фикстуры `codelab_acp_testing/fixtures/acp/tool-exec-background-*.json`; `apps/codelab_cli/test/e2e/background_job_recovery_test.dart`, `embedded_exec_test.dart` |

Менеджер тестируется на фейках: `FakeBackgroundProcess`, фейковые `Clock` и `IdGenerator`. Реальные часы и процессы там не нужны. Перед pull request запускайте то, что относится к изменённой границе (`AGENTS.md` §21): `conformance:agent` и `conformance:client` при правке ACP-проекции и фикстур, `conformance:embedded` и `test:e2e:cli:embedded` при правке встроенного агента или клиентского слоя, `prompts:check` при правке `exec_background.md`, `guard` при правке зависимостей. Общая схема тестов — [глава 12](12-testing.md).

### Диагностика

Включите подробный лог (`--log-level debug`, `--log-file`) и ищите события. Все `job.*` приходят с `session_id`.

| Событие | Что значит | Что смотреть |
|---|---|---|
| `job.session_off` | у корневой сессии нет фона | поле `reason`: `config_disabled`, `env_unsupported`, `exec_replaced` |
| `acp.session.execution` | место исполнения команд и листинга при создании моста | `session_id`, `exec` (`local` или `client`), `listing` (`local` или `none`), `reason` при отказе от делегирования команд клиенту |
| `acp.session.background_off` | клиент без `terminal` у `serve` без `--local-exec` | `reason: client_terminal_not_declared` |
| `job.start`, `job.end` | жизнь задачи | `kind`, `pid`, `state`, `killed_by`, `duration_ms`, `output_bytes` |
| `job.output_compacted` | кольцо завершённой задачи сжато до хвоста | `job_id`, `kept_bytes`, `output_bytes`; без вывода и команды |
| `job.forgotten` | завершённая задача сверх 32 забыта | `job_id`; дальше `job_output` отвечает «неизвестная задача» |
| `job.kill_timeout`, `job.kill_failed` | процесс не остановился за 5 с или `kill()` бросил | состояние всё равно `killed`; у локальной задачи — `exec.tree_walk_failed` рядом |
| `job.release_failed` | `release()` не удался или пришёл позже срока | запрос `terminal/release` не дошёл до клиента: смотрите журнал клиента |
| `job.output_gap` | клиент отбросил начало вывода между опросами | `cause`: `anchor_missing` или `anchor_ambiguous` |
| `job.exit_unknown`, `job.output_error` | ошибка `exited` или потока вывода | задача считается завершённой без кода |
| `job.emit_failed` | сбой подписчика `Agent.emit`, отличного от писателя журнала (проекция ACP, хост) | это не сбой журнала: запись делает писатель, её сбой — `session.append.failed` |
| `job.record_skipped` | писатель пропустил запись `running` или итога после `session.append.failed` | запись не легла: восстановление задачу не увидит |
| `job.recovery`, `job.recovery_skipped` | разбор сирот при открытии сессии | `action`, пределы 64 и 16 |
| `acp.background.kill`, `acp.background.kill_rejected` | остановка пользователем | `reason`: `not_negotiated`, `session_not_found`, `unknown_job` |
| `acp.terminal.kill_failed`, `output_failed`, `release_failed`, `stream_gap`, `event_dropped` | сбои запросов к терминалу и потока | поля — id сессии и терминала, без команды |
| `terminal_process_tree_terminated` (клиент) | итог завершения дерева; пишет только запуск по умолчанию (`IoTerminalProcessRunner` без внедрённого `start`, профили stdio и ws) и только при `descendants` > 0, `killed` > 0 или `snapshot: failed` | `descendants`, `killed`, `snapshot`; `failed` — потомки остались. У встроенного агента (внедрённый `start`, `hostProcessLauncher`) отказ снимка виден как `exec.tree_walk_failed` без полей |
| `terminal_processes_killed` (клиент) | массовое завершение при разрыве или `dispose` | `count`, `reason` |
| `app.exit_requested`, `app.exit_closed`, `app.exit_timeout` | выход из app | в `pending` — шаги, не успевшие за 5 с |

Полный перечень событий — [глава 10](10-observability-and-errors.md#что-пишет-ядро), клиентских — [`codelab_client_acp`, «Что логируется»](../../codelab_client_acp/doc/03-agent-requests-fs-terminal.md#что-логируется).

Типичные проблемы:

| Симптом | Причина и что делать |
|---|---|
| у модели нет `run_in_background` | фон выключен для сессии: смотрите `job.session_off`; [глава 13](13-troubleshooting.md#фоновый-режим-недоступен) |
| задача `lost`, уведомление про клиентский терминал | соединение разорвано: терминал принадлежит соединению и завершён клиентом при disconnect; перезапустите команду |
| после перезапуска агента пришло `interrupted` | задача шла в момент сбоя; смысл исходов `killed`, `left`, `gone`, `unknown` — [глава 08](08-sessions-and-compaction.md#восстановление-после-сбоя), [глава 13](13-troubleshooting.md#процесс-остался-после-сбоя) |
| `job_output` показывает дыру `no longer available` | вывод вытеснен из кольца: увеличьте `jobs.buffer_bytes` или читайте чаще. У завершённой задачи заметка может означать и сжатие до хвоста 16 КиБ: смотрите `job.output_compacted` с этим `job_id` |
| `job_output` отвечает `Unknown background job` по `id`, который был | задача забыта (завершённых в памяти не больше 32): смотрите `job.forgotten`. Прочитать вывод уже нельзя; читайте чаще или не копите недочитанные задачи |
| потомки команды остались после остановки | `snapshot: failed` или `exec.tree_walk_failed` (нет `ps` в `/bin`, `/usr/bin`, например NixOS) или потомки вышли из дерева (`setsid`, демонизация); пределы — [алгоритм `codelab_process`](../../codelab_process/doc/01-algorithm.md#пределы) |
| вывод в карточке приходит с задержкой около `jobs.poll_interval` | клиент не согласовал `terminalEvents`, работает опрос |
| команда `exec` в каталоге навыка отклонена | при `exec: client` клиент ограничивает `cwd` рабочей папкой; запускайте скрипт по абсолютному пути |

## Известные пределы

- Фоновые команды у субагентов не поддерживаются.
- Ввода и изменения размера терминала у фона нет: ACP `terminal/*` их не даёт.
- После сбоя приложения дерево команды в терминале клиента восстановление не находит: агент `pid` не знает.
- Автоматического перевода запущенного обычного `exec` в фон нет.
- Вывод завершённой задачи живёт не до конца сессии. Хвост 16 КиБ остаётся у завершённых задач сверх `jobs.max_running` полных колец, а 33-я завершённая задача забывается целиком. Журнала вывода на диске нет: сжатое и забытое прочитать нельзя.
- Строка длиннее 4096 байт при вытеснении подрезается с головы, поэтому у длинной строки (например, JSON-лога) читается середина без начала; заметка о недоступных байтах предшествует тексту.
- Задача, забытая менеджером, не получит остаток ещё не отправленного клиенту вывода: клиенту уйдёт только `exit`.

## Смотрите также

- [Глава 06, «Фоновые команды»](06-tools.md#фоновые-команды) — справочник инструментов и состояний.
- [Алгоритм «кто и где исполняет»](algorithms/execution-sides.md#фоновые-команды) — матрица по транспортам.
- [Глава 07, «Фоновые команды»](07-permissions.md#фоновые-команды) — политика разрешений.
- [`codelab_agent_io`, фоновый запуск](../../codelab_agent_io/doc/02-environment-and-processes.md#фоновый-запуск-spawn) и [завершение дерева](../../codelab_agent_io/doc/02-environment-and-processes.md#завершение-дерева-процессов).
- [`codelab_agent_acp`, фоновые команды в терминале клиента](../../codelab_agent_acp/doc/03-projection-and-client-requests.md#фоновые-команды-в-терминале-клиента), [`terminalEvents`](../../codelab_agent_acp/doc/03-projection-and-client-requests.md#расширение-terminalevents-поток-вывода-терминала-клиента), [отсоединение](../../codelab_agent_acp/doc/02-session-bridge.md#фоновые-задачи-и-отсоединение).
- [`codelab_client_acp`, исполнение на клиенте](../../codelab_client_acp/doc/execution-on-client.md) и [терминал](../../codelab_client_acp/doc/03-agent-requests-fs-terminal.md#терминал).
- [`codelab_client_core`, раннер терминалов профиля](../../codelab_client_core/doc/03-connection.md#раннер-терминалов-профиля).
- [`codelab_embedded`](../../codelab_embedded/README.md) — `execThroughClient` и `hostProcessLauncher`.
- [`codelab_process`](../../codelab_process/README.md) — завершение дерева.
- [Оглавление руководства](README.md).
