## ADDED Requirements

### Requirement: Вывод терминала в элементе вызова
`ToolCallView` SHALL нести `terminals` — список `TerminalOutputView` по блокам `terminal` текущего `content` вызова в порядке блоков, без повторов одного `terminalId` (design.md change `show-terminal-output-in-tool-call`, D2, D7). Для каждого блока:
- снимок терминала с этим `terminalId` есть в `AcpSession.terminals` сессии и привязан к этому вызову в том же ходе, в котором строится элемент вызова (acp-terminal-client «Привязка снимка терминала к вызову») — `TerminalOutputView.available` с очищенным текстом (требование «Очистка текста терминала»), признаком `truncated` и статусом `running` или `exited` (`exitCode`, `signal`);
- иначе (снимка нет, он не привязан или привязан тем же `toolCallId` в другом ходе) — `TerminalOutputView.unavailable` с `terminalId`.

Список SHALL строиться только по текущему `content`: если поздний `tool_call_update` заменил `content` без блока терминала, `terminals` SHALL быть пустым (ACP `ToolCallUpdate.content` заменяет коллекцию, `17-Schema.md`). `textOutput` SHALL оставаться прежним.

Проекция SHALL сохранять равенство инкрементальной проекции и проекции с нуля (требование «Инкрементальная проекция транскрипта»), в том числе когда между снимками сессии меняются только снимки терминалов. Публикация, в которой изменились только снимки терминалов, SHALL давать новый `SessionView` с новым `revision`, но SHALL NOT менять `SessionView.status`, SHALL NOT делать сессию непрочитанной (`isUnread`) и SHALL NOT запускать запись снимка восстановления.

#### Scenario: Работающий терминал в вызове
- **WHEN** агент встроил в вызов `call_1` терминал, процесс которого напечатал `building…` и ещё работает
- **THEN** `ToolCallView.terminals` вызова `call_1` содержит один `TerminalOutputView.available` с текстом `building…` и статусом `running`

#### Scenario: Завершённый и освобождённый терминал
- **WHEN** процесс терминала вызова `call_1` вышел с кодом 1, терминал освобождён, а `content` вызова по-прежнему содержит блок терминала
- **THEN** `ToolCallView.terminals` содержит `available` со статусом `exited` и `exitCode: 1`, текст вывода сохранён

#### Scenario: Блок убран заменой content
- **WHEN** финальный `tool_call_update` вызова `call_1` пришёл с `content` из одного текстового блока
- **THEN** `ToolCallView.terminals` пуст, а `textOutput` содержит текст финального кадра

#### Scenario: Терминал недоступен
- **WHEN** сессия загружена через `session/load`, и реплей содержит вызов с блоком `terminal`
- **THEN** `ToolCallView.terminals` этого вызова содержит `TerminalOutputView.unavailable` с `terminalId` блока, и проекция не падает

#### Scenario: Тот же toolCallId в другом ходе
- **WHEN** в транскрипте сессии есть ход реплея с вызовом `call_0` и блоком `term-3` и новый ход с вызовом `call_0` и блоком `term-3`, а снимок `term-3` привязан живым кадром нового хода
- **THEN** `ToolCallView.terminals` вызова `call_0` нового хода содержит `available`, а вызова `call_0` хода реплея — `unavailable`

#### Scenario: Свойство на изменениях терминала
- **WHEN** выполняется `transcript_projector_test.dart` на последовательности снимков, где между изменениями ходов меняется только вывод терминалов
- **THEN** на каждом шаге инкрементальная проекция равна проекции с нуля

#### Scenario: Вывод фоновой сессии не делает её непрочитанной
- **WHEN** у неактивной сессии без идущего хода меняется вывод работающего терминала
- **THEN** её `SessionView` получает новый `revision`, `isUnread` и `status` не меняются

### Requirement: Очистка текста терминала
Текст `TerminalOutputView.available` SHALL строиться из хвоста снимка чистой функцией `codelab_client_core` (design.md change `show-terminal-output-in-tool-call`, D8):
- последовательности ESC SHALL удаляться: CSI (`ESC [` … финальный байт `0x40`–`0x7E`), OSC (`ESC ]` … `BEL` или `ESC \`), прочие двухсимвольные `ESC x`; незавершённая последовательность в конце SHALL отбрасываться;
- `\r\n` SHALL считаться переводом строки и заменяться на `\n`; одиночный `\r` SHALL возвращать курсор в начало текущей строки: следующие символы SHALL перезаписывать существующие посимвольно, а не перезаписанный остаток строки SHALL сохраняться;
- `\b` SHALL сдвигать курсор на один символ назад в пределах текущей строки (следующий символ перезаписывает символ под курсором) и SHALL NOT переходить через `\n`;
- прочие управляющие символы C0 (кроме `\t` и `\n`), DEL, C1 и символы управления направлением письма (U+202A–U+202E, U+2066–U+2069) SHALL удаляться.

Цвета и стили SHALL NOT сохраняться. Виджеты и CLI SHALL получать уже очищенный текст и SHALL NOT разбирать сырой вывод.

#### Scenario: Цвет и заголовок окна
- **WHEN** вывод терминала — `\x1b[31mFAIL\x1b[0m test\x1b]0;title\x07`
- **THEN** текст `TerminalOutputView` — `FAIL test`

#### Scenario: Индикатор прогресса через возврат каретки
- **WHEN** вывод терминала — `10%\r50%\r100%\ndone\n`
- **THEN** текст `TerminalOutputView` — `100%\ndone\n`

#### Scenario: Возврат каретки в конце порции
- **WHEN** вывод терминала — `abc\r`
- **THEN** текст `TerminalOutputView` — `abc`

#### Scenario: Частичная перезапись строки
- **WHEN** вывод терминала — `abcdef\rxy`
- **THEN** текст `TerminalOutputView` — `xycdef`

#### Scenario: Подмена направления письма
- **WHEN** вывод терминала содержит U+202E
- **THEN** текст `TerminalOutputView` его не содержит
