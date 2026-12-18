## Purpose

Реализация CodeLab самого Agent Client Protocol (ACP) — обработка сообщений JSON-RPC 2.0, handshake `initialize`, настройка сессии и жизненный цикл prompt turn, а также идемпотентная обработка получаемого потока событий. Эта capability — граница wire-протокола между CodeLab и любым ACP-совместимым агентом; её нормативный источник — `docs/protocols/acp/protocol/`.
## Requirements
### Requirement: Официальный источник истины ACP
CodeLab SHALL реализовывать поведение ACP в соответствии с `docs/protocols/acp/protocol/` и `docs/protocols/acp/protocol/17-Schema.md`.

#### Scenario: Изменение протокольного контракта
- **WHEN** реализуются модели или методы сообщений ACP
- **THEN** они соответствуют официальной документации протокола и файлам схемы

#### Scenario: Требуется собственное расширение
- **WHEN** CodeLab добавляет собственные протокольные данные или методы
- **THEN** собственные данные используют `_meta`, а имена собственных методов начинаются с `_`

### Requirement: Обработка сообщений JSON-RPC 2.0
CodeLab SHALL кодировать, декодировать и валидировать сообщения ACP как запросы, ответы и уведомления JSON-RPC 2.0. Незнакомые корневые поля в result-объектах ответов агента и в уведомлениях `session/update` (на любом уровне вложенности) SHALL игнорироваться при decode, а не приводить к отказу всего сообщения; игнорируемое поле CodeLab НЕ SHALL интерпретировать, использовать или сохранять.

#### Scenario: Валидное входящее сообщение
- **WHEN** получено валидное JSON-RPC сообщение ACP
- **THEN** `codelab_acp_protocol` декодирует его в типизированную модель

#### Scenario: Невалидное входящее сообщение
- **WHEN** получен невалидный JSON или невалидная форма ACP
- **THEN** CodeLab выдаёт типизированную протокольную ошибку и не падает

#### Scenario: Незнакомое поле в ответе агента
- **WHEN** result-объект ответа агента (например, `session/new`) содержит корневое поле, которого нет в типизированной модели CodeLab (например, `models`), на верхнем уровне или во вложенном объекте
- **THEN** CodeLab decode'ит остальную, известную часть ответа без ошибки, молча игнорируя незнакомое поле, и продолжает работу как с совместимым ответом

#### Scenario: Структурно невалидный ответ агента по-прежнему отвергается
- **WHEN** result-объект ответа агента не является JSON-объектом, не содержит обязательного поля, содержит поле известного имени неверного типа или значение неизвестного discriminator
- **THEN** CodeLab выдаёт типизированную протокольную ошибку, как и для любой другой невалидной формы ACP-сообщения

#### Scenario: Незнакомое поле в уведомлении session/update
- **WHEN** уведомление `session/update` известного вида (например, `agent_message_chunk`) содержит корневое поле, которого нет в типизированной модели CodeLab (например, `messageId`), на верхнем уровне или во вложенном объекте
- **THEN** CodeLab decode'ит остальную, известную часть обновления без ошибки, молча игнорируя незнакомое поле, и применяет обновление к состоянию сессии как совместимое

#### Scenario: Структурно невалидное уведомление session/update по-прежнему отвергается
- **WHEN** уведомление `session/update` известного вида не содержит обязательного поля, содержит поле известного имени неверного типа или значение неизвестного discriminator внутри известного вида (например, `type` content-блока)
- **THEN** CodeLab выдаёт типизированную протокольную ошибку и не применяет обновление к состоянию сессии

#### Scenario: Незнакомое поле вне ответов агента и session/update
- **WHEN** параметры запроса, который отправляет CodeLab, либо параметры запроса, присланного агентом (`session/request_permission`, `fs/*`, `terminal/*`), содержат незнакомое корневое поле
- **THEN** CodeLab продолжает выдавать типизированную протокольную ошибку

### Requirement: Неподдерживаемые запросы агента отклоняются как Method not found
CodeLab SHALL отвечать JSON-RPC ошибкой `-32601` «Method not found» с тем же `id` на каждый входящий запрос агента, метод которого CodeLab не обрабатывает, и SHALL оставаться работоспособным после такого запроса. CodeLab НЕ SHALL отвечать на входящие уведомления с неизвестным методом.

#### Scenario: Кастомный запрос агента
- **WHEN** агент присылает запрос с методом, начинающимся с `_` (например, `_vendor/feature`), которого CodeLab не поддерживает
- **THEN** CodeLab отправляет ответ с `error.code = -32601` и тем же `id`, не выполняя никаких действий по этому запросу

#### Scenario: Неизвестный стандартный метод
- **WHEN** агент присылает запрос с методом, которого нет среди обрабатываемых CodeLab
- **THEN** CodeLab отправляет ответ `-32601 Method not found` с тем же `id`

#### Scenario: Соединение продолжает работать
- **WHEN** CodeLab отклонил неподдерживаемый запрос агента
- **THEN** соединение остаётся в состоянии готовности, а последующие поддерживаемые сообщения обрабатываются как обычно

#### Scenario: Неизвестное уведомление не получает ответа
- **WHEN** агент присылает уведомление (сообщение без `id`) с неизвестным методом, например `_auth/status_update`
- **THEN** CodeLab ничего не отправляет в ответ и не считает это ошибкой

### Requirement: Инициализация и capabilities
CodeLab SHALL выполнять `initialize` перед настройкой сессии и SHALL учитывать согласованную версию протокола и capabilities. Незнакомые поля в ответе агента на `initialize` — как внутри capability-объектов (`agentCapabilities` и всё, что вложено под ним — `sessionCapabilities`, `mcpCapabilities`, `promptCapabilities` и их дочерние объекты), так и на корневом уровне ответа — SHALL игнорироваться при decode, а не приводить к отказу всего `initialize`.

#### Scenario: Совместимая версия протокола
- **WHEN** агент отвечает на `initialize` поддерживаемой `protocolVersion`
- **THEN** CodeLab сохраняет информацию об агенте, capabilities и переходит в состояние готовности к созданию сессии

#### Scenario: Неподдерживаемая версия протокола
- **WHEN** агент отвечает неподдерживаемой `protocolVersion`
- **THEN** CodeLab закрывает соединение и показывает пользователю понятную ошибку несовместимости

#### Scenario: Незнакомое поле внутри capability-объекта
- **WHEN** ответ на `initialize` содержит внутри `agentCapabilities` (включая вложенные `sessionCapabilities`/`mcpCapabilities`/`promptCapabilities`) поле, которого нет в типизированной модели CodeLab
- **THEN** CodeLab decode'ит остальную, понятную часть `agentCapabilities` без ошибки, молча игнорируя незнакомое поле, и продолжает handshake как при совместимой версии протокола

#### Scenario: Незнакомое поле на корневом уровне ответа initialize
- **WHEN** ответ на `initialize` содержит вне `agentCapabilities` корневое поле, которого нет в типизированной модели CodeLab
- **THEN** CodeLab decode'ит остальную часть ответа без ошибки, игнорируя незнакомое поле

#### Scenario: Незнакомое поле в параметрах запроса initialize
- **WHEN** параметры запроса `initialize` (а не ответа на него) содержат незнакомое корневое поле
- **THEN** CodeLab продолжает выдавать типизированную протокольную ошибку

### Requirement: Настройка сессии
CodeLab SHALL поддерживать `session/new` и SHALL вызывать `session/load` только когда доступен `agentCapabilities.loadSession`. При `session/load` CodeLab SHALL восстанавливать историю, которую агент повторяет уведомлениями `session/update` до ответа на запрос, и SHALL NOT считать сессию загруженной до ответа.

#### Scenario: Создаётся новая сессия
- **WHEN** пользователь создаёт сессию
- **THEN** CodeLab отправляет `session/new` с абсолютным `cwd` и сохраняет полученный `sessionId`

#### Scenario: Load session не поддерживается
- **WHEN** агент не заявляет `loadSession`
- **THEN** CodeLab не предлагает и не вызывает `session/load`

#### Scenario: Загруженная сессия показывает повторённую историю
- **WHEN** агент в ответ на `session/load` присылает до ответа `user_message_chunk`, `tool_call` с итоговым статусом и `agent_message_chunk`, а затем отвечает на запрос
- **THEN** после ответа сессия содержит завершённый ход с репликой пользователя в prompt, вызовом инструмента с его статусом и ответом агента, и ни один ход реплея не показан выполняющимся

#### Scenario: Границы ходов в реплее
- **WHEN** в реплее `user_message_chunk` следует за ответом агента
- **THEN** CodeLab начинает новый ход, а подряд идущие `user_message_chunk` объединяет в одну реплику пользователя

#### Scenario: Сессионные обновления реплея
- **WHEN** в реплее приходят `current_mode_update`, `config_option_update`, `available_commands_update` и `session_info_update`
- **THEN** CodeLab применяет их к сессии (текущий режим, опции, команды, заголовок), а режимы и опции из ответа на `session/load` имеют приоритет

#### Scenario: Ошибка session/load
- **WHEN** агент отвечает на `session/load` ошибкой после части реплея
- **THEN** CodeLab не создаёт сессию и отбрасывает накопленные обновления реплея

#### Scenario: Режим и заголовок вне хода
- **WHEN** агент присылает `current_mode_update` или `session_info_update` при отсутствии активного хода
- **THEN** CodeLab обновляет текущий режим или заголовок сессии; `session_info_update` без `title` заголовок не меняет

### Requirement: Жизненный цикл prompt turn
CodeLab SHALL поддерживать `session/prompt`, потоковые `session/update`, `session/request_permission`, `session/cancel` и финальный ответ `session/prompt` со `stopReason`. Уведомление `session/update` с незнакомым видом обновления (`sessionUpdate`) SHALL пропускаться без ошибки и без изменения состояния сессии.

Payload пропущенного уведомления SHALL попадать только в трассу `category=protocol` и только при базовой политике payload `full` (structured-logging «Protocol tracing выключен по умолчанию в release»). При `metadataOnly` ни одна запись журнала о пропуске payload SHALL NOT нести.

#### Scenario: Prompt стримит обновления
- **WHEN** пользователь отправляет prompt
- **THEN** CodeLab отправляет `session/prompt` и рендерит входящие уведомления `session/update` как типизированные события таймлайна

#### Scenario: Prompt завершается
- **WHEN** агент отвечает на `session/prompt` со `stopReason`
- **THEN** CodeLab помечает активный prompt turn как completed, failed, refused, maxed или cancelled в соответствии со stop reason

#### Scenario: Ответ агента с дополнительным полем доходит до таймлайна
- **WHEN** агент во время prompt turn присылает `agent_message_chunk` с корневым полем, которого нет в типизированной модели (например, `messageId`)
- **THEN** CodeLab добавляет текст чанка в ответ агента в таймлайне так же, как для чанка без этого поля

#### Scenario: Незнакомый вид обновления пропускается
- **WHEN** агент присылает `session/update`, чей `sessionUpdate` не входит в виды, известные CodeLab (например, `usage_update`)
- **THEN** CodeLab не меняет состояние сессии, не создаёт диагностику уровня error, записывает в application-журнал одну запись уровня DEBUG с видом обновления и идентификатором сессии без содержимого, и продолжает обрабатывать последующие обновления и ответ на `session/prompt`

#### Scenario: Payload пропущенного обновления при политике full
- **WHEN** CodeLab с базовой политикой payload `full` пропускает `session/update` незнакомого вида
- **THEN** CodeLab дополнительно записывает в журнал `category=protocol` событие `Skipped unsupported ACP session update.` с видом обновления, идентификатором сессии и полным payload уведомления после маскирования секретов, а application-журнал (console, `application.log`, сервер логов) payload не получает (`payload_policy_diagnostics_test.dart`, «full: запись с payload в категории protocol»)

#### Scenario: Payload пропущенного обновления при политике metadataOnly
- **WHEN** CodeLab с базовой политикой payload `metadataOnly` пропускает `session/update` незнакомого вида с текстом в обновлении
- **THEN** ни одна запись `Skipped unsupported ACP session update.` не содержит `payload`, а текст обновления не виден ни в журнале, ни в диагностике (`payload_policy_diagnostics_test.dart`, «metadataOnly: запись без payload»)

### Requirement: Идемпотентные переходы состояния
CodeLab SHALL обрабатывать дублирующиеся, запоздавшие или чередующиеся события потока, не повреждая видимое состояние сессии. Чанки содержимого (`agent_message_chunk`, `agent_thought_chunk`, `user_message_chunk`) SHALL считаться приращениями и SHALL NOT дедуплицироваться по равенству: ACP не даёт им ключа, по которому повторную доставку можно отличить от следующей дельты с тем же текстом. Обновление-снимок SHALL считаться дублем, только если оно равно последнему полученному в ходе обновлению того же вида.

#### Scenario: Приходит дублирующееся обновление
- **WHEN** одно и то же обновление-снимок сессии (`tool_call`, `tool_call_update`, `plan`, `current_mode_update` и другие обновления, не являющиеся чанками) доставлено более одного раза
- **THEN** CodeLab не дублирует видимые сообщения, approvals или записи tool call

#### Scenario: Снимок возвращается к прежнему значению
- **WHEN** в одном ходе агент присылает `plan` A, затем `plan` B, затем снова `plan` A (или так же `current_mode_update`)
- **THEN** CodeLab применяет третье обновление, и текущим становится A, а не B

#### Scenario: Повторяющиеся одинаковые чанки
- **WHEN** агент присылает несколько `agent_message_chunk` (или `agent_thought_chunk`, `user_message_chunk`) с одинаковым текстом, подряд или вперемешку с другими обновлениями
- **THEN** CodeLab сохраняет каждую дельту, и видимый текст равен склейке всех присланных дельт

#### Scenario: Запоздавшее обновление после cancel
- **WHEN** запоздавший `session/update` приходит после `session/cancel`, но до ответа на prompt
- **THEN** CodeLab принимает его, не выводя turn из потока отмены

### Requirement: Исходящий session/set_config_option
CodeLab SHALL поддерживать исходящий метод `session/set_config_option` (request: `sessionId`, `configId`, `value`; response: полный обновлённый список `configOptions`) для изменения ранее объявленного агентом `SessionConfigOption`.

#### Scenario: Пользователь меняет значение опции
- **WHEN** активная сессия имеет `SessionConfigOption` с `id`, и пользователь выбирает новое значение из его `options`
- **THEN** CodeLab отправляет `session/set_config_option` с этим `configId` и выбранным `value`, и по ответу заменяет весь список `configOptions` сессии присланным агентом

#### Scenario: Агент отклоняет значение
- **WHEN** агент отвечает на `session/set_config_option` ошибкой JSON-RPC
- **THEN** CodeLab не изменяет `configOptions` сессии и показывает диагностику ошибки, не оставляя UI в неопределённом состоянии

### Requirement: Config option update применяется независимо от активного turn
CodeLab SHALL применять `SessionUpdate.configOptionUpdate` к `configOptions` сессии независимо от того, есть ли у сессии активный prompt turn — по ACP-спеке агент может прислать это обновление в любой момент сессии, а не только во время turn.

#### Scenario: Обновление приходит без активного turn
- **WHEN** сессия не имеет активного prompt turn, и агент присылает `SessionUpdate.configOptionUpdate`
- **THEN** CodeLab заменяет `configOptions` сессии присланным списком

#### Scenario: Обновление приходит во время активного turn
- **WHEN** у сессии есть активный prompt turn, и агент присылает `SessionUpdate.configOptionUpdate`
- **THEN** CodeLab заменяет `configOptions` сессии присланным списком и дополнительно записывает обновление в историю активного turn (для инспектора), не завершая и не изменяя статус самого turn

### Requirement: Устаревший канал session modes не используется при наличии config options
CodeLab SHALL игнорировать `SessionModeState`/`SessionUpdate.currentModeUpdate`, если та же сессия предоставляет `configOptions` — по ACP-спеке эти два канала взаимоисключающие для клиентов, поддерживающих config options.

#### Scenario: Агент присылает оба канала одновременно
- **WHEN** ответ `session/new` содержит одновременно непустые `modes` и `configOptions`
- **THEN** CodeLab отображает и использует только `configOptions`, не показывая никакого UI на основе `modes`

### Requirement: Неожиданный отказ транспорта транслируется в состояние соединения
CodeLab SHALL транслировать `AcpTransportEvent.failure` от активного транспорта в переход `ClientConnectionState` к `failed`, если соединение на момент отказа не находится в состоянии `disconnected`. Если соединение на момент отказа было в состоянии `ready` или `initializing`, ожидающие исходящие запросы этого соединения SHALL сразу завершаться `AcpConnectionLostException` с сообщением транспорта, а не ждать таймаута запроса: ответов оборванного соединения не будет.

#### Scenario: Транспорт падает во время активного соединения
- **WHEN** соединение находится в состоянии `ready` (или `connecting`/`initializing`), и транспорт эмитит `AcpTransportEvent.failure`
- **THEN** CodeLab переводит `ClientConnectionState` в `failed` с причиной, соответствующей коду ошибки транспорта, и это изменение доступно через `AcpClientApplication.connectionStateChanges`

#### Scenario: Агент завершается во время initialize
- **WHEN** клиент отправил `initialize`, а транспорт до ответа эмитит `AcpTransportEvent.failure` (процесс агента завершился)
- **THEN** `connect` сразу завершается `AcpConnectionLostException` с сообщением транспорта, не дожидаясь таймаута запроса, а соединение — `failed`

#### Scenario: Транспорт падает во время намеренного отключения
- **WHEN** соединение уже переведено в `disconnected` (например, в рамках намеренного `disconnect()` перед новым `connect()`), и старый транспорт после этого эмитит `AcpTransportEvent.failure`
- **THEN** CodeLab не пытается выполнить недопустимый переход `disconnected → failed` и не бросает исключение

#### Scenario: Событие от заменённого транспорта не влияет на текущее соединение
- **WHEN** транспорт был заменён (например, в рамках `reconnect()`), и старый (уже отвязанный) транспорт присылает запоздавшее `AcpTransportEvent.failure`
- **THEN** CodeLab не изменяет текущее состояние соединения, установленное новым транспортом

### Requirement: Заявление реальных client capabilities при initialize
Доступность обработчиков SHALL определяться для текущего поколения с учётом требования «Локальные операции зависят от поколения соединения». Регистрации в общей таблице недостаточно, если профиль отключает соответствующий адаптер.

CodeLab SHALL отправлять в `InitializeRequest.clientCapabilities.fs` значения `readTextFile`/`writeTextFile`, соответствующие фактически реализованным и зарегистрированным в `acpMethodRegistry` обработчикам `fs/read_text_file`/`fs/write_text_file`, вместо неявного значения по умолчанию `false`.

#### Scenario: Клиент поддерживает fs-методы
- **WHEN** CodeLab выполняет `initialize`, и обработчики `fs/read_text_file`/`fs/write_text_file` реализованы и зарегистрированы
- **THEN** `InitializeRequest.clientCapabilities.fs.readTextFile` и `writeTextFile` отправляются как `true`

#### Scenario: Метод не реализован
- **WHEN** CodeLab выполняет `initialize`, и обработчик `fs/write_text_file` (или `fs/read_text_file`) не зарегистрирован в `acpMethodRegistry`
- **THEN** соответствующее поле `clientCapabilities.fs` отправляется как `false`, и агент не должен вызывать этот метод

### Requirement: Заявление реальной поддержки terminal при initialize
Доступность обработчиков SHALL определяться для текущего поколения с учётом требования «Локальные операции зависят от поколения соединения». Регистрации в общей таблице недостаточно, если профиль отключает соответствующий адаптер.

CodeLab SHALL отправлять в `InitializeRequest.clientCapabilities.terminal` значение `true` только если все методы `terminal/create`, `terminal/output`, `terminal/wait_for_exit`, `terminal/kill`, `terminal/release` реализованы и зарегистрированы в `acpMethodRegistry`, и SHALL отправлять `false`, если поддержана лишь часть методов.

#### Scenario: Клиент поддерживает все terminal-методы
- **WHEN** CodeLab выполняет `initialize`, и все пять `terminal/*` методов реализованы и зарегистрированы
- **THEN** `InitializeRequest.clientCapabilities.terminal` отправляется как `true`

#### Scenario: Реализована лишь часть terminal-методов
- **WHEN** CodeLab выполняет `initialize`, и хотя бы один из пяти `terminal/*` методов не реализован
- **THEN** `InitializeRequest.clientCapabilities.terminal` отправляется как `false`, и агент не должен вызывать ни один из `terminal/*` методов

### Requirement: Отмена prompt turn
CodeLab SHALL после отправки `session/cancel` держать prompt turn в нетерминальном состоянии «отменяется» до ответа агента на `session/prompt` этого хода (`05-Prompt Turn.md#cancellation`). В этом состоянии CodeLab SHALL применять к ходу входящие `session/update`, SHALL NOT начинать в сессии новый prompt turn и SHALL отвечать `cancelled` на `session/request_permission`. Незавершённые вызовы инструментов хода (`pending`, `in_progress`) CodeLab SHALL пометить отменёнными в момент отправки `session/cancel`; так как в ACP `ToolCallStatus` нет значения `cancelled`, отменённый вызов хранится со статусом `failed` и признаком отмены клиентом.

#### Scenario: Незавершённые вызовы помечаются при отправке cancel
- **WHEN** пользователь отменяет ход, в котором есть вызов инструмента в статусе `in_progress` и вызов в статусе `completed`
- **THEN** CodeLab отправляет `session/cancel`, переводит ход в «отменяется», вызов `in_progress` получает статус `failed` с признаком отмены клиентом, а вызов `completed` не меняется

#### Scenario: Поздний tool_call_update того же хода принимается
- **WHEN** после `session/cancel`, но до ответа на `session/prompt` агент присылает `tool_call_update` для вызова этого хода с новым содержимым и статусом `failed`
- **THEN** CodeLab применяет содержимое и статус к вызову, вызов остаётся отменённым

#### Scenario: Нетерминальный статус не возвращает отменённый вызов в работу
- **WHEN** после `session/cancel` агент присылает для отменённого вызова `tool_call_update` со статусом `in_progress`
- **THEN** CodeLab применяет остальные поля обновления, но статус вызова остаётся `failed` с признаком отмены клиентом

#### Scenario: Вызов успел завершиться
- **WHEN** после `session/cancel` агент присылает для отменённого вызова `tool_call_update` со статусом `completed`
- **THEN** CodeLab переводит вызов в `completed` и снимает признак отмены клиентом

#### Scenario: Ответ на session/prompt завершает отмену
- **WHEN** агент отвечает на `session/prompt` отменяемого хода со `stopReason`
- **THEN** CodeLab переводит ход в терминальный статус по `stopReason` (`cancelled` для `cancelled`), а сессия снова может начать новый ход

#### Scenario: Обновление после ответа на session/prompt отбрасывается
- **WHEN** `session/update` приходит после ответа на `session/prompt` отменённого хода, и новый ход ещё не начат
- **THEN** CodeLab не меняет состояние завершённого хода

#### Scenario: Новый ход не начинается до ответа агента
- **WHEN** ход в сессии отменяется и ответ на его `session/prompt` ещё не пришёл, а клиент пытается начать новый prompt turn в этой сессии
- **THEN** CodeLab отклоняет начало хода без отправки `session/prompt`

#### Scenario: Повторная отмена идемпотентна
- **WHEN** пользователь повторно отменяет ход, который уже «отменяется»
- **THEN** CodeLab не отправляет повторный `session/cancel` и возвращает тот же ход

#### Scenario: Запрос разрешения во время отмены
- **WHEN** агент присылает `session/request_permission`, пока ход «отменяется»
- **THEN** CodeLab сразу отвечает исходом `cancelled` и не создаёт approval

### Requirement: Ход, прерванный заменой транспорта
Если замена транспорта (`Reconnect`, повторное подключение) прервала идущий ход сессии, CodeLab SHALL после успешного `session/load` этой сессии показывать последний ход реплея отменённым: статус `cancelled`, `stopReason` `cancelled`. Отметка о прерывании SHALL применяться один раз, SHALL сохраняться после неудачного `session/load` и SHALL сниматься новым `session/prompt` этой сессии. Обновления хода, пришедшие после ответа на `session/load` при отсутствии активного хода, SHALL отбрасываться, как прежде.

#### Scenario: Прерванный ход после загрузки
- **WHEN** во время хода транспорт заменяется, а затем сессия загружается через `session/load` с реплеем реплики пользователя
- **THEN** последний ход сессии содержит реплику пользователя и имеет статус `cancelled` со `stopReason` `cancelled`, активного хода нет

#### Scenario: Загрузка без прерванного хода
- **WHEN** загружается сессия, ход которой не прерывался заменой транспорта
- **THEN** ходы реплея завершены без `stopReason`, как в «Загруженная сессия показывает повторённую историю»

#### Scenario: Позднее обновление не открывает ход
- **WHEN** после `session/load` прерванной сессии агент присылает `agent_message_chunk`
- **THEN** обновление отбрасывается, последний ход остаётся `cancelled`

#### Scenario: Отметка переживает неудачную загрузку
- **WHEN** первый `session/load` прерванной сессии завершается ошибкой, а второй — успешно
- **THEN** после второго последний ход реплея показан `cancelled`

### Requirement: Исходящий session/list
CodeLab SHALL запрашивать список сессий агента методом `session/list` только после `initialize` и только если агент объявил `agentCapabilities.sessionCapabilities.list`; без этой capability CodeLab НЕ SHALL отправлять `session/list` и SHALL возвращать вызывающему типизированную ошибку. Параметры `cwd` (абсолютный путь) и `cursor` SHALL быть необязательными. Результат SHALL быть страницей сессий (`sessionId`, `cwd`, `title`, `updatedAt`) и `nextCursor`; курсор CodeLab SHALL передавать обратно без разбора и изменения и НЕ SHALL сохранять между запусками; отсутствие `nextCursor` SHALL означать конец списка.

#### Scenario: Агент объявил список сессий
- **WHEN** агент объявил `sessionCapabilities.list`, и клиент запрашивает список с `cwd: "/work/app"`
- **THEN** CodeLab отправляет `session/list` с `cwd`, возвращает страницу сессий агента и `nextCursor` из ответа

#### Scenario: Следующая страница
- **WHEN** клиент запрашивает список с курсором из предыдущего `nextCursor`
- **THEN** CodeLab отправляет тот же курсор без изменений, а ответ без `nextCursor` считает последней страницей

#### Scenario: Агент не объявил список сессий
- **WHEN** в ответе `initialize` нет `sessionCapabilities.list`, и клиент запрашивает список
- **THEN** CodeLab не отправляет `session/list` и возвращает типизированную ошибку

### Requirement: Таймаут исходящих запросов
Каждый исходящий JSON-RPC запрос CodeLab, кроме `session/prompt`, SHALL ограничиваться таймаутом `requestTimeout` (по умолчанию 60 секунд). По истечении таймаута CodeLab SHALL снимать ожидание ответа и завершать запрос типизированной ошибкой таймаута с именем метода; поздний ответ на снятый запрос НЕ SHALL менять состояние клиента. Запрос `session/prompt` таймаутом НЕ SHALL ограничиваться: ход прерывается `session/cancel`.

#### Scenario: Агент не отвечает на запрос
- **WHEN** агент не отвечает на `session/new` дольше `requestTimeout`
- **THEN** вызов завершается типизированной ошибкой таймаута с методом `session/new`, а сессия не создаётся

#### Scenario: Поздний ответ после таймаута
- **WHEN** ответ на запрос приходит после истечения его таймаута
- **THEN** CodeLab записывает его в журнал как ответ без ожидающего запроса и не меняет состояние сессий

#### Scenario: Долгий ход не прерывается таймаутом
- **WHEN** ход `session/prompt` длится дольше `requestTimeout`
- **THEN** CodeLab продолжает ждать ответ на `session/prompt`

### Requirement: Типизированный сбой prompt turn
Когда `session/prompt` завершается ошибкой, CodeLab SHALL сохранять в сорвавшемся ходе типизированный `PromptFailure` наряду с текстом для диагностики:

- `agent` — JSON-RPC ошибка, у которой `data.codelab` — объект; несёт `errorClass` (строка или нет), `message` и `retryable` (`bool` или нет);
- `request` — JSON-RPC ошибка без объекта `data.codelab`; несёт `code` и `message`;
- `connectionLost` — ход прерван неожиданным отказом транспорта текущего соединения;
- `unknown` — любой другой сбой.

Разбор `data.codelab` SHALL выполняться в протокольном клиенте. Незнакомое значение `errorClass` SHALL сохраняться как есть. Поле неожиданного типа SHALL считаться отсутствующим, не ломая разбор ответа.

#### Scenario: Сбой провайдера у агента CodeLab
- **WHEN** агент отвечает на `session/prompt` ошибкой `-32603` с `data.codelab: {"errorClass": "auth", "message": "401 Unauthorized from openai: check api_key_env", "retryable": false}`
- **THEN** ход имеет статус `failed` и `PromptFailure.agent` с `errorClass: "auth"`, этим сообщением и `retryable: false`

#### Scenario: Ошибка без расширения CodeLab
- **WHEN** агент отвечает на `session/prompt` ошибкой `-32603` без поля `data`
- **THEN** ход имеет статус `failed` и `PromptFailure.request` с кодом `-32603` и сообщением JSON-RPC

#### Scenario: Незнакомый класс сбоя
- **WHEN** `data.codelab.errorClass` — строка, не известная CodeLab, а `retryable` — не `bool`
- **THEN** ход имеет `PromptFailure.agent` с этой строкой в `errorClass` и `retryable: null`

#### Scenario: Ход прерван обрывом соединения
- **WHEN** во время хода транспорт текущего соединения неожиданно отказывает
- **THEN** ход имеет статус `failed` и `PromptFailure.connectionLost`

### Requirement: Обновления сразу после session/new
CodeLab SHALL применять к новой сессии `session/update` с её `sessionId`, пришедшие после ответа на `session/new`, но до того, как клиент завёл сессию, — в порядке прихода и до публикации сессии. Пока ни один `session/new` не ожидает ответа, обновления неизвестных сессий SHALL отбрасываться, как прежде; обновления сессий, которые так и не были созданы, НЕ SHALL заводить сессию.

#### Scenario: Команды агента сразу за ответом
- **WHEN** агент отвечает на `session/new` и следом, тем же пакетом транспорта, присылает `available_commands_update` для этой сессии
- **THEN** созданная сессия содержит объявленные команды

#### Scenario: Чужая неизвестная сессия
- **WHEN** во время `session/new` приходит `session/update` для другого, неизвестного `sessionId`
- **THEN** сессия с этим id не появляется, а новая сессия не получает этого обновления

### Requirement: Неизвестный вид вызова инструмента
CodeLab SHALL разбирать поле `kind` вызова инструмента одинаково в `session/update` вида `tool_call`, `session/update` вида `tool_call_update` (в том числе в реплее `session/load`) и в `toolCall` запроса `session/request_permission`:
- строка из перечня `ToolKind` `docs/protocols/acp/protocol/17-Schema.md` — соответствующий вид, включая `switch_mode` («Switching the current session mode»);
- любая другая строка — вид `other`, без диагностики уровня error; в `tool_call` сообщение SHALL обрабатываться так же, как с видом `other`, а в `tool_call_update` и `toolCall` запроса `session/request_permission` вид для отображения SHALL браться из существующей записи вызова (без записи — `other`), а риск SHALL определяться видом `other` (требование «Риск вызова неизвестного вида и смены режима» approval-safety); признак деградации SHALL сохраняться для обновлений, отложенных в реплей `session/load`; обновление вызова, пришедшее до ответа `session/new`, когда у сессии ещё нет хода, отбрасывается, как и раньше;
- не-строка (число, `bool`, объект, массив) — ошибка формы `invalidShape`, как раньше;
- `null` или отсутствие поля — как раньше: у `tool_call` вид `other`, у `tool_call_update` и `session/request_permission` вид «не передан».

Для каждого сообщения, в котором строковый `kind` не входит в перечень, CodeLab SHALL записать в application-журнал одну запись уровня WARN с текстом `Unknown ACP tool kind treated as other.`, идентификаторами `session_id`, `tool_call_id` и поколения соединения, методом, видом обновления (для `session/update`) и исходным значением `kind`: значение SHALL сначала маскироваться целиком, затем усекаться до 64 символов. Запись SHALL писаться при приёме сообщения, в том числе для обновлений, которые затем отбрасываются (неизвестная сессия, нет хода). Запись SHALL NOT содержать payload сообщения. Обратная сериализация такого вызова (`toJson`) SHALL давать `"kind": "other"`. Явный `kind: "other"` в `tool_call_update` SHALL перезаписывать вид записи, как любой известный вид (design.md change `tolerate-unknown-tool-kind`, D1, D3, D4, D9).

#### Scenario: tool_call с незнакомым видом
- **WHEN** во время хода агент присылает `tool_call` с `kind: "future_kind"`
- **THEN** CodeLab добавляет в ход запись вызова с видом `other`, не создаёт диагностику уровня error, продолжает принимать обновления и ответ на `session/prompt`

#### Scenario: tool_call_update с незнакомым видом сохраняет известный вид
- **WHEN** вызов пришёл с `kind: "execute"`, затем агент присылает `tool_call_update` того же вызова с `kind: "future_kind"` и `status: "completed"`
- **THEN** CodeLab применяет обновление: статус вызова — `completed`, вид — по-прежнему `execute`

#### Scenario: Первым пришёл tool_call с незнакомым видом
- **WHEN** агент присылает `tool_call` с `kind: "future_kind"`, затем `tool_call_update` того же вызова с `kind: "future_kind"` и `status: "completed"`
- **THEN** вид записи — `other` после обоих сообщений, статус — `completed`

#### Scenario: Явный other перезаписывает вид
- **WHEN** вызов пришёл с `kind: "execute"`, затем агент присылает `tool_call_update` того же вызова с `kind: "other"`
- **THEN** вид записи — `other`, запись WARN о незнакомом виде не создаётся

#### Scenario: Запрос разрешения с незнакомым видом на известный вызов
- **WHEN** вызов пришёл с `kind: "execute"`, затем агент присылает `session/request_permission` для него с `toolCall.kind: "future_kind"`
- **THEN** вид вызова в ждущем одобрении — `execute`

#### Scenario: Признак деградации в реплее session/load
- **WHEN** `tool_call` с `kind: "read"` и затем `tool_call_update` того же вызова с `kind: "future_kind"` приходят в реплее `session/load`
- **THEN** после ответа на `session/load` вид записи в восстановленной истории — `read`, риск — `unknown`, как при приёме тех же сообщений в активной сессии

#### Scenario: Незнакомый вид до ответа session/new
- **WHEN** `tool_call_update` с `kind: "future_kind"` приходит для создаваемой сессии до ответа на `session/new`
- **THEN** CodeLab пишет запись WARN при приёме, а обновление вызова после создания сессии отбрасывается, как любое обновление вызова без хода

#### Scenario: Запрос разрешения с незнакомым видом доходит до пользователя
- **WHEN** агент присылает `session/request_permission`, у `toolCall` которого `kind: "future_kind"`, во время активного хода
- **THEN** CodeLab создаёт ждущее одобрение для этого `toolCallId` и не отвечает агенту `cancelled`, пока пользователь не выберет вариант или ход не отменится

#### Scenario: Вид switch_mode распознаётся
- **WHEN** агент присылает `tool_call` или `session/request_permission` с `kind: "switch_mode"`
- **THEN** вид записи вызова — `switchMode`, а запись WARN о незнакомом виде не создаётся

#### Scenario: Не-строковый вид — ошибка формы
- **WHEN** агент присылает `tool_call` с `kind: 7` (или `{}`, `[]`, `true`)
- **THEN** разбор даёт ошибку формы `invalidShape`, обновление не применяется, а на `session/request_permission` с таким `kind` CodeLab отвечает `cancelled`, как и до этого требования

#### Scenario: Вид не передан
- **WHEN** агент присылает `tool_call` без `kind`, затем `tool_call_update` того же вызова с `kind: null`
- **THEN** вид записи — `other`, обновление вид не меняет, запись WARN не создаётся

#### Scenario: Запись журнала о незнакомом виде
- **WHEN** CodeLab принимает `tool_call` сессии `session-1` с `toolCallId` `call-1` и `kind: "future_kind"`
- **THEN** application-журнал содержит одну запись уровня WARN `Unknown ACP tool kind treated as other.` с `session_id` `session-1`, `tool_call_id` `call-1`, методом `session/update`, видом обновления `tool_call` и значением `future_kind`, без `title`, `rawInput` и `content` вызова

#### Scenario: Длинное значение вида усекается
- **WHEN** строковый `kind` длиннее 64 символов
- **THEN** запись журнала содержит не больше 64 символов этого значения

#### Scenario: Секрет в незнакомом виде маскируется
- **WHEN** строковый `kind` — PEM-блок `-----BEGIN RSA PRIVATE KEY-----` с телом ключа длиннее 64 символов
- **THEN** запись журнала не содержит ни заголовка, ни фрагмента тела ключа: маскирование применено к полной строке до усечения

#### Scenario: Незнакомый вид для неизвестной сессии
- **WHEN** `tool_call` с `kind: "future_kind"` приходит для `sessionId`, которой у клиента нет
- **THEN** CodeLab пишет одну запись WARN с этим `session_id`, а обновление отбрасывается, как раньше

### Requirement: Закрытие ядра клиента во время подключения
Закрытие ядра ACP-клиента (`dispose`) SHALL быть окончательным для подключений, которые к этому моменту ещё идут (Connect, Reconnect), — design.md change `add-client-process-shutdown-on-exit`, D12:
- транспорт, полученный подключением после `dispose`, SHALL закрываться и SHALL NOT привязываться к ядру клиента и запускаться;
- транспорт, запуск которого начался до `dispose`, SHALL закрываться вместе с запущенным процессом (agent-transports «Stdio transport»);
- такое подключение SHALL завершаться типизированной ошибкой ядра клиента, а не результатом подключения;
- повторный `dispose` SHALL ждать то же закрытие.

Новых сообщений ACP закрытие не отправляет: соединение закрывается транспортом (`docs/protocols/acp/protocol/16-Transports.md`).

#### Scenario: dispose во время ожидания фабрики транспорта
- **WHEN** Reconnect ждёт фабрику нового stdio-транспорта, и в это время вызывается `dispose`
- **THEN** новый транспорт закрыт и не запущен, процесс агента не порождается, Reconnect завершается ошибкой ядра клиента

#### Scenario: dispose во время закрытия прежнего транспорта
- **WHEN** Reconnect закрывает прежний stdio-транспорт с пределом 5 s, и в это время вызывается `dispose(closeTimeout: 2 s)`
- **THEN** прежний агент получает `SIGTERM` не позже чем примерно через 2 s после вызова `dispose`, новый транспорт не привязывается и не запускается, Reconnect завершается ошибкой ядра клиента

#### Scenario: dispose во время запуска процесса агента
- **WHEN** Connect запускает процесс stdio-агента, и `dispose` вызывается до завершения запуска
- **THEN** запущенный процесс завершён к моменту завершения `dispose`, Connect завершается ошибкой ядра клиента

#### Scenario: Повторный dispose
- **WHEN** `dispose` вызывается второй раз, пока первый ещё закрывает транспорт
- **THEN** второй вызов завершается вместе с первым, сигналы и закрытие повторно не выполняются

### Requirement: Объявление расширений CodeLab при initialize
CodeLab SHALL отправлять в `InitializeRequest.clientCapabilities._meta.codelab` объект только с теми расширениями, которые клиент уже поддерживает (design.md change `add-subagents-and-tasks`, D9, D21): `tasks: {"version": 1}` — с итерации 1; `subagents: {"version": 1}` — с итерации 2 (строка `agent`, запрос потомка); `subagentToolCalls: {"version": 1}` — с задачи 5.4 (дерево вызовов потомков), это согласие получать вызовы потомков. Расширение, которого клиент ещё не показывает, НЕ SHALL объявляться: иначе агент слал бы клиенту вызовы потомков, которые тот показал бы плоскими строками. Других полей вне `_meta` CodeLab для этого НЕ SHALL добавлять (`15-Extensibility.md`).

`usage: {"version": 1}` — с итерации 2 change `add-usage-extension` (design.md этого change, D3): согласие получать уведомление `_codelab/session/usage`; до неё клиент снимки не показывает и `usage` не объявляет.

Пометки итераций и задач в сценариях без «(usage)» ниже относятся к change `add-subagents-and-tasks`; после итерации 2 change `add-usage-extension` каждое такое объявление клиента дополнительно содержит `"usage": {"version": 1}`, остальное в них не меняется.

Блок `agentCapabilities._meta.codelab` в ответе SHALL разбираться терпимо:
- его отсутствие — «агент расширений CodeLab не объявил»;
- неизвестные ключи, нецелый или больший `version` и неверная форма значения SHALL игнорироваться без отказа `initialize`;
- известные значения (`subagents.maxDepth`, наличие `tasks`) SHALL быть доступны приложению как согласованные возможности соединения;
- расширение считается согласованным, только если значение его ключа — объект, где `version` — целое JSON-число `1` (не `1.0`, не строка `"1"`, не другое число). Ключ с другой версией или неверной формой SHALL давать «расширение не согласовано» (например `tasks: false`), а не ошибку.
- наличие согласованного `usage` SHALL быть доступно приложению так же, как `subagents.maxDepth` и наличие `tasks` (change `add-usage-extension`, D3, D8): оно определяет, что показывать до первого снимка — «ожидание» или «агент не сообщает».

Данные `_meta.codelab.task` и `_meta.codelab.subagent` SHALL приниматься и без объявления агента: клиент на объявление не полагается, чтобы показ не зависел от того, кто и как загрузил сессию.

Уведомление `_codelab/session/usage` SHALL так же приниматься и без объявления агента (change `add-usage-extension`, D3): объявление управляет только тем, что показывать до первого снимка.

#### Scenario: Запрос initialize клиента CodeLab (итерация 1)
- **WHEN** CodeLab выполняет `initialize` после итерации 1
- **THEN** `clientCapabilities._meta.codelab` равен `{"tasks": {"version": 1}}`, остальные поля `clientCapabilities` — как прежде (`initialize_codelab_request_test.dart`; фикстура `acp/initialize-codelab-extensions`, роль `client`, в редакции итерации 1)

#### Scenario: Запрос initialize клиента CodeLab (итерация 2)
- **WHEN** CodeLab выполняет `initialize` после итерации 2
- **THEN** `clientCapabilities._meta.codelab` равен `{"tasks": {"version": 1}, "subagents": {"version": 1}}`

#### Scenario: Запрос initialize клиента CodeLab (задача 5.4)
- **WHEN** CodeLab выполняет `initialize` после задачи 5.4
- **THEN** `clientCapabilities._meta.codelab` равен `{"tasks": {"version": 1}, "subagents": {"version": 1}, "subagentToolCalls": {"version": 1}}`

#### Scenario: Версия не целое 1
- **WHEN** агент отвечает `agentCapabilities._meta.codelab: {"tasks": {"version": 1.0}, "subagents": {"version": "1"}}`
- **THEN** `initialize` успешен, ни `tasks`, ни `subagents` не согласованы

#### Scenario: Агент без блока объявлений
- **WHEN** агент отвечает на `initialize` без `agentCapabilities._meta`
- **THEN** `initialize` успешен, согласованных расширений CodeLab нет, `plan` с `_meta.codelab.task` от такого агента всё равно разбирается

#### Scenario: Будущая версия расширения
- **WHEN** ответ содержит `agentCapabilities._meta.codelab.tasks: {"version": 2, "x": 1}` и ключ `board: true`
- **THEN** `initialize` успешен, неизвестное игнорируется без ошибки; расширение `tasks` не согласовано (`tasks: false`), ключ `board` не даёт возможностей

#### Scenario: Запрос initialize клиента CodeLab (usage)
- **WHEN** CodeLab выполняет `initialize` после итерации 2 change `add-usage-extension`
- **THEN** `clientCapabilities._meta.codelab` равен объявлению текущей итерации change `add-subagents-and-tasks` с добавленным `"usage": {"version": 1}` — после задачи 5.4 того change `{"tasks": {"version": 1}, "subagents": {"version": 1}, "subagentToolCalls": {"version": 1}, "usage": {"version": 1}}`; остальные поля `clientCapabilities` — как прежде (фикстура `acp/initialize-codelab-extensions`, роль `client`)

#### Scenario: Запрос без новых корневых полей
- **WHEN** CodeLab выполняет `initialize`
- **THEN** `InitializeRequest` и `clientCapabilities` содержат только поля схемы `17-Schema.md`, а объявление `usage` лежит в `clientCapabilities._meta.codelab` (`15-Extensibility.md`)

#### Scenario: Агент объявил usage
- **WHEN** ответ содержит `agentCapabilities._meta.codelab.usage: {"version": 1}`
- **THEN** соединение считает usage согласованным, и сессии этого соединения до первого снимка находятся в состоянии «ожидание», а не «агент не сообщает» (acp-client-kit «Usage сессии»)

#### Scenario: Версия usage не целое 1
- **WHEN** агент отвечает `agentCapabilities._meta.codelab: {"usage": {"version": "1"}}` (или `usage: true`, `{"version": 2}`)
- **THEN** `initialize` успешен, `usage` не согласован: сессии до первого снимка — «агент не сообщает», а пришедшее `_codelab/session/usage` всё равно принимается

### Requirement: Приём уведомления `_codelab/session/usage`
CodeLab SHALL принимать уведомление агента `_codelab/session/usage` и передавать его `sessionId` и `params` ядру клиента вместе с поколением соединения, на котором оно пришло (design.md change `add-usage-extension`, D7, D8, D21 Т2). Уведомление SHALL NOT менять автомат хода: не завершает, не оживляет и не отменяет prompt turn. Уведомление без строкового `params.sessionId` SHALL отбрасываться с записью уровня DEBUG без payload. Другие незнакомые уведомления SHALL по-прежнему отбрасываться без ответа.

#### Scenario: Снимок во время хода
- **WHEN** во время prompt turn приходит `_codelab/session/usage` для этой сессии
- **THEN** ядро клиента получает снимок, а prompt turn остаётся в прежнем статусе

#### Scenario: Снимок после ответа на prompt
- **WHEN** `_codelab/session/usage` приходит после ответа на `session/prompt`
- **THEN** завершённый turn не меняет статус, снимок передаётся ядру клиента

#### Scenario: Уведомление старого соединения
- **WHEN** после переподключения доставляется `_codelab/session/usage`, пришедшее по прежнему транспорту
- **THEN** оно отбрасывается до маршрутизации, как любое входящее сообщение прежнего поколения (запись DEBUG `event_ignored` с `reason: stale_generation`), не доходит до ядра клиента и не меняет состояние сессий нового соединения; уведомления текущего соединения передаются ядру клиента с номером его поколения (design.md, D21 Т2)

### Requirement: Причина остановки по бюджету
Если ответ на `session/prompt` имеет `stopReason: max_turn_requests` и строковое `_meta.codelab.budgetExceeded`, CodeLab SHALL сохранять это значение в итоге prompt turn (design.md change `add-usage-extension`, D10). Значение SHALL приниматься как открытая строка (известны `steps`, `tokens`, `cost`, `duration`, `deadline`); не строка или отсутствие поля SHALL давать итог без причины без ошибки. При другом `stopReason` поле SHALL игнорироваться.

#### Scenario: Бюджет по стоимости
- **WHEN** агент отвечает `{"stopReason": "max_turn_requests", "_meta": {"codelab": {"budgetExceeded": "cost"}}}`
- **THEN** prompt turn завершён со `stopReason` `maxTurnRequests` и причиной `cost`

#### Scenario: Незнакомая причина
- **WHEN** агент отвечает `max_turn_requests` с `budgetExceeded: "energy"`
- **THEN** prompt turn завершён с причиной `energy` без ошибки разбора

#### Scenario: Сторонний агент без причины
- **WHEN** агент отвечает `max_turn_requests` без `_meta`
- **THEN** prompt turn завершён без причины, как прежде

### Requirement: Запрос журнала usage
Клиент CodeLab SHALL считать запрос `_codelab/session/usage/ledger` доступным, только если `agentCapabilities._meta.codelab.usageLedger` ответа `initialize` — объект с `version`, равным целому JSON-числу `1` (правило D9 change `add-subagents-and-tasks`; design.md change `add-usage-ledger`, D7, D9). Клиент НЕ SHALL объявлять `usageLedger` в `clientCapabilities._meta.codelab`.

`AcpClientApplication` SHALL предоставлять операцию запроса журнала с `sessionId` и `rebuild`; она отправляет `_codelab/session/usage/ledger` с параметрами `{"sessionId", "rebuild"}` (`rebuild` — только при `true`) и возвращает сырой результат (объект JSON) вместе с поколением соединения, на котором ушёл запрос. Содержимое результата этот слой не разбирает. Операция — `AcpClientApplication.requestUsageLedger({sessionId, rebuild})`, результат — `UsageLedgerReply {result, generation}`. Ошибка JSON-RPC SHALL возвращаться `AcpClientApplicationException` с `cause` типа `JsonRpcError` (код — `cause.code`); без объявленного `usageLedger` операция SHALL завершаться тем же исключением без отправки кадра. Запрос НЕ SHALL добавлять полей в стандартные типы ACP.

#### Scenario: Агент объявил журнал
- **WHEN** ответ `initialize` содержит `agentCapabilities._meta.codelab.usageLedger: {"version": 1}`, и приложение запрашивает журнал с `rebuild: true`
- **THEN** на провод уходит `_codelab/session/usage/ledger` с `{"sessionId": "<id>", "rebuild": true}`, результат возвращён как есть с поколением соединения (`usage_ledger_request_test.dart`)

#### Scenario: Агент без ключа
- **WHEN** в ответе `initialize` нет `usageLedger` или его `version` — `2`, `1.0` или `"1"`
- **THEN** операция завершается отказом, кадр не отправлен

#### Scenario: Ошибка агента
- **WHEN** агент отвечает на запрос `-32601`
- **THEN** операция возвращает типизированный сбой с кодом `-32601`, соединение живо

### Requirement: Кадры ACP клиента
Ядро клиента ACP SHALL публиковать поток кадров — по одному на каждое сообщение JSON-RPC, которое клиент передаёт транспорту, и на каждое входящее сообщение текущего поколения соединения, декодированное в `JsonRpcMessage` (design.md change `redesign-protocol-pane`, D2). Кадр SHALL строиться в той же точке, что и протокольная трасса, и SHALL содержать: порядковый номер в пределах экземпляра ядра, время, направление, поколение соединения, вид (`request`, `notification`, `result`, `error`), метод, id, id сессии, код ошибки (у вида `error`), подробность и размер сообщения в байтах UTF-8 до маскирования.

Метод ответа SHALL быть методом запроса с тем же id из противоположного направления в том же поколении; без такого запроса — отсутствовать. Id сессии SHALL браться из `params.sessionId`, у ответа — из его запроса, у результата `session/new` — из `result.sessionId`. Подробность SHALL браться только из полей схемы ACP (`docs/protocols/acp/protocol/17-Schema.md`): `update.sessionUpdate` у `session/update`; `outcome.optionId` или `cancelled` у результата `session/request_permission`; у ошибки — текст по политике ниже. Незнакомый метод или форма SHALL давать кадр без подробности, а не ошибку; сбой построения кадра SHALL NOT мешать отправке и обработке сообщения. Учёт запросов без ответа SHALL быть ограничен (не больше 1024 записей) и SHALL очищаться при смене поколения; id сопоставляется с учётом типа (`1` и `"1"` — разные запросы). Строковые метод и подробность кадра SHALL быть не длиннее 120 символов. Каждое исходящее сообщение, включая ответ `cancelled` на `session/request_permission`, который ядро отправляет само, SHALL давать кадр.

Базовую политику payload SHALL задавать хост при создании ядра: `full` или `metadataOnly`, по умолчанию `metadataOnly`. Поверх неё ядро SHALL давать runtime-режим Trace для кадров: пока Trace включён, действующая политика кадров — `full`; при выключенном Trace — базовая. Trace SHALL быть выключен при создании ядра и SHALL включаться только явным вызовом хоста, никогда автоматически (design.md change `redesign-protocol-pane`, D17). При базовой `full` вызов включения или выключения Trace SHALL ничего не менять и SHALL NOT давать ошибку. Ядро SHALL записывать в журнал смену действующей политики кадров с новой политикой и причиной (`trace_on`, `trace_off`); повторный вызов с тем же значением смены не даёт. Политика сравнивается в момент построения кадра. При действующей `full` кадр SHALL нести payload — JSON сообщения после маскирования секретов (approval-safety «Редактирование секретов», «Секрет в паре name/value»); payload больше 256 KiB SHALL NOT храниться, кадр помечается `tooLarge`: сообщение, исходный размер которого больше 256 KiB, SHALL помечаться `tooLarge` без маскирования, а у остальных SHALL проверяться размер замаскированного payload. При `metadataOnly` payload SHALL NOT строиться, а текст ошибки агента SHALL NOT попадать в кадр: подробность ошибки — стандартное имя кода, известное пакету протокола, а у незнакомого кода её нет. При `full` подробность ошибки — `error.message` после маскирования, не длиннее 120 символов. Только базовая политика (не Trace) SHALL определять, несёт ли запись трассы `protocol_message` поле `payload` (structured-logging «Protocol tracing выключен по умолчанию в release»).

Входящее сообщение прежнего поколения SHALL NOT давать кадр: при замене транспорта ядро перестаёт слушать прежний транспорт до привязки нового, а сообщение, всё же дошедшее до обработчика, отбрасывается проверкой поколения до трассы, как и сейчас.

Если кадр построить не удалось, ядро SHALL записать в журнал `protocol_frame.build_failed` с методом и классом ошибки, SHALL NOT публиковать этот кадр и SHALL обработать сообщение так же, как без кадра.

#### Scenario: Ответ получает метод и сессию запроса
- **WHEN** клиент отправляет `session/prompt` с id 2 и `sessionId` `s_7f3a`, и агент отвечает результатом с id 2
- **THEN** кадр ответа — вид `result`, метод `session/prompt`, id 2, сессия `s_7f3a`, направление `inbound`

#### Scenario: Ответ клиента на запрос разрешения
- **WHEN** агент присылает `session/request_permission` с id `a9`, и клиент отвечает исходом `selected` с `optionId` `allow_once`
- **THEN** исходящий кадр — вид `result`, метод `session/request_permission`, id `a9`, подробность `allow_once`

#### Scenario: Поздний запрос одобрения при отмене
- **WHEN** ход сессии отменяется, и агент присылает `session/request_permission` с id `p4`, на который ядро само отвечает исходом `cancelled`
- **THEN** публикуется входящий кадр запроса и исходящий кадр — вид `result`, метод `session/request_permission`, id `p4`, подробность `cancelled`

#### Scenario: Id разного типа не сопоставляются
- **WHEN** клиент отправил запрос с числовым id `1`, и агент отвечает результатом со строковым id `"1"`
- **THEN** кадр ответа — без метода запроса

#### Scenario: Release-политика не хранит payload и текст ошибки
- **WHEN** ядро создано с политикой по умолчанию, и агент отвечает ошибкой `{"code": -32603, "message": "failed at /Users/dev/secret-project"}`
- **THEN** кадр не несёт payload, код ошибки `-32603`, подробность — `Internal error`, пути в кадре нет; запись `protocol_message` этого сообщения не несёт `payload`

#### Scenario: Debug-политика маскирует до хранения
- **WHEN** ядро создано с политикой `full`, и клиент отправляет `session/new` с MCP-сервером, у которого заголовок `{"name": "Authorization", "value": "ghp_abc"}`
- **THEN** payload кадра содержит `<redacted>` вместо `ghp_abc`, а `size` — длина исходного сообщения

#### Scenario: Большой payload не хранится
- **WHEN** ядро создано с политикой `full`, и клиент отвечает на `fs/read_text_file` содержимым 1 MiB
- **THEN** кадр ответа без payload с пометкой `tooLarge`, остальные поля заполнены

#### Scenario: Незнакомый метод
- **WHEN** агент присылает уведомление `_vendor/custom` с произвольными параметрами
- **THEN** кадр с методом `_vendor/custom`, видом `notification` и без подробности публикуется, обработка уведомления идёт как раньше

#### Scenario: Поздний кадр старого соединения
- **WHEN** после переподключения прежний транспорт выдаёт входящее сообщение
- **THEN** кадр с этим сообщением не публикуется, а кадры нового поколения публикуются как обычно

#### Scenario: Сбой построения кадра
- **WHEN** агент присылает запрос незнакомого метода, и построить его кадр не удаётся
- **THEN** кадр не публикуется, журнал содержит `protocol_frame.build_failed` с методом и классом ошибки, запись `protocol_message` этого сообщения несёт направление, вид, метод и id, но не размер и payload, а агент получает ответ `Method not found`, как без кадра

#### Scenario: Смена поколения очищает учёт запросов
- **WHEN** клиент отправил `session/prompt` с id 3, соединение заменено, и в новом поколении приходит ответ с id 3
- **THEN** кадр ответа — без метода `session/prompt`: запрос старого поколения не сопоставляется

#### Scenario: Trace в release-политике
- **WHEN** ядро создано с политикой по умолчанию, хост включает Trace, и клиент отправляет `session/prompt`
- **THEN** кадр несёт замаскированный payload, а запись `protocol_message` — нет; после выключения Trace следующий кадр снова без payload

#### Scenario: Trace выключен при создании
- **WHEN** ядро создано, и хост не вызывал включение Trace
- **THEN** кадры строятся по базовой политике; сбой или ошибка протокола Trace не включают

### Requirement: Объявление и вызов session actions

`codelab_client_acp` SHALL добавлять в `InitializeRequest.clientCapabilities._meta.codelab` расширение `sessionActions: {"version": 1}` (по образцу `tasks`/`subagents`/`usage`, design.md change `add-subagents-and-tasks` D9/D21, change `add-usage-extension` D3). Клиент SHALL считать расширение доступным, только если агент подтвердил его в `agentCapabilities._meta.codelab.sessionActions` с `version`, равным целому `1` (строгое сравнение, терпимый разбор блока `_meta.codelab`, как у прочих расширений). Одно согласование покрывает все три by-id метода. Других полей вне `_meta` для этого клиент НЕ SHALL добавлять.

При доступном расширении клиент SHALL уметь отправлять клиент→агент запросы `_codelab/session/rename {sessionId, cwd, title}`, `_codelab/session/archive {sessionId, cwd, archived}` и `_codelab/session/delete {sessionId, cwd}` и возвращать вызывающему успех или типизированную ошибку с `data.codelab.reason` (включая `sessionBusy`). Запросы SHALL привязываться к текущему поколению соединения; при недоступном расширении клиент SHALL NOT отправлять эти методы. Параметры строятся как сырой map, без добавления полей в стандартные типы ACP (design.md D2).

Клиент SHALL читать признак `archived` из `_meta.codelab` и SHALL трактовать отсутствие (или не-`bool`) ключа `archived` по-разному в зависимости от типа кадра (design.md D20):

- **элемент `session/list` — полный снимок:** отсутствие ключа `archived` означает `archived: false` (авторитетное значение из `summarize`, перечитанного из журнала);
- **`session_info_update` — дельта-кадр:** отсутствие ключа `archived` означает **«без изменений»** — прежнее значение признака сохраняется, не сбрасывается в `false`. Дельта-семантику для ключа расширения `_meta.codelab.archived` задаёт само расширение `sessionActions` **по аналогии** с частичным обновлением ACP `SessionInfoUpdate` (`17-Schema.md`: «All fields are optional to support partial updates» — относится к объявленным полям `title`/`updatedAt`); для `_meta` ACP предписывает не делать допущений о значениях (`15-Extensibility.md`), поэтому правило «нет ключа → без изменений» для этого ключа определяет расширение, а не базовый ACP.

Единое правило «нет ключа → `false`» для обоих кадров НЕ SHALL применяться: title-only `session_info_update` (например при переименовании) не несёт ключа `archived`, и трактовка «нет ключа → `false`» разархивировала бы сессию при rename. Признак `archived` из `session/list` авторитетен только при согласованном `sessionActions`; без него он в списке отсутствует и `isArchived` выводится из client-local `archivedLocal` (acp-client-kit).

#### Scenario: Расширение объявлено в initialize

- **WHEN** клиент посылает `initialize`
- **THEN** `clientCapabilities._meta.codelab` содержит `sessionActions: {"version": 1}` среди согласованных расширений, остальные поля `clientCapabilities` не меняются

#### Scenario: Доступность по подтверждению агента

- **WHEN** агент отвечает `agentCapabilities._meta.codelab.sessionActions: {"version": 1}`
- **THEN** клиент считает переименование, архивирование и удаление доступными и отправляет соответствующие `_codelab/session/*` запросы

#### Scenario: Агент не подтвердил расширение

- **WHEN** агент не вернул `sessionActions` в `agentCapabilities._meta.codelab`
- **THEN** клиент считает переименование, архивирование и удаление недоступными и не отправляет `_codelab/session/rename`, `_codelab/session/archive` и `_codelab/session/delete`

#### Scenario: Апдейт без ключа archived не разархивирует

- **WHEN** сессия архивирована (`isArchived` истинно), и приходит title-only `session_info_update` без ключа `_meta.codelab.archived` (например после переименования)
- **THEN** признак `archived` сессии сохраняется (остаётся истинным), кадр без ключа трактуется как «без изменений», а не как `archived: false`

#### Scenario: Элемент списка без ключа archived — не архивная

- **WHEN** в элементе `session/list` при согласованном `sessionActions` нет ключа `_meta.codelab.archived`
- **THEN** клиент трактует сессию как `archived: false` (авторитетный снимок)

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

### Requirement: Локальные операции зависят от поколения соединения

В удалённом режиме клиент SHALL объявлять в `initialize` возможности `fs.readTextFile`, `fs.writeTextFile` и `terminal` ложными и НЕ SHALL предлагать расширение `terminalEvents`. Режим SHALL действовать с привязки транспорта, включая время до завершения инициализации. Входящий запрос `fs/*` или `terminal/*` НЕ SHALL приводить к локальной операции, запросу разрешения на неё или чтению состояния терминала предыдущего соединения. Ответ об ошибке SHALL следовать действующей обработке отсутствующего адаптера или неизвестного метода и уходить только в исходное поколение.

#### Scenario: Непрошенные запросы

- **WHEN** агент удалённого профиля шлёт корректные запросы обоих файловых методов и всех пяти методов терминала, причём путь существует у клиента
- **THEN** каждый получает ошибку, число обращений к адаптерам и терминалу равно нулю

#### Scenario: Разрешение и фон

- **WHEN** удалённый агент запрашивает разрешение для инструмента и присылает события согласованного расширения фоновых задач
- **THEN** клиент передаёт только решение по данному вызову и отображает фон по прежним правилам без запуска локального терминала

#### Scenario: Смена режима

- **WHEN** локальное подключение сменяется удалённым во время чтения файла, после чего открывается новое локальное соединение
- **THEN** прежний ответ не уходит в новое поколение, в удалённом поколении адаптеры недоступны, в последнем локальном поколении восстановлены возможности его адаптеров
