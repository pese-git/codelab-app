## ADDED Requirements

### Requirement: Расширения _codelab/session/rename, _codelab/session/archive и _codelab/session/delete

ACP-сервер агента SHALL объявлять расширение `agentCapabilities._meta.codelab.sessionActions: {"version": 1}` в ответе `initialize`, только если **оба** условия выполнены: клиент объявил `clientCapabilities._meta.codelab.sessionActions` с `version`, равным целому JSON-числу `1` (правило согласования D9 change `add-subagents-and-tasks`: не `1.0`, не `"1"`, не другое число), **и** у агента включён `sessionPersistence`. by-id методы пишут в журнал / удаляют его, а сайдбар, который их вызывает, существует только при `session/list`/`loadSession`, то есть при `sessionPersistence`; поэтому без персистентности `sessionActions` NOT SHALL объявляться (как не объявляются `loadSession` и `sessionCapabilities.list`), и `_codelab/session/*` SHALL давать `-32601` (design.md D3, D17). Одно согласование покрывает все три by-id метода. Расширения следуют правилам ACP `15-Extensibility.md`: методы начинаются с `_`, никаких полей вне `_meta` в типах протокола не добавляется, новых кодов ошибок не вводится.

Все три метода работают над сессией по `sessionId` **без её загрузки** (design.md change `add-session-management-actions`, D14), поэтому пригодны для действий из сайдбара над любой, в том числе фоновой, сессией:

- `_codelab/session/rename` с параметрами `{sessionId, cwd, title}` — вызывает `AgentRuntime.renameSession`, в ответ — пустой результат. Пустой/пробельный `title` → `-32602`. Переименование не поднимает prompt turn и допустимо во время идущего хода;
- `_codelab/session/archive` с параметрами `{sessionId, cwd, archived}` — вызывает `AgentRuntime.archiveSession`, в ответ — пустой результат. Признак архива хранится как состояние сессии на агенте (agent-sessions «Признак архива сессии»). Сервер SHALL нести `archived` в `_meta.codelab` каждого элемента `session/list` и в `session_info_update` **только если расширение `sessionActions` согласовано** на соединении; для клиента без согласования ответ `session/list` SHALL оставаться прежним (никакого `_meta.codelab.archived`), чтобы стороннему клиенту ничего нового не появлялось (`15-Extensibility.md`). Архивирование не поднимает prompt turn и допустимо во время идущего хода;

Кадры `session_info_update` для заголовка и для архива — **раздельны** (design.md D20): смена заголовка (`SessionTitleChanged`, в том числе от `_codelab/session/rename` и `/rename`) проецируется в `session_info_update` **только с** `title`/`updatedAt`, **без** ключа `_meta.codelab.archived`; смена архива (`SessionArchivedChanged`) — в `session_info_update` **без** `title`, **с** `_meta.codelab.archived`. Поэтому клиент, трактующий отсутствие ключа `archived` в дельта-кадре как «без изменений», при переименовании архив не сбрасывает (acp-protocol-client). Реплей `session/load` шлёт title-only `session_info_update` без `archived`; актуальный признак архива клиент получает из `session/list`;
- `_codelab/session/delete` с параметрами `{sessionId, cwd}` — вызывает `AgentRuntime.deleteSession`, в ответ — пустой результат. Удаление сессии по валидному `sessionId`, которой в хранилище нет, SHALL завершаться **пустым результатом (успехом)**, а не ошибкой: порт `SessionStore.delete` идемпотентен (agent-sessions «Удаление журнала сессии»), поэтому повторное удаление и гонка «другой клиент удалил раньше» безопасны.

Встроенная команда `/rename` (agent-slash-commands «Команда /rename») остаётся как внутрисессионный ярлык к той же операции над текущей сессией и объявляется через `available_commands_update`; для действий из сайдбара используется расширение `_codelab/session/rename`, а не команда (команда требует загруженной сессии и слота хода).

Ошибки проецируются существующими кодами JSON-RPC, причину уточняет `data.codelab.reason`, как у остальных ошибок сервера. Код зависит от типа отказа ядра (стык «валидный ULID, но сессии нет», design.md D5 «Коды ошибок»):

- `sessionId` не ULID (`InvalidSessionId`) или `cwd` не абсолютный (`InvalidSessionCwd`) → `-32602`; пустой/пробельный `title` (`EmptySessionTitle`) → `-32602`;
- `rename`/`archive` над несуществующей сессией (валидный ULID, в хранилище нет) → `SessionNotFound` → `-32002` (эти методы открывают журнал; неизвестная сессия — `-32002` по общей конвенции сервера, как `session/load`);
- `delete` занятой сессии → `SessionBusy` → `-32602` с `data.codelab.reason: "sessionBusy"` (единственная причина `reason`; других не вводится);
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
