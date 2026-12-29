## MODIFIED Requirements

### Requirement: Ответ на terminal-запрос только в соединение запроса
Ответ на `terminal/create`, `terminal/output`, `terminal/wait_for_exit`, `terminal/kill` и `terminal/release` — и результат, и ошибка — SHALL отправляться только в то соединение, из которого пришёл запрос (design.md change `add-client-process-shutdown-on-exit`, D15). Если за время обработки транспорт заменён (Connect, Reconnect) или ядро ACP-клиента закрыто, CodeLab SHALL NOT отправлять ответ и SHALL записывать в журнал событие отброшенного устаревшего результата (`event_ignored`, `reason: stale_generation`) с поколением соединения запроса, без команды и путей.

Если соединение оборвалось без смены поколения и ядро остаётся открытым, CodeLab SHALL NOT отправлять результат или ошибку по запросам `terminal/create`, `terminal/output`, `terminal/wait_for_exit`, `terminal/kill` и `terminal/release` из оборванного соединения. Для каждого такого запроса CodeLab SHALL записать ровно одно событие `event_ignored` с `reason: connection_lost`, поколением соединения запроса, `method` и `request_id`, без команды и путей. Поле `kind` этого события SHALL быть таким:

- `terminal_response` — для `terminal/output`, `terminal/wait_for_exit`, `terminal/kill` и `terminal/release`, а также для `terminal/create`, запуск которого после обрыва закончился ошибкой;
- `terminal_create_request` — для `terminal/create`, который дошёл до обработчика уже после обрыва; процесс SHALL NOT запускаться;
- `terminal_create_result` — для `terminal/create`, процесс которого успешно запустился после обрыва; CodeLab SHALL завершить этот процесс и SHALL NOT регистрировать его `terminalId`.

Это правило относится к ответам, отправка которых не началась до того, как клиент зафиксировал обрыв. Сбой уже начатой отправки остаётся ошибкой транспорта и попадает в диагностику.

#### Scenario: Обрыв соединения во время ожидания процесса
- **WHEN** клиент обрабатывает `terminal/wait_for_exit`, `terminal/kill` или `terminal/release`, соединение обрывается и ожидание процесса завершается успешно или с ошибкой до переподключения
- **THEN** клиент не пытается отправить ответ, не создаёт диагностику ошибки отправки и записывает `event_ignored` с `reason: connection_lost`

#### Scenario: Запрос из очереди после обрыва соединения
- **WHEN** запрос `terminal/output`, `terminal/wait_for_exit`, `terminal/kill` или `terminal/release` поступил в очередь до обрыва соединения, а до обработчика дошёл после обрыва без переподключения
- **THEN** клиент отбрасывает запрос до обращения к процессу, не отправляет ответ, не создаёт диагностику ошибки отправки и записывает `event_ignored` с `kind: terminal_response` и `reason: connection_lost`

#### Scenario: Запрос terminal/create из очереди после обрыва соединения
- **WHEN** запрос `terminal/create` поступил в очередь до обрыва соединения, а до обработчика дошёл после обрыва без переподключения
- **THEN** процесс не запускается, ответ не отправляется, в журнале одно событие `event_ignored` с `kind: terminal_create_request` и `reason: connection_lost`

#### Scenario: Запуск terminal/create закончился ошибкой после обрыва соединения
- **WHEN** агент прислал `terminal/create`, соединение оборвалось, пока процесс запускается, и запуск закончился ошибкой до переподключения
- **THEN** клиент не пытается отправить ошибку агенту, не создаёт диагностику ошибки отправки и записывает одно событие `event_ignored` с `kind: terminal_response`, `reason: connection_lost`, `method: terminal/create` и `request_id` запроса

#### Scenario: Процесс terminal/create запустился после обрыва соединения
- **WHEN** агент прислал `terminal/create`, соединение оборвалось, пока процесс запускается, и процесс успешно запустился до переподключения
- **THEN** процесс завершается, `terminalId` не регистрируется, ответ не отправляется, в журнале одно событие `event_ignored` с `kind: terminal_create_result` и `reason: connection_lost`

#### Scenario: Reconnect во время terminal/kill
- **WHEN** агент вызвал `terminal/kill` для процесса, игнорирующего `SIGTERM`, и до ответа пользователь выполняет Reconnect к новому агенту
- **THEN** процесс завершён, ответ на `terminal/kill` не отправляется ни старому, ни новому агенту, в журнале есть `event_ignored` с `reason: stale_generation`

#### Scenario: Reconnect во время terminal/wait_for_exit
- **WHEN** агент ждёт `terminal/wait_for_exit`, и транспорт заменяется до выхода процесса
- **THEN** процесс завершён заменой соединения, ответ на `terminal/wait_for_exit` новому агенту не отправляется

#### Scenario: Reconnect во время запуска terminal/create
- **WHEN** агент прислал `terminal/create`, и транспорт заменяется, пока процесс запускается
- **THEN** запущенный процесс завершается, `terminalId` не регистрируется, ответ новому агенту не отправляется
