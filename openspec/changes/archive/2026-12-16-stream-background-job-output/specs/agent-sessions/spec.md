## MODIFIED Requirements

### Requirement: Записи job фоновых команд
Писатель журнала SHALL записывать состояние фоновых задач записями `type: "job"` (итерация 2; design.md change `add-background-jobs`, D13, D13.3, D13.4; §17.9.10, без полей `log` и `yielded`):
- `JobStarted` → запись со `status: "running"` (`durable`) SHALL быть записана до `ToolCallFinished` вызова `exec`, запустившего задачу (JOB-2): `JobManager.start` дожидается записи до того, как вернуть результат;
- терминальный переход → одна итоговая запись (`durable`) со `status` из `exited`, `killed`, `timed_out`, `lost`, `interrupted`, полями `exitCode`, `signal`, `killedBy` (`model`, `user`, `session_close`, `timeout`), `endedAt` и `notice: false` только для остановки моделью. `killedBy: "user"` — остановка пользователем из клиента (`AgentSession.backgroundJobs.stopByUser`, расширение `background`; design.md change `stream-background-job-output`, D7, D15); уведомление о ней ставится. Итоговая запись SHALL быть записана до постановки уведомления в очередь.

Поля: `jobId`, `toolCallId`; `command` как есть — символ в символ аргумент `command` вызова `exec`, так же как журнал хранит аргументы обычного `exec` в записи сообщения ассистента (решение R8-1: журнал не редактируется; D13); `cwd` — абсолютный каталог процесса после проверки границы сессии, как есть; `kind` (`local` или `terminal`); `pid`, `procStart` (только `local`); `host` — машина агента-владельца, у `local` она же машина процесса; `terminalId` (только `kind: terminal`: id терминала из ответа `terminal/create` — `BackgroundProcess.terminalId`; пишется в записи `running` и повторяется в итоговой и `interrupted`; у `kind: local` поля нет, D13.4); `startedAt`; `maxDurationMs`; `recovery` (`killed`, `left`, `gone`, `unknown` — только у `interrupted`); `pidConfirmed: true` — только у `interrupted` с `recovery: "left"`, когда время старта процесса подтверждено пробой (решение Q17, D13.4); `ownerPid` — pid процесса агента, который держит в памяти задачу или её уведомление (D13.8, решение Q10). `procStart`, `host` и `ownerPid` SHALL браться у пробы процессов хоста (`ProcessProbe`: `startTime`, `host`, `pid`); без пробы поля отсутствуют, при `ProcessProbe.pid == null` нет `ownerPid`. `procStart` пишется в ISO-8601 UTC с целыми секундами. Итоговая запись SHALL повторять неизменяемые поля записи `running` (`ownerPid` к ним не относится).

Чтение времени старта при запуске задачи SHALL ждать пробу не дольше 5 с по `Clock` хоста; ошибка или истечение срока дают запись без `procStart` (D13.2, D13.9).

Сбой хранилища при записи `job` SHALL обрабатываться писателем журнала как любой сбой записи: лог `session.append.failed` и `AgentError` с `cls: storage`; запуск и остановку задачи он НЕ SHALL отменять. После сбоя записи писатель до следующего `TurnStarted` не пишет ничего, и записи `job` в этом окне SHALL пропускаться с логом `job.record_skipped` (warning, `session_id`, `job_id`) — предел D13.3: задача работает, но её запись в журнал не попадает.

`ownerPid` SHALL писаться: в записи `running` — всегда, когда он известен; в итоговой записи менеджера — только если уведомление о ней встало в очередь этого процесса (`exited`, `timed_out`, `lost`, `killed` с `killedBy: "user"`), но не при `killedBy: "model"` и `killedBy: "session_close"`; в записи `interrupted` — только если восстановившая сессия передала уведомление своему менеджеру фоновых задач.

Правила чтения:
- последняя запись с данным `jobId` SHALL определять состояние; записи SHALL учитываться по всем веткам журнала;
- записи `job` НЕ SHALL входить в контекст модели и НЕ SHALL проецироваться клиенту при реплее отдельными кадрами; соединению с согласованным расширением `background` реплей SHALL добавлять к `tool_call` вызова `exec`, запустившего задачу, `_meta.codelab.background` с `jobId`, `kind` и `state` последней записи (capability `agent-acp-server`, «Расширение background на стороне агента»);
- незнакомые поля записи `job` SHALL сохраняться при повторной записи;
- ядро без поддержки `job` SHALL сохранять запись как неизвестную (`unknown:job`), не ломая открытие журнала.

#### Scenario: Запись running раньше результата
- **WHEN** модель запускает фоновую задачу
- **THEN** в журнале запись `job` со `status: "running"` стоит раньше записи `toolResult` этого `exec`, а её `command` символ в символ совпадает с аргументом `command` вызова `exec` в записи сообщения ассистента, в том числе когда команда содержит строку вида `Authorization: Bearer x`; `ToolCallFinished` этого `exec` не наступает, пока запись не записана (`job_journal_test.dart`)

#### Scenario: Запись терминальной задачи
- **WHEN** клиент объявил `terminal`, ответ `terminal/create` фоновой задачи несёт `terminalId: "term_1"`, затем ответ `terminal/output` приносит `exitStatus` с `exitCode: 0`
- **THEN** запись `running` содержит `kind: "terminal"` и `terminalId: "term_1"` и не содержит `pid` и `procStart`; итоговая запись `exited` повторяет `kind` и `terminalId`; у записей локальной задачи поля `terminalId` нет (`job_journal_test.dart`)

#### Scenario: Время старта и хост от пробы
- **WHEN** у рантайма есть проба с хостом `host-a`, которая сообщает время старта процесса задачи `08:02:00.600` UTC
- **THEN** запись `running` содержит `host: "host-a"` и `procStart: "…T08:02:00Z"`; без пробы полей `host` и `procStart` нет (`job_journal_test.dart`)

#### Scenario: Владелец в записи
- **WHEN** у рантайма есть проба с `pid` 900 и хостом `host-a`, модель запускает фоновую задачу, процесс выходит сам, а затем модель запускает и останавливает `job_kill` вторую задачу
- **THEN** записи `running` обеих задач содержат `ownerPid: 900`, итоговая `exited` первой — `ownerPid: 900`, итоговая `killed` второй (`notice: false`) поля `ownerPid` не содержит; у пробы с `pid == null` и без пробы поля `ownerPid` нет ни в одной записи (`job_journal_test.dart`)

#### Scenario: Писатель после сбоя пропускает записи job
- **WHEN** запись сообщения хода не удалась, и до следующего `TurnStarted` модель запускает фоновую задачу, а процесс выходит
- **THEN** задача запущена и выходит как обычно, записей `job` о ней в журнале нет, лог содержит `job.record_skipped` с `job_id` для `running` и для итога, без команды и `cwd`; после следующего `TurnStarted` записи `job` новых задач пишутся (`job_journal_test.dart`)

#### Scenario: Сбой подписчика события задачи
- **WHEN** подписчик `Agent.emit`, отличный от писателя журнала, бросает на событии `JobStarted`
- **THEN** результат `exec` — запуск задачи, запись `running` в журнале есть, лог `job.emit_failed` (warning) с `job_id` без текста ошибки; лога `session.append.failed` нет (`job_journal_test.dart`)

#### Scenario: Итоговая запись
- **WHEN** процесс задачи выходит с кодом 1
- **THEN** в журнал дописана одна запись `job` со `status: "exited"` и `exitCode: 1`, без поля `notice`, в контексте модели её нет

#### Scenario: Старое ядро
- **WHEN** журнал с записями `job` открывается разборщиком, которому тип `job` неизвестен
- **THEN** журнал открывается, запись сохраняется как неизвестная, повторная запись журнала её не теряет

#### Scenario: Остановка пользователем в журнале
- **WHEN** у рантайма есть проба с `pid` 900, работающая фоновая задача останавливается `stopByUser`
- **THEN** итоговая запись `job` — `status: "killed"`, `killedBy: "user"`, без поля `notice`, с `ownerPid: 900`; следующий `prompt()` получает уведомление `The background command was stopped by the user.` ровно один раз (`job_journal_test.dart`)

#### Scenario: Метка задачи при реплее
- **WHEN** сессия с завершённой фоновой задачей (`exited`) загружается `session/load` соединением, согласовавшим `background`, и соединением без него
- **THEN** первое соединение получает `tool_call` вызова `exec` с `_meta.codelab.background` (`jobId`, `kind`, `state: "exited"`), второе — без `_meta.codelab.background`; отдельных кадров из записей `job` нет ни у одного
