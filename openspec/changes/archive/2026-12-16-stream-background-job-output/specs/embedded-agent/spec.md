## ADDED Requirements

### Requirement: Вывод и остановка фоновых задач встроенного агента
Где исполняется фоновая команда встроенного агента, SHALL определять требование «Локальное исполнение и containment» в редакции change `show-embedded-exec-output`; этот change его не меняет (design.md change `stream-background-job-output`, D3, D16). Если клиент согласовал расширение `background`, вывод и остановка SHALL идти по требованию `agent-acp-server` «Расширение background на стороне агента» через `InProcessAcpLink` (D13, D14):
- **команды исполняются локально** (`execThroughClient: false`, клиент без `terminal`, обязательная песочница записи) — задача `kind: local`; вывод и выход SHALL идти клиенту уведомлениями `_codelab/background/output` и `_codelab/background/exit`, запросы `fs/*` и `terminal/*` клиенту НЕ SHALL отправляться;
- **команды исполняются через `terminal/*` клиента** (`execThroughClient` и `terminal` клиента) — задача `kind: terminal`; финальный кадр вызова SHALL нести `_meta.codelab.background` с `kind: "terminal"` рядом с блоком `terminal`, уведомления `_codelab/background/output` и `/exit` по задаче НЕ SHALL отправляться (вывод клиент показывает снимком своего терминала), а `_codelab/background/kill` SHALL останавливать задачу через `terminal/kill` и ровно один `terminal/release`.

Закрытие клиентского конца (Reconnect, выход клиента) и `EmbeddedAgent.dispose()` SHALL останавливать задачи `kind: local` прежним правилом локальной задачи и переводить задачи `kind: terminal` в `lost` (терминалы завершает клиент); поток `_codelab/background/*` после закрытия конца НЕ SHALL отправляться.

#### Scenario: Вывод фоновой задачи встроенного агента
- **WHEN** агент открыт без `execThroughClient`, клиент объявил `terminal` и `background`, а сценарий модели в профиле `embedded-cli` с режимом `bypass` вызывает `exec` с `run_in_background: true` для команды, которая печатает строку и продолжает работать
- **THEN** процесс запущен локально, запись `job` — `kind: "local"`; клиент получает финальный `tool_call_update` с `_meta.codelab.background` (`kind: "local"`) и затем `_codelab/background/output` с этой строкой; ни одного `terminal/*` и `fs/*` (`codelab_embedded`; фикстура `acp/tool-exec-background-local-stream`)

#### Scenario: Остановка из клиента встроенного агента
- **WHEN** задача из предыдущего сценария работает, и клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** процесс задачи и его потомок не живы, ответ `{"state": "killed"}`, затем `_codelab/background/exit` с `killedBy: "user"` (`codelab_embedded`, Dart VM, настоящий `LocalExecutionEnv`)

#### Scenario: Фоновая задача через терминал клиента
- **WHEN** агент открыт с `execThroughClient: true` (change `show-embedded-exec-output`), клиент объявил `terminal` и `background`, модель запускает фоновую задачу, а затем клиент отправляет `_codelab/background/kill` с её `jobId`
- **THEN** финальный кадр вызова несёт блок `terminal` первым и `_meta.codelab.background` с `kind: "terminal"`; ни одного `_codelab/background/output` и `_codelab/background/exit`; на остановку клиент получает `terminal/kill` и ровно один `terminal/release`, ответ — `{"state": "killed"}`, итоговая запись `job` — `killedBy: "user"` (`codelab_embedded`, тестовый ACP-клиент, отвечающий на `terminal/*`)

#### Scenario: Закрытие клиентского конца
- **WHEN** встроенный агент с согласованным `background` и локальным исполнением ведёт работающую фоновую задачу, и клиент закрывает свой конец
- **THEN** задача остановлена, после закрытия конца ни одного `_codelab/background/*` не отправлено, ошибок отправки в лог не попало
