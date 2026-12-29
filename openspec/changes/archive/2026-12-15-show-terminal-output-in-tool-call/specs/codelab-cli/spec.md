## ADDED Requirements

### Requirement: Вывод терминала вызова в CLI
REPL и TUI SHALL NOT печатать вывод терминалов `ToolCallView.terminals` (design.md change `show-terminal-output-in-tool-call`, D11): CLI не печатает и текстовый вывод инструментов, строка вызова остаётся одной строкой (требование «Рендер хода в REPL»). Публикация `SessionView`, в которой изменились только снимки терминалов, SHALL NOT порождать в REPL новых строк, а в TUI SHALL NOT менять строки ленты.

#### Scenario: Изменение вывода терминала в REPL
- **WHEN** во время хода REPL получает пять публикаций `SessionView`, в которых меняется только вывод терминала вызова `exec`
- **THEN** вывод REPL за это время не меняется, а строка вызова печатается так же, как без терминала
