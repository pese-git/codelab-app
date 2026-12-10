## ADDED Requirements

### Requirement: Записи job фоновых команд
Писатель журнала SHALL записывать состояние фоновых задач записями `type: "job"` (итерация 2; design.md change `add-background-jobs`, D13, D13.3, D13.4; §17.9.10, без полей `log` и `yielded`):
- `JobStarted` → запись со `status: "running"` (`durable`) SHALL быть записана до `ToolCallFinished` вызова `exec`, запустившего задачу (JOB-2): `JobManager.start` дожидается записи до того, как вернуть результат;
- терминальный переход → одна итоговая запись (`durable`) со `status` из `exited`, `killed`, `timed_out`, `lost`, `interrupted`, полями `exitCode`, `signal`, `killedBy` (`model`, `session_close`, `timeout`), `endedAt` и `notice: false` только для остановки моделью. Итоговая запись SHALL быть записана до постановки уведомления в очередь.

Поля: `jobId`, `toolCallId`; `command` как есть — символ в символ аргумент `command` вызова `exec`, так же как журнал хранит аргументы обычного `exec` в записи сообщения ассистента (решение R8-1: журнал не редактируется; D13); `cwd` — абсолютный каталог процесса после проверки границы сессии, как есть; `kind` (`local` или `terminal`); `pid`, `procStart`, `host` (только `local`); `terminalId` (только `terminal`); `startedAt`; `maxDurationMs`; `recovery` (`killed`, `left`, `gone`, `unknown` — только у `interrupted`). `procStart` и `host` SHALL браться у пробы процессов хоста (`ProcessProbe`); без пробы поля отсутствуют. `procStart` пишется в ISO-8601 UTC с целыми секундами. Итоговая запись SHALL повторять неизменяемые поля записи `running`.

Правила чтения:
- последняя запись с данным `jobId` SHALL определять состояние; записи SHALL учитываться по всем веткам журнала;
- записи `job` НЕ SHALL входить в контекст модели и НЕ SHALL проецироваться клиенту при реплее;
- незнакомые поля записи `job` SHALL сохраняться при повторной записи;
- ядро без поддержки `job` SHALL сохранять запись как неизвестную (`unknown:job`), не ломая открытие журнала.

#### Scenario: Запись running раньше результата
- **WHEN** модель запускает фоновую задачу
- **THEN** в журнале запись `job` со `status: "running"` стоит раньше записи `toolResult` этого `exec`, а её `command` символ в символ совпадает с аргументом `command` вызова `exec` в записи сообщения ассистента, в том числе когда команда содержит строку вида `Authorization: Bearer x`; `ToolCallFinished` этого `exec` не наступает, пока запись не записана (`job_journal_test.dart`)

#### Scenario: Время старта и хост от пробы
- **WHEN** у рантайма есть проба с хостом `host-a`, которая сообщает время старта процесса задачи `08:02:00.600` UTC
- **THEN** запись `running` содержит `host: "host-a"` и `procStart: "…T08:02:00Z"`; без пробы полей `host` и `procStart` нет (`job_journal_test.dart`)

#### Scenario: Итоговая запись
- **WHEN** процесс задачи выходит с кодом 1
- **THEN** в журнал дописана одна запись `job` со `status: "exited"` и `exitCode: 1`, без поля `notice`, в контексте модели её нет

#### Scenario: Старое ядро
- **WHEN** журнал с записями `job` открывается разборщиком, которому тип `job` неизвестен
- **THEN** журнал открывается, запись сохраняется как неизвестная, повторная запись журнала её не теряет

### Requirement: Восстановление фоновых задач после сбоя
`loadSession` SHALL после лечения прерванного хода и до выдачи сессии обрабатывать каждую задачу, последняя запись которой (по всем веткам) — `status: "running"` (итерация 2; design.md change `add-background-jobs`, D13.5, D13.6; §17.9.9). `createSession` восстановления не выполняет. Восстановление SHALL выполняться и у сессии без фонового режима. Исход:
- `kind: local`, проба есть, `host` записи совпадает с `host` пробы, `pid` жив, время старта по пробе совпадает с `procStart` с точностью до секунды (равенство целых секунд UTC) → дерево процессов SHALL быть завершено; исход `killed`;
- `kind: local`, тот же хост, `pid` жив, но процесс не опознан (нет `procStart`, время не совпало или недоступно) или завершение не удалось → процесс НЕ SHALL трогаться; исход `left`;
- `kind: local`, тот же хост, `pid` не жив → исход `gone`;
- `kind: terminal`, другой хост, нет пробы или нет `pid` → проба НЕ SHALL вызываться, процесс НЕ SHALL трогаться; исход `unknown`;
- во всех случаях SHALL дописываться запись `job` со `status: "interrupted"`, `recovery: <исход>` и `endedAt`, и лог `job.recovery` с `session_id`, `job_id`, `action: <исход>` без команды, `cwd` и `pid`.

Задачи НЕ SHALL перезапускаться (JOB-7). Проверка процесса — порт ядра `ProcessProbe`, реализация — `codelab_agent_io`; ядро не обращается к ОС само (PKG-1).

Ожидающие уведомления после открытия — итоговые записи `job` без `notice: false`, для которых ни в одной ветке нет сообщения `origin: "job_notice"` с тем же `jobId`, в порядке записей. При фоновом режиме сессии они SHALL доставляться по правилам `agent-runtime` «Фоновые команды сессии», ровно один раз (JOB-4); без фонового режима они остаются ожидающими в журнале. Id новой задачи НЕ SHALL совпадать с `jobId` из журнала сессии.

Текст восстановленного уведомления (§17.9.6): у `interrupted` — атрибут `status="interrupted"` и фраза `The background command stopped being tracked: the session was closed or the agent process stopped while it was running.` с добавкой по исходу: `killed` — ` It was terminated during recovery.`; `left` — ` It may still be running (pid <pid>).`; `unknown` при `kind: terminal` — ` It ran in the client terminal; its state is unknown.`; `gone` и `unknown` при `kind: local` — без добавки. Фраза вывода любого восстановленного уведомления — `Its output is no longer available.`, без блока ограды.

#### Scenario: Сирота завершается
- **WHEN** процесс агента убит при `running`-задаче, а при следующем открытии фейковая проба сообщает: хост тот же, `pid` жив, время старта совпадает (в том числе отличается на доли той же секунды)
- **THEN** при `loadSession` вызвано завершение дерева этого `pid`, дописана запись `interrupted` с `recovery: "killed"`, следующий `prompt()` получает уведомление с фразами `It was terminated during recovery.` и `Its output is no longer available.`, задача не перезапущена (`job_recovery_test.dart`)

#### Scenario: Чужой pid не трогается
- **WHEN** проба сообщает, что `pid` жив, но время старта не совпадает, или его не знает, или в записи нет `procStart`
- **THEN** завершение не вызывается, запись `interrupted` с `recovery: "left"`, уведомление содержит `It may still be running (pid <pid>).`

#### Scenario: Другой хост
- **WHEN** `host` записи отличается от `host` пробы
- **THEN** проба не вызывается, процесс не трогается, запись `interrupted` с `recovery: "unknown"`, в уведомлении нет ни `pid`, ни `It was terminated during recovery.`

#### Scenario: Процесс не жив
- **WHEN** проба сообщает, что `pid` не жив
- **THEN** завершение не вызывается, запись `interrupted` с `recovery: "gone"`, уведомление содержит только базовую фразу `stopped being tracked` и `Its output is no longer available.`

#### Scenario: Терминал клиента
- **WHEN** последняя запись задачи — `running` с `kind: terminal`
- **THEN** проба не вызывается, запись `interrupted` с `recovery: "unknown"`, уведомление содержит `It ran in the client terminal; its state is unknown.`

#### Scenario: Рантайм без пробы
- **WHEN** у рантайма нет `ProcessProbe`, а в журнале `running`-задача `kind: local`
- **THEN** открытие не падает, процесс не трогается, запись `interrupted` с `recovery: "unknown"`, в уведомлении нет фразы с `pid`

#### Scenario: Исход сохраняется до доставки
- **WHEN** процесс агента убит после записи `interrupted` с `recovery: "killed"`, но до доставки уведомления, и сессия открывается снова
- **THEN** проба не вызывается, новой записи `job` нет, следующий `prompt()` получает уведомление с `It was terminated during recovery.`

#### Scenario: Уведомление ровно один раз
- **WHEN** процесс агента убит после итоговой записи `job`, но до доставки уведомления; сессия открывается, приходит `prompt()`; затем сессия открывается ещё раз, и приходит ещё один `prompt()`
- **THEN** уведомление доставлено ровно один раз, в первом ходе после первого открытия; проба не вызывалась; итоговая запись `notice: false` уведомления не даёт
