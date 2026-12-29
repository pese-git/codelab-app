# 17.9. Фоновые команды

> Часть [архитектуры ядра агента CodeLab](../agent-core-architecture.md). Status: Accepted. Общие соглашения, термины и порядок чтения — в оглавлении.
>
> **Статус реализации (сверено 2026-12-16 с кодом `develop` на `013c2197`: итерации 1–3 change `add-background-jobs` влиты — PR #621, #622, #627, change архивирован 2026-12-13, `openspec/changes/archive/2026-12-13-add-background-jobs/`; change `stream-background-job-output` выполнен полностью — итерации 1 и 2 (PR #632, #633) и остаток после `show-embedded-exec-output` (PR #637), архивирован 2026-12-16, `openspec/changes/archive/2026-12-16-stream-background-job-output/`). Change `bound-background-job-memory` влит в `develop` (PR #647), архивирован 2026-12-16, `openspec/changes/archive/2026-12-16-bound-background-job-memory/`.**
>
> **Реализовано change `stream-background-job-output`** (`openspec/changes/archive/2026-12-16-stream-background-job-output/`): итерация 1 (модель B, PR #632) — расширение `background`: `_meta.codelab.background` на кадрах вызова `exec`, уведомления `_codelab/background/output|exit`, догон после `session/load`, запрос `_codelab/background/kill` (§13.12.1; `codelab_agent_acp/lib/src/background_extension.dart`, `agent_server.dart`); доступ хоста `AgentSession.backgroundJobs` → `SessionBackgroundJobs` (`list`, `slice`, `outputChanged`, `stopByUser`; `codelab_agent_core/lib/src/jobs/session_background_jobs.dart`) и `JobKillReason.user` с уведомлением `The background command was stopped by the user.` (§17.9.2.2); представление вывода и остановка в клиенте. Итерация 2 (модель A, PR #633) — `terminalEvents`: `BackgroundOutputSource` и `BackgroundProcess.outputSource` (`env/background_shell.dart`), путь `stream` в `JobManager`, приём `_codelab/terminal/*` (`codelab_agent_acp/lib/src/terminal_events.dart`), отправитель потока и `TerminalProcessHandle.outputSince` на стороне клиента (§17.9.2.1, §17.9.8). Остаток после change `show-embedded-exec-output` (PR #637): встроенный агент через терминал клиента (`execThroughClient`) получает метку `kind: terminal`, остановку `_codelab/background/kill` → `terminal/kill` и один `terminal/release` и поток `terminalEvents` без правок кода — это закрепляют тесты-стражи (`codelab_embedded/test/exec_through_client_test.dart`, задача 1.9a; `codelab_agent_acp/test/shell_through_client_test.dart`, задача 2.10c); кольцо кусков `JobOutputSink` переведено на `ListQueue` с вытеснением головы за O(1) (`jobs/job_output_sink.dart`, задача 2.16): задержка цикла событий агента на пути потока снята с 100–350 мс до p99 ≈ 3 мс (замер 2.15, design.md change D16). Открытых задач нет; вопросы Q19, Q20, Q22 change архивированы с предложенными ответами (реализованы как предложено). Объём и отклонения — раздел «Реализация в change `stream-background-job-output`» ниже.
>
> Реализовано change `add-background-jobs`: итерация 1 (влита в `develop`, PR #621, `b54de09e`) — `JobManager` (`codelab_agent_core/lib/src/jobs/`), `exec run_in_background`, инструменты `job_output` и `job_kill`, уведомления в процессе, ключ `jobs.enabled` на странице General приложения; итерация 2 — записи `job` в журнале (`JobRecord` в `records.dart`; события `JobStarted`/`JobSettled` менеджера), порт `ProcessProbe` и `LocalProcessProbe` (`codelab_agent_io`) в хостах `codelab_embedded` и `apps/codelab_agent`, восстановление сирот при открытии сессии (`job_recovery.dart`: исходы `killed`/`gone`/`left`/`unknown`, живой владелец — запись не трогается, лог `owner_alive`), уведомление ровно один раз после сбоя, пределы 64 записи и 16 владельцев на открытие, сквозной e2e CLI (D17.1); итерация 3 — внешний режим через `terminal/*` клиента (`AcpClientBackgroundEnv` и `_AcpTerminalProcess` в `codelab_agent_acp/lib/src/acp_client_env.dart`, выбор при `session/new` и `session/load` по `clientCapabilities.terminal`, иначе лог `acp.session.background_off`), порт `BackgroundProcess` с `kind`, `snapshot()` → `TerminalSnapshot` и `ExecExit.lost()` (`env/background_shell.dart`), зеркало `TerminalMirror` с линейным поиском якоря и логом `job.output_gap` (`cause`), опрос `JobManager(pollInterval:)` из `jobs.poll_interval`, состояние `lost`, остановка `kill → финальный опрос → release` в одном `killTimeout` (D15.3), блоки терминала в финальном `tool_call_update` только у вызова с `JobStarted` (D15.5), transport `backgroundJobs` у `agent-serve` — `{acp-terminal, local}` (`host/host_profile.dart`). Режим `serve --local-exec` описан в §17.9.2 (§15.6, `add-agent-remote-exec`); вне change — `log`, `yielded`, `logPath` (`jobs.log_max_bytes` с `applied: false`). Объём change и отклонения — раздел «Реализация в change `add-background-jobs`» ниже. После каждой итерации эта шапка сверяется с кодом (задача 4.2 change, `codelab_agent_core/AGENTS.md` §3 (е)).
>
> | Итерация change | Что | Статус |
> |---|---|---|
> | 1 | встроенный режим (`LocalExecutionEnv`: `embedded-*`); `JobManager` в памяти; `exec run_in_background`, `job_output`, `job_kill`; уведомления в процессе; честный таймаут `exec` (§6.4); ключи `jobs` итерации 1; логи `job.*` | реализована, влита в `develop`; без `serve --local-exec` (задача 5.5 `add-agent-remote-exec`) |
> | 2 | записи `job` (§17.9.10 без `log` и `yielded`), восстановление сирот (§17.9.9), уведомление ровно один раз после сбоя | реализована, влита в `develop` (PR #622) |
> | 3 | внешний режим через `terminal/*` клиента, только при `clientCapabilities.terminal: true` (§17.9.8 с отклонением ниже); ключ `jobs.poll_interval`; состояние `lost` | реализована, влита в `develop` (PR #627) |
| change `bound-background-job-memory` | память вывода: кольцо сплошными байтами, ступени удержания (полные кольца ≤ `max_running`, хвост 16 КиБ, ≤ 32 завершённых в памяти), `SessionBackgroundJobs.lookup`, память отправителя `background`, `exited` процесса с опросом после `terminal/release` | влит в `develop` (PR #647), заархивирован |
>
> **Влит в `develop` (PR #647): change `bound-background-job-memory`** (`openspec/changes/archive/2026-12-16-bound-background-job-memory/`, решения Q1–Q6 от 2026-12-16): кольцо `JobOutputSink` сплошными байтами с порогом вытеснения 4096 байт, ступени удержания вывода завершённых задач (полные кольца вместе с работающими ≤ `max_running`, сжатый хвост 16 КиБ, не больше 32 завершённых задач в памяти), `SessionBackgroundJobs.lookup`, память отправителя `background`, `exited` процесса с опросом после `terminal/release`, лог `acp.background.exit_dropped`. Для этого кода действует раздел «Реализация в change `bound-background-job-memory`»; где он расходится с разделами выше, действует он.

← [17.8. LSP: языковые серверы](17-8-lsp.md) · [Оглавление ядра](../agent-core-architecture.md) · [17.10. Провайдеры и устойчивость LLM](17-10-providers.md) →

## Реализация в change `add-background-jobs`

Этот раздел — мост между принятой целевой архитектурой (§17.9.1–§17.9.16) и тем, что реально
строит change `add-background-jobs` (`openspec/changes/archive/2026-12-13-add-background-jobs/design.md`). Где он
расходится с текстом ниже, для кода действует этот раздел; целевые разделы не удалены, потому что
описывают то, к чему придут следующие changes (вынос §17.4, очередь субагентов §17.3.8, доска).

**Отклонения от §17.9** (design.md, D1):

| §17.9 | В change `add-background-jobs` | Почему |
|---|---|---|
| журнал вывода `job_<id>.log` в каталоге выноса (§17.9.4), поле `logPath`, фразы `Its output is saved to …` и `Full output: …` | только кольцо `jobs.buffer_bytes`; потерянная середина — заметка gap; `jobs.log_max_bytes` остаётся с `applied: false` | §17.4 не реализован; вести файл без `SpillStore` значит повторить его квоту, удаление и границу доверия, ради которых §17.9.15 и выбрал каталог выноса |
| общая очередь уведомлений с субагентами и steering (§17.9.6, «Общая очередь со steering»); забор `takePendingNotices()` (§17.9.2.2) | очередь в `JobManager`: просмотр `pendingNotices` без удаления, `acknowledgeNotice(id)` после записи сообщения, `pendingNoticeCount`, `noticesChanged` (D8) | очереди фоновых субагентов (§17.3.8) нет. Забор с удалением противоречит §17.9.6, шаг 5 («удаляется только после записи»): взятое, но не записанное уведомление пришлось бы хранить второму владельцу. Этап 3 субагентов объединит очереди в форме просмотра и подтверждения |
| лимит `jobs.max_running` проверяется в `start` (§17.9.2.2, §17.9.3, шаги 4 и 8) | проверка в две фазы: `startRefusal()` до `spawn`, повтор в `start(spec, process)` с остановкой и отпусканием уже запущенного процесса при отказе (D4) | `start` получает запущенный процесс, а между проверкой и регистрацией есть `await spawn`: параллельный `exec` того же ответа или начатое закрытие сессии могут занять слот |
| состав §17.9.2.2 целиком | состав итерации 1 — ниже, «API `JobManager` в change»; `events`, `JobStarted`/`JobSettled` — итерация 2, `BackgroundEnvKind` и `kind` — итерация 3, `yielded`, `logPath`, `JobKillReason.user`/`drain` — вне change (D4) | у этих элементов нет потребителя в итерации 1 |
| курсор `cursor[id]` внутри `job_output` (§17.9.5, шаг 7) без указания владельца | курсор хранит `JobManager`, сдвигает инструмент `job_output` после усечения §6.3.5 вызовом `advanceCursor` (D7) | менеджер не знает, сколько покажет инструмент после усечения; инструмент не владеет состоянием вне вызова (§6.2) |
| лимит `max_running` считает задачи `running` (§17.9.12) | считаются занятые слоты: `running` и задачи, которые агент ещё останавливает (`killed`, `timedOut` до выхода процесса или истечения `killTimeout`); вышедший сам процесс освобождает слот сразу (D4, «Что занимает слот») | процесс, не ответивший на остановку, жив и держит порт; `job_kill` с немедленным новым запуском иначе давал бы `max_running + 1` живых процессов |
| из pending уведомление удаляется только после записи `message` (§17.9.6, шаг 5; JOB-4) | уведомление подтверждается, когда его сообщение попало в транскрипт хода (`MessageEnded` с `JobNoticeOrigin`); сбой записи журнала подтверждение не отменяет и отдельно доходит до клиента как `AgentError` с `cls: storage`; в итерации 1 такое уведомление из журнала не восстанавливается (D8) | сообщение уже в транскрипте и уходит модели: ожидание успешной записи вставило бы уведомление в следующий ход второй раз. Восстановление по итоговой записи `job` без сообщения `job_notice` — итерация 2 |
| слот освобождается после остановки или истечения `killTimeout` (D4, строка выше) | если `kill()` процесса бросил ошибку, задача `killed`, лог `job.kill_failed`, а слот держится до фактического выхода процесса, без предела `killTimeout`; `job_kill` и `closeAll()` выхода не ждут (D4, «Сбой остановки держит слот до выхода процесса») | при `kill_timeout` сигналы уже отправлены, при `kill_failed` — могли не уйти потомкам (без `ps` из списка путей корень останавливается по handle процесса, а дерево не обходится — D13.9, мера 3); освобождение слота давало бы обход `max_running` и неучтённые живые процессы (JOB-3, JOB-7) |
| уведомление при закрытии сессии «доставляется при следующем открытии» (§17.9.6, таблица причин) | в итерации 1 менеджер ставит уведомление только для `exited` и `timedOut`; при `sessionClose` — нет; доставку при следующем открытии даёт итерация 2 по итоговой записи `job` (D8, D13) | очередь итерации 1 живёт в памяти закрываемой сессии, доставить уведомление в этом процессе некому |
| ограда результата `job_output`/`job_kill` по `job.trust` (§17.9.5) без указания механизма; точка исполнения огораживает по `outputTrust(args)` (§6.3.1, шаг 8d) | `outputTrust` обоих инструментов — `trusted`; результат по задаче `untrusted` инструмент сам целиком оборачивает `fenceUntrusted(text, source: "exec")` после усечения; список задач и ошибки — без ограды; хвост уведомления сессия огораживает всегда, при любом доверии задачи (§17.9.6, шаг 3; design.md D6, «Ограда по доверию задачи») | доверие задачи — состояние менеджера, из аргументов его не вывести; образец §6.3.6 — `session_history` и `context_expand` (объявлены `trusted`, огораживают фрагменты сами). Расширять `outputTrust` доступом к сервисам — менять публичный контракт всех инструментов ради одного потребителя |
| `jobs.max_duration` и лимиты применяются «со следующего вызова инструмента» (§17.9.12) | `max_running`, `max_duration`, `buffer_bytes` фиксируются при открытии сессии; `max_duration` приходит в `ExecTool(backgroundEnabled:, backgroundMaxDuration:)` при сборке инструментов сессии, `JobManager` его не знает — срок задачи в `JobSpec.maxDuration` (D12) | описание `timeout` в схеме `exec` содержит `max_duration`, а схема сессии после открытия не меняется (кэш промпта) |
| строка длиннее кольца не описана (§17.9.4) | кольцо всегда ≤ `jobs.buffer_bytes`: такая строка хранится хвостом от границы символа UTF-8, голова — gap; при следующих вытеснениях этот хвост подрезается с головы по байтам на нехватку места, остальные куски вытесняются целиком (D7). **Заменено** change `bound-background-job-memory` (D2): кусков нет, строка до 4096 байт вытесняется целиком, длиннее — подрезается с головы по границе UTF-8 (§17.9.4) | одна строка без перевода не должна держать неограниченную память |
| `abstract interface class JobManager` (§17.9.2.2) | конкретный `final class JobManager` (D4) | одна реализация; тесты — через фейковый `BackgroundShell`, `Clock`, `IdGenerator` (`AGENTS.md` §13) |
| `job_kill` — kind `think` (§17.9.2.3, §17.9.11) | kind `other` | ACP `think` — внутреннее рассуждение (`docs/protocols/acp/protocol/08-Tool Calls.md`); остановка процесса — не рассуждение, `other` — честное значение для клиента |
| вывод хранится отредактированным (§12.4), позиции — по отредактированному потоку (принцип «Вывод хранится отредактированным», §17.9.4, JOB-5) | вывод **не маскируется** — так же, как вывод обычного `exec`; в кольцо, ответ `job_output` и уведомление идёт исходный текст; позиции `offset` — байты UTF-8 исходного потока (D9) | решение R8-1: до 1.0 вывод инструментов, промпт, запрос к провайдеру, журнал и ACP не редактируются (`agent-parity-goals.md`, P-10); ответ пользователя на Q2 — фоновая задача ведёт себя как обычный `exec`. Маскирование — будущий change P-10 вместе с редактором §12.4 сразу для всех инструментов. Логи `job.*` при этом не содержат ни команды, ни `cwd`, ни вывода — это правило логирования (`AGENTS.md` §16), а не маскирование того, что видит модель |
| `command`, `cwd` записи `job` — после редакции (§17.9.10) | как есть (итерация 2, D13) | журнал уже хранит аргументы обычного `exec` открытым текстом (R8-1); маскировать только запись `job` бессмысленно, когда та же команда лежит рядом в аргументах вызова |
| зеркало терминала продолжает работу после переподключения в пределах `detachGrace` с тем же `terminalId` (§17.9.8, «Соединение») | разрыв соединения, создавшего терминал, переводит задачу в `lost`; запросы `terminal/*` по этому терминалу больше не отправляются ни старому, ни новому соединению (D15) | `detachGrace` = 0 во всех хостах CodeLab (бинарь — change `cancel-turn-on-ws-disconnect`, D1; встроенный агент — embedded-agent), а клиент CodeLab завершает терминалы при отключении (acp-terminal-client, «Завершение активных процессов при disconnect/dispose»); опрос после переподключения держал бы задачу `running` с вечными ошибками опроса |
| `AcpClientExecutionEnv` реализует `BackgroundShell` всегда (§17.9.2.1) | env клиента ACP с `BackgroundShell` выбирается сервером при `session/new` и `session/load` только при `clientCapabilities.terminal: true`; иначе — env без возможности и лог `acp.session.background_off` (D15) | ACP: «If `terminal` is `false` or not present, the Agent MUST NOT attempt to call any terminal methods» (`10-Terminal.md`, «Checking Support»); ядро решает о фоновом режиме по `is`, и env, всегда реализующий порт, дал бы модели параметр и инструменты, которыми нельзя воспользоваться |
| `processStart`, `snapshot()`, `kind` в `BackgroundProcess` (§17.9.2.1) | порт итерации 1 в сокращённом составе D3 (`pid`, `terminalId`, `chunks`, `exited`, `kill`, `release`); `snapshot()` и `kind` процесса — в итерации 3 (D15.2), вместе с `ExecExit.lost()`: у терминала клиента `exited` завершается **только** этим значением при разрыве соединения, создавшего терминал, а выход процесса менеджер берёт из `TerminalSnapshot.exit` и применяет в одном такте с последним приращением вывода — иначе обработчик `exited` мог бы закрыть приёмник раньше, чем в него попадёт последний вывод; `processStart` не вводится: время старта и имя хоста для записи `job` `JobManager` берёт у пробы `ProcessProbe` (D13.2) | контракт расширяется, используемые сигнатуры не меняются (`codelab_agent_core/AGENTS.md` §3 (в)); один источник времени для записи и проверки сироты, без нового геттера в каждой реализации порта |
| внеочередной опрос терминала «немедленно перед `job_output`, `/tasks output` и остановкой» (§17.9.8) | перед `job_output` с `id` и перед `job_kill` модели; перед остановкой по сроку жизни и закрытием сессии и перед списком задач — нет; опросы одной задачи не перекрываются (D15.3). Владелец зеркала — `JobManager` (параметр `pollInterval` из `jobs.poll_interval`) | закрытие сессии ограничено 5 с на задачу (ENV-5), а «вышел сам или остановлен» там модели не показывается; перед `job_kill` опрос нужен, чтобы процесс, вышедший после последнего опроса, получил `exited` с кодом, а не `killed` |
| остановка терминала: слот держится до выхода процесса при сбое `kill()` (общее правило D4) | у терминала слот освобождается после `terminal/release`, в том числе после `job.kill_failed`; `terminal/kill` и финальный `terminal/output` вместе ограничены `killTimeout`, `terminal/release` уходит всё равно; после сбоя `terminal/kill` финальный опрос идёт, после истечения срока — нет; состояние остаётся `killed`/`timedOut`, `exitStatus` финального опроса только дополняет код выхода (D15.3) | по ACP `terminal/release` сам завершает ещё работающую команду (`10-Terminal.md`, «Releasing Terminals»): после него агенту наблюдать нечего |
| `JobManager.events` и события `JobStarted`/`JobSettled` (§17.9.2.2) | ожидаемый вызов `emit` менеджера по образцу `SubagentManager` (D13.3); запись `running` дожидается до результата `exec`, итоговая — до постановки уведомления | поток без обратного давления не даёт выполнить JOB-2 |
| проба `ProcessProbe` (§17.9.9) и проба lease (§17.6.8) — разные описания под одним именем | один порт `ProcessProbe` ядра: `host`, `pid` (`int?`; на Windows `null`; источник `ownerPid`, D13.8), `isAlive`, `startTime`, `terminateTree`; lease добавит только `bootId` со своим потребителем; `AgentCoreServices.processProbe`; `LocalProcessProbe` в `codelab_agent_io`, на Windows `startTime` — `null`, `isAlive` — `true` (Q6) (D13.1) | одна ответственность — сведения ОС о процессах этой машины |
| восстановление (§17.9.9): другой хост → `left`; исход только в логе; фраза вывода восстановленного уведомления — по журналу вывода | другой хост, нет пробы, терминал клиента → исход `unknown` без фразы с `pid` (у терминала — фраза `client terminal`); исход хранится в записи `interrupted` полем `recovery` (`killed`, `left`, `gone`, `unknown`); фраза вывода любого восстановленного уведомления — `Its output is no longer available.`; восстановление внутри `loadSession` после лечения хода, и у сессии без фонового режима (D13.5–D13.7) | `pid` другой машины здесь — чужой процесс; уведомление, не доставленное до следующего сбоя, сохраняет свою фразу |
| восстановление владеет журналом один (§17.9.9: «только владелец lease»), lease не реализован | записи `job` несут `ownerPid`; задачи и уведомления живого владельца на том же хосте не трогаются (лог `job.recovery` `owner_alive`, записи `interrupted` нет); сессия, уже открытая в этом рантайме, — живой владелец всего журнала независимо от `ownerPid`, пробы и платформы; `ownerPid == probe.pid` без такой сессии — упавший предшественник (D13.8, решение Q10) | без lease журнал открывают два процесса (app и `codelab --resume`) или дважды один рантайм; остановка чужого dev-сервера хуже оставленного сироты. Пределы: pid владельца, занятый долгоживущим чужим процессом, держит сироту, пока тот жив; уведомление закрытой или брошенной владельцем сессии ждёт его выхода |
| завершение сироты (§17.9.9, шаг 1a): проверка хоста, `pid` и времени старта, затем `terminateTree`; запись журнала считается своей | запись `job` — недоверенные данные: `pid <= 1` и свой `pid` → `unknown` без вызовов пробы и без фразы с `pid` (решение Q13); `LocalProcessProbe.terminateTree` не шлёт сигналов себе, предкам и init и отвечает на такую цель `protectedTarget` — исход `unknown` без фразы с `pid` (расширение Q13); снимок таблицы процессов fail-closed (ненулевой код `ps` или снимок без своего pid — ошибка без сигналов); `ps` и `kill` — по абсолютным путям (`/bin`, `/usr/bin`; помощники `process_tree.dart`, а остановка `exec`, фоновых задач и stdio MCP после change [`add-client-process-tree-termination`](../../../../openspec/changes/archive/2026-12-16-add-client-process-tree-termination/design.md) идёт через `ProcessTree` пакета `codelab_process` с тем же правилом поиска и сроком `ps` 500 мс), у каждого запуска пробы срок 2 с, у сигналов — крайний срок 6,5 с; без `ps` свой ребёнок (`exec`, фоновая задача, MCP) останавливается по handle без обхода потомков, а pid из журнала не трогается; `isAlive`/`startTime` ждутся не дольше 5 с (`true`/`null` по истечении); внешний срок завершения 7 с и перепроверка `isAlive` + `startTime` — `killed`, только если процесса с тем же временем старта нет, иначе `left` и `job.kill_failed`; не больше 4 задач одновременно; одна попытка опознания на `pid` и не больше 64 записей `running` за открытие (`job.recovery_skipped`); `loadSession` ждёт конца `close()` той же сессии (D13.5, D13.6, D13.8, D13.9) | журнал меняется вне агента, а при каталоге журналов внутри рабочей папки — и моделью через `write`: восстановление не спрашивает разрешения и иначе завершило бы любой процесс пользователя, а время старта подделка может подобрать перебором; внешний срок, равный паузе перед `SIGKILL`, записывал убитый процесс как `left` |
| сбой записи события задачи (§17.9.10) не разобран | сбой хранилища — `session.append.failed` и `AgentError(storage)` писателя, запуск и остановка не отменяются; `job.emit_failed` — бросил подписчик `Agent.emit`, отличный от писателя; после сбоя записи до `TurnStarted` писатель пропускает записи `job` с логом `job.record_skipped` (D13.3) | события задачи идут через общий `Agent.emit`; писатель после сбоя молчит, чтобы журнал не получил записей с пропуском посередине |
| `/tasks`, `_codelab/jobs/*`, `_meta.codelab.job`, drain `codelab -p`, `notice job_settled` в stream-json (§17.9.11), уступка (§17.9.7) | вне change; доска задач и `/tasks` — в change `add-subagent-board` (этап 5), одна доска на оба вида фоновой работы | proposal change, «Не входит»; решения пользователя Q3, Q4 (`/tasks` — вместе с доской, после архивации `add-interrupted-turn-resume`) |
| капабилити `backgroundJobs` выключается конфигом `jobs.enabled: false` и отсутствием `BackgroundShell` при сборке (§10.7, §17.9.12) | capability в `CorePlan` сужает только профиль; `jobs.enabled`, `shellExec` и `BackgroundShell` базового env решаются **сессией** при открытии, с логом `job.session_off` (D12, §10.8) | env у `agent-serve` свой на соединение, а `jobs.enabled` проектного слоя относится к папке сессии |

Состояния задачи по итерациям: `running → exited | killed | timedOut` (1), плюс `interrupted` (2),
плюс `lost` (3). Причины `killedBy` в change — `model`, `sessionClose`, `timeout`; `user`
добавлен change `stream-background-job-output` (остановка из UI, `_codelab/background/kill`;
раздел ниже), `drain` приходит с доской. Задача `interrupted` существует только в журнале и в восстановленном
уведомлении: `JobManager` её не держит, поэтому в списке `job_output` её нет, а её `id` у `job_output`
и `job_kill` даёт `Unknown background job: …` (D13.7); `lost` в списке и заголовках есть (§17.9.2.3).

**API `JobManager` в change** (итерации 1–3; design.md D4, D7, D8, D13.2–D13.7, D15.2–D15.3;
закреплён тестами `codelab_agent_core/test/jobs/job_manager_test.dart`, `job_output_sink_test.dart`,
`job_manager_terminal_test.dart` и `terminal_mirror_test.dart`):

```dart
final class JobManager {
  JobManager({required Clock clock, required IdGenerator ids, required Logger logger,
      int maxRunning = 4, int bufferBytes = 1 << 20,
      Duration killTimeout = const Duration(seconds: 5),
      Duration pollInterval = const Duration(seconds: 5),   // jobs.poll_interval, итерация 3
      SessionId? sessionId, ProcessProbe? probe,            // итерация 2: запись job, D13.2
      Future<void> Function(AgentEvent event)? emit});      // итерация 2: JobStarted/JobSettled, D13.3
  String? startRefusal();                          // лимит или закрытие — до spawn
  Future<Result<JobSnapshot, String>> start(JobSpec spec, BackgroundProcess process);
                                                   // повтор проверки; отказ → kill() + release()
  bool contains(JobId id);
  JobSnapshot? lookup(JobId id);
  List<JobSnapshot> list();
  Future<JobRead> read(JobId id, {int? offset, int? tailLines,
      Duration wait = Duration.zero, CancelToken? cancel});   // без offset и tail — с курсора
  void advanceCursor(JobId id, int to);            // cursor := max(cursor, to)
  Future<JobSnapshot> kill(JobId id, JobKillReason reason, {CancelToken? cancel});
                                                   // cancel ограничивает только внеочередной опрос
                                                   // терминала перед остановкой модели (D15.3)
  Future<void> closeAll();
  void restoreFromJournal({required Set<JobId> knownIds,
      required List<JobNotice> notices});         // итерация 2, D13.7
  List<JobNotice> get pendingNotices;              // FIFO по settledAt, без удаления
  void acknowledgeNotice(JobId id);                // по MessageEnded сообщения origin job_notice
  int get pendingNoticeCount;
  Stream<void> get noticesChanged;
}
```

`JobSpec` — без `yielded`, `maxDuration` уже вычислен `ExecTool` из `timeout` и `jobs.max_duration`; `JobSnapshot` — с `pid` и `trust`, с итерации 2 — `recovery` (только у `interrupted`), с итерации 3 — `kind` (по умолчанию `local`) и `terminalId` (только у `kind: terminal`), без `logPath`, `yielded`; `JobNotice` с итерации 2 несёт `restored`. `JobNoticeOrigin` (ветка `sealed` `MessageOrigin`) вводится вместе с доставкой уведомлений в сессии, а не с менеджером.
Логгер конструктора уже связан с `session_id` владельцем (`BoundLogger`); логи `job.start`,
`job.end`, `job.kill_timeout`, `job.kill_failed`, `job.exit_unknown`, `job.output_error`,
`job.release_failed`, а с итерации 2 — `job.emit_failed` (D13.3) пишет менеджер с внутренними частями (`kill_*` и `release_failed` — `JobStopper`; при отказе `start` — с `tool_call_id`
вместо `job_id`; текста ошибки нет), `job.session_off` — сессия; `job.recovery` и `job.kill_failed`
восстановления — сессия при открытии (D13.6), `job.record_skipped` — писатель журнала (D13.3). С итерации 3:
поле `kind` лога `job.start`; лог `job.output_gap` (warning, поля `job_id` и `cause` — `anchor_missing`
или `anchor_ambiguous`, не больше одного на задачу для каждой причины); `job.release_failed` пишется и
для `terminal/release`, ответа на который менеджер не дождался в пределах `killTimeout`: запрос остаётся
в полёте, его поздняя ошибка не теряется (D15.3). Приёмник `JobOutputSink`, опрос
`TerminalPoller`, зеркало `TerminalMirror` и шаги остановки `JobStopper` — внутренние типы `lib/src/jobs/`.

**Внешний режим в change** (итерация 3; design.md D15.1–D15.5). Env клиента ACP с возможностью —
`AcpClientBackgroundEnv` (подкласс `AcpClientExecutionEnv` в той же библиотеке `codelab_agent_acp`),
процесс — `_AcpTerminalProcess`; сервер выбирает его при `session/new` и `session/load` по
`clientCapabilities.terminal`. Процесс захватывает запросы соединения, создавшего терминал, и по
сигналу `ClientRequests.disconnected` этого соединения сразу завершает `exited` значением
`ExecExit.lost()`: задача переходит в `lost` без ожидания следующего опроса, и ни одного
`terminal/*` по ней больше не уходит. Финальное `tool_call_update` фонового `exec` несёт блоки
терминала первыми, затем текст результата: по ACP `content` заменяет коллекцию, и без блока клиент
потерял бы живой вывод задачи (D15.5). Фикстуру `acp/tool-exec-background-terminal` играют
`conformance:agent` и `conformance:client`; `codelab test-scenario` для `codelab-agent` и `embedded`
её пропускает — id задачи и часы опроса у этих хостов недетерминированы (D15.6).

**Тексты для модели в change** (без фраз журнала вывода, D1, D8):

* запуск — `Started background job <id>: <command>. You will receive a notice when it exits. Use job_output to read its output and job_kill to stop it.`;
* фраза вывода уведомления — `The last lines of its output follow. Use job_output to read more.` или `It produced no output.`; у любого уведомления, восстановленного из журнала (итерация 2), когда кольца уже нет, — `Its output is no longer available.` без блока ограды (D13.7);
* абзац `prompts/tools/exec_background.md` пишется заново (`codelab_agent_core/AGENTS.md` §5) и не
  говорит, что вывод «хранится вне разговора в файле»; пример текста в §17.9.2.3 — ориентир смысла,
  а не текст промпта;
* остальные тексты (§17.9.2.3, §17.9.5, §17.9.6) — без изменений; `job_output` с `id` берёт текст
  только из кольца, вытесненная часть — строка `[Note: output bytes <a>-<b> are no longer available.]`.

Текст таймаута обычного `exec` меняется во всех режимах, в том числе без фона (§6.4, шаг 5; D10).

**Режимы агента** (D19; решение принимает сессия по базовому env, §10.8):

| Режим | Env сессии | `BackgroundShell` | Итерация | Отключение клиента |
|---|---|---|---|---|
| встроенный агент `embedded-cli`, `embedded-app-desktop` | `BoundedEnv(LocalExecutionEnv)` | да | 1 | закрытие клиентского конца → `EmbeddedAgent.dispose` → `shutdown` → закрытие сессий: задачи остановлены; Reconnect создаёт нового агента, задачи не возвращаются (с итерации 2 — уведомление `killed` после `session/load`) |
| Хост с локальным исполнением по stdio | `localEnv` хоста (`LocalExecutionEnv`) | да | 1 | конец stdin → `shutdown`: задачи остановлены |
| Хост с локальным исполнением по WebSocket | `localEnv` хоста | да | 1 | ход отменён, сессия открыта, задачи работают; `session/load` нового соединения возвращает их (ниже) |
| `serve --stdio` / `--ws`, `terminal: true` | env клиента ACP с `BackgroundShell` | да | 3 | задачи → `lost` (D15) |
| то же, `terminal` не объявлен | env клиента ACP без `BackgroundShell` | нет | — | фонового режима нет; лог `acp.session.background_off` |
| базовый env без `BackgroundShell` (например, `serve` до итерации 3) | env клиента ACP без возможности | нет | — | фонового режима нет; сессия пишет `job.session_off` с `reason: env_unsupported`; у `agent-serve` без `terminal` сервер дополнительно пишет `acp.session.background_off` (`reason: client_terminal_not_declared`) |

Режим `serve --local-exec --workspace-root <dir>` (§15.6) использует первые локальные ветки таблицы через `AcpServerConfig.localEnv`.

**Отсоединение клиента `serve --ws`** (D5; решение пользователя Q8, вариант (а)). При закрытии
транспорта `AcpAgentServer._detach` вызывает `SessionBridge.detach(detachGrace)`. При
`detachGrace` = 0 идущий ход отменяется, а сессия **остаётся открытой** в сервере и ждёт
`session/load`: закрывают её только `AcpAgentServer.shutdown` и удаление сессии. Поэтому локальные
задачи хоста с локальным исполнением по WebSocket переживают отключение клиента и видны после `session/load` нового
соединения. Это следствие правила «задача живёт, пока живёт сессия», а не новый механизм. Предел
жизни такой задачи — `jobs.max_duration` (8 ч), удаление сессии и остановка процесса агента. Это
поправляет абзац §17.9.9 «Когда ACP-адаптер закрывает сессию»: окончательное отсоединение сессию в
текущем сервере не закрывает. Терминальные задачи итерации 3 при том же отсоединении переходят в
`lost`. Отвергнутый вариант (б) — останавливать задачи при отсоединении — требовал нового шага в
`SessionBridge.detach` и приравнивал обрыв сети к выходу. Во встроенном агенте и `--stdio` вопроса
нет: отключение там — остановка агента.

Цели: T-10 (фоновые команды: dev-сервер, watcher). Связанные цели: H-05 (ожидание фоновой работы
в `codelab -p`), S-15 (запечатывание сессии, §8.5.1), C-03 (перевод долгой команды в фон при
steering, §17.7.3.5), S-13 (восстановление после сбоя). Затрагивает §3.3 (`yieldToken`), §4.2–§4.7
(порт `BackgroundShell`), §5.6 (`AgentSession.close`), §6.4 (`exec`: параметр
`run_in_background`; инструменты `job_output`, `job_kill`), §7.4, §8.2.3 (`origin: "job_notice"`),
§8.2.4 (запись `job`), §8.3, §8.9, §10.2–§10.8 (capability `backgroundJobs`), §11.2, §12.3
(события `job.*`), §13.6 (`/tasks`), §13.7, §13.10, §13.12, §15.3–§15.4 (раздел `jobs`), §17.3.8–§17.3.9
(общая очередь уведомлений, drain), §17.4 (журнал вывода в каталоге выноса), §17.5.8, §17.6.7,
§17.7.3.5, а также [stream-json](../dart-agent-and-clients/12-5-stream-json.md) и
[CLI](../dart-agent-and-clients/09-11-stage-6-cli-mvp.md).

## Реализация в change `stream-background-job-output`

> **Статус: change выполнен полностью и архивирован 2026-12-16** (итерации 1 и 2 — PR #632, #633;
> остаток после change `show-embedded-exec-output` — PR #637; сверено 2026-12-16 с `develop` на
> `013c2197`). Клиентская часть построена поверх change `show-terminal-output-in-tool-call` (архивирован
> 2026-12-15, `openspec/changes/archive/2026-12-15-show-terminal-output-in-tool-call/`); встроенный
> агент через терминал клиента — change `show-embedded-exec-output` (архивирован 2026-12-16,
> `openspec/changes/archive/2026-12-16-show-embedded-exec-output/`). Ниже — то, что change
> `stream-background-job-output` (`openspec/changes/archive/2026-12-16-stream-background-job-output/design.md`,
> D1–D21) добавляет к результату `add-background-jobs`. Где раздел расходится с целевыми §17.9.1–§17.9.16,
> действует он (задача 3.2 change, `codelab_agent_core/AGENTS.md` §3 (е)).

**Зачем.** Пользователь не видит вывод фоновой команды в UI ни в одном режиме: клиент CodeLab не
показывает блок `terminal` живым, а локальный процесс агента клиенту не виден вовсе. Нужно видеть
вывод встроенного агента и удалённого агента с `localEnv`, у которого процесс идёт на машине
агента и `terminal/*` клиента неприменим (решение пользователя 2026-12-13).

**Две модели владения процессом** (D13; таблица — §13.12.1):

* **модель B — процесс у агента** (`kind: local`; хост с локальным исполнением, например встроенный агент с локальным
  исполнением): вывод и выход идут клиенту расширением `background` агент → клиент, остановка —
  запросом клиента `_codelab/background/kill`. Итерация 1;
* **модель A — терминал клиента** (`kind: terminal`; `serve`, встроенный агент через
  терминал клиента по change `show-embedded-exec-output`): клиент сообщает агенту вывод и выход
  терминала расширением `terminalEvents` вместо опроса; UI показывает снимок своего терминала (change
  `show-terminal-output-in-tool-call`), остановка — тем же `_codelab/background/kill`. Итерация 2.

**Пересмотрено 2026-12-14 (решение пользователя Q15).** Встроенный агент с `execThroughClient` и
`terminal` клиента исполняет фон через терминал клиента — это делает change
`show-embedded-exec-output` (SEEO), а не этот change; прежнее решение Q8 («встроенный агент только
локально») снято. Локально встроенный агент исполняет без `execThroughClient`, с клиентом без
`terminal` и при `permissions.exec_sandbox: required` (SEEO D12): тогда окружение — allowlist ENV-6,
дерево процессов завершается (JOB-3), восстановление сирот по `pid` не меняется, а вывод в UI даёт
модель B.

**Отклонения и дополнения к §17.9:**

| §17.9 | В change `stream-background-job-output` | Почему |
|---|---|---|
| `JobKillReason.user` — от `/tasks cancel` и `_codelab/jobs/kill` доски (§17.9.6) | `user` вводится раньше доски: причина запроса `_codelab/background/kill` (итерация 1); `drain` — по-прежнему с доской | остановка из UI нужна вместе с живым выводом; одно действие — один метод (D19) |
| доска останавливает задачу `_codelab/jobs/kill` (§17.9.11) | единственный метод остановки пользователем — `_codelab/background/kill`; `add-subagent-board` при создании убирает `_codelab/jobs/kill` из резерва (§13.12) | два метода на одно действие неоднозначны (ACP-2; решение Q14) |
| вывод задачи наружу ядра — только через доску (`_codelab/jobs/output`, `events`) | доступ хоста `AgentSession.backgroundJobs` → `SessionBackgroundJobs` (`list`, `slice`, `outputChanged`, `stopByUser`; §17.9.2.2) | адаптеру ACP нужны срез по курсору и сигнал без данных; `JobManager` целиком хосту отдавать нельзя — у него владение (`start`, `restoreFromJournal`, `acknowledgeNotice`) (D15) |
| итог задачи на карточке — `_meta.codelab.job` по `JobSettled` (§17.9.11) | `_meta.codelab.background: {jobId, kind}` на финальном `tool_call_update` и с `state` на `tool_call` реплея; живой итог — `_codelab/background/exit` | ключ `_meta.codelab.job` зарезервирован за доской с другой формой; карточке нужна связь с задачей до её завершения (D14, D19) |
| вывод терминала клиента — только опросом `terminal/output` (§17.9.8) | при согласованном `terminalEvents` — поток `_codelab/terminal/*` (`outputSource: stream`); опрос остаётся запасным путём для клиентов без расширения | задержка до `jobs.poll_interval` и передача всего буфера на каждом опросе (D4–D6) |
| порт `BackgroundProcess` выбирает путь вывода по `kind` | новый признак `outputSource` (`stream` \| `poll`); `kind` остаётся признаком места исполнения для журнала и текста уведомления (§17.9.2.1) | у терминала с потоком и терминала с опросом один `kind`, а путь вывода разный (D6) |

**Ядро (`codelab_agent_core`), итерация 1:** `JobKillReason.user` и текст уведомления
`The background command was stopped by the user.` (§17.9.6); итоговая запись `job` с
`killedBy: "user"` и `ownerPid` (уведомление встаёт в очередь этого процесса, §17.9.10);
`JobManager.slice`, `outputChanged`; `SessionBackgroundJobs` и `AgentSession.backgroundJobs` с
экспортом из бареля. Итерация 2: `BackgroundOutputSource` в `env/background_shell.dart`, путь
`stream` в `JobManager`, экспорт константы текста заметки о потере. Остаток (задача 2.16): кольцо
кусков `JobOutputSink` — `ListQueue`, вытеснение головы O(1) вместо `List.removeAt(0)`, который на
строках `yes` останавливал цикл событий агента на 100–350 мс; контракт `offset`/`truncated` не
изменился (design.md change, D15 «Стоимость приёма», D16 «Результат после исправления»).

**ACP-адаптер (`codelab_agent_acp`):** итерация 1 — согласование `background`, метка в проекции и
реплее, отправитель потока на сессию (курсор по `slice`, объединение по `Clock`, `exit` по
`JobSettled`, сброс при `detach`), догон после `session/load`, обработчик `_codelab/background/kill`;
итерация 2 — согласование `terminalEvents`, `_meta` в `terminal/create`, реестр потоков в
`ClientRequests`, приём `_codelab/terminal/*`, процесс терминала с `outputSource` (§13.12.1).
Встроенный агент через терминал клиента (`execThroughClient`) получает метку `kind: terminal`,
остановку и поток без отдельной проводки: метка берётся из задачи, а `ClientShellOverlayEnv`
отдаёт `spawn` в `AcpClientBackgroundEnv` с потоком (тесты-стражи задач 1.9a и 2.10c).

**Принятые как есть особенности** (решения пользователя 2026-12-16, design.md change Q21, Q23 (а)):
после `session/load` строка вызова работающей задачи `kind: terminal` показывает «Output
unavailable», а кнопка Stop берёт доступность из `state` метки реплея (в метке нет `terminalId`);
незавершённая OSC без `BEL`/`ST` скрывает последующий вывод задачи до конца потока (правило очистки
общее со STO). Изменение любого из них — отдельный change.

**Чего change не делает:** интерактивного терминала (PTY, ввод, resize); переноса `exec` встроенного
агента на терминал клиента (SEEO) и показа блока `terminal` (STO); удаления опроса (он нужен чужим клиентам); маскирования вывода — на проводе, в
модели и в UI (R8-1, Q13); времени старта процесса и `pid` в `terminalEvents` версии 1 (Q7, Q11);
доски `_codelab/jobs/*`, `/tasks`, drain `codelab -p` (`add-subagent-board`); показа вывода в CLI
(Q10) и во вкладке панели Terminal (Q9).

## Реализация в change `bound-background-job-memory`

> **Статус: влит в `develop` (PR #647)**
> (`openspec/changes/archive/2026-12-16-bound-background-job-memory/`; решения Q1–Q6 — design.md, «Решения по открытым
> вопросам»; сверено с кодом ветки 2026-12-17). Раздел описывает действующее поведение; где он
> расходится с предыдущими разделами, действует он. Поправки реализации и известные пределы —
> design.md change, D2, D3, D5, «Known limits».

**Зачем.** Ревью нашло, что память под вывод фоновых задач не ограничена, хотя change
`add-background-jobs` оценивал её как «`buffer_bytes` × `max_running` на сессию»: завершённые задачи
с кольцами живут до конца сессии (M1); кольцо считает только полезные байты, а объект на строку
делает кольцо 1 МиБ на строках `y\n` ≈ 80 МиБ кучи (M2, замер design.md change, «Замер»); процесс
терминала с опросом держит закрытую сессию до разрыва соединения (L1); клиентский предел 32
завершённых представлений не считает задачи, завершённые по метке реплея.

**Отклонения и дополнения к §17.9 и к разделам выше:**

| Где | В change `bound-background-job-memory` | Почему |
|---|---|---|
| кольцо — куски по строке, старые куски вытесняются целиком, кусок длиннее кольца — хвостом (§17.9.4; D7 change `add-background-jobs`) | сплошные байты без объекта на строку, ёмкость растёт удвоением от 4 КиБ до `buffer_bytes`; правило вытеснения с порогом 4096 байт: строка до 4096 байт вытесняется целиком, длиннее — подрезается с головы по границе UTF-8; начало строки на конце данных правилу не подходит (§17.9.4) | служебные структуры на строку не входили в учёт; индекс строк на `yes` сам стоил бы в разы больше вывода (D2) |
| `list()` — все задачи сессии, включая завершённые (§17.9.2.2; D4 change `add-background-jobs`) | задачи, которые держит менеджер: работающие, останавливаемые и не больше 32 завершённых (кроме закреплённых); забытая задача — как задача, известная только по журналу | число задач сессии не ограничено, а каждая держала `_Job`, кольцо и состояние отправителя (D3) |
| память завершённой задачи — её кольцо до закрытия сессии | ступени удержания: полное кольцо (вместе с работающими ≤ `max_running`), сжатое (хвост 16 КиБ), забыта (только `id` в `_knownIds`) | оценка `buffer_bytes` × `max_running` становится верной для всей сессии (D3; решения Q2, Q5) |
| `SessionBackgroundJobs` — `list`, `slice`, `outputChanged`, `stopByUser` (§17.9.2.2) | плюс `lookup(id) → JobSnapshot?` | отправителю `background` нужно узнать, что задача забыта, до `slice`, который на неизвестный `id` бросает `StateError` (D5) |
| отправитель `background` держит поток каждой задачи до закрытия сессии | поток удаляется, когда менеджер забыл задачу; `exit` забытой завершённой задачи с вооружённым потоком отправляется по сохранённому снимку `JobSettled` один раз (удержанный до ответа на `kill` — после снятия удержания); без вооружённого потока `exit` не отправляется, лог `acp.background.exit_dropped`, итог — меткой реплея `session/load` | состояние адаптера ограничено задачами менеджера (D5) |
| `closeAll` останавливает задачи (§17.9.9, шаг 3) | затем отпускает кольца всех задач и очищает их список; `_knownIds` и очередь уведомлений остаются | внешнее удержание менеджера после закрытия стоит сотни байт, а не кольца (D6) |
| `exited` процесса терминала с опросом завершается только разрывом соединения | после ответа на `terminal/release` завершается `const ExecExit()`, как у процесса с потоком `terminalEvents` | замыкание менеджера на `exited` держало закрытую сессию до разрыва соединения (L1, D6) |

**Тексты и протокол не меняются** (решение Q3): сжатая задача у `job_output` даёт заметку
`[Note: output bytes <a>-<b> are no longer available.]` перед хвостом, забытая — `Unknown background
job: <id>. Call job_output without id to list jobs.` (`failed`) у `job_output` и `job_kill` и
`-32602 unknownJob` у `_codelab/background/kill`. Методы, поля и порядок кадров `background` и
`terminalEvents` прежние; догон сжатой задачи начинается с `offset` > 0 (§17.9.11).

**Без новых ключей** (решение Q1): 16 384 байт (`JobManager.finishedTailBytes`) и 32
(`JobManager.maxFinishedJobs`) — константы версии 1; смысл `jobs.buffer_bytes` уточнён (§17.9.12).

**Логи:** `job.output_compacted` (`job_id`, `kept_bytes`, `output_bytes`) и `job.forgotten`
(`job_id`), info, без вывода и команды; `acp.background.exit_dropped` (`session_id`, `job_id`,
`reason`: `reset` | `not_armed` | `inactive`), info, без команды и вывода (§17.9.11).

**Чего change не делает:** журнала вывода на диск (§17.9.4, `jobs.log_max_bytes`), общего предела
памяти на процесс агента, ограничения буфера терминала клиента и `TerminalMirror`, изменений
desktop и `codelab_ui`.

## 17.9.1. Назначение

`exec` держит вызов до выхода процесса или до таймаута (§6.4). Для команд, которые не
заканчиваются сами — `npm run dev`, `dart run build_runner watch`, `flutter run -d web-server`, — это
тупик: модель ждёт 120 секунд, получает таймаут, а процесс убит. Фоновая команда отделяет время
жизни процесса от вызова инструмента: `exec` с `run_in_background: true` запускает процесс и
**сразу** возвращает идентификатор задачи (`job_…`); модель продолжает работу, читает вывод по id
(`job_output`), останавливает задачу (`job_kill`), а когда процесс выходит сам, получает
**уведомление** тем же путём, что и отчёт фонового субагента (§17.3.8).

Принципы:

* **Тот же `exec`, те же разрешения.** Запуск в фоне — вызов `exec` с тем же уровнем `exec`, тем
  же шаблоном «разрешить всегда», той же проверкой критических команд и тем же запретом в режиме
  `plan` (§7). Человек видит в вопросе заголовок `Run in background: <команда>`.
* **Задача не переживает сессию.** Закрытие сессии, выход процесса агента и `AgentRuntime.dispose`
  завершают дерево процессов каждой задачи (локально) или вызывают `terminal/kill` и
  `terminal/release` (во внешнем режиме). После сбоя задачи не перезапускаются.
* **Агент не начинает ход сам** (SUB-13): уведомление входит в контекст через `steer` идущего хода
  или перед сообщением пользователя следующего `session/prompt` (в том числе пробуждения).
* **Вывод хранится отредактированным.** Секреты (§12.4) вырезаются до записи в буфер, файл и
  уведомление; позиции `offset` считаются по отредактированному потоку. *В change
  `add-background-jobs` не действует:* вывод не маскируется, как у обычного `exec` (R8-1, D9;
  раздел «Реализация в change `add-background-jobs`»).
* **Одна очередь уведомлений.** Уведомления задач и фоновых субагентов лежат в одной FIFO-очереди
  с пользовательским steering (§17.7.3.2) и доставляются ровно один раз, в том числе после сбоя.
  *В change `add-background-jobs`:* очередь — в `JobManager` той же формы, «после сбоя» — с
  итерации 2 (D1, D8).

Не входит: интерактивный ввод в фоновый процесс (`stdin` закрыт, как у `exec`, T-11 — Won't),
автоматический перевод долгой команды в фон без сообщения пользователя, перезапуск задач после
сбоя, задачи у субагентов, перенос задач между процессами агента.

## 17.9.2. Контракт

Для `serve --local-exec --workspace-root <dir>` (§15.6) фоновые команды исполняет
`LocalExecutionEnv` хоста независимо от `terminal` клиента. При `--stdio` конец stdin
завершает сервер и останавливает задачи. При `--ws` обрыв отменяет ход и обычную
команду, но уже запущенные локальные фоновые задачи живут до завершения или
закрытия сессии. После `session/load` они доступны новому владельцу.

### 17.9.2.1. Порт исполнения в фоне

Опциональная возможность `ExecutionEnv` (`env/background_shell.dart`), проверяется через `is`, как
`DirectoryListing` (§4.2):

```dart
abstract interface class BackgroundShell {
  /// Запускает команду через shell хоста и возвращается сразу после запуска процесса
  /// (локально) или ответа на terminal/create (ACP). Окружение и cwd — как у Shell.exec (§4.5).
  Future<Result<BackgroundProcess, ExecError>> spawn(String command, BackgroundExecOptions options);
}

final class BackgroundExecOptions {
  const BackgroundExecOptions({required this.cwd, this.env = const {}, required this.outputByteLimit,
      this.onTerminal});
  final String cwd;                                   // абсолютный путь внутри корня (BoundedEnv)
  final Map<String, String> env;
  final int outputByteLimit;                          // ACP: outputByteLimit terminal/create; локально — размер кольца
  final void Function(String terminalId)? onTerminal; // ACP: встраивание терминала в tool_call
}

abstract interface class BackgroundProcess {
  BackgroundEnvKind get kind;                         // local | terminal — где исполняется
  BackgroundOutputSource get outputSource;            // stream | poll — как приходит вывод (запланировано, ниже)
  int? get pid;                                       // local; null на ACP
  DateTime? get processStart;                         // local: время старта по `ps -o lstart=`; для проверки при восстановлении
  String? get terminalId;                             // ACP
  /// local: поток сырых чанков stdout+stderr в порядке поступления (Utf8Decoder allowMalformed).
  /// ACP: пустой поток — вывод забирается через snapshot().
  Stream<String> get chunks;
  /// ACP: terminal/output (полный текущий вывод клиента, truncated, exitStatus). local: не используется.
  Future<Result<TerminalSnapshot, ExecError>> snapshot();
  /// Код или сигнал выхода. local: Process.exitCode; ACP: exitStatus из snapshot() (опрос, §17.9.8).
  Future<ExecExit> get exited;
  /// local: завершение дерева процессов (§4.6, шаг 6); ACP: terminal/kill. Идемпотентно.
  Future<void> kill();
  /// ACP: terminal/release (ровно один раз, ошибка только логируется); local: закрыть пайпы.
  Future<void> release();
}
enum BackgroundEnvKind { local, terminal }
enum BackgroundOutputSource { stream, poll }
final class ExecExit { final int? exitCode; final String? signal; }
final class TerminalSnapshot { final String output; final bool truncated; final ExecExit? exit; }
```

`LocalExecutionEnv` и `AcpClientExecutionEnv` реализуют `BackgroundShell`; `BoundedEnv`
пробрасывает его с теми же проверками `cwd`, что у `exec` (§4.4); `MemoryExecutionEnv` — нет.
*В change `add-background-jobs`* (D3, D15): порт итерации 1 — в сокращённом составе (§4.2);
`BoundedEnv` и `ListingOverlayEnv` реализуют порт, только если его реализует внутренний env
(ENV-4, §4.2 «Правило обёрток»); env клиента ACP получает возможность с итерации 3 и только при
`clientCapabilities.terminal: true` (раздел «Реализация в change `add-background-jobs`»). У
хоста с `localEnv` без `shellThroughClient` фоновые команды исполняются
локально, как и обычные.

**Источник вывода `outputSource`** (change `stream-background-job-output`,
итерация 2, D6; реализовано — `BackgroundOutputSource` в `env/background_shell.dart`). `JobManager` выбирает путь вывода не по `kind` (где
исполняется процесс — это нужно журналу и тексту уведомления), а по тому, как приходят данные:

| | `local` | `terminal`, `stream` (`terminalEvents` согласован) | `terminal`, `poll` (запасной путь) |
|---|---|---|---|
| `outputSource` | `stream` | `stream` | `poll` |
| `pid` | pid процесса | `null` | `null` |
| `chunks` | чанки пайпов | `text` принятых `_codelab/terminal/output` после проверки `offset`; закрывается раньше, чем завершается `exited` | пустой поток |
| `exited` | код или сигнал | `exitStatus` из `_codelab/terminal/exit` после последнего `output`; `ExecExit.lost()` при разрыве | только `ExecExit.lost()` |
| `snapshot()` | не вызывается | менеджером не вызывается; `terminal/output` по-прежнему доступен | `terminal/output` |
| `kill()` | дерево процессов | `terminal/kill` | `terminal/kill` |
| `release()` | отписка | `terminal/release` ровно один раз | то же |

* `outputSource == stream` — путь локальной задачи: подписка на `chunks`, выход из `exited`, сброс
  остатка до финального перехода; таймера опроса, `TerminalMirror` и внеочередного опроса перед
  `job_output` и `job_kill` нет.
* `outputSource == poll` — путь зеркала терминала (§17.9.8) без изменений.
* Остановка зависит от `kind`, а не от источника: `local` — дерево процессов; `terminal` — один срок
  `killTimeout` на `terminal/kill`, ожидание итога и ответа `terminal/release`, `terminal/release`
  ровно один раз. Ожидание итога при `stream` — завершение `exited` (уведомление `exit`) без
  финального `terminal/output`, при `poll` — финальный `snapshot()`.
* `LocalExecutionEnv` и тестовые фейки отдают `stream`. Отвергнуто: выбирать путь по `kind` и наличию
  `snapshot()` (смешивает два свойства); типизированный поток событий со смещениями вместо `chunks`
  (меняет используемую сигнатуру порта и всех реализаций, `codelab_agent_core/AGENTS.md` §3 (в)).

### 17.9.2.2. Ядро: задачи сессии

Файлы `codelab_agent_core/lib/src/jobs/`:

```dart
typedef JobId = String;                               // 'job_' + 8 символов [0-9a-z] от IdGenerator, уникален в сессии

enum JobState { running, exited, killed, timedOut, lost, interrupted }   // всё, кроме running, — терминальное
enum JobKillReason { model, user, sessionClose, timeout, drain }

final class JobSpec {
  final String toolCallId;                            // вызов exec, который запустил задачу
  final String command, cwd;
  final Duration maxDuration;                         // аргумент timeout или jobs.max_duration
  final ContentTrust trust;                           // классификация команды при запуске (§6.3.6, §10.6)
  final bool yielded;                                 // задача получена уступкой (§17.9.7)
}

final class JobSnapshot {
  final JobId id; final String toolCallId, command, cwd;
  final BackgroundEnvKind kind;
  final JobState state;
  final int? exitCode; final String? signal;
  final JobKillReason? killedBy;
  final DateTime startedAt; final DateTime? endedAt;
  final int outputBytes;                              // длина отредактированного потока на сейчас
  final String? logPath;                              // абсолютный путь журнала вывода или null (§17.9.4)
  final bool yielded;
}

final class JobRead {                                 // результат чтения вывода
  final JobSnapshot job;
  final String text;                                  // отредактированный текст [from, to)
  final int from, to, total;                          // байтовые позиции отредактированного потока
  final List<(int, int)> gaps;                        // недоступные диапазоны внутри [from, to)
}

final class JobNotice {
  final JobId id; final JobSnapshot job;
  final String tail;                                  // последние строки вывода (§17.9.6)
  final DateTime settledAt;
}

abstract interface class JobManager {                 // один на AgentSession, создаётся при capability backgroundJobs
  /// Лимит jobs.max_running проверяется здесь; Err — текст для модели.
  Future<Result<JobSnapshot, String>> start(JobSpec spec, BackgroundProcess process);
  bool contains(JobId id);
  JobSnapshot? lookup(JobId id);
  List<JobSnapshot> list();                           // все задачи сессии в порядке запуска, включая завершённые
  Future<JobRead> read(JobId id, {int? offset, int? tailLines, Duration wait = Duration.zero});
  /// Терминальная задача — без изменений, возвращает её снимок. cancel ограничивает только
  /// внеочередной опрос терминала перед остановкой модели (в change — D15.3).
  Future<JobSnapshot> kill(JobId id, JobKillReason reason, {CancelToken? cancel});
  /// Закрытие сессии: kill(sessionClose) всем running, ожидание не дольше 5 с на задачу (ENV-5).
  Future<void> closeAll();
  // Очередь уведомлений — та же форма, что у SubagentManager (§17.3.8):
  List<JobNotice> takePendingNotices();               // FIFO по settledAt
  int get pendingNoticeCount;
  Stream<void> get noticesChanged;
  Stream<JobEvent> get events;                        // JobStarted, JobSettled — для журнала, доски и логов
}

final class JobStarted extends AgentEvent { final JobSnapshot job; }   // уровень AgentSession, как SubagentStarted
final class JobSettled extends AgentEvent { final JobSnapshot job; final bool notice; }
final class JobNoticeOrigin extends MessageOrigin { final JobId id; const JobNoticeOrigin(this.id); }   // §17.7.2.1
```

`ToolServices` (§6.2) получает поле `JobManager? jobs`; при выключенной capability оно `null`,
и инструментов задач нет (правило «выключено — невидимо», §10.9).

*В change `add-background-jobs`:* конкретный класс в составе итерации 1, лимит в две фазы
(`startRefusal()` и повтор в `start`), очередь просмотром и подтверждением (`pendingNotices`,
`acknowledgeNotice`) вместо `takePendingNotices()`, курсор `advanceCursor`; `events` и
`JobStarted`/`JobSettled` — с итерации 2, `kind` — с итерации 3 (раздел «Реализация в change
`add-background-jobs`», «API `JobManager` в change»).

*В change `bound-background-job-memory`* (D3, D4): `list()` и `lookup` видят только задачи, которые
держит менеджер, — работающие, останавливаемые и не больше 32 (`maxFinishedJobs`) завершённых.
Сверх предела забывается самая ранняя по `endedAt` завершённая задача, кроме закреплённых: с
уведомлением в очереди менеджера и держащих слот (`occupiesSlot`, сбой `kill()` до выхода процесса,
JOB-7). Снятое закрепление (подтверждение уведомления, выход процесса, державшего слот) забывает
задачу сразу, если завершённых больше 32, иначе — при следующем завершении сверх предела.
Список задач и это удержание ведёт внутренний `JobStore` (`jobs/job_store.dart`), очередь
уведомлений — `JobNoticeQueue` (`jobs/job_notice_queue.dart`); обоими владеет `JobManager`.
`_knownIds` и очередь уведомлений не ограничены (design.md change, «Known limits»). Забытая задача удаляется из списка, её `id` уходит в `_knownIds` (новый `id` его не
повторит), кольцо отпускается; для модели и хоста она неотличима от задачи, известной только по
журналу (`Unknown background job: …`, D13.7 change `add-background-jobs`). `closeAll()` после
ожидания остановок отпускает кольца всех задач и очищает список; `list()` закрытого менеджера пуст.

**Доступ хоста к задачам сессии `SessionBackgroundJobs`** (change
`stream-background-job-output`, итерация 1, D15; реализовано — `jobs/session_background_jobs.dart`). `JobManager` закрыт в сессии: его
держит `AgentSession` и отдаёт только инструментам через `ToolServices.jobs`. ACP-адаптеру для
вывода в UI нужны список задач, чтение вывода с позиции, сигнал «вывод изменился» и остановка
пользователем — но не владение (`start`, `restoreFromJournal`, `acknowledgeNotice`). Поэтому хост
получает тонкую обёртку (имена совпадают с кодом на 2026-12-15; экспорт из бареля ядра):

```dart
final class SessionBackgroundJobs {                   // обёртка над JobManager сессии
  List<JobSnapshot> list();                           // задачи в памяти, как job_output без id
  JobOutputSlice slice(JobId id, {required int from, required int maxBytes});
                                                      // {from: фактическое начало ≥ начала кольца,
                                                      //  text: целые символы, total}
  Stream<JobId> get outputChanged;                    // сигнал без данных, по образцу noticesChanged
  Future<JobSnapshot> stopByUser(JobId id);           // JobManager.kill(id, JobKillReason.user)
  bool contains(JobId id);
  JobSnapshot? lookup(JobId id);                      // change bound-background-job-memory, D5:
                                                      // null — задача забыта или неизвестна
}
// AgentSession.backgroundJobs → SessionBackgroundJobs? — null без фонового режима
```

* **`contains`** (change `background-job-contains`, D1). Хост делегирует проверку `JobManager.contains`.
  Менеджер синхронно проверяет `_jobs.containsKey(id)` без создания `JobSnapshot` и обращения к процессу.
  Результат совпадает с `lookup(id) != null`. Пока менеджер хранит задачу, даже завершённую, он возвращает
  `true`. Для неизвестного или забытого идентификатора и после завершения `closeAll()` он возвращает
  `false`. Наличие идентификатора в `_knownIds` на результат не влияет.

* **`lookup`** (change `bound-background-job-memory`, D5) возвращает снимок через `JobManager.lookup`.
  `list()` хоста показывает те же задачи, что и у менеджера (без забытых). Перед `slice` хост проверяет
  наличие задачи через `contains`. Чтение среза по неизвестному `id` остаётся ошибкой вызывающего
  (`StateError`).

* **Сигнал и чтение вместо потока данных.** Отправитель ACP сам берёт срез со своего курсора;
  медленный потребитель не копит данные в ядре — кольцо уже ограничено `jobs.buffer_bytes`. Тот же
  приём, что `noticesChanged` и `pendingNotices`. Завершение задачи адаптер узнаёт из `JobSettled`.
* `slice` не добавляет заметок о потере: пропуск виден по `from` (больше запрошенного), текст для
  человека строит клиент. `slice` и `stopByUser` не двигают курсор `job_output` модели.
* **`JobKillReason.user`.** Остановка ставит уведомление модели с фразой
  `The background command was stopped by the user.` (§17.9.6) и даёт итоговую запись `job` с
  `killedBy: "user"` без поля `notice` и с `ownerPid` (уведомление встаёт в очередь этого процесса,
  §17.9.10). Остальное — как у `job_kill`: дерево процессов у `local`, `terminal/kill` и
  `terminal/release` у `terminal`, срок `killTimeout`. Остановка завершённой задачи возвращает её
  снимок без действий.
* Почему обёртка, а не методы `AgentSession`: четыре связанных метода одной ответственности, и `null`
  без фонового режима выражает «у сессии нет задач» одним значением (`AGENTS.md` §13: стабильная
  граница пакета). Отвергнуто: вывод в `Agent.emit` (событие на каждый кусок шло бы через писатель
  журнала и всех подписчиков); `Stream` с данными (без обратного давления копит память у медленного
  соединения); публичный `AgentSession.jobs` → `JobManager` (отдаёт владение).

### 17.9.2.3. Инструменты

**`exec`** (§6.4) получает параметр, если capability `backgroundJobs` включена:

```json
"run_in_background":{"type":"boolean","default":false,"description":"Start the command in the background and return at once with a job id. Use it for dev servers, watchers and other commands that run until stopped. You will receive a notice when the command exits. Read its output with job_output and stop it with job_kill. Stop background commands you no longer need before you finish."}
```

Описание `timeout` в этом случае рендерится как `Timeout in seconds. Default 120, maximum 3600. For a background command the default and the maximum are <maxDurationSeconds>.`, где
`<maxDurationSeconds>` — `jobs.max_duration` в секундах.

Новые инструменты регистрируются вместе с `exec` (§10.7), только при capability `backgroundJobs`:

| Инструмент | Параметры | tier / kind | Режим пакета |
|---|---|---|---|
| `job_output` | `id` (необязательный); `offset` (int ≥ 0); `tail` (1–2000 строк); `wait_seconds` (0–120, по умолчанию 0) | `read` / `read` | `parallel` |
| `job_kill` | `id` (обязательный) | `read` / `think` (в change `add-background-jobs` — `other`, D1) | `sequential` |

```json
{"name":"job_output","parameters":{"type":"object","properties":{
  "id":{"type":"string","description":"Job id returned by exec with run_in_background. Omit it to list the background jobs of this session."},
  "offset":{"type":"integer","minimum":0,"description":"Byte offset in the job output to read from, as given by next_offset in an earlier result. Default: continue after the output you read last time."},
  "tail":{"type":"integer","minimum":1,"maximum":2000,"description":"Return only the last N lines of the output."},
  "wait_seconds":{"type":"integer","minimum":0,"maximum":120,"default":0,"description":"Wait up to this many seconds for new output or for the job to exit."}}}}
{"name":"job_kill","parameters":{"type":"object","properties":{
  "id":{"type":"string","description":"Job id to stop."}},"required":["id"]}}
```

Описания инструментов — `prompts/tool_descriptions/job_output.md` и `job_kill.md` (§11.2);
секция `tools/exec` (§11.5) получает абзац `prompts/tools/exec_background.md`:

```text
Use exec with run_in_background for commands that keep running, such as dev servers and file
watchers. Do not use it for builds or tests that finish on their own. A background command keeps
running until it exits, you stop it with job_kill, or the session ends. When it exits you receive
a notice. Its output is kept outside of the conversation; read it with job_output.
```

**Решение: отдельные `job_output` и `job_kill`, а не `agent_status`/`agent_cancel`.** У субагента
и у задачи разные результаты: отчёт против потока байтов с позициями и хвостом; общий инструмент
потребовал бы взаимоисключающих параметров (`offset`, `tail` бессмысленны для субагента) и
двух форм ответа. Кроме того, `task_*` есть только при `subagents.background`, а задачи — при
`backgroundJobs`, и одна возможность не должна зависеть от другой. Форма заимствована целиком:
`job_output` без `id` — список, как `agent_status` без `id`; `wait_seconds` — тот же диапазон;
`job_kill` не спрашивает разрешения (уровень `read`; кроме режима `ask`, где по §7.3 спрашивается и он), как `agent_cancel`. Человеку оба вида фоновой работы видны в
одной команде `/tasks` (§17.9.11).

**Тексты результатов** (английские, фиксированы; `<d>` — длительность в секундах с одним знаком
после запятой и суффиксом ` s`):

| Ситуация | Текст | outcome |
|---|---|---|
| запуск | `Started background job <id>: <command>. Its output is saved to <logPath>. You will receive a notice when it exits. Use job_output to read its output and job_kill to stop it.` (без журнала вывода — без второго предложения) | `completed` |
| лимит | `Background job limit reached: at most <N> run at once. Stop one with job_kill or wait for a notice.` | `failed` |
| `run_in_background` у субагента | параметра нет в схеме (§17.9.3, шаг 1) | — |
| `job_output` без `id`, задач нет | `No background jobs.` | `completed` |
| `job_output` без `id` | по строке на задачу: `<id> <state> <d> "<command>"`, где `<state>` — `running`, `exited <code>`, `killed`, `timed_out`, `lost`, `interrupted` | `completed` |
| неизвестный `id` | `Unknown background job: <id>. Call job_output without id to list jobs.` | `failed` |
| `offset` и `tail` вместе | `Use either offset or tail, not both.` (`preflight`, §6.2) | `failed` |
| `job_output` с `id` | строка-заголовок, затем текст (ниже) | `completed` |
| `job_kill` running-задачи | `Stopped background job <id> (<command>) after <d>.` + при непустом выводе `\nLast output:\n<до 20 строк хвоста>` | `completed` |
| `job_kill` терминальной задачи | `Background job <id> is not running (state: <state>).` | `completed` |

Заголовок `job_output`:

```text
[job <id> <status>; output bytes <from>-<to> of <total>; next_offset=<to>]
```

`<status>`: `running for <d>`, `exited with code <N> after <d>`, `was killed by signal <SIG> after <d>`
(выход по сигналу без `job_kill`), `was stopped after <d>`, `timed out after <d>`, `was lost after <d>`,
`was interrupted`. Пустой текст — строка `(no new output)`. Недоступный диапазон внутри
`[from, to)` — отдельная строка `[Note: output bytes <a>-<b> are no longer available.]` на его месте.
Если после `to` есть ещё вывод (сработал лимит усечения) — последняя строка
`[More output is available: call job_output again to continue from offset <to>.]`.

## 17.9.3. Алгоритм: запуск

`ExecTool.execute` (§6.4) при `run_in_background: true`:

```text
1  schema: параметр run_in_background есть, только если services.jobs != null и сессия —
   не дочерняя (у субагента параметра нет, инструменты job_* в его набор не входят, SUB-1)
2  timeout: нет → maxDuration := jobs.max_duration; есть → привести к 1..max_duration с [Note: …]
   (exec.default_timeout и предел 3600 к фоновой команде не применяются)
3  разрешение — до execute, единая точка исполнения (§6.3.1): tierOf = exec, permissionPattern —
   тот же, что у обычного exec (по команде, без учёта run_in_background), present().title =
   "Run in background: <command>"; критические шаблоны спрашиваются всегда (§7.6)
4  лимит: число задач в состоянии running ≥ jobs.max_running → текст лимита, outcome failed,
   процесс не запускается
5  env is! BackgroundShell → "Background commands are not available in this environment." (failed)
6  p := await env.spawn(command, BackgroundExecOptions(cwd, env: exec.env + секреты (§4.5),
       outputByteLimit: jobs.buffer_bytes, onTerminal: → ToolCallProgress с terminal))
   Err(spawnFailed | shellUnavailable | outsideWorkspace) → тексты §6.4 (failed)
7  trust := OutputTrustPolicy.classify(exec, args) (§10.6) — фиксируется на всю жизнь задачи
8  job := await jobs.start(JobSpec(toolCallId, command, cwd, maxDuration, trust), p)
   внутри start, синхронно до первого await после выдачи id:
     a. id := 'job_' + IdGenerator.nextChars(8) (повтор при коллизии, как RecordId §8.4)
     b. открыть журнал вывода (§17.9.4); запустить приём вывода и таймер maxDuration
     c. emit JobStarted → SessionWriter пишет job{status: running} (durable) — ДО возврата из start
9  вернуть текст запуска; outcome completed; ToolCallFinished(exec) — сразу (JOB-2)
```

*В change `add-background-jobs`:* шаг 4 — `jobs.startRefusal()`; шаг 8 повторяет проверку лимита и
закрытия и при отказе останавливает и отпускает процесс `p`, возвращая тот же текст (D4); шаг 8b —
без журнала вывода, шаг 8c — с итерации 2.

Запись `job` со `status: running` пишется раньше результата `exec`: если процесс агента упадёт
между ними, восстановление (§17.9.9) найдёт задачу и по записи, и по синтетическому результату
`interrupted` вызова `exec` (§8.8).

## 17.9.4. Алгоритм: буфер, журнал вывода, редакция

У задачи три хранилища одного отредактированного потока байтов (позиции — UTF-8 байты после
редакции, с 0):

| Хранилище | Где | Объём | Что даёт |
|---|---|---|---|
| кольцевой буфер | память `JobManager` | последние `jobs.buffer_bytes` (1 МиБ) | хвост для уведомления и `tail`; чтение после переполнения журнала |
| журнал вывода | `<каталог выноса сессии>/job_<id>.log` (§17.4, §8.9) | первые `jobs.log_max_bytes` (16 МиБ) | чтение с любого `offset`, `read` модели, просмотр человеком |
| терминал клиента | только внешний режим: буфер `terminal/create` у клиента | `outputByteLimit = jobs.buffer_bytes` | источник для зеркала (§17.9.8) |

**Приём вывода** (`JobOutputSink`, на каждый чанк сырого текста):

```text
1  pending += chunk
2  пока в pending есть '\n': line := до '\n' включительно; emit(Redactor.redact(line))
3  нет '\n', но pending ≥ 4096 байт или 250 мс без новых чанков (приглашение dev-сервера без
   перевода строки) → emit(Redactor.redact(pending)); pending := ''
4  emit(text): ring.add(text); log.append(text) (если журнал открыт и не исчерпан); total += bytes(text)
5  при выходе процесса — сброс pending по шагу 3 без ожидания
```

*В change `add-background-jobs`* (D7): шаг 4 — только `ring.add(text)`. Кольцо всегда хранит не
больше `jobs.buffer_bytes`: старые куски вытесняются целиком; кусок длиннее кольца (строка с `\n` из
одного большого чанка или сброс шага 3) хранится последними ≤ `buffer_bytes` байтами от границы
символа UTF-8, его голова — недоступный диапазон (gap), `total` растёт на весь кусок; в `tail` хвост
такого куска — одна строка. Хвост уведомления (≤ 2048 байт) режется так же.

*В change `bound-background-job-memory`* (D2, D3; решения Q2, Q4, Q5; реализован — `jobs/job_output_sink.dart`, `jobs/job_store.dart`) кольцо
и удержание вывода устроены так:

* **Кольцо — сплошные байты.** Объекта и отдельного массива на строку нет: границы строк ищутся по
  `\n` в самих данных. Хранилище — кольцевой массив байт (или список блоков по 4 КиБ), ёмкость растёт
  удвоением от 4 КиБ до `buffer_bytes` (реализация — одна кольцевая `Uint8List`); целые строки чанка кодируются в UTF-8 одним вызовом и
  копируются; видов `sublistView` на чужой буфер нет. Память кольца с учётом служебных структур — не
  больше `buffer_bytes` плюс постоянная, данные — не больше `buffer_bytes`. Остаток без `\n` и сброс
  по 4096 байтам и 250 мс (шаги 1–3, 5) не меняются; `read`/`slice` — копия диапазона за
  O(`maxBytes`), `tail` — поиск `\n` с конца.
* **Правило вытеснения.** Нужно освободить место до позиции `c = конец − buffer_bytes`. Ищется
  ближайшее начало строки `e ≥ c` (байт после `\n`). Если `e − c ≤ 4096`, начало кольца встаёт на
  `e` — строка вытесняется целиком, как раньше. Иначе начало встаёт на `c`, сдвинутое вперёд до
  границы символа UTF-8: строка длиннее 4096 байт подрезается с головы ровно на нехватку места, а не
  теряется целиком. Строка длиннее кольца — частный случай того же правила (флага «кусок длиннее
  кольца» нет). Начало строки, совпадающее с концом данных (`\n` — последний байт), правилу не
  подходит: начало встаёт на `c` по границе UTF-8, иначе кольцо опустело бы; так же при сжатии
  (design.md change, D2, поправка реализации). Порог 4096 — это `flushBytes`: длинная строка без `\n` и раньше попадала в кольцо
  кусками по ~4096 байт; недозаполнение кольца после вытеснения — не больше 4096 байт. Подрезанная
  строка в `tail` — одна строка. Кэш позиции поиска `\n` держит поиск амортизированно O(1) на байт
  (не повторяет регрессию, снятую задачей 2.16 change `stream-background-job-output`).
* **Ступени удержания** (на сессию):

  | Ступень | Какие задачи | Память на задачу | Сколько |
  |---|---|---|---|
  | полное кольцо | работающие, останавливаемые, недавно завершённые | ≤ `buffer_bytes` | вместе ≤ `max_running` |
  | сжатое кольцо | завершённые, вытесненные из полной ступени | ≤ 16 КиБ (`finishedTailBytes`) | завершённых в памяти ≤ 32 |
  | забыта | завершённые сверх 32, кроме закреплённых (§17.9.2.2) | 0, только `id` в `_knownIds` | без предела, десятки байт на `id` |

  Сжатие — синхронно в `start` после повторной проверки лимита и до регистрации новой задачи: пока
  несжатых колец (с новым) больше `max_running`, кольцо самой ранней по `endedAt` задачи с
  завершённой остановкой сжимается тем же правилом вытеснения до 16 КиБ и копируется в массив точного
  размера. Работающие и останавливаемые задачи не сжимаются. Жертва находится не всегда: задача,
  вышедшая сама, до конца `release()` процесса (не дольше `killTimeout`) слот не занимает, но и не
  сжимается — полных колец временно бывает до `2 × max_running`; досжимает следующий `start` (design.md
  change, D3, п. 1). Забывание проверяет одна идемпотентная функция удержания — при завершении
  остановки задачи, подтверждении уведомления и выходе процесса задачи со сбоем остановки; в `start`
  она не вызывается (запуск не добавляет завершённых).
  Позиции не перезапускаются: `total` сохраняется, начало сжатого кольца — обычное вытеснение, курсор
  модели не трогается и при следующем чтении сдвигается за заметку о недоступных байтах (D7 п. 4
  change `add-background-jobs`). Хвост уведомления собирается при постановке и от сжатия не зависит.
* **Оценка** колец вывода на сессию: по умолчанию (`max_running` 4, `buffer_bytes` 1 МиБ) — не больше
  4 МиБ + 28 × 16 КиБ ≈ 4,4 МиБ при любой длине строк и любом числе задач; максимум (16 × 16 МиБ) —
  не больше 256 МиБ + 448 КиБ. Плюс остаток строки без `\n` на работающую задачу и `ManagedJob` со
  снимком на задачу в памяти.
* **Журнал вывода** (ниже) этим change не вводится; когда он появится, сжатое кольцо станет кэшем, а
  заметка о недоступных байтах уйдёт для байт из журнала.

Редакция построчная (§12.4): секрет, разрезанный принудительным сбросом шага 3 посреди строки
длиннее 4 КиБ, может не распознаться — то же ограничение, что у потоковых `ToolCallProgress`
обычного `exec`. Сырой текст нигде не хранится (JOB-5).

**Журнал вывода.** Файл в каталоге выноса сессии (`SpillStore.dirOf`, §17.4.2): поэтому на него
действуют те же правила, что на файлы выноса, без новых механизмов — корень только для чтения в
`BoundedEnv` (модель может `read`/`search` журнала, писать в него не может, §17.4.4), удаление
вместе с каталогом сессии (§17.4.7), квота сессии `tools.spill.max_session_bytes` (байты журналов
считаются вместе с выносами). Отличие от выноса — запись не атомарная, а дописыванием:

```text
open:   capability outputSpill off → журнала нет (logPath = null, хранится только кольцо)
        путь := dir + '/job_<id>.log'; файл создаётся при первом emit (FileMode.append)
append: written + bytes > log_max_bytes или used + bytes > max_session_bytes →
          дописать строку '[Note: the log reached its size limit; later output is kept only in
          memory (the last <buffer_bytes> bytes).]' и закрыть журнал (дальше — только кольцо)
        ошибка записи → лог job.log_failed, журнал закрыть, задача продолжает работу
close:  при терминальном состоянии — flush и закрыть; размер и число строк — в итоговую запись job
```

Доверие при чтении журнала моделью (`read`, `search`): `SpillService.lookup` (§17.4.4) находит
и журналы задач — по полю `log` записи `job` (`trust`, `source: "exec"`), поэтому вывод
недоверенной команды и при чтении файла остаётся в ограде `source="exec"`.

## 17.9.5. Алгоритм: `job_output` и `job_kill`

```text
job_output(id?, offset?, tail?, wait_seconds):
1  id нет → строки списка (§17.9.2.3) по jobs.list(); конец
2  job := lookup(id); нет → текст unknown id (failed)
3  wait_seconds > 0 и job.state == running и (tail == null и from(offset) ≥ total) →
     ждать первое из: новый вывод после from, терминальное состояние, wait_seconds, отмена хода
4  tail задан → from := позиция начала последних tail строк кольца; to := total
   иначе from := offset ?? cursor[id] (0 у новой задачи); from > total → from := total
5  собрать текст [from, …): из журнала, пока позиция < log.written, затем из кольца;
   позиции, которых нет ни там, ни там (журнал закрыт, кольцо уже вытеснило) → gap
6  усечение головы §6.3.5 (2000 строк / 50 КиБ): to := конец последней взятой строки
7  cursor[id] := max(cursor[id], to)    — только при чтении без tail
8  результат: заголовок, текст с пометками gap, строка «More output…» при to < total;
   ограда по job.trust: untrusted → <untrusted-content source="exec"> (§6.3.6)
```

*В change `add-background-jobs`* (D7): шаги 3–5 выполняет `JobManager.read` (без журнала — только
кольцо; без `offset` и `tail` `from` — курсор менеджера, `read` курсор не меняет). Шаг 6 — в
инструменте общей функцией `truncateHead`; `to` — конец реально показанного, а если первая строка
длиннее лимита байт — конец её показанной части. Шаг 7 — `jobs.advanceCursor(id, to)` из
инструмента при чтении без `tail`, курсор только растёт.

`job_output` результат не выносится (`spillable == false`): весь вывод уже лежит в журнале, а
лимит усечения и `next_offset` дают дочитать остальное. Поведение `cursor` — «продолжить с того
места, где остановился»: два вызова подряд без `offset` не возвращают один текст дважды.

```text
job_kill(id):
1  job := lookup(id); нет → текст unknown id (failed); терминальная → текст «not running»
2  (snapshot, хвост) := await jobs.killAndReadTail(id)   (причина model):
     a. state := killed; endedAt; таймер maxDuration снят
     b. local: process.kill() — дерево процессов (§4.6, шаг 6); ACP: terminal/kill, затем
        финальный snapshot() в зеркало (§17.9.8), затем terminal/release (finally)
     c. сброс pending, закрытие журнала
     d. emit JobSettled(job, notice: false) → запись job{status: killed, killedBy: "model",
        notice: false} (durable) — ДО результата job_kill
3  результат: текст остановки с хвостом ≤ 20 строк (ограда по trust)
```

Хвост берётся вместе с остановкой, а не отдельным `read`: задача без уведомления не закреплена, и
при 32 завершённых с неподтверждёнными уведомлениями менеджер забывает её сразу после остановки
(change `bound-background-job-memory`, D3). До чтения хвоста `killAndReadTail` её удерживает.

Задача, которую остановила сама модель, уведомления не получает (`notice: false`): результат
`job_kill` уже сообщил итог. Остановка человеком (`/tasks cancel`, доска) и всеми прочими
причинами уведомление даёт: модель должна узнать, что её dev-сервер больше не работает.

## 17.9.6. Алгоритм: завершение и уведомление

Задача становится терминальной по одной из причин:

| Причина | `state` | `killedBy` | Уведомление |
|---|---|---|---|
| процесс вышел сам (любой код, сигнал не от агента) | `exited` | — | да |
| `job_kill` | `killed` | `model` | нет |
| `_codelab/background/kill` из UI клиента (change `stream-background-job-output`, итерация 1, §13.12.1), `/tasks cancel` | `killed` | `user` | да |
| остановка из drain `codelab -p` (§17.3.9, шаг 8) — `_codelab/background/kill` с `reason: "drain"` (D19 change `stream-background-job-output`; было `_codelab/jobs/kill`) | `killed` | `drain` | да: запись пишется до закрытия и запечатывания, уведомление доставляется при `--resume` |
| закрытие сессии, выход процесса (§17.9.9) | `killed` | `sessionClose` | да, если сессия не запечатана; доставляется при следующем открытии |
| истёк `maxDuration` | `timedOut` | `timeout` | да |
| внешний режим: соединение клиента закрыто окончательно (§17.9.8) | `lost` | — | да |
| восстановление после сбоя (§17.9.9) | `interrupted` | — | да |

По `JobSettled(job, notice: true)`:

```text
1  итоговая запись job{status, exitCode?, signal?, killedBy?, endedAt, log{bytes, lines}} — durable
2  notice := JobNotice(job, tail := последние 20 строк, не больше 2048 байт, из кольца)
   добавить в FIFO pending; noticesChanged; лог job.end
3  текст уведомления (user-сообщение, origin "job_notice"):
     <job-notice id="<id>" status="<state>" exit_code="<N | none>" duration="<d>" command="<command>">
     <фраза статуса> <фраза вывода>
     </job-notice>
     + tail (если не пуст) отдельным блоком текста, всегда — при любом trust — внутри
       <untrusted-content source="exec"> (маркеры экранированы, §6.3.6); блок <job-notice>
       не огораживается — его составляет ядро
   command в атрибуте: кавычки → ', переводы строк → пробел, не длиннее 200 символов с '…'
4  ход идёт → agent.steer(message, origin: JobNoticeOrigin(id)); иначе — ждать следующего prompt()
5  доставка = запись message{role: user, origin: "job_notice", jobId} и MessageStarted;
   из pending уведомление удаляется только после этой записи
6  AgentSession.prompt(content) при непустом pending (задачи и субагенты): сначала все
   уведомления по одному user-сообщению в порядке settledAt (субагентов — по времени итоговой
   записи; при равенстве — по id), затем content пользователя; всё — в одном ходе (§17.3.8, шаг 6)
   механизм — Agent.prompt(content, leading: [(уведомление, JobNoticeOrigin(id)), …]): leading
   встаёт в транскрипт до content со своим origin и не входит в TurnStarted.input (§5.4, шаг 1;
   §5.6); не через steer — steering опрашивается после слов пользователя (§5.4, шаг 3)
   (design.md change add-background-jobs, D8)
```

Почему хвост уведомления огорожен всегда, а результаты `job_output`/`job_kill` — по `job.trust`
(§17.9.5): уведомление приходит модели сообщением роли `user`, и его текст получает авторитет
слов пользователя. Доверие §10.6 оценивает команду, а не данные, которые она печатает: вывод и
доверенной команды (`npm run dev`) несёт внешние данные — строки HTTP-запросов, сообщения пакетов
из `node_modules` — и может содержать инъекцию или поддельный `<job-notice>`. Результат
инструмента уже идёт с ролью `tool` и огораживается по тому же правилу, что обычный `exec`
(решение пользователя 2026-12-10, design.md change `add-background-jobs`, D6, D8).

Фразы статуса (фиксированы):

| `state` | Фраза статуса |
|---|---|
| `exited` | `The background command exited with code <N>.`; выход по сигналу — `The background command was terminated by signal <SIG>.` |
| `killed`, `user` | `The background command was stopped by the user.` |
| `killed`, `drain` | `The background command was stopped because the headless run ended.` |
| `killed`, `sessionClose` | `The background command was stopped because the session was closed.` |
| `timedOut` | `The background command was stopped after reaching its time limit of <d>.` |
| `lost` | `The background command was lost: the client terminal that ran it is no longer available.` |
| `interrupted` | `The background command stopped being tracked: the session was closed or the agent process stopped while it was running.` + одно из: ` It was terminated during recovery.`, ` It may still be running (pid <pid>).`, ` It ran in the client terminal; its state is unknown.` |

Фраза вывода: есть журнал — `The last lines of its output follow. Full output: <logPath>. Use job_output with offset to read more.`; журнала нет, кольцо живо — `The last lines of its output follow. Use job_output to read more.`; вывода нет — `It produced no output.`; после восстановления без журнала — `Its output is no longer available.`

Пример уведомления:

```text
<job-notice id="job_k3f9a1c2" status="exited" exit_code="1" duration="8.4 s" command="npm run dev">
The background command exited with code 1. The last lines of its output follow. Full output: /Users/me/.codelab/sessions/work-demo-9c3e51a7/2026-10-21T08-00-00-000Z_01JB8Q2W6R9T3M5K7N1P4X8Z0C/spills/job_k3f9a1c2.log. Use job_output with offset to read more.
</job-notice>
```

```text
Error: listen EADDRINUSE: address already in use :::3000
    at Server.setupListenHandle [as _listen2] (node:net:1817:16)
```

**Общая очередь со steering.** Уведомление задачи — элемент той же FIFO-очереди `steering`, что
пользовательские сообщения и уведомления субагентов (§17.7.3.2): один опрос забирает все элементы
и добавляет один шаг (STEER-6, лимит `steering.max_steps` общий). В `TurnEnded.returnedSteers`
уведомления не попадают: недоставленное остаётся в pending до следующего хода. Счётчик
`pendingNotices` в `_codelab/subagents/update` и `_codelab/jobs/update` — **сумма**
недоставленных уведомлений сессии обоих видов; пробуждение `_meta.codelab.wake` (§17.3.8)
доставляет все.

## 17.9.7. Мягкая уступка долгого `exec` (C-03, §17.7.3.5)

Входит в этот раздел, но **выключена по умолчанию**: включается ключом `steering.yield_long_tools:
true` (зарезервирован в §17.7.7; при включённой capability `backgroundJobs` значение `true`
больше не `ConfigException`). Без ключа `exec` работает ровно как в §6.4, и `yieldToken` не
отменяется никогда (STEER-12 сохраняется для профилей без задач).

При включённой уступке:

```text
1  exec без run_in_background, у которого env is BackgroundShell, объявляет yieldable: true и
   исполняется через spawn (§17.9.2.1) как «присоединённая» задача: JobManager выдаёт id,
   ведёт кольцо и журнал вывода (§17.9.4), но записи job нет и уведомления не будет
2  вызов ждёт первое из: выход процесса → результат по §6.4 (из кольца и журнала, с выносом
   §17.4); таймаут exec → как §6.4, шаг 5; отмена хода → как §6.4 (дерево процессов, cancelled);
   yieldToken. Во всех случаях, кроме yieldToken, журнал вывода присоединённой задачи удаляется
   после формирования результата: долговечный след — только результат exec и его вынос
3  цикл отменяет yieldToken вызова, если принят пользовательский steering (не уведомление) и
   вызов работает дольше steering.yield_after (10 с); проверка — при приёме steering и затем раз
   в секунду до конца пакета
4  по yieldToken: running-задач меньше jobs.max_running → задача становится фоновой:
     emit JobStarted(yielded: true) → запись job{status: running, yielded: true} (durable);
     срок жизни — оставшийся таймаут exec (а не jobs.max_duration);
     результат exec: "Command moved to background job <id> because the user sent a message.
     Use job_output to read its output." (completed, текст §17.7.3.5)
   лимит исчерпан → уступки нет, лог job.yield_skipped, вызов продолжает ждать
5  пакет завершается, steering доставляется на границе шага (STEER-2), процесс продолжает работу
```

Вывод до и после уступки — один поток: `job_output` с `offset: 0` возвращает его с начала.
Присоединённая задача, не дошедшая до уступки, после сбоя восстанавливается как обычный `exec`
(синтетический `interrupted`, §8.8): записи `job` у неё нет.

## 17.9.8. Внешний и встроенный режим

| | Встроенный (`LocalExecutionEnv`: `embedded-*`) | Внешний (`AcpClientExecutionEnv`, `agent-serve` с `terminal`) |
|---|---|---|
| запуск | `Process.start(shell, ['-c', command])` как §4.6, шаги 1–3; `stdin` закрыт | `terminal/create` (`command: shell`, `args: ["-c", command]`, `cwd`, `env`, `outputByteLimit = jobs.buffer_bytes`); `terminal/wait_for_exit` **не** вызывается |
| вывод | поток чанков `stdout`/`stderr` → `JobOutputSink` | зеркало: опрос `terminal/output` |
| выход | `Process.exitCode` | `exitStatus` в ответе `terminal/output` |
| остановка | дерево процессов §4.6, шаг 6 | `terminal/kill` → финальный `terminal/output` → `terminal/release` |
| отображение | текст в `tool_call` | `{"type":"terminal","terminalId"}` в `tool_call`: клиент показывает живой вывод и после `release` |
| после сбоя агента | процесс-сирота: проверка и завершение при восстановлении (§17.9.9) | терминал принадлежит клиенту; агент ничего не может сделать |

**Встроенный агент через терминал клиента** (change `show-embedded-exec-output`, D2, D4, D8;
влит в `develop`). Колонка «Встроенный»
описывает `embedded-*` без `execThroughClient` и с ним при правилах 1–3 §13.1 (`exec_sandbox:
required`, хост Windows, клиент без `terminal`). При `execThroughClient` и правиле 4 обычный и
фоновый `exec` встроенного агента идут по колонке «Внешний»: `ClientShellOverlayEnv` отдаёт
`exec` и `spawn` в `AcpClientBackgroundEnv`, задача получает `kind: terminal`, отображение — блок
`terminal` в `tool_call`. Отличие от внешнего агента — запуск у клиента: процесс стартует раннер
хоста из моста (`hostProcessLauncher` → `startHostProcess` в `codelab_agent_io`) с минимальным
окружением (ENV-6) и остановкой дерева (ENV-5), а не раннер приложения. После сбоя приложения
строка «после сбоя агента» колонки «Внешний» верна и здесь: агент `pid` команды не знает,
восстановление даёт `interrupted` с `recovery: unknown`, дерево может пережить приложение (D9;
follow-up — реестр процессов хоста). Вывод агенту с клиентом CodeLab идёт потоком `terminalEvents`
(ниже), а не опросом: замер запасного пути и решение оставить `jobs.poll_interval` и
`jobs.buffer_bytes` — design.md change, Q8.

**Зеркало терминала** (`TerminalMirror`). `terminal/output` возвращает весь текущий вывод
клиента (не больше `outputByteLimit`, хвост), поэтому агент вычисляет приращение сам:

```text
mirror():
1  s := await snapshot()                     // terminal/output
   Err (соединение потеряно) → не менять состояние; следующий опрос повторит
2  если !s.truncated: delta := s.output[rawSeen..]; rawSeen := len(s.output)
   иначе: окно := вхождения anchor (последние ≤ 4096 сырых байт, уже переданных) в s.output,
            которые кончаются не правее min(rawSeen, len(s.output)): клиент только отбрасывает
            начало, вхождение правее rawSeen лежит в новом выводе
          поиск линейный, O(n + m) (KMP): indexOf/lastIndexOf — O(n·m) на 16 МиБ
          одно вхождение → delta := s.output после него
          больше одного (якорь неоднозначен, обычно периодический вывод на пределе) →
            JobOutputSink получает '[Note: some output may have been dropped by the client
            terminal before this point.]\n', delta := s.output после ПОСЛЕДНЕГО вхождения в окне;
            лог job.output_gap (cause: anchor_ambiguous)
          ни одного → JobOutputSink получает строку '[Note: some output was dropped by the
            client terminal before this point.]\n', delta := s.output; лог job.output_gap
            (cause: anchor_missing)
          лог job.output_gap — не больше одного на задачу для каждой cause
   rawSeen := len(s.output); anchor := последние ≤ 4096 байт s.output
3  JobOutputSink(delta)
4  s.exit != null → состояние exited (или timedOut/killed, если остановка шла от агента),
   финальный сброс, release, JobSettled
```

Опрос — раз в `jobs.poll_interval` (5 с), пока задача `running`, а также немедленно перед
`job_output`, `/tasks output` и остановкой. Ожидающий `terminal/wait_for_exit` на часы жизни
dev-сервера не держится: часть клиентов ограничивает время ответа на запрос, а `exitStatus` в
`terminal/output` даёт тот же результат с задержкой не больше интервала опроса (§17.9.15).

**Соединение.** Пока соединение `detached` (§13.10), опросы получают ошибку и повторяются; при
переподключении в пределах `detachGrace` зеркало продолжает работу с тем же `terminalId`. Если
сессия закрывается после окончательного отсоединения, задача переходит в `lost` (агент не может
ни остановить терминал, ни освободить его: это делает клиент при разрыве), уведомление — при
следующем открытии сессии.

*В change `add-background-jobs` (D15) иначе:* терминал задачи принадлежит соединению, которое его
создало. Процесс задачи запоминает запросы этого соединения, и при его разрыве
(`ClientDisconnected`) задача сразу переходит в `lost`; запросы `terminal/*` по ней больше не
отправляются ни старому, ни новому соединению. Уведомление `lost` ставится в очередь сессии и
доставляется в следующем ходе, в том числе после `session/load` нового соединения. Так же задача
переходит в `lost`, если сессия закрывается без соединения. Ошибка опроса без разрыва (таймаут
ответа, ошибка JSON-RPC) состояние не меняет. Если открытую сессию с фоновым режимом подхватывает
соединение без `terminal`, схема сессии не меняется, а новый фоновый запуск получает
`Err(ExecError(shellUnavailable, message: 'the client does not support terminals'))` без запросов.
Внеочередной опрос идёт только перед `job_output` с `id` и перед `job_kill`, а у `job_kill` работающей
задачи порядок кадров — `terminal/output` → `terminal/kill` → `terminal/output` → `terminal/release`
(design.md D15.3). `job_output` ждёт внеочередной опрос не дольше отмены хода (отмена — не ошибка,
чтение идёт по тому, что есть), `job_kill` — не дольше `killTimeout` и отмены, затем останавливает
задачу по известному состоянию; брошенный опрос доезжает в фоне. Один срок `killTimeout`
ограничивает `terminal/kill`, финальный опрос и ожидание ответа на `terminal/release`: сам
`terminal/release` уходит всегда и ровно один раз, а не дождавшись ответа, менеджер освобождает
слот (поздняя ошибка — `job.release_failed`). Финальное `tool_call_update` несёт блок терминала
только у вызова, который действительно запустил задачу (мост узнаёт это по `JobStarted`), а не у
любого `exec` с `run_in_background: true` в аргументах (design.md D15.3, D15.5).

**Модели A и B: поток вместо опроса** (change `stream-background-job-output`,
D12–D14; модель B — итерация 1, модель A — итерация 2, обе реализованы; встроенный агент через
терминал клиента — влит в `develop` change `show-embedded-exec-output`). Режимы таблицы выше — две модели владения процессом с разными путями вывода
агенту и в UI клиента; полная таблица и форма кадров — §13.12.1.

| Запуск агента | Модель | `kind`, env | Вывод агенту | Вывод в UI клиента | Отключение клиента |
|---|---|---|---|---|---|
| встроенный агент `embedded-*` с `execThroughClient` и `terminal` клиента (SEEO) | A | `terminal`, `ClientShellOverlayEnv` SEEO | как у `serve` | снимок терминала клиента (STO) | клиент завершает терминалы, задачи → `lost` |
| встроенный агент `embedded-*` с локальным исполнением | B | `local`, `localEnv` | пайпы | `_codelab/background/output`, `/exit`, если согласован `background`; иначе только `job_output` модели | закрытие клиентского конца → задачи остановлены, поток не отправляется |
| Хост с локальным исполнением по WebSocket или stdio | B | `local`, `LocalExecutionEnv` | пайпы | то же, по `--ws` и `--stdio` | `--ws`: задачи работают, курсоры потока выброшены, `session/load` нового соединения — реплей с `state` и догон; `--stdio`: конец процесса |
| `serve`, клиент объявил `terminal` | A | `terminal`, `AcpClientBackgroundEnv` | `terminalEvents` согласован — поток `_codelab/terminal/*` (`outputSource: stream`); иначе опрос (`poll`) | снимок терминала клиента (STO) | задачи → `lost` |
| то же, `terminal` не объявлен | — | — | — | — | фонового режима нет, `acp.session.background_off` |

* **Модель B (итерация 1).** Жизненный цикл задачи не меняется: `kind: local`, остановка дерева при
  закрытии сессии, восстановление сирот по `pid` (§17.9.9). Поток в UI — только наблюдение: его разрыв
  задачу не трогает. Отправитель читает кольцо через `SessionBackgroundJobs.slice` по курсору
  (§17.9.2.2), не чаще одного `output` в 50 мс и не больше 64 КиБ на задачу и соединение.
* **Модель A (итерация 2).** При согласованном `terminalEvents` терминал фоновой задачи создаётся с
  `_meta.codelab.terminalEvents.stream`, клиент присылает вывод с байтовым `offset` и выход
  уведомлениями, и задача идёт путём `outputSource: stream` (§17.9.2.1): без зеркала, таймера и
  внеочередного опроса; дубли и перекрытия отбрасываются по `offset`, пропуск даёт ту же строку
  `[Note: some output was dropped by the client terminal before this point.]`, что у зеркала.
  Остановка — `terminal/kill`, ожидание `exit` в пределах `killTimeout`, один `terminal/release`.
* **Опрос — запасной путь.** Клиент без `terminalEvents` (чужой клиент, клиент CodeLab до change)
  получает ровно поведение итерации 3 выше: зеркало, опрос раз в `jobs.poll_interval`, внеочередной
  опрос перед `job_output` с `id` и `job_kill`, `kill → финальный output → release`. Удалять опрос
  change не будет.
* Без `--local-exec` бинарь использует терминал клиента (§15.6). Согласование `terminalEvents` от режима не зависит, и под
  `localEnv` без shell через клиента `terminal/*` клиенту не отправляются даже при согласованном ключе.
* Остановка из UI в обеих моделях — `_codelab/background/kill` через агента (`JobKillReason.user`):
  убийство терминала клиентом в обход агента дало бы выход по сигналу вместо остановки пользователем.

## 17.9.9. Жизненный цикл: закрытие сессии, выход процесса, сбой

**Закрытие сессии.** `AgentSession.close({bool seal = false})` (§5.6, §8.5.1):

```text
1  идёт ход → отменить и дождаться TurnEnded (§8.5.1, шаг 1)
2  seal → SessionWriter.seal()                          // до остановок: их записи отбрасываются (S-15)
3  subagents.closeAll(); jobs.closeAll()                // параллельно
   jobs.closeAll: для каждой running — kill(sessionClose): дерево процессов или
   terminal/kill + output + release; ожидание не дольше 5 с на задачу (ENV-5);
   не остановившаяся в срок — лог job.kill_timeout, состояние всё равно killed
4  дождаться очереди записи журнала; освободить lease (§17.6.8)
```

Когда ACP-адаптер закрывает сессию: окончательное отсоединение (все соединения сессии
отсоединены и `detachGrace` истёк без переподключения, §13.10), конец stdin для stdio,
`shutdown()` агента, `AgentRuntime.dispose` встроенного хоста. *Сверено с кодом для change
`add-background-jobs` (D5):* отсоединение сессию не закрывает — `SessionBridge.detach` при
`detachGrace` = 0 только отменяет идущий ход, сессия ждёт `session/load`; закрывают её
`AcpAgentServer.shutdown` и удаление. Локальные задачи хоста с локальным исполнением по WebSocket поэтому
переживают отключение клиента (раздел «Реализация в change `add-background-jobs`», Q8). Удаление открытой простаивающей сессии
закрывает её и останавливает задачи; работающие задачи сессию занятой не делают. Задачи
останавливаются параллельно: выход из app ограничен 5 с суммарно. Сессия, открытая с
`_meta.codelab.sealOnClose: true` (§8.5.1), закрывается **без** `detachGrace` при отсоединении
открывшего её соединения и с `seal: true`.

**Выход процесса агента.** Обычный выход (`SIGTERM` агенту, конец stdin, `dispose`) проходит через
`shutdown()` → `close()` каждой сессии: задачи останавливаются. `kill -9` и падение оставляют
локальные процессы задач сиротами — их обрабатывает восстановление.

**Восстановление** (после `open`, `healInterruptedTurn` и `SpillService.attach`, §8.6, §8.8;
только владелец lease, не в режиме только чтения):

```text
1  для каждой записи job по всем веткам (последняя с данным jobId выигрывает) со status running:
   a. kind local, host записи == hostname, pid жив и `ps -o lstart= -p <pid>` совпадает с
      procStart записи (с точностью до секунды) → завершить дерево процессов (§4.6, шаг 6);
      фраза « It was terminated during recovery.»; лог job.recovery{action: killed}
   b. kind local, pid жив, но проверка не прошла (другой хост, нет procStart, pid переиспользован)
      → процесс не трогается; фраза « It may still be running (pid <pid>).» только для того же
      host; лог job.recovery{action: left}
   c. kind local, pid мёртв → без фразы; лог job.recovery{action: gone}
   d. kind terminal → фраза « It ran in the client terminal; its state is unknown.»
   e. дописать job{status: interrupted, endedAt: now} (durable); журнал вывода закрыт как есть,
      log.bytes — по размеру файла
2  pending := итоговые записи job, у которых notice != false и нет message с origin "job_notice"
   и тем же jobId (по всем веткам; порядок — порядок итоговых записей); хвост уведомления —
   из журнала вывода (последние 20 строк), без журнала — фраза «Its output is no longer available.»
3  pending доставляется по §17.9.6, шаг 6, при следующем prompt()
4  задачи не перезапускаются (JOB-7)
```

Журнал вывода без записи `job` (сбой между первым выводом и записью `running` или присоединённая
задача, не дошедшая до уступки, §17.9.7) — сирота: `SpillService.attach` удаляет его вместе с
`*.tmp` (§17.4.5, шаг 3).

```mermaid
stateDiagram-v2
    [*] --> running: exec run_in_background или уступка
    running --> exited: процесс вышел сам
    running --> killed: job_kill, /tasks cancel, drain, закрытие сессии
    running --> timedOut: истёк maxDuration
    running --> lost: терминал клиента недоступен после закрытия сессии
    running --> interrupted: восстановление после сбоя агента
    exited --> [*]
    killed --> [*]
    timedOut --> [*]
    lost --> [*]
    interrupted --> [*]
```

Терминальные состояния не меняются; каждое пишется одной итоговой записью `job` (кроме
запечатанной сессии, где запись отбрасывается и состояние восстанавливается как `interrupted`).

## 17.9.10. Журнал

Запись `job` (§8.2.4) — по одной на изменение состояния; последняя запись с данным `jobId`
выигрывает. В контекст модели не входит.

| Поле | Тип | Смысл |
|---|---|---|
| `jobId` | string | `job_…` |
| `toolCallId` | string | вызов `exec`, запустивший задачу |
| `command`, `cwd` | string | после редакции (§12.4) |
| `kind` | `"local"` \| `"terminal"` | где исполняется |
| `status` | `"running"` \| `"exited"` \| `"killed"` \| `"timed_out"` \| `"lost"` \| `"interrupted"` | состояние |
| `exitCode`, `signal` | int?, string? | итог выхода |
| `killedBy` | `"model"` \| `"user"` \| `"drain"` \| `"session_close"` \| `"timeout"` | причина остановки |
| `notice` | bool? | `false` — уведомления не будет (`job_kill` модели); отсутствует — будет |
| `pid`, `procStart`, `host` | int?, string?, string? | только `local`: для проверки сироты при восстановлении |
| `terminalId` | string? | только `terminal` |
| `log` | object? | `{path, bytes, lines, trust, source}` — как поле `spill` (§17.4.5), `path` относительно `sessions/`; `bytes`/`lines` — в итоговой записи |
| `startedAt`, `endedAt` | string | ISO-8601 UTC |
| `maxDurationMs` | int | срок жизни |
| `yielded` | bool? | задача получена уступкой (§17.9.7) |

```json
{"type":"job","id":"j4k5l6m7","parentId":"t5y6u7i8","timestamp":"2026-10-21T08:02:00.000Z","jobId":"job_k3f9a1c2","toolCallId":"call_5","command":"npm run dev","cwd":"/work/demo","kind":"local","status":"running","pid":48213,"procStart":"2026-10-21T08:02:00Z","host":"mbp.local","log":{"path":"work-demo-9c3e51a7/2026-10-21T08-00-00-000Z_01JB8Q2W6R9T3M5K7N1P4X8Z0C/spills/job_k3f9a1c2.log","trust":"trusted","source":"exec"},"startedAt":"2026-10-21T08:02:00.000Z","maxDurationMs":28800000}
{"type":"job","id":"n8b9v0c1","parentId":"j4k5l6m7","timestamp":"2026-10-21T08:02:08.400Z","jobId":"job_k3f9a1c2","toolCallId":"call_5","command":"npm run dev","cwd":"/work/demo","kind":"local","status":"exited","exitCode":1,"log":{"path":"…/spills/job_k3f9a1c2.log","bytes":2210,"lines":31,"trust":"trusted","source":"exec"},"startedAt":"2026-10-21T08:02:00.000Z","endedAt":"2026-10-21T08:02:08.400Z","maxDurationMs":28800000}
{"type":"message","id":"q2w3e4r5","parentId":"n8b9v0c1","timestamp":"2026-10-21T08:03:00.000Z","origin":"job_notice","jobId":"job_k3f9a1c2","message":{"role":"user","timestamp":"2026-10-21T08:03:00.000Z","content":[{"type":"text","text":"<job-notice id=\"job_k3f9a1c2\" status=\"exited\" …>…</job-notice>"},{"type":"text","text":"Error: listen EADDRINUSE …"}]}}
```

`SessionWriter` (§8.3): `JobStarted` → `job` со `status: running` (durable); `JobSettled` →
итоговая `job` (durable); вывод задачи в журнал сессии не пишется (только в журнал вывода).
Задачи принадлежат процессу, а не ветке: восстановление и вычисление pending смотрят записи
`job` и `message` с `origin: "job_notice"` по **всем** веткам; уведомление доставляется на текущий
лист. Перемотка и смена ветки задачи не трогают. Fork (§17.6.7) копирует записи `job` пути и их
журналы вывода, как файлы выноса, и сразу дописывает в новую сессию `job{status: "interrupted",
notice: false}` для каждой скопированной задачи без итогового состояния: процесс принадлежит
исходной сессии.

## 17.9.11. Проекция: ACP, `/tasks`, headless, stream-json

**Стандартная проекция** (§13.7):

| Что | Кадр | Поля |
|---|---|---|
| `ToolCallStarted(exec)` с `run_in_background` | `tool_call` | `kind: "execute"`, `title: "Run in background: <command>"`, `status: "pending"`, `rawInput` |
| запуск во внешнем режиме (`onTerminal`) | `tool_call_update` | `content: [{"type":"terminal","terminalId"}]` |
| `ToolCallFinished(exec)` | `tool_call_update` | `status: "completed"`, `content`: терминал (внешний режим) и текст запуска |
| `JobStarted`, `JobSettled` | — | лог `job.start` / `job.end`; доска (ниже) |
| уведомление (`origin: "job_notice"`) | — | в ленту как `user_message_chunk` не отправляется ни вживую, ни при реплее (как `subagent_notice`, §13.5, шаг 5) |
| `job_output`, `job_kill` | `tool_call` … `tool_call_update` | обычные вызовы: `kind` `read` / `other` (не `think`: остановка процесса — не рассуждение; design.md change `add-background-jobs`, D1), `title` `Read output of <id>` (без `id` — `List background jobs`) / `Stop background job <id>` |
| уступка (§17.9.7) | `tool_call_update` | `status: "completed"`, текст §17.7.3.5; терминал остаётся в `content` |

**Расширение `background`: вывод задачи в карточке `exec`** (change
`stream-background-job-output`, итерация 1, D14, D17; реализовано; форма кадров, ошибки и догон —
§13.12.1). Согласование — `clientCapabilities._meta.codelab.background` и ответ агента тем же ключом
`{"version": 1}`. Только при согласовании:

| Что | Кадр | Поля |
|---|---|---|
| `ToolCallFinished(exec)` вызова, давшего `JobStarted` | финальный `tool_call_update` | прежние поля и `_meta.codelab.background: {"jobId", "kind"}`; у `kind: "terminal"` — рядом с блоком `terminal` |
| реплей `session/load` этого вызова | `tool_call` | `_meta.codelab.background: {"jobId", "kind", "state"}`, `state` — статус последней записи `job`; отдельных кадров из записей `job` нет |
| вывод задачи `kind: local` (`SessionBackgroundJobs.outputChanged` → `slice`) | уведомление `_codelab/background/output` | `sessionId`, `toolCallId`, `jobId`, `offset`, `text`; ≤ 1 в 50 мс и ≤ 64 КиБ на задачу и соединение; после кадра с меткой |
| `JobSettled` задачи `kind: local` | уведомление `_codelab/background/exit` | `state`, `killedBy`, `exitCode`, `signal`, `outputBytes`; после последнего `output`, один раз на соединение |
| ответ на `session/load` | уведомления `output` с начала кольца и `exit` | догон задач, которые держит `JobManager` сессии; у сжатой задачи (change `bound-background-job-memory`) — с начала сжатого кольца, `offset` > 0; забытая не догоняется |
| остановка пользователем | запрос клиента `_codelab/background/kill` → `{state}` | `SessionBackgroundJobs.stopByUser`; задачи обеих моделей |

Клиент CodeLab (`codelab_client_core`) по кадрам вызова: `kind: "local"` — вывод потока агента в
`ToolCallView.backgroundOutput`; `kind: "terminal"` или только блок `terminal` — снимок своего
терминала (`ToolCallView.terminals`, change `show-terminal-output-in-tool-call`); остановка
(`ToolCallView.canStopBackground`) — только при метке и согласованном `background`. Desktop показывает
обе модели одним блоком строки вызова `exec` простым текстом (решения Q9, Q9a, Q17); CLI ключ не
объявляет (Q10). Без расширения —
прежняя проекция выше: живого вывода в UI нет, итог — из ответа модели и `job_output`.

**Сжатые и забытые задачи в расширении `background`** (change `bound-background-job-memory`, D4, D5;
реализован — `codelab_agent_acp/lib/src/background_extension.dart`). Кадры, методы и поля не меняются:

* **Догон сжатой задачи** — без нового кода: `slice` с позиции 0 начинается с начала сжатого кольца,
  первое `_codelab/background/output` несёт `offset` > 0, и клиент показывает пропуск («Earlier output
  omitted», `truncated`), как при обычном вытеснении. Хвост ≤ 16 КиБ уходит одним уведомлением
  (предел `text` — 64 КиБ). Сторонний клиент видит тот же пропуск по `offset`.
* **Забытая задача** не догоняется: её нет в `list()`. `_codelab/background/kill` по ней —
  `-32602 unknownJob`, процесс не трогается (его уже нет: забывается только задача с завершённой
  остановкой). Клиент держит свой предел 32 по меткам реплея и `exit`, агент забывает по
  подтверждённым уведомлениям — на ещё видимой в клиенте записи остановка может получить
  `unknownJob`; `ClientWorkspace.stopBackgroundJob` пишет диагностику и пробрасывает ошибку
  (design.md change, «Known limits»).
* **Память отправителя.** В `started`, `settled` и `catchUp` отправитель вызывает `_sweepForgotten`,
  чтобы очистить потоки задач, для которых `SessionBackgroundJobs.contains(id)` возвращает `false`,
  в том числе потоки без согласия. Таймер окна (50 мс) может сработать после забывания задачи,
  поэтому `_pump` заново проверяет `contains` при каждом вызове. Между проверкой и `slice` нет
  асинхронной паузы. У забытой задачи отправитель не читает срез. Если она завершена и её `exit` ещё не уходил:
  * поток вооружён, соединение активно, удержания нет — `exit` уходит по сохранённому снимку
    `JobSettled` один раз, затем поток удаляется; неотправленный остаток вывода теряется (забывание
    идёт лишь после 32 более поздних завершений, а отправитель отстаёт от кольца не больше чем на окно);
  * поток вооружён, `exit` удержан до ответа на `_codelab/background/kill` — поток остаётся до снятия
    последнего удержания, затем `exit` уходит ровно один раз;
  * поток не вооружён (после обрыва соединения или задача забыта до отправки метки) либо соединение
    неактивно — **сознательное исключение** из «`exit` не теряется» (`streaming.md` §14): `exit` не
    отправляется, лог `acp.background.exit_dropped` (`session_id`, `job_id`, `reason`: `reset` |
    `not_armed` | `inactive`, без команды и вывода); итог клиент получает меткой реплея
    `session/load` (`state` последней записи `job`, `SessionBridge._replayBackgrounds`). Остаточный
    риск: при живом соединении и забывании до отправки метки клиент не видит `exit` до следующего
    `session/load`. У неактивного соединения (клиент без согласия `background`, отсоединённая сессия) лог
    `not_armed` не пишется: `exit` такому клиенту не полагался.

  `reset()` (обрыв) и `dispose()` обнуляют счётчик удержаний `exit`, чтобы неснятое удержание
  прежнего соединения не блокировало `exit` нового; запоздалый `releaseExit` старого соединения
  может досрочно снять удержание нового (остаточная гонка порядка «ответ → `exit`», design.md
  change, D5).
* **Клиент CodeLab** (`codelab_client_core`, D7) считает задачу завершённой для предела 32
  представлений при первом из событий — принят `exit` или метка реплея пришла со `state` не
  `running`; учтённая задача повторно не считается.

**Расширение (через OpenSpec change `add-subagent-board`, этап 5; решение Q3 change `add-background-jobs`: одна доска на субагентов и задачи).** Согласование:
`agentCapabilities._meta.codelab.jobs: {"version": 1}` и `clientCapabilities._meta.codelab.jobBoard:
true` в `initialize`. Только при обеих:

| Метод или поле | Направление | Параметры → результат |
|---|---|---|
| `_codelab/jobs/update` (уведомление) | агент → клиент | `{sessionId, jobs: [JobSnapshotJson], pendingNotices}`; на каждый `JobStarted`/`JobSettled` и изменение очереди уведомлений; и вне хода |
| `_codelab/jobs/list` | клиент → агент | `{sessionId}` → `{jobs: [...]}` — все задачи сессии, включая завершённые |
| `_codelab/jobs/output` | клиент → агент | `{sessionId, jobId, offset?, tail?}` → `{text, from, to, total, state}`; курсор модели не двигает. После change `stream-background-job-output` (D19) — только чтение с произвольной позиции, если понадобится: хвост для доски даёт `_codelab/background/output` или терминал клиента |
| ~~`_codelab/jobs/kill`~~ | клиент → агент | **снимается** (change `stream-background-job-output`, D19, решение Q14): доска останавливает задачи через `_codelab/background/kill` (§13.12.1), `drain` — необязательным `"reason": "drain"` этого метода без смены версии; правку резерва вносит `add-subagent-board` при создании |
| `tool_call_update` с `_meta.codelab.job: {id, state, exitCode}` | агент → клиент | по `JobSettled` для `toolCallId` вызова `exec`, всем подключённым соединениям, в том числе вне хода; `status` остаётся `completed`, `content` — прежний плюс строка `Background job <id> <status>.` |

```json
{"id":"job_k3f9a1c2","toolCallId":"call_5","command":"npm run dev","cwd":"/work/demo","kind":"local",
 "state":"running","exitCode":null,"startedAt":"2026-10-21T08:02:00.000Z","endedAt":null,
 "outputBytes":18342,"terminalId":null,"yielded":false}
```

Без расширения клиент видит вызов `exec`, завершившийся текстом запуска (и живой терминал во
внешнем режиме), а о завершении узнаёт из ответа модели и из `/tasks`. Реплей (`session/load`)
показывает `tool_call` вызова `exec` с `content` записи результата; при расширении — с
`_meta.codelab.job` из последней записи `job`.

**Команда агента `/tasks`** (§17.3.8, R-07) перечисляет **обе** формы фоновой работы сессии:

```text
Background work:
sub_k3f9a1c2  subagent  explore  running  4 steps   "Find auth code"
job_p2r7t9w1  job                running  2m 14s    "npm run dev"
job_x8c7v6b5  job                exited 1 8.4 s     "npm test -- --watch"
```

Пустой список — `No background work.` Подкоманды: `/tasks cancel <id>` (по префиксу `sub_` —
`SubagentManager.cancel`, `job_` — `jobs.kill(id, user)`; ответ `Stopped <id>.` или
`<id> is not running.`), `/tasks output <id>` (последние 40 строк задачи из кольца или журнала,
без модели, курсор модели не двигается). Неизвестный id — `Unknown background item: <id>.`
Команда исполняется агентом без вызова модели, как `/status` (§13.6).

**Headless (H-05, §17.3.9).** `codelab -p` объявляет `jobBoard`. Шаг 3 drain объединяет
`_codelab/subagents/list` и `_codelab/jobs/list` (элементы `running`); шаг 8 вызывает
`_codelab/background/kill` с `reason: "drain"` для оставшихся задач (было `_codelab/jobs/kill`; change
`stream-background-job-output`, D19). Задача, которая не завершается
сама (dev-сервер), держит drain до `--drain-timeout`, затем останавливается, и код `0` превращается
в `1` (§17.3.9, шаг 9): описание `exec` поэтому просит модель останавливать ненужные фоновые
команды. После drain CLI закрывает соединение; сессия открыта с `sealOnClose`, поэтому её
закрытие запечатывает журнал до остановки задач (§8.5.1).

**stream-json** ([§12.5](../dart-agent-and-clients/12-5-stream-json.md)) — без новой версии схемы:

* запуск — обычные `tool_call` и `tool_result` вызова `exec` (`output.text` — текст запуска,
  `terminal` — снимок терминала внешнего режима);
* `JobSettled` (из `_codelab/jobs/update`) → `notice` с `level: "info"`, `code: "job_settled"`,
  `message` — `background job <id> <state> (<command>)`, и необязательным полем `job`
  `{id, toolCallId, command, state, exitCode}`; `turn` — номер текущего хода или `null` вне хода;
* `init.capabilities` получает необязательное поле `jobBoard` (bool).

## 17.9.12. Конфигурация

Раздел **`jobs`** (§15.4):

| Ключ | Тип | По умолчанию | Смысл |
|---|---|---|---|
| `enabled` | bool | `true` | `false` → capability `backgroundJobs` off: нет параметра `run_in_background`, инструментов `job_*`, строк задач в `/tasks` |
| `max_running` | int | `4` | задач в состоянии `running` на сессию; `1..16` |
| `max_duration` | duration | `"8h"` | срок жизни задачи без `timeout` и верхняя граница `timeout`; `1m..168h` (суффикса суток разборщик длительностей не знает) |
| `buffer_bytes` | int | `1048576` | кольцевой буфер и `outputByteLimit` терминала; `65536..16777216` |
| `log_max_bytes` | int | `16777216` | предел журнала вывода одной задачи; `0` — журнал не ведётся; иначе `1048576..tools.spill.max_session_bytes` |
| `poll_interval` | duration | `"5s"` | опрос `terminal/output` во внешнем режиме; `1s..60s` |

*В change `bound-background-job-memory`* (D8; решения Q1, Q5; реализован) ключи,
значения по умолчанию и диапазоны не меняются, файлы конфигурации не мигрируют. Уточняется смысл:

* `buffer_bytes` — память кольца одной задачи **с учётом служебных структур** (плюс постоянная), а
  не только полезные байты; на строках до 4096 байт кольцо держит тот же объём вывода, что и раньше.
  Работающая задача держит до `buffer_bytes`, завершённая — столько же, пока её кольцо в полной
  ступени, затем хвост 16 КиБ (§17.9.4);
* `max_running` ограничивает ещё и число колец полной ёмкости в сессии (работающие, останавливаемые и
  недавно завершённые вместе); пока вышедшие задачи ждут `release()` процесса (не дольше
  `killTimeout`), полных колец временно бывает до `2 × max_running` (§17.9.4).

Константы версии 1 без ключей конфигурации (как пределы потока `background`, D18 change
`stream-background-job-output`): хвост сжатого кольца — 16 384 байт (`JobManager.finishedTailBytes`),
завершённых задач в памяти — 32 (`JobManager.maxFinishedJobs`, как
`AcpClientApplication.maxReleasedTerminalOutputs` клиента; ядро держит свою константу, а не зависит
от клиента), порог выравнивания начала кольца — 4096 байт (`JobOutputSink.flushBytes`). Недоверенный
проект может лишь уменьшить `max_running` и `buffer_bytes`, что уменьшает и эти ступени. Ключи
`jobs.finished_tail_bytes` и `jobs.max_finished` рассмотрены и отклонены (решение Q1).

Ключи `steering.yield_long_tools` и `steering.yield_after` (§17.7.7) управляют уступкой
(§17.9.7); `yield_long_tools: true` при `jobs.enabled: false` → `ConfigException("steering.yield_long_tools requires jobs.enabled")`.

Доверие (§15.3): проектный конфиг может только ужесточать — `enabled = false` и уменьшение
`max_running`, `max_duration`, `buffer_bytes`, `log_max_bytes`; увеличение и `poll_interval` —
слой 4, глобальный конфиг или проект из `trusted_projects`. Живая перезагрузка (§17.5.6): лимиты —
со следующего вызова инструмента (идущие задачи сохраняют свой `maxDuration`), `jobs.enabled` —
только после перезапуска. Реестр настроек (§17.5.8): `jobs.enabled` — `shared`, `restartRequired`;
прочие — `fileOnly`.

```yaml
jobs:
  max_running: 2
  max_duration: 2h
```

Capability `backgroundJobs` (§10.2) по профилям: `agent-serve` — transport `acp-terminal` или
`local` (как `shellExec`); `embedded-app-desktop`, `embedded-cli` — transport `local`; `mobile`,
`web` — off «на платформе нет shell». Требования (§10.8): `shellExec` включена и `baseEnv is
BackgroundShell`; журнал вывода — только при включённой `outputSpill`, иначе задачи работают с
одним кольцом.

## 17.9.13. Примеры

Пользователь: «Подними dev-сервер и проверь, что главная страница отвечает». Режим `standard`,
`npm run dev` уже разрешён «всегда» (`exec:npm run dev`), встроенный режим.

```json
[{"type":"toolCall","id":"call_5","name":"exec","arguments":{"command":"npm run dev","run_in_background":true}}]
```

Результат (модель видит):

```text
Started background job job_k3f9a1c2: npm run dev. Its output is saved to /Users/me/.codelab/sessions/work-demo-9c3e51a7/2026-10-21T08-00-00-000Z_01JB8Q2W6R9T3M5K7N1P4X8Z0C/spills/job_k3f9a1c2.log. You will receive a notice when it exits. Use job_output to read its output and job_kill to stop it.
```

Следующий шаг — `job_output {"id": "job_k3f9a1c2", "wait_seconds": 10}`:

```text
[job job_k3f9a1c2 running for 3.1 s; output bytes 0-212 of 212; next_offset=212]
> demo@0.1.0 dev
> vite

  VITE v5.4.0  ready in 412 ms
  ➜  Local:   http://localhost:5173/
```

Затем `exec curl -s -o /dev/null -w '%{http_code}' http://localhost:5173/` → `200`, затем
`job_kill {"id": "job_k3f9a1c2"}` → `Stopped background job job_k3f9a1c2 (npm run dev) after 21.7 s.`
Уведомления нет (`notice: false`).

Внешний режим, тот же запуск (кадры укорочены):

```json
{"jsonrpc":"2.0","id":21,"method":"terminal/create","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","command":"/bin/sh","args":["-c","npm run dev"],"cwd":"/work/demo","env":[{"name":"PAGER","value":"cat"}],"outputByteLimit":1048576}}
{"jsonrpc":"2.0","id":21,"result":{"terminalId":"term_9"}}
{"jsonrpc":"2.0","method":"session/update","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","update":{"sessionUpdate":"tool_call_update","toolCallId":"call_5","status":"completed","content":[{"type":"terminal","terminalId":"term_9"},{"type":"content","content":{"type":"text","text":"Started background job job_k3f9a1c2: npm run dev. …"}}]}}}
{"jsonrpc":"2.0","id":22,"method":"terminal/output","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","terminalId":"term_9"}}
{"jsonrpc":"2.0","id":22,"result":{"output":"> vite\n  VITE v5.4.0  ready in 412 ms\n","truncated":false}}
{"jsonrpc":"2.0","id":30,"method":"terminal/kill","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","terminalId":"term_9"}}
{"jsonrpc":"2.0","id":31,"method":"terminal/output","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","terminalId":"term_9"}}
{"jsonrpc":"2.0","id":32,"method":"terminal/release","params":{"sessionId":"01JB8Q2W6R9T3M5K7N1P4X8Z0C","terminalId":"term_9"}}
```

Завершение вне хода и доставка следующим промптом:

```mermaid
sequenceDiagram
    participant CL as "ACP-клиент"
    participant AS as "AgentSession"
    participant JM as "JobManager"
    participant PR as "Процесс задачи"
    CL->>AS: session/prompt
    AS->>JM: exec run_in_background, start
    JM->>PR: spawn
    JM->>AS: JobStarted, запись job running
    AS-->>CL: tool_call_update completed, текст запуска
    AS-->>CL: ответ end_turn
    PR-->>JM: выход с кодом 1
    JM->>AS: JobSettled, запись job exited, pending
    JM-->>CL: _codelab/jobs/update pendingNotices 1 (если согласовано)
    CL->>AS: session/prompt (пользователь или wake)
    AS->>AS: уведомление в контекст перед промптом, запись origin job_notice
    AS-->>CL: ответ модели с учётом уведомления
```

## 17.9.14. Инварианты

1. **JOB-1.** Запуск фоновой команды проходит те же разрешения, что обычный `exec`: уровень `exec`, тот же `permissionPattern`, проверка критических команд, запрет в `plan`. `job_output` и `job_kill` — уровень `read`; остановка задачи не требует вопроса в `standard`.
2. **JOB-2.** `exec` с `run_in_background` возвращает результат, не дожидаясь выхода процесса; запись `job` со `status: running` записана (`durable`) до `ToolCallFinished(exec)`.
3. **JOB-3.** Ни одна задача не переживает свою сессию: `AgentSession.close` останавливает каждую `running`-задачу (дерево процессов локально; `terminal/kill`, `terminal/output`, `terminal/release` во внешнем режиме) не дольше 5 с на задачу. `session/cancel` хода фоновые задачи не останавливает; присоединённый `exec` до уступки останавливается, как обычный.
4. **JOB-4.** Каждая задача, ставшая терминальной с `notice != false`, даёт ровно одно уведомление: оно входит в контекст только внутри хода (через `steer` или перед сообщением пользователя `session/prompt`, SUB-13), удаляется из pending только после записи `message` с `origin: "job_notice"` и после сбоя восстанавливается по итоговым записям `job` без такого сообщения. *В change `add-background-jobs`*: подтверждение — по попаданию сообщения в транскрипт хода (`MessageEnded`); сбой записи журнала его не отменяет и доходит до клиента как `AgentError` с `cls: storage`; в итерации 1 такое уведомление не восстанавливается (раздел «Реализация в change», D8).
5. **JOB-5.** Вывод задачи хранится только отредактированным (§12.4): кольцо, журнал вывода, уведомление, ответы `job_output` и `_codelab/jobs/output`, уведомления `_codelab/background/output` не содержат исходного текста секретов; позиции `offset` относятся к отредактированному потоку. *Отложен до change P-10* (редактор §12.4): в changes `add-background-jobs` и `stream-background-job-output` (решение Q13) вывод не маскируется, как у обычного `exec` (R8-1, D9); логи `job.*` не содержат команды, `cwd` и вывода.
6. **JOB-6.** Вывод задачи в результатах инструментов (`job_output`, `job_kill`, `read` журнала вывода) попадает к модели с доверием, вычисленным для команды при запуске; при `untrusted` — внутри ограды `source="exec"`. Хвост вывода в уведомлении (§17.9.6) огорожен `source="exec"` всегда, при любом доверии задачи.
7. **JOB-7.** Одновременно `running` не больше `jobs.max_running` задач сессии (в change `add-background-jobs` считаются занятые слоты, в том числе задачи, `kill()` которых бросил ошибку, — до выхода процесса; D4). После сбоя задачи не перезапускаются; процесс-сирота завершается при восстановлении только после проверки `host`, `pid` и времени старта процесса.
8. **JOB-8.** Во внешнем режиме каждый терминал задачи освобождается `terminal/release` ровно один раз; агент не вызывает `terminal/wait_for_exit` для фоновой задачи. Во встроенном режиме `terminal/*` не вызывается.
9. **JOB-9.** `yieldToken` отменяется только при `steering.yield_long_tools: true`, принятом пользовательском steering и вызове `yieldable`, работающем дольше `steering.yield_after`; уступка не прерывает процесс, а вывод до и после неё — один поток.
10. **JOB-10.** Субагенты не запускают фоновые команды: у дочернего `exec` нет параметра `run_in_background`, инструментов `job_*` в наборе ребёнка нет.
11. **JOB-11.** Записи `job` в контекст модели не входят; уведомления задач не отправляются клиенту как `user_message_chunk` ни вживую, ни при реплее.

## 17.9.15. Обоснование решения

* **Параметр `exec`, а не отдельный инструмент запуска.** Фоновая команда — та же команда shell:
  то же окружение, та же граница `cwd`, тот же шаблон «разрешить всегда» и тот же список
  критических команд. Отдельный `exec_background` удвоил бы правила разрешений и дал бы модели
  повод обходить отказ, повторяя команду другим инструментом. Человек видит разницу в заголовке
  вопроса.
* **Отдельные `job_output`/`job_kill`.** См. §17.9.2.3: у задач и субагентов разные результаты и
  разные условия включения; общая команда `/tasks` даёт человеку одно место управления.
* **Уведомление тем же путём, что у фонового субагента.** ACP не позволяет агенту начать ход;
  §17.3.8 уже решает доставку (steer, следующий prompt, пробуждение) и «ровно один раз» после
  сбоя. Второй механизм для того же ограничения дал бы две очереди, которые могут обгонять друг
  друга.
* **Нет уведомления после `job_kill` модели.** Модель уже получила итог в результате вызова;
  повтор — шум в контексте. Остановка любым другим путём — новая информация для модели.
* **Журнал вывода в каталоге выноса.** Граница чтения, доверие, квота, удаление и fork уже решены
  в §17.4; журналу задачи нужно только другое имя файла и запись дописыванием. Отдельный каталог
  потребовал бы повторить все эти правила.
* **Кольцо в памяти поверх журнала.** Dev-сервер пишет часами; журнал ограничен 16 МиБ, а хвост
  (ошибка запуска, последний запрос) нужен всегда. Кольцо даёт хвост после исчерпания журнала, а
  пометки gap честно говорят модели о потере середины.
* **Опрос `terminal/output` вместо `terminal/wait_for_exit`.** Запрос, висящий часами, плохо
  переживает переподключение и таймауты клиентов; опрос раз в 5 с даёт и вывод для журнала, и
  `exitStatus`. Цена — до 5 с задержки уведомления и передача окна терминала при каждом опросе
  (не больше `buffer_bytes`).
* **Уступка выключена по умолчанию.** Перевод идущей команды в фон меняет её судьбу (она переживёт
  ход и может быть остановлена только явно) без явного запроса модели. Пока поведение не
  проверено на реальных сессиях, оно включается ключом; механизм зарезервирован в §17.7 и здесь
  реализован целиком, чтобы включение не требовало изменения протокола.
* **Проверка сироты по времени старта.** Убить процесс по одному `pid` после сбоя опасно: pid мог
  достаться чужому процессу. Совпадение `host`, `pid` и времени старта практически исключает
  ошибку; при сомнении процесс не трогается, а модель получает pid и может решить сама.
* **Задачи — свойство процесса, а не ветки.** Процесс один, сколько бы веток ни было в журнале.
  Перемотка не может «отменить» запущенный сервер, поэтому задачи и уведомления считаются по всем
  веткам, а fork не наследует чужие процессы.
* **Без новой версии stream-json.** Набор `type` закрыт на версию; `notice` с открытым списком
  `code` и необязательным полем покрывает событие завершения без `version + 1`.

## 17.9.16. Как проверить

Тесты ядра — `packages/dart/codelab_agent_core/test/jobs/`; env — `codelab_agent_io/test/env/`;
адаптера — `codelab_agent_acp/test/`; scripted LLM, fake `BackgroundShell` с управляемым выводом и
выходом, детерминированные `Clock` и `IdGenerator`.

* `background-job-contains` — проверить наличие задачи у менеджера и хоста до и после завершения,
  после забывания и закрытия. В `background_extension_memory_test.dart` вызвать отправку по таймеру
  и очистку при запуске другой задачи. Число чтений `pid` первой задачи не растёт при проверках
  наличия, а вызов `lookup` для её снимка читает `pid`.
* `exec_background_schema_test.dart`: при `backgroundJobs` схема `exec` содержит
  `run_in_background`, описание `timeout` рендерится с `max_duration`; `job_output`, `job_kill`
  зарегистрированы; при `jobs.enabled: false` — ни параметра, ни инструментов, ни строк задач в
  `/tasks`; у дочерней сессии параметра и инструментов нет (JOB-10, SUB-1).
* `exec_background_permission_test.dart`: фоновая команда спрашивает разрешение так же, как
  обычная, с заголовком `Run in background: …`; `allow_always` обычного `exec npm run dev`
  разрешает фоновый запуск той же команды и наоборот; критическая команда спрашивается при
  `bypass`; в `plan` — отказ; `job_kill` в `standard` без вопроса (JOB-1).
* `core/background-job-settle-notice` (`job_notice_test.dart`): `exec` с `run_in_background`
  возвращается до выхода процесса с текстом запуска; запись `job running` в журнале раньше
  результата `exec` (JOB-2); процесс выходит с кодом 1 во время хода → уведомление `<job-notice
  … status="exited" exit_code="1" …>` с хвостом доставлено `steer` на ближайшей границе шага;
  выход после хода → уведомление входит в контекст перед сообщением пользователя следующего
  `prompt()`, одно user-сообщение с `origin: "job_notice"`; уведомление задачи и субагента в
  одном ходе — в порядке завершения (JOB-4).
* `job_notice_once_test.dart` (`core/background-job-notice-once`): процесс агента убит после
  итоговой записи `job`, но до доставки → после `open` уведомление доставлено ровно один раз;
  повторный `open` после доставки не повторяет; `job_kill` модели → уведомления нет ни сразу, ни
  после `open` (JOB-4).
* `job_output_offsets_test.dart`: курсор без `offset` не возвращает текст дважды; `offset`
  читает журнал, затем кольцо; журнал исчерпан и кольцо вытеснило середину → строка
  `[Note: output bytes a-b are no longer available.]`; `tail: 5` — последние 5 строк, курсор не
  сдвинут; `offset` и `tail` вместе → текст preflight; вывод больше 50 КиБ → строка
  `More output is available…` и верный `next_offset`; `wait_seconds` возвращается раньше при
  новом выводе и при выходе.
* `job_log_redaction_test.dart`: секрет из `exec.secrets` в выводе отсутствует в кольце, журнале,
  уведомлении и ответе `job_output`; строка без `\n` сбрасывается через 250 мс; позиции считаются
  после редакции (JOB-5).
* `job_trust_test.dart`: задача `curl …` (сетевая по §10.6) → `job_output`, уведомление и `read`
  журнала — в ограде `source="exec"`; `dart test` — `job_output` и `read` без ограды, хвост
  уведомления в ограде (JOB-6).
* `job_limits_test.dart`: пятый запуск при `max_running = 4` → текст лимита, процесс не
  запущен; `timeout: 5` → состояние `timed_out` и фраза времени; журнал больше `log_max_bytes` →
  строка-заметка и дальнейшее чтение из кольца; квота `max_session_bytes` общая с выносами (JOB-7).
* `core/background-job-killed-on-close` (`job_session_close_test.dart`): `close()` останавливает
  все задачи не дольше 5 с на каждую; fake-процесс, игнорирующий SIGTERM, получает SIGKILL;
  `session/cancel` хода задачу не останавливает; без запечатывания пишется `job{killed,
  session_close}`, уведомление доставляется при следующем `open` + `prompt` (JOB-3).
* `job_recovery_orphan_test.dart` (fake `ProcessProbe`): `pid` жив и время старта совпадает →
  дерево процессов завершено, фраза `terminated during recovery`; время старта не совпадает →
  процесс не тронут, фраза `may still be running (pid …)`; `terminal` → фраза `state is unknown`;
  задачи не перезапущены (JOB-7).
* `core/exec-yield-to-background` (`exec_yield_test.dart`): `yield_long_tools: true`, `exec`
  работает 15 с, через 12 с принят steering → `yieldToken` отменён, результат `Command moved to
  background job …`, steering доставлен на границе шага, процесс жив, `job_output offset 0`
  возвращает вывод до и после уступки; без ключа — уступки нет, `yieldToken` не отменяется;
  уведомление субагента уступку не вызывает; лимит `max_running` → `job.yield_skipped` (JOB-9).
* `local_background_shell_test.dart` (`codelab_agent_io`): `spawn` возвращается до выхода,
  `stdin` закрыт, чанки stdout и stderr в порядке поступления, `kill` завершает внука,
  `processStart` заполнен.
* `acp/tool-exec-background-terminal`: внешний режим — `terminal/create` с `outputByteLimit =
  buffer_bytes`, `tool_call_update completed` с терминалом и текстом запуска до выхода процесса,
  ни одного `terminal/wait_for_exit`, опрос `terminal/output`; `job_kill` → `terminal/kill`,
  `terminal/output`, `terminal/release` ровно один раз; усечённый вывод клиента без якоря → строка
  `dropped by the client terminal` в журнале (JOB-8).
* `acp/tool-exec-background-local`: встроенный режим — ни одного кадра `terminal/*`; `tool_call`
  с `title` `Run in background: …` сразу `completed` (JOB-8).
* `acp/session-load-background-job`: реплей показывает `exec` с текстом запуска; уведомление
  задачи не отправляется как `user_message_chunk` (JOB-11).
* `acp/slash-tasks` (расширение §17.3.14): `/tasks` перечисляет фоновых детей и задачи; `/tasks
  cancel job_…` останавливает задачу (`killedBy: user`, уведомление будет); `/tasks output job_…`
  — последние 40 строк; модель не вызывается.
* `acp/jobs-board` (после OpenSpec `add-subagent-board`): без согласования методов
  `_codelab/jobs/*` и `_meta.codelab.job` нет; с ним — `update` на старт и завершение, в том числе
  вне хода, `pendingNotices` — сумма уведомлений задач и субагентов; `tool_call_update` с
  `_meta.codelab.job` после выхода процесса.
* `cli/headless-drains-background-job` (§17.3.14, вариант задач): scripted-агент объявляет
  `jobs`, модель запускает фоновую команду и отвечает; CLI печатает строку ожидания, получает
  `job_settled`, выходит с кодом 0; бесконечная задача и `--drain-timeout 1s` →
  `_codelab/background/kill` с `reason: drain`, код 1; журнал после выхода побайтово равен журналу на
  момент результата (запечатывание, §8.5.1).
* `cli/headless-stream-json-job-settled`: `--output-format stream-json` → `notice` с
  `code: "job_settled"` и полем `job`; строка проходит `stream-json.v1.schema.json`.
* `config_jobs_test.dart`: границы ключей; `log_max_bytes` больше `tools.spill.max_session_bytes`
  → `ConfigException`; `steering.yield_long_tools: true` при `jobs.enabled: false` →
  `ConfigException`; увеличение `max_running` в проектном конфиге без доверия отклонено,
  уменьшение принято.
* `fork_jobs_test.dart`: fork сессии с работающей задачей → в новой сессии `job{interrupted,
  notice: false}`, журнал вывода скопирован, процесс исходной сессии не тронут.

---

← [17.8. LSP: языковые серверы](17-8-lsp.md) · [Оглавление ядра](../agent-core-architecture.md) · [17.10. Провайдеры и устойчивость LLM](17-10-providers.md) →
