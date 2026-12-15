## ADDED Requirements

### Requirement: Объявление terminalEvents
Если соединение объявляет `terminal/*` (`clientCapabilities.terminal: true` — при раннере терминалов этого соединения, в том числе раннере моста встроенного агента; требование «Раннер терминалов на соединение» change `show-embedded-exec-output`) и клиент поддерживает поток терминала (capability `acp-terminal-client`, «Поток вывода и выхода терминала по запросу агента»), CodeLab SHALL добавлять в `InitializeRequest.clientCapabilities._meta.codelab` ключ `terminalEvents: {"version": 1}` (design.md change `stream-background-job-output`, D4). Требование дополняет «Объявление расширений CodeLab при initialize»: после этого change каждое объявление клиента в его сценариях дополнительно содержит `"terminalEvents": {"version": 1}`, если клиент объявляет `terminal`, а остальное в них не меняется. Без `terminal` ключ НЕ SHALL объявляться.

Расширение SHALL считаться согласованным, только если `agentCapabilities._meta.codelab.terminalEvents` — объект с `version`, равным целому JSON-числу `1`. Разбор — терпимый, как у остальных ключей: отсутствие, другая версия или неверная форма означают «не согласовано» без отказа `initialize`. Согласованность SHALL быть доступна как возможность соединения (`CodelabExtensions.terminalEvents`).

#### Scenario: Объявление клиента с терминалом
- **WHEN** CodeLab с `IoTerminalProcessRunner` выполняет `initialize`
- **THEN** `clientCapabilities.terminal` — `true`, а `clientCapabilities._meta.codelab` содержит `terminalEvents: {"version": 1}` вместе с прежними ключами (фикстура `acp/initialize-codelab-extensions`, роль `client`)

#### Scenario: Клиент без терминала
- **WHEN** CodeLab без исполнителя `terminal/*` выполняет `initialize`
- **THEN** ключа `terminalEvents` нет

#### Scenario: Ответ агента не той версии
- **WHEN** агент отвечает `agentCapabilities._meta.codelab.terminalEvents: {"version": 2}`
- **THEN** `initialize` успешен, `terminalEvents` не согласован, терминалы ведутся без потока

### Requirement: Расширение background на стороне клиента
CodeLab SHALL объявлять `clientCapabilities._meta.codelab.background: {"version": 1}`, только если хост клиента включил показ вывода фоновых задач (design.md change `stream-background-job-output`, D14, D17); от `terminal` объявление не зависит. Терминальный клиент `apps/codelab_cli` этот флаг не включает и ключ не объявляет (design.md change `stream-background-job-output`, решение Q10). Расширение SHALL считаться согласованным, только если `agentCapabilities._meta.codelab.background` — объект с `version`, равным целому JSON-числу `1`; разбор терпимый, как у остальных ключей (`CodelabExtensions.background`).

При согласовании `AcpClientApplication` SHALL:
- принимать уведомления `_codelab/background/output` и `_codelab/background/exit` и публиковать их клиентскому ядру сырыми `params` с поколением соединения (образец `UsageNotification`); разбор и проверку формы выполняет клиентское ядро (`acp-client-kit`, «Вывод фоновых задач в клиенте»);
- сохранять `_meta.codelab.background` кадров вызова в записи вызова;
- давать use case остановки задачи — запрос `_codelab/background/kill` с `sessionId` и `jobId` — и возвращать `state` из ответа или типизированную ошибку. Use case работает для меток обеих моделей (`kind: "local"` и `kind: "terminal"`); свой терминал клиента он НЕ SHALL завершать.

Без согласования уведомления `_codelab/background/*` SHALL игнорироваться с диагностикой без текста, а остановка НЕ SHALL отправляться. Уведомления прежнего поколения соединения SHALL отсеиваться, как остальные входящие кадры.

#### Scenario: Объявление по флагу хоста
- **WHEN** клиентский хост включил показ вывода фоновых задач и выполняет `initialize`
- **THEN** `clientCapabilities._meta.codelab` содержит `background: {"version": 1}`; без флага хоста ключа нет

#### Scenario: Уведомления без согласования
- **WHEN** агент не ответил ключом `background`, но прислал `_codelab/background/output`
- **THEN** уведомление не попадает в клиентское ядро, в диагностике событие без текста вывода

#### Scenario: Остановка задачи
- **WHEN** расширение согласовано, и пользователь останавливает задачу `job_1` сессии `s1`
- **THEN** агент получает `_codelab/background/kill` с `sessionId: "s1"` и `jobId: "job_1"`; ответ `{"state":"killed"}` возвращается use case как `killed`; ответ `-32602` возвращается типизированной ошибкой без падения клиента
