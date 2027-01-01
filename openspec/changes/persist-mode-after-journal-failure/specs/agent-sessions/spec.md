## ADDED Requirements

### Requirement: Запись смены режима
Смена режима сессии (`setMode`, выбор агента) SHALL писать `mode_change` через очередь записей журнала до публикации `ModeChanged` (design.md change `persist-mode-after-journal-failure`, D1, D2). Запись SHALL выполняться и после сбойного хода, когда писатель пропускает записи хода до следующего `TurnStarted`.

Если запись `mode_change` не удалась, новый режим SHALL действовать, `ModeChanged` SHALL публиковаться, лог SHALL содержать `session.append.failed`, а вызов SHALL завершаться ошибкой. Идущий ход модели этот сбой НЕ SHALL отменять. Команда `/mode` при таком сбое SHALL завершаться как любая команда с исключением: `AgentError` и `TurnEnded(failed)` без сообщения агента, после `ModeChanged`.

#### Scenario: Режим после оборванного хода
- **WHEN** ход завершился `failed` из-за сбоя записи, хранилище снова работает, вызываются `setMode(plan)` и `close()`, а затем `loadSession`
- **THEN** журнал содержит `mode_change plan`, режим загруженной сессии — `plan`

#### Scenario: Сбой записи режима
- **WHEN** хранилище возвращает ошибку на записи `mode_change` при `setMode(plan)`
- **THEN** вызов завершается ошибкой, `session.mode` — `plan`, `ModeChanged` опубликован, в логе есть `session.append.failed`

#### Scenario: Сбой записи режима через ACP
- **WHEN** хранилище возвращает ошибку на записи `mode_change` при `session/set_mode`
- **THEN** клиент получает `current_mode_update` с новым режимом, `config_option_update`, затем ответ с ошибкой

#### Scenario: Сбой записи режима в /mode
- **WHEN** хранилище возвращает ошибку на записи `mode_change` при `/mode plan`
- **THEN** режим — `plan`, `ModeChanged` опубликован, ход завершается `failed` без сообщения агента

## MODIFIED Requirements

### Requirement: Запись журнала из событий
`SessionWriter` SHALL быть первым подписчиком `Agent` сессии и писать журнал по таблице §8.3 (design.md change `add-agent-core-sessions-and-compaction`, D2, D4; change `add-subagents-and-tasks`, D7, D12, D29):

| Событие | Запись | `durable` |
|---|---|---|
| `MessageEnded` (user, assistant) | `message`; у служебных сообщений — `origin` из `MessageStarted.origin` | нет |
| `MessageEnded` (toolResult) | `message` с `outcome`, `diff`, `toolMeta` вызова | да |
| `TaskListChanged` | `task` из `change` (только в журнале корневой сессии); при `change.op == restore` — ничего: состояние выводится из ветки (TSK-1) | нет |
| `SubagentStarted` | `subagent` со `status: running` | да |
| `SubagentFinished` | итоговая `subagent` со `status`, `failure`, `report`, `usage` | да |
| `SubagentProgress`, `SubagentActivity` | ничего | — |
| `ContextCompacted` | `compaction` пишется компактором до события | да |
| `SessionTitleChanged` | `session_info` | нет |
| `TurnEnded` | ничего; сброс последней записи хода | да |

Каждое сообщение транскрипта SHALL быть записано до перехода цикла к следующему действию (SES-8). Результат каждого инструмента SHALL быть записан с `durable` до следующего запроса к модели (SES-9). Итоговая запись `subagent` SHALL быть записана до `ToolCallFinished(agent)` (SUB-10). Индекс снимка в памяти обновляется только после успешной записи.

`mode_change` по событию НЕ SHALL писаться: её пишет смена режима до публикации `ModeChanged` (требование «Запись смены режима»).

Ошибка записи по событию SHALL давать лог `session.append.failed`, `AgentError(cls: storage, retrying: false)` и `TurnEnded(failed)`: ход, который нельзя сохранить, не продолжается (design.md change `add-agent-core-sessions-and-compaction`, D4).

#### Scenario: Побайтово одинаковый журнал
- **WHEN** один сценарий с вызовами `read`, `edit`, `task_create` и `agent` дважды выполняется на `FakeClock` и `SequentialIdGenerator`
- **THEN** оба журнала корня и оба журнала ребёнка побайтово равны (`deterministic_journal_test.dart`, PKG-6)

#### Scenario: Восстановление списка не пишется
- **WHEN** `TaskList.restore(announce: true)` публикует `TaskListChanged` с `op: restore`
- **THEN** журнал побайтово не изменился, записи `task` нет (`task_list_restore_test.dart`)

#### Scenario: Ошибка записи завершает ход
- **WHEN** хранилище возвращает ошибку на записи результата инструмента
- **THEN** эмитится `AgentError(cls: storage)`, ход завершается `TurnEnded(failed)`, следующий запрос к модели не делается
