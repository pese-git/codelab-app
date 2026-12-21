## ADDED Requirements

### Requirement: Фикстуры действий над сессией

Корпус SHALL содержать фикстуры change `add-session-management-actions` со ссылками `spec` на `15-Extensibility.md` (расширения `_`-методами и согласование через `_meta.codelab`), `04-Session List.md`, `03-Session Setup.md` и `14-Slash Commands.md` (ярлык `/rename`). Клиентское объявление в этих фикстурах SHALL включать `sessionActions: {"version": 1}` в `clientCapabilities._meta.codelab`, а ответ `initialize` агента — то же в `agentCapabilities._meta.codelab`.

Новая фикстура `acp/session-rename`, роли `agent` и `client` (`setup.sessions` задаёт журнал с автоматическим заголовком у **не загруженной** сессии):

- запрос `_codelab/session/rename` с `{sessionId, cwd, title: "Release prep"}` и пустым результатом — **без** предшествующего `session/load` этой сессии;
- `after` агентского прогона SHALL проверять, что в журнал сессии дописана `session_info` с `source: "user"`, сессия не загружалась, а последующий `session/list` с тем же `cwd` отдаёт «Release prep»;
- вариант с пустым `title` SHALL ожидать `-32602`.

Ярлык `/rename` над загруженной сессией (внутрисессионная поверхность) покрывается вариантом фикстуры/сценарием agent-slash-commands «Команда /rename»; основная by-id фикстура — `_codelab/session/rename`.

Новая фикстура `acp/session-archive`, роли `agent` и `client` (`setup.sessions` задаёт журнал у **не загруженной** сессии):

- запрос `_codelab/session/archive` с `{sessionId, cwd, archived: true}` и пустым результатом — **без** предшествующего `session/load`;
- `after` агентского прогона SHALL проверять, что в журнал дописана `custom codelab.archived` с `archived: true`, сессия не загружалась, а последующий `session/list` с тем же `cwd` несёт `archived: true` в `_meta.codelab` элемента;
- вариант `archived: false` SHALL возвращать признак обратно (latest-wins).

Новая фикстура `acp/session-delete`, роли `agent` и `client`:

- запрос `_codelab/session/delete` с `{sessionId, cwd}` и пустым результатом — без `session/load`;
- последующий `session/load` удалённой сессии SHALL давать `-32002`, а `session/list` её не содержит;
- вариант `_codelab/session/delete` сессии с идущим ходом SHALL ожидать `-32602` с `data.codelab.reason: "sessionBusy"`.

Фикстуры без объявления `sessionActions` не меняются: это проверка «стороннему клиенту ничего нового» (вызов `_codelab/session/rename`, `_codelab/session/archive` или `_codelab/session/delete` без согласования → `-32601`).

Фикстуры транспортно-независимы (роли `agent`/`client` поверх кадров ACP), поэтому один и тот же корпус описывает поведение во всех режимах соединения — embedded, stdio и WebSocket: провайдер session-операций (acp-client-kit «Провайдер session-операций») разговаривает с агентом одним языком независимо от транспорта.

**Изменение существующих фикстур** (по требованию «Правила изменения фикстур», со ссылкой на `14-Slash Commands.md` и этот change): поскольку `rename` добавляется в список встроенных команд (agent-slash-commands MODIFIED «Список команд сессии»), каждая фикстура, проверяющая `available_commands_update` загруженной или новой сессии, SHALL получить запись `rename` в §13.4-порядке (после `mcp`, перед `help`), а `acp/slash-help` — строку `rename` в выводе `/help`. Затронутые фикстуры — те, что объявляют `available_commands_update` (например `acp/slash-help`, `acp/session-new-modes-config`, `acp/session-load-replay`, `acp/available-commands-no-tools`, `acp/prompt-template-command`, `acp/skill-command-listed`, `acp/session-load-interrupted-turn` и прочие с этим кадром); конкретный список фиксируется при реализации по факту кадров. Это ожидаемое следствие новой встроенной команды, а не регресс.

#### Scenario: Переименование в корпусе без загрузки

- **WHEN** агентский драйвер проигрывает `acp/session-rename`
- **THEN** модель не вызвана, сессия не загружена, в журнал дописана `session_info` с `source: "user"`, ответ — пустой результат, а `session/list` отдаёт «Release prep»

#### Scenario: Архивирование в корпусе без загрузки

- **WHEN** агентский драйвер проигрывает `acp/session-archive`
- **THEN** модель не вызвана, сессия не загружена, в журнал дописана `custom codelab.archived` с `archived: true`, ответ — пустой результат, а `session/list` несёт `archived: true` в `_meta.codelab` элемента

#### Scenario: Удаление в корпусе

- **WHEN** агентский драйвер проигрывает `acp/session-delete`
- **THEN** после пустого результата `session/load` удалённой сессии даёт `-32002`, а вариант занятой сессии — `-32602` с `reason: "sessionBusy"`

#### Scenario: Клиентский прогон действий над сессией

- **WHEN** клиентский драйвер проигрывает `acp/session-rename`, `acp/session-archive` и `acp/session-delete`
- **THEN** `SessionView.canRename`/`canArchive`/`canDelete` истинны по расширению `sessionActions`; `renameSession` шлёт `_codelab/session/rename`, `archiveSession` — `_codelab/session/archive`, `deleteSession` — `_codelab/session/delete`, все без `session/load`, после архивирования строка уходит из основного списка по признаку агента, а после удаления сессия исчезает из списка
