## MODIFIED Requirements

### Requirement: Встроенные инструменты MVP
Ядро SHALL предоставлять инструменты `read`, `write`, `edit`, `ls`, `search`, `exec` и инструменты списка задач `task_create`, `task_update`, `task_list`, `task_get` (требование «Инструменты списка задач»). Схемы, алгоритмы, тексты вывода и ошибок первых шести SHALL совпадать с §6.4 документа ядра, инструментов списка задач — с §17.16.3:

- **`read`** — tier `read`, kind `read`. Строки `<номер>| <текст>`, `offset < 1` приводится к 1 с заметкой, `limit < 1` — ошибка. Файл с `U+0000` в первых 8 КиБ → `<path> appears to be a binary file.`, пустой файл → `(empty file)`.
- **`write`** — tier `write`, kind `edit`. Вывод `Created <path> (<N> bytes).` или `Overwrote <path> (<N> bytes).`, `FileDiff` с `oldText: null` для нового файла.
- **`edit`** — tier `write`, kind `edit`. Точное совпадение без пересечений. Ноль или несколько совпадений → ошибка, файл не меняется (TOOL-8). Сохраняются CRLF и BOM. Вывод `Edited <path>: replaced lines <a>-<b>.` и фрагмент unified diff не длиннее 40 строк.
- **`ls`** — tier `read`, kind `search`, требует `DirectoryListing`. Один уровень, сортировка без учёта регистра, суффиксы `/` и `@`, лимит 500.
- **`search`** — tier `read`, kind `search`, требует `DirectoryListing`. `RegExp` Dart или литерал, обход в ширину, пропуск служебных и скрытых каталогов, файлов больше 1 МиБ и бинарных, glob, лимит 100 совпадений и 10 000 файлов.
- **`exec`** — tier `exec`, kind `execute`. `timeout` 1..3600 с, по умолчанию 120. Хвост вывода, `(no output)`, `[Command exited with code <N>]`, `[Command was cancelled after <t> s]`; `shellUnavailable` → `Shell commands are not available in this environment.` Таймаут (design.md change `add-background-jobs`, D10) SHALL давать результат-ошибку с outcome `failed`: хвост вывода, затем строка `[Command timed out after <t> s and was terminated. It did not finish: do not report it as successful or as still running.]`. Если в схеме этого `exec` есть параметр `run_in_background` (требование «Фоновые команды: exec с run_in_background»), за ней SHALL идти строка `[Note: for a command that keeps running until stopped, such as a dev server, a file watcher or an app run command, call exec again with run_in_background: true.]`; без параметра этой строки НЕ SHALL быть.

Инструмента `update_plan` в ядре НЕ SHALL быть (change `add-subagents-and-tasks`, D13): план ведут инструменты списка задач, а ACP `plan` строится из списка.

Ошибки env SHALL отображаться в тексты §6.4. Суффикс ` Use ls to list it.` дописывается, только если `ls` есть в схемах шага. Пути в выводе SHALL быть относительными `cwd`.

#### Scenario: Golden-вывод инструментов
- **WHEN** каждый встроенный инструмент исполняется на `MemoryExecutionEnv` с фиксированным деревом файлов
- **THEN** вывод совпадает с golden-файлом `builtin_tools_golden_test.dart`, включая `search` с glob `**/*.dart`, `exec` с текстом `Shell commands are not available in this environment.` и вывод `task_create`, `task_update`, `task_list`, `task_get`; golden `update_plan.txt` удалён

#### Scenario: edit без единственного совпадения
- **WHEN** `oldText` встречается 0 раз, 2 раза и `aa` ищется в `aaa`
- **THEN** первые два вызова дают ошибки §6.4 без изменения файла, третий находит одно вхождение и заменяет его

#### Scenario: edit сохраняет CRLF и BOM
- **WHEN** `edit` правит файл с BOM и переводами строк CRLF
- **THEN** файл после правки начинается с BOM и содержит только CRLF

#### Scenario: Код возврата exec
- **WHEN** команда завершается с кодом 2
- **THEN** результат — ошибка `isError: true` с выводом и строкой `[Command exited with code 2]`

#### Scenario: Таймаут exec без фонового режима
- **WHEN** у сессии нет фонового режима, а env возвращает на `exec` `ExecError(timeout)` с длительностью 180,1 с и хвостом вывода `Debug service listening on ws://127.0.0.1:1/x`
- **THEN** результат — ошибка с outcome `failed`, текст — хвост вывода и последней строкой `[Command timed out after 180.1 s and was terminated. It did not finish: do not report it as successful or as still running.]`; строки с `run_in_background` нет (`exec_timeout_text_test.dart`)

#### Scenario: Таймаут exec с фоновым режимом
- **WHEN** тот же таймаут наступает у `exec` сессии, в схеме которого есть `run_in_background`
- **THEN** после строки таймаута идёт строка `[Note: for a command that keeps running until stopped, such as a dev server, a file watcher or an app run command, call exec again with run_in_background: true.]`, и она последняя в результате

## ADDED Requirements

### Requirement: Фоновые команды: exec с run_in_background
Если у сессии включён фоновый режим (capability `agent-runtime`, «Фоновые команды сессии»), схема `exec` SHALL содержать параметр `run_in_background` (`boolean`, по умолчанию `false`), а описание `timeout` SHALL рендериться как `Timeout in seconds. Default 120, maximum 3600. For a background command the default and the maximum are <S>.`, где `<S>` — `jobs.max_duration` в секундах. Без фонового режима схема `exec` SHALL совпадать с прежней побайтово (design.md change `add-background-jobs`, D2, D12).

`exec` с `run_in_background: true` SHALL (§17.9.3):
1. брать `timeout` фоновой команды по умолчанию и с верхней границей `jobs.max_duration`; значение вне `1..max_duration` приводится к границе с заметкой `[Note: timeout must be within 1..<S> seconds; using <t>.]`;
2. давать `present().title` = `Run in background: <command>`;
3. проходить политику разрешений до исполнения тем же путём, что обычный `exec` (требование `agent-permissions` «Разрешения фоновых команд»);
4. при `jobs.max_running` задач в состоянии `running` возвращать `Background job limit reached: at most <N> run at once. Stop one with job_kill or wait for a notice.` с outcome `failed`, не запуская процесс;
5. запускать процесс через `BackgroundShell.spawn` ограниченного env сессии; ошибки `spawnFailed`, `shellUnavailable`, `outsideWorkspace` SHALL отображаться в тексты §6.4 с outcome `failed`;
6. фиксировать доверие вывода `outputTrust(args)` на всё время жизни задачи;
7. возвращать результат сразу после регистрации задачи, не дожидаясь выхода процесса, с текстом `Started background job <id>: <command>. You will receive a notice when it exits. Use job_output to read its output and job_kill to stop it.` и outcome `completed`.

Значение `run_in_background: false` или отсутствие параметра SHALL давать прежний `exec`.

#### Scenario: Запуск возвращается до выхода процесса
- **WHEN** модель вызывает `exec {"command":"flutter run -d chrome","run_in_background":true}`, а фейковый `BackgroundShell` держит процесс работающим
- **THEN** вызов завершается до выхода процесса с текстом `Started background job job_<8 символов>: flutter run -d chrome. …`, outcome `completed`, `ToolCallFinished` отправлен, ход продолжается следующим шагом (`exec_background_test.dart`)

#### Scenario: Схема без фонового режима
- **WHEN** схемы шага собираются для сессии с `jobs.enabled: false`, затем для дочерней сессии субагента
- **THEN** в схеме `exec` нет `run_in_background`, инструментов `job_output` и `job_kill` нет, а схема `exec` побайтово равна схеме до change

#### Scenario: Лимит одновременных задач
- **WHEN** при `jobs.max_running: 2` две задачи в состоянии `running`, и модель запускает третью
- **THEN** результат — текст лимита с `at most 2`, outcome `failed`, `spawn` не вызывался

#### Scenario: cwd вне рабочей папки
- **WHEN** модель вызывает `exec` с `run_in_background: true` и `cwd: "../outside"`
- **THEN** результат — `Path is outside the workspace: ../outside`, outcome `failed`, процесс не запущен, задача не зарегистрирована

### Requirement: Инструменты job_output и job_kill
При фоновом режиме сессии ядро SHALL регистрировать вместе с `exec` инструменты `job_output` и `job_kill` со схемами §17.9.2.3 (design.md change `add-background-jobs`, D6, D7):

- **`job_output`** — tier `read`, kind `read`, режим пакета `parallel`. Параметры `id` (необязательный), `offset` (int ≥ 0), `tail` (1–2000 строк), `wait_seconds` (0–120, по умолчанию 0).
  - Без `id`: `No background jobs.` или по строке на задачу `<id> <state> <d> "<command>"` в порядке запуска, где `<state>` — `running`, `exited <code>`, `killed`, `timed_out`.
  - `offset` и `tail` вместе SHALL отклоняться в `preflight` текстом `Use either offset or tail, not both.`.
  - С `id`: заголовок `[job <id> <status>; output bytes <from>-<to> of <total>; next_offset=<to>]`, затем текст; пустой текст — `(no new output)`.
  - `wait_seconds > 0` при `running`-задаче без нового вывода SHALL ждать первое из: новый вывод, терминальное состояние, истечение `wait_seconds`, отмена хода.
  - Без `offset` и `tail` чтение SHALL продолжаться с курсора модели и сдвигать его; `tail` курсор НЕ SHALL сдвигать.
  - Вытесненная из кольца часть SHALL обозначаться строкой `[Note: output bytes <a>-<b> are no longer available.]`; при `to < total` последняя строка — `[More output is available: call job_output again to continue from offset <to>.]`.
  - Результат SHALL огораживаться по доверию задачи (JOB-6) и НЕ SHALL усекаться больше лимита §6.3.5.
- **`job_kill`** — tier `read`, kind `other`, режим пакета `sequential`. Параметр `id` обязателен.
  - Остановка `running`-задачи: `Stopped background job <id> (<command>) after <d>.` и при непустом выводе `\nLast output:\n<до 20 строк хвоста>`.
  - Остановка терминальной задачи: `Background job <id> is not running (state: <state>).` с outcome `completed`, процесс не трогается.
- Неизвестный `id` у обоих инструментов: `Unknown background job: <id>. Call job_output without id to list jobs.`, outcome `failed`.
- Оба инструмента SHALL адресовать только задачи `JobManager` своей сессии; произвольный `pid` или терминал они адресовать НЕ SHALL.

#### Scenario: Чтение без повторов
- **WHEN** задача вывела `a\n`, модель вызывает `job_output {"id":…}`, затем задача выводит `b\n`, и модель вызывает `job_output` ещё раз
- **THEN** первый ответ содержит `a` и `next_offset=2`, второй — только `b` (`job_output_test.dart`)

#### Scenario: Ожидание вывода
- **WHEN** модель вызывает `job_output {"id":…,"wait_seconds":10}`, а процесс выводит строку через 3 с по часам теста
- **THEN** вызов возвращается через 3 с с этой строкой, а не через 10 с

#### Scenario: Вытесненный вывод
- **WHEN** при `buffer_bytes: 65536` задача вывела 200 000 байт, и модель читает с `offset: 0`
- **THEN** ответ начинается строкой `[Note: output bytes 0-<a> are no longer available.]`, где `<a>` — начало кольца, затем идёт текст из кольца

#### Scenario: Остановка своей задачи
- **WHEN** модель вызывает `job_kill` для `running`-задачи, процесс которой выводил `ready`
- **THEN** процесс остановлен (`BackgroundProcess.kill` вызван один раз), текст начинается `Stopped background job`, содержит `Last output:` и `ready`, состояние задачи — `killed`, уведомления об этой задаче не будет

#### Scenario: Неизвестный id
- **WHEN** модель вызывает `job_kill {"id":"job_nope0000"}`
- **THEN** результат — `Unknown background job: job_nope0000. Call job_output without id to list jobs.`, outcome `failed`, ни один процесс не тронут
