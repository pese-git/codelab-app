## ADDED Requirements

### Requirement: Команда /rename

`AgentSession` SHALL объявлять и исполнять встроенную команду `rename` как **внутрисессионный ярлык** к той же агентской операции, что `AgentRuntime.renameSession` (agent-runtime «Переименование, архивирование и удаление сессии по id»), но над **текущей** загруженной сессией. Имя уже зарезервировано (требование «Резервные имена команд»), но до этого change командой не было. Объявление — `{"name":"rename","description":"Set a custom title for this session","input":{"hint":"<title>"}}` (`agent-core-architecture` §13.4); в списке `AgentSession.commands` она идёт в порядке §13.4 — после `mcp` и перед `help` в текущем наборе встроенных команд. Для действий над не загруженной сессией из сайдбара команда не предназначена: там работает by-id расширение `_codelab/session/rename` (agent-acp-server), которое пишет тот же `session_info` без загрузки сессии (design.md change `add-session-management-actions`, D1, D14).

Команда `/rename` SHALL объявляться **всегда** (не гейтится `sessionPersistence`), как её объявляет код (`builtin_commands.dart`) и соседняя `usage`: это живой ярлык над **текущей** загруженной сессией — он пишет `session_info` и эмитит `SessionTitleChanged` → `session_info_update`, и этот эффект не требует ни `session/list`, ни персистентности (design.md D17). Это не противоречит тому, что **by-id путь сайдбара** (`_codelab/session/rename`, agent-acp-server) объявляется только при `sessionActions`, а она — только при `sessionPersistence`: два разных уровня. Без персистентности сайдбара и списка нет, действовать by-id не над чем, а ярлык над текущей сессией работает.

Распознавание, слот хода, отмена, доставка событий до возврата `prompt` и отсутствие шагов модели SHALL подчиняться общим правилам встроенных команд (требование «Встроенные команды config и mcp»). Команда исполняется без модели:

- аргумент `raw` после имени — новый заголовок; пустой или состоящий из пробелов SHALL давать ответ агента `Usage: /rename <title>` без изменения журнала;
- непустой заголовок SHALL записываться в журнал записью `session_info` с `source: "user"` (capability agent-sessions «Пользовательское переименование сессии») и нормализоваться по тем же правилам, что автоматический заголовок (схлопывание пробелов, 80 символов по границе слова); `AgentSession` SHALL эмитить `SessionTitleChanged` (проекция — ACP `session_info_update`); ответ агента — `Renamed to "<title>".`;
- сам текст команды (`/rename …`) как промпт и ответ в журнал НЕ SHALL писаться (ACP-12), но запись `session_info` — пишется: это эффект команды;
- `session/cancel` во время команды SHALL завершать её `TurnEnded` с `cancelled`; запись `session_info`, начатая до отмены, доводится до конца.

Пользовательский заголовок сосуществует с автоматическим так, как задаёт capability agent-sessions: `source: "user"` не перезаписывается автоматическим (`source: "auto"`) заголовком из первого промпта, и после `/rename` автоматический заголовок не пишется (он создаётся только при отсутствии `session_info` с непустым `title`). Повторный `/rename` переопределяет заголовок новой записью. Команды сброса заголовка к автоматическому этот change не вводит (резерв `label` и форк-команды `fork`/`branch`/`rewind` — волна 2).

#### Scenario: Переименование командой

- **WHEN** в загруженной сессии приходит `session/prompt` с текстом `/rename Release prep`
- **THEN** модель не вызывается, в журнал дописана `session_info` с `source: "user"` и `title` «Release prep», эмитится `SessionTitleChanged`, ответ агента — `Renamed to "Release prep".`

#### Scenario: Пустой заголовок команды

- **WHEN** приходит `/rename` без аргумента
- **THEN** ответ агента — `Usage: /rename <title>`, запись `session_info` не дописывается, журнал побайтово не меняется

#### Scenario: Команда rename в списке

- **WHEN** у сессии объявлены встроенные команды, и приходит `/help`
- **THEN** список содержит `rename` в порядке §13.4 (после `mcp`, перед `help`) с описанием и подсказкой `<title>`

#### Scenario: Пользовательский заголовок переживает авто-заголовок

- **WHEN** после `/rename Release prep` в сессии завершается первый ход со словами пользователя
- **THEN** автоматический `session_info` с `source: "auto"` не пишется, заголовок остаётся «Release prep»

## MODIFIED Requirements

> Примечание: текст ниже перебазирован на редакцию change `add-interrupted-turn-resume` (он тоже МОДИФИЦИРУЕТ это требование, добавляя `continue`). Отсюда — явная зависимость порядка применения: этот change применяется ПОСЛЕ архивации `add-interrupted-turn-resume` (design.md change `add-session-management-actions`, взаимодействие с resume). Единственное отличие от редакции resume — вставка `rename` в порядок §13.4 после `mcp`, перед `help`.

### Requirement: Список команд сессии
`AgentSession.commands` SHALL возвращать сначала встроенные команды сессии (требования «Встроенные команды MVP», «Встроенные команды config и mcp», «Команда /continue» и «Команда /rename») в порядке §13.4 — `compact`, `mode`, `model`, `status`, `usage`, `continue`, `config`, `mcp`, `rename`, `help` (`usage` — change `add-usage-ledger`, D5; `continue` — только в сессии, загруженной с незавершённым ходом, change `add-interrupted-turn-resume`, D4; `rename` — всегда, change `add-session-management-actions`); отсутствующая команда пропускается, порядок остальных не меняется (design.md change `add-agent-builtin-slash-commands`, D2), — затем команды шаблонов `SlashCommand {name, description, inputHint, source: template}` в байтовом порядке имён, затем команды навыков `skill:<name>` (`source: skill`) для навыков с `user-invocable` в байтовом порядке имён навыков (capability `agent-skills`, «Команды навыков»; design.md change `add-agent-skills`, D8). `inputHint` шаблона SHALL быть `argument-hint`, иначе `"arguments"`, если тело содержит `$ARGUMENTS` или `$1`…`$9`, иначе `null`; `inputHint` навыка — `argument-hint`, иначе `"arguments"`. Список строится при открытии сессии и НЕ SHALL меняться до её закрытия, в том числе при перезагрузке конфигурации (design.md change `add-config-writer-and-reload`, D9) и после продолжения хода командой `/continue`. Инструменты модели, в том числе `skill`, в список НЕ SHALL попадать (R-07, SKL-6).

#### Scenario: Команда rename в списке и в /help
- **WHEN** у сессии объявлены встроенные команды, и приходит `/help`
- **THEN** список содержит `rename` в порядке §13.4 — после `mcp`, перед `help` — с описанием `Set a custom title for this session` и подсказкой `<title>`

#### Scenario: Встроенные команды идут первыми
- **WHEN** у сессии есть шаблон `review` и встроенные команды
- **THEN** список — `compact`, `mode`, `model`, `status`, `usage`, `config`, `mcp`, `rename`, `help`, `review` (в незавершённой ходом сессии между `usage` и `config` стоит `continue`)
