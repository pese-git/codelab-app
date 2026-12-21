## ADDED Requirements

### Requirement: Корни рабочих папок сервера
`AcpServerConfig` SHALL иметь необязательное поле `workspaceRoots` — непустой список значений `WorkspaceRoot {path, resolved}`, где `path` — корень, заданный оператором, нормализованный и приведённый к виду путей ядра, а `resolved` — тот же корень после раскрытия символических ссылок (design.md change `add-agent-remote-exec`, D2). `null` — проверки корней нет, поведение прежнее. При создании сервера SHALL бросаться `HostWiringException`, если:
- `workspaceRoots` задан без `localEnv`;
- `localEnv('/')` не реализует `PathResolver` (по образцу проверки `DirectoryListing`);
- список корней пуст.

Внутри корня — значит, путь равен корню или лежит под ним по сегментам (`isInside` ядра).

Если корни заданы, `session/new` и `session/load` SHALL до создания сессии и до переподключения открытого моста проверять `cwd` запроса так:
1. `cwd` не абсолютный → `-32602` (как раньше);
2. нормализованный `cwd` не лежит внутри ни одного корня ни в форме `path`, ни в форме `resolved` → `-32602` с текстом `cwd is outside the workspace roots of the agent` и `data.codelab.reason: "cwdOutsideWorkspaceRoots"`; на этом шаге файловая система НЕ SHALL трогаться;
3. `realpath` через `PathResolver` окружения `localEnv(cwd)` вернул ошибку → `-32602` `cwd does not exist: <cwd>`; нераскрытый путь при заданных корнях НЕ SHALL использоваться (fail closed);
4. раскрытый путь не каталог → `-32602` `cwd does not exist: <cwd>`;
5. раскрытый путь не лежит внутри ни одного `resolved` → тот же ответ, что на шаге 2.

`session/load` сессии, которой нет в памяти сервера, SHALL дополнительно проверять `cwd` из заголовка её журнала (agent-runtime «Допуск папки журнала при загрузке»). Заголовок проверяется лексически по шагу 2, а если каталог существует — ещё по шагу 5. Если `cwd` заголовка вне корней, ответ тот же `cwdOutsideWorkspaceRoots`, даже когда `cwd` запроса внутри корня: иначе клиент получил бы реплей сессии чужой папки.

Ответ НЕ SHALL перечислять корни. Каждый отказ по корням SHALL писать событие `acp.session.cwd_rejected` уровня warning с полями `cwd` (до 256 символов по рунам), `session_id` (у `session/load` и методов `sessionActions`) и `reason` (`outside_workspace_roots` или `journal_outside_workspace_roots`). Новых кодов ошибок не вводится: `reason` — значение существующего расширения `data.codelab.reason`.

#### Scenario: cwd внутри корня
- **WHEN** сервер создан с `localEnv` и корнем `/w`, а клиент вызывает `session/new` с `cwd: "/w/proj"`, который существует
- **THEN** сессия создаётся, как без корней

#### Scenario: cwd вне корней
- **WHEN** сервер создан с корнем `/w`, а клиент вызывает `session/new` с `cwd: "/etc"` или `cwd: "/w/../etc"`
- **THEN** ответ — `-32602` с `data.codelab.reason: "cwdOutsideWorkspaceRoots"`, текст не содержит `/w`, окружение `localEnv` не получало `stat` и `realpath`, сессия не создана, лог содержит `acp.session.cwd_rejected`

#### Scenario: Корень за символической ссылкой
- **WHEN** корень задан как `/tmp/w`, а его раскрытая форма — `/private/tmp/w`; клиент вызывает `session/new` с `cwd: "/tmp/w/proj"`, а затем с `cwd: "/private/tmp/w/proj"`
- **THEN** обе сессии создаются

#### Scenario: Символическая ссылка наружу
- **WHEN** `/w/link` — символическая ссылка на `/outside`, а клиент вызывает `session/new` с `cwd: "/w/link"`
- **THEN** ответ — `-32602` с `data.codelab.reason: "cwdOutsideWorkspaceRoots"`, сессия не создана

#### Scenario: Ошибка realpath при заданных корнях
- **WHEN** `PathResolver` окружения возвращает ошибку для `cwd: "/w/proj"`, а `stat` того же пути успешен
- **THEN** ответ — `-32602`, сессия не создана

#### Scenario: Заголовок журнала вне корня, запрос внутри
- **WHEN** журнал содержит сессию `s1`, созданную с `cwd: "/old"`, а клиент вызывает `session/load` с `sessionId: "s1"` и существующим `cwd: "/w/proj"` на сервере с корнем `/w`
- **THEN** ответ — `-32602` с `data.codelab.reason: "cwdOutsideWorkspaceRoots"`, реплея нет, сессия не открыта, лог содержит `acp.session.cwd_rejected` с `reason: "journal_outside_workspace_roots"`

#### Scenario: Нарушение проводки
- **WHEN** сервер создаётся с `workspaceRoots` без `localEnv`, с `localEnv`, окружение которого не реализует `PathResolver`, или с пустым списком корней
- **THEN** конструктор бросает `HostWiringException`

### Requirement: Сессия управляется соединением-владельцем
Владелец сессии — соединение, которое создало её `session/new` или последним загрузило `session/load` (design.md change `add-agent-remote-exec`, D4; дефект REV-35). Запросы `session/prompt`, `session/set_mode`, `session/set_config_option` и `_codelab/session/usage/ledger` к сессии, которая открыта в процессе, но принадлежит другому соединению (живому или отсоединённому), SHALL получать `-32002` `Session not found: <id>` с `data.codelab.reason: "sessionNotOwned"` и НЕ SHALL менять сессию. Уведомление `session/cancel` (и терпимый запрос `session/cancel`) от соединения, которое не владеет сессией, НЕ SHALL отменять её ход.

Каждый такой отказ SHALL писать событие `acp.session.not_owned` уровня warning с полями `session_id` и `method`; `method` обрезается до 64 символов по рунам.

Владелец SHALL проверяться синхронно при приёме запроса, до первого `await` обработчика. Запрос, принятый от владельца, доводится до конца, даже если за время его `await` сессию загрузило другое соединение: решение — по владельцу на момент приёма. Ответ уходит соединению, приславшему запрос. Уведомления о смене (`current_mode_update`, `config_option_update`) уходят текущему владельцу сессии.

`session/load` и `session/list` правилом не ограничиваются: загрузка передаёт владение (правила «session/load и реплей» и `sessionBusy` не меняются). Если `session/load` забирает сессию у другого соединения, сервер SHALL писать событие `acp.session.owner_changed` уровня warning с полем `session_id`.

#### Scenario: Промпт в чужую сессию
- **WHEN** соединение A по WebSocket создаёт сессию `s1`, а соединение B того же сервера присылает `session/prompt` с `sessionId: s1`
- **THEN** B получает `-32002` с `data.codelab.reason: "sessionNotOwned"`, ход в `s1` не начинается, A не получает ни `session/update`, ни `session/request_permission`

#### Scenario: Отмена из чужого соединения
- **WHEN** в сессии соединения A идёт ход, а соединение B присылает уведомление `session/cancel` с её id
- **THEN** ход продолжается и завершается своим `stopReason`, лог содержит `acp.session.not_owned` с `method: "session/cancel"`

#### Scenario: Загрузка передаёт владение
- **WHEN** соединение B загружает простаивающую сессию соединения A через `session/load`, затем A присылает `session/set_mode`
- **THEN** B получает реплей и управляет сессией, лог содержит `acp.session.owner_changed`, а A получает `-32002` с `data.codelab.reason: "sessionNotOwned"`

#### Scenario: Загрузка во время смены режима
- **WHEN** A присылает `session/set_mode`, и пока смена применяется, B загружает ту же сессию
- **THEN** A получает ответ `{}`, режим сессии — режим из запроса A, `current_mode_update` получает B; следующий запрос A к сессии получает `sessionNotOwned`

#### Scenario: Одно соединение не замечает правила
- **WHEN** клиент по stdio создаёт сессию и шлёт `session/prompt`, `session/set_mode` и `session/cancel`
- **THEN** все запросы обрабатываются, как раньше

### Requirement: Сторона исполнения сессии в журнале
При успешном открытии сессии через `session/new` или `session/load` с созданием моста сервер SHALL писать ровно одно событие `acp.session.execution` уровня info (design.md, D10). При повторной привязке открытой сессии (`reattach`) событие НЕ SHALL повторяться. Поля:
- `session_id` — идентификатор открытой сессии;
- `exec` — сторона исполнения команд. Значение `client` при отсутствии `localEnv` и при перенаправлении команд через `ClientShellOverlayEnv`, иначе `local`;
- `listing` — `local` при наличии `localEnv` или `localListing`, иначе `none`;
- `reason` SHALL присутствовать только при выборе локального исполнения по правилам 1–3 требования «Shell через клиента при локальных файлах» (`sandbox_required`, `host_shell_unsupported`, `client_no_terminal` соответственно).

Команды, пути и аргументы в запись НЕ SHALL попадать.

#### Scenario: Ветка хоста
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: false`, и клиент создаёт сессию
- **THEN** лог содержит `acp.session.execution` с `session_id` этой сессии, `exec: "local"` и `listing: "local"`

#### Scenario: Ветка клиента без листинга
- **WHEN** сервер создан без `localEnv` и без `localListing`, и клиент создаёт сессию
- **THEN** лог содержит `acp.session.execution` с `exec: "client"` и `listing: "none"`

#### Scenario: Локальный листинг при командах клиента
- **WHEN** сервер создан с `localListing` без `localEnv`, и клиент создаёт сессию
- **THEN** запись содержит `exec: "client"`, `listing: "local"` без `reason`

#### Scenario: Терминал клиента при локальных файлах
- **WHEN** сервер с `localEnv` и `shellThroughClient: true` выбирает `ClientShellOverlayEnv` по правилу 4
- **THEN** единственная запись содержит `exec: "client"`, `listing: "local"` без `reason`

#### Scenario: Загрузка и повторная привязка
- **WHEN** первое соединение загружает сессию из журнала с созданием моста, затем второе загружает ту же открытую сессию
- **THEN** для этой сессии есть ровно одна запись `acp.session.execution`, созданная при первой загрузке

## MODIFIED Requirements

### Requirement: Shell через клиента при локальных файлах
`AcpServerConfig` SHALL иметь поле `shellThroughClient` (по умолчанию `false`; design.md change `show-embedded-exec-output`, D2). Если оно `true` без `localEnv`, создание сервера SHALL давать `HostWiringException`.

`AcpServerConfig` SHALL иметь необязательную функцию `requireLocalShell(cwd)` (design.md change `show-embedded-exec-output`, D12).

При `session/new` и `session/load` сессии, не открытой в сервере, с `localEnv` и `shellThroughClient: true` env сессии SHALL выбираться по правилам ниже, по порядку; первое сработавшее решает (D2, D13):
1. `requireLocalShell` задана и для пути ядра `cwd` возвращает `true` → `localEnv(cwd)`, `reason: "sandbox_required"`;
2. стиль путей хоста — Windows (`AcpServerConfig.hostPaths.isWindows`) → `localEnv(cwd)`, `reason: "host_shell_unsupported"`;
3. соединение не объявило `clientCapabilities.terminal: true` → `localEnv(cwd)`, `reason: "client_no_terminal"`;
4. иначе файлы, листинг, `realpath` и бинарные файлы SHALL исполняться через `localEnv(cwd)`, а `exec` и фоновый запуск — через `terminal/*` этого соединения: тем же env клиента с фоновой возможностью, что без `localEnv` (design.md change `add-background-jobs`, D15.1). Запросы `fs/*` при этом НЕ SHALL отправляться.

Решение SHALL приниматься при открытии сессии в сервере и НЕ SHALL меняться у открытой сессии.

При правиле 4 сервер SHALL сообщать ядру, что команды сессии исполняются не на машине агента (`SessionHostPorts.execOnHost: false`): `exec` с `cwd` в каталоге загруженного навыка вне рабочей папки SHALL отклоняться инструментом `exec` до env и без `terminal/create` (capability `agent-skills`, «Сопутствующие файлы и скрипты навыка»; design.md change `add-agent-skills`, Q23). При правилах 1–3 — `execOnHost: true`, как без поля.

Сервер SHALL записывать выбор по требованию «Сторона исполнения сессии в журнале». При `shellThroughClient: true` правила 1–3 дают `exec: "local"` с соответствующим `reason`, правило 4 даёт `exec: "client"` без `reason`. Во всех четырёх случаях `listing: "local"`. Новых методов, полей и состояний ACP поле НЕ SHALL добавлять; ответ `initialize` не меняется.

#### Scenario: Файлы локально, команда через клиента
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: true`, клиент объявил `fs.readTextFile` и `terminal`, а сценарий модели в режиме `bypass` зовёт `read` и `exec`
- **THEN** клиент не получает `fs/*` и получает `terminal/create` для `exec`; лог `acp.session.execution` с `exec: "client"`

#### Scenario: Фоновый режим включается env клиента
- **WHEN** тот же сервер открывает сессию с `jobs.enabled: true`
- **THEN** схема `exec` сессии содержит `run_in_background`, фоновая задача получает `kind: terminal`, итоговый кадр вызова несёт блок терминала первым

#### Scenario: Поле без localEnv
- **WHEN** хост создаёт сервер с `shellThroughClient: true` без `localEnv`
- **THEN** создание завершается `HostWiringException`

#### Scenario: Клиент без терминала
- **WHEN** сервер с `localEnv` и `shellThroughClient: true`, а клиент не объявил `terminal`, и модель зовёт `exec`
- **THEN** команда исполняется через `localEnv`, запросов `terminal/*` нет, лог `acp.session.execution` с `exec: "local"`, `reason: "client_no_terminal"`

#### Scenario: Обязательная песочница — локальное исполнение
- **WHEN** сервер создан с `localEnv`, `shellThroughClient: true` и `requireLocalShell`, возвращающей `true` для `cwd` сессии, клиент объявил `terminal`, а модель зовёт `exec`
- **THEN** команда исполняется через `localEnv`, запросов `terminal/*` нет, лог `acp.session.execution` с `exec: "local"`, `reason: "sandbox_required"`

#### Scenario: Песочница не обязательна
- **WHEN** тот же сервер, но `requireLocalShell` возвращает `false` (или не задана)
- **THEN** `exec` идёт через `terminal/create`, лог `acp.session.execution` с `exec: "client"`

#### Scenario: Хост Windows — локально
- **WHEN** сервер создан с `localEnv`, `shellThroughClient: true` и `hostPaths: HostPaths.windows`, клиент объявил `terminal`, `requireLocalShell` не задана, а модель зовёт `exec`
- **THEN** команда исполняется через `localEnv`, запросов `terminal/*` нет, лог `acp.session.execution` с `exec: "local"`, `reason: "host_shell_unsupported"`

#### Scenario: Каталог навыка при исполнении через клиента
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: true`, клиент объявил `terminal`, в сессии загружен навык с каталогом вне `cwd`, а модель зовёт `exec` с `cwd` в каталоге навыка
- **THEN** вызов завершается ошибкой инструмента с подсказкой запустить скрипт по абсолютному пути из рабочей папки, запроса `terminal/create` нет

#### Scenario: Локальное исполнение без перенаправления shell
- **WHEN** сервер создан с `localEnv` и `shellThroughClient: false`, и клиент создаёт сессию
- **THEN** env сессии — `localEnv(cwd)`; лог содержит ровно одну запись `acp.session.execution` с `exec: "local"`, `listing: "local"` без поля `reason`

### Requirement: session/list
`session/list` SHALL отдавать страницу `AgentRuntime.listSessions` (50 элементов): `sessionId`, `cwd`, `title`, `updatedAt` и `nextCursor`, если остались элементы. `cwd` не абсолютный или неразбираемый `cursor` → `-32602`; нет совпадений — пустой `sessions` без `nextCursor` (§13.5).

Если у сервера заданы `workspaceRoots` (requirement «Корни рабочих папок сервера»), из страницы SHALL исключаться сессии, чей `cwd` лексически не лежит внутри ни одного корня (ни в форме `path`, ни в форме `resolved`). Файловая система при этом не трогается. `nextCursor` SHALL оставаться курсором хранилища, поэтому страница МОЖЕТ быть короче 50 элементов и даже пустой при непустом `nextCursor` (design.md change `add-agent-remote-exec`, D2).

#### Scenario: Фильтр по папке
- **WHEN** в хранилище сессии двух папок, а клиент запрашивает `session/list` с `cwd` одной из них
- **THEN** ответ содержит только её сессии, новые первыми

#### Scenario: Сессии вне корней не видны
- **WHEN** у сервера корень `/w`, а в хранилище есть сессии с `cwd` `/w/a` и `/old`
- **THEN** `session/list` без `cwd` возвращает только сессию `/w/a`; ни `cwd`, ни `title` сессии `/old` в ответе нет

### Requirement: session/prompt, проекция и итог хода
`session/prompt` SHALL запускать ход в фоне (§13.7): неизвестная сессия → `-32002`; сессия другого соединения → `-32002` с `data.codelab.reason: "sessionNotOwned"` (requirement «Сессия управляется соединением-владельцем»); пустой `prompt` или блок `audio` → `-32602`; идущий ход → `-32602` с `data.codelab.reason: "turnActive"` и логом `acp.prompt.rejected`. Контент — по §13.4 (`resource` с `text` — текстовый блок с путём, `resource` с `blob` и `resource_link` — текстовые пометки).

События ядра SHALL проецироваться по таблице §13.7 исчерпывающим `switch` без `default` (ACP-6). Статусы вызова: `tool_call` уходит со `status: pending`, `in_progress` — из хука `markInProgress` после проверки разрешений, итог — `completed` или `failed`; `cancelled` и `rejected` — `failed` с `_meta.codelab.outcome` (ACP-1).

Итог хода SHALL отображаться по §13.8: `completed` → `end_turn`; бюджет → `max_turn_requests` с `_meta.codelab.budgetExceeded`; `maxTokens` → `max_tokens`; `refused` → `refusal`; `cancelled` → `cancelled`; `failed` → JSON-RPC `-32603` с `data.codelab` (`errorClass`, `message`, `retryable`). Сбой хода НЕ SHALL отображаться в `end_turn` (ACP-7).

#### Scenario: Каждое событие спроецировано
- **WHEN** тест перечисляет все подтипы `AgentEvent`
- **THEN** для каждого есть строка проекции или пометка «не передаётся»

#### Scenario: Ошибка провайдера
- **WHEN** провайдер отвечает ошибкой аутентификации
- **THEN** ответ на `session/prompt` — `-32603` с `data.codelab.errorClass: "auth"`, как в фикстуре `acp/prompt-failed-provider-auth`

#### Scenario: Отклонённый вызов
- **WHEN** пользователь отклоняет `edit`
- **THEN** `tool_call_update` уходит со `status: failed` и `_meta.codelab.outcome: "rejected"`, ход продолжается

### Requirement: session/cancel
`session/cancel` от соединения-владельца сессии SHALL отменять токен хода; ожидающие `session/request_permission` этой сессии завершаются `cancelled` (отказ), `fs/*` — ошибкой `aborted`, `terminal/wait_for_exit` — `terminal/kill`, `terminal/output`, `terminal/release`. Ответ на `session/prompt` SHALL быть `stopReason: cancelled`, даже если отмена вызвала ошибки провайдера или инструментов (ACP-5). Отмена без хода SHALL логироваться `acp.cancel.no_turn` и ничего не отправлять. `session/cancel` от соединения, которое не владеет сессией, НЕ SHALL отменять ход и SHALL логироваться `acp.session.not_owned` (requirement «Сессия управляется соединением-владельцем»).

#### Scenario: Отмена посреди команды
- **WHEN** клиент отменяет ход, пока `exec` ждёт `terminal/wait_for_exit`
- **THEN** агент отправляет `terminal/kill`, `terminal/output`, `terminal/release`, затем `tool_call_update` `failed` с `outcome: "cancelled"` и ответ `stopReason: cancelled`

#### Scenario: Отмена /mode после применения
- **WHEN** сессия в режиме `standard`, приходит `session/prompt` с `/mode plan`, и `session/cancel` приходит после того, как запись `mode_change` дописана
- **THEN** кадры идут в порядке: `current_mode_update` с `plan`, `config_option_update`, `agent_message_chunk` с `Mode: plan.`, затем ответ на `session/prompt` со `stopReason: cancelled` (ACP-5, `05-Prompt Turn.md` «Cancellation»: уведомления — до ответа); после ответа кадров этого хода нет; режим сессии — `plan` (design.md change `add-agent-builtin-slash-commands`, D14)

#### Scenario: Отмена /mode до применения
- **WHEN** `session/cancel` для хода `/mode plan` приходит до применения смены
- **THEN** ни `current_mode_update`, ни `config_option_update`, ни `agent_message_chunk` нет, ответ — `stopReason: cancelled`, режим — `standard`

### Requirement: Режимы и опции сессии
`configOptions` SHALL идти в порядке `mode`, `model`, `effort`, `agent` (§13.6): `mode` — пять режимов `ModeId`; `model` — модели каталога ядра в формате `provider/model`; `effort` (`low`, `medium`, `high`, категория `thought_level`) — только если у текущей модели `supportsReasoning` (ACP-10); `agent` — только если у сессии есть хотя бы одно определение агента: вариант `default` (имя `Default`), затем `AgentSession.agents` по имени с `description` определения, `currentValue` — `AgentSession.agent`, без поля `category` (зарезервированные категории ACP — только `mode`, `model`, `thought_level`; design.md change `add-agent-project-files`, D12). Устаревшие синонимы режимов (`architect`, `debug`, `acceptEdits`, `code`) SHALL приниматься на входе и не отправляться наружу.

`session/set_config_option` SHALL: неизвестная сессия → `-32002`; сессия другого соединения → `-32002` с `data.codelab.reason: "sessionNotOwned"` (requirement «Сессия управляется соединением-владельцем»); неизвестный `configId` или значение вне `options` → `-32602`; `mode` → `AgentSession.setMode` и `current_mode_update`; `model` → `AgentSession.setModel`; `effort` → `AgentSession.setEffort`; `agent` → `AgentSession.setAgent`, и если режим сессии изменился — `current_mode_update` до ответа. Ответ — полный список опций, в том числе изменённые `mode` и `model`; `config_option_update` в ответ на запрос клиента НЕ SHALL дублироваться (ACP-11). Смена модели через `agent` (выбор агента или возврат к `default`) SHALL ставить ту же заметку §2.12.3, что `configId: "model"`: переход на модель без `supportsReasoning` — заметка первым `agent_message_chunk` следующего хода, переход на модель с рассуждением — заметка снимается.

`session/set_config_option` и `session/set_mode` одной сессии SHALL обрабатываться мостом строго по очереди в порядке прихода (design.md change `add-agent-project-files`, D12). Эхо `ModeChanged` SHALL относиться к запросу, чья смена его породила: оно проецируется только в `current_mode_update`, ответ на этот запрос уходит после него. На каждый запрос SHALL уходить ровно один ответ со снимком опций после своей смены; итоговое состояние сессии — результат последнего запроса. Ошибка одного запроса НЕ SHALL останавливать очередь.

`session/set_mode` SHALL обрабатываться той же функцией, что `configId: "mode"`: ответ `{}`, затем `current_mode_update`; сессия другого соединения → `-32002` с `data.codelab.reason: "sessionNotOwned"`.

#### Scenario: Смена режима опцией
- **WHEN** клиент присылает `session/set_config_option` с `configId: "mode"` и `value: "plan"`
- **THEN** сначала уходит `current_mode_update` с `plan`, затем ответ с полным списком опций

#### Scenario: Опция effort у модели без рассуждения
- **WHEN** модель сессии сменена на модель без `supportsReasoning`, а клиент присылает `session/set_config_option` с `configId: "effort"`
- **THEN** ответ — `-32602`, а в списке опций `effort` нет до смены обратно

#### Scenario: Выбор агента опцией
- **WHEN** у доверенного проекта есть `.codelab/agents/reviewer.md` с `mode: plan` и моделью каталога, а клиент присылает `session/set_config_option` с `configId: "agent"` и `value: "reviewer"`
- **THEN** сначала уходит `current_mode_update` с `plan`, затем ответ с согласованными `agent: reviewer`, `model` из файла и `mode: plan`; `config_option_update` не отправляется (фикстура `acp/set-config-option-agent`, R-15)

#### Scenario: Параллельные выбор агента и set_mode
- **WHEN** режим конфигурации `standard`, у доверенного проекта есть `reviewer.md` с `mode: plan`, а клиент без ожидания ответов присылает `session/set_config_option` с `configId: "agent"`, `value: "reviewer"` и сразу `session/set_mode` с `modeId: "bypass"`
- **THEN** кадры идут в порядке: `current_mode_update` с `plan`, ответ на первый запрос с `agent: reviewer` и `mode: plan`, `current_mode_update` с `bypass`, ответ `{}` на второй; `config_option_update` не отправляется ни разу; ход следующего `session/prompt` идёт в режиме `bypass` с профилем `reviewer`

#### Scenario: Смена модели агентом и заметка effort
- **WHEN** модель сессии поддерживает рассуждение, а клиент выбирает опцией `agent` определение, чья `model` без `supportsReasoning`, затем присылает `session/prompt`
- **THEN** ответ на `set_config_option` не содержит опции `effort`, а первый `agent_message_chunk` хода — заметка `Reasoning effort is not supported by <provider/model>; …`, как при смене опцией `model`

#### Scenario: Без определений опции нет
- **WHEN** у сессии нет ни одного определения агента
- **THEN** `configOptions` — `mode`, `model` и, при рассуждении, `effort`, как в фикстуре `acp/session-new-modes-config`

### Requirement: Запрос `_codelab/session/usage/ledger`
Сервер SHALL принимать запрос JSON-RPC `_codelab/session/usage/ledger` (клиент → агент, с `id`) с параметрами `sessionId` (строка) и необязательным `rebuild` (логическое, по умолчанию `false`); неизвестные поля параметров SHALL игнорироваться (design.md change `add-usage-ledger`, D6). Расширение SHALL соблюдать раздел «Custom Requests» `15-Extensibility.md`: имя с `_`, ответ с тем же `id`, поддержка объявлена ключом `usageLedger` блока `initialize`.

Сессия ищется среди открытых в сервере тем же способом, что у `session/prompt`; незнакомый `sessionId` SHALL давать `-32002` «Session not found»; сессия другого соединения — `-32002` с `data.codelab.reason: "sessionNotOwned"` (requirement «Сессия управляется соединением-владельцем»); неверные типы параметров — `-32602`. Путь к файлам журнала из параметров НЕ SHALL строиться.

Ответ SHALL строиться из отчёта журнала usage ядра (capability `agent-sessions`, «Журнал usage сессии»): без `rebuild` — свежий `usage.json` или пересчёт, если файла нет, он битый или устарел; с `rebuild` — пересчёт всегда. Результат SHALL иметь поля:
- `sessionId`; `seq` — последний `seq`, потраченный на снимки `_codelab/session/usage` этой сессии сервера к моменту построения, `0` — снимков не было;
- `ledger` — `status` (`upToDate`, `rebuilt`, `inMemory`, `notSaved`), `reason` только при `rebuilt` (`missing`, `invalid`, `stale`, `explicit`; у остальных статусов поля нет), `records`;
- `total` — агрегат формы D2 change `add-usage-extension` (`turns`, `steps`, `tokens`, `cost`, `partial`) по всем записям журнала: шаги, субагенты и суммаризатор;
- `turns` — ходы с шагами по пути до активного листа: `index` (с 1), `title` (если есть), `total` (агрегат хода с шагами и субагентами хода), `steps` (каждый — `index` с 0 в ходе, `model` в виде `<provider>/<id>`, `tokens`, `cost`, `partial`, `toolCallIds` — всегда, у шага без вызовов инструментов пустой список `[]`), `subagents` (`runs` и агрегат без `steps`; только при ненулевом `runs`), `running: true` у последнего хода, если ход сессии идёт;
- `models` — `model`, `steps` и агрегат шагов этой модели, в лексикографическом порядке `model`;
- `subagents` и `summaries` — `runs` или `count` с агрегатом, только при ненулевом счётчике;
- `currency: "USD"`, если в результате есть хоть одно `cost`.

Деньги, причины и их порядок SHALL следовать правилам уведомления `_codelab/session/usage` (D2, D6, D9 change `add-usage-extension`): микродоллары десятичной строкой; `cost` шага — при цене модели шага в каталоге сессии, стоимость хода — округлённая сумма usage его шагов и детей, сессии — сумма ходов и суммаризатора; `noUsage` — по записи журнала; `noPrice` — по каталогу моделей сессии в момент ответа; у суммаризатора — по `details.summaryModel`, у субагентов — эвристика «ненулевые токены при нулевой стоимости» (design.md change `add-usage-ledger`, D2, Q4). Ответ НЕ SHALL нести текстов сообщений, аргументов инструментов и секретов, кроме подписи хода `title` (не более 64 рун слов пользователя).

Запрос SHALL обслуживаться и во время хода; `session/cancel` его не отменяет. Сбой записи `usage.json` ошибкой запроса НЕ SHALL быть (статус `notSaved`); исключение свёртки SHALL давать `-32603` с `data.codelab.reason: "usageLedgerFailed"` и warning в лог. Каждый ответ SHALL давать debug-запись `acp.usage.ledger {session_id, rebuild, status, turns, steps, duration_ms}` без токенов, денег и подписей.

#### Scenario: Журнал после хода
- **WHEN** клиент объявил `usage`, ход сделал два шага с ценами, первый — с вызовом `read` (`toolCallId` `call_1`), и после ответа клиент шлёт `_codelab/session/usage/ledger`
- **THEN** результат совпадает с фикстурой `acp/usage-ledger-request`: `seq` равен `seq` снимка `turn`, `total.turns: 1`, `total.steps: 2`, `total` равен `session` последнего снимка по токенам и стоимости, у хода `title` — начало промпта, у первого шага `toolCallIds: ["call_1"]`, одна строка `models`

#### Scenario: Пересчёт по требованию
- **WHEN** клиент шлёт запрос с `rebuild: true`
- **THEN** `ledger.status` — `rebuilt`, `ledger.reason` — `explicit`, итоги те же, что без `rebuild` (фикстура `acp/usage-ledger-rebuild`)

#### Scenario: Незнакомая сессия
- **WHEN** `sessionId` не открыт в сервере
- **THEN** ответ — `-32002`, файлы не читаются и не пишутся

#### Scenario: Журнал чужой сессии
- **WHEN** `sessionId` открыт в сервере другим соединением
- **THEN** ответ — `-32002` с `data.codelab.reason: "sessionNotOwned"`, файлы не читаются и не пишутся

#### Scenario: Запрос во время хода
- **WHEN** запрос приходит, пока ход сессии идёт, и в журнале уже есть первый шаг хода
- **THEN** ответ приходит без ожидания конца хода, у последнего хода `running: true`, ход продолжается без изменений

#### Scenario: Модель без цен в истории
- **WHEN** в журнале есть шаги модели, которой в каталоге сессии нет цен
- **THEN** у этих шагов нет `cost`, `partial` — `["noPrice"]`; у хода, модели и `total` — `noPrice`; ноль за цену не выдаётся

#### Scenario: Сбой записи файла
- **WHEN** хранилище не может записать `usage.json`
- **THEN** ответ успешный, `ledger.status: "notSaved"`, в логе warning `usage.ledger.write_failed`

#### Scenario: Стандартные типы без новых полей (usageLedger)
- **WHEN** клиент запрашивает журнал
- **THEN** ни один стандартный тип ACP не получает новых полей; журнал приходит только в результате `_codelab/session/usage/ledger`

### Requirement: Расширения _codelab/session/rename, _codelab/session/archive и _codelab/session/delete

ACP-сервер агента SHALL объявлять расширение `agentCapabilities._meta.codelab.sessionActions: {"version": 1}` в ответе `initialize`, только если **оба** условия выполнены: клиент объявил `clientCapabilities._meta.codelab.sessionActions` с `version`, равным целому JSON-числу `1` (правило согласования D9 change `add-subagents-and-tasks`: не `1.0`, не `"1"`, не другое число), **и** у агента включён `sessionPersistence`. by-id методы пишут в журнал / удаляют его, а сайдбар, который их вызывает, существует только при `session/list`/`loadSession`, то есть при `sessionPersistence`; поэтому без персистентности `sessionActions` NOT SHALL объявляться (как не объявляются `loadSession` и `sessionCapabilities.list`), и `_codelab/session/*` SHALL давать `-32601` (design.md D3, D17). Одно согласование покрывает все три by-id метода. Расширения следуют правилам ACP `15-Extensibility.md`: методы начинаются с `_`, никаких полей вне `_meta` в типах протокола не добавляется, новых кодов ошибок не вводится.

При заданных `workspaceRoots` сервер SHALL сохранять согласование `sessionActions`. Перед каждым действием он SHALL проверять `cwd` запроса по правилам `session/new` без путей в тексте ошибки и передавать ядру `admitJournalCwd` для проверки исходной папки журнала по правилам `session/load` (требование «Корни рабочих папок сервера»). Это относится и к открытым сессиям. Выход за корни в любой проверке SHALL давать `-32602` с `data.codelab.reason: "cwdOutsideWorkspaceRoots"` и предупреждение `acp.session.cwd_rejected` с причиной соответствующей проверки. Отказ НЕ SHALL менять журнал, закрывать сессию или отправлять обновления. При отсутствии корней остаётся проверка абсолютности `cwd`.

Все три метода работают над сессией по `sessionId` **без её загрузки** (design.md change `add-session-management-actions`, D14), поэтому пригодны для действий из сайдбара над любой, в том числе фоновой, сессией:

- `_codelab/session/rename` с параметрами `{sessionId, cwd, title}` — вызывает `AgentRuntime.renameSession`, в ответ — пустой результат. Пустой/пробельный `title` → `-32602`. Переименование не поднимает prompt turn и допустимо во время идущего хода;
- `_codelab/session/archive` с параметрами `{sessionId, cwd, archived}` — вызывает `AgentRuntime.archiveSession`, в ответ — пустой результат. Признак архива хранится как состояние сессии на агенте (agent-sessions «Признак архива сессии»). Сервер SHALL нести `archived` в `_meta.codelab` каждого элемента `session/list` и в `session_info_update` **только если расширение `sessionActions` согласовано** на соединении; для клиента без согласования ответ `session/list` SHALL оставаться прежним (никакого `_meta.codelab.archived`), чтобы стороннему клиенту ничего нового не появлялось (`15-Extensibility.md`). Архивирование не поднимает prompt turn и допустимо во время идущего хода;

Кадры `session_info_update` для заголовка и для архива — **раздельны** (design.md D20): смена заголовка (`SessionTitleChanged`, в том числе от `_codelab/session/rename` и `/rename`) проецируется в `session_info_update` **только с** `title`/`updatedAt`, **без** ключа `_meta.codelab.archived`; смена архива (`SessionArchivedChanged`) — в `session_info_update` **без** `title`, **с** `_meta.codelab.archived`. Поэтому клиент, трактующий отсутствие ключа `archived` в дельта-кадре как «без изменений», при переименовании архив не сбрасывает (acp-protocol-client). Реплей `session/load` шлёт title-only `session_info_update` без `archived`; актуальный признак архива клиент получает из `session/list`;
- `_codelab/session/delete` с параметрами `{sessionId, cwd}` — вызывает `AgentRuntime.deleteSession`, в ответ — пустой результат. Удаление сессии по валидному `sessionId`, которой в хранилище нет, SHALL завершаться **пустым результатом (успехом)**, а не ошибкой: порт `SessionStore.delete` идемпотентен (agent-sessions «Удаление журнала сессии»), поэтому повторное удаление и гонка «другой клиент удалил раньше» безопасны.

Встроенная команда `/rename` (agent-slash-commands «Команда /rename») остаётся как внутрисессионный ярлык к той же операции над текущей сессией и объявляется через `available_commands_update`; для действий из сайдбара используется расширение `_codelab/session/rename`, а не команда (команда требует загруженной сессии и слота хода).

Ошибки проецируются существующими кодами JSON-RPC, причину уточняет `data.codelab.reason`, как у остальных ошибок сервера. Код зависит от типа отказа ядра (стык «валидный ULID, но сессии нет», design.md D5 «Коды ошибок»):

- `sessionId` не ULID (`InvalidSessionId`) или `cwd` не абсолютный (`InvalidSessionCwd`) → `-32602`; пустой/пробельный `title` (`EmptySessionTitle`) → `-32602`;
- `rename`/`archive` над несуществующей сессией (валидный ULID, в хранилище нет) → `SessionNotFound` → `-32002` (эти методы открывают журнал; неизвестная сессия — `-32002` по общей конвенции сервера, как `session/load`);
- `delete` занятой сессии → `SessionBusy` → `-32602` с `data.codelab.reason: "sessionBusy"`;
- отказ хранилища → `-32603`.

Сообщение ошибки — одна строка без заголовков, путей и значений секретов. Если расширение не согласовано (клиент не объявил `sessionActions` или у агента нет `sessionPersistence`), все три метода SHALL давать `-32601` (method not found).

Методы НЕ SHALL менять базовый ответ `initialize` (кроме блока `_meta.codelab.sessionActions`) и НЕ SHALL добавлять методов, полей или состояний базового ACP.

#### Scenario: Переименование через расширение без загрузки

- **WHEN** клиент, объявивший `sessionActions: {"version": 1}`, вызывает `_codelab/session/rename` с `title` «Release prep» для существующей не загруженной сессии
- **THEN** агент дописывает `session_info` с `source: "user"` в журнал этой сессии без её загрузки, отвечает пустым результатом, и последующий `session/list` с тем же `cwd` отдаёт «Release prep»

#### Scenario: Удаление через расширение

- **WHEN** клиент, объявивший `sessionActions: {"version": 1}`, вызывает `_codelab/session/delete` для существующей не занятой сессии
- **THEN** агент удаляет журнал и сопутствующие файлы, отвечает пустым результатом, и `session/load` этой сессии затем даёт `-32002`

#### Scenario: Архивирование через расширение и выдача в списке

- **WHEN** клиент, объявивший `sessionActions: {"version": 1}`, вызывает `_codelab/session/archive` с `archived: true` для существующей не загруженной сессии
- **THEN** агент дописывает `custom codelab.archived` с `archived: true` без загрузки сессии, отвечает пустым результатом, и последующий `session/list` с тем же `cwd` несёт `archived: true` в `_meta.codelab` этого элемента

#### Scenario: Переименование не несёт archived в session_info_update

- **WHEN** открытая сессия архивирована, и клиент вызывает `_codelab/session/rename` (или сессия получает `/rename`)
- **THEN** агент шлёт `session_info_update` с новым `title` и `updatedAt`, но **без** ключа `_meta.codelab.archived`, и признак архива сессии не меняется

#### Scenario: session/list без согласования не несёт archived

- **WHEN** клиент, не объявивший `sessionActions`, запрашивает `session/list` для `cwd`, где есть архивная сессия
- **THEN** элементы списка не содержат `_meta.codelab.archived`, ответ побайтово такой же, как до этого change

#### Scenario: Удаление занятой сессии

- **WHEN** клиент вызывает `_codelab/session/delete` для сессии, в которой идёт ход
- **THEN** агент отвечает `-32602` с `data.codelab.reason: "sessionBusy"`, журнал не меняется

#### Scenario: Переименование несуществующей сессии даёт -32002

- **WHEN** клиент, объявивший `sessionActions`, вызывает `_codelab/session/rename` с валидным ULID `sessionId`, которого в хранилище нет
- **THEN** агент отвечает `-32002` (неизвестная сессия), журнал не создаётся

#### Scenario: Повторное удаление безопасно

- **WHEN** клиент вызывает `_codelab/session/delete` для сессии, которая уже удалена (валидный ULID, файлов нет)
- **THEN** агент отвечает пустым результатом (успех), ничего не меняя — удаление идемпотентно

#### Scenario: Расширение не согласовано

- **WHEN** клиент не объявил `sessionActions` и вызывает `_codelab/session/rename`, `_codelab/session/archive` или `_codelab/session/delete`
- **THEN** агент отвечает `-32601`, ответ `initialize` не содержит `_meta.codelab.sessionActions`

#### Scenario: Без персистентности расширение не объявляется

- **WHEN** клиент объявил `sessionActions: {"version": 1}`, но у агента выключен `sessionPersistence`
- **THEN** ответ `initialize` не содержит `_meta.codelab.sessionActions`, а вызовы `_codelab/session/*` дают `-32601`

#### Scenario: Подмена папки запроса не разрешает действия над чужим журналом

- **WHEN** при согласованном `sessionActions` с корнем `/w` клиент передаёт существующий `cwd` внутри `/w` и id журнала из `/old` при переименовании, установке или снятии архива либо удалении
- **THEN** каждый вызов даёт `-32602` с `cwdOutsideWorkspaceRoots`, журнал не изменён, предупреждение содержит `journal_outside_workspace_roots`

#### Scenario: Действия с разрешённым журналом

- **WHEN** клиент согласовал `sessionActions`, папки запроса и журнала находятся внутри разрешённого корня
- **THEN** переименование, архивирование и удаление простаивающей сессии доступны без её загрузки с теми же результатами, что и без корней
