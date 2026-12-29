# acp-client-kit Specification

## Purpose

Общий клиентский слой ACP без UI — пакет `codelab_client_core` на чистом web-безопасном Dart и его `dart:io`-адаптеры `codelab_client_io`: рабочее пространство и явный автомат соединения, профили и резолверы транспорта без секретов в профилях, сессии с инкрементальной проекцией транскрипта, очередь промптов, одобрения, опции и команды агента, инспектор и диагностика без секретов. Владелец клиентского состояния для `codelab_desktop` и `codelab_cli`; хосты только отображают `WorkspaceState` и `SessionView`.
## Requirements
### Requirement: Общий клиентский слой без UI
Логика клиента ACP — подключение, сессии, очередь промптов, проекция транскрипта, одобрения, опции конфигурации, команды, инспектор и диагностика — SHALL жить в пакете `packages/dart/codelab_client_core` на чистом Dart, а не в Flutter-приложении. Публичный API SHALL экспортироваться через `lib/codelab_client_core.dart`: `ClientWorkspace`, `SessionHandle`, `WorkspaceState`, `SessionView`, `ConnectionView`, `TranscriptItem`, `PromptQueue`, `ConnectionProfile`, `TransportResolver`, `SecretSource`, `AgentCommandView`, `ConfigOptionView`, `InspectorProjection`, `WorkspaceDiagnostic`, `describeFailure`. Источник данных kit SHALL быть портом `AgentBackend`; реализация `AcpClientBackend` SHALL работать поверх `AcpClientApplication` из `codelab_client_acp`. В коде kit НЕ SHALL быть членов, помеченных в плане как «после MVP», и заглушек для них.

#### Scenario: Kit используется без Flutter
- **WHEN** Dart-программа без Flutter создаёт `ClientWorkspace` с `AcpClientBackend` и тестовым резолвером на `FakeAcpTransport`
- **THEN** она подключается, создаёт сессию, отправляет промпт и получает `SessionView` с ответом агента в транскрипте

#### Scenario: Приложение работает через kit
- **WHEN** `CodeLabShellCubit` разрешается из графа cherrypick app
- **THEN** он получает `ClientWorkspace`, а не use case-ы `codelab_client_acp`, и его публичная поверхность остаётся прежней

### Requirement: Явный автомат соединения
Состояние соединения в kit SHALL быть закрытой иерархией `ConnectionView` — `Disconnected`, `Connecting`, `Connected`, `Reconnecting`, `ConnectionLost` и `ConnectionFailed` с причиной и сообщением — а не набором булевых флагов. `ConnectionLost` SHALL означать, что установленное соединение оборвалось без вызова `connect()` или `reconnect()`; `ConnectionFailed` SHALL означать, что не удалась попытка `connect()` или `reconnect()`. `reconnect()` SHALL быть доступен из обоих состояний. Переподключение SHALL быть одной попыткой с транспортом текущего профиля, без повторов; после успешного переподключения kit SHALL загружать открытые сессии заново (требование «Сессии после переподключения»). Поздние события соединения старого поколения (`AcpClientApplication.generation`) НЕ SHALL менять `WorkspaceState`. Повторный вызов `connect()` или `reconnect()` SHALL делать устаревшей любую ещё не завершённую попытку `connect()` или `reconnect()` того же `ClientWorkspace` (design.md change `add-embedded-agent-mode`, D6, «Устаревшая попытка в `ClientWorkspace`»). Исход устаревшей попытки — успех или ошибка — НЕ SHALL менять `WorkspaceState.connection` и возможности агента, НЕ SHALL возобновлять, перезагружать или отсоединять открытые сессии и НЕ SHALL запускать шаги после подключения (`session/list`, восстановление снимка); состоянием SHALL владеть последняя попытка. Правило SHALL действовать для профилей любого типа, публичный API `ClientWorkspace` оно не меняет.

#### Scenario: Сбой транспорта
- **WHEN** транспорт подключённого соединения закрывается неожиданно
- **THEN** `WorkspaceState.connection` становится `ConnectionLost`, сообщение диагностики не содержит секретов

#### Scenario: Неудачное подключение не считается потерей
- **WHEN** `connect()` не может открыть транспорт
- **THEN** `WorkspaceState.connection` становится `ConnectionFailed`, а не `ConnectionLost`

#### Scenario: Переподключение после потери
- **WHEN** `WorkspaceState.connection` — `ConnectionLost`, и вызывается `reconnect()`, который успешно открывает транспорт
- **THEN** соединение проходит `Reconnecting` с `attempt: 1` и становится `Connected`

#### Scenario: Позднее событие старого соединения
- **WHEN** после `reconnect()` приходит `session/update` от транспорта прежнего поколения
- **THEN** ни `WorkspaceState`, ни `SessionView` не меняются

#### Scenario: Неудачное переподключение не повторяется
- **WHEN** `reconnect()` не может открыть транспорт
- **THEN** `WorkspaceState.connection` становится `ConnectionFailed` после одной попытки, а `Reconnecting` за время вызова имел `attempt: 1`

#### Scenario: Повторный Connect во время подключения
- **WHEN** открыта сессия, `connect()` ждёт открытия транспорта резолвером, вызывается второй `connect()`, а затем первая попытка завершается ошибкой (например, резолвер встроенного агента отменил устаревший `open`)
- **THEN** `WorkspaceState.connection` между вызовами не становится `ConnectionFailed`: остаётся `Connecting` второй попытки до её исхода; сессия первой попыткой не возобновляется и не загружается

#### Scenario: Повторный Reconnect во время переподключения
- **WHEN** `reconnect()` ждёт открытия транспорта, вызывается второй `reconnect()`, и первая попытка завершается ошибкой
- **THEN** `WorkspaceState.connection` остаётся `Reconnecting` второй попытки до её исхода, без промежуточного `ConnectionFailed`, а сессии первой попыткой не возобновляются

#### Scenario: Поздний успех устаревшей попытки
- **WHEN** первая попытка `connect()` завершается успешно уже после старта второй попытки, которая ещё не завершилась
- **THEN** первая попытка не публикует `Connected` и возможности агента, не запрашивает `session/list` и не загружает сессии; `WorkspaceState` меняет только исход второй попытки

### Requirement: Инкрементальная проекция транскрипта
`TranscriptProjector` SHALL строить `TranscriptItem` сессии инкрементально по новым `session/update`: дельты `agent_message_chunk` и `agent_thought_chunk` подряд дописываются в один элемент того же вида, любое другое обновление закрывает отрезок; `tool_call` с известным `toolCallId` обновляет существующий элемент, а не добавляет второй; статус и одобрение вызова берутся из read-модели хода ядра клиента; запрос разрешения привязывается к `ToolCallItem` по `toolCallId`, а для вызова без `tool_call` — к элементу вызова в конце хода; сорвавшийся ход добавляет `NoticeItem` вида `error` с типизированным сбоем хода (`PromptFailure`), завершённый ход без вывода агента — `NoticeItem` вида `emptyTurn`; ход, завершённый с `stopReason` `max_tokens`, `max_turn_requests` или `refusal`, — `NoticeItem` вида `turnStopped` всегда, даже при выводе агента, и вместо `emptyTurn` у хода без вывода (решение пользователя 2026-11-08, design.md change `add-provider-setup-ui`, Q33, D27). Заметка `turnStopped` SHALL строиться только по `stopReason` ответа на `session/prompt`: у ходов реплея `session/load` его нет, и заметки у них нет (Q36). Тексты `turnStopped`: `max_tokens` — `The model reached its token limit, so the turn ended.`; `max_turn_requests` — `The turn reached the limit of model requests.`; `refusal` — `The agent refused to continue.`. Если итог хода `max_turn_requests` несёт причину бюджета (acp-protocol-client «Причина остановки по бюджету») со значением `steps`, `tokens`, `cost`, `duration` или `deadline`, заметка `turnStopped` SHALL называть лимит: `The turn stopped: budget exceeded: <limit>.`; без причины или с незнакомой причиной SHALL оставаться текст `The turn reached the limit of model requests.` (design.md change `add-usage-extension`, D10, D21 Т6). Повторно обработанный снимок сессии SHALL быть no-op. Для любой последовательности обновлений результат инкрементальной проекции SHALL совпадать с проекцией с нуля по всем ходам сессии.

#### Scenario: Свойство на корпусе фикстур
- **WHEN** выполняется `transcript_projector_test.dart: incremental projection equals full rebuild for every fixture`
- **THEN** для каждой фикстуры корпуса с ролью `client` на каждом шаге инкрементальная проекция равна проекции с нуля

#### Scenario: Повторная доставка tool_call
- **WHEN** агент дважды присылает `tool_call` с одним `toolCallId`
- **THEN** транскрипт содержит один `ToolCallItem` на прежней позиции с полями второго кадра

#### Scenario: Заметка о сбое несёт причину агента
- **WHEN** ход срывается ответом агента, как в фикстуре `acp/prompt-failed-provider-auth`
- **THEN** `NoticeItem` вида `error` этого хода несёт `PromptFailure.agent` с `errorClass: "auth"`, сообщением агента и `retryable: false`

#### Scenario: Ход упёрся в лимит токенов после размышлений
- **WHEN** ход содержит только `agent_thought_chunk` и завершается ответом агента с `stopReason: max_tokens`
- **THEN** транскрипт хода содержит `ThoughtItem` и один `NoticeItem` вида `turnStopped` с текстом `The model reached its token limit, so the turn ended.`; `NoticeItem` вида `emptyTurn` нет

#### Scenario: Отказ агента после текста
- **WHEN** ход содержит `agent_message_chunk` и завершается с `stopReason: refusal`
- **THEN** после `AgentTextItem` хода есть `NoticeItem` вида `turnStopped` с текстом `The agent refused to continue.`; ход `end_turn` и `cancelled` такой заметки не получает

#### Scenario: Реплей session/load без заметки исхода
- **WHEN** сессия загружена через `session/load`, и в реплее истории есть ход, который при живом выполнении завершился с `stopReason: max_tokens` (реплей ACP не передаёт `stopReason`, `03-Session Setup.md`, «Loading a Session»), а после загрузки новый ход той же сессии завершается с `stopReason: max_tokens`
- **THEN** ход реплея не получает `NoticeItem` вида `turnStopped`, а новый ход получает; исход хода клиент не хранит и не восстанавливает (решение пользователя 2026-11-09, design.md change `add-provider-setup-ui`, Q36)

#### Scenario: Лимит стоимости
- **WHEN** ход завершён `max_turn_requests` с причиной `cost`
- **THEN** в ленте заметка `turnStopped` с текстом `The turn stopped: budget exceeded: cost.`

#### Scenario: Причина неизвестна
- **WHEN** ход завершён `max_turn_requests` без причины или с причиной `energy`
- **THEN** в ленте заметка `turnStopped` с текстом `The turn reached the limit of model requests.`

### Requirement: Публикация представлений сессии
`SessionHandle.view` SHALL публиковать неизменяемый `SessionView` с растущим `revision` синхронно: одно изменение сессии в ядре клиента — одна публикация, и `SessionHandle.current` уже обновлён, когда другие подписчики `sessionChanges` получают это изменение. `SessionView.status` активной сессии `running` (в том числе с ожидающими одобрениями) или `cancelling` SHALL означать «сессия занята»; `SessionView.configOptionInFlight` SHALL быть отличным от `null` на время запроса `session/set_config_option`, и повторный `SessionHandle.setConfigOption` в это время SHALL быть no-op. `SessionView.plan` SHALL содержать записи последнего обновления `plan` сессии (`PlanEntryView`: содержание, статус, приоритет) в порядке агента, а до первого обновления — пустой список; каждое обновление `plan` SHALL заменять план целиком.

#### Scenario: Флаги фасада совпадают с прежними
- **WHEN** ход идёт и ждёт одобрения
- **THEN** `CodeLabShellState.isPromptSubmitting` и `canCancel` равны `true`, а после `stopReason` оба `false`, как до переноса

#### Scenario: Повторная опция в полёте
- **WHEN** `setConfigOption` вызывается второй раз до ответа на первый
- **THEN** второй запрос не отправляется

#### Scenario: План заменяется целиком
- **WHEN** агент присылает `plan` из трёх записей, затем `plan` из двух
- **THEN** `SessionView.plan` сначала содержит три записи, затем ровно две записи второго обновления

### Requirement: Очередь промптов на сессию
Каждая сессия SHALL иметь свою `PromptQueue`. `SessionHandle.send` SHALL отправлять `session/prompt` сразу, если сессия свободна, и ставить промпт в очередь, если она занята; после конца хода первый элемент очереди SHALL уходить автоматически, пока очередь не опустеет. `remove`, `sendNow` (отправка элемента вне очереди; в занятой сессии — no-op) и `clear` SHALL работать по стабильному id элемента; id НЕ SHALL переиспользоваться в пределах `ClientWorkspace`. Исход каждого хода, в том числе промпта из очереди, SHALL публиковаться в `ClientWorkspace.promptOutcomes`. Очередь НЕ SHALL сохраняться и отправляться агенту иначе как промптом.

#### Scenario: Промпт из очереди после конца хода
- **WHEN** во время хода в очередь добавлен промпт, а затем ход завершился
- **THEN** выполняется `prompt_queue_test.dart: queued prompt is sent after the turn ends` — промпт уходит одним `session/prompt`, очередь пуста

#### Scenario: Очереди сессий независимы
- **WHEN** в очередь сессии A добавлен промпт, а активна сессия B
- **THEN** очередь B пуста, и промпт A уходит только по концу хода A

### Requirement: Одобрения привязаны к вызову
`SessionView.pendingApprovals` SHALL содержать запросы `session/request_permission` с `toolCallId`, заголовком, видом, сырыми аргументами и вариантами ответа по `kind`. `PendingApprovalView.critical` SHALL быть `true` только тогда, когда `_meta.codelab.critical` запроса или его `toolCall` равно `true` (Dart-агент помечает так опасные команды в `toolCall`); другое значение или его отсутствие SHALL давать `false`. `SessionHandle.respond` SHALL отправлять выбранный `optionId` только в запрос этой сессии; ответ в одной сессии НЕ SHALL менять одобрения другой. Одобрение привязано и к соединению, в котором пришёл запрос: при замене транспорта (`reconnect`) и при неожиданной потере соединения kit SHALL снимать каждое ждущее одобрение каждой сессии — оно получает статус `cancelled`, уходит из `pendingApprovals` и карточки вызова, ход больше не ждёт одобрения, а в диагностику пишется предупреждение с id сессии, одобрения и вызова без сырых аргументов. Поздний `respond` по снятому одобрению SHALL завершаться ошибкой и НЕ SHALL отправлять ответ ни в одно соединение. Очередь промптов сессии при этом SHALL сохраняться. Запрос нового соединения SHALL обрабатываться как новый, даже если его JSON-RPC id совпал с id снятого (design.md change `require-project-folder`, «Затронутые пакеты», `codelab_client_acp`; D22).

#### Scenario: Ответ в фоновой сессии
- **WHEN** у сессий A и B ожидают одобрения, и пользователь отвечает в B
- **THEN** одобрение A остаётся ожидающим

#### Scenario: Критичный запрос
- **WHEN** агент присылает `session/request_permission` с `toolCall._meta: {"codelab": {"critical": true}}` или с `_meta: {"codelab": {"critical": true}}` у запроса
- **THEN** у соответствующего `PendingApprovalView` `critical == true`, у запроса без этого поля или со значением, отличным от `true`, — `false`

#### Scenario: Перезапуск снимает одобрение detached-сессии
- **WHEN** ход сессии `a1` с одним промптом в очереди ждёт одобрения, и `reconnect()` подключается к агенту без `loadSession`
- **THEN** `a1` — `detached`, её `pendingApprovals` пуст и карточки одобрения в транскрипте нет, промпт остаётся в очереди, а `respond` по прежнему id завершается ошибкой без ответа агенту

#### Scenario: Потеря соединения снимает одобрение
- **WHEN** ход ждёт одобрения, и транспорт установленного соединения неожиданно падает
- **THEN** `pendingApprovals` сессии пуст, а `respond` по прежнему id завершается ошибкой без отправки ответа

#### Scenario: Ответ во время замены транспорта
- **WHEN** ход ждёт одобрения, хост вызывает `reconnect()`, и до завершения замены транспорта пользователь отвечает на одобрение
- **THEN** одобрение снято, ответ не отправлен ни в старое, ни в новое соединение

#### Scenario: Запрос нового соединения с прежним id
- **WHEN** одобрение с JSON-RPC id `7` снято при `reconnect()`, и агент нового соединения присылает `session/request_permission` с id `7`
- **THEN** запрос виден в `pendingApprovals`, и ответ пользователя уходит в новое соединение ровно один раз

### Requirement: Диагностика без секретов
`ClientWorkspace.diagnostics` SHALL публиковать `WorkspaceDiagnostic` о событиях kit — исходе хода, отмене, ответе на одобрение, опции конфигурации, неожиданной потере соединения — только после редакции секретов `SecretRedactor`; `describeFailure` SHALL давать текст ошибки для UI и CLI без токенов и ключей.

Текст сбоя в `WorkspaceDiagnostic` SHALL зависеть от базовой политики payload ядра, которую kit читает из порта `AgentBackend` (`protocolPayloads`), а не из второго параметра (design.md change `redesign-protocol-pane`, D3, «Текст ошибки агента»): при `metadataOnly` — постоянный текст CodeLab и описание сбоя без текста агента (класс ошибки, код JSON-RPC и его стандартное имя, код транспортной ошибки), при `full` — `describeFailure`. Текст для пользователя — исход хода `PromptFailed`, заметка транскрипта, `ConnectionView.failed.message` — SHALL сохранять текст агента после маскирования секретов при любой политике.

#### Scenario: Токен в тексте ошибки
- **WHEN** транспорт установленного соединения падает с сообщением, содержащим токен
- **THEN** опубликованная диагностика `Connection to ACP agent lost` содержит маску вместо токена

#### Scenario: Сбой явного подключения не дублируется
- **WHEN** `connect` завершается ошибкой транспорта
- **THEN** диагностика потери соединения не публикуется

#### Scenario: Диагностика без текста ошибки агента
- **WHEN** при базовой политике `metadataOnly` агент отвечает на `session/prompt` ошибкой, `error.message` которой содержит путь к файлу
- **THEN** опубликованная диагностика `Failed to send prompt` несёт код ошибки и класс, но не текст `error.message`
- **AND** заметка об ошибке хода в транскрипте содержит текст `error.message` агента

#### Scenario: Диагностика с текстом ошибки при full
- **WHEN** при базовой политике `full` агент отвечает на `session/prompt` той же ошибкой
- **THEN** опубликованная диагностика `Failed to send prompt` содержит текст `error.message` агента после маскирования секретов

### Requirement: Профили и резолверы транспорта
`ConnectionProfile` SHALL быть закрытой иерархией `StdioProfile`, `WebSocketProfile` и `EmbeddedProfile`; токен WebSocket в профиле SHALL храниться ссылкой, а не значением; значение SHALL давать порт `SecretSource`. `EmbeddedProfile` SHALL нести только `id`, `label` и строку `hostProfile` (имя профиля хоста встроенного агента, например `embedded-cli`); типов ядра агента kit НЕ SHALL знать (design.md change `add-embedded-agent-mode`, D7). Превращение профиля в `AcpTransport` SHALL выполнять `TransportResolver`, который регистрирует composition root; kit НЕ SHALL открывать процессы и сокеты и НЕ SHALL собирать агента сам. `ConfigTransportResolver` kit SHALL переводить `StdioProfile` и `WebSocketProfile` в конфигурацию транспорта `codelab_acp_transports` и вызывать фабрику, которую передал хост; `EmbeddedProfile` он НЕ SHALL поддерживать. `JsonFileProfileStore` НЕ SHALL сохранять `EmbeddedProfile` (`ArgumentError`) и SHALL отвергать запись `"type": "embedded"` при чтении `FormatException`, как неизвестный тип. `parseShellWords` SHALL делить строку команды как POSIX shell без подстановок: пробелы вне кавычек разделяют слова, одинарные кавычки сохраняют текст буквально, двойные кавычки сохраняют текст с экранированием `\"` и `\\`, обратная косая вне кавычек экранирует следующий символ; незакрытая кавычка SHALL давать `FormatException`.

#### Scenario: Профиль без резолвера
- **WHEN** `connect` вызывается с профилем, для которого не зарегистрирован резолвер
- **THEN** `WorkspaceState.connection` становится `ConnectionFailed` с сообщением о неподдерживаемом профиле, транспорт не открывается

#### Scenario: Встроенный профиль без резолвера встроенного агента
- **WHEN** `ClientWorkspace` собран только с `ConfigTransportResolver`, и `connect` вызывается с `ConnectionProfile.embedded(id: 'embedded', label: 'Embedded agent', hostProfile: 'embedded-cli')`
- **THEN** `WorkspaceState.connection` становится `ConnectionFailed` с сообщением о неподдерживаемом профиле

#### Scenario: Встроенный профиль не сохраняется в profiles.json
- **WHEN** `JsonFileProfileStore.save` получает список с `EmbeddedProfile`, а затем отдельно `load` читает файл с записью `"type": "embedded"`
- **THEN** `save` бросает `ArgumentError` и файл не меняется; `load` бросает `FormatException`

#### Scenario: Кавычки в команде
- **WHEN** `parseShellWords('python -m "codelab agent" --name \'a b\' x\\ y')`
- **THEN** результат — `python`, `-m`, `codelab agent`, `--name`, `a b`, `x y`

#### Scenario: Незакрытая кавычка
- **WHEN** `parseShellWords('run "oops')`
- **THEN** бросается `FormatException`

### Requirement: IO-адаптеры клиента
`dart:io`-реализации портов клиента SHALL жить в `packages/dart/codelab_client_io`:
- `IoTextFileIo`;
- `IoTerminalProcessRunner`;
- `IoWorkingDirectoryProvider`;
- `IoProjectFiles` — порт `ProjectFiles`: лексическая проверка вместе со склейкой пути в стиле текущей ОС до обращения к диску (на Windows сегмент с `\` или `:` даёт `invalidPath`); realpath корня; проверка границы по realpath до перечисления и чтения; если цель не разрешается (любая ошибка разрешения), путь проходится от корня без перехода по ссылкам: ссылка, чей realpath не разрешается или разрешается вне корня, либо ближайший разрешимый предок вне корня дают `outsideRoot`, иначе — исходная ошибка (`notFound`, `unreadable`); перечисление одного уровня с лимитом записей, чтение не больше `maxBytes + 1` байт с классификацией `classifyPreview` kit; символическая ссылка с целью вне корня перечисляется как `symlinkOutside` и не раскрывается; битая ссылка, FIFO и сокет перечисляются как `other`; `list` файла и `read` папки дают `unreadable` (design.md change `add-file-preview-and-tree`, D3, Q16);
- `ioTransportResolver` — `ConfigTransportResolver` kit с настоящими транспортами stdio и WebSocket;
- `JsonFileProfileStore` (`$CODELAB_HOME/profiles.json`, общий файл CLI и app);
- `JsonFileRecentProjectsStore` (`$CODELAB_HOME/recent_projects.json`, общий файл CLI и app; требование «Хранилище недавних проектов в CODELAB_HOME»).

Реализации на Flutter-плагинах (`FileSelectorProjectFolderPicker`) SHALL оставаться в app; отдельной реализации `RecentProjectsStore` на `shared_preferences` в app НЕ SHALL быть (design.md change `share-recent-projects-store`, D9). `ProfileStore.remove(id)` SHALL удалять профиль с этим `id` и возвращать `true`, а без такого профиля — возвращать `false` и не менять файл. `JsonFileProfileStore` SHALL записывать `profiles.json` через уникальный временный файл в том же каталоге, сброшенный на диск (`flush`) до атомарного переименования: прерванная запись НЕ SHALL оставлять под именем `profiles.json` пустой или неполный файл (design.md change `add-app-settings-shell`, D7). Классификатора ошибок проверки профиля (`classifyProbeFailure`) в пакете НЕ SHALL быть: проверка профиля удалена (design.md change `remove-test-connection`, D2).

#### Scenario: Профили сохраняются в JSON
- **WHEN** `JsonFileProfileStore` сохраняет профиль `WebSocketProfile` и читает его заново
- **THEN** профиль восстановлен полностью, а файл не содержит значения токена

#### Scenario: Удаление профиля
- **WHEN** в `JsonFileProfileStore` сохранены профили `remote` и `local`, и вызывается `remove('remote')`
- **THEN** результат — `true`, а новое хранилище на том же файле читает только `local`

#### Scenario: Барель без классификатора проверки
- **WHEN** код импортирует `package:codelab_client_io/codelab_client_io.dart`
- **THEN** `classifyProbeFailure` не экспортируется, а `ioTransportResolver`, `JsonFileProfileStore` и `JsonFileRecentProjectsStore` доступны

#### Scenario: Символическая ссылка наружу
- **WHEN** `IoProjectFiles.list` перечисляет корень временной папки со ссылкой `out` на папку вне корня, а затем вызывается `read(root, 'out/x.txt')`
- **THEN** `out` перечислен как `symlinkOutside`, а чтение даёт `ProjectFilesFailure` вида `outsideRoot`, и файл вне корня не открывается

#### Scenario: Несуществующий файл за ссылкой наружу
- **WHEN** в корне ссылка `out` на папку вне корня, и `IoProjectFiles.read` читает `out/missing.txt`, которого нет
- **THEN** результат — `ProjectFilesFailure` вида `outsideRoot`, а не `notFound`

#### Scenario: Битая и рабочая ссылки наружу неразличимы
- **WHEN** в корне ссылка `gone` на несуществующий путь вне корня и ссылка `real` на существующий файл вне корня, и `IoProjectFiles.read` читает обе
- **THEN** оба результата — `ProjectFilesFailure` вида `outsideRoot`

#### Scenario: Ошибка разрешения за ссылкой наружу
- **WHEN** за ссылкой `out` на папку вне корня путь `out/file.txt/x` даёт ENOTDIR, путь `out/locked/x` — EACCES, а путь `out/loop/x` — ELOOP
- **THEN** все три чтения дают `ProjectFilesFailure` вида `outsideRoot`

#### Scenario: Ошибка разрешения внутри корня
- **WHEN** внутри корня читаются `lib/missing.dart` (нет файла) и `locked/x` (папка `locked` внутри корня без прав)
- **THEN** результаты — `notFound` и `unreadable` соответственно

#### Scenario: Windows-сегмент отклоняется адаптером
- **WHEN** `IoProjectFiles` со стилем путей Windows получает относительный путь `lib\a.dart` или `C:x`
- **THEN** результат — `ProjectFilesFailure` вида `invalidPath` до обращения к диску

#### Scenario: Перечисление файла и чтение папки
- **WHEN** `IoProjectFiles.list` вызывается для файла `a.txt`, а `IoProjectFiles.read` — для папки `lib`
- **THEN** оба результата — `ProjectFilesFailure` вида `unreadable`

#### Scenario: FIFO в перечислении
- **WHEN** в корне лежит именованный канал `pipe`
- **THEN** `pipe` перечислен с видом `other`, и чтение его не открывает

#### Scenario: Большой файл читается не целиком
- **WHEN** `IoProjectFiles.read` читает файл 3 МиБ с `maxBytes` 1 МиБ
- **THEN** результат — `TooLargePreview` с размером 3 МиБ, а прочитано не больше 1 МиБ + 1 байта

### Requirement: Список и загрузка сессий проекта
`WorkspaceState.sessions` SHALL быть списком сессий проекта: сначала сессии, открытые в этом запуске, затем ещё не открытые сессии агента из `session/list` в порядке агента; сессия SHALL входить в список один раз. После каждого успешного `connect` и `reconnect` kit SHALL запрашивать первую страницу `session/list` с `cwd` проекта, если агент объявил `sessionCapabilities.list`. Неоткрытая сессия SHALL иметь статус `notLoaded`, заголовок и время изменения из ответа агента. `WorkspaceState.hasMoreSessions` SHALL показывать наличие следующей страницы; `ClientWorkspace.loadMoreSessions()` SHALL запрашивать её, а курсор kit НЕ SHALL отдавать хостам. `ClientWorkspace.loadSession(id, cwd)` SHALL открывать сессию через `session/load` и строить её транскрипт из реплея с нуля; повторный вызов для той же сессии во время загрузки SHALL не отправлять второй `session/load`. Без `loadSession` у агента `loadSession` SHALL завершаться ошибкой рабочего пространства без запроса к агенту.

#### Scenario: Сайдбар после подключения
- **WHEN** агент объявил `sessionCapabilities.list` и в его журнале две сессии проекта
- **THEN** после `connect()` `WorkspaceState.sessions` содержит обе со статусом `notLoaded` и их заголовками

#### Scenario: Открытая сессия не дублируется
- **WHEN** сессия, созданная в этом запуске, есть и в ответе `session/list`
- **THEN** в `WorkspaceState.sessions` она одна, со статусом открытой сессии

#### Scenario: Подгрузка следующей страницы
- **WHEN** ответ `session/list` содержит `nextCursor`, и хост вызывает `loadMoreSessions()`
- **THEN** kit отправляет `session/list` с этим курсором и добавляет новые сессии в конец списка; после страницы без `nextCursor` `hasMoreSessions` — `false`

#### Scenario: Загрузка сессии из списка
- **WHEN** хост вызывает `loadSession` для сессии `notLoaded`, и агент повторяет историю до ответа на `session/load`
- **THEN** у сессии появляется `SessionHandle`, её `SessionView.transcript` содержит повторённые реплики пользователя и ответы агента, а статус в `WorkspaceState.sessions` — `idle`

#### Scenario: Ошибка загрузки
- **WHEN** агент отвечает на `session/load` ошибкой
- **THEN** сессия остаётся `notLoaded`, `SessionHandle` не создаётся, а диагностика содержит причину без секретов

### Requirement: Сессии после переподключения
Следующие правила SHALL применяться только при сохранении назначения по требованию «Граница удалённого назначения».

После успешного `reconnect()` kit SHALL загружать каждую открытую сессию через `session/load` с её собственным `cwd`, начиная с активной, если агент объявил `loadSession`. Транскрипт загруженной сессии SHALL строиться из реплея заново, а не дополняться. Если агент не объявил `loadSession` или `session/load` открытой сессии завершился ошибкой, сессия SHALL получать статус `detached`, а в её транскрипт SHALL добавляться уведомление о потере связи. `detached`-сессия НЕ SHALL отправлять промпты агенту — `send()` SHALL завершаться исходом `PromptFailed` — и НЕ SHALL сливать свою очередь. `loadSession` SHALL принимать и `detached`-сессию: после успешной загрузки она снова принимает промпты, а её очередь сливается по общим правилам (design.md change `require-project-folder`, D16).

#### Scenario: Переподключение к агенту с loadSession
- **WHEN** открыты две сессии, и `reconnect()` подключается к агенту с `loadSession`
- **THEN** kit отправляет `session/load` сначала для активной сессии, затем для второй, и транскрипт каждой совпадает с реплеем агента

#### Scenario: Агент без loadSession
- **WHEN** `reconnect()` подключается к агенту без `loadSession`
- **THEN** каждая открытая сессия получает статус `detached` и уведомление `The agent cannot restore sessions after reconnecting.`, а промпт в неё завершается `PromptFailed` без запроса к агенту

#### Scenario: Сессии разных папок
- **WHEN** открыты сессии с `cwd` `/work/a` и `/work/b`, и `reconnect()` подключается с корнем процесса `/work/a`
- **THEN** `session/load` отправлен для обеих сессий, каждой — с её `cwd`

#### Scenario: Загрузка detached-сессии
- **WHEN** сессия `a1` в состоянии `detached` с очередью из одного промпта, агент подключён и объявил `loadSession`, и хост вызывает `loadSession(a1, cwd: '/work/a')`
- **THEN** сессия загружена, её статус больше не `detached`, а промпт из очереди отправлен агенту после загрузки

### Requirement: Восстановление после перезапуска
Следующие правила сохранения и чтения снимка SHALL применяться только к локальному проекту. Удалённая цель управляется требованием «Граница удалённого назначения».

Kit SHALL сохранять снимок рабочего пространства через порт `WorkspaceSnapshotStore`: версия формата, проект, активная сессия и открытые сессии (`id`, `cwd`). Снимок НЕ SHALL содержать курсоры `session/list`, транскрипты, очереди промптов, профили и секреты. Запись SHALL выполняться после успешных создания, загрузки и активации сессии и смены проекта; записи НЕ SHALL накладываться — изменения во время записи SHALL склеиваться в одну следующую запись с последним снимком, а закрытие рабочего пространства SHALL дожидаться последней записи; ошибка записи SHALL быть диагностикой, а не отказом операции. До чтения снимка при старте хоста kit НЕ SHALL писать снимок. При старте хоста kit SHALL читать снимок и отдавать проект хосту; битый снимок или неизвестная версия SHALL удаляться с диагностикой. При первом успешном подключении в запуске kit SHALL восстанавливать сессии, если проект с тех пор не сменён; выбор другого проекта до подключения SHALL отменять восстановление: сессии снимка SHALL появляться в списке, активная сессия SHALL загружаться через `session/load`, если агент объявил `loadSession` и её `cwd` равен проекту снимка (точное равенство записей). Активная сессия с другим `cwd` НЕ SHALL загружаться, активироваться и заменяться новой сессией: она остаётся строкой `notLoaded` и открывается только действием хоста (design.md change `require-project-folder`, D10). Агент без `loadSession` или ошибка загрузки активной сессии в папке проекта SHALL приводить к `session/new` в проекте снимка с уведомлением в транскрипте новой сессии; при ошибке загрузки id SHALL удаляться из снимка. Восстановление НЕ SHALL отправлять промпты и ответы на одобрения.

#### Scenario: Перезапуск с агентом, умеющим загружать сессии
- **WHEN** снимок содержит активную сессию `sess_42`, и первое подключение после старта идёт к агенту с `loadSession`
- **THEN** kit загружает `sess_42` через `session/load`, делает её активной, а остальные сессии снимка показывает со статусом `notLoaded`

#### Scenario: Агент не знает сессию из снимка
- **WHEN** агент отвечает ошибкой на `session/load` активной сессии снимка
- **THEN** kit создаёт новую сессию в проекте снимка с уведомлением `Session <id> could not be restored; a new session was started.` и удаляет id из снимка

#### Scenario: Проект сменён до первого подключения
- **WHEN** снимок указывает на проект `/work`, а хост до первого подключения выбрал другой проект — через `selectProject` или папкой в `connect`
- **THEN** kit не восстанавливает снимок: не добавляет его сессии в список, не шлёт `session/load` и `session/new`, а в следующую запись снимка попадает новый проект без сессий прошлого

#### Scenario: Битый снимок
- **WHEN** снимок не разбирается или имеет неизвестную версию
- **THEN** kit записывает диагностику, удаляет снимок и стартует без восстановления

#### Scenario: Изменения во время записи склеиваются
- **WHEN** проект меняется дважды, пока предыдущая запись снимка ещё идёт
- **THEN** после неё выполняется ровно одна запись — с последним проектом

#### Scenario: Снимок без лишнего
- **WHEN** kit записывает снимок после загрузки сессии со списком, у которого есть `nextCursor`
- **THEN** в снимке нет курсора, транскрипта, очереди и секретов

#### Scenario: Активная сессия снимка в другой папке
- **WHEN** снимок содержит проект `/work/app` и активную сессию `s1` с `cwd` `/`, и первое подключение в запуске идёт к агенту с `loadSession`
- **THEN** `session/load` и `session/new` для `s1` не отправлены, `s1` в списке со статусом `notLoaded`, активной сессии нет

#### Scenario: Активная сессия в другой папке у агента без loadSession
- **WHEN** снимок содержит проект `/work/app` и активную сессию `s1` с `cwd` `/`, и агент не объявил `loadSession`
- **THEN** новая сессия с уведомлением не создаётся

### Requirement: Повтор сорвавшегося хода
`SessionHandle` SHALL предоставлять `retry()`, который отправляет `prompt` последнего хода сессии новым `session/prompt` по обычному пути отправки, не меняя и не удаляя прежние ходы. Сессия, чей последний ход сорвался, SHALL принимать новый ход. `SessionView.canRetry` SHALL быть истинным тогда и только тогда, когда выполнены все условия:

- последний ход сессии имеет статус `failed`;
- сбой не `connectionLost` и не сбой агента с `retryable: false`;
- сессия не занята и связана с агентом.

Вызов `retry()` при ложном `canRetry` SHALL отклоняться без отправки запроса.

#### Scenario: Повтор после сбоя сети
- **WHEN** последний ход сессии сорвался с `errorClass: "network"` и `retryable: true`, соединение `Connected`, и вызывается `retry()`
- **THEN** kit отправляет `session/prompt` с тем же `prompt`, сорвавшийся ход остаётся в транскрипте, а новый ход добавляется после него

#### Scenario: Повтор запрещён агентом
- **WHEN** последний ход сорвался с `retryable: false`
- **THEN** `SessionView.canRetry` ложно, и `retry()` не отправляет запрос

#### Scenario: Ход, прерванный потерей соединения, не повторяется
- **WHEN** ход сорвался из-за потери соединения
- **THEN** `SessionView.canRetry` ложно

#### Scenario: Занятая сессия не повторяет ход
- **WHEN** последний ход сорвался, а пользователь уже отправил следующий промпт, и сессия занята его ходом
- **THEN** `SessionView.canRetry` ложно

### Requirement: Каталог команд палитры
`codelab_client_core` SHALL предоставлять `CommandCatalog` — неизменяемое слияние команд хоста (`HostCommand`: id, имя, название, описание, доступность, дополнительные строки поиска) и команд агента активной сессии (`SessionView.agentCommands`). Какие команды есть у хоста, SHALL решать хост; kit НЕ SHALL знать о командах конкретного хоста и об иконках. `CommandCatalog.commands` SHALL перечислять команды хоста в порядке хоста, затем команды агента в порядке `available_commands_update`. Недоступная команда хоста SHALL исключаться, если агент объявил команду с тем же именем (без `/`, с учётом регистра); доступная команда хоста и одноимённая команда агента SHALL оставаться обе. Повтор имени внутри списка агента SHALL давать одну команду — первую. `CommandCatalog.search(query)` SHALL снимать пробелы по краям и ведущий `/`, сравнивать без учёта регистра и для пустого запроса возвращать `commands`; иначе SHALL возвращать подходящие команды в порядке правил: префикс имени, подстрока имени, подпоследовательность имени, подстрока названия, описания или дополнительной строки поиска команды хоста; внутри правила — в порядке `commands`.

Дополнительные строки поиска (`HostCommand.searchAliases`) задаёт хост; по умолчанию их нет. Их язык kit НЕ SHALL учитывать и НЕ SHALL показывать их как название или описание. Desktop кладёт туда английские название и описание команды, когда интерфейс не на английском (change `add-desktop-localization`, D4). У команд агента дополнительных строк поиска нет: они ищутся по имени и описанию от агента.

#### Scenario: Заглушка хоста уступает агенту
- **WHEN** хост передаёт недоступную `compact` и доступную `new`, а агент объявил `compact` и `new`
- **THEN** `commands` содержит `new` хоста, затем `compact` и `new` агента, без `compact` хоста

#### Scenario: Ранжирование поиска
- **WHEN** в каталоге команды агента `review` («Review the plan») и `plan`, и вызывается `search('pl')`
- **THEN** результат — `plan`, затем `review`

#### Scenario: Подпоследовательность имени
- **WHEN** в каталоге команда `compact`, и вызывается `search('/cpt')`
- **THEN** результат содержит `compact`

#### Scenario: Пустой запрос
- **WHEN** вызывается `search('/')`
- **THEN** результат совпадает с `commands`

#### Scenario: Поиск по дополнительной строке команды хоста
- **WHEN** хост передаёт команду `new` с названием «Новая сессия» и дополнительными строками поиска `New session` и `Start a new session.`, агент объявил команду `review` («Review the plan»), и вызывается `search('session')`
- **THEN** результат — только `new`; `search('новая')` тоже даёт `new`, а `search('plan')` — только `review` агента

#### Scenario: Дополнительная строка — последнее правило
- **WHEN** хост передаёт команды `new` с дополнительной строкой `New session` и `sessions` без дополнительных строк, и вызывается `search('sess')`
- **THEN** результат — `sessions` (префикс имени), затем `new` (дополнительная строка)

#### Scenario: Хост без дополнительных строк
- **WHEN** хост передаёт команды без `searchAliases`, как CLI
- **THEN** результаты `search` совпадают с результатами до появления поля

### Requirement: Строка инструмента без сырого JSON
`ToolCallView` SHALL нести `rawInput`, пути `locations` и текст текстовых элементов `content` вызова. `ToolRowFormatter.format` SHALL быть чистой функцией `ToolCallItem` и `cwd` сессии, возвращающей `ToolRowView` с меткой, деталью и необязательной второй строкой по `dart-agent-and-clients` §12.1.6, без поля времени.

Метка SHALL определяться видом вызова: `read` → `Read`, `edit` → `Edit`, `delete` → `Delete`, `move` → `Move`, `search` → `Search`, `execute` → `Run`, `fetch` → `Fetch`, `think` → `Think`, `switch_mode` → `Mode`, `other` → `title` вызова. Вызов, чей строковый `kind` клиент не знает, имеет вид `other` (требование «Неизвестный вид вызова инструмента» acp-protocol-client) и получает метку по `title`. У `switch_mode` нет своих полей `rawInput`: его деталь берётся общим правилом из `title` (design.md change `tolerate-unknown-tool-kind`, D7).

Деталь SHALL браться первым подходящим правилом §12.1.6 из скалярных полей `rawInput` или `locations` и никогда не из сериализации объекта; путь внутри `cwd` SHALL показываться относительно `cwd`; у `fetch` SHALL отбрасываться схема, ведущие `/`, `\` и пробелы, userinfo, query-строка и фрагмент: перед разбором SHALL удаляться табы и переводы строк и обрезаться пробелы (в том числе юникодные) и управляющие символы по краям; userinfo — всё до последнего `@` в authority, то есть до первого `/`, `?` или `#` после схемы и ведущих `/`, `\` и пробелов (или от начала адреса, если схемы нет); `\` границей authority не считается, а `@` в пути, query и фрагменте userinfo не считается; управляющие символы SHALL заменяться пробелом; значение SHALL проходить маскирование секретов и SHALL быть не длиннее 160 символов с `…`. Если деталь пуста или совпадает с меткой, а `title` отличается от метки, деталью SHALL становиться `title`.

Вторая строка SHALL быть первой непустой строкой первого текстового элемента у вызова в статусе `failed` и отсутствовать у остальных. Проекция с новыми полями SHALL сохранять равенство инкрементальной проекции и проекции с нуля (требование «Инкрементальная проекция транскрипта»).

#### Scenario: Команда из нескольких строк
- **WHEN** форматируется вызов `execute` с `rawInput.command` "npm test --\n  --watch=false"
- **THEN** `ToolRowView` — метка `Run`, деталь `npm test -- --watch=false`, второй строки нет

#### Scenario: Чтение диапазона внутри проекта
- **WHEN** форматируется вызов `read` с `rawInput` `{"path": "/work/app/lib/a.dart", "offset": 10, "limit": 20}` в сессии с `cwd` `/work/app`
- **THEN** метка `Read`, деталь `lib/a.dart:10-29`

#### Scenario: URL без query-строки
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "https://example.com/docs?token=abc"
- **THEN** деталь `example.com/docs`, и строка `token=abc` не попадает в `ToolRowView`

#### Scenario: Адрес fetch теряет userinfo
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "https://user:pass@example.com/x?t=1"
- **THEN** деталь `example.com/x`, и строки `user` и `pass` не попадают в `ToolRowView`

#### Scenario: Пароль адреса fetch с символом @
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "https://user:p@ss@example.com/x"
- **THEN** деталь `example.com/x`, и строки `user`, `p@ss` и `ss@` не попадают в `ToolRowView`

#### Scenario: Символ @ в пути адреса fetch
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "https://example.com/a@b"
- **THEN** деталь `example.com/a@b`

#### Scenario: Адрес fetch без схемы с userinfo
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "user:pass@example.com/x"
- **THEN** деталь `example.com/x`, и строки `user` и `pass` не попадают в `ToolRowView`

#### Scenario: Адрес fetch с ведущими слэшами
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "//user:pass@host/x" или "https:///user:pass@host/x"
- **THEN** деталь `host/x`, и строка `pass` не попадает в `ToolRowView`

#### Scenario: Адрес fetch с пробелом в начале
- **WHEN** форматируется вызов `fetch` с `rawInput.url` " https://user:pass@host/x"
- **THEN** деталь `host/x`, и строка `pass` не попадает в `ToolRowView`

#### Scenario: Обратный слэш в authority адреса fetch
- **WHEN** форматируется вызов `fetch` с `rawInput.url` "https://h\user:pass@host/x"
- **THEN** деталь `host/x`, и строка `pass` не попадает в `ToolRowView`

#### Scenario: Инструмент без скалярных полей
- **WHEN** форматируется вызов `other` с `title` "mcp__db__stats" и `rawInput` `{"items": [1, 2]}`
- **THEN** метка `mcp__db__stats`, деталь пуста, JSON не показан

#### Scenario: Смена режима
- **WHEN** форматируется вызов `switch_mode` с `title` "Ready for implementation" и без `rawInput`
- **THEN** метка `Mode`, деталь `Ready for implementation`, слово `switch_mode` не показано

#### Scenario: Вызов незнакомого вида
- **WHEN** форматируется вызов, пришедший с `kind: "future_kind"` и `title` "Plan sync"
- **THEN** метка `Plan sync`, как у вида `other`, слово `future_kind` не показано

### Requirement: Черновик профиля подключения
`codelab_client_core` SHALL предоставлять `ProfileDraft` — неизменяемый черновик профиля stdio или WebSocket. Это одна логика для «Add connection profile» в app и для будущей формы CLI (`dart-agent-and-clients` §12.4.9; design.md change `add-app-settings-shell`, D11). У черновика две операции:
- `validate` возвращает типизированные проблемы по полям, а не исключения;
- `toProfile` строит `ConnectionProfile` только из черновика без проблем. Другого пути из черновика в профиль НЕ SHALL быть.

**id.**
- `suggestProfileId(label)` SHALL давать нижний регистр, в котором каждый символ вне `[a-z0-9]` заменён на `-`, повторы `-` схлопнуты, а `-` по краям удалены.
- Допустимость id SHALL проверять `isValidProfileId`: `^[a-z0-9][a-z0-9._-]{0,63}$`.
- Id из `reservedProfileIds = {embedded, default}` (`isReservedProfileId`) SHALL отклоняться как зарезервированные: оба — имена встроенного агента (design.md change `add-app-settings-shell`, D21). Этим же множеством SHALL пользоваться `codelab profiles add`.
- Id, совпадающий с существующим без учёта регистра, SHALL отклоняться как занятый.

**stdio.**
- Команда обязательна.
- Аргументы SHALL разбираться `parseShellWords`; незакрытая кавычка — проблема поля.
- Ключ `env`, который после перевода в верхний регистр равен `KEY`, `TOKEN`, `SECRET` или оканчивается на `_KEY`, `_TOKEN`, `_SECRET`, SHALL отклоняться (SETUP-19). Текст проблемы НЕ SHALL содержать значение.

**WebSocket.**
- URL SHALL иметь схему `ws` или `wss` и непустой хост.
- URL с userinfo (имя пользователя, с паролем или без) SHALL давать проблему `urlUserInfo` с текстом `Remove the user name and password from the URL; use the Token setting instead.`, и `toProfile` профиль НЕ SHALL строить: userinfo попал бы в `profiles.json` и ушёл бы на сервер заголовком Basic auth (design.md change `add-app-settings-shell`, D11). Текст проблемы НЕ SHALL содержать URL и userinfo.
- `ws://` к хосту вне `localhost`, `127.0.0.0/8` и `::1` SHALL давать предупреждение `plaintextToRemote`. Оно требует подтверждения, но не запрещает сохранение.
- Выбор токена — `NoToken`, `EnvToken(name)` с именем переменной по правилу `^[A-Za-z_][A-Za-z0-9_]*$` (профиль получает `tokenRef: env:<name>`) или `KeepTokenRef(ref)` для существующего профиля.

**Типы.** `profileKindsFor(resolvers)` SHALL возвращать только типы, которые поддерживает хотя бы один зарегистрированный `TransportResolver` (SETUP-22).

#### Scenario: id из имени
- **WHEN** `suggestProfileId('My  Dev-Box!')`
- **THEN** результат — `my-dev-box`

#### Scenario: Занятый и зарезервированный id
- **WHEN** проверяются черновики с id `embedded`, `default`, `Dev` при существующем `dev`, `a:b` и пустым id
- **THEN** проблемы — зарезервированный, зарезервированный, занятый, недопустимый и пустой id соответственно

#### Scenario: Секретоподобный ключ окружения
- **WHEN** черновик stdio содержит env `GITHUB_TOKEN=ghp_x` и `LOG_LEVEL=debug`
- **THEN** проверка возвращает одну проблему для `GITHUB_TOKEN`, её текст не содержит `ghp_x`, а `toProfile` профиль не строит

#### Scenario: ws:// к удалённому хосту
- **WHEN** проверяются URL `ws://localhost:8765`, `ws://10.0.0.5:8765` и `wss://devbox:7420`
- **THEN** предупреждение `plaintextToRemote` есть только у второго

#### Scenario: Userinfo в URL
- **WHEN** проверяются WebSocket-черновики с URL `ws://u:sk-test-leak-0123456789@10.0.0.5:8765` и `wss://u@devbox:7420`
- **THEN** у обоих есть проблема `urlUserInfo`, её текст не содержит `u:`, `u@` и `sk-test-leak-0123456789`, а `toProfile` профиль не строит

#### Scenario: Токен из переменной окружения
- **WHEN** WebSocket-черновик с `EnvToken('DEVBOX_TOKEN')` превращается в профиль, а черновик с `EnvToken('1BAD')` проверяется
- **THEN** профиль хранит `tokenRef: env:DEVBOX_TOKEN`, а второй черновик даёт проблему имени переменной

#### Scenario: Только поддержанные типы
- **WHEN** `profileKindsFor` получает только `ConfigTransportResolver(webSocket: …)` без фабрики stdio
- **THEN** результат — только WebSocket

### Requirement: Ссылка на токен профиля
`ProfileTokenRef.parse(ref)` SHALL понимать две формы `WebSocketProfile.tokenRef` (design.md change `add-app-settings-shell`, D15; design.md change `add-provider-setup-ui`, D13):
- `env:<NAME>` для любой переменной с допустимым именем — ссылка на переменную окружения процесса (`EnvTokenRef`);
- `secret:<имя>`, где имя проходит правило `SecretNames` (`^[a-z0-9][a-z0-9._/-]{0,127}$`, без `..` и пустых сегментов), — ссылка на секрет хранилища агента (`SecretTokenRef`).

Любую другую ссылку, в том числе голое имя секрета без префикса и `secret:` с недопустимым именем, он SHALL возвращать как неподдерживаемую в этой версии. `toString()` неподдерживаемой ссылки SHALL маскировать значение: туда мог попасть вписанный вручную токен.

`ProfileSecretSource(environment, {stored})` SHALL реализовывать `SecretSource` по этому правилу:
- `env:` читает переменную окружения;
- `secret:` читает `ProfileSecrets.read(имя)` порта `stored`.

Результат SHALL быть `null`, и подключение идёт без токена, если:
- переменная пуста или отсутствует;
- секрета нет;
- порт `stored` не передан;
- ссылка не поддерживается.

Источник SHALL использоваться и app, и CLI. Значение токена НЕ SHALL кэшироваться источником: каждое открытие транспорта читает его заново. Метод источника `isSecretMissing(profile)` SHALL возвращать `true`, только если WebSocket-профиль ссылается на `secret:<имя>`, а `ProfileSecrets.isSet(имя)` ложно, либо порт `stored` не передан, либо порт бросил ошибку; значение секрета он НЕ SHALL читать. Для `env:`, профиля без токена, неподдерживаемой ссылки и не-WebSocket-профиля — `false`. Источник сам НЕ SHALL писать в журнал: предупреждение о незаданном секрете (текст — `secretMissingWarning(profileId)`) выдаёт хост перед подключением (spec app-settings и codelab-cli; design.md change `add-provider-setup-ui`, D13).

#### Scenario: Формы ссылки
- **WHEN** `ProfileSecretSource` с окружением `CODELAB_AGENT_TOKEN=t1`, `DEVBOX_TOKEN=t2`, `EMPTY=` и портом `stored`, где секрет `codelab/profiles/dev/token` = `t3`, читает `env:CODELAB_AGENT_TOKEN`, `env:DEVBOX_TOKEN`, `env:EMPTY`, `env:MISSING`, `secret:codelab/profiles/dev/token`, `secret:codelab/missing` и `codelab/profiles/dev/token`
- **THEN** результаты — `t1`, `t2`, `null`, `null`, `t3`, `null` и `null`; `ProfileTokenRef.parse('codelab/profiles/dev/token')` и `ProfileTokenRef.parse('secret:Bad Name')` — неподдерживаемые ссылки

#### Scenario: Без порта хранилища
- **WHEN** `ProfileSecretSource` создан без `stored` и читает `secret:codelab/profiles/dev/token`
- **THEN** результат `null`, исключения нет

#### Scenario: Проверка наличия секрета без чтения значения
- **WHEN** `isSecretMissing` вызывается для профилей с `secret:codelab/profiles/a/token` (задан), `secret:codelab/profiles/b/token` (не задан), `env:MISSING` и без токена
- **THEN** результаты — `false`, `true`, `false`, `false`; `ProfileSecrets.read` не вызывался

#### Scenario: Замена секрета видна при следующем подключении
- **WHEN** источник прочитал `secret:codelab/ws` = `a`, после чего другой процесс заменил значение на `b`, и транспорт открывается снова
- **THEN** второе чтение возвращает `b`

### Requirement: Записи профилей с зарезервированным id
`usableStoredProfiles(profiles)` SHALL отделять от прочитанного списка запись с зарезервированным id `default` (`ignoredDefault`) и возвращать остальные профили в порядке файла. Хосты SHALL выбирать профиль только из отделённого списка и сообщать пользователю о проигнорированной записи; `ProfileStore.load` при этом SHALL возвращать файл как есть. `JsonFileProfileStore.save` SHALL отклонять профиль с id из `reservedProfileIds` `ArgumentError`, не меняя файл. `ProfileStore.remove('default')` SHALL удалять такую запись, как любую другую.

#### Scenario: Старая запись default отделяется
- **WHEN** `ProfileStore.load` возвращает профили `default` и `dev`
- **THEN** `usableStoredProfiles` возвращает только `dev` и признак проигнорированной записи `default`

#### Scenario: Запись default нельзя сохранить, но можно удалить
- **WHEN** `JsonFileProfileStore.save` получает stdio-профиль с id `default`, а затем на файле со старой записью `default` вызывается `remove('default')`
- **THEN** `save` бросает `ArgumentError` и файл не меняется; `remove` возвращает `true`, и запись удалена

### Requirement: Неизвестный уровень риска вызова
Клиентский уровень риска одобрения (`ApprovalRiskLevel` пакета `codelab_client_acp`) SHALL иметь значение `unknown` для вызова, вид которого (`ToolKind` ACP) — `other` или не передан; `read`, `search` и `think` остаются `readOnly`. `unknown` SHALL ранжироваться выше `readOnly` и ниже `localWrite`. Автоматическая политика клиента SHALL NOT считать его чтением (AGENTS.md §10: неизвестная потенциально опасная capability не считается безопасной; решение пользователя 2026-11-08, design.md change `add-provider-setup-ui`, Q32, D27). Правила риска для незнакомого вида и `switch_mode` — approval-safety «Риск вызова неизвестного вида и смены режима». Новых полей и значений ACP это не вводит.

#### Scenario: Вид other
- **WHEN** агент запрашивает разрешение на вызов с `kind: other` без содержимого diff и терминала
- **THEN** уровень риска одобрения — `unknown`, CLI показывает `unknown risk` (`approval_prompt_test.dart`, «an unknown risk is shown as "unknown risk"»)

#### Scenario: Вид не передан
- **WHEN** `tool_call` пришёл без `kind`
- **THEN** уровень риска — `unknown`, а не `readOnly` (`codelab_client_acp_test.dart`, группа «unknown approval risk»)

### Requirement: Порт хранилища секретов профилей
Kit SHALL объявлять порт `ProfileSecrets` (`codelab_client_core/lib/src/connection/profile_secrets.dart`, чистый Dart) с описанием бэкенда (`id`, `writable`, `unavailableReason`), `names()`, `isSet(name)`, `store(name, SecretText)`, `delete(name)` и `read(name)` (design.md, D13). Результаты `store` и `delete` SHALL быть типизированными (`Stored`, `Exists`, `ReadOnly`, `Failed`; `Deleted`, `NotSet`, `ReadOnly`, `Failed`) и НЕ SHALL содержать значения. Реализацию SHALL давать composition root хоста. Kit НЕ SHALL зависеть от `codelab_setup` и пакетов агента.

`SecretText` SHALL оборачивать значение нового токена в памяти: `toString()` и JSON-представление — `***`, значение доступно только через `reveal()`.

Функция kit `selectableProfileTokenSecrets(names)` SHALL отбирать из имён хранилища только те, что начинаются с `codelab/profiles/` и дают `SecretTokenRef` при разборе `secret:<имя>`, по алфавиту и без повторов (удобно для списка выбора). Ключи провайдеров (`codelab/<id>`) и секреты MCP (`codelab/mcp/…`) она НЕ SHALL возвращать (design.md change `add-provider-setup-ui`, D14). Ссылку `secret:<имя>` на другой допустимый секрет, вписанную в `profiles.json` вручную, фильтр не затрагивает: её по-прежнему читает `ProfileSecretSource`.

#### Scenario: Фильтр имён для «Use stored secret»
- **WHEN** `selectableProfileTokenSecrets` получает `codelab/anthropic`, `codelab/mcp/github/authorization`, `codelab/profiles/devbox/token`, `codelab/profiles/Bad Name` и `codelab/profiles/ci/token`
- **THEN** результат — `codelab/profiles/ci/token` и `codelab/profiles/devbox/token` в этом порядке; повторное имя во входе даёт одну строку

#### Scenario: SecretText не печатает значение
- **WHEN** `SecretText('sk-test-leak-0123456789')` попадает в `toString()` черновика профиля, в `jsonEncode` и в текст исключения
- **THEN** ни один результат не содержит `sk-test-leak-0123456789`

### Requirement: Запись профиля с новым токеном
`ProfileCommitter` (kit) SHALL сохранять WebSocket-профиль с вариантом «Store a new token» в порядке «секрет → профиль» (SETUP-19; design.md, D13):
1. перечитать id профилей; занятый id — проблема черновика `idTaken` без записи;
2. `ProfileSecrets.store('codelab/profiles/<id>/token', value)`; `Exists` — проблема черновика `tokenSecretExists` без записи профиля и без отката. `Exists` SHALL возвращаться и тогда, когда имя появилось в хранилище между проверкой и записью (хранилище сообщило «обновлено»): такой секрет не создан этой операцией. `ReadOnly` и `Failed` — `ProfileSaveFailed` без записи профиля;
3. ещё раз перечитать id — после записи секрета; занятый id — проблема `idTaken` и удаление секрета, созданного на шаге 2;
4. `ProfileStore.save` профиля с `tokenRef: secret:codelab/profiles/<id>/token`;
5. если шаг 4 не удался, секрет, созданный на шаге 2, SHALL удаляться.

Для «Use stored secret» SHALL выполняться только шаги 1, 3 и 4 с `tokenRef: secret:<выбранное имя>`. `ProfileSaveFailed` и `RemoveFailed` SHALL нести `errorType` — имя типа исключения без его текста.

`ProfileCommitter.remove(id, {deleteOwnSecret})` SHALL сначала удалять профиль. Только после успеха и только если профиль ссылается на `secret:codelab/profiles/<id>/token`, и ни один другой профиль файла не ссылается на то же имя, он SHALL удалять этот секрет. Секрет, выбранный «Use stored secret» (не собственный), НЕ SHALL удаляться никогда. Ошибка удаления секрета НЕ SHALL восстанавливать профиль.

#### Scenario: Секрет до профиля и откат
- **WHEN** `ProfileCommitter` сохраняет профиль `devbox` с новым токеном, а `ProfileStore.save` бросает исключение
- **THEN** `ProfileSecrets.store` вызван до `save`, после ошибки вызван `delete('codelab/profiles/devbox/token')`, результат — `ProfileSaveFailed`, `profiles.json` не изменён

#### Scenario: Id занят во время записи секрета
- **WHEN** `ProfileCommitter` записал секрет `codelab/profiles/devbox/token`, а к повторной проверке id профиль `devbox` уже создан другим процессом
- **THEN** результат — проблема `idTaken`, секрет удалён, профиль другого процесса не изменён

#### Scenario: Имя секрета появилось между проверкой и записью
- **WHEN** хранилище на `store('codelab/profiles/devbox/token', …)` сообщает, что имя уже было и значение обновлено
- **THEN** результат — проблема `tokenSecretExists`, `ProfileStore.save` не вызывался, `delete` не вызывался

#### Scenario: Тип ошибки без текста
- **WHEN** `ProfileStore.save` бросает исключение, чей `toString()` содержит `sk-test-leak-0123456789`
- **THEN** `ProfileSaveFailed.errorType` — имя типа исключения, ни один результат не содержит маркера

#### Scenario: Существующий секрет не перезаписывается
- **WHEN** в хранилище уже есть `codelab/profiles/devbox/token`, и `ProfileCommitter` сохраняет профиль `devbox` с новым токеном
- **THEN** результат — проблема `tokenSecretExists`, значение секрета не изменено, `ProfileStore.save` не вызывался

#### Scenario: Удаление профиля с собственным секретом
- **WHEN** профиль `devbox` с `tokenRef: secret:codelab/profiles/devbox/token` удаляется с `deleteOwnSecret: true`, а профиль `ci` ссылается на `secret:codelab/ws-ci`
- **THEN** профиль удалён, затем удалён секрет `codelab/profiles/devbox/token`; удаление `ci` с `deleteOwnSecret: true` удаляет профиль и не трогает `codelab/ws-ci`

#### Scenario: Общий секрет не удаляется
- **WHEN** профили `a` и `b` (последний отредактирован вручную) оба ссылаются на `secret:codelab/profiles/a/token`, и `a` удаляется с `deleteOwnSecret: true`
- **THEN** профиль `a` удалён, секрет остаётся

### Requirement: Отказ рукопожатия из-за токена
Kit SHALL определять отказ WebSocket-агента из-за токена одной web-безопасной функцией (`codelab_client_core/lib/src/connection/token_rejection.dart`; design.md, D25):
- `tokenRejectionStatus(error)` SHALL возвращать 401 или 403, найденные по цепочке `cause` ошибки (`AcpClientApplicationException` → `AcpTransportException` → `AcpWebSocketHandshakeRejected`) на ограниченную глубину, и `null` для любого другого статуса и ошибки. Текст ошибок НЕ SHALL разбираться;
- `describeTokenRejection(error, {tokenSent})` SHALL возвращать `the agent rejected the token (HTTP <код>)` при `tokenSent` и `the agent requires a token (HTTP <код>)` без него, а для прочих ошибок — `null`;
- `profileTokenSent(profile, SecretSource?)` SHALL отвечать, был ли токен отправлен, не читая значения: для `ProfileSecretSource` с `secret:` — через `isSet` порта, для `env:` — по наличию непустой переменной;
- `describeConnectFailureByToken(error, profile, SecretSource?)` SHALL сначала вычислять `tokenRejectionStatus(error)` и только при 401 или 403 обращаться к `profileTokenSent`; для прочих ошибок источник секретов НЕ SHALL вызываться, а результат — `null`. Результат — строчный текст `describeTokenRejection` без точки; хосты оформляют его сами.

`tokenRejectionStatus` SHALL оставаться единственным местом, где цепочка `cause` читается ради 401/403 (design.md change `remove-test-connection`, D2).

#### Scenario: Статус по цепочке причин
- **WHEN** `tokenRejectionStatus` получает `AcpClientApplicationException`, чья причина — `AcpTransportException` с причиной `AcpWebSocketHandshakeRejected(401)`; затем такую же цепочку с `500`; затем `SocketException`
- **THEN** результаты — `401`, `null`, `null`

#### Scenario: Текст по отправленному токену
- **WHEN** `describeTokenRejection` получает отказ `403` с `tokenSent: true`, затем с `tokenSent: false`, затем ошибку без статуса
- **THEN** результаты — `the agent rejected the token (HTTP 403)`, `the agent requires a token (HTTP 403)` и `null`

#### Scenario: При прочей ошибке источник не вызывается
- **WHEN** `describeConnectFailureByToken` получает `SocketException` (или отказ `500`) для WebSocket-профиля с `secret:codelab/profiles/a/token` и источником-шпионом
- **THEN** результат `null`, ни `isSet`, ни `read` источника не вызывались; при отказе `401` вызван только `isSet`, `read` — нет

#### Scenario: Токен отправлен или нет
- **WHEN** `profileTokenSent` проверяет WebSocket-профили с `env:SET` (переменная непуста), `env:EMPTY`, `secret:<имя без значения>`, без токена и stdio-профиль
- **THEN** результаты — `true`, `false`, `false`, `false`, `false`; значение секрета не читалось

### Requirement: Агент по требованию хоста
Для удалённой цели `directory` и `agentDirectory` SHALL обозначать только логическую папку агента по D3. Перед переиспользованием попытки или соединения обязательна проверка «Граница удалённого назначения», в том числе в состояниях Connected и Connecting.

Kit SHALL предоставлять операцию `ClientWorkspace.ensureAgent(directory, {profile})` и поле `WorkspaceState.agentDirectory` — корень процесса текущего соединения (design.md change `require-project-folder`, D11, D15, D16):

- **Профиль.** Берётся `profile`, иначе профиль текущего или последнего соединения. Без профиля — `ClientWorkspaceException`, без обращения к резолверам.
- **Работающий агент.** При `Connected` операция SHALL завершаться без запросов к агенту и резолверам, какую бы папку ни передали.
- **Single-flight.** Если идёт попытка (`Connecting`, `Reconnecting`), операция SHALL возвращать её результат и НЕ SHALL открывать второй транспорт. Явный `connect` или `reconnect` во время попытки `ensureAgent` SHALL вытеснять её по общим правилам вытеснения: `Future` `ensureAgent` завершается без ошибки, итог читается из состояния (design.md change `require-project-folder`, Q25 (a)).
- **Новая попытка.** Иначе kit SHALL открывать соединение с корнем процесса `directory` по правилам `connect` (вытеснение, `Connecting`, `ConnectionFailed`). `agentDirectory` SHALL становиться `directory`. `projectDirectory` (выбранный проект и снимок) НЕ SHALL меняться.
- **Совместимость.** `connect(profile, projectDirectory:)` SHALL по-прежнему задавать и `projectDirectory`, и `agentDirectory`. `reconnect(projectDirectory:)` SHALL задавать обе папки. `reconnect(agentDirectory:)` SHALL задавать только `agentDirectory` и НЕ SHALL менять `projectDirectory`; без обоих параметров корнем SHALL оставаться прежний `agentDirectory`, а без него — `projectDirectory`. Резолвер SHALL получать `agentDirectory` в параметре `projectDirectory` метода `TransportResolver.open`. Поведение хостов, которые вызывают только `connect` и `reconnect()` (CLI), не меняется.
- **Список при смене проекта.** `selectProject(path)` при `Connected` SHALL сбрасывать список и курсор и запрашивать первую страницу `session/list` для `path`, если агент объявил `sessionCapabilities.list`. Ответ, пришедший после следующей смены проекта или подключения, НЕ SHALL менять список и курсор. Без `projectDirectory` kit НЕ SHALL запрашивать `session/list` после подключения: запрос без `cwd` вернул бы сессии всех папок.
- **Новая сессия без активации.** `newSession(cwd:, activate: false)` SHALL создавать сессию, добавлять её в список и снимок и НЕ SHALL менять `activeSessionId`. По умолчанию `activate` истинно, как сейчас.

#### Scenario: Работающий агент не трогается
- **WHEN** агент подключён с корнем процесса `/work/a`, и вызывается `ensureAgent('/work/b')`
- **THEN** резолвер не вызывается, запросов к агенту нет, `agentDirectory` — `/work/a`

#### Scenario: Первый старт
- **WHEN** соединения нет, выбран проект `/work/app`, и вызывается `ensureAgent('/work/app')`
- **THEN** резолвер открывает транспорт с папкой `/work/app`, после подключения `agentDirectory` — `/work/app`, `projectDirectory` прежний, запрошен `session/list` для `/work/app`

#### Scenario: Повторный вызов во время попытки
- **WHEN** `ensureAgent('/work/a')` ждёт открытия транспорта, и вызывается `ensureAgent('/work/b')`
- **THEN** резолвер вызван один раз, с `/work/a`; оба вызова завершаются после одного подключения

#### Scenario: Смена проекта перезапрашивает список
- **WHEN** агент подключён, `session/list` для `/work/a` ещё не ответил, и хост вызывает `selectProject('/work/b')`
- **THEN** отправлен `session/list` с `cwd` `/work/b`; поздний ответ для `/work/a` список не меняет

#### Scenario: Перезапуск вытесняет зависший старт
- **WHEN** `ensureAgent('/work/a')` ждёт открытия транспорта, и хост вызывает `reconnect(agentDirectory: '/work/a')`
- **THEN** транспорт первой попытки закрыт, `Future` `ensureAgent` завершается без ошибки, промежуточного `ConnectionFailed` нет, а состояние соединения задаёт попытка `reconnect`

#### Scenario: Перезапуск с корнем сессии не меняет проект
- **WHEN** выбран проект `/work/a`, агент подключён, и хост вызывает `reconnect(agentDirectory: '/work/b')`
- **THEN** резолвер открывает транспорт с папкой `/work/b`, `agentDirectory` — `/work/b`, `projectDirectory` — `/work/a`, а `session/list` после подключения отправлен с `cwd` `/work/a`

#### Scenario: Старт без проекта не запрашивает список
- **WHEN** проект не выбран, открыта `detached`-сессия с `cwd` `/work/b`, и хост вызывает `ensureAgent('/work/b')`
- **THEN** после подключения `session/list` не отправлен

#### Scenario: Сессия без активации
- **WHEN** активна сессия `s1`, и хост вызывает `newSession(cwd: '/work/a', activate: false)`
- **THEN** `session/new` отправлен, новая сессия есть в `WorkspaceState.sessions`, а `activeSessionId` — `s1`

#### Scenario: CLI-путь не меняется
- **WHEN** хост вызывает `connect(profile, projectDirectory: '/work/app')` и создаёт сессии без `cwd`
- **THEN** `agentDirectory` и `projectDirectory` — `/work/app`, сессии создаются с `cwd` `/work/app`, а `reconnect()` загружает их все

### Requirement: Метаданные пунктов плана
`PlanEntryView` SHALL получать из `_meta.codelab.task` entry `plan` необязательные поля `taskId` (строка), `owner` (строка) и `blockedBy` (список строк) (design.md change `add-subagents-and-tasks`, D15). Отсутствие `_meta`, неверный тип поля или неизвестные ключи SHALL давать `null` (или пустой список) для этого поля без отказа обработки обновления. Каждое обновление `plan` по-прежнему SHALL заменять план целиком (требование «Публикация представлений сессии»).

`SessionView` SHALL давать представлению для каждого пункта:
- список незавершённых блокеров — id из `blockedBy`, чьи пункты в текущем плане не `completed`;
- метку владельца-субагента — `type` из известного kit сведения о субагенте с этим id (`ToolCallView.subagentCall` вызовов `agent` сессии; с итерации 3 — и `SubagentRequester` запросов одобрения), иначе сам id; для `owner: main` и без `owner` метки нет (design.md, D36 Т13, D42 Т9).

#### Scenario: План с метаданными
- **WHEN** агент присылает `plan`, где у второй entry `_meta.codelab.task: {"id": "2", "owner": "sub_a1", "blockedBy": ["1"]}`, а первая entry `pending`
- **THEN** `PlanEntryView` второго пункта имеет `taskId: "2"`, `owner: "sub_a1"`, незавершённый блокер `1`

#### Scenario: План стороннего агента
- **WHEN** агент присылает `plan` без `_meta` (фикстура `acp/prompt-update-plan`, роль `client`)
- **THEN** `SessionView.plan` содержит пункты с `taskId == null`, показ прежний

#### Scenario: Неверная форма метаданных
- **WHEN** у entry `_meta.codelab.task` — `{"id": 5, "blockedBy": "1"}`
- **THEN** обновление применяется, `taskId` и `blockedBy` пустые, ошибки нет

### Requirement: Запрос одобрения от субагента
`PendingApprovalView` и `ToolCallView` вызова, объявленного только запросом `session/request_permission`, SHALL получать поле `subagent` (`SubagentRequester`: `id`, `type`, `description`, `depth`, `parentToolCallId`) из `toolCall._meta.codelab.subagent` запроса (design.md, D15). Поле нужно, чтобы показать, кто спрашивает.

Смысл `_meta.codelab.subagent` SHALL определяться видом кадра (design.md, D43, п. 1): в `toolCall` запроса разрешения — спрашивающий потомок, в `tool_call` и `tool_call_update` — запущенный вызовом `agent` субагент. `SubagentRequester` SHALL браться только из запроса разрешения и храниться отдельно от данных вызова `agent`; запрос НЕ SHALL делать вызов вызовом `agent` (`ToolCallView.subagentCall`) и НЕ SHALL менять его `subagentSummary`. Нет или неверная форма → `null`, запрос показывается как обычный. `toolCallId` с `/` SHALL оставаться непрозрачной строкой: kit его не разбирает.

`SubagentRequester` SHALL давать `pathTypes` — типы цепочки от ребёнка корня до спрашивающего (D27): первый — тип вызова `agent` с id `parentToolCallId`: `subagentCall.type`, если его нет — `rawInput.type`, иначе `…` (D43, п. 4), последний — `type` спрашивающего, промежуточные — `type` вызовов `agent`, найденных подъёмом по `parentToolCallId` в дереве вызовов (этап 2); звено, которое kit не знает (нет дерева), — `…`. Длина пути равна `depth`. Kit SHALL давать строку пути `review › explore` для представлений.

Ответ на такой запрос SHALL идти тем же `SessionHandle.respond` и только в этот запрос (PERM-4). Сведения о субагенте SHALL оставаться у записи вызова после решения.

Вызов потомка, объявленный только запросом с `SubagentRequester`, НЕ SHALL давать отдельного элемента транскрипта, пока в ходе есть строка вызова `agent` с id `subagent.parentToolCallId` (D43, п. 2): ожидающее одобрение и после решения его исход SHALL быть доступны представлению у этой строки. Если такой строки в ходе нет, вызов SHALL показываться прежним элементом вызова, объявленного только запросом, в конце хода.

Строка вызова `agent` (`kind: think`) SHALL показывать в `ToolRowView`:
- заголовок агента как деталь;
- последнюю строку прогресса из `content`, пока вызов идёт;
- текст отчёта как текстовый вывод после завершения.

#### Scenario: Запрос ребёнка
- **WHEN** агент присылает `session/request_permission` с `toolCall.toolCallId: "call_3/call_1"` и `_meta.codelab.subagent: {"id": "sub_a1", "type": "review", "description": "Check the diff", "depth": 1, "path": [], "parentToolCallId": "call_3"}`
- **THEN** `PendingApprovalView.subagent` — `review`, `Check the diff`, глубина 1, `parentToolCallId: "call_3"`, путь `review`; ответ уходит с id этого запроса

#### Scenario: Путь внука без дерева
- **WHEN** клиент без `subagentToolCalls` получает запрос внука `explore` (`depth: 2`, `parentToolCallId` — вызов `agent` корня с `rawInput.type: "review"`)
- **THEN** путь — `review › explore`; при `depth: 3` без дерева — `review › … › explore`

#### Scenario: Запрос ребёнка не делает вызов вызовом agent
- **WHEN** агент присылает запрос ребёнка `review` к `call_1/call_1` с `_meta.codelab.subagent` `{id, type, description, depth: 1, path: [], parentToolCallId: "call_1"}`, строка `call_1` — вызов `agent` с `subagentCall` `sub_a1`
- **THEN** у записи `call_1/call_1` `subagentCall == null` и `subagentSummary == null`, `subagent` — `review`; отдельного элемента транскрипта для `call_1/call_1` нет, одобрение доступно у строки `call_1`; после решения — его исход там же

#### Scenario: Запрос ребёнка без строки корня
- **WHEN** приходит запрос ребёнка с `parentToolCallId: "call_9"`, а строки `call_9` в ходе нет
- **THEN** вызов показывается элементом вызова, объявленного только запросом, в конце хода, с `subagent` и путём

#### Scenario: Тип звена по умолчанию
- **WHEN** у вызова `agent` корня `rawInput` без `type`, а `subagentCall.type` — `general`; приходит запрос внука `explore` (`depth: 2`)
- **THEN** путь — `general › explore`

#### Scenario: Запрос без сведений о субагенте
- **WHEN** запрос несёт `toolCallId` с `/`, но без `_meta.codelab.subagent`
- **THEN** `subagent == null`, запрос показывается и решается как обычный

### Requirement: Дерево вызовов потомков
`ToolCallView` SHALL получать необязательное `parentToolCallId` из `_meta.codelab.parentToolCallId` кадров `tool_call` и `tool_call_update` (этап 2; design.md change `add-subagents-and-tasks`, D21). `SessionView` SHALL давать представлению дерево: вызовы с `parentToolCallId` — дети вызова с этим id в том же ходе, в порядке прихода; вызов, чей родитель неизвестен, SHALL показываться на верхнем уровне, а не теряться. Неверная форма поля → `null`.

Ожидающее одобрение вызова потомка SHALL оставаться привязанным к его `toolCallId` (PERM-4); путь от корня до такого вызова SHALL быть доступен представлению, чтобы раскрыть его. Повтор кадров реплея и живого хода SHALL не дублировать детей (идемпотентность по `toolCallId`, `AGENTS.md` §9).

При дереве вызов потомка объявлен своим `tool_call`, и правило «без отдельного элемента» требования «Запрос одобрения от субагента» к нему не применяется: вызов остаётся вложенной строкой. Его ожидающее одобрение и исход SHALL при этом быть доступны и у строки вызова `agent` корневого уровня (`subagent.parentToolCallId`, как без дерева — D27 п. 4, D43 п. 2), и у вложенной строки. Решение представление принимает в блоке под строкой корня; вложенная строка показывает ожидание и исход (design.md, D47 Т9).

#### Scenario: Запрос в дереве
- **WHEN** при дереве внук просит `exec` для вызова `call_1/call_2/call_1`, объявленного `tool_call` с `parentToolCallId: "call_1/call_2"`, а запрос несёт `subagent.parentToolCallId: "call_1"`
- **THEN** ожидающее одобрение доступно у строки `call_1` (как без дерева) и у вложенной строки `call_1/call_2/call_1`, отдельного элемента верхнего уровня нет; путь — типы `subagentCall` вызовов `call_1` и `call_1/call_2` без `…`; после ответа исход виден там же, а ответ уходит один раз в этот запрос

#### Scenario: Вложенность по parentToolCallId
- **WHEN** агент присылает `tool_call` `call_1` (`agent`), затем `call_1/call_1` и `call_1/call_2/call_1` с `parentToolCallId` `call_1` и `call_1/call_2`, причём `call_1/call_2` пришёл раньше своего ребёнка
- **THEN** дерево: `call_1` → [`call_1/call_1`, `call_1/call_2` → [`call_1/call_2/call_1`]]

#### Scenario: Неизвестный родитель
- **WHEN** приходит `tool_call` с `parentToolCallId: "call_9"`, которого в ходе нет
- **THEN** вызов показывается на верхнем уровне, ошибки нет

#### Scenario: Реплей без дублей
- **WHEN** сессия с деревом вызовов загружается дважды подряд в один `ClientWorkspace`
- **THEN** у каждого вызова `agent` ровно столько детей, сколько в журнале

### Requirement: Итог и хвост субагента
Вызов SHALL считаться вызовом `agent` с первого кадра, если его `tool_call` несёт `_meta.codelab.subagent` (`ToolCallView.subagentCall`: `type` и необязательный `id`; D28). Без `id` приходит реплей отклонённого вызова: у него нет записи `subagent` (design.md, D36, Т15). Отсутствие поля, `type` не строкой, неверная форма или неизвестные ключи SHALL давать `null` без отказа; такой вызов (сторонний агент) — обычный вызов `think`.

`ToolCallView` вызова `agent` SHALL получать `subagentSummary` (`toolCalls`, `inputTokens`, `outputTokens`, `duration`) из `_meta.codelab.subagent.summary` финального обновления (design.md change `add-subagents-and-tasks`, D24). Отсутствие, неверная форма или неизвестные ключи SHALL давать `null` или игнорироваться без отказа обработки. Kit SHALL давать готовую строку итога `N tool calls · N.Nk tokens · <время>` и её сокращённый вид для свёрнутой строки `N tool calls · N.Nk · <время>` (D27) (токены — `input + output`, `k` с одним знаком; время — `48s`, `2m 05s`, `1h 02m`).

Для работающего вызова `agent` с потомками в дереве (acp-client-kit «Дерево вызовов потомков») `SessionView` SHALL давать «хвост» (D25): три последних вызова его поддерева по порядку прихода их `tool_call`, в этом порядке, и `moreCount` — число остальных вызовов поддерева. Вызовами поддерева SHALL считаться все вызовы потомков, включая вложенные вызовы `agent` и операции со списком задач, — как в `summary.toolCalls` (D24), поэтому счётчик работающего вызова не прыгает при завершении (design.md, D47 Т9). Токенов в хвосте нет: kit НЕ SHALL разбирать строку прогресса; токены даёт только `subagentSummary` завершённого вызова (D24, D25, Q15). Без вызовов потомков хвост пуст, и представление показывает строку прогресса.

#### Scenario: Вызов agent с первого кадра
- **WHEN** приходит `tool_call` с `kind: think` и `_meta.codelab.subagent: {"id": "sub_a1", "type": "explore", "x": 1}`, потомков и запросов ещё нет
- **THEN** `subagentCall` — `sub_a1`, `explore`; неизвестный ключ проигнорирован; тот же кадр без `_meta` даёт `subagentCall == null`

#### Scenario: Итог в представлении
- **WHEN** финальный `tool_call_update` вызова `agent` несёт `summary` `{"toolCalls": 4, "tokens": {"input": 15200, "output": 3000}, "durationMs": 48000, "future": 1}`
- **THEN** строка итога — `4 tool calls · 18.2k tokens · 48s`, неизвестный ключ проигнорирован

#### Scenario: Сторонний агент без итога
- **WHEN** вызов `agent` завершается без `_meta.codelab.subagent.summary`
- **THEN** `subagentSummary == null`, строки итога нет

#### Scenario: Хвост из пяти вызовов
- **WHEN** у работающего вызова `agent` пять вызовов потомков
- **THEN** хвост — три последних, `moreCount` — 2, токенов у хвоста нет, даже если строка прогресса их содержит

### Requirement: Операции со списком задач в ленте
Kit SHALL распознавать вызов операции со списком задач только по ключу `plan._meta.codelab.taskChange` (design.md, D35), без разбора текста, заголовка и порядка кадров: вызов любого уровня дерева вызовов (у потомка `toolCallId` — цепочка) вида `think`, без `_meta.codelab.subagent`, завершившийся `completed`, на который ссылается `taskChange.toolCallId` хотя бы одного `plan`. Такой вызов SHALL становиться в транскрипте элементом `TaskOpsItem` с изменением из ключей: добавленные id (`op: create`), удалённые (`op: delete` и `deleted`), ставшие `completed` (`op: update`, пункт `completed` в этом `plan` и не `completed` в предыдущем плане сессии) и прочие изменённые id (`changed`). Подряд идущие `TaskOpsItem` без других элементов транскрипта между ними SHALL сливаться в один (изменения объединяются) только среди соседей одного родителя: операция потомка становится вложенным элементом строки своего `agent` и не сливается с операциями корня или другого потомка (design.md, D48 п. 3; решение пользователя 2026-11-15, Q35 (а)). В счётчике и хвосте поддерева операция остаётся вызовом (требование «Итог и хвост субагента»).

`plan` без `taskChange` (сторонний или старый агент, реплей) и `taskChange` без `toolCallId` (`restore`, `assign`) SHALL только обновлять план сессии; вызовы при этом остаются обычными `ToolCallView`. Запасного распознавания по сравнению планов или по статусу вызова в момент прихода `plan` НЕ SHALL быть. Неизвестные ключи и значения `taskChange` SHALL игнорироваться; ключ неверной формы — как отсутствующий.

Kit SHALL давать текст элемента: «Task #3 added to the plan» / «Tasks #1–#4 added to the plan» (подряд идущие id — диапазоном, иначе списком `#1, #3`), «Task #2 done», «Task #2 removed», «Task #2 updated»; части объединяются через `; `.

Вызов `failed` и вызов, на который не ссылается ни один `taskChange` (чтение `task_list`, `task_get`; план стороннего агента), SHALL оставаться обычным `ToolCallView`.

После `session/load` прошлые вызовы `task_*` приходят реплеем завершёнными `tool_call`, а план — одним `plan` после истории без `taskChange` (agent-acp-server «Реплей плана без taskChange»). Поэтому в реплее они SHALL показываться обычными строками вызовов, а не `TaskOpsItem`: это ожидаемо, текущий список виден по `plan` в хвосте.

#### Scenario: Слияние созданий
- **WHEN** четыре вызова `think` подряд, на каждый ссылается `plan` с `taskChange` `{op: create, toolCallId: <id вызова>, changed: [<новый id>]}` (`#1`…`#4`), все `completed`
- **THEN** транскрипт содержит один `TaskOpsItem` с текстом «Tasks #1–#4 added to the plan»

#### Scenario: Операции ребёнка в дереве
- **WHEN** при дереве ребёнок вызова `call_1` делает два успешных `task_update` `call_1/call_2` и `call_1/call_3` подряд, на каждый ссылается `plan` с `taskChange.toolCallId`, а корень между ними — свой `task_update` `call_4`
- **THEN** под `call_1` — один вложенный `TaskOpsItem` с обоими изменениями; операция корня — отдельный `TaskOpsItem` верхнего уровня, слияния между уровнями нет

#### Scenario: Отклонённая операция
- **WHEN** вызов `think` завершился `failed`, ни один `plan` на него не ссылается
- **THEN** вызов — обычный `ToolCallView` со статусом `failed`

#### Scenario: Параллельный пакет с чтением между операциями
- **WHEN** ответ модели — пакет `[task_create, read, task_create]` с id `c1`, `r1`, `c2`; `plan` с `taskChange {op: create, toolCallId: "c2", changed: ["2"]}` приходит раньше `plan` для `c1` (`changed: ["1"]`); все три вызова `completed`
- **THEN** транскрипт — `TaskOpsItem` «Task #1 added to the plan», строка `read`, `TaskOpsItem` «Task #2 added to the plan»: каждый `plan` отнесён к своему вызову по ключу независимо от порядка кадров, `read` разделяет элементы, слияния нет

#### Scenario: task_list в пакете не операция
- **WHEN** пакет `[task_create, task_list]`; `plan` с `taskChange.toolCallId` вызова `task_create` приходит, пока оба вызова `in_progress`
- **THEN** `task_create` — `TaskOpsItem` «Task #1 added to the plan», `task_list` — обычный `ToolCallView`

#### Scenario: plan без taskChange
- **WHEN** агент CodeLab старой версии присылает вызов `think` и во время него `plan` с `_meta.codelab.task`, но без `taskChange`
- **THEN** план сессии обновлён, вызов — обычный `ToolCallView`, `TaskOpsItem` нет

#### Scenario: restore без toolCallId
- **WHEN** во время хода приходит `plan` с `taskChange {op: restore, actor: main}` без `toolCallId`, пока вызов `think` в `in_progress`
- **THEN** план сессии заменён, вызов после `completed` — обычный `ToolCallView`

#### Scenario: Реплей прошлых операций
- **WHEN** `session/load` проигрывает три завершённых вызова `task_create`, затем один `plan` со списком `#1`–`#3` без `taskChange`
- **THEN** три вызова — обычные строки `ToolCallView`, `TaskOpsItem` нет; план сессии — `#1`–`#3`

#### Scenario: Сторонний агент
- **WHEN** агент без `_meta.codelab.task` присылает вызов `think` и `plan` во время него
- **THEN** вызов — обычный `ToolCallView`, план показывается как прежде

### Requirement: Список субагентов сессии
`SessionView.subagents` SHALL давать список субагентов сессии для панели Agents v1 (решение пользователя 2026-11-12, Q13; design.md change `add-subagents-and-tasks`, D33): по одной строке `SubagentRowView` на каждый вызов сессии с `ToolCallView.subagentCall` (требование «Итог и хвост субагента»), за все ходы, включая вызовы потомков из дерева (требование «Дерево вызовов потомков») и вызовы, проигранные `session/load`. Порядок — обход в глубину в порядке прихода: строки потомков стоят под строкой своего родительского вызова `agent`. Вызов без `subagentCall` (сторонний агент) строки НЕ SHALL давать.

Строка SHALL содержать:
- `toolCallId` вызова на проводе (ключ строки), id и `type` субагента, заголовок — `rawInput.description`, а без него — `title` вызова как есть;
- состояние `running`, `awaitingApproval`, `completed`, `failed` или `cancelled`: терминальные — по статусу вызова `agent`, как у его строки в ленте, кроме позднего неитогового кадра (до follow-up F.1, ниже); `awaitingApproval` — если есть ожидающее одобрение этой строки (ниже); иначе `running`;
- время: у терминальной строки — `duration` из `subagentSummary`; у работающей — `startedAt`, момент, когда kit впервые увидел `tool_call` вызова, по часам, внедрённым в `ClientWorkspace` (повтор кадра его не сдвигает); у терминальной строки без `subagentSummary` времени нет. Kit SHALL давать формат длительности тот же, что у строки итога (`48s`, `2m 05s`, `1h 02m`);
- число вызовов инструментов: у терминальной строки — `subagentSummary.toolCalls`, у работающей — число вызовов её поддерева в дереве; токены `input + output` — только из `subagentSummary`;
- последнее действие: у работающей строки — `title` последнего пришедшего вызова её поддерева, у `failed` — `_meta.codelab.subagent.failure`; иначе нет;
- глубину: 1 для вызова без `parentToolCallId` или с неизвестным родителем, иначе глубина строки-родителя плюс 1;
- id пунктов плана, у которых `PlanEntryView.owner` — id этого субагента, и id из `rawInput.task`;
- `approvalId` ожидающего одобрения, у которого `PendingApprovalView.subagent.id` — id этого субагента; если строки с таким id нет, одобрение SHALL относиться к строке корневого уровня с `toolCallId`, равным `subagent.parentToolCallId`. Кроме того, строка SHALL получать `awaitingApproval` и `approvalId` ожидающего одобрения, чей `toolCallId` равен её собственному `toolCallId`: запуск самой строки ждёт решения (design.md, D50 п. 3). Отметка спрашивающего при этом остаётся; при нескольких одобрениях строки `approvalId` — самого раннего. Счётчик `awaitingApproval` считает строки, а не одобрения.

`SessionView` SHALL давать счётчики строк по состояниям.

Kit НЕ SHALL разбирать `title`, строку прогресса и текст отчёта: состояния `queued` и `waiting`, шаги и токены работающего субагента в строке НЕ SHALL появляться (D33). Отсутствие или неверная форма любого источника SHALL давать пустое поле, а не отказ обработки обновления.

Список SHALL быть функцией транскрипта, ожидающих одобрений и плана сессии: повтор кадров, реплей и повторная загрузка сессии SHALL давать тот же список без дублей (идемпотентность по `toolCallId`, `AGENTS.md` §9). Кадр вызова `agent`, пришедший после его терминального статуса, НЕ SHALL возвращать строку в `running` (поздние события): kit SHALL помнить последний итоговый статус вызова, а смена одного итога другим (итоговый `completed` после `cancelled`) SHALL следовать ленте. До follow-up F.1, который делает итог окончательным для всех вызовов, это правило действует только для строки списка, а `ToolCallView.status` и лента не меняются (design.md, D50 п. 1).

#### Scenario: Строки ребёнка и внука
- **WHEN** клиент с `subagentToolCalls` получает `tool_call` `call_1` (`agent`, `_meta.codelab.subagent: {"id": "sub_a1", "type": "review"}`, `rawInput.description: "Check the diff"`), затем `call_1/call_1` (`read`) и `call_1/call_2` (`agent`, `sub_b2`, `explore`) с `parentToolCallId: "call_1"`, затем `call_1/call_2/call_1` (`ls`) с `parentToolCallId: "call_1/call_2"`
- **THEN** `SessionView.subagents` — две строки: `sub_a1` `review` «Check the diff» глубины 1, `running`, 3 вызова поддерева, последнее действие — `title` вызова `ls`; под ней `sub_b2` `explore` глубины 2, `running`, 1 вызов

#### Scenario: Итог завершённого субагента
- **WHEN** вызов `agent` `sub_a1` завершается `completed` с `summary` `{"toolCalls": 4, "tokens": {"input": 15200, "output": 3000}, "durationMs": 48000}`
- **THEN** строка — `completed`, 4 вызова, 18.2k токенов, 48s, последнего действия нет; счётчик `completed` равен 1

#### Scenario: Отмена и отказ
- **WHEN** один вызов `agent` завершается `failed` с `_meta.codelab.subagent.failure: "budget_exceeded:steps"`, другой — `failed` с `_meta.codelab.outcome: "cancelled"`
- **THEN** первая строка — `failed` с последним действием `budget_exceeded:steps`, вторая — `cancelled`

#### Scenario: Ожидание одобрения потомка
- **WHEN** у работающего `sub_b2` (внук) ожидает ответа `session/request_permission` с `_meta.codelab.subagent.id: "sub_b2"`
- **THEN** строка `sub_b2` — `awaitingApproval` с `approvalId` этого запроса, строка `sub_a1` остаётся `running`; после ответа пользователя строка `sub_b2` снова `running`

#### Scenario: Одобрение без дерева
- **WHEN** клиент без вызовов потомков получает запрос внука `sub_b2` с `parentToolCallId: "call_1"`, а строки `sub_b2` нет
- **THEN** `awaitingApproval` с `approvalId` этого запроса получает строка `call_1`

#### Scenario: Пункты списка у субагента
- **WHEN** план содержит `#2` с `_meta.codelab.task.owner: "sub_a1"`, а `rawInput.task` вызова `sub_a1` — `"2"`
- **THEN** строка `sub_a1` несёт один пункт `2`

#### Scenario: Реплей без дублей в списке
- **WHEN** сессия с двумя вызовами `agent`, у одного из которых вызов `agent` потомка, загружается дважды подряд в один `ClientWorkspace`
- **THEN** `SessionView.subagents` — ровно три строки, все терминальные, со временем и вызовами из `summary`

#### Scenario: Поздний кадр после завершения
- **WHEN** после `tool_call_update` `completed` вызова `agent` приходит ещё один `tool_call_update` того же `toolCallId` со `status: in_progress`
- **THEN** строка остаётся `completed`; `ToolCallView.status` этого вызова следует общему слиянию кадров, как до этого change (до F.1)

#### Scenario: Запуск ждёт одобрения
- **WHEN** ребёнок `sub_a1` запускает внука: приходит `tool_call` `call_1/call_2` (`agent`, `_meta.codelab.subagent: {"id": "sub_b2", "type": "explore"}`, `status: pending`), и `session/request_permission` для `toolCallId` `call_1/call_2` с `_meta.codelab.subagent.id: "sub_a1"` ждёт ответа
- **THEN** строки `sub_a1` и `sub_b2` — `awaitingApproval` с `approvalId` этого запроса, счётчик `awaitingApproval` равен 2; после ответа обе строки — `running`

#### Scenario: Время работающего субагента
- **WHEN** часы `ClientWorkspace` показывают `10:00:00`, когда приходит `tool_call` вызова `agent`, и `10:00:30`, когда тот же `tool_call` приходит повторно
- **THEN** `startedAt` строки — `10:00:00`, формат длительности для 41 с — `41s`; после завершения с `summary.durationMs: 48000` время строки — 48s из `summary`

#### Scenario: Сторонний агент без признака
- **WHEN** агент присылает вызов `think` с заголовком «Subagent explore: …» без `_meta.codelab.subagent`
- **THEN** `SessionView.subagents` пуст

### Requirement: Отмена по признаку агента
Запись вызова SHALL хранить признак агента `_meta.codelab.outcome` из последнего кадра вызова (`tool_call` или `tool_call_update`), где признак был: кадр с признаком заменяет прежнее значение, кадр без признака (в том числе повтор `tool_call` в реплее и поздний неитоговый `pending`/`in_progress`) его не снимает, снимает только кадр с итоговым статусом `completed` (design.md change `add-subagents-and-tasks`, D41, п. 1). `ToolCallView.status` SHALL быть `cancelled`, если статус вызова — `failed`, а сохранённый признак — `"cancelled"`, у вызова любого инструмента, вживую и в реплее `session/load`. Так вызов, отменённый в прошлом ходе, после загрузки сессии показывается так же, как вживую (agent-workbench-ui «Отменяемый ход в workbench»). Другие значения `outcome` (`rejected`, `interrupted`, неизвестные), его отсутствие и неверная форма (не строка) SHALL оставлять `failed`. Статус вызова признак не меняет: он сливается из кадров по общим правилам. Пометка вызова, отменённого самим клиентом (`cancelTurn`), SHALL работать как прежде: признак агента её дополняет, а не заменяет.

#### Scenario: Отменённый субагент после загрузки
- **WHEN** `session/load` проигрывает `tool_call` вызова `agent` со `status: failed` и `_meta.codelab: {"outcome": "cancelled", "subagent": {"id": "sub_a1", "type": "explore", "summary": {"toolCalls": 2, "tokens": {"input": 900, "output": 100}, "durationMs": 4000}}}`
- **THEN** `ToolCallView.status` — `cancelled`, `subagentSummary` разобран; строка панели Agents этого вызова — `cancelled`

#### Scenario: Отмена не клиентом вживую
- **WHEN** во время хода, который клиент не отменял, приходит `tool_call_update` вызова `exec` со `status: failed` и `_meta.codelab.outcome: "cancelled"`
- **THEN** `ToolCallView.status` — `cancelled`

#### Scenario: Кадр без признака не снимает отмену
- **WHEN** приходит `tool_call_update` вызова `agent` со `status: failed` и `_meta.codelab.outcome: "cancelled"`, затем `tool_call_update` того же вызова со `status: failed` без `_meta.codelab.outcome`
- **THEN** `ToolCallView.status` — `cancelled`

#### Scenario: Итоговый completed снимает признак
- **WHEN** после кадра со `status: failed` и `_meta.codelab.outcome: "cancelled"` приходит кадр того же вызова со `status: completed`
- **THEN** `ToolCallView.status` — `succeeded`, признак `outcome` записи снят

#### Scenario: Другие исходы остаются Failed
- **WHEN** реплей отдаёт два вызова `failed`: один с `_meta.codelab.outcome: "interrupted"`, другой с `"rejected"`, и третий — с `outcome: 5`
- **THEN** у всех трёх `ToolCallView.status` — `failed`, ошибки обработки нет

### Requirement: Usage сессии
`SessionView` SHALL содержать `usage` (`UsageView`) — usage и стоимость последнего хода и сессии и заполнение контекста по уведомлениям `_codelab/session/usage` (design.md change `add-usage-extension`, D2, D6–D9). Разбор формы SHALL жить в одном месте пакета (`UsageDecoder`); остальная модель от формы на проводе не зависит. Kit SHALL NOT суммировать ходы и оценивать окно модели сам: все значения берутся из последнего применённого снимка.

Состояния `UsageView.support`:
- `unknown` — агент не объявил `usage` и снимков не было; клиенты показывают «неизвестно», а не нули (VIEW-6);
- `awaiting` — агент объявил `usage`, снимков ещё нет;
- `reported` — применён хотя бы один снимок.

Свёртка SHALL подчиняться правилам:
- снимок применяется, только если его `seq` больше последнего применённого для этой сессии в текущем поколении соединения; равный или меньший — отбрасывается с записью DEBUG `usage.stale` (`session_id`, `seq`, `last_seq`, `connection_generation`);
- смена поколения соединения (переподключение, перезапуск агента) и `session/load` SHALL сбрасывать `usage` сессии в `awaiting` или `unknown` по объявлению нового соединения; сброс при `session/load` SHALL происходить в начале загрузки, до отправки запроса, а не по ответу: снимок `trigger: "load"`, который агент шлёт после ответа (change `add-usage-ledger`, D8, D10), не стирается, в каком бы порядке kit ни обработал ответ и уведомление;
- снимок для сессии, загрузка которой идёт, но которой ещё нет в рабочем пространстве, SHALL ждать её регистрации: kit хранит последний по `seq` такой снимок и применяет его при регистрации сессии, а при сбое загрузки отбрасывает с записью DEBUG `usage.unknown_session`;
- `trigger` `load` SHALL разбираться как известный повод (`UsageTrigger.load`): снимок без `turnId`, меняет `session` и `context`, `lastTurn` не меняет;
- каждый снимок с `turnId` заменяет `lastTurn` агрегатом `turn` (тот же `turnId` — ход идёт); снимок без `turnId` (`compaction`) `lastTurn` не меняет и меняет только `session` и `context`; новый `turnId` без разобранного `turn` — `lastTurn` пуст;
- деньги SHALL храниться в целых микроединицах (`Money.micros`) с валютой; строка `cost` разбирается без `double`; целая часть — не более 9 цифр (не более `999999999.999999`), чтобы микроединицы оставались точным целым и на web; неверная строка, большее значение или `cost` без `currency` — стоимость отсутствует (цена неизвестна), предупреждение `usage.decode_failed` с `reason: wrong_format` для неверной строки и большего значения;
- `currency` SHALL приниматься только как код ISO 4217 вида `^[A-Z]{3}$`; иная строка — поле неверно: стоимостей снимка нет, как у `cost` без `currency`, предупреждение `usage.decode_failed` с `field: currency`, `reason: wrong_format`; токены и контекст снимка применяются (решение пользователя 2026-11-16 по ревью итерации 3, design.md, D9, D23 Т9 п. 5);
- причины `partial` переводятся в множество известных значений (`noUsage`, `noPrice`, `beforeLoad`); незнакомые строки отбрасываются;
- число ходов агрегата `turns` SHALL сохраняться в `UsageTotals.turns` (design.md change `fix-usage-pane-live-cards`, D2): целое ≥ 0 — значение; иной тип или отрицательное число — `turns` отсутствует (`null`) с предупреждением `usage.decode_failed` (`field: <агрегат>.turns`, `reason: wrong_type`), снимок применяется; без поля — `null`. Kit НЕ SHALL выводить число ходов сам и НЕ SHALL брать его из журнала;
- `context.fraction` SHALL быть `null` без `size` или при `size == 0`; `context.compactionSoon` SHALL быть `true` только при известном `compactAt` и `used ≥ 0.9 × compactAt` (design.md, D11; решение пользователя Q3 (б)) и SHALL считаться без переполнения при больших значениях (D22);
- не разобрались обязательные поля (`sessionId`, `seq`, `trigger`, `session.tokens`) — снимок отбрасывается целиком; необязательное поле неверного типа — поле отсутствует; в обоих случаях — предупреждение `usage.decode_failed` (`session_id`, `field`, `reason`, `connection_generation`; не чаще раза на сессию и поле) без payload, исключения нет;
- снимок для сессии, которой нет в рабочем пространстве, отбрасывается с записью DEBUG `usage.unknown_session` (`session_id`, `connection_generation`).

Публикация `SessionView` с новым `usage` SHALL идти тем же путём, что и другие изменения сессии (одно изменение — одна ревизия).

#### Scenario: Агент без расширения
- **WHEN** агент не объявил `usage` и не прислал `_codelab/session/usage`
- **THEN** `SessionView.usage.support` — `unknown`, `lastTurn`, `session` и `context` — `null`

#### Scenario: Два хода
- **WHEN** агент присылает снимки двух ходов (`turnId` A, затем B) с суммой сессии в каждом
- **THEN** `lastTurn` — итог хода B, `session` — сумма из последнего снимка, `support` — `reported`

#### Scenario: Дубль и опоздание
- **WHEN** приходят снимки с `seq` 3, 5, затем 4 и снова 5
- **THEN** применены только 3 и 5, `lastSeq` — 5

#### Scenario: Деньги без накопления ошибки
- **WHEN** 1 000 снимков подряд несут `session.cost`, растущую на `"0.000001"`
- **THEN** `session.cost.micros` последнего снимка равно значению из его строки точно

#### Scenario: Валюта не ISO 4217
- **WHEN** снимок несёт `session.cost` `"1.2"` и `currency` `"usd"`, `"US$"` или `"\u001b[31m"`
- **THEN** снимок применён с токенами и контекстом, `session.cost` — `null`, записано одно предупреждение `usage.decode_failed` с `field: currency` и `reason: wrong_format`; с `currency` `"EUR"` — `session.cost.micros` `1200000` и `currency` `EUR`

#### Scenario: Неверный тип поля
- **WHEN** снимок содержит `context: {"used": "many", "size": 200000}`
- **THEN** снимок применён без `context`, записано одно предупреждение `usage.decode_failed`, исключения нет

#### Scenario: Скорое сжатие
- **WHEN** снимок несёт `context: {"used": 168000, "size": 200000, "compactAt": 183616}`, затем `context: {"used": 168000, "size": 200000}`
- **THEN** `compactionSoon` сначала `true`, затем `false`

#### Scenario: Причины неполноты
- **WHEN** `session.partial` — `["beforeLoad", "future"]`
- **THEN** `session.partial` в `UsageView` — `{beforeLoad}`

#### Scenario: Переподключение
- **WHEN** после применённого снимка с `seq` 9 соединение переподключается, и новый агент присылает снимок с `seq` 1
- **THEN** снимок с `seq` 1 применён

#### Scenario: Снимок load после загрузки
- **WHEN** открытую в рабочем пространстве сессию загружают заново, агент отвечает на `session/load` и сразу присылает снимок `trigger: "load"` с суммой сессии, а kit обрабатывает уведомление раньше обновления сессии по ответу
- **THEN** после загрузки `support` — `reported`, `session` — сумма снимка, `lastTurn` — `null`; снимок не стёрт сбросом загрузки (`session_usage_test.dart`; change `add-usage-ledger`, D10)

#### Scenario: Снимок load до регистрации сессии
- **WHEN** сессию из списка (её нет среди открытых) загружают впервые, и снимок `trigger: "load"` обработан до регистрации сессии в рабочем пространстве
- **THEN** после регистрации `session` — сумма этого снимка; записи `usage.unknown_session` нет

#### Scenario: Сорвавшаяся загрузка открытой сессии
- **WHEN** у открытой сессии `usage` — `reported`, и её повторный `session/load` завершился ошибкой
- **THEN** `usage` остаётся сброшенным (`awaiting` или `unknown`) до следующего снимка; прежние числа не восстанавливаются

#### Scenario: Загрузка сорвалась
- **WHEN** снимок пришёл для загружаемой сессии, а `session/load` завершился ошибкой
- **THEN** снимок отброшен с записью DEBUG `usage.unknown_session`, состояние рабочего пространства не меняется

#### Scenario: Число ходов сессии
- **WHEN** снимок несёт `session` с `turns` 3 и `steps` 7, затем снимок с `session.turns` — строкой `"3"`
- **THEN** после первого снимка `usage.session.turns` — 3; после второго — `null`, снимок применён, записано одно предупреждение `usage.decode_failed` с `field: session.turns`; у агрегата `turn` без поля `turns` — `null`

### Requirement: Журнал usage сессии в клиенте
`SessionView` SHALL содержать `usageLedger` — состояние журнала usage сессии, полученного запросом `_codelab/session/usage/ledger` (design.md change `add-usage-ledger`, D6, D10). Состояние — закрытая иерархия: `unavailable` (агент не объявил `usageLedger`), `idle` (объявил, журнал не запрашивали), `loading` (с предыдущим журналом, если был), `loaded` (журнал), `failed` (причина `UsageLedgerFailure(kind, code)` с видами `agentError`, `decode`, `request` и предыдущий журнал, если был). Модель журнала — `UsageLedgerView` с `seq` (может быть `0` — снимков не было), `turns`, `turnCount` и `total` типа `UsageTotals`.

`ClientWorkspace.refreshUsageLedger(sessionId, {rebuild = false})` SHALL:
- для сессии, которой нет в рабочем пространстве, завершаться `Future.error(ClientWorkspaceException)`, как другие операции `ClientWorkspace` с неизвестным id;
- без объявленного `usageLedger` не отправлять запрос и оставлять `unavailable`;
- перед отправкой слитого следующего запроса заново проверять объявление `usageLedger`, `dispose` рабочего пространства, эпоху сессии и поколение соединения;
- держать на сессию не больше одного запроса в полёте; вызовы во время полёта сливаются в один следующий запрос, `rebuild` в слиянии побеждает;
- применять ответ, только если с момента отправки не сменились поколение соединения и поколение загрузки сессии; иначе отбрасывать с записью DEBUG `usage.ledger.stale` — в том числе ошибку, которой ядро завершило запрос при замене транспорта: состояние тогда `idle`, а не `failed`;
- при ошибке JSON-RPC переходить в `failed` с кодом ошибки и записью WARNING `usage.ledger.failed {session_id, code}`.

Переподключение и `session/load` SHALL сбрасывать `usageLedger` в `idle` или `unavailable` по объявлению соединения. Kit НЕ SHALL складывать журнал со снимками `_codelab/session/usage` и сам ничего не суммирует; решение, когда обновлять журнал, принимает хост, сравнивая `usageLedger.seq` с `usage.lastSeq`.

Разбор ответа SHALL жить в одном месте пакета (`UsageLedgerDecoder`) и SHALL использовать те же правила денег, валюты и причин, что `UsageDecoder` (требование «Usage сессии»): микроединицы без `double`, `currency` по `^[A-Z]{3}$`, незнакомые причины отбрасываются. Не разобрались `sessionId`, `seq` или `total.tokens` — ответ отбрасывается, состояние `failed` с причиной `decode`; ход или шаг без обязательных полей пропускается; необязательное поле неверного типа отсутствует; в каждом случае — WARNING `usage.ledger.decode_failed {session_id, field, reason}` (`reason`: `required` для обязательных полей, `wrong_format` для денег и валюты) не чаще раза на сессию и поле (ограничение держит `ClientWorkspace`), без payload, исключения нет. Шаг SHALL сохранять `toolCallIds`, чтобы хост подписывал шаг по транскрипту. Ответ, который не JSON-объект, и ответ с `sessionId`, отличным от запрошенного, SHALL давать `failed` вида `decode`; несовпадение — с WARNING `usage.ledger.decode_failed {field: sessionId, reason: mismatch}`. Строки агента (`title`, `model`, `ledger.reason`, `toolCallIds`) SHALL очищаться от управляющих символов C0/C1 и ограничиваться длиной (`title` — 64 руны).

#### Scenario: Журнал неизвестной сессии
- **WHEN** хост вызывает `refreshUsageLedger` для id, которого нет в рабочем пространстве
- **THEN** операция завершается `ClientWorkspaceException`, запрос не отправлен

#### Scenario: Чужой sessionId в ответе
- **WHEN** запрос ушёл для сессии A, а ответ несёт `sessionId` B
- **THEN** `usageLedger` сессии A — `failed` вида `decode`, записан WARNING `usage.ledger.decode_failed` с `field: sessionId`, `reason: mismatch`

#### Scenario: Управляющие символы в подписи
- **WHEN** `title` хода содержит `\u001b[31m` и длиннее 64 рун
- **THEN** в `UsageLedgerView` подпись без управляющих символов и не длиннее 64 рун

#### Scenario: Агент без журнала
- **WHEN** агент не объявил `usageLedger`, и хост вызывает `refreshUsageLedger`
- **THEN** запрос не отправлен, `usageLedger` — `unavailable`

#### Scenario: Журнал загружен
- **WHEN** агент объявил `usageLedger` и отвечает журналом с двумя ходами
- **THEN** `usageLedger` — `loaded`, у журнала `seq` ответа, два хода с шагами, `toolCallIds` шагов, суммы в микроединицах (фикстура `acp/usage-ledger-request`, клиентская роль)

#### Scenario: Слияние вызовов
- **WHEN** во время запроса хост вызывает `refreshUsageLedger` дважды, второй раз с `rebuild: true`
- **THEN** после ответа на первый уходит ровно один запрос с `rebuild: true`

#### Scenario: Ответ старого соединения
- **WHEN** запрос ушёл, соединение переподключилось, затем пришёл ответ
- **THEN** ответ не применён, записан DEBUG `usage.ledger.stale`, `usageLedger` — `idle`

#### Scenario: Ошибка агента
- **WHEN** агент отвечает `-32002`
- **THEN** `usageLedger` — `failed` с кодом `-32002` и предыдущим журналом, если он был

### Requirement: Бюджет хода в usage сессии
`UsageView` SHALL содержать `budget` — прогресс бюджета хода из поля `budget` снимков `_codelab/session/usage` (design.md change `add-desktop-usage-pane`, D9). В нём необязательные подполя `steps`, `tokens` (`used`, `limit` — целые), `cost` (израсходованное — `Money?`, лимит — `Money`) и `duration` (`usedMs`, `limitMs` — целые), а также `turnId` снимка, `receivedAt` — момент применения снимка по часам рабочего пространства (`ClientWorkspace(clock: …)`) — и признак `ended` «итог хода»: бюджет взят из снимка с поводом `turn` (решение пользователя Q11 (а)). Свёртка SHALL оставаться чистой: момент применения передаёт вызывающий, а kit НЕ SHALL вызывать `DateTime.now` в проекции.

Разбор SHALL жить в `UsageDecoder` по общим правилам снимка:
- `budget` SHALL читаться только у снимка с `turnId`; у снимка без `turnId`, в том числе с `turnId` неверного типа, поле `budget` НЕ SHALL читаться и НЕ SHALL давать предупреждений `budget*`;
- `steps`, `tokens`, `duration` — объект с обоими целыми ≥ 0;
- `cost.limit` обязателен, `cost.used` необязателен; оба разбираются правилом `cost` (микроединицы без `double`, целая часть не длиннее 9 цифр). Отсутствующий `used` — цена неизвестна, `used` или `limit` не по формату — подполя `cost` нет;
- `budget.cost` без `currency` SHALL отсутствовать с общим предупреждением `currency` (`required_with_cost`);
- неверное подполе — подполя нет, WARNING `usage.decode_failed` с `field: budget.<подполе>`; `budget` не объект — поля нет, `field: budget`. Предупреждения подчиняются правилу «не чаще раза на сессию и поле», снимок применяется;
- незнакомые ключи внутри `budget` и его подполей SHALL игнорироваться без предупреждения;
- `budget` без единого разобранного известного подполя SHALL считаться отсутствующим в снимке.

Свёртка: снимок с `turnId` и `budget` SHALL заменять `budget`, `ended` SHALL быть истинен только у снимка с поводом `turn`; снимок с тем же `turnId` без `budget` его не меняет, кроме снимка `turn`, который SHALL ставить `ended` при прежних числах; `ended` SHALL оставаться истинным для того же `turnId`: снимок `step` того же хода после итогового `turn` обновляет числа и `receivedAt`, но `ended` не снимает; снимок с новым `turnId` без `budget` SHALL делать его `null`; снимок без `turnId` (`compaction`, `compactionDiscarded`, `load`, незнакомый повод) его не меняет. Правила `seq`, поколения соединения, сброса при переподключении и `session/load` — те же, что у остального `usage` (требование «Usage сессии»): сброс SHALL делать `budget` равным `null`. Kit НЕ SHALL досчитывать время сам: оценку между снимками делает хост по `receivedAt`.

#### Scenario: Бюджет из снимка шага
- **WHEN** снимок `step` хода A несёт `budget` с `tokens {used 92000, limit 200000}` и `cost {used "0.41", limit "0.5"}` при `currency` `USD`, а часы рабочего пространства показывают T
- **THEN** `usage.budget.tokens` — 92000 из 200000, `cost.used.micros` — 410000, `cost.limit.micros` — 500000, `turnId` — A, `receivedAt` — T, `ended` ложен, а `steps` и `duration` отсутствуют

#### Scenario: Итог хода
- **WHEN** после снимков `step` хода A с `budget` приходит снимок `turn` хода A с `budget`
- **THEN** `usage.budget` — числа снимка `turn`, `ended` истинен; следующий снимок `step` хода B с `budget` делает `ended` ложным

#### Scenario: Шаг после итога того же хода
- **WHEN** после снимка `turn` хода A с `budget` приходит снимок `step` хода A с `budget` (нарушение порядка агентом)
- **THEN** `usage.budget` — числа и `receivedAt` снимка `step`, `ended` остаётся истинным

#### Scenario: Бюджет без хода не читается
- **WHEN** снимок без `turnId` или с `turnId` неверного типа несёт `budget` — строку
- **THEN** `usage.budget` не меняется, предупреждений с `field: budget` нет (у `turnId` неверного типа — только его предупреждение `turnId`)

#### Scenario: Цена неизвестна
- **WHEN** `budget.cost` — `{"limit": "0.5"}` без `used`, `currency` — `USD`
- **THEN** `usage.budget.cost.used` — `null`, `cost.limit.micros` — 500000, предупреждений нет

#### Scenario: Тот же ход без бюджета
- **WHEN** после снимка `step` хода A с `budget` приходит снимок хода A без `budget`
- **THEN** `usage.budget` и его `receivedAt` не меняются

#### Scenario: Новый ход без лимитов
- **WHEN** после хода A с `budget` приходит снимок `step` хода B без `budget`
- **THEN** `usage.budget` — `null`

#### Scenario: Снимки без хода
- **WHEN** после снимка `turn` хода A с `budget` приходят снимки `compaction` и `compactionDiscarded`
- **THEN** `usage.budget` не меняется

#### Scenario: Неверное подполе
- **WHEN** `budget.tokens` — `{"used": "many", "limit": 200000}`
- **THEN** снимок применён, `usage.budget.tokens` — `null`, остальные подполя разобраны, записано одно предупреждение `usage.decode_failed` с `field: budget.tokens`

#### Scenario: Бюджет не объект
- **WHEN** `budget` — строка
- **THEN** снимок применён как снимок без `budget`, записано одно предупреждение `usage.decode_failed` с `field: budget`

#### Scenario: Сброс при переподключении и загрузке
- **WHEN** у сессии есть `usage.budget`, и рабочее пространство переподключается к агенту или начинает `session/load` этой сессии
- **THEN** `usage.budget` — `null` вместе со сбросом остального `usage`

### Requirement: Точная запись суммы usage
Kit SHALL предоставлять `formatUsageMoneyExact(Money)` — точную десятичную строку суммы для экспорта (design.md change `add-desktop-usage-pane`, D5): целая часть, точка и до 6 знаков без хвостовых нулей, ноль — `0`, без символа и кода валюты, без `double`. Строка SHALL совпадать с формой `cost` на проводе (D9 change `add-usage-extension`), так что разбор строки даёт исходные микроединицы.

#### Scenario: Обратимость
- **WHEN** `Money.micros` — 2260000, 41, 0 и 999999999999999
- **THEN** строки — `2.26`, `0.000041`, `0` и `999999999.999999`, и разбор каждой строки правилом `cost` даёт исходные микроединицы

### Requirement: Ожидания одобрений корня хода
`SessionView` SHALL содержать ожидания одобрений корня текущего хода (design.md change `fix-usage-pane-live-cards`, D3; имена — исполнителю, далее `approvalWaits`). Это список интервалов с `requestedAt` и необязательным `resolvedAt`, упорядоченный по `requestedAt`. Источник — одобрения последнего хода сессии в домене (`AcpSession.turns.last.approvals`), у которых известен `requestedAt`. Метки времени ставит домен `codelab_client_acp` при приходе `session/request_permission`, ответе и отмене. Kit НЕ SHALL ставить свои метки и вызывать `DateTime.now` для этого списка.

В список SHALL входить только одобрения корня: запрос, у которого `subagentRequester` разбирается как спрашивающий потомок (то же правило, что у `PendingApprovalView.subagent`), НЕ SHALL входить. Ожидающее одобрение SHALL иметь `resolvedAt`, равный `null`. Решённое одобрение (ответ пользователя, отмена хода, потеря соединения) SHALL иметь `resolvedAt` домена. Решённое одобрение без `resolvedAt` в список НЕ SHALL входить: иначе хост принял бы его за ожидающее. Список и его элементы SHALL сравниваться по значению, чтобы хост мог не пересчитывать данные на ревизиях, где ожидания не изменились. Список нужен хосту для оценки времени бюджета между снимками (требование `agent-workbench-ui` «Бюджет хода в панели Usage»). Решение о разрешении и привязка одобрения к вызову от него не зависят (требование «Одобрения привязаны к вызову»).

#### Scenario: Ожидающее и решённое одобрения корня
- **WHEN** в идущем ходе агент запросил одобрение вызова `call_1`, пользователь ответил, затем агент запросил одобрение `call_2`
- **THEN** `approvalWaits` — два интервала по порядку прихода: у первого `requestedAt` и `resolvedAt` равны меткам домена, у второго `resolvedAt` — `null`

#### Scenario: Одобрение субагента
- **WHEN** в идущем ходе ожидает только запрос с `_meta.codelab.subagent` потомка
- **THEN** `approvalWaits` пуст, а `pendingApprovals` содержит этот запрос

#### Scenario: Новый ход
- **WHEN** в прошлом ходе было решённое одобрение корня, и начался новый ход без запросов
- **THEN** `approvalWaits` пуст

#### Scenario: Ревизия без изменения ожиданий
- **WHEN** после запроса одобрения приходят фрагменты ответа агента, а одобрения не меняются
- **THEN** `approvalWaits` каждой новой ревизии `SessionView` равен прежнему по значению

### Requirement: Типизированная причина заметки транскрипта
`NoticeItem` видов `emptyTurn`, `turnStopped`, `detached` и `reconnected` SHALL нести типизированную причину, по которой хост строит текст заметки на своём языке, не разбирая `text`:
- `emptyTurn` — `stopReason` хода (`null`, если его нет);
- `turnStopped` — `stopReason` хода и, для `max_turn_requests`, имя исчерпанного лимита бюджета, если оно входит в известный набор (`steps`, `tokens`, `cost`, `duration`, `deadline`); незнакомое имя SHALL давать причину без имени лимита, как и текст;
- `detached` и `reconnected` — закрытое перечисление причины: агент не умеет восстанавливать сессии; восстановить не удалось; для причины с сессией — её id.

Поле `text` и его значения SHALL не меняться: CLI и TUI по-прежнему показывают `text`. `NoticeItem` вида `error` SHALL по-прежнему нести типизированный сбой хода (`PromptFailure`). Новые поля SHALL быть аддитивными, ядро клиента SHALL оставаться web-безопасным и без зависимости от локали. Для любой последовательности обновлений инкрементальная проекция и проекция с нуля SHALL давать равные причины.

#### Scenario: Причина остановки по лимиту бюджета
- **WHEN** ход завершается с `stopReason: max_turn_requests` и `budgetExceeded: tokens`
- **THEN** `NoticeItem` вида `turnStopped` несёт причину с `stopReason` `maxTurnRequests` и лимитом `tokens`, а его `text` — `The turn stopped: budget exceeded: tokens.`

#### Scenario: Незнакомый лимит
- **WHEN** ход завершается с `stopReason: max_turn_requests` и `budgetExceeded: gpu_hours`
- **THEN** причина заметки не содержит имени лимита, а `text` — `The turn reached the limit of model requests.`

#### Scenario: Сессия не восстановлена после переподключения
- **WHEN** после переподключения сессия `s1` не загрузилась
- **THEN** `NoticeItem` вида `detached` несёт причину «восстановить не удалось» с id `s1`, а `text` совпадает с прежним

#### Scenario: CLI не меняется
- **WHEN** CLI показывает ленту хода, остановленного по `max_tokens`
- **THEN** строка заметки — `The model reached its token limit, so the turn ended.`, как до изменения

### Requirement: Подпись агента у решённого одобрения
`ApprovalStateView.resolved` (`ResolvedApprovalView`) SHALL нести подпись от агента `agentLabel` (`String?`), по которой хост отличает название варианта агента от запасной подписи ядра:
- выбран вариант из `options` запроса — `agentLabel` SHALL быть его названием (`name`);
- выбран id варианта, которого нет среди `options`, — `agentLabel` SHALL быть этим id;
- запрос отменён или вариант не выбран — `agentLabel` SHALL быть `null`.

Поле `label` и его значения SHALL не меняться: при `agentLabel` оно равно `agentLabel`, иначе — запасная подпись ядра `Cancelled` (отмена) или `Resolved` (вариант не выбран). CLI и TUI по-прежнему показывают `label`. Поле SHALL быть аддитивным; ядро клиента SHALL оставаться web-безопасным и без зависимости от локали. Для любой последовательности обновлений инкрементальная проекция и проекция с нуля SHALL давать равные `agentLabel`.

#### Scenario: Выбран вариант агента
- **WHEN** агент запросил разрешение с вариантом `allow-once` под названием `Allow once`, и пользователь выбрал его
- **THEN** решённое одобрение несёт `agentLabel` `Allow once` и `label` `Allow once`

#### Scenario: Неизвестный id варианта
- **WHEN** запрос решён вариантом `custom-1`, которого нет среди `options`
- **THEN** `agentLabel` и `label` равны `custom-1`

#### Scenario: Отмена и невыбранный вариант
- **WHEN** запрос разрешения отменён, или он решён без выбранного варианта
- **THEN** `agentLabel` — `null`, а `label` — `Cancelled` при отмене и `Resolved` без варианта

#### Scenario: CLI не меняет подпись решённого одобрения
- **WHEN** CLI показывает ленту с отменённым запросом разрешения
- **THEN** строка исхода — `Cancelled`, как до изменения

### Requirement: Причина хранилища у отказа записи профиля
`ProfileSaveFailed` SHALL нести поле `storeReason` (`String?`), по которому хост отличает причину, названную хранилищем секретов, от запасной строки ядра:
- причина `secretReadOnly`, и хранилище назвало причину (`ReadOnly.reason`) — `storeReason` SHALL быть этой причиной;
- причина `secretReadOnly` без причины хранилища — `storeReason` SHALL быть `null`;
- другие причины (`secretWrite`, `profileWrite`) — `storeReason` SHALL быть `null`.

Поле `message` и его значения SHALL не меняться: при `secretReadOnly` оно равно причине хранилища, а без неё — запасной строке ядра `The secret store is read-only.`. CLI показывает `message`, как раньше. Поле SHALL быть аддитивным; ядро клиента SHALL оставаться web-безопасным и без зависимости от локали.

#### Scenario: Хранилище назвало причину
- **WHEN** `ProfileCommitter` сохраняет профиль `devbox` с новым токеном, а `ProfileSecrets.store` возвращает `ReadOnly('secret store keychain is read-only.')`
- **THEN** результат — `ProfileSaveFailed` с причиной `secretReadOnly`, `storeReason` и `message` — `secret store keychain is read-only.`, профиль не записан

#### Scenario: Хранилище без причины
- **WHEN** `ProfileSecrets.store` возвращает `ReadOnly()` без причины
- **THEN** `storeReason` — `null`, а `message` — `The secret store is read-only.`

#### Scenario: Сбой записи секрета
- **WHEN** `ProfileSecrets.store` возвращает `Failed('disk full')`
- **THEN** результат — `ProfileSaveFailed` с причиной `secretWrite` и `storeReason` `null`

### Requirement: Одобрение в элементе вызова транскрипта
Проекция транскрипта SHALL показывать в элементе вызова ожидающий запрос разрешения этого вызова, даже если у вызова в ходе несколько запросов `session/request_permission` с одним `toolCallId`. ACP этого не запрещает: агент вправе спросить снова тот же вызов. Каждый такой запрос — своё одобрение со своим `ApprovalRequestId`.

`ToolCallItem.approval` элемента вызова SHALL выбираться среди одобрений хода с этим `toolCallId` так:
1. если среди них есть ожидающие — самое раннее ожидающее по `requestedAt`, при равенстве или без `requestedAt` — первое по порядку прихода;
2. иначе — последнее по порядку прихода решённое или снятое одобрение (его исход показывает тег строки).

То же правило SHALL действовать для элемента вызова, который известен только из `session/request_permission` (без кадра `tool_call`): элемент один на `toolCallId`, его одобрение выбирается по правилу выше.

Инвариант видимости: каждое ожидающее одобрение корня из `SessionView.pendingApprovals`, которое по признаку `focused` активно, SHALL быть одобрением своего элемента вызова в `SessionView.transcript`. Ожидающее одобрение субагента SHALL быть в `ToolCallItem.childApprovals` строки `agent` корня, как раньше (требование «Запрос одобрения от субагента»). Правило выбора НЕ SHALL менять `pendingApprovals`, `focused`, `childApprovals`, `approvalWaits` и ответ `SessionHandle.respond`.

#### Scenario: Повторный запрос после ответа
- **WHEN** вызов `c1` объявлен `tool_call`, агент присылает `session/request_permission` для `c1`, пользователь отвечает `allow_once`, и агент присылает второй `session/request_permission` для `c1`
- **THEN** `ToolCallItem.approval` элемента `c1` — `PendingApprovalView` второго запроса с `focused == true`, а в `pendingApprovals` ровно этот запрос

#### Scenario: После ответа на повторный запрос
- **WHEN** пользователь отвечает на второй запрос вызова `c1` вариантом `reject_once`
- **THEN** `ToolCallItem.approval` элемента `c1` — `ResolvedApprovalView` второго запроса с исходом `rejected`

#### Scenario: Повторный запрос вызова без `tool_call`
- **WHEN** вызов `c2` известен только из `session/request_permission`, первый запрос решён, и агент присылает второй запрос для `c2`
- **THEN** в транскрипте один элемент `c2`, и его одобрение — ожидающий второй запрос

#### Scenario: Два ожидающих запроса одного вызова
- **WHEN** для вызова `c1` ждут два запроса, `p1` раньше `p2` по `requestedAt`
- **THEN** одобрение элемента `c1` — `p1` с `focused == true`; после ответа на `p1` одобрение элемента — `p2`

#### Scenario: Один запрос — без изменений
- **WHEN** у вызова ровно один запрос `session/request_permission`
- **THEN** элемент вызова показывает его так же, как до этого требования: ожидающим, а после ответа — с исходом

### Requirement: Старт без восстановления рабочего пространства
`ClientWorkspace` SHALL предоставлять `startWithoutRestore()`, альтернативу `restoreProject()` при старте хоста (design.md change `add-app-general-page`, D9). Вызов SHALL:
- НЕ читать снимок прошлого запуска и НЕ возвращать его проект;
- отменять восстановление этого запуска: первое успешное подключение НЕ SHALL добавлять сессии снимка в список, НЕ SHALL отправлять `session/load` и `session/new` по снимку;
- разрешать запись снимка с этого момента по обычным правилам требования «Восстановление после перезапуска». Первая же запись заменяет снимок прошлого запуска снимком текущего состояния.

Хост SHALL вызывать при старте ровно один из двух методов. Повторный вызов любого из них или вызов второго после первого SHALL быть пустой операцией.

#### Scenario: Снимок не восстанавливается
- **WHEN** снимок содержит проект `/work/app` и активную сессию `sess_42`, хост вызывает `startWithoutRestore()`, затем выбирает проект `/work/app` и подключается к агенту с `loadSession`
- **THEN** kit не отправляет `session/load` для `sess_42`, не добавляет сессии снимка в список и не создаёт сессию с уведомлением

#### Scenario: Снимок пишется по ходу работы
- **WHEN** хост вызвал `startWithoutRestore()` и выбрал проект `/work/other`
- **THEN** следующая запись снимка содержит проект `/work/other` без сессий прошлого снимка

### Requirement: Снимок, дочитанный после первого подключения
Восстановление сессий снимка SHALL выполняться не больше одного раза за запуск и только при первом успешном подключении (требование «Восстановление после перезапуска»). Если `restoreProject()` дочитал снимок уже после первого успешного подключения запуска, kit SHALL отдать хосту проект снимка, но НЕ SHALL восстанавливать его сессии: НЕ SHALL отправлять по снимку `session/load` и `session/new` ни сразу, ни при последующих `reconnect()`. Сессии такого снимка НЕ SHALL добавляться в список и НЕ SHALL попадать в следующую запись снимка (design.md change `add-app-general-page`, D9).

#### Scenario: Поздний снимок не восстанавливает сессии
- **WHEN** первое подключение запуска к агенту с `loadSession` завершилось раньше, чем `restoreProject()` дочитал снимок с проектом `/work/app` и активной сессией `sess_42`, а затем выполнен `reconnect()`
- **THEN** `restoreProject()` возвращает `/work/app`, kit не отправляет `session/load` для `sess_42` и `session/new` по снимку ни после чтения, ни после `reconnect()`, не добавляет сессии снимка в список, а следующая запись снимка не содержит `sess_42`

### Requirement: Хранилище недавних проектов в CODELAB_HOME
`JsonFileRecentProjectsStore` SHALL хранить недавние проекты в одном JSON-файле вида `{"version": 1, "projects": [{"path": <строка>, "lastOpenedAt": <ISO-8601>}]}`; клиенты SHALL создавать его на файле `$CODELAB_HOME/recent_projects.json` — общем файле CLI и app (design.md change `share-recent-projects-store`, D1). Правило списка SHALL задавать чистая функция kit `mergeRecentProjects(a, b)` в `codelab_client_core`: одна запись на путь (точное сравнение строк) с наибольшим `lastOpenedAt`, порядок — по `lastOpenedAt` по убыванию (при равенстве — сначала записи `a`), не больше `recentProjectsLimit` записей (D5). `record(path)` SHALL давать результат `mergeRecentProjects([RecentProject(path, now)], текущий список)`, а метод класса `merge(projects)` — `mergeRecentProjects(projects, текущий список)`.

Отсутствующий файл SHALL читаться как пустой список. Файл, который не является JSON-объектом, с `version`, отличной от `1`, без списка `projects` или с записью неверного вида (не объект, `path` не непустая строка, `lastOpenedAt` не строка ISO-8601), SHALL давать `FormatException`, а не `TypeError`. `record` и `merge` при таком файле SHALL завершаться той же ошибкой и НЕ SHALL менять файл (D2). Запись SHALL идти через уникальный временный файл в том же каталоге, сброшенный на диск до атомарного переименования, как у `profiles.json`. Операции одного экземпляра хранилища SHALL выполняться по очереди: следующая начинается после завершения предыдущей, ошибка одной не отменяет следующие (D3). Порядка записи между разными процессами хранилище не гарантирует.

#### Scenario: Последний открытый — первым, не больше лимита
- **WHEN** хранилище на пустом временном файле записывает `recentProjectsLimit + 2` разных путей по очереди, а затем снова первый путь, и новое хранилище на том же файле читает список
- **THEN** список содержит `recentProjectsLimit` записей, первый путь — с самым поздним временем, а файл содержит `"version": 1`

#### Scenario: Две записи одного процесса без ожидания друг друга
- **WHEN** на одном экземпляре хранилища вызываются `record('/work/a')` и `record('/work/b')` без ожидания первого, затем оба завершаются
- **THEN** новое хранилище на том же файле читает обе записи

#### Scenario: Битый файл не перезаписывается
- **WHEN** файл содержит `{not json`, и вызываются `load()`, затем `record('/work/a')`
- **THEN** оба вызова завершаются `FormatException`, а байты файла не изменились

#### Scenario: Незнакомая версия не перезаписывается
- **WHEN** файл содержит `{"version": 2, "projects": []}`, и вызывается `record('/work/a')`
- **THEN** вызов завершается `FormatException`, а байты файла не изменились

#### Scenario: Запись неверного вида — FormatException
- **WHEN** файл содержит `{"version": 1, "projects": [{"path": 42, "lastOpenedAt": "2026-11-22T10:00:00.000"}]}`, и вызывается `load()`
- **THEN** результат — `FormatException`, а не `TypeError`

#### Scenario: Слияние по пути с более поздним временем
- **WHEN** `mergeRecentProjects` получает `[/work/a в 10:00, /work/b в 09:00]` и `[/work/a в 11:00, /work/c в 08:00]`
- **THEN** результат — `/work/a в 11:00`, `/work/b в 09:00`, `/work/c в 08:00`, по одной записи на путь

#### Scenario: Повторное слияние ничего не меняет
- **WHEN** `merge` с одним и тем же списком вызывается на хранилище дважды
- **THEN** после второго вызова файл читается тем же списком, что после первого

### Requirement: Чтение папки проекта в границах рабочей папки
`codelab_client_core` SHALL объявлять порт `ProjectFiles` (`canonicalRoot`, `list`, `read`) с моделями `ProjectEntry`, `DirectoryListing`, `FilePreview` (`TextPreview`, `BinaryPreview`, `TooLargePreview`) и типизированной ошибкой `ProjectFilesFailure` вида `outsideRoot | notFound | unreadable | invalidPath` в `lib/src/files/`, без `dart:io` и без новых зависимостей, кроме `path`: `package:path` SHALL использоваться только в `project_files_rules.dart` и только через явные контексты `p.posix` и `p.windows` (design.md change `unify-client-host-paths`, D4). Правила SHALL быть чистыми функциями kit, общими для всех реализаций порта:
- `normalizeRelativePath` — POSIX-путь от корня, проверка лексическая, до обращения к диску и не зависящая от платформы; `\0`, абсолютный путь или `..`, поднимающийся выше корня, дают `invalidPath`, а `..` внутри пути вычисляется (`a/../b` → `b`);
- `classifyPreview` — байт NUL в первых 8 КиБ даёт `BinaryPreview`, размер больше `maxBytes` (по умолчанию 1 МиБ) — `TooLargePreview`, иначе `TextPreview` в UTF-8 с заменой неверных байт;
- `isMaybeSecretFileName` — имена `.env*`, `*.pem`, `*.key`, `id_*` без учёта регистра; одно правило для браузера файлов и вложений;
- `relativeToRoot` — абсолютный путь места вызова относительно `cwd` сессии или канонического корня; путь вне обоих — `null`. Стиль путей SHALL выбираться по `cwd` сессии, а при пустом `cwd` — по корню: корень диска (`X:\`, `X:/`) или UNC — контекст `p.windows` (без учёта регистра, `/` и `\` равнозначны), иначе — `p.posix`. Пустая база SHALL пропускаться. `relative` SHALL вызываться только для пути, который `isWithin` базы; относительный путь, путь с другого диска, путь вне базы и сама база SHALL давать переход к следующей базе, а в конце — `null`, без исключения. Результат SHALL быть POSIX-путём от корня с разделителем `/`, прошедшим `normalizeRelativePath`, в любом стиле путей (design.md change `unify-client-host-paths`, D1, D2).

Записи `DirectoryListing` SHALL идти папками, затем файлами, по имени без учёта регистра; `.git` в них НЕ SHALL попадать (design.md change `add-file-preview-and-tree`, D1–D5, D8).

#### Scenario: Выход из корня через `..`
- **WHEN** `normalizeRelativePath` получает `lib/../../etc/passwd`
- **THEN** результат — ошибка `invalidPath`

#### Scenario: `..` внутри пути вычисляется
- **WHEN** `normalizeRelativePath` получает `lib/../README.md`
- **THEN** результат — `README.md`

#### Scenario: Двоичный файл по содержимому, а не по расширению
- **WHEN** `classifyPreview` получает файл `notes.txt`, в первых 8 КиБ которого есть байт NUL
- **THEN** результат — `BinaryPreview` с размером файла

#### Scenario: Имя файла с секретами
- **WHEN** `isMaybeSecretFileName` проверяет `.env.local`, `server.pem`, `id_ed25519` и `env.dart`
- **THEN** первые три — `true`, `env.dart` — `false`

#### Scenario: Имя секрета без учёта регистра
- **WHEN** `isMaybeSecretFileName` проверяет `.ENV`, `Server.PEM` и `ID_RSA`
- **THEN** все три — `true`

#### Scenario: Место вызова через другой путь к той же папке
- **WHEN** `relativeToRoot` получает `/private/tmp/w/lib/a.dart` при `cwd` сессии `/tmp/w` и каноническом корне `/private/tmp/w`
- **THEN** результат — `lib/a.dart`

#### Scenario: Место вызова Windows внутри проекта
- **WHEN** `relativeToRoot` получает `C:\proj\lib\src\a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат — `lib/src/a.dart` с разделителем `/`, а не `lib\src\a.dart`

#### Scenario: Регистр и разделители Windows
- **WHEN** `relativeToRoot` получает `c:/Proj/lib/a.dart` при `cwd` сессии `C:\proj` (корень диска со `\`) и `C:/proj` (корень диска с `/`)
- **THEN** в обоих случаях результат — `lib/a.dart`: сравнение без учёта регистра, `/` и `\` равнозначны

#### Scenario: cwd сессии UNC
- **WHEN** `relativeToRoot` получает `\\server\share\proj\lib\a.dart` при `cwd` сессии `\\server\share\proj`
- **THEN** результат — `lib/a.dart`

#### Scenario: Соседний каталог Windows
- **WHEN** `relativeToRoot` получает `C:\proj_evil\a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат — `null`

#### Scenario: Путь не внутри cwd Windows
- **WHEN** `relativeToRoot` получает `src\a.dart`, `D:\x\a.dart` или путь ядра `/c/proj/a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат каждого — `null`, исключение не бросается

### Requirement: Путь в детали строки инструмента по стилю cwd сессии
Деталь строки инструмента (`ToolRowFormatter.format`, `lib/src/transcript/tool_row.dart`) SHALL показывать путь относительно `cwd` сессии в стиле `cwd`: корень диска (`X:\`, `X:/`) или UNC — `p.windows.relative` с разделителем `\` и без учёта регистра, иначе — `p.posix.relative` (design.md change `unify-client-host-paths`, D1; стиль путей хоста агента — D6, D7 change `unify-host-paths`). Правило SHALL действовать для пути из мест вызова (`ToolCallView.paths`) и для путей из `rawInput` (`path`, `source`, `destination`). `relative` SHALL вызываться только для пути, который `isWithin` `cwd`; при пустом `cwd`, для пути, равного `cwd`, относительного, с другого диска или вне `cwd` деталь SHALL показывать путь как есть, без исключения (D2). Путь ядра из `rawInput` (`/c/proj/…` при `cwd` `C:\proj`) kit НЕ SHALL переводить в форму хоста (D3). `package:path` SHALL использоваться в `lib/src/transcript/` только в `tool_row.dart` и только через явные контексты `p.posix` и `p.windows`.

#### Scenario: Место вызова Windows в детали строки
- **WHEN** `ToolRowFormatter.format` получает вызов `read` с местом вызова `C:\proj\src\a.dart` (`ToolCallView.paths`) при `cwd` `C:\proj`
- **THEN** деталь строки — `src\a.dart`, а не абсолютный путь

#### Scenario: Путь из rawInput на Windows
- **WHEN** `ToolRowFormatter.format` получает вызов `read` без мест вызова с `rawInput` `{"path": "C:\\proj\\src\\a.dart", "offset": 10, "limit": 20}` при `cwd` `C:\proj`
- **THEN** деталь строки — `src\a.dart:10-29`

#### Scenario: Путь ядра из rawInput показывается как есть
- **WHEN** `ToolRowFormatter.format` получает вызов `read` без мест вызова с `rawInput.path` `/c/proj/src/a.dart` при `cwd` `C:\proj`
- **THEN** деталь строки — `/c/proj/src/a.dart`, а не `\c\proj\src\a.dart` и не `src\a.dart`

#### Scenario: Сырой путь вне cwd без исключения
- **WHEN** `ToolRowFormatter.format` получает вызов `search` с `rawInput` `{"pattern": "x", "path": "src"}` и вызов `move` с `rawInput` `{"source": "D:\\x", "destination": "C:\\proj\\b"}` при `cwd` `C:\proj`
- **THEN** детали строк — `"x" in src` и `D:\x → b`, исключение не бросается

#### Scenario: Относительный сырой путь при cwd POSIX
- **WHEN** `ToolRowFormatter.format` получает вызов `search` с `rawInput` `{"pattern": "x", "path": "lib"}` при `cwd` `/work/app`
- **THEN** деталь строки — `"x" in lib`, исключение не бросается

### Requirement: Буква диска в результате relative
Результат `relative` с буквой диска НЕ SHALL считаться относительным путём: `relativeToRoot` SHALL переходить к следующей базе (в конце — `null`), деталь строки инструмента — показывать исходный путь. Стиль `p.windows`: отказ при `rootPrefix` или `:` в сегменте. Стиль `p.posix`: отказ только при сегменте-букве диска (`C:`), прочие `:` и `\` — символы имени (design.md change `unify-client-host-paths`, D2).

#### Scenario: Другой диск внутри cwd Windows
- **WHEN** `relativeToRoot` и `ToolRowFormatter.format` (вызов `read` с местом вызова) получают `C:\proj\D:\evil\x`, `C:\proj\C:evil` или `C:\proj\D:` при `cwd` сессии и каноническом корне `C:\proj`
- **THEN** `relativeToRoot` для каждого даёт `null`, деталь строки — исходный путь, а не `D:\evil\x`, `C:evil` или `D:`

#### Scenario: Двоеточие в имени файла POSIX
- **WHEN** `relativeToRoot` и `ToolRowFormatter.format` (вызов `read` с местом вызова) получают `/work/app/lib/a:b.dart` при `cwd` сессии и каноническом корне `/work/app`
- **THEN** результат `relativeToRoot` и деталь строки — `lib/a:b.dart`

#### Scenario: Сегмент-буква диска POSIX
- **WHEN** `relativeToRoot` и `ToolRowFormatter.format` (вызов `read` с местом вызова) получают `/proj/C:/Windows` при `cwd` сессии и каноническом корне `/proj`
- **THEN** `relativeToRoot` даёт `null`, деталь строки — `/proj/C:/Windows`

### Requirement: Буфер кадров протокола
Kit SHALL держать буфер кадров ACP соединения (acp-protocol-client «Кадры ACP клиента») с одним владельцем — рабочим пространством клиента: буфер создаётся вместе с ним, подписывается на поток кадров бэкенда и отписывается при его закрытии (design.md change `redesign-protocol-pane`, D5). Буфер SHALL отдавать неизменяемый снимок кадров в порядке записи, номер ревизии, который растёт при каждом изменении, и сигнал изменения без копии списка. Кадры SHALL NOT входить в состояние рабочего пространства.

Кадр запроса `session/new` ещё не знает своей сессии. Когда буфер записывает результат `session/new` с `sessionId`, он SHALL заменить кадр запроса с тем же id и поколением из противоположного направления копией с этим `sessionId`, сохранив его номер и место, и увеличить ревизию. Так хост относит запрос к сессии, не сопоставляя запросы и ответы сам (design.md change `redesign-protocol-pane`, D6). Ответ-ошибка запрос не привязывает.

Буфер SHALL быть ограничен 2000 кадрами и 8 MiB суммарного размера сохранённых payload; при превышении любого предела SHALL вытесняться самые старые кадры. Переподключение SHALL NOT очищать буфер: кадры прежних поколений остаются с номером своего поколения. Очистка буфера SHALL удалять все кадры и увеличивать ревизию. Kit SHALL оставаться web-безопасным.

Буфер SHALL давать хосту режим Trace (acp-protocol-client «Кадры ACP клиента»), если базовая политика ядра — `metadataOnly`: включение переводит ядро на действующую политику `full` для кадров; выключение возвращает `metadataOnly` и SHALL снимать payload со всех кадров буфера (кадр остаётся с пометкой «payload не хранится по политике»), обнулять учёт объёма payload и увеличивать ревизию. Пока Trace выключен при базовой `metadataOnly`, буфер SHALL снимать payload и с вновь записываемых кадров, в том числе построенных до выключения и доставленных после. При базовой `full` режима Trace SHALL NOT быть: запрос включения SHALL ничего не менять — без обращения к ядру, без ошибки, Trace остаётся выключенным. Снятие payload SHALL выполняться одним правилом пакета протокольного клиента для всех мест, где живёт кадр: payload удаляется с пометкой «по политике» (пометка «слишком большой» сохраняется), а подробность кадра-ошибки заменяется стандартным именем кода. Пределы буфера в режиме Trace те же (design.md change `redesign-protocol-pane`, D5, D17).

#### Scenario: Предел по числу кадров
- **WHEN** в буфер приходит 2001-й кадр
- **THEN** в снимке 2000 кадров, первого кадра в нём нет, ревизия выросла

#### Scenario: Предел по объёму payload
- **WHEN** кадры с payload суммарно превышают 8 MiB
- **THEN** самые старые кадры вытеснены, пока сумма payload оставшихся не станет не больше 8 MiB

#### Scenario: Кадры переживают переподключение
- **WHEN** в соединении поколения 1 записано 10 кадров, клиент переподключается, и приходят кадры поколения 2
- **THEN** снимок содержит кадры обоих поколений по порядку, у каждого — своё поколение

#### Scenario: Закрытие рабочего пространства
- **WHEN** рабочее пространство закрыто, и бэкенд публикует ещё один кадр
- **THEN** буфер не меняется, сигнал изменения закрыт

#### Scenario: Очистка
- **WHEN** хост очищает буфер с 412 кадрами
- **THEN** снимок пуст, ревизия выросла, новые кадры записываются как обычно

#### Scenario: Запрос session/new получает сессию из результата
- **WHEN** в буфере исходящий запрос `session/new` с id 1 поколения 2 без сессии, и записывается входящий результат с id 1 поколения 2 и `sessionId` `s_91c0`
- **THEN** в снимке кадр запроса несёт `sessionId` `s_91c0`, его `seq` и место не изменились, ревизия выросла

#### Scenario: Ошибка на session/new не привязывает запрос
- **WHEN** на запрос `session/new` пришла ошибка
- **THEN** кадр запроса и кадр ошибки остаются без сессии

#### Scenario: Выключение Trace снимает payload
- **WHEN** в режиме Trace в буфере 30 кадров с payload, и хост выключает Trace
- **THEN** все 30 кадров в снимке без payload с пометкой политики, остальные поля прежние, ревизия выросла, журнал содержит `protocol_frames.payloads_dropped` с числом 30

#### Scenario: Выключение Trace возвращает кадру-ошибке стандартное имя кода
- **WHEN** в режиме Trace в буфере кадр-ошибка с кодом -32603 и подробностью — замаскированным текстом агента, и хост выключает Trace
- **THEN** подробность кадра — `Internal error`, текста агента в буфере нет; кадр-ошибка в пути после выключения сохраняется с той же заменой

#### Scenario: Выключение Trace без payload в буфере
- **WHEN** Trace включён, но в буфере нет кадров с payload, и хост выключает Trace
- **THEN** журнал содержит `protocol_frames.payloads_dropped` с числом 0, ревизия буфера не меняется

#### Scenario: Кадр в пути после выключения
- **WHEN** кадр с payload построен ядром до выключения Trace, а доставлен в буфер после
- **THEN** буфер сохраняет его без payload

#### Scenario: Trace недоступен при базовой full
- **WHEN** ядро создано с базовой политикой `full`
- **THEN** буфер сообщает, что Trace недоступен, и кадры несут payload без включения Trace; запрос включения Trace ничего не меняет и не обращается к ядру

### Requirement: Провайдер session-операций

`codelab_client_core` SHALL предоставлять единый интерфейс `SessionOperationsProvider` для агент-сторонних операций над сессией, резолвящийся по `ConnectionProfile` текущего соединения и работающий поверх ACP одинаково во всех режимах соединения (встроенный агент через `InProcessAcpLink`, локальный процесс через stdio, удалённый агент через WebSocket). Провайдер SHALL нести операции `list`, `load`, `rename`, `archive` и `delete` и SHALL оставлять место для операций волны 2 (`fork`/`branch`/`rewind`/`label`), не меняя контракта при их добавлении (design.md change `add-session-management-actions`, D12).

Ни одна операция провайдера НЕ SHALL обращаться к файловой системе клиента и НЕ SHALL строить локальный путь к журналу: по проводу идут только `sessionId`, `cwd` (абсолютный на хосте агента), заголовок и аргументы; отображение в путь хранилища — забота агента (D13). Для встроенного агента это тот же ACP-путь через `InProcessAcpLink`, а не прямой доступ к хранилищу журнала.

Провайдер SHALL быть фасадом над существующим соединением (`AcpClientApplication`) и НЕ SHALL вести собственный источник истины для списка сессий и `SessionView`: ими владеет рабочее пространство, провайдер лишь исполняет операции и возвращает результат или типизированную ошибку. `renameSession`/`deleteSession` рабочего пространства — операции этого провайдера, а не параллельный путь.

Все операции провайдера SHALL работать над сессией по `sessionId` **без её загрузки** (design.md D14): `rename(sessionId, title)`, `archive(sessionId, archived)` и `delete(sessionId)` действуют над любой сессией из списка, в том числе фоновой, не открывая её транскрипт и не делая активной. `rename` идёт расширением `_codelab/session/rename`, `archive` — `_codelab/session/archive`, `delete` — `_codelab/session/delete`; загрузка (`load`) остаётся отдельной операцией открытия транскрипта и для действий над сессией не требуется.

Провайдер SHALL публиковать на текущем соединении набор доступных операций («session operations capabilities»), вычисляемый из объявлений агента и пересчитываемый на каждом поколении соединения:

- `rename`, `archive` и `delete` — доступны, когда агент подтвердил расширение `_meta.codelab.sessionActions` (acp-protocol-client): одно согласование на все три by-id метода;
- `list`/`load` — по `sessionCapabilities.list`/`loadSession`;
- организация (pin/unread) — всегда (клиентская возможность, capability «Организация сессий клиента»);
- архив как состояние сессии на агенте доступен только при подтверждённом `sessionActions`; без него провайдер SHALL деградировать к client-local «скрыть только здесь» через `SessionOrganizationStore.archivedLocal` (design.md D4), а не слать `_codelab/session/archive`.

Разные режимы и агенты МОГУТ давать разный набор; потребитель (UI) SHALL деградировать корректно — операция без возможности не предлагается. Интерфейс провайдера SHALL быть точкой расширения: иной транспорт (например REST-реализация, D15) SHALL добавляться как альтернативный бэкенд провайдера без изменения потребителя; волна 1 REST не вводит.

#### Scenario: Один путь операций во всех режимах

- **WHEN** рабочее пространство подключено к встроенному агенту, затем к локальному процессу по stdio, затем к удалённому агенту по WebSocket, и в каждом случае вызывается `rename`/`delete`
- **THEN** операции идут через `SessionOperationsProvider` поверх ACP без обращения к файловой системе клиента, а их доступность определяется набором возможностей текущего соединения

#### Scenario: Набор возможностей зависит от соединения

- **WHEN** на одном соединении агент подтвердил расширение `sessionActions`, а на другом — нет
- **THEN** на первом провайдер сообщает доступность `rename` и `delete`, на втором — нет, и набор пересчитывается при смене поколения соединения

#### Scenario: Удалённая сессия: операции без локального пути

- **WHEN** соединение — WebSocket к удалённому агенту, журнал сессии на удалённом хосте, и вызываются `rename` и `delete`
- **THEN** клиент шлёт только `sessionId`, `cwd` и заголовок/аргументы, не строит локальный путь к журналу; containment и права применяет удалённый агент; запоздавший `session_info_update`/страница `session/list` удалённой сессии гасятся tombstone поколения

#### Scenario: Архив деградирует без расширения

- **WHEN** агент не подтвердил `sessionActions`, и пользователь архивирует сессию
- **THEN** провайдер не шлёт `_codelab/session/archive`, а ставит client-local флаг `archivedLocal` в `SessionOrganizationStore`; архив действует только на этом клиенте

### Requirement: Переименование, архивирование и удаление сессии через kit

`codelab_client_core` SHALL предоставлять в API рабочего пространства операции `renameSession(sessionId, title)`, `archiveSession(sessionId, archived)` и `deleteSession(sessionId)` — операции провайдера по `sessionId` **без загрузки** сессии (design.md D14), применимые к любой сессии из списка, включая фоновую. `SessionView` SHALL нести производные признаки:

- `canRename` — истинно, когда агент подтвердил расширение `sessionActions` (capability acp-protocol-client);
- `canArchive` — истинно при `Ready` (при подтверждённом `sessionActions` архив идёт на агент, иначе деградирует к client-local, capability провайдера); ложно без `Ready`, так как провайдер требует `Ready` и для client-local ветки (design.md D21);
- `canDelete` — истинно, когда агент подтвердил расширение `sessionActions` и сессия не занята ходом так, чтобы удаление было отклонено.

Эти же производные признаки `canRename`/`canArchive`/`canDelete` SHALL нести и строки списка `SessionSummaryView` — чтобы хост строил контекстное меню над **не загруженной** строкой, у которой `SessionView` нет (design.md D21). Для не загруженной строки признаки SHALL равняться `SessionView.can*` загруженной сессии и SHALL выводиться ядром клиента (как `isPinned`/`isArchived`/`isUnread` этой же строки), а не хостом; хост их только отображает (`codelab_client_core/AGENTS.md`). Признаки, зависящие от провайдера (`canRename`, `canDelete`, `canArchive`), SHALL быть ложны, пока соединение не `Ready` (провайдер требует `Ready`, в том числе для client-local архива, design.md D21); при `Ready` `canArchive` истинно всегда (на агенте или client-local). Правило «сессия занята ходом» для `canDelete` SHALL делиться одной функцией между `SessionView` и `SessionSummaryView`, чтобы они не разошлись. Признаки SHALL пересчитываться на каждом поколении соединения.

Публичный `ClientWorkspace.sessionOperations` (возвращающий `SessionOperationsProvider`) SHALL оставаться аксессором провайдера для kit и резолва по профилю (capability «Провайдер session-операций»), но NOT SHALL быть источником доступности пунктов меню: его `capabilities` — живой нереактивный набор, пустой без `Ready`, и не несёт правила занятости для `canDelete`. Источник меню — признаки `can*` строки/`SessionView` (design.md D21).

`renameSession` SHALL слать `_codelab/session/rename` с `cwd` сессии и заголовком, не загружая сессию и не делая её активной. Для **открытой** сессии заголовок в `SessionView` обновляется из живого `session_info_update`. Для **не открытой** сессии живого события нет (проекция агента эмитится только у открытой, agent-runtime), поэтому при успешном ответе kit SHALL применять новый заголовок к элементу списка оптимистично и согласовывать его следующим `session/list` (который перечитывает journal); второго долгоживущего источника истины для заголовка kit NOT SHALL заводить (design.md D1). Страница `session/list`, запрошенная до ответа, но пришедшая после, NOT SHALL откатывать применённое значение — та же защита поколения, что у tombstone удаления.

`archiveSession` при подтверждённом `sessionActions` SHALL слать `_codelab/session/archive` с `cwd` сессии и `archived`, не загружая сессию; признак `isArchived` в `SessionView` для открытой сессии обновляется из `session_info_update`, для не открытой — применяется оптимистично по успешному ответу и согласуется следующим `session/list` (источник истины — агент), без второго долгоживущего источника истины и без отката запоздавшей страницей `session/list`. При неподтверждённом `sessionActions` `archiveSession` SHALL ставить client-local `archivedLocal` в `SessionOrganizationStore` и не слать запрос (design.md D4).

`deleteSession` SHALL слать `_codelab/session/delete` с `cwd` сессии; при успехе сессия SHALL убираться из списка и очищаться из `SessionOrganizationStore` (capability «Организация сессий клиента»); если удаляемая сессия активна, активной SHALL становиться отсутствие сессии (стартовый экран). Ошибку `sessionBusy` kit SHALL возвращать вызывающему, не меняя список.

`renameSession` и `deleteSession` SHALL быть недоступны (возвращать типизированную ошибку без обращения к агенту), если расширение `sessionActions` не подтверждено; `archiveSession` в этом случае SHALL применять client-local деградацию, а не отказывать.

#### Scenario: rename/delete не-загруженной сессии

- **WHEN** в списке есть не загруженная сессия, и вызваны `renameSession(id, "Spike")` и затем `deleteSession(id)`
- **THEN** kit шлёт `_codelab/session/rename` и `_codelab/session/delete` по `sessionId`, сессия при этом не загружается и не становится активной, транскрипт не открывается

После успешного удаления kit SHALL держать `sessionId` удалённой сессии в tombstone текущего соединения, чтобы запоздавшие события её не воскрешали (`AGENTS.md` §9, §12): страница `session/list`, пришедшая после отправки удаления, SHALL NOT возвращать удалённую сессию в список; `session_info_update` или иной `session/update` удалённой сессии SHALL игнорироваться. Tombstone живёт до смены поколения соединения (переподключение/перезапуск агента), после чего список строится заново из `session/list`.

#### Scenario: Поздний апдейт не воскрешает удалённую сессию

- **WHEN** сессия удалена, и затем на том же соединении приходит `session_info_update` или страница `session/list`, содержащая её `sessionId`
- **THEN** сессия не возвращается в список, её строка не появляется снова

#### Scenario: Переименование обновляет заголовок

- **WHEN** вызван `renameSession(sessionId, "Fix reconnect race")` при подтверждённом `sessionActions`
- **THEN** kit шлёт `_codelab/session/rename` по `sessionId`, а заголовок сессии в `SessionView` обновляется из полученного `session_info_update`

#### Scenario: Архивирование идёт на агент при подтверждённом расширении

- **WHEN** вызван `archiveSession(sessionId, true)` при подтверждённом `sessionActions`
- **THEN** kit шлёт `_codelab/session/archive` по `sessionId` без загрузки, а `isArchived` в `SessionView` обновляется из полученного `session_info_update`/следующего `session/list`, не из клиентского хранилища

#### Scenario: Удаление активной сессии показывает отсутствие активной

- **WHEN** вызван `deleteSession` для активной сессии, и агент подтвердил расширение `sessionActions`
- **THEN** сессия исчезает из списка, её запись организации очищается, активной сессии нет

#### Scenario: Архив активной сессии снимает активную

- **WHEN** вызван `archiveSession(sessionId, true)` для активной сессии и операция успешна (на агенте или client-local)
- **THEN** `WorkspaceState.activeSessionId` становится `null` в самом состоянии kit, и снимок восстановления не содержит её как активную; хост не снимает активную сам, а только отображает состояние, поэтому после перезапуска архивная сессия не возвращается активной. Архив неактивной сессии и разархивирование (`archived: false`) `activeSessionId` не меняют

#### Scenario: Удаление занятой сессии возвращает sessionBusy

- **WHEN** `deleteSession` вызван для сессии с идущим ходом
- **THEN** kit возвращает ошибку с `reason: "sessionBusy"`, список сессий не меняется

#### Scenario: Признаки меню доступны для не загруженной строки

- **WHEN** в списке есть не загруженная строка `SessionSummaryView`, и агент подтвердил `sessionActions`
- **THEN** строка несёт `canRename`/`canArchive`/`canDelete`, равные `SessionView.can*` загруженной сессии (с учётом её `status` для `canDelete`), и хост строит меню по ним, не обращаясь к `ClientWorkspace.sessionOperations`

#### Scenario: Признаки провайдера ложны без Ready

- **WHEN** соединение не `Ready` (идёт переподключение), и строка сессии показана в сайдбаре
- **THEN** `canRename`, `canDelete` и `canArchive` строки ложны (провайдер требует `Ready` и для client-local архива), пункт `Pin` доступен; набор пересчитывается при переходе соединения в `Ready`

### Requirement: Организация сессий клиента

`codelab_client_core` SHALL владеть клиентским состоянием организации сессий через порт `SessionOrganizationStore`: на сессию — `pinned` и, как деградация для агентов без `sessionActions`, `archivedLocal`; ключ — identity агента (`ConnectionProfile.id` текущего соединения) плюс `sessionId` (design.md D4, D19). Признак архива при подтверждённом `sessionActions` — состояние сессии на агенте (capability «Провайдер session-операций»), а не поле этого хранилища; `archivedLocal` применяется только когда расширение не подтверждено. Хранилище SHALL персистить состояние между запусками (адаптер — `JsonFileSessionOrganizationStore` из `codelab_client_io`, файл `$CODELAB_HOME/session_organization.json`, атомарная запись, битый файл игнорируется) и SHALL сохранять для закреплённой сессии снимок `{title, cwd, updatedAt}`, чтобы закреплённую, но не подгруженную сессию можно было показать строкой «not loaded» (D7). `SessionView` SHALL отражать `isPinned`, `isArchived` (из признака агента при подтверждённом `sessionActions`, иначе из `archivedLocal`) и производный в памяти `isUnread` (D9); Cubit-ы app эти поля только отображают (`codelab_client_core/AGENTS.md`).

При удалённом проекте kit SHALL работать без постоянного адаптера организации, изолируя состояние в памяти по назначению. Порт `SessionOrganizationStore` — необязательный: когда адаптер не подключён, организация (pin/`archivedLocal`/снимок) живёт только в памяти запуска и не переживает перезапуск; `isPinned`/`isArchived`/`canArchive` при этом работают так же в рамках сессии приложения (persist — забота адаптера). Проброс настоящего адаптера в composition roots — задачи 1.7/1.8 (design.md D19).

Закрепление SHALL выполняться операцией рабочего пространства `setSessionPinned(sessionId, pinned)` (не операцией `SessionOperationsProvider`: pin — client-local состояние, а провайдер — агент-сторонний фасад, design.md D18). `setSessionPinned(id, true)` SHALL ставить `pinned` и сохранять снимок `{title, cwd, updatedAt}` из живой строки списка; `setSessionPinned(id, false)` SHALL снимать `pinned` и очищать снимок.

Строки «not loaded» закреплённых сессий SHALL фильтроваться по выбранному проекту: закреплённая не подгруженная сессия показывается, только если снимок её `cwd` совпадает с `projectDirectory` текущего рабочего пространства; при отсутствии выбранного проекта (`projectDirectory == null`) фильтр не применяется и показываются все закреплённые «not loaded» (так в коде: `project != null && snapshot.cwd != project` — строка отбрасывается).

`isUnread` SHALL выводиться из живого фонового статуса: ход не активной сессии завершился или у неё появился pending approval → `isUnread` истинно; активация сессии его снимает. Персист `isUnread` между запусками SHALL NOT вводиться в этой волне.

Удаление сессии (`deleteSession`) SHALL удалять её запись (`pinned`/`archivedLocal`/снимок) из `SessionOrganizationStore`. Кроме того, после успешного `deleteSession(id)` этот `id` SHALL отсутствовать в любой последующей записи снимка восстановления рабочего пространства — удалённая, но ещё не открытая в этом запуске сессия из снимка прошлого запуска NOT SHALL возвращаться строкой-призраком `notLoaded` после перезапуска (design.md D22). Это персистентный близнец очистки `SessionOrganizationStore`: tombstone поколения живёт в памяти и снимок восстановления не покрывает.

#### Scenario: Удалённая сессия не возвращается снимком восстановления

- **WHEN** в снимке прошлого запуска есть не открытая в этом запуске сессия, пользователь удаляет её `deleteSession`, затем клиент перезапускается
- **THEN** после перезапуска удалённая сессия не показывается строкой `notLoaded`: её `id` не попал в снимок восстановления

#### Scenario: Закрепление переживает перезапуск

- **WHEN** сессия закреплена, клиент перезапущен, и агент на старте ещё не вернул её в первой странице `session/list`
- **THEN** закреплённая сессия показана строкой «not loaded» из снимка `{title, cwd}` хранилища

#### Scenario: Not-loaded закрепления фильтруются по проекту

- **WHEN** выбран проект `A`, а в хранилище есть закреплённые не подгруженные сессии со снимком `cwd` = `A` и `cwd` = `B`
- **THEN** строкой «not loaded» показана только сессия с `cwd` = `A`; при отсутствии выбранного проекта показаны обе

#### Scenario: Непрочитанное снимается при активации

- **WHEN** у фоновой сессии завершился ход (`isUnread` истинно), и пользователь активирует её
- **THEN** `isUnread` этой сессии становится ложным

#### Scenario: Архив на агенте — не клиентский флаг

- **WHEN** сессия архивирована при подтверждённом `sessionActions`
- **THEN** её `isArchived` выводится из признака агента (`session/list`/`session_info_update`), запись `archivedLocal` в `SessionOrganizationStore` не ставится, а запрос `session/delete` не отправляется

#### Scenario: Архив деградирует к client-local без расширения

- **WHEN** агент не подтвердил `sessionActions`, и сессия архивирована
- **THEN** в `SessionOrganizationStore` ставится `archivedLocal`, `isArchived` истинно и персистится только на этом клиенте, `_codelab/session/archive` не отправляется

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

### Requirement: Раннер терминалов профиля
Для удалённого проекта kit SHALL всегда выбирать `NoTerminalRunner` и отключать файловые адаптеры по D3. Следующие правила выбора раннера относятся к остальным профилям.

Резолвер транспорта МОЖЕТ реализовывать `TerminalRunnerSource` и давать раннер терминалов для профиля (design.md change `show-embedded-exec-output`, D6). `ClientWorkspace.connect` и `reconnect` SHALL переводить ответ резолвера в выбор раннера соединения `TerminalRunnerChoice` (capability `acp-terminal-client`, «Раннер терминалов на соединение») и передавать его ядру клиента: раннер резолвера → `ConnectionTerminalRunner`. Для `EmbeddedProfile`, если резолвер раннера не дал, kit SHALL выбирать `NoTerminalRunner` (`terminal: false`) и НЕ SHALL подставлять раннер приложения. Для остальных профилей без раннера резолвера SHALL выбираться `ApplicationTerminalRunner`, как раньше.

#### Scenario: Встроенный профиль с раннером моста
- **WHEN** резолвер встроенного профиля реализует `TerminalRunnerSource` и отдаёт раннер R
- **THEN** соединение объявляет `terminal: true`, и `terminal/create` исполняет R

#### Scenario: Встроенный профиль без раннера
- **WHEN** резолвер встроенного профиля `TerminalRunnerSource` не реализует, а у приложения есть `IoTerminalProcessRunner`
- **THEN** соединение объявляет `terminal: false`, `IoTerminalProcessRunner` для него не вызывается

#### Scenario: Внешний профиль
- **WHEN** профиль stdio, резолвер раннера не даёт
- **THEN** соединение использует раннер приложения и объявляет `terminal: true`, как раньше

### Requirement: Вывод фоновых задач в клиенте
Клиентское ядро (`codelab_client_core`) SHALL вести вывод фоновых задач на машине агента (модель B) в `ClientWorkspace` и публиковать его UI только через `ToolCallView` вызова `exec`, запустившего задачу (design.md change `stream-background-job-output`, D17). UI НЕ SHALL разбирать кадры ACP и расширений; отдельного публичного поля вывода фоновых задач в `SessionView` НЕ SHALL быть.

`ToolCallView` SHALL нести рядом с `terminals` (требование «Вывод терминала в элементе вызова» change `show-terminal-output-in-tool-call`):
- `backgroundOutput` — представление вывода задачи, если кадры вызова несут `_meta.codelab.background` с `kind: "local"`, иначе `null`. Форма — `available` (очищенный текст, `truncated`, статус `running` или `exited` с `exitCode` и `signal` в форме `TerminalStatusView`) или `unavailable` (метка пришла из реплея со `state`, отличным от `running`, и по задаче не принято ни одного `output` и `exit`);
- `canStopBackground` — `true`, только если расширение `background` согласовано, кадры вызова несут `_meta.codelab.background` и задача не известна клиенту как завершённая. Завершённой задача считается: у `kind: "local"` — после принятого `exit`; у `kind: "terminal"` — если снимок терминала вызова имеет статус `exited`, а без снимка — если `state` метки реплея не `running`.

Для вызова только с блоком `terminal` (без `_meta.codelab.background`) `backgroundOutput` SHALL быть `null`, а `canStopBackground` — `false`: показ терминала клиента остаётся требованием change `show-terminal-output-in-tool-call`, а остановка своего терминала в обход агента НЕ SHALL предлагаться.

`ClientWorkspace.stopBackgroundJob(sessionId, toolCallId)` SHALL отправлять `_codelab/background/kill` с `jobId` метки вызова (capability `acp-protocol-client`, «Расширение background на стороне клиента») и возвращать итог или типизированную ошибку; при `canStopBackground == false` запрос НЕ SHALL отправляться.

**Идемпотентность потока агента** — на пару (`sessionId`, `jobId`):
- уведомление неверной формы (`offset` не целое ≥ 0, `text` больше 64 КиБ, нет `jobId`), незнакомой либо закрытой в клиенте сессии или задачи, которой нет в метках вызовов сессии, SHALL игнорироваться с диагностикой без текста;
- часть `text`, уже принятая по `offset`, SHALL отбрасываться, при перекрытии принимается только новый хвост;
- при `offset` больше принятого ранее принятый текст SHALL отбрасываться, представление SHALL получать `truncated: true`, а потоковое состояние очистки SHALL сбрасываться;
- `exit` SHALL применяться один раз; `output` после `exit` SHALL отбрасываться;
- догон после `session/load` SHALL сливаться с уже принятым без удвоения текста; состояние вывода SHALL переживать `session/load` сессии.

**Пределы** — константы change `show-terminal-output-in-tool-call`: текст представления не длиннее 65 536 символов UTF-16, при обрезке первая неполная строка SHALL отбрасываться и ставиться `truncated`; не больше 32 представлений завершённых задач на сессию, при превышении самое раннее удаляется, и его вызов получает `unavailable`. Завершённой для этого предела задача SHALL считаться с первого из событий: принят её `exit` или метка вызова в реплее `session/load` пришла со `state`, отличным от `running`; задача учитывается один раз, порядок — порядок этих событий в клиенте (design.md change `bound-background-job-memory`, D7). Состояние вывода сессии SHALL удаляться при закрытии сессии в клиенте и при `dispose`.

**Публикация.** Изменения вывода SHALL публиковаться не чаще одного раза за 100 мс на сессию (первое после паузы — сразу, остальные — одной публикацией в конце окна); применение `exit` — без ожидания окна. Публикация, в которой изменился только вывод фоновых задач, SHALL давать новый `SessionView` с новым `revision`, но SHALL NOT менять `status`, SHALL NOT делать сессию непрочитанной и SHALL NOT запускать запись снимка восстановления. Таймер окна SHALL отменяться при закрытии сессии и `dispose`.

**Текст.** Текст `backgroundOutput` SHALL строиться по требованию «Очистка текста терминала» change `show-terminal-output-in-tool-call` с сохранением состояния разбора между уведомлениями одной задачи (design.md change `stream-background-job-output`, D20): для уведомлений без пропуска текст SHALL совпадать с очисткой их конкатенации, а незавершённая на конце уведомления последовательность SHALL удерживаться до следующего уведомления и не показываться. Правила очистки SHALL иметь одну реализацию в `codelab_client_core`, общую с очисткой снимков терминалов. Текст НЕ SHALL маскироваться: `SecretRedactor` к выводу фоновой задачи не применяется (решение пользователя 2026-12-13, Q13); `offset` и принятый объём считаются по исходным байтам. Диагностика клиента по этим уведомлениям НЕ SHALL содержать текст вывода.

#### Scenario: Вывод локальной задачи
- **WHEN** кадр вызова `call_5` несёт `_meta.codelab.background: {"jobId": "job_1", "kind": "local"}`, затем приходят `output` с `offset` 0 `hello\n` и 6 `world\n` и `exit` с `state: "exited"`, `exitCode: 0`
- **THEN** `ToolCallView.backgroundOutput` вызова `call_5` — `available` с текстом `hello\nworld\n` и статусом `exited` с `exitCode: 0`, `terminals` пуст, `canStopBackground` — `false` после выхода (фикстура `acp/tool-exec-background-local-stream`, `conformance:client`)

#### Scenario: Дубль, перекрытие и пропуск
- **WHEN** после принятых 12 байт `hello\nworld\n` приходит `output` с `offset` 6 и текстом `world\nagain\n`, затем его повтор, затем `output` с `offset` 40 и текстом `tail\n`
- **THEN** после повтора текст — `hello\nworld\nagain\n` (`again\n` добавлен один раз); после пропуска текст — `tail\n` и `truncated: true`

#### Scenario: Догон после переподключения
- **WHEN** клиент принял 6 байт вывода `job_1`, соединение переподключилось, и после `session/load` агент присылает `output` с `offset` 0 и `hello\nworld\n`
- **THEN** текст представления — `hello\nworld\n` без повтора `hello\n`

#### Scenario: Поздний и чужой вывод
- **WHEN** после `exit` задачи приходит `output` с её `jobId`, а также `output` сессии, которая в клиенте закрыта, и `output` с `jobId`, которого нет в метках вызовов сессии
- **THEN** представления не меняются, диагностика не содержит текста

#### Scenario: Задача терминала клиента
- **WHEN** расширение `background` согласовано, кадр вызова несёт блок `terminal` с `terminalId: "t1"` и `_meta.codelab.background: {"jobId": "job_2", "kind": "terminal"}`, а процесс терминала работает
- **THEN** `ToolCallView.terminals` содержит снимок `t1` по правилам change `show-terminal-output-in-tool-call`, `backgroundOutput` — `null`, `canStopBackground` — `true`; `stopBackgroundJob` отправляет `_codelab/background/kill` с `jobId: "job_2"`; после выхода процесса `canStopBackground` — `false`

#### Scenario: Агент без background
- **WHEN** кадр вызова несёт только блок `terminal`, а `background` не согласован
- **THEN** `terminals` — снимок терминала, `backgroundOutput` — `null`, `canStopBackground` — `false`, и `stopBackgroundJob` запроса не отправляет

#### Scenario: Задача из журнала после session/load
- **WHEN** реплей `session/load` несёт `tool_call` с `_meta.codelab.background: {"jobId": "job_3", "kind": "local", "state": "interrupted"}`, и агент не присылает по ней ни `output`, ни `exit`
- **THEN** `backgroundOutput` вызова — `unavailable`, `canStopBackground` — `false`

#### Scenario: Возврат каретки и последовательность на границе уведомлений
- **WHEN** приходят `output` с текстом `10%\r` и затем с текстом `50%\r100%\n\x1b]0;ti`, затем `tle\x07done\n`
- **THEN** после второго уведомления текст — `100%\n`; после третьего — `100%\ndone\n`; результат совпадает с очисткой конкатенации всех трёх текстов

#### Scenario: Управляющие символы и секреты без маскирования
- **WHEN** процесс печатает строку `Authorization: Bearer abc123`, последовательность OSC 52 записи в буфер обмена и символ U+202E
- **THEN** текст содержит строку `Authorization: Bearer abc123` как есть и не содержит ни последовательности OSC 52, ни U+202E; диагностика не содержит текста строки; `offset` следующего уведомления принимается без пропуска

#### Scenario: Склейка публикаций и непрочитанность
- **WHEN** у неактивной сессии без идущего хода задача модели B за 100 мс получает три `output` после первой публикации
- **THEN** ядро публикует сессию один раз в конце окна со всеми тремя кусками; `revision` растёт, `status` и `isUnread` не меняются, снимок восстановления не пишется

#### Scenario: Предел завершённых задач
- **WHEN** в сессии завершилось 33 задачи модели B
- **THEN** у самой ранней `backgroundOutput` — `unavailable`, у остальных 32 вывод сохранён

#### Scenario: Предел завершённых задач по метке реплея
- **WHEN** клиент принял `output` 33 задач модели B, соединение переподключилось к перезапущенному агенту, и реплей `session/load` несёт метки этих задач со `state: "interrupted"`, а `exit` по ним не приходит
- **THEN** у самой ранней `backgroundOutput` — `unavailable`, у остальных 32 принятый вывод сохранён; последующий `exit` задачи, уже учтённой по метке, не учитывается второй раз (`background_outputs_test.dart`)

### Requirement: Явный удалённый проект

Kit SHALL принимать `remoteCwd` только у внешних `StdioProfile` и `WebSocketProfile`, в том числе через `ProfileDraft`. Отсутствие поля означает прежний выбор папки. Адрес или команда профиля НЕ SHALL включать режим автоматически. Действуют правила абсолютного пути D1. Удалённый stdio SHALL исключать `runInProjectDirectory: true`. При открытии удалённой сессии kit НЕ SHALL передавать её путь локальному процессу, провайдеру рабочей папки, файловому или терминальному адаптеру.

#### Scenario: Два стиля пути

- **WHEN** у проекта `/srv/a b` или `D:\Проекты\app` нет локальной копии
- **THEN** валидатор принимает путь независимо от ОС клиента, в `session/new` и `session/load` приходит исходное значение, а локальных обращений по этому пути нет

#### Scenario: Недопустимая папка

- **WHEN** черновик задаёт пустой, относительный, корневой, UNC или device path, сегмент `..`, управляющий символ или запуск локального процесса в удалённой папке
- **THEN** операция отклонена до доступа к секретам, записи и запуска

#### Scenario: Обычный WebSocket

- **WHEN** профиль без `remoteCwd` указывает на тот же адрес
- **THEN** клиент использует прежние проверки проекта и возможности зарегистрированных адаптеров

### Requirement: Хранилище удалённых профилей

App и CLI SHALL хранить удалённые записи в общем `$CODELAB_HOME/profiles.json` версии 1 с типом `remoteWebSocket` или `remoteStdio`, обязательными `remoteCwd` и `instanceId` по D2. У прежних типов поле `remoteCwd` недопустимо. Формат и семантика локальных записей сохраняются. Перед первым сохранением удалённой записи клиент SHALL предупредить о необходимости совместного обновления CLI и Desktop. Разрешение id, валидация и запись SHALL исключать конфликтующие и неоднозначные профили. Переименование SHALL сохранять режим и папку. Секрет хранится только по ссылке.

#### Scenario: Совместимость

- **WHEN** новый клиент сохраняет удалённый профиль, затем переименовывает и удаляет его
- **THEN** локальные записи сохраняют значения и порядок, повторное чтение до удаления сохраняет параметры и идентификатор экземпляра, прежний декодер отвергает весь файл до удаления последней удалённой записи и снова читает его после удаления

#### Scenario: Ошибка чтения и коллизия

- **WHEN** в файле два профиля с одним удалённым id или не удаётся проверить однозначность из-за ошибки чтения, включая неверную комбинацию полей
- **THEN** нет подключения по этому id, подмены профиля, записи файлов или удаления секрета, диагностика не раскрывает содержимое записи

### Requirement: Граница удалённого назначения

Для удалённой цели `ClientWorkspace` SHALL применять одну папку при старте, листинге каждой страницы, загрузке и действиях по id. Другую папку SHALL отклонять до отправки запроса. Несовпадающие строки списка SHALL отбрасываться с сохранением следующего курсора. При смене назначения с участием удалённой цели kit SHALL изолировать состояние по D4 до передачи данных следующему соединению и НЕ SHALL соединять старые и новые операции по совпадающим id. Локальные снимки, недавние проекты и данные организации НЕ SHALL читаться или изменяться от имени удалённого проекта.

#### Scenario: Повторное использование id

- **WHEN** открыта сессия A, а у нового профиля те же id и путь, но другой адрес, команда или параметры подключения
- **THEN** новый агент не получает `session/load` со старым id, отложенные промпты, решения и данные A, опоздавший ответ не меняет новый список

#### Scenario: Повторное подключение к той же цели

- **WHEN** после обрыва восстановлено соединение того же назначения с поддержкой загрузки
- **THEN** загружаются только сессии этого назначения с его `remoteCwd`, активная первой, реплей не дублируется

#### Scenario: Подмена папки в ответе

- **WHEN** первая страница содержит только чужую папку и следующий курсор
- **THEN** строки не показаны, следующая страница доступна с исходным фильтром, чужая папка не используется в автоматической загрузке или действии по id

#### Scenario: Изоляция локального состояния

- **WHEN** у локального и удалённого проектов совпадают текст пути и id сессии
- **THEN** через удалённое соединение нельзя восстановить локальные вкладки, увидеть локальные закрепления и перезаписать локальный снимок
