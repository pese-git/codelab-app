## MODIFIED Requirements

### Requirement: stdio-транспорт MCP
`StdioProcessTransport` пакета `codelab_agent_io` (`lib/src/mcp/stdio_process_transport.dart`) SHALL реализовывать порт ядра `McpTransport`:
- **Запуск.** Процесс `command` с `args` в рабочей папке сессии; родительское окружение не наследуется. Ошибка запуска — `McpTransportException` с причиной `spawn failed: …`, отменённый до запуска `cancel` — `cancelled`. `open` получает логгер сессии (с `session_id`) и пишет через него события транспорта.
- **Окружение.** Только переменные базового набора §4.5 (`PATH`, `HOME`, `USER`, `LANG`, `LC_ALL`, `TMPDIR`, `SHELL`) со значениями хоста и `env` сервера поверх них (ENV-6); список — общий allowlist `codelab_agent_io`.
- **Кадры.** Одна строка UTF-8 на сообщение. Исходящее сообщение с переводом строки SHALL отклоняться до записи. Входящая строка ровно 16 МиБ SHALL приниматься, длиннее — закрывать транспорт с причиной `message too large`. stderr SHALL читаться всегда и попадать в лог `mcp.server.stderr` только уровнем debug, не больше 4 КиБ на строку.
- **Закрытие.** Пока процесс сервера жив, снять его потомков; закрыть stdin, ждать выхода 2 с; затем завершить дерево через `ProcessTree` пакета `codelab_process` со сроком 5 с (spec process-tree-termination «Завершение дерева дочерних процессов»; design.md change `add-client-process-tree-termination`, D9): `SIGTERM` серверу, если он не вышел, и живым потомкам из снимка одним проходом, общий срок 5 с от `SIGTERM` для всего дерева, `SIGKILL` выжившим. Потомок SHALL NOT получать `SIGKILL` раньше срока из-за того, что сервер вышел раньше. Отказ снимка таблицы процессов — requirement «Остановка своего процесса без обхода дерева» spec `agent-execution-env`. Лог `mcp.server.closed {server, transport, exit_code}` с `session_id`.

#### Scenario: Окружение по allowlist
- **WHEN** тестовый процесс хоста имеет `SECRET_X=1`, а сервер запускается с `env: [{"name":"API_KEY","value":"k"}]`
- **THEN** процесс сервера видит `API_KEY=k` и `PATH` хоста и не видит `SECRET_X`

#### Scenario: Сервер не выходит по EOF
- **WHEN** процесс сервера игнорирует закрытие stdin и `SIGTERM`
- **THEN** `close()` завершает его `SIGKILL` вместе с потомками не позже 10 с

#### Scenario: Ошибка запуска
- **WHEN** `command` указывает на несуществующий файл
- **THEN** подключение заканчивается `mcp.server.failed` с причиной `spawn failed: …`, сессия создаётся без инструментов сервера

#### Scenario: Потомок переживает выход сервера по EOF
- **WHEN** процесс сервера запустил в фоне потомка, игнорирующего EOF и `SIGTERM`, и сам выходит по закрытию stdin
- **THEN** вышедший сервер сигналов не получает, потомок получает `SIGTERM` и через 5 с `SIGKILL`, потомка нет в таблице процессов, `close()` завершается не позже 10 с
