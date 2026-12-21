## MODIFIED Requirements

### Requirement: Страница «Keyboard»: строки таблицы
Страница SHALL показывать сверху вниз:
1. заголовок `Keyboard shortcuts`;
2. поле поиска с подсказкой `Search by action or key` (ключ `settings-keyboard-search`);
3. подпись `Read-only list. Shortcuts are fixed in the app.`;
4. таблицу с колонками `Action`, `Shortcut`, `Where`;
5. строку `Agent commands have no shortcuts; open them from the command palette.` (ключ `settings-keyboard-footer`).

Строки таблицы SHALL быть сгруппированы. Над каждой группой — строка-заголовок (ключ `settings-keyboard-group-<группа>`). Группы идут в порядке `Global` (`global`), `Navigation` (`navigation`), `Transcript` (`transcript`), `Composer` (`composer`), `Approvals` (`approvals`).

Таблица SHALL содержать ровно строки ниже, в этом порядке. Ключ строки — `settings-keyboard-row-<id>`. Колонка «Shortcut» дана для macOS и для остальных ОС (требование «Страница «Keyboard»: обозначения клавиш»). Знак `/` разделяет альтернативные клавиши одной строки.

| Группа | id | Action | macOS | Windows, Linux | Where |
|---|---|---|---|---|---|
| Global | `command-palette` | Open the command palette | ⌘ K | Ctrl K | Workbench |
| Global | `new-session` | New session | ⌘ N | Ctrl N | Workbench |
| Global | `open-folder` | Open a folder as the project | ⌘ O | Ctrl O | Workbench |
| Global | `open-settings` | Open settings | ⌘ , | Ctrl , | Workbench |
| Global | `close-overlay` | Close the command palette, a dialog or a sliding panel | Esc | Esc | Command palette, dialog or sliding panel |
| Global | `leave-settings` | Back to the workbench | Esc | Esc | Settings |
| Navigation | `toggle-sidebar` | Show or hide the sidebar | ⌘ B | Ctrl B | Workbench |
| Navigation | `toggle-files` | Show or hide the Files pane | ⇧ ⌘ E | Ctrl Shift E | Workbench, when the Files pane is available |
| Navigation | `toggle-protocol` | Show or hide the Protocol pane | ⇧ ⌘ I | Ctrl Shift I | Workbench |
| Navigation | `file-tree-move` | Move through files | ↑ / ↓ | ↑ / ↓ | Files tree |
| Navigation | `file-tree-fold` | Expand or collapse a folder | → / ← | → / ← | Files tree, on a folder |
| Navigation | `file-tree-open` | Open a file or expand a folder | ⏎ | Enter | Files tree |
| Navigation | `protocol-frame-move` | Previous or next frame | ⌥ ← / ⌥ → | Alt ← / Alt → | Protocol pane, Frames view |
| Navigation | `protocol-record-move` | Previous or next log record | ⌥ ↑ / ⌥ ↓ | Alt ↑ / Alt ↓ | Protocol pane, Log view |
| Transcript | `cancel-turn` | Cancel the running turn | Esc | Esc | Workbench or composer, while a turn runs |
| Composer | `send` | Send the message; it is queued while the session is busy | ⏎ / ⌘ ⏎ | Enter / Ctrl Enter | Composer |
| Composer | `command-menu-move` | Move through commands | ↑ / ↓ | ↑ / ↓ | Command menu after / |
| Composer | `command-menu-run` | Run the highlighted command | ⏎ | Enter | Command menu after / |
| Composer | `command-menu-close` | Close the command menu | Esc | Esc | Command menu after / |
| Approvals | `go-to-approval` | Go to approval | ⇧ ⌘ A | Ctrl Shift A | Workbench, while an approval is pending |
| Approvals | `allow-once` | Allow once | ⌘ Y | Alt Shift Y | Workbench, earliest pending approval, if it offers this option |
| Approvals | `allow-always` | Allow always | ⌥ ⌘ Y | Alt Shift Q | Workbench, earliest pending approval, if it offers this option |
| Approvals | `reject-once` | Reject once | ⌥ ⌘ Z | Alt Shift X | Workbench, earliest pending approval, if it offers this option |
| Approvals | `reject-always` | Reject always | ⌥ ⇧ ⌘ Z | Alt Shift W | Workbench, earliest pending approval, if it offers this option |

Строка `send` SHALL показывать две альтернативы: plain Enter (`⏎` / `Enter`) первой и Cmd/Ctrl+Enter (`⌘ ⏎` / `Ctrl Enter`) второй; обе отправляют prompt (spec agent-workbench-ui «Enter отправляет prompt, Shift+Enter переносит строку»; design.md change `composer-enter-to-send`, D1, D2, D6). Numpad Enter действует как Enter у строк `send` и `command-menu-run` и отдельной нотации на странице SHALL NOT добавлять (как numpad Enter у `file-tree-open`; D4). Shift+Enter в композере — стандартный перенос строки многострочного поля и строкой страницы SHALL NOT быть.

Сочетаний, которых нет среди привязок сборки, на странице НЕ SHALL быть. В этой сборке это Cmd/Ctrl+/, Cmd/Ctrl+Shift+F, Cmd/Ctrl+\\, Cmd/Ctrl+Shift+D, Cmd/Ctrl+Shift+Enter, Alt+Enter, Ctrl+\` и Ctrl+Shift+\`. Alt+←/→, зарезервированные за навигацией инспектора (DSK-18; решение пользователя Q2, 2026-11-19), привязаны навигацией кадров панели Protocol и показываются строкой `protocol-frame-move`; Alt+↑/↓ — навигация записей вида Log, строка `protocol-record-move`. Строка `toggle-protocol` — переключатель панели Protocol, как `toggle-files` для Files (spec agent-workbench-ui «Клавиатура панели Protocol»; design.md change `redesign-protocol-pane`, D11). Навигация дерева Files и меню команд после `/` — привязки app и показываются строками (решение пользователя Q3). Строка `go-to-approval` — привязка рабочего места, которая ставит клавиатурный фокус на полосу решения активного одобрения (spec agent-workbench-ui «Переход к ожидающему одобрению с клавиатуры»). Строки `allow-once`, `allow-always`, `reject-once`, `reject-always` — сочетания ответа, которые действуют с любого места рабочего места и отвечают самому раннему ожидающему одобрению активной сессии (spec agent-workbench-ui «Ответ на одобрение сочетанием с любого места рабочего места»); их клавиши различаются по платформам не только обозначениями. Стандартное поведение элементов управления строками НЕ SHALL показываться: Tab, Space и Enter на кнопке, правка и копирование текста в полях, перенос строки по Shift+Enter в композере.

#### Scenario: Полный список на Linux
- **WHEN** платформа — Linux, и пользователь открывает «Keyboard» без запроса поиска
- **THEN** таблица показывает пять групп и 24 строки таблицы выше в том же порядке, с клавишами из колонки «Windows, Linux»

#### Scenario: Строка «Send» показывает Enter и Cmd/Ctrl+Enter
- **WHEN** платформа — macOS, и пользователь открывает «Keyboard»
- **THEN** в группе `Composer` строка `send` показывает кейкапы `⏎` и `⌘ ⏎` как две альтернативы с действием `Send the message; it is queued while the session is busy` и местом `Composer`; отдельной строки для Shift+Enter нет

#### Scenario: Поиск строки «Send» по Enter
- **WHEN** пользователь вводит `enter`
- **THEN** среди найденных строк есть `send` (а также `file-tree-open` и `command-menu-run`, у которых тоже клавиша Enter)

#### Scenario: Сочетаний без поведения нет
- **WHEN** пользователь открывает «Keyboard»
- **THEN** на странице нет строк с клавишами `/`, `F`, `\`, `D`, `` ` `` и строки steering

#### Scenario: Строка «Agent commands»
- **WHEN** пользователь открывает «Keyboard»
- **THEN** под таблицей показана строка `settings-keyboard-footer`, а кнопок назначения или сброса сочетаний на странице нет

#### Scenario: Строка «Go to approval»
- **WHEN** платформа — macOS, и пользователь открывает «Keyboard»
- **THEN** в группе `Approvals` первая строка — `go-to-approval` с действием `Go to approval`, кейкапами `⇧`, `⌘`, `A` и местом `Workbench, while an approval is pending`; у строк `allow-once`, `allow-always`, `reject-once`, `reject-always` место — `Workbench, earliest pending approval, if it offers this option`; строка `reject-always` на macOS — кейкапы `⌥`, `⇧`, `⌘`, `Z`

#### Scenario: Поиск строки перехода
- **WHEN** пользователь вводит `ctrl shift a`
- **THEN** видна только группа `Approvals` со строкой `go-to-approval`

#### Scenario: Поиск сочетания ответа в чужой нотации
- **WHEN** платформа — macOS, и пользователь вводит `alt shift y`
- **THEN** видна только строка `allow-once` с кейкапами `⌘` и `Y`

#### Scenario: Строка «Open folder»
- **WHEN** платформа — macOS, и пользователь открывает «Keyboard»
- **THEN** в группе `Global` сразу после `new-session` стоит строка `open-folder` с действием `Open a folder as the project`, кейкапами `⌘` и `O` и местом `Workbench` (design.md change `add-empty-project-screen`, D7)

#### Scenario: Поиск строки «Open folder»
- **WHEN** пользователь вводит `ctrl o`
- **THEN** видна только группа `Global` со строкой `open-folder`

#### Scenario: Строки панели Protocol
- **WHEN** платформа — macOS, и пользователь открывает «Keyboard»
- **THEN** в группе `Navigation` сразу после `toggle-files` стоит `toggle-protocol` с кейкапами `⇧`, `⌘`, `I` и местом `Workbench`, а после `file-tree-open` — `protocol-frame-move` с кейкапами `⌥`, `←` или `⌥`, `→` и местом `Protocol pane, Frames view` и `protocol-record-move` с кейкапами `⌥`, `↑` или `⌥`, `↓` и местом `Protocol pane, Log view`

#### Scenario: Поиск строки панели Protocol
- **WHEN** пользователь вводит `ctrl shift i`
- **THEN** видна только группа `Navigation` со строкой `toggle-protocol`
