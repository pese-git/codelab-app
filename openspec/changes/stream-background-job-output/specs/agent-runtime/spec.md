## ADDED Requirements

### Requirement: Доступ хоста к фоновым задачам сессии
`AgentSession` SHALL давать хосту доступ к фоновым задачам сессии `backgroundJobs` — `null`, если у сессии нет фонового режима (design.md change `stream-background-job-output`, D15). Доступ SHALL содержать:
- `list()` — снимки задач, которые держит `JobManager` сессии;
- `slice(id, from:, maxBytes:)` — текст вывода задачи из кольца с позиции `from` в байтах UTF-8 не больше `maxBytes` байт целыми символами, фактическое начало (не меньше начала кольца) и полный объём `total`; заметок о потере срез НЕ SHALL добавлять;
- `outputChanged` — поток `JobId` задач, у которых появился вывод, без данных вывода;
- `stopByUser(id)` — остановку задачи с причиной `user`.

Доступ НЕ SHALL давать хосту запуск задач, восстановление из журнала и подтверждение уведомлений. Чтение среза и остановка НЕ SHALL двигать курсор `job_output` модели.

Остановка с причиной `user` SHALL ставить в очередь уведомление модели с текстом `The background command was stopped by the user.` (§17.9.6) и давать итоговую запись `job` с `killedBy: "user"`; остальная остановка — как у `job_kill` (дерево процессов у `local`, `terminal/kill` и `terminal/release` у `terminal`, срок `killTimeout`). Остановка уже завершённой задачи SHALL возвращать её снимок без действий.

#### Scenario: Без фонового режима
- **WHEN** сессия открыта без фонового режима (`jobs.enabled: false`)
- **THEN** `AgentSession.backgroundJobs` — `null`

#### Scenario: Срез и сигнал вывода
- **WHEN** фоновая задача печатает `hello\nworld\n`
- **THEN** `outputChanged` выдаёт её `JobId`; `slice(id, from: 6, maxBytes: 1024)` возвращает `world\n`, `from: 6`, `total: 12`; повторный `job_output` модели без `offset` возвращает вывод с начала (`job_manager_test.dart`)

#### Scenario: Срез вытесненной позиции
- **WHEN** кольцо задачи уже вытеснило байты 0–1023, и хост вызывает `slice(id, from: 0, maxBytes: 64)`
- **THEN** срез начинается с первой позиции кольца, `from` больше 0, текст без заметки о потере

#### Scenario: Остановка пользователем
- **WHEN** хост вызывает `stopByUser` работающей задачи
- **THEN** задача `killed` с `killedBy: user`, процесс остановлен, следующий ход модели получает уведомление `The background command was stopped by the user.` ровно один раз; повторный `stopByUser` возвращает тот же снимок без действий (`job_manager_test.dart`, `job_notice_test.dart`)
