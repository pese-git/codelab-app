## ADDED Requirements

### Requirement: Capability backgroundJobs
`HostCapability` SHALL содержать `backgroundJobs` (§10.2; design.md change `add-background-jobs`, D12). Состояния профилей:
- `embedded-cli` и `embedded-app-desktop` — transport `{local}` (паритет профилей сохраняется);
- `agent-serve` — transport `{local}` до итерации 3 change и `{acp-terminal, local}` после неё.

Причины состояний SHALL быть непустыми (HOST-1). Сужение — по общим правилам (HOST-2). Конфигурационное имя `background_jobs` SHALL перестать быть возможностью «после MVP»: `profile.<name>.background_jobs: off` сужает её.

Сессия SHALL получать фоновый режим, только если одновременно:
- capability `backgroundJobs` и `shellExec` включены;
- `jobs.enabled: true`;
- базовый env сессии до обёртки `BoundedEnv` реализует `BackgroundShell`;
- сессия не дочерняя (у субагента фонового режима нет, JOB-10).

Без фонового режима у сессии нет параметра `run_in_background`, инструментов `job_output` и `job_kill`, секции промпта `tools/exec_background` и подсказки в тексте таймаута (HOST-4).

Если capability `backgroundJobs` включена, а корневая сессия фонового режима не получила, сессия SHALL писать лог `job.session_off` (info) с `session_id` и `reason`: `config_disabled` (`jobs.enabled: false`) или `env_unsupported` (базовый env без `BackgroundShell`). Дочерние сессии этот лог НЕ SHALL писать (design.md change `add-background-jobs`, D12).

#### Scenario: Встроенный агент
- **WHEN** ядро собрано в профиле `embedded-app-desktop` над `LocalExecutionEnv` с пустым конфигом, и клиент создаёт сессию
- **THEN** у сессии есть `run_in_background`, `job_output` и `job_kill`; `CorePlan.offReasons` не содержит `backgroundJobs`

#### Scenario: serve без локального исполнения до итерации 3
- **WHEN** сессия `agent-serve` использует env клиента ACP, который не реализует `BackgroundShell`
- **THEN** у сессии нет фонового режима, схема `exec` побайтово равна схеме до change, лог содержит `job.session_off` с `reason: env_unsupported`

#### Scenario: Выключено профилем
- **WHEN** конфиг задаёт `profile.embedded-cli.background_jobs: off`
- **THEN** `CorePlan.offReasons` содержит причину для `backgroundJobs`, фонового режима у сессий нет, проблемы конфигурации `config.key.not_applied` для этого ключа нет

### Requirement: Фоновые команды сессии
Сессия с фоновым режимом SHALL владеть одним `JobManager` (design.md change `add-background-jobs`, D4, D5, D8). Он создаётся при открытии сессии, передаётся инструментам через `ToolServices.jobs` и закрывается в `AgentSession.close()`. Других владельцев фоновых процессов в ядре НЕ SHALL быть.

**Состояния задачи** (итерация 1): `running`, `exited`, `killed`, `timedOut`. Всё, кроме `running`, — терминальное и больше не меняется. Переход SHALL выполняться синхронно, до первого `await`: из гонки «выход процесса — `job_kill` — срок жизни — закрытие сессии» выигрывает первый переход, остальные видят терминальное состояние.

**Срок жизни**: по истечении `timeout` фоновой команды задача SHALL переходить в `timedOut`, а её дерево процессов — останавливаться. Таймер — от `Clock` хоста (PKG-6).

**Закрытие**:
- `AgentSession.close()` SHALL останавливать каждую `running`-задачу с причиной `sessionClose`. Задачи останавливаются параллельно, ожидание каждой — не дольше 5 с. Не остановившаяся в срок задача даёт лог `job.kill_timeout` уровня `warning`, её состояние всё равно `killed`.
- Это закрытие SHALL выполняться и при удалении открытой сессии, при `AgentRuntime.dispose`, при остановке встроенного агента и ACP-сервера.
- Работающие задачи НЕ SHALL делать сессию занятой для `deleteSession`.
- `session/cancel` и любая другая отмена хода НЕ SHALL останавливать фоновые задачи.
- `spawn`, завершившийся после начала закрытия, SHALL приводить к немедленной остановке процесса. Задача не регистрируется, а `exec` возвращает `Background commands are not available: the session is closing.` с outcome `failed`.
- Вывод и выход процесса после терминального состояния SHALL отбрасываться.

**Уведомления**: терминальный переход по любой причине, кроме `job_kill` модели, SHALL ставить в очередь уведомление (текст §17.9.6 без фраз журнала вывода). Доставка:
- во время хода — через `steer` с `origin: "job_notice"`;
- вне хода — отдельными сообщениями `user` с `origin: "job_notice"` перед словами пользователя следующего `prompt()`, в том же ходе, в порядке завершения задач.

Уведомление SHALL удаляться из очереди только после записи сообщения в журнал (поля `origin: "job_notice"` и `jobId`). Если ход закончился до границы шага, уведомление остаётся в очереди до следующего хода. Агент НЕ SHALL начинать ход сам (SUB-13).

**Вывод**: вывод задачи SHALL попадать в кольцо, в ответ `job_output` и в уведомление как есть, без маскирования, так же как вывод обычного `exec` (решение R8-1; design.md change `add-background-jobs`, D9). Строка без `\n` сбрасывается при 4096 байтах или через 250 мс без новых чанков. Позиции `offset` считаются в байтах UTF-8 исходного потока.

**Наблюдаемость**:
- `job.start` (info) — `session_id`, `job_id`, `tool_call_id`, `kind`, `pid`;
- `job.end` (info) — `session_id`, `job_id`, `state`, `exit_code`, `signal`, `killed_by`, `duration_ms`, `output_bytes`;
- `job.kill_timeout` (warning) — `session_id`, `job_id`.

Текст команды, `cwd`, окружение и вывод в лог НЕ SHALL попадать (`AGENTS.md` §16). Это правило логирования; на то, что видит модель, оно не влияет.

**Отключение клиента**: закрытие соединения ACP без закрытия сессии (отсоединение `serve --ws`, design.md change `add-background-jobs`, D5) НЕ SHALL останавливать локальные задачи сессии: задача живёт, пока открыта сессия.

#### Scenario: Закрытие сессии останавливает задачи
- **WHEN** у сессии две `running`-задачи, одна из которых игнорирует мягкую остановку, и вызывается `close()`
- **THEN** `kill()` вызван у обеих параллельно, `close()` завершается не позже чем через 5 с по часам теста, у второй задачи — лог `job.kill_timeout`, обе в состоянии `killed` (`job_session_close_test.dart`)

#### Scenario: Отмена хода не трогает задачу
- **WHEN** во время хода, запустившего фоновую задачу, приходит `session/cancel`
- **THEN** ход завершается `cancelled`, задача остаётся `running`, `kill()` не вызывался

#### Scenario: Уведомление во время хода
- **WHEN** процесс задачи выходит с кодом 1, пока идёт ход
- **THEN** на ближайшей границе шага модель получает сообщение `user` с `origin: "job_notice"`, текст которого начинается `<job-notice id="<id>" status="exited" exit_code="1"` и содержит хвост вывода; клиент не получает его как `user_message_chunk` (`job_notice_test.dart`)

#### Scenario: Уведомление вне хода
- **WHEN** процесс задачи выходит, когда хода нет, а затем приходит `prompt("дальше")`
- **THEN** в одном ходе модель получает сначала уведомление, затем слова пользователя; уведомление записано в журнал один раз с `origin: "job_notice"` и `jobId`

#### Scenario: job_kill не даёт уведомления
- **WHEN** модель останавливает задачу через `job_kill`, затем приходит следующий `prompt()`
- **THEN** сообщений с `origin: "job_notice"` для этой задачи нет

#### Scenario: Гонка spawn и закрытия
- **WHEN** фейковый `spawn` завершается после начала `close()` сессии
- **THEN** у возвращённого процесса вызван `kill()`, задача не зарегистрирована, `exec` вернул текст `Background commands are not available: the session is closing.`

#### Scenario: Вывод без маскирования, логи без команды
- **WHEN** задача запущена командой `printf 'token=sk-test0000\n'`, модель читает вывод `job_output`, затем процесс выходит
- **THEN** ответ `job_output` содержит строку `token=sk-test0000` как есть, а `next_offset` равен её длине в байтах UTF-8 с переводом строки; записи логов `job.start` и `job.end` не содержат ни текста команды, ни `cwd`, ни вывода (`job_output_sink_test.dart`, `job_session_close_test.dart`)

#### Scenario: Удаление открытой сессии с задачей
- **WHEN** `deleteSession` вызывается для открытой простаивающей сессии с `running`-задачей
- **THEN** удаление не отклоняется как `sessionBusy`, задача остановлена до удаления файлов, её процесс не жив
