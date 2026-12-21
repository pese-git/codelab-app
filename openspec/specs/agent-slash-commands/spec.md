# agent-slash-commands Specification

## Purpose
Шаблоны промптов и встроенные команды Dart-агента. Шаблоны — `*.md` из `$CODELAB_HOME/prompts/` и, только для доверенного проекта, из `<cwd>/.codelab/prompts/`: они публикуются клиенту через `available_commands_update`, а `/name args` разворачивается одним проходом подстановки `$ARGUMENTS` и `$1..$9`. Встроенные команды MVP идут в списке первыми, в порядке `compact` (только при capability `compaction`), `mode`, `model`, `status`, `usage` (всегда; change `2026-11-18-add-usage-ledger`, D5), `config` (только при источнике конфигурации и `configCommand: true`, у `serve --ws` её нет), `mcp` (только при capability `mcp`), `help`, и исполняются без модели: `/compact [focus]` сжимает историю, `/mode` и `/model` меняют режим и модель, `/status` и `/help` показывают состояние и список команд, `/usage` — отчёт журнала usage сессии. Команды, меняющие состояние, отвечают по факту применения; при `session/cancel` ответ на проводе — `cancelled`. Список команд сессии строится при открытии и перезагрузкой конфигурации не меняется. Зарезервированные имена не переопределяются. Слово после `/` без встроенной команды и шаблона — неизвестная команда: агент отвечает `Unknown command: /x. Run /help to list commands.`, модель не вызывается; необъявленные `/config` и `/mcp` — тоже неизвестные команды. После шаблонов в списке идут команды навыков `skill:<name>` (capability `agent-skills`); `/help` помечает их ` (skill)`, `/skill:<нет такого>` отвечает `Unknown skill: <name>. Run /help to list commands.`; шаблоны и тела навыков разворачиваются общей подстановкой, где литерал `$` записывается как `$$` или `\$` (change `2026-11-18-add-agent-skills`, D8, D18). Журнал сессии хранит исходную команду шаблона (`MessageRecord.command`) для реплея и заголовка. MCP prompts как команды — после MVP (строка E-24 матрицы целей). Решения — `design.md` архивных change `add-agent-project-files` (D7–D9), `add-config-writer-and-reload` (D9, D12) и `2026-11-10-add-agent-builtin-slash-commands` (D1–D14, Q1–Q11), `agent-core-architecture` §13.4, §13.6, §17.2, §17.5.6, §17.5.7.
## Requirements
### Requirement: Каталоги шаблонов команд и доверие
Шаблоны команд SHALL читаться из `*.md` первого уровня, без рекурсии:
- `<cwd>/.codelab/prompts/` — только если канонический `cwd` сессии есть в `CoreConfig.trustedProjects`;
- `$CODELAB_HOME/prompts/` — всегда.

Если каталог проекта существует, а проект не доверенный, файлы НЕ SHALL читаться, а загрузчик SHALL дать одну диагностику `info` `untrusted_project`. При одинаковом имени шаблон проекта SHALL заменять пользовательский, а пользовательский — получать диагностику `info` `shadowed`.

#### Scenario: Недоверенный проект
- **WHEN** проект не в `trusted_projects`, а `<cwd>/.codelab/prompts/review.md` существует
- **THEN** команды `review` в `available_commands_update` нет, есть диагностика `untrusted_project`

#### Scenario: Проект перекрывает пользователя
- **WHEN** проект доверенный, `review.md` есть и в проекте, и в `$CODELAB_HOME/prompts`
- **THEN** `/review` разворачивается телом проектного файла, у пользовательского — диагностика `shadowed`

### Requirement: Формат шаблона и проверка
Имя команды SHALL быть именем файла без `.md` по правилу `^[a-z0-9][a-z0-9-]{0,63}$`; другое имя — диагностика `warning` `invalid_name`, файл пропущен. Frontmatter необязателен; если он есть, SHALL разбираться в строгом профиле CFG-21 и содержать только `description` (1–200 символов) и `argument-hint` (1–80 символов). Другой ключ — `error` `unknown_key`, нарушение профиля — `error` `profile` или `syntax` со строкой и столбцом; файл пропускается. Без `description` описанием SHALL быть первая непустая строка тела, обрезанная до 200 символов. Тело SHALL быть непустым и не больше 32 КиБ, файл — не больше 64 КиБ, файлов в каталоге — не больше 100 (лишние — `limit_exceeded`). Файл не в UTF-8 — `not_utf8`.

Ошибка файла НЕ SHALL прерывать создание сессии.

#### Scenario: Битый frontmatter
- **WHEN** `review.md` начинается с frontmatter, где ключ `description` повторён дважды
- **THEN** команды `review` нет, диагностика `profile` называет путь файла и обе позиции, сессия создана

#### Scenario: Неверное имя
- **WHEN** в каталоге лежат `Review.md` и `my_cmd.md`
- **THEN** обе команды отсутствуют, у каждого файла диагностика `invalid_name`

### Requirement: Резервные имена команд
Имена встроенных команд §13.4 (`compact`, `mode`, `model`, `status`, `usage`, `redact`, `config`, `mcp`, `rename`, `branches`, `branch`, `rewind`, `fork`, `label`, `approve`, `timer`, `memory`, `tasks`, `help`) и `skill` SHALL быть зарезервированы. Шаблон с таким именем НЕ SHALL загружаться и SHALL давать диагностику `warning` `reserved_name` (SKL-7).

#### Scenario: Шаблон с именем встроенной команды
- **WHEN** в `$CODELAB_HOME/prompts` лежит `help.md`
- **THEN** команды `help` из шаблона нет, есть диагностика `reserved_name`, промпт `/help` не разворачивается этим файлом

### Requirement: Список команд сессии
`AgentSession.commands` SHALL возвращать сначала встроенные команды сессии (требования «Встроенные команды MVP», «Встроенные команды config и mcp», «Команда /continue» и «Команда /rename») в порядке §13.4 — `compact`, `mode`, `model`, `status`, `usage`, `continue`, `config`, `mcp`, `rename`, `help` (`usage` — change `add-usage-ledger`, D5; `continue` — только в сессии, загруженной с незавершённым ходом, change `add-interrupted-turn-resume`, D4; `rename` — всегда, change `add-session-management-actions`); отсутствующая команда пропускается, порядок остальных не меняется (design.md change `add-agent-builtin-slash-commands`, D2), — затем команды шаблонов `SlashCommand {name, description, inputHint, source: template}` в байтовом порядке имён, затем команды навыков `skill:<name>` (`source: skill`) для навыков с `user-invocable` в байтовом порядке имён навыков (capability `agent-skills`, «Команды навыков»; design.md change `add-agent-skills`, D8). `inputHint` шаблона SHALL быть `argument-hint`, иначе `"arguments"`, если тело содержит `$ARGUMENTS` или `$1`…`$9`, иначе `null`; `inputHint` навыка — `argument-hint`, иначе `"arguments"`. Список строится при открытии сессии и НЕ SHALL меняться до её закрытия, в том числе при перезагрузке конфигурации (design.md change `add-config-writer-and-reload`, D9) и после продолжения хода командой `/continue`. Инструменты модели, в том числе `skill`, в список НЕ SHALL попадать (R-07, SKL-6).

#### Scenario: Команда rename в списке и в /help
- **WHEN** у сессии объявлены встроенные команды, и приходит `/help`
- **THEN** список содержит `rename` в порядке §13.4 — после `mcp`, перед `help` — с описанием `Set a custom title for this session` и подсказкой `<title>`

#### Scenario: Встроенные команды идут первыми
- **WHEN** у сессии есть шаблон `review` и встроенные команды
- **THEN** список — `compact`, `mode`, `model`, `status`, `usage`, `config`, `mcp`, `rename`, `help`, `review` (в незавершённой ходом сессии между `usage` и `config` стоит `continue`)

### Requirement: Разворачивание команды
`AgentSession.prompt` SHALL разбирать только первый текстовый блок промпта. Если блок начинается с `/`, а слово до первого пробельного символа соответствует `^[A-Za-z0-9][A-Za-z0-9:_-]*$` и совпадает с именем шаблона, тело шаблона с подставленными аргументами SHALL заменить этот блок; остальные блоки идут после него в исходном порядке. Встроенная команда с тем же именем проверяется раньше шаблона, но шаблон с именем встроенной команды не загружается (требование «Резервные имена команд»). Слово, которое соответствует выражению, но не является ни встроенной командой, ни шаблоном, — неизвестная команда (требование «Неизвестная команда»). Если блок не начинается с `/` или слово не соответствует выражению, промпт SHALL уходить модели без изменений.

Подстановка SHALL выполняться одним проходом слева направо:
- `$ARGUMENTS` → остаток строки как введён (`raw`: после ведущих пробелов, без завершающего `\r?\n`);
- `$1`…`$9` → аргументы `splitArguments`, отсутствующий — пустая строка;
- `$$` → `$`;
- `\$` → `$`; `\$1` и `\$ARGUMENTS` поэтому остаются литералами `$1` и `$ARGUMENTS` (design.md change `add-agent-skills`, D8; решения пользователя Q7, Q15 (а)): литерал `$` записывается и как `$$`, и как `\$` — в шаблонах и в телах навыков;
- `\` перед любым другим символом остаётся литералом; `\\` копируется как два символа, и следующий за ним `$…` разбирается обычным правилом (`\\$1` → `\\` и первый аргумент) — так шаблоны с `\\` до этого change не меняют смысла (design.md change `add-agent-skills`, D18);
- `$10` → первый аргумент и `0`;
- `$` перед другим символом остаётся литералом.

Те же правила подстановки SHALL разворачивать тела навыков (`/skill:<name>`, capability `agent-skills`, «Команды навыков»); у навыка хвост `ARGUMENTS:` идёт после блока навыка, а не внутри него, и в содержимое активации не входит. Подставленные значения НЕ SHALL сканироваться повторно; `{{…}}` в теле не обрабатывается. Без плейсхолдеров в теле (`\$…` плейсхолдером не считается) при непустом `raw` SHALL дописываться `\n\nARGUMENTS: <raw>`. `splitArguments`: разделитель — пробельные символы; `"…"` и `'…'` группируют слово; внутри `"…"` экранируются `\"` и `\\`; вне кавычек `\` даёт следующий символ; незакрытая кавычка закрывается концом ввода (D8). Разбор НЕ SHALL исполнять shell и читать файлы (SKL-8).

#### Scenario: Шаблон с аргументами
- **WHEN** тело `review.md` — `Review $1 focusing on $2. All: $ARGUMENTS`, а промпт — `/review lib/parser "error handling"`
- **THEN** модель получает сообщение пользователя `Review lib/parser focusing on error handling. All: lib/parser "error handling"` (`acp/prompt-template-command`, E-07)

#### Scenario: Значение не разворачивается повторно
- **WHEN** тело — `X $1`, а промпт — `/t '$ARGUMENTS'`
- **THEN** модель получает `X $ARGUMENTS`

#### Scenario: Незакрытая кавычка
- **WHEN** тело — `[$1]`, а промпт — `/t "error handling`
- **THEN** модель получает `[error handling]`

#### Scenario: Завершающий CRLF
- **WHEN** тело — `[$ARGUMENTS|$1]`, а промпт клиента на Windows — `/t lib\r\n`
- **THEN** модель получает `[lib|lib]`, без `\r` и `\n`

#### Scenario: Не команда
- **WHEN** промпт — `/usr/bin/foo is broken`
- **THEN** модель получает текст без изменений

#### Scenario: Слово команды без шаблона
- **WHEN** промпт — `/nope x`, а шаблона `nope` нет
- **THEN** модель не вызвана, ответ — `Unknown command: /nope. Run /help to list commands.` (требование «Неизвестная команда»)

#### Scenario: Наблюдаемость
- **WHEN** разворачивается `/review secret-token-123`
- **THEN** лог `command.expanded` содержит `name: review`, `source: template`, `args_bytes` и не содержит `secret-token-123`

#### Scenario: Литерал доллара через обратную косую
- **WHEN** тело шаблона — `cost \$1, arg $1`, а промпт — `/t x`
- **THEN** модель получает `cost $1, arg x`

#### Scenario: Литерал доллара удвоением
- **WHEN** тело шаблона — `cost $$1, arg $1`, а промпт — `/t x`
- **THEN** модель получает `cost $1, arg x`

#### Scenario: Литерал доллара в навыке
- **WHEN** тело навыка `notes` — `Use \$HOME and $$PATH; topic: $1`, а промпт — `/skill:notes cache`
- **THEN** блок навыка содержит `Use $HOME and $PATH; topic: cache`

#### Scenario: Обратная косая перед обратной косой
- **WHEN** тело шаблона — `a\\$1`, а промпт — `/t x`
- **THEN** модель получает `a\\x`

#### Scenario: Отсутствующий аргумент
- **WHEN** тело — `[$1|$2]`, а промпт — `/t a`
- **THEN** модель получает `[a|]`: отсутствующий аргумент — пустая строка, как до этого change (у Claude Code плейсхолдер остался бы текстом — сознательное отличие, design.md change `add-agent-skills`, решение Q28)

### Requirement: Исходный текст команды в журнале
Запись `message` сообщения пользователя, полученного разворачиванием, SHALL нести поле записи `command: {"source": "template", "name": <имя>, "args": <raw>}`. Модель поле НЕ SHALL видеть. `replay()` для такой записи SHALL отдавать первым блоком текст `/<name>` (или `/<name> <args>` при непустом `args`), затем остальные блоки сообщения, кроме развёрнутого текста.

#### Scenario: Реплей показывает команду
- **WHEN** сессия с ходом `/review lib/parser "error handling"` загружается в новом соединении
- **THEN** реплей содержит `user_message_chunk` с текстом `/review lib/parser "error handling"`, а не развёрнутое тело

### Requirement: Встроенные команды config и mcp
Если первый текстовый блок промпта начинается с `/config` или `/mcp` — первый символ блока `/` (ведущие пробелы не пропускаются, как у шаблонов), слово до первого пробельного символа или до конца блока — и команда объявлена в сессии, `AgentSession.prompt` SHALL исполнять её без модели (design.md change `add-config-writer-and-reload`, D12; `agent-core-architecture` §17.5.6, §17.5.7):
- **События.** `TurnStarted`, ответ одним сообщением агента (`MessageStarted`, `MessageDelta`, `MessageEnded`), `TurnEnded` с `endTurn`. Шагов и запросов к модели нет.
- **Отказ.** Исключение внутри команды (кроме сбоя загрузки у `/config check`, который становится текстом ответа) SHALL завершать ход `AgentError` с классом `hook`, текстом `the built-in command failed (<Type>)` и `retrying: false`, затем `TurnEnded` с `failed`, без сообщения агента; слот SHALL освобождаться (design.md, D12, «Отказ команды»).
- **Журнал.** Ни промпт, ни ответ НЕ SHALL записываться в журнал сессии (CFG-18).
- **Тексты** — фиксированные английские, побайтово по §17.5.6 и §17.5.7. Строки, пришедшие от пользователя (`<id>`, неизвестный аргумент), SHALL обрезаться до 64 символов по рунам; строки проблем конфига (`ConfigIssue.toString()`) НЕ SHALL обрезаться.
- **Наблюдаемость.** Лог `command.builtin {session_id, name, subcommand}` без аргументов; отмена — `command.builtin.cancelled {session_id, name, subcommand}` (info); сбой загрузки у `/config check` — `config.check.failed {session_id, error_class}` (warning); отказ команды — `command.builtin.failed {session_id, name, subcommand, error_class}` (warning); сбой ручного действия `/mcp` — `mcp.server.failed {session_id, server, transport, action, reason}` (warning), где `action` — `reconnect`, `enable` или `disable`, а `reason` — `MCP action failed: <runtimeType>`. Тексты исключений НЕ SHALL попадать ни в ответ, ни в поля лога.

**Объявление:**
- `config` — `{"name":"config","description":"Reload or check the agent config","input":{"hint":"reload | check"}}`, только если ядру передан `ConfigSource` и `buildAgentCore` вызван с `configCommand: true` (по умолчанию). Хост `serve --ws` SHALL передавать `configCommand: false` (R0-3): ответ раскрывал бы пути и тексты проблем конфига машины агента клиенту по сети;
- `mcp` — `{"name":"mcp","description":"List, reload, enable or disable MCP servers","input":{"hint":"list | reload [<id>] | enable <id> | disable <id>"}}`, только при включённой capability `mcp`.

Необъявленная команда (`/config` без `ConfigSource` или при `configCommand: false`, `/mcp` без capability `mcp`) SHALL обрабатываться как неизвестная: ответ `Unknown command: /<name>. Run /help to list commands.` без модели (требование «Неизвестная команда»; design.md change `add-agent-builtin-slash-commands`, D4). Ответ не раскрывает ни путей, ни текстов проблем конфига, поэтому правило R0-3 сохраняется.

**`/config`:**
- `reload` — `reloadConfig()` и строка итога по исходу (design.md, D12, R7-1, R7-2):
  - `applied` с непустым `changedKeys` — `Config reloaded: 1 key changed.` при одном ключе, иначе `Config reloaded: <n> keys changed.`;
  - `applied` с пустым `changedKeys` (все изменённые ключи отложены до перезапуска) — `Config reloaded: no keys applied now.`;
  - `unchanged` — `Config unchanged.`;
  - `failed` — `Config reload failed (1 issue). Current settings kept. Run /config check.` при одной проблеме, иначе `Config reload failed (<n> issues). Current settings kept. Run /config check.`;
  - затем при непустом `restartRequiredKeys` этой перезагрузки — строка `Restart required: <k1>, <k2>`;
- `check` — загрузка без применения: первая строка ровно `Config: valid` или `Config: invalid (issues: <n>)` — та же строка, что итог `config check` CLI, без склонения и при `n = 1`, затем по строке на проблему `- ` + `ConfigIssue.toString()`, то есть `- <source>[:<line>:<column>]: <key>: <message>` (без `<key>: ` при пустом ключе; формат `config check`), затем `Sources: …` и при наличии `Restart required: …`. Если загрузка бросила исключение (сбой чтения, а не проблемы конфига), ответ SHALL быть ровно `Config check failed (<ErrorType>). See the agent log.`, где `<ErrorType>` — тип исключения, а снимок агента НЕ SHALL меняться;
- иначе — `Usage: /config reload | /config check`.

**`/mcp`:**
- `list` (и без аргумента) — таблица §17.5.7 (формат ниже); без серверов — ровно `No MCP servers.` без блока;
- `reload` — `reloadConfig()`, затем при исходе `applied` или `unchanged` немедленная попытка подключения всех серверов в `failed`; при исходе `failed` серверы НЕ SHALL будиться (прежний снимок остаётся целиком, серверы `failed` пробуются по своему расписанию); затем строки итога перезагрузки — те же, что у `/config reload`, включая `Config reloaded: no keys applied now.` и `Restart required: …`, кроме исхода `failed`: `Config reload failed (1 issue); MCP servers unchanged. Run /config check.` при одной проблеме, иначе `Config reload failed (<n> issues); MCP servers unchanged. Run /config check.` — и таблица;
- `reload <id>` — `reconnect(id)` без перечитывания конфига, затем таблица;
- `enable <id>`, `disable <id>` — `setEnabled` только в этой сессии и в памяти, затем таблица; после `session/load` действует конфиг. `<id>` SHALL искаться только среди серверов применённого снимка: новый сервер, отложенный до перезапуска, — `Unknown MCP server`, у отложенного изменённого включается прежний вариант;
- неизвестный `<id>` — `Unknown MCP server: <id>. Run /mcp list.`;
- иначе — `Usage: /mcp list | /mcp reload [<id>] | /mcp enable <id> | /mcp disable <id>`.

**Таблица `/mcp list`** (design.md, D12; образец — фикстура `acp/slash-mcp-list`):
- текст SHALL быть ```` ```text ```` и `\n`, шапка `MCP servers (<n>)` (`n` — число серверов) и `\n`, строки таблицы через `\n`, затем `\n` и закрывающая ограда ```` ``` ````; после ограды `\n` НЕ SHALL быть;
- первая строка таблицы — заголовки `ID`, `SOURCE`, `TRANSPORT`, `STATE`, `TOOLS`, `LAST ERROR`; каждая колонка, кроме последней, SHALL дополняться пробелами справа до длины самой длинной ячейки колонки (с заголовком) в рунах плюс два; последняя колонка НЕ SHALL дополняться пробелами;
- `LAST ERROR` — `lastError`, а при `lastError == null` — `-` в любом состоянии, в том числе у сервера с `enabled: false` в конфиге; только у `failed` с назначенным повтором к ячейке дописывается ` (retry in <n>s)`, где `n` — `retryIn`, округлённый до целых секунд, но не меньше `1`;
- строки SHALL идти в порядке `McpSessionTools.servers`: серверы применённого снимка конфига, затем серверы клиента ACP.

**Слот хода и ход модели** (design.md, D12):
- встроенная команда SHALL занимать слот хода сессии так же, как ход модели: второй `AgentSession.prompt` той же сессии во время команды SHALL отклоняться тем же путём, что во время хода модели. Правило держит `AgentSession`, поэтому оно действует и вне моста ACP (встроенный агент, `codelab`);
- встроенная команда — не ход модели: отсрочку замены серверов конфига до `TurnEnded` она НЕ SHALL вызывать, и замена, вызванная ею, SHALL применяться до ответа.

**Отмена** (design.md, D12, «Отмена встроенной команды»): `session/cancel` и закрытие сессии во время команды SHALL завершать её `TurnEnded` с `cancelled` без сообщения агента и освобождать слот. Начатая перезагрузка и уже исполняемое ручное действие доводятся до конца; новых действий отменённая команда НЕ SHALL начинать — в том числе `/mcp reload` после отмены НЕ SHALL будить серверы `failed`, а её действие, ещё ждавшее в очереди замен, НЕ SHALL исполняться.

Ручные `reconnect` и `setEnabled` НЕ SHALL менять набор инструментов и системный промпт посреди шага модели: действие, завершившееся во время хода модели, SHALL применяться на границе шага (design.md, D11).

К возврату `AgentSession.prompt` встроенной команды все события её хода SHALL быть доставлены подписчикам `events` (ACP-3).

#### Scenario: /mcp list без модели
- **WHEN** у сессии сервер `session/new` и два сервера конфига, один из них `enabled: false`, и приходит промпт `/mcp list`
- **THEN** ответ — одно сообщение с таблицей, `TurnEnded` с `endTurn`, scripted-модель не получила запросов, журнал сессии без новых записей (`acp/slash-mcp-list`)

#### Scenario: /mcp disable только в сессии
- **WHEN** приходит `/mcp disable github`
- **THEN** строка `github` в таблице — `disabled`, `config.yaml` не изменён, после `session/load` сервер снова по конфигу

#### Scenario: Неверный аргумент
- **WHEN** приходит `/mcp frob` или `/config frob`
- **THEN** ответ — соответствующая строка `Usage: …`, модель не вызвана

#### Scenario: /config check после ручной ошибки
- **WHEN** файл конфига содержит опечатку `compaction.reserve_token`, и приходит `/config check`
- **THEN** первая строка — `Config: invalid (issues: 1)`, затем строка `- <путь файла>:<строка>:<столбец>: compaction.reserve_token: unknown key (did you mean reserve_tokens?)`; снимок агента не изменён

#### Scenario: Один изменённый ключ
- **WHEN** в файле конфига изменён только `budget.max_steps`, и приходит `/config reload`
- **THEN** ответ — ровно `Config reloaded: 1 key changed.` без строки `Restart required`; при двух применённых ключах — `Config reloaded: 2 keys changed.`

#### Scenario: Перезагрузка только с отложенными ключами
- **WHEN** в файле конфига изменены только `permissions.tools.exec` и `trusted_projects` (оба отложены до перезапуска, R0-1), и приходит `/config reload`
- **THEN** ответ — две строки: `Config reloaded: no keys applied now.` и `Restart required: permissions.tools.exec, trusted_projects`; строки `Config unchanged.` и `0 keys changed` нет

#### Scenario: Повторная перезагрузка без правок
- **WHEN** после предыдущего сценария файл не менялся, и снова приходит `/config reload`
- **THEN** ответ снова `Config reloaded: no keys applied now.` и `Restart required: permissions.tools.exec, trusted_projects`: ожидающие ключи по-прежнему отличают файлы от работающего процесса; после перезапуска и `/config reload` без правок — ровно `Config unchanged.`

#### Scenario: Одна проблема при перезагрузке
- **WHEN** файл конфига содержит одну ошибку загрузки, и приходят `/config reload` и `/mcp reload`
- **THEN** первая строка ответа `/config reload` — `Config reload failed (1 issue). Current settings kept. Run /config check.`, ответа `/mcp reload` — `Config reload failed (1 issue); MCP servers unchanged. Run /config check.`; при двух проблемах — `(2 issues)` в обеих строках

#### Scenario: /mcp reload только с отложенными ключами
- **WHEN** перезагрузка добавляет только stdio-сервер `x` (отложен, R0-1), и приходит `/mcp reload`
- **THEN** ответ — `Config reloaded: no keys applied now.`, `Restart required: mcp.servers[x]`, затем таблица без `x`

#### Scenario: enable отложенного сервера
- **WHEN** перезагрузка добавила stdio-сервер `x` (отложен), а у stdio-сервера `y` изменила `command` (отложено), и `y` выключен командой; приходят `/mcp enable x` и `/mcp enable y`
- **THEN** первая — `Unknown MCP server: x. Run /mcp list.`; вторая подключает `y` с прежними `command` и `env`

#### Scenario: /mcp reload при невалидном конфиге не будит серверы
- **WHEN** у сессии сервер `docs` в `failed` с назначенным повтором, файл конфига содержит одну ошибку загрузки, и приходит `/mcp reload`
- **THEN** первая строка ответа — `Config reload failed (1 issue); MCP servers unchanged. Run /config check.`, `reconnect` не вызван ни для одного сервера, в таблице `docs` по-прежнему `failed` с суффиксом ` (retry in <n>s)`

#### Scenario: Отменённый /mcp reload
- **WHEN** `/mcp reload` ждёт загрузки конфига, у сессии сервер `a` в `failed` с назначенным повтором, приходит `session/cancel`, затем начинается ход модели и после этого загрузка завершается
- **THEN** команда завершилась `TurnEnded` с `cancelled` без сообщения агента, лог `command.builtin.cancelled {session_id, name: "mcp", subcommand: "reload"}`; `a` не переподключён немедленно (следующая попытка — по расписанию); набор инструментов идущего хода не изменился

#### Scenario: Закрытие сессии во время команды
- **WHEN** `/config reload` ждёт загрузки конфига, и сессию закрывают
- **THEN** `prompt` возвращает `cancelled`; перезагрузка рантайма доводится до конца

#### Scenario: Отказ встроенной команды
- **WHEN** сводка серверов бросает `StateError` с текстом `secret-detail`, и приходит `/mcp list`
- **THEN** события — `TurnStarted`, `AgentError` (`hook`, `the built-in command failed (StateError)`, без `retrying`), `TurnEnded` с `failed`; лог warning `command.builtin.failed {session_id, name: "mcp", subcommand: "list", error_class: "StateError"}`; `secret-detail` нет ни в событиях, ни в логе; мост ACP отвечает на `session/prompt` ошибкой `-32603`; следующий `/mcp list` отвечает таблицей

#### Scenario: Ведущий пробел — не команда
- **WHEN** первый текстовый блок промпта — ` /mcp list`
- **THEN** промпт уходит модели текстом без изменений, как у шаблонов

#### Scenario: Сбой загрузки при /config check
- **WHEN** загрузка конфига для `/config check` бросает `StateError` с текстом `boom`
- **THEN** ответ — ровно `Config check failed (StateError). See the agent log.`, лог warning `config.check.failed {session_id, error_class: "StateError"}`; текста `boom` нет ни в ответе, ни в логе

#### Scenario: Сбой ручного действия /mcp
- **WHEN** `reconnect` сервера `a` бросает исключение по `/mcp reload a`
- **THEN** лог warning `mcp.server.failed` с полями `session_id`, `server: "a"`, `transport`, `action: "reconnect"` и `reason` `MCP action failed: <тип>`; ответ — таблица

#### Scenario: Ячейки таблицы /mcp list
- **WHEN** у сессии сервер конфига `x` в `failed` с `lastError` `connection refused` и `retryIn` 7,6 с, сервер конфига `y` в `failed` с `retryIn` 0,2 с и сервер клиента `z` в `connected` без `lastError`, и приходит `/mcp list`
- **THEN** строки идут `x`, `y`, `z`; ячейки `LAST ERROR` — `connection refused (retry in 8s)`, `<lastError y> (retry in 1s)` и `-`; ни одна строка не кончается пробелом; текст кончается `\n` и закрывающей оградой без `\n` после неё

#### Scenario: Параллельный промпт во время /mcp reload
- **WHEN** `/mcp reload` ждёт загрузки конфига, и в ту же сессию приходит второй `prompt`
- **THEN** второй `prompt` отклонён тем же путём, что во время хода модели; `/mcp reload` отвечает строкой итога и таблицей

#### Scenario: /mcp reload после отложенной замены
- **WHEN** во время хода модели перезагрузка удалила HTTP-сервер `b` (замена отложена), ход завершился, и приходит `/mcp reload`, который добавляет HTTP-сервер `c`
- **THEN** таблица ответа не содержит `b` и содержит `c`: отложенная замена применена на `TurnEnded`, замена `/mcp reload` — до ответа

#### Scenario: WebSocket без /config
- **WHEN** ядро собрано с `ConfigSource` и `configCommand: false`, и приходит `/config check`
- **THEN** команды `config` в списке нет, ответ — `Unknown command: /config. Run /help to list commands.`, модель не вызвана, перезагрузка по сигналу `changes` работает

#### Scenario: Без источника конфига
- **WHEN** ядро собрано без `ConfigSource`, и приходит `/config reload`
- **THEN** команды `config` в списке нет, ответ — `Unknown command: /config. Run /help to list commands.`, модель не вызвана

### Requirement: Встроенные команды MVP
`AgentSession` SHALL объявлять и исполнять встроенные команды `compact`, `mode`, `model`, `status` и `help` (`agent-core-architecture` §13.4, §13.6; design.md change `add-agent-builtin-slash-commands`, D1–D7). Команда распознаётся по тем же правилам, что `/config` и `/mcp`: первый символ первого текстового блока — `/`, слово до первого пробельного символа или конца блока — имя, остаток после ведущих пробелов без завершающего `\r?\n` — аргумент `raw`. Общие правила требования «Встроенные команды config и mcp» — события хода без шагов модели, отказ команды (`AgentError` класса `hook`), журнал (ни промпт, ни ответ не пишутся), слот хода, отмена, доставка событий до возврата `prompt` и обрезка строк пользователя до 64 символов по рунам — SHALL действовать и для этих команд. Тексты ответов — фиксированные английские строки ниже; строки соединяются `\n`, после последней `\n` нет.

**Объявление** (элементы — `agent-core-architecture` §13.4):
- `compact` — `{"name":"compact","description":"Compact the session history","input":{"hint":"[focus]"}}`, только при включённой capability `compaction` профиля;
- `mode` — `{"name":"mode","description":"Switch the session mode","input":{"hint":"plan | ask | standard | accept-edits | bypass"}}`;
- `model` — `{"name":"model","description":"Switch the model","input":{"hint":"provider/model"}}`;
- `status` — `{"name":"status","description":"Show the model, mode, working directory and MCP servers"}`;
- `help` — `{"name":"help","description":"List commands"}`.

**`/compact [focus]`** — ручное сжатие с триггером `manual` (capability `agent-compaction`, «Точки срабатывания сжатия»): непустой `raw` SHALL передаваться как `SummaryRequest.focus`, пустой — без `focus`. Команда SHALL ждать завершения фонового сжатия `afterTurn`, если оно идёт. Ответ:
- сжатие выполнено — `Compacted: <tokensBefore> → <tokensAfter> tokens.` (`→` — U+2192; `agent-core-architecture` §13.7); запись `compaction` пишется в журнал по правилам `agent-compaction`, сама команда — нет;
- `NothingToCompact` — `Nothing to compact.`;
- `CompactionFailed` — событие `AgentError` класса `compaction` без `retrying`, затем `TurnEnded` с `failed`, без сообщения агента; журнал не меняется (CMP-3);
- отмена во время генерации резюме, пришедшая до применения сжатия, — `TurnEnded` с `cancelled` без сообщения агента, записи `compaction` нет; отмена после применения — правило отмены ниже.

**`/mode [<id>]`**:
- `<id>` — режим таблицы `agent-core-architecture` §13.6 или его устаревший синоним; синоним нормализуется, `autopilot` режимом сессии не является (§10.5). Команда SHALL вызывать `AgentSession.setMode` — тот же путь, что `session/set_config_option` с `configId: "mode"`: запись `mode_change` и событие `ModeChanged`, — затем отвечать `Mode: <id>.` с основным id;
- без аргумента — `Mode: <текущий id>. Available: plan, ask, standard, accept-edits, bypass.`;
- неизвестный `<id>` — `Unknown mode: <id>. Available: plan, ask, standard, accept-edits, bypass.`, режим не меняется.

**`/model [<provider/model>]`**:
- модель есть в `ModelCatalog` — `AgentSession.setModel` (запись `model_change`, правила `effort` §13.6), затем событие `ModelOptionsChanged` — событие хода команды; мост проецирует его в `config_option_update` с полным снимком опций (capability `agent-runtime`, «Живая перезагрузка конфигурации»), затем ответ `Model: <provider/model>.`;
- без аргумента — `Model: <текущая модель>. Run /model <provider/model> to switch.`;
- модели нет в каталоге или аргумент начинается с `--` (форма `--role` — после MVP, §17.10.5) — `Unknown model: <аргумент>. Run /status to see the current model.`, модель не меняется.

**`/status`** — строки по порядку:
- `Model: <provider/model>`;
- `Mode: <id>`;
- `Working directory: <cwd сессии>`;
- `MCP servers: none` без серверов, иначе `MCP servers: <id> (<state>), …` в порядке `McpSessionTools.servers`;
- только если в сессии объявлена команда `config`: `Config: ok`, либо при непустом `ConfigStatus.lastIssues` — `Config: reload failed at <lastFailureAt в ISO 8601 UTC> (1 issue). Run /config check.` при одной проблеме и `(<n> issues)` при нескольких; затем при непустом `pendingRestartKeys` — `Restart required: <k1>, <k2>`.
Аргументы `/status` игнорируются.

**`/help`** — первая строка `Commands:`, затем по строке на каждую команду `AgentSession.commands` в её порядке: `/<name>` и, при `inputHint`, пробел и подсказка, затем ` - ` и описание; у команды шаблона в конце ` (template)` (`agent-core-architecture` §17.2.9). Аргументы `/help` игнорируются.

**Отмена команд, меняющих состояние** (`/compact`, `/mode`, `/model`; design.md change `add-agent-builtin-slash-commands`, D14): команда SHALL дожидаться своей работы и отвечать по факту. Итог «по факту» — уровень ядра (`TurnEnded`, `TurnResult`): смена применена (запись `compaction`, `mode_change` или `model_change` в журнале) — событие смены, если есть, сообщение агента и `TurnEnded` с `endTurn`, даже если отмена пришла после применения; отмена успела до применения — `TurnEnded` с `cancelled`, без записи в журнале, без события смены и без сообщения. Все события хода команды SHALL публиковаться до её `TurnEnded`. На проводе ACP при любом `session/cancel` ответ на `session/prompt` SHALL быть `stopReason: cancelled` (ACP-5; требование «session/cancel» capability `agent-acp-server`), а кадры смены, применённой до отмены, и сообщение агента уходят до этого ответа. Закрытие сессии во время команды SHALL отменять команду и ждать её завершения до закрытия журнала: запись, начатая командой, либо дописана целиком, либо не начата.

Команды `mode` и `model` меняют состояние сессии, поэтому их записи `mode_change` и `model_change` SHALL попадать в журнал и восстанавливаться `session/load`, как после `session/set_config_option`; текст промпта и ответ команды в журнал НЕ SHALL попадать.

#### Scenario: /compact с указанием
- **WHEN** в сессии достаточно истории для среза, и приходит `/compact API changes`
- **THEN** запрос к суммаризатору содержит блок `<focus>` с `API changes`, в журнале новая запись `compaction`, ответ — одно сообщение `Compacted: <X> → <Y> tokens.` с `X > Y`, `TurnEnded` с `endTurn`; записи с текстом `/compact` в журнале нет (`acp/slash-compact`, K-02)

#### Scenario: Нечего сжимать
- **WHEN** в новой сессии без истории приходит `/compact`
- **THEN** ответ — ровно `Nothing to compact.`, суммаризатор не вызван, журнал без новых записей

#### Scenario: Отмена /compact
- **WHEN** во время генерации резюме по `/compact` приходит `session/cancel` — до применения сжатия
- **THEN** `TurnEnded` с `cancelled` без сообщения агента, записи `compaction` нет, слот хода свободен

#### Scenario: Отмена /compact после применения
- **WHEN** суммаризатор вернул резюме, запись `compaction` дописана, и в этот момент приходит `session/cancel`
- **THEN** события ядра — сообщение `Compacted: <X> → <Y> tokens.` и `TurnEnded` с `endTurn`; в журнале одна запись `compaction`; после `TurnEnded` событий этого хода нет; по ACP сообщение уходит до ответа, а ответ — `stopReason: cancelled` (ACP-5)

#### Scenario: Отмена /mode
- **WHEN** приходит `/mode plan`, и `session/cancel` приходит во время его исполнения
- **THEN** итог — один из двух: смена применена (запись `mode_change`, `ModeChanged(plan)`, сообщение `Mode: plan.`, `TurnEnded` с `endTurn`) либо не применена (режим прежний, ни записи `mode_change`, ни `ModeChanged`, `TurnEnded` с `cancelled`); смешанного итога (событие смены без записи или запись без события) нет

#### Scenario: Закрытие сессии во время /compact
- **WHEN** во время генерации резюме по `/compact` сессия закрывается
- **THEN** закрытие ждёт завершения отменённой команды и только затем закрывает журнал; журнал читается без повреждённой записи, запись `compaction` либо целая, либо её нет; ошибок в зоне хоста нет

#### Scenario: /mode plan
- **WHEN** сессия в режиме `standard`, и приходит `/mode plan`
- **THEN** события хода — `ModeChanged(plan)`, затем сообщение `Mode: plan.`, затем `TurnEnded` с `endTurn`; в журнале запись `mode_change` и нет записи с текстом `/mode plan`; модель не вызвана (`acp/slash-mode-plan`, R-08)

#### Scenario: Неизвестный режим
- **WHEN** приходит `/mode autopilot` или `/mode turbo`
- **THEN** ответ — `Unknown mode: <аргумент>. Available: plan, ask, standard, accept-edits, bypass.`, режим и журнал не изменились

#### Scenario: Неизвестная модель
- **WHEN** в каталоге нет `x/y`, и приходит `/model x/y`
- **THEN** ответ — `Unknown model: x/y. Run /status to see the current model.`, `ModelOptionsChanged` нет, записи `model_change` нет

#### Scenario: /help перечисляет команды
- **WHEN** у сессии объявлены встроенные команды и шаблон `review` с `argument-hint: "<path> [focus]"`, и приходит `/help`
- **THEN** ответ начинается строкой `Commands:`, строки команд идут в порядке `AgentSession.commands`, строка шаблона — `/review <path> [focus] - <описание> (template)`, модель не вызвана (`acp/slash-help`, R-08)

#### Scenario: /status без конфига
- **WHEN** ядро собрано без `ConfigSource`, у сессии нет MCP-серверов, и приходит `/status`
- **THEN** ответ — ровно четыре строки `Model: …`, `Mode: …`, `Working directory: <cwd>`, `MCP servers: none`; строк `Config` и `Restart required` нет

#### Scenario: Состояние mode и model переживает session/load
- **WHEN** после `/mode plan` и `/model <другая модель>` сессия загружается в новом соединении
- **THEN** текущий режим — `plan`, текущая модель — выбранная; реплей не содержит `user_message_chunk` с текстами `/mode plan` и `/model …`

### Requirement: Неизвестная команда
Если первый текстовый блок промпта начинается с `/`, слово до первого пробельного символа соответствует `^[A-Za-z0-9][A-Za-z0-9:_-]*$`, но не является ни объявленной в сессии встроенной командой, ни именем шаблона, ни командой навыка (слово с префиксом `skill:` и непустым именем при включённой capability `skills` и непустом снимке навыков сессии обрабатывает требование «Команды навыков» capability `agent-skills`: ответ на отсутствующий навык — `Unknown skill: <name>. Run /help to list commands.`; без capability, с пустым снимком или с пустым именем — неизвестная команда этого требования), `AgentSession.prompt` НЕ SHALL отправлять промпт модели и SHALL отвечать без модели одним сообщением агента `Unknown command: /<name>. Run /help to list commands.` (`agent-core-architecture` §13.6, правило 3; §17.2.6, шаг 7; R-08); `<name>` обрезается до 64 символов по рунам. Ход — по общим правилам встроенных команд: `TurnEnded` с `endTurn`, ни промпт, ни ответ в журнал не пишутся, слот хода занят на время ответа. Лог — `command.unknown {session_id, name_bytes}` (info), без имени и аргументов: имя пришло от пользователя (`AGENTS.md` §16).

Слово, которое не соответствует регулярному выражению (`/usr/bin/foo`), и блок с ведущим пробелом командой не являются и уходят модели без изменений (требование «Разворачивание команды»). Имя MCP prompt (`<server>:<prompt>`) в этой версии неизвестная команда: MCP prompts — вне этой спецификации (строка матрицы E-24).

#### Scenario: Неизвестная команда не уходит модели
- **WHEN** шаблонов `nope` нет, и приходит `/nope x`
- **THEN** ответ — ровно `Unknown command: /nope. Run /help to list commands.`, `TurnEnded` с `endTurn`, scripted-модель не получила запросов, журнал без новых записей (R-08)

#### Scenario: Путь — не команда
- **WHEN** приходит `/usr/bin/foo is broken`
- **THEN** модель получает текст без изменений

#### Scenario: Длинное имя обрезается
- **WHEN** приходит `/` и имя из 100 символов `a`
- **THEN** ответ содержит `/` и ровно 64 символа `a`, лог `command.unknown` не содержит имени

#### Scenario: skill без навыков
- **WHEN** capability `skills` выключена, и приходит `/skill:release-notes`; во втором варианте capability включена, но навыков у сессии нет
- **THEN** в обоих вариантах ответ — ровно `Unknown command: /skill:release-notes. Run /help to list commands.`, модель не вызвана, лог `command.unknown`

### Requirement: Команда /usage
`AgentSession` SHALL объявлять и исполнять встроенную команду `usage` всегда, независимо от capability профиля и наличия порта `UsageLedgerStore` (design.md change `add-usage-ledger`, D5). Объявление — `{"name":"usage","description":"Show token usage and cost of the session","input":{"hint":"[rebuild]"}}` (§13.4). Распознавание, события хода без шагов модели, журнал (ни промпт, ни ответ не пишутся; ACP-12), слот хода, отмена и доставка событий — по общим правилам требования «Встроенные команды config и mcp». Команда только читает: отмена до ответа даёт `TurnEnded` с `cancelled` без сообщения; запись `usage.json`, начатая до отмены, доводится до конца.

Аргумент: пустой — отчёт по журналу usage (capability `agent-sessions`, «Журнал usage сессии»: свежий файл или пересчёт); `rebuild` — пересчёт всегда; иной — ответ `Usage: /usage [rebuild]`, журнал usage не строится.

Текст — фиксированные английские строки §12.6.1 с правками change: строки соединяются `\n`, после последней `\n` нет; числа — целые без разделителей; стоимость — `$` и 4 знака после точки:
- первая строка — `Session usage: <turns> turns, <steps> steps`; сессия без шагов — одна строка `Session usage: no model requests yet`;
- `Total: <usage>`; `By model:` и по строке `  <provider>/<model>: <n> steps, <usage>` на модель в лексикографическом порядке; `Subagents: <runs> runs, <usage>` и `Summaries: <count>, <usage>` — только при ненулевом счётчике; при ненулевом числе отброшенных вызовов строка суммаризатора — `Summaries: <count> (<n> discarded), <usage>` (требование «Отброшенные вызовы в отчёте /usage»; change `fix-discarded-compaction-usage`, D4);
- шаблон `<usage>` — `input <n>, output <n>, cache read <n>, cache write <n>[, reasoning <n>], cost <cost>`; `reasoning` — только если значение есть;
- `<cost>` — одно правило для строк `Total`, `By model`, `Subagents` и `Summaries`: `unknown`, если цены нет ни у одной части строки (решение Q7 (а)); иначе `$x.xxxx`, а при любой причине неполноты строки (`noUsage` или `noPrice`) — `~$x.xxxx`; части — шаги, прогоны субагентов и вызовы суммаризатора, цена прогона и вызова — по правилу «Журнал usage сессии»; вызов суммаризатора со всеми нулевыми счётчиками — `noUsage`, как шаг; прогон субагента `noUsage` не получает (у записи `subagent` нет `stopReason`, нулевой usage может означать ребёнка без обращения к модели), поэтому строка `Subagents` не получает `input ~`; при `noUsage` перед числом `input` ставится `~`;
- последняя строка — одна из `Ledger: up to date (<n> records)`, `Ledger: rebuilt from journal (<n> records)`, `Ledger: rebuilt in memory (<n> records)`, `Ledger: rebuilt, not saved (<причина ОС на английском>)`.

Блоков `By branch` и `Inherited from fork` в этой версии нет (design.md change `add-usage-ledger`, D1 п. 8).

#### Scenario: /usage после хода с двумя шагами
- **WHEN** в сессии один ход с двумя шагами на модели с ценами, ядро собрано с `UsageLedgerStore`, файла `usage.json` нет, и приходит `/usage`
- **THEN** ответ начинается строкой `Session usage: 1 turns, 2 steps`, строка `Total` равна сумме шагов, последняя строка — `Ledger: rebuilt from journal (<n> records)`; в каталоге сессии появился `usage.json`; модель не вызвана, журнал без новых записей, кадров `_codelab/session/usage` нет (фикстура `acp/slash-usage`)

#### Scenario: Повторный /usage
- **WHEN** сразу после предыдущего сценария снова приходит `/usage`
- **THEN** последняя строка — `Ledger: up to date (<n> records)`, текст выше неё тот же

#### Scenario: /usage rebuild
- **WHEN** приходит `/usage rebuild` при свежем файле
- **THEN** последняя строка — `Ledger: rebuilt from journal (<n> records)`, в логе `usage.ledger.rebuild` с `reason: explicit`

#### Scenario: Модель без цен
- **WHEN** все шаги сессии — на модели без цен в каталоге
- **THEN** у каждой строки usage — `cost unknown`; `$0.0000` в ответе нет

#### Scenario: Цена субагентов и суммаризатора
- **WHEN** в сессии два прогона субагентов, один с ненулевой стоимостью, другой с токенами и нулевой стоимостью, и одно сжатие, чья `summaryModel` в каталоге без цен
- **THEN** строка `Subagents` заканчивается `cost ~$x.xxxx`, строка `Summaries` — `cost unknown`; строка `Total` — `cost ~$x.xxxx`

#### Scenario: Суммаризатор без usage
- **WHEN** в сессии один шаг на модели с ценами и одно сжатие, чей вызов суммаризатора на модели с ценами вернул все нулевые счётчики
- **THEN** строка `Summaries` — `Summaries: 1, input ~0, output 0, cache read 0, cache write 0, cost ~$0.0000`; строка `Total` — с `input ~` и `cost ~$x.xxxx`

#### Scenario: Субагент без usage
- **WHEN** в сессии один прогон субагента со всеми нулевыми счётчиками (ребёнок отменён до обращения к модели)
- **THEN** строка `Subagents` — `Subagents: 1 runs, input 0, …` без `~` перед `input`

#### Scenario: Неверный аргумент
- **WHEN** приходит `/usage now`
- **THEN** ответ — ровно `Usage: /usage [rebuild]`, журнал usage не строился

#### Scenario: Ядро без порта
- **WHEN** ядро собрано без `UsageLedgerStore`, и приходит `/usage`
- **THEN** последняя строка — `Ledger: rebuilt in memory (<n> records)`

### Requirement: Отброшенные вызовы в отчёте /usage
Строка суммаризатора команды `/usage` (требование «Команда /usage» change `add-usage-ledger`) SHALL иметь вид `Summaries: <count> (<n> discarded), <usage>`, где `<n>` — число отброшенных вызовов группы (требование `agent-sessions` «Отброшенные вызовы суммаризатора в журнале usage»; design.md change `fix-discarded-compaction-usage`, D4; решение пользователя Q2 (а)). Часть ` (<n> discarded)` SHALL выводиться только при ненулевом `<n>`. Без неё строка прежняя. Правило `<cost>` и `~` не меняется, отброшенные вызовы — части строки `Summaries` и `Total`. Ответ `/compact` на проход без выигрыша остаётся `Nothing to compact.`

#### Scenario: /usage после /compact без выигрыша
- **WHEN** в сессии один ход на модели с ценами, затем `/compact` отброшен по CMP-10 с usage суммаризатора `{input: 764, output: 171}` на модели с ценами, и приходит `/usage`
- **THEN** ответ содержит строку `Summaries: 1 (1 discarded), input 764, output 171, cache read 0, cache write 0, cost $x.xxxx`; строка `Total` включает вызов (`usage_report_text_test.dart`, `builtin_slash_commands_test.dart`)

#### Scenario: Без отброшенных вызовов
- **WHEN** в сессии одно записанное сжатие с usage и ни одного отброшенного
- **THEN** строка — `Summaries: 1, <usage>` без скобок, как до change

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

