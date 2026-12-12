## ADDED Requirements

### Requirement: Вывод фоновых задач встроенного агента клиенту
Встроенный агент SHALL исполнять фоновые команды через `localEnv` хоста (`kind: local`) при любом `clientCapabilities.terminal`, как до change `stream-background-job-output`: запросы `fs/*` и `terminal/*` клиенту НЕ SHALL отправляться (требование «Локальное исполнение и containment» не меняется; design.md change `stream-background-job-output`, D3, D16). Если клиент согласовал расширение `background`, вывод, выход и остановка фоновых задач SHALL идти по требованию `agent-acp-server` «Расширение background на стороне агента» через `InProcessAcpLink` (D13, D14).

Закрытие клиентского конца (Reconnect, выход клиента) и `EmbeddedAgent.dispose()` SHALL останавливать фоновые задачи прежним правилом локальной задачи; поток `_codelab/background/*` после закрытия конца НЕ SHALL отправляться.

#### Scenario: Вывод фоновой задачи встроенного агента
- **WHEN** клиент объявил `terminal` и `background`, а сценарий модели в профиле `embedded-cli` с режимом `bypass` вызывает `exec` с `run_in_background: true` для команды, которая печатает строку и продолжает работать
- **THEN** процесс запущен локально, запись `job` — `kind: "local"`; клиент получает финальный `tool_call_update` с `_meta.codelab.background` (`kind: "local"`) и затем `_codelab/background/output` с этой строкой; ни одного `terminal/*` и `fs/*` (`codelab_embedded`; фикстура `acp/tool-exec-background-local-stream`)

#### Scenario: Остановка из клиента встроенного агента
- **WHEN** задача из предыдущего сценария работает, и клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** процесс задачи и его потомок не живы, ответ `{"state": "killed"}`, затем `_codelab/background/exit` с `killedBy: "user"` (`codelab_embedded`, Dart VM, настоящий `LocalExecutionEnv`)

#### Scenario: Закрытие клиентского конца
- **WHEN** встроенный агент с согласованным `background` ведёт работающую фоновую задачу, и клиент закрывает свой конец
- **THEN** задача остановлена, после закрытия конца ни одного `_codelab/background/*` не отправлено, ошибок отправки в лог не попало
