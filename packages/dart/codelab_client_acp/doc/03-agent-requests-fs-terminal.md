# Запросы агента: файлы и терминал

В ACP агент не только отвечает клиенту, но и сам шлёт ему запросы: прочитать файл, записать файл, запустить процесс. Эта глава объясняет, как `AcpClientApplication` их принимает, где проверяет, что агент не выходит за рабочую папку сессии, какие ошибки возвращает и как ведёт процессы. Запрос `session/request_permission` разобран в [главе 02](02-connection-and-turns.md#одобрения).

Какие запросы приходят от какого агента (встроенный агент, `codelab-agent` по stdio и WebSocket, чужой агент) и кто принимает решение о разрешении — в [исполнении на клиенте](execution-on-client.md) и в [алгоритме исполнения](../../codelab_agent_core/doc/algorithms/execution-sides.md).

Нормы: спецификации [`acp-fs-client`](../../../../openspec/specs/acp-fs-client/spec.md) и [`acp-terminal-client`](../../../../openspec/specs/acp-terminal-client/spec.md). Обоснование решений — `design.md` изменений [`add-acp-fs-client-support`](../../../../openspec/changes/archive/2026-09-04-add-acp-fs-client-support/design.md) и [`add-acp-terminal-client-support`](../../../../openspec/changes/archive/2026-09-04-add-acp-terminal-client-support/design.md). Протокол — `docs/protocols/acp/protocol/09-File System.md` и `10-Terminal.md`.

## Почему нет одобрения

Корневой [`AGENTS.md`](../../../../AGENTS.md) §10 требует, чтобы опасные действия агента проходили через политику разрешений. Для `fs/*` и `terminal/*` сделано явное исключение: сам ACP делает `session/request_permission` для них необязательным (`MAY`) решением агента, а не шагом клиента. Поэтому клиент не вводит собственный гейт одобрения.

Вместо одобрения обязательно ограничение: `path` и `cwd` из запроса должны лежать внутри рабочей папки активной сессии. Выход наружу отклоняется как ошибка протокола до выполнения операции. Это единственный рубеж клиента для этих методов; жёсткие ограничения самого агента (например, `BoundedEnv` у агента CodeLab) он не заменяет. Подробно — [`permissions.md`](../../../../docs/architecture/permissions.md), раздел «Исключение: ACP client-side `fs/*` и `terminal/*` методы».

## Какие методы принимает ядро

Диспетчер входящих сообщений — `_handleInboundMessage`. Для методов агента он вызывает обработчик без ожидания (`unawaited`): ответ уходит, когда обработчик закончит.

| Метод | Обработчик | Порт | Условие объявления в `initialize` |
|---|---|---|---|
| `fs/read_text_file` | `FsRequestHandler.handleRead` | `TextFileReader` | `fs.readTextFile` |
| `fs/write_text_file` | `FsRequestHandler.handleWrite` | `TextFileWriter` | `fs.writeTextFile` |
| `terminal/create` | `TerminalRequestHandler.handleCreate` | `TerminalProcessRunner` | `terminal` |
| `terminal/output` | `TerminalRequestHandler.handleOutput` | `TerminalProcessHandle` | `terminal` |
| `terminal/wait_for_exit` | `TerminalRequestHandler.handleWaitForExit` | `TerminalProcessHandle` | `terminal` |
| `terminal/kill` | `TerminalRequestHandler.handleKill` | `TerminalProcessHandle` | `terminal` |
| `terminal/release` | `TerminalRequestHandler.handleRelease` | `TerminalProcessHandle` | `terminal` |
| любой другой запрос | `_rejectUnsupportedRequest` | — | — |

Запрос неизвестного метода получает `-32601 Method not found` с тем же `id`, потому что JSON-RPC требует ответ на каждый запрос, а молчание оставило бы агента ждать вечно. В журнал и диагностику попадает только метод и id: параметры чужого запроса могут содержать секреты. Неизвестное уведомление (нет `id`) игнорируется без ответа.

Если порт не передан хосту, возможность не объявляется в `initialize`, а пришедший всё же запрос получает `-32603 Internal error` с текстом вида «fs/read_text_file is not supported by this client.».

## Где проверяется рабочая папка

Проверка — функция `resolveWithinWorkingDirectory(path:, workingDirectory:)` из `domain/fs_access.dart`. Алгоритм:

1. Корень (`AcpSession.cwd`) и путь нормализуются `package:path` (`.`, `..`, повторные разделители).
2. Путь допустим, если он равен корню или начинается с корня плюс разделитель. Разделитель в конце важен: корень `/work/demo` не пропускает `/work/demo-evil/x`.
3. Иначе бросается `PathOutsideWorkingDirectoryFailure`. Иначе возвращается нормализованный путь, и именно он передаётся порту.

Вызывают её обработчики `fs/read_text_file`, `fs/write_text_file` (поле `path`) и `terminal/create` (поле `cwd`, если оно задано; без него процесс стартует в `cwd` сессии). Запрос к порту идёт только после проверки.

Результаты функции на реальном прогоне (`resolveWithinWorkingDirectory` вызвана напрямую):

```text
/work/demo/src/a.dart          | корень /work/demo   -> /work/demo/src/a.dart
/work/demo                     | корень /work/demo   -> /work/demo
/work/demo/./src/../a.dart     | корень /work/demo   -> /work/demo/a.dart
/work/demo/../etc/passwd       | корень /work/demo   -> вне корня
/work/demo-evil/x              | корень /work/demo   -> вне корня
/etc/passwd                    | корень /work/demo   -> вне корня
src/a.dart                     | корень /work/demo   -> вне корня
/anything                      | корень /          -> /anything
```

```mermaid
sequenceDiagram
  participant agent as Агент
  participant core as Ядро клиента
  participant port as Порт файлов
  agent->>core: fs/read_text_file
  core->>core: найти сессию, resolveWithinWorkingDirectory
  alt путь внутри рабочей папки
    core->>port: readText
    port-->>core: текст
    core-->>agent: result content
  else путь снаружи
    core-->>agent: error -32602
    Note over core: диагностика warning, порт не вызван
  end
```

### Ошибки, которые видит агент

Все ответы-ошибки строятся через `_sendAcpMethodError`. Коды — стандартные коды JSON-RPC и `-32002` из схемы ACP (`17-Schema.md`, `resource_not_found`).

| Ситуация | Ответ агенту | Что делает ядро |
|---|---|---|
| Сессия неизвестна ядру (`fs/*`, `terminal/create`) | `-32602 Invalid params`, «Unknown session» | порт не вызывается |
| Путь или `cwd` вне рабочей папки | `-32602 Invalid params`, «Path … is outside the session working directory …» | диагностика `warning` (`application.fs` / `application.terminal`); порт не вызывается |
| `fs/read_text_file`: файла нет (`FsNotFoundFailure`) | `-32002 Resource not found` | агент по коду понимает, что файл нужно создать |
| Сбой ввода-вывода порта (`FsIoFailure`) | `-32603 Internal error` с текстом отказа | — |
| Неизвестный терминал (`UnknownTerminalFailure`) | `-32602 Invalid params`, «Unknown terminal …» | — |
| Процесс не стартовал (`TerminalStartFailure`) | `-32603 Internal error` с текстом отказа | — |
| Любое другое исключение | `-32603 Internal error`, текст вида `Failed to read file: …` с описанием исключения | диагностика `error` |
| Порт не передан | `-32603 Internal error`, «… is not supported by this client.» | — |

Реальные кадры (сессия с рабочей папкой `/work/demo`):

```text
A→C {"jsonrpc":"2.0","id":120,"method":"fs/read_text_file","params":{"sessionId":"sess-1","path":"/work/demo/README.md"}}
C→A {"jsonrpc":"2.0","id":120,"result":{"content":"# foo\n"}}

A→C {"jsonrpc":"2.0","id":124,"method":"fs/read_text_file","params":{"sessionId":"sess-1","path":"/work/demo/../etc/passwd"}}
C→A {"jsonrpc":"2.0","id":124,"error":{"code":-32602,"message":"Invalid params","data":{"kind":"invalidAcpParams","message":"Path \"/work/demo/../etc/passwd\" is outside the session working directory \"/work/demo\".","method":"fs/read_text_file"}}}

A→C {"jsonrpc":"2.0","id":2,"method":"fs/read_text_file","params":{"sessionId":"s1","path":"/work/demo/none.txt"}}
C→A {"jsonrpc":"2.0","id":2,"error":{"code":-32002,"message":"Resource not found","data":{"kind":"resourceNotFound","message":"No such file: /work/demo/none.txt"}}}

A→C {"jsonrpc":"2.0","id":1,"method":"fs/write_text_file","params":{"sessionId":"s1","path":"/work/demo/a.txt","content":"x"}}
C→A {"jsonrpc":"2.0","id":1,"result":{}}
```

Неабсолютный путь (`README.md` вместо `/work/demo/README.md`) до проверки рабочей папки не доходит: модели `codelab_acp_protocol` требуют абсолютный путь и отклоняют запрос при разборе. Агент получает `-32603 Internal error` с текстом «Failed to read file: … path must be a non-empty absolute path.» Так ядро отвечает сейчас: ошибка в параметрах приходит как внутренняя (`-32603`), а не как `-32602`.

### Запрос и обрыв соединения

Клиент выполняет `fs/*` и отвечает на него только в пределах соединения, из которого пришёл запрос:

- **Запрос дошёл после обрыва.** Транспорт после сбоя (например, после строки не в формате JSON) может доставлять кадры дальше. Такой запрос отбрасывается до разбора параметров и обращения к порту: файл не читается и не меняется, ответа нет.
- **Обрыв, новое соединение или `dispose` во время операции.** Начатое чтение или запись не прерывается, но ни результат, ни ошибка агенту не отправляются.

В обоих случаях в журнал идёт `event_ignored` с методом и id запроса, без пути и содержимого. По полю `kind` видно, мог ли измениться файл: `fs_request` — к файлу не обращались, `fs_response` — операция уже началась. `reason` — `connection_lost` при обрыве без нового соединения, `stale_generation` после смены соединения или закрытия ядра. После переподключения запросы нового соединения выполняются как обычно.

### Что проверка не покрывает

- **Символические ссылки.** Проверка лексическая: пакет не использует `dart:io`, поэтому ссылку внутри рабочей папки, указывающую наружу, он не разрешает. Адаптер `IoTextFileIo` читает и пишет по полученному пути, ссылки следует ОС. Это принятый остаточный риск (раздел Risks в `design.md` `add-acp-fs-client-support`).
- **Команда процесса.** Ограничен только `cwd` процесса. Команда, аргументы и переменные окружения из `terminal/create` ядро не проверяет: запущенный процесс может обращаться к любым файлам, которые доступны пользователю. Фильтрация `env` и список запрещённых команд в design помечены как открытые вопросы.
- **Сама рабочая папка.** `AcpSession.cwd` берётся из команды хоста (`CreateSessionCommand.cwd`, `LoadSessionCommand.cwd`) без проверки: корень `/` пропускает любой абсолютный путь, а относительный корень отклоняет все запросы. Хост отвечает за то, чтобы папка была настоящей рабочей папкой проекта.
- **Платформа.** Сравнение идёт по строкам после нормализации в стиле платформы (`package:path`), регистр не приводится. Тесты пакета проверяют только posix-пути.

## Терминал

В отличие от `fs/*`, терминал — процесс с жизненным циклом. `terminal/create` возвращает `TerminalId` сразу, не дожидаясь конца команды, а остальные методы адресуются к этому идентификатору.

### Реестр процессов

Процессами владеет `TerminalRequestHandler` (`application/terminal_request_handler.dart`), его создаёт ядро. Он держит реестр `_terminals`: сессия → `TerminalId` → `TerminalProcessHandle`. Идентификатор строится из id JSON-RPC запроса `terminal/create`: запрос с `id` 11 даёт `term-11`. Терминал ищется по паре (сессия, идентификатор): чужая сессия или освобождённый идентификатор дают одну и ту же ошибку «Unknown terminal».

`TerminalProcessState` — два состояния, `running` и `exited`. Состояния «убит» и «освобождён» не заведены сознательно (корневой [`AGENTS.md`](../../../../AGENTS.md) §8, не набор булевых флагов): `kill` переводит `running` в `exited`, а `release` просто удаляет идентификатор из реестра.

```mermaid
stateDiagram-v2
  state "id удалён из реестра" as released
  [*] --> running: "terminal/create"
  running --> exited: "выход процесса или terminal/kill"
  running --> released: "terminal/release"
  exited --> released: "terminal/release"
  released --> [*]
```

Схема показывает жизнь одного `TerminalId`. После `released` идентификатор недействителен для всех методов, как будто его не было.

Выход по сигналу в схеме ACP — это `exitCode` равный `null` и `signal` с именем (`SIGTERM`). Адаптер обязан выдерживать этот инвариант: ядро поля не правит.

### Чей раннер исполняет терминалы соединения

Раннер процессов обычно один на приложение: его передают конструктору `AcpClientApplication(terminalProcessRunner:)`. Встроенному агенту такой раннер не подходит: `IoTerminalProcessRunner` по умолчанию наследует окружение приложения, а в нём лежат переменные, из которых конфигурация подставляет ключи провайдеров. Поэтому раннер выбирается ещё и на соединение:

```dart
await application.connect(
  transport,
  terminal: ConnectionTerminalRunner(bridgeRunner),
);
```

`TerminalRunnerChoice` — закрытая иерархия из трёх вариантов (барель экспортирует её рядом с `TerminalProcessRunner`):

| Вариант | Что значит |
|---|---|
| `ApplicationTerminalRunner` | раннер конструктора; значение по умолчанию. Раннера нет — терминалов у соединения нет |
| `ConnectionTerminalRunner(runner)` | свой раннер соединения вместо раннера конструктора |
| `NoTerminalRunner` | соединение без терминалов, даже если раннер конструктора есть |

Выбор передают `AcpClientApplication.connect(transport, terminal: …)` и `ReconnectCommand(terminal: …)`; `AgentBackend.connect` принимает тот же параметр. Правила:

- **Поколение.** Раннер действует на время одного поколения соединения и меняется вместе с транспортом ([гонки](#завершение-процессов-и-гонки)). `terminal/create` использует раннер поколения, в котором пришёл запрос; поздний запрос прежнего агента отбрасывается до раннера, процесс нового раннера для него не стартует.
- **Объявление.** `clientCapabilities.terminal` в `initialize` равно «у выбора поколения есть раннер». От того же зависит `_meta.codelab.terminalEvents` ([расширение ниже](#поток-вывода-для-агента-terminalevents)): оно объявляется, только когда у поколения есть раннер.
- **Пара «раннер и без терминалов» невозможна:** три варианта — одно значение.

Кто выбирает: `ClientWorkspace` из `codelab_client_core` по профилю и `TerminalRunnerSource` резолвера ([глава 3 `codelab_client_core`](../../codelab_client_core/doc/03-connection.md#раннер-терминалов-профиля)). Встроенный профиль без раннера от резолвера получает `NoTerminalRunner`: агент тогда исполняет команды сам.

### Обмен

```mermaid
sequenceDiagram
  participant agent as Агент
  participant core as Ядро клиента
  participant runner as Порт процессов
  agent->>core: terminal/create
  core->>core: resolveWithinWorkingDirectory для cwd
  core->>runner: start
  runner-->>core: TerminalProcessHandle
  core-->>agent: terminalId
  agent->>core: terminal/wait_for_exit
  Note over core: ответ уходит после выхода процесса
  agent->>core: terminal/output
  core-->>agent: output, truncated, exitStatus
  agent->>core: terminal/release
  core->>runner: kill и удалить id
  core-->>agent: пустой result
```

Реальные кадры (сессия `sess-1`, рабочая папка `/work/demo`, процесс подменён `FakeTerminalProcessRunner`):

```text
A→C {"jsonrpc":"2.0","id":11,"method":"terminal/create","params":{"sessionId":"sess-1","command":"dart","args":["test"]}}
C→A {"jsonrpc":"2.0","id":11,"result":{"terminalId":"term-11"}}

A→C {"jsonrpc":"2.0","id":12,"method":"terminal/create","params":{"sessionId":"sess-1","command":"ls","cwd":"/tmp"}}
C→A {"jsonrpc":"2.0","id":12,"error":{"code":-32602,"message":"Invalid params","data":{"kind":"invalidAcpParams","message":"Path \"/tmp\" is outside the session working directory \"/work/demo\".","method":"terminal/create"}}}

C→A {"jsonrpc":"2.0","id":13,"result":{"output":"ok\n","truncated":false}}
C→A {"jsonrpc":"2.0","id":14,"result":{"exitCode":0}}
C→A {"jsonrpc":"2.0","id":15,"result":{}}
C→A {"jsonrpc":"2.0","id":16,"error":{"code":-32602,"message":"Invalid params","data":{"kind":"invalidAcpParams","message":"Unknown terminal \"term-11\".","method":"terminal/output"}}}
```

Первый запрос стартовал процесс с `cwd` сессии `/work/demo`: у `terminal/create` без поля `cwd` рабочая папка сессии подставляется. Ответы с `id` 13–16 относятся к `terminal/output`, `terminal/wait_for_exit`, `terminal/release` и повторному `terminal/output` после освобождения.

### `kill` и `release`

| Метод | Что делает | Идентификатор после вызова |
|---|---|---|
| `terminal/kill` | завершает процесс команды вместе с потомками, ответ пустой | остаётся: агент ещё читает вывод |
| `terminal/release` | завершает процесс команды вместе с потомками и удаляет идентификатор | недействителен |

«Завершает» значит: дерево процессов команды получает `SIGTERM`, общий срок 2 с и `SIGKILL` выжившим. Так команда вроде `npm run dev` или `sh -c "server & wait"` не оставляет внуков у init. Как дерево находится и завершается — в [`codelab_process`](../../codelab_process/doc/01-algorithm.md); `IoTerminalProcessRunner` ([`codelab_client_io`](../../codelab_client_io/README.md)) пишет итог событием `terminal_process_tree_terminated`. Раннер встроенного агента останавливает дерево так же (через мост), только срок задаёт запуск.

`kill` вышедшего процесса — не ошибка, а пустая операция (атомарность относительно естественного выхода). Агент по ACP обязан вызвать `terminal/release`, когда терминал больше не нужен.

### Снимок вывода для отображения

Реестр `_terminals` — протокольное состояние: после `terminal/release` идентификатор недействителен. Но ACP просит клиента показывать вывод встроенного терминала и после освобождения. Поэтому ядро ведёт рядом отдельные снимки `TerminalOutput` и публикует их в `AcpSession.terminals` (`Map<TerminalId, TerminalOutput>`). Снимок не выводится из ходов; создаёт и заменяет его только `AcpClientApplication`.

| Поле `TerminalOutput` | Смысл |
|---|---|
| `terminalId` | идентификатор терминала в сессии |
| `text` | хвост вывода, не длиннее 65 536 символов UTF-16 (`terminalOutputTailLimit`); при обрезке первая неполная строка отброшена |
| `truncated` | начало вывода не показано: адаптер отбросил его (`outputByteLimit`), хвост прочитан не с начала буфера (`cut` у `outputTail`) или хвост обрезан до 65 536 символов |
| `state` | тот же `TerminalProcessState`: `running` или `exited` |
| `released` | `terminal/release` выполнен; снимок остаётся |
| `shownIn` | `Map<ToolCallId, PromptTurnId>`: вызов, чей живой кадр встроил терминал, и ход этого кадра |

Жизнь снимка:

1. `terminal/create` создаёт снимок (`running`, пустой текст) до ответа агенту и подписывается на `TerminalProcessHandle.changes`.
2. Живой кадр `tool_call` или `tool_call_update` с блоком `terminal` в `content` записывает в `shownIn` пару «`toolCallId` → ход кадра». Идентификаторы `toolCallId` и `terminalId` не уникальны во времени (после reconnect нумерация идёт заново), а идентификатор хода уникален в экземпляре приложения, поэтому строка реплея с тем же `toolCallId` и `terminalId`, но из другого хода, вывод нового процесса не показывает. Реплей `session/load` снимки не привязывает: `terminalId` не уникален во времени, и строка из истории не должна показать вывод нового процесса с тем же идентификатором. Блок с неизвестным `terminalId` снимка не создаёт, в журнал идёт `terminal.output.unbound`.
3. Сигналы `changes` помечают снимок изменённым. Публикации склеиваются: первая идёт сразу, следующие в пределах окна `terminalOutputInterval` (параметр конструктора `AcpClientApplication`, по умолчанию 100 мс, `defaultTerminalOutputInterval`) уходят одной публикацией в конце окна. Выход процесса и `terminal/release` публикуются сразу. При обновлении ядро читает `handle.outputTail(terminalOutputReadLimit)` — не больше 256 KiB (`terminalOutputReadLimit` = 4 × `terminalOutputTailLimit`), режет результат до 65 536 символов с началом на границе строки и ставит `truncated` = `handle.truncated` или `cut` хвоста или обрезка до 65 536. Полный `output` снимок не читает, поэтому стоимость обновления не растёт вместе с буфером процесса, запущенного без `outputByteLimit`.
4. `terminal/release` помечает снимок `released`. Освобождённых снимков не больше 32 на сессию (`maxReleasedTerminalOutputs`): при превышении удаляется самый ранний, а строки его вызовов показывают, что вывод недоступен.
5. `session/load` удаляет освобождённые снимки сессии и снимает привязки у остальных. Успешный `_codelab/session/delete` (поколение соединения не сменилось) удаляет все снимки сессии, её подписки и таймер окна, не публикуя сессию. Новый `connect` или `reconnect` и `dispose` удаляют все снимки, подписки и таймеры окон. В журнал идёт `terminal.output.dropped` (число и причина, без текста вывода) — для `session/load`, предела и нового соединения; удаление сессии и `dispose` не журналируются. Запуск и закрытие потока пишутся debug-событиями `terminal.stream.started` и `terminal.stream.closed` (`session_id`, `terminal_id`, у закрытия `reason`: `exit` или `stopped`; без текста вывода). Имя `stream` из `_meta` принимается не длиннее 64 символов, иначе поток не просят.

Событие процесса прежнего соединения снимок нового не трогает: обработчик обновляет запись, только если в реестре снимков лежит тот же объект. Если процесс убит при обрыве соединения, снимок остаётся и показывает итог выхода.

В тесте окно склейки убирают параметром `terminalOutputInterval: Duration.zero`.

### Поток вывода для агента (`terminalEvents`)

Расширение CodeLab `terminalEvents` (change `stream-background-job-output`, D4) избавляет агента от опроса `terminal/output`: клиент сам присылает приращения вывода и выход процесса. Расширение работает, только если выполнены три условия сразу: у клиента есть `TerminalProcessRunner` (тогда `initialize` объявляет `terminal: true` и ключ `_meta.codelab.terminalEvents` с `version: 1`, `codelabClientExtensionsMetaFor(terminal: true)`; `showBackgroundOutput` на него не влияет), агент подтвердил ключ в ответе `initialize` (`CodelabExtensions.terminalEvents`) и `terminal/create` несёт `_meta.codelab.terminalEvents.stream` — непустую строку с именем потока. Иначе поток не включается, а терминал работает по прежним правилам.

```mermaid
sequenceDiagram
  participant agent as Агент
  participant core as Ядро клиента
  participant runner as Порт процессов
  agent->>core: terminal/create (stream)
  core->>runner: start
  core-->>agent: terminalId
  core->>runner: outputSince(курсор, 64 КиБ)
  core-)agent: _codelab/terminal/output {offset, text}
  Note over core: окно 50 мс: следующий output по таймеру
  core->>runner: outputSince(курсор, 64 КиБ)
  core-)agent: _codelab/terminal/output
  runner-->>core: процесс вышел, вывод дочитан
  core-)agent: _codelab/terminal/exit {outputBytes, exitStatus}
```

Как работает отправитель (`TerminalOutputRegistry` в `application/terminal_output_registry.dart`, запись реестра снимков `TerminalOutputEntry`):

- **Один владелец сигналов.** Отдельной подписки на `changes` нет: поток живёт на той же подписке, что и снимок вывода для отображения, поэтому подписку отменяют вместе `reconnect` (новое соединение) и `dispose`. `terminal/release` подписку на `changes` не отменяет: он только закрывает поток (снимок остаётся для отображения и обновляется, пока его не вытеснят).
- **Курсор.** Запись хранит `sent` — абсолютную позицию первого неотправленного байта. Копии вывода у отправителя нет: каждый шаг читает `handle.outputSince(sent, terminalStreamMaxBytes)` (не больше 65 536 байт) и шлёт один `output` с `offset` и `text`. Курсор сдвигается на `to` — позицию конца прочитанного, которую отдаёт порт (позиции — байты нормализованного вывода, см. ниже).
- **Окно объединения.** После отправленного куска открывается окно `defaultTerminalStreamInterval` (50 мс): сигналы внутри него ничего не шлют, а таймер конца окна перечитывает вывод сам. Фабрика таймера — параметр конструктора `terminalStreamTimer` (по умолчанию `Timer.new`; тесты подставляют ручной таймер).
- **Порядок «ответ, output, exit».** Поток включается после того, как ответ на `terminal/create` передан транспорту; от регистрации терминала до этой точки нет `await`, поэтому сигнал процесса не обгоняет ответ. Вывод, накопленный до ответа, уходит первым шагом.
- **Выход.** Когда процесс вышел и весь вывод дочитан, уходит один `exit`: `outputBytes` — полный объём вывода, `exitStatus` — код или сигнал. После него поток закрыт.
- **Пропуск.** Если буфер `outputByteLimit` вытеснил неотправленное, `outputSince` начинает с начала буфера, и `offset` оказывается больше курсора: агент видит пропуск и сам ставит заметку о потере.
- **Закрытие.** `exit`, `terminal/release`, обрыв соединения (переход в «отключено» или «сбой» — без ожидания нового соединения), вытеснение освобождённого снимка, `session/load` (только у освобождённых записей; живые терминалы продолжают поток), удаление сессии, новое соединение и `dispose` закрывают поток и снимают таймер. После обрыва уведомления `_codelab/terminal/*` не отправляются и ложной диагностики сбоя отправки нет; снимки вывода остаются для отображения. Сигнал прежнего соединения (другое поколение) или закрытого ядра отбрасывается.
- **Сбой отправки** не роняет обработку сигнала процесса: пишется диагностика `error` (`application.terminal`, `Failed to send _codelab/terminal/output.` без текста вывода).

Метод ядра `terminal/output` остаётся доступным и при потоке: агент может запросить его в любой момент.

### Завершение процессов и гонки

Процесс не должен пережить соединение или закрытие приложения. Ядро завершает все процессы реестра в двух случаях:

- автомат соединения перешёл в `disconnected` или `failed` (`_transitionConnection`): обрыв, новый `connect` или `reconnect` поверх прежнего;
- вызван `dispose`.

В обоих случаях `TerminalRequestHandler._killAll` сначала очищает реестр один раз, запускает все `kill()` параллельно, пишет в журнал `terminal_processes_killed` (число и причина, без команд и путей) и ждёт завершения. Сбой одного `kill()` изолирован (`_killIsolated`): остальные процессы он не останавливает.

Три гонки закрыты явно:

1. **`terminal/create` против `dispose` или смены соединения.** Запрос, пришедший уже после обрыва (состояние `failed`/`disconnected`), отбрасывается до старта (`kind: terminal_create_request`). Старт процесса асинхронный. Если за это время ядро закрыто, поколение сменилось или соединение оборвалось, процесс завершается, в реестр не попадает, ответ не отправляется, в журнал идёт `event_ignored` с `kind: terminal_create_result`. Если старт после обрыва закончился ошибкой, она агенту тоже не отправляется: в журнал идёт `event_ignored` с `kind: terminal_response` и `reason: connection_lost`. Стартующие `terminal/create` ядро ждёт в `dispose`, чтобы процесс не осиротел.
2. **Ответ старому соединению.** `terminal/wait_for_exit`, `kill` и `release` ждут процесс, и за это время соединение может смениться. У нового агента нумерация id начинается заново, и ответ старого запроса подменил бы результат чужого. `_sendOperationResponse` сверяет поколение и не отправляет устаревший ответ. Обрыв без переподключения (`failed`/`disconnected` на том же транспорте) поколение не меняет, поэтому обработчик ещё и запоминает счётчик потерь соединения на момент запроса: если счётчик вырос, пока ждали процесс, ответ (в том числе ошибка) не отправляется, а в журнал идёт `event_ignored` с `reason: connection_lost`, методом и id запроса. Ложной диагностики об ошибке отправки в мёртвый транспорт нет. Запрос `output`/`wait_for_exit`/`kill`/`release`, чей кадр дождался в очереди уже после обрыва, отбрасывается до обработки (как `terminal/create`), с тем же `reason: connection_lost`. Смена поколения или закрытие ядра пишут `reason: stale_generation`.
3. **`release` против `reconnect`.** После `kill()` идентификатор из реестра удаляется только если в нём всё ещё тот же `handle`: за это время новый агент мог создать процесс с тем же `TerminalId`.

### Что обязан делать адаптер

Контракт `TerminalProcessHandle` и `TerminalProcessRunner` (`domain/terminal_access.dart`) — это то, что реализует [`IoTerminalProcessRunner`](../../codelab_client_io/doc/README.md):

- `output` — весь накопленный вывод, объединённый stdout и stderr; при `outputByteLimit` обрезается с начала по границе символа UTF-8, а `truncated` сообщает, была ли обрезка;
- `state` — `running` или `exited`; при выходе по сигналу `exitCode` равен `null`, а `signal` — имя (`SIGTERM`) или `SIG<n>`;
- `changes` — поток-сигнал «вывод дописан или процесс вышел» без данных: broadcast, сигнал на каждую порцию stdout/stderr и на выход. Поток закрывается только после выхода процесса и дочитывания вывода, к последнему сигналу `state` уже `exited`; подписчик, пришедший позже, сразу получает `done`. Подписчик по сигналу читает `outputTail`, `truncated` и `state` того же handle, поэтому обрезка остаётся у адаптера;
- `outputTail(maxBytes)` возвращает запись `({String text, bool cut})`: не больше `maxBytes` последних байт текущего буфера (уже обрезанного по `outputByteLimit`), декодированных как `output`. Если начало попало на байт продолжения UTF-8, оно сдвигается вперёд до границы символа, поэтому байт может быть чуть меньше `maxBytes`. `cut` равен `true`, когда начало буфера в результат не вошло; буфер не длиннее `maxBytes` даёт `output` и `cut: false`. `cut` не заменяет `truncated`: `truncated` говорит, что адаптер сам отбросил начало (`terminal/output`), `cut` — что это чтение не взяло начало. `maxBytes < 1` — `ArgumentError`. Стоимость адаптера должна зависеть от `maxBytes`, а не от размера буфера, а чтение не меняет буфер. Полный `output` нужен только для `terminal/output`;
- `outputSince(offset, maxBytes)` возвращает запись `({int from, int to, String text, int total})` — чтение вывода с абсолютной байтовой позиции, нужное потоку `terminalEvents`. Все позиции — байты **нормализованного** UTF-8: адаптер декодирует каждый пайп (stdout и stderr по отдельности) потоковым `Utf8Decoder(allowMalformed: true)` при записи в буфер, неверные байты становятся U+FFFD (3 байта), а символ, разрезанный между чанками пайпа, ждёт продолжения и в вывод не попадает до дописывания; при закрытии пайпа и не позже выхода процесса остаток сбрасывается как U+FFFD. `total` — полный объём такого вывода, он не уменьшается при усечении по `outputByteLimit`. `from` — запрошенный `offset`, а если эти байты уже вытеснены, начало буфера; позиция выравнивается вперёд до границы символа. `text` — целые символы, не больше `maxBytes` байт; `to` — конец прочитанного: `to == from + utf8.encode(text).length` и `to <= total`. `offset` за концом даёт `text: ''` и `from == to == total`. `offset < 0` или `maxBytes < 1` — `ArgumentError`. Чтение не меняет буфер, `output` и `truncated`; стоимость адаптера должна зависеть от `maxBytes`, а не от размера буфера;
- `waitForExit()` завершается после выхода, сразу — если процесс уже вышел;
- `kill()` завершает процесс команды и его потомков: `SIGTERM`, а если они не вышли, `SIGKILL` выжившим; `Future` завершается не позже чем через ~3 с (общий срок дерева 2 с плюс остаток бюджета чтения таблицы процессов; срок задаёт запуск: у раннера хоста моста — около 2,5 с); для вышедшего процесса — пустая операция; параллельные вызовы делят одно завершение;
- не стартовавший процесс — `TerminalStartFailure`, а не общее исключение.

Для чтения и записи файлов контракт проще: `TextFileReader.readText({path, line, limit})` и `TextFileWriter.writeText({path, content})`. Нет файла — `FsNotFoundFailure` (только при чтении), любой другой сбой — `FsIoFailure`. Путь адаптер получает уже нормализованным и проверенным; повторно рабочую папку он не проверяет. Реализация на `dart:io` — `IoTextFileIo` в [`codelab_client_io`](../../codelab_client_io/doc/README.md); пример адаптера в памяти для тестов — в [рецептах](04-testing-extending-troubleshooting.md#рецепт-порт-файлов-в-памяти).

## Что логируется

Каждый шаг пишется в диагностику (`DiagnosticEntry`, источники `application.fs` и `application.terminal`) и в журнал:

| Событие | Уровень | Что в записи |
|---|---|---|
| успешная запись `fs/write_text_file` | `info` | id сессии и запроса; путь и содержимое не пишутся |
| `terminal/create` выполнен | `info` | сессия, `terminalId`, `command` (программа), `cwd`; без `args` и `env` |
| отказ по рабочей папке | `warning` | id запроса |
| сбой обработчика | `error` | причина по политике payload |
| массовое завершение процессов | `info` | число и причина `connection_closed` или `dispose` |
| сбой отправки `_codelab/terminal/output` или `exit` | `error` | метод; текст вывода не пишется |

Запись `terminal/create` содержит программу (`command`) и `cwd`, но не `args` и не `env`: одобрения у клиента нет, а агент кладёт в `args` оболочки всю команду модели (`-c 'TOKEN=… ./deploy'`), и `SecretRedactor` ловит только известные шаблоны секретов. Поэтому аргументы не пишутся и не маскируются, и это правило действует для любого агента ([`AGENTS.md`](../../../../AGENTS.md) §16, `observability.md` §12). Полный запрос `terminal/create` виден только в трассе протокола по политике payload. Содержимое файлов в журнал не попадает; сырые данные в диагностику идут только при политике `full` (см. [обзор](01-overview.md#наблюдаемость-кадры-диагностика-журнал)).

## Где смотреть тесты

| Файл | Что проверяет |
|---|---|
| `test/fs_access_test.dart` | чтение, запись, выход за папку, `-32002`, сбой порта, обрыв во время операции |
| `test/application/fs_request_after_disconnect_test.dart` | `fs/*`, дошедший после обрыва: порт не вызван, ответа нет, `event_ignored`; случай на настоящем WebSocket |
| `test/terminal_access_test.dart` | весь жизненный цикл `terminal/*`, `outputByteLimit`, завершение при обрыве |
| `test/application/terminal_stale_response_test.dart` | ответ только в соединение запроса, сбой журнала при завершении |
| `test/application/terminal_response_after_disconnect_test.dart` | `output`/`wait_for_exit`/`kill`/`release` после обрыва без переподключения: ответа нет, `event_ignored` |
| `test/application/terminal_late_create_after_disconnect_test.dart` | `create` и обрыв: поздний процесс завершён, ошибка запуска не отправлена, кадр из очереди не запускает процесс |
| `test/application/dispose_shutdown_test.dart` | `dispose`, `connect` и `reconnect` во время старта процесса |
| `test/unsupported_agent_requests_test.dart` | `-32601` на неизвестный метод |
