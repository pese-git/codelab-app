## MODIFIED Requirements

### Requirement: session/prompt, проекция и итог хода
`session/prompt` SHALL запускать ход в фоне (§13.7): неизвестная сессия → `-32002`; сессия другого соединения → `-32002` с `data.codelab.reason: "sessionNotOwned"` (requirement «Сессия управляется соединением-владельцем»); пустой `prompt` или блок `audio` → `-32602`; идущий ход → `-32602` с `data.codelab.reason: "turnActive"` и логом `acp.prompt.rejected`. Контент — по §13.4 (`resource` с `text` — текстовый блок с путём, `resource` с `blob` и `resource_link` — текстовые пометки).

События ядра SHALL проецироваться по таблице §13.7 исчерпывающим `switch` без `default` (ACP-6). Статусы вызова: `tool_call` уходит со `status: pending`, `in_progress` — из хука `markInProgress` после проверки разрешений, итог — `completed` или `failed`; `cancelled` и `rejected` — `failed` с `_meta.codelab.outcome` (ACP-1).

Итог хода SHALL отображаться по §13.8: `completed` → `end_turn`; бюджет → `max_turn_requests` с `_meta.codelab.budgetExceeded`; `maxTokens` → `max_tokens`; `refused` → `refusal`; `cancelled` → `cancelled`; `failed` → JSON-RPC `-32603` с `data.codelab` (`errorClass`, `message`, `retryable`). Сбой хода НЕ SHALL отображаться в `end_turn` (ACP-7).

Если сессию закрыли или удалили до начала хода, пока ядро ждало фоновую работу, ответ SHALL быть `-32002`, а лог — `acp.prompt.rejected` уровня `info` с `reason: "sessionClosed"`; если запрос уже отменён (`session/cancel`, остановка сервера, истечение `detachGrace`), ответ — `cancelled` (design.md change `cancel-prompt-waiting-for-compaction`, D4). Исключение `AgentSession.prompt()` после начала хода и его возврат без `TurnEnded` SHALL логироваться `acp.turn.failed`, даже если ответ — `cancelled`.

#### Scenario: Каждое событие спроецировано
- **WHEN** тест перечисляет все подтипы `AgentEvent`
- **THEN** для каждого есть строка проекции или пометка «не передаётся»

#### Scenario: Ошибка провайдера
- **WHEN** провайдер отвечает ошибкой аутентификации
- **THEN** ответ на `session/prompt` — `-32603` с `data.codelab.errorClass: "auth"`, как в фикстуре `acp/prompt-failed-provider-auth`

#### Scenario: Отклонённый вызов
- **WHEN** пользователь отклоняет `edit`
- **THEN** `tool_call_update` уходит со `status: failed` и `_meta.codelab.outcome: "rejected"`, ход продолжается

#### Scenario: Сессию удалили до начала хода
- **WHEN** `session/prompt` ждёт фоновое сжатие, и сессию удаляют
- **THEN** ответ на `session/prompt` — `-32002`, модель не вызывается, в логе `acp.prompt.rejected` с `reason: "sessionClosed"` и нет `acp.turn.failed` (`session_load_delete_race_test.dart`)

#### Scenario: Сбой хода после отмены
- **WHEN** ход начался, клиент отправил `session/cancel`, и `AgentSession.prompt()` завершился исключением
- **THEN** ответ — `stopReason: cancelled`, в логе есть `acp.turn.failed` (`bridge_turn_failure_test.dart`)

### Requirement: session/cancel
`session/cancel` от соединения-владельца сессии SHALL отменять токен хода; ожидающие `session/request_permission` этой сессии завершаются `cancelled` (отказ), `fs/*` — ошибкой `aborted`, `terminal/wait_for_exit` — `terminal/kill`, `terminal/output`, `terminal/release`. Ответ на `session/prompt` SHALL быть `stopReason: cancelled`, даже если отмена вызвала ошибки провайдера или инструментов (ACP-5). Отмена `session/prompt`, который ждёт фоновое сжатие, SHALL прерывать сжатие, и ответ `cancelled` не ждёт суммаризатора; то же значение ответа — если сессию затем закрыли до начала хода. Отмена без хода SHALL логироваться `acp.cancel.no_turn` и ничего не отправлять. `session/cancel` от соединения, которое не владеет сессией, НЕ SHALL отменять ход и SHALL логироваться `acp.session.not_owned` (requirement «Сессия управляется соединением-владельцем»).

#### Scenario: Отмена посреди команды
- **WHEN** клиент отменяет ход, пока `exec` ждёт `terminal/wait_for_exit`
- **THEN** агент отправляет `terminal/kill`, `terminal/output`, `terminal/release`, затем `tool_call_update` `failed` с `outcome: "cancelled"` и ответ `stopReason: cancelled`

#### Scenario: Отмена /mode после применения
- **WHEN** сессия в режиме `standard`, приходит `session/prompt` с `/mode plan`, и `session/cancel` приходит после того, как запись `mode_change` дописана
- **THEN** кадры идут в порядке: `current_mode_update` с `plan`, `config_option_update`, `agent_message_chunk` с `Mode: plan.`, затем ответ на `session/prompt` со `stopReason: cancelled` (ACP-5, `05-Prompt Turn.md` «Cancellation»: уведомления — до ответа); после ответа кадров этого хода нет; режим сессии — `plan` (design.md change `add-agent-builtin-slash-commands`, D14)

#### Scenario: Отмена /mode до применения
- **WHEN** `session/cancel` для хода `/mode plan` приходит до применения смены
- **THEN** ни `current_mode_update`, ни `config_option_update`, ни `agent_message_chunk` нет, ответ — `stopReason: cancelled`, режим — `standard`

#### Scenario: Отмена во время ожидания сжатия
- **WHEN** `session/prompt` ждёт фоновое сжатие прошлого хода, и клиент отправляет `session/cancel`
- **THEN** ответ — `stopReason: cancelled` без ответа суммаризатора и без запроса к модели; следующий `session/prompt` выполняется (`prompt_cancel_while_compacting_test.dart`)

#### Scenario: Отмена и удаление до начала хода
- **WHEN** `session/prompt` ждёт фоновое сжатие, приходит `session/cancel`, затем сессию удаляют
- **THEN** ответ — `stopReason: cancelled`, а не `-32002` (`session_load_delete_race_test.dart`)
