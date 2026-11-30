## Why

Change [`redesign-protocol-pane`](../redesign-protocol-pane/design.md) (D3, «Текст ошибки агента»; реализация — PR #457, ветка `feature/agent-error-text-metadata-only`) признал текст ответа-ошибки агента (`JsonRpcError.message`, `data`) payload. При базовой политике `ProtocolPayloadPolicy.metadataOnly` этот текст больше не попадает в диагностику и журнал. После него в журнале release-сборки остались два неясных места.

1. **stderr внешнего агента.** `StdioAcpTransport._handleStderrLine` превращает каждую строку stderr в `AcpTransportDiagnostic(source: 'stderr', severity: info)`. `AcpClientApplication._handleTransportEvent` пишет её в диагностику и журнал при любой политике: текст проходит только `SecretRedactor`. В release-сборке desktop строка оказывается в `application.log` и во встроенном журнале. Ни spec, ни `observability.md` не говорят, payload это или канал диагностики. Правило D3 «текст агента — payload» можно прочитать и так, что stderr тоже под него подпадает. Тогда нынешнее поведение — дефект, а не решение.
2. **Текст CodeLab в описании сбоя.** `describeFailureMetadata` при `metadataOnly` сводит `ClientWorkspaceException` и `AcpClientApplicationException` без причины `JsonRpcError` к имени класса. Журнал release теряет постоянные сообщения CodeLab вроде `Connect an agent before creating a session.` или `ACP request session/new timed out after 60000 ms.` и показывает только `ClientWorkspaceException`. Причина в D3 `redesign-protocol-pane`: «различать безопасные шаблоны по строке нельзя», потому что одно поле `message` у `AcpClientApplicationException` несёт и шаблоны CodeLab, и текст агента (`'ACP request … failed: ${agentError.message}'` в `_completePendingRequest`). Это же закрывает открытый вопрос 2 PR #457: что гарантировано про `AcpTransportException.message`.

## What Changes

- **stderr внешнего агента — канал диагностики агента, а не payload протокола** (решение пользователя 2026-11-30, вариант (б); design.md, D1). Строки `AcpTransportDiagnostic(source: 'stderr')` пишутся в диагностику и журнал при любой `ProtocolPayloadPolicy` и всегда проходят `SecretRedactor`. За содержимое stderr отвечает агент: ACP разрешает ему писать туда журнал (`16-Transports.md`), а клиенту — сохранять, пересылать или игнорировать его. Код уже работает так. Изменение фиксирует это в spec и `observability.md` и закрепляет тестами-характеристиками. Тесты проверяют три вещи: запись при `metadataOnly` и при `full`, маскирование, отсечение строк прежнего поколения соединения.
- **Инвариант сообщения исключений** (D2). `message` у `AcpClientApplicationException` и его подклассов, `ClientWorkspaceException`, `AcpTransportException` и `StateTransitionException` — только текст CodeLab: постоянный шаблон плюс метаданные, которые CodeLab знает сам (метод, id, номер сессии, код выхода процесса, таймаут). Текст собеседника (`JsonRpcError.message` и `data`, строки stderr, фрагменты кадра, текст исключений разбора и ОС) хранится только в `cause`.
- **Единственное нарушение исправляется** (D3). `_completePendingRequest` строит исключение с `message` = `ACP request <method> failed` и `cause` = `JsonRpcError`. Новый геттер `AcpClientApplicationException.userMessage` собирает текст для пользователя одним правилом: `message`, а если причина — `JsonRpcError`, то ещё `: ` и `cause.message`. Через него работают `toString()`, `describeFailure` и `_mapApplicationFailure` use case-ов. Текст для пользователя (`describeFailure`, заметка хода `failTurn` через `toString()`, `PromptFailure`, `AcpClientApplicationFailure.message`) побайтно не меняется.
- **Журнал при `metadataOnly` пишет `message` исключений CodeLab** (D4). `describeFailureMetadata` (`codelab_client_acp`) для `AcpClientApplicationException`, `AcpTransportException` и `StateTransitionException` возвращает `<класс>: <message после SecretRedactor>`, а при наличии `cause` добавляет ` (cause: <описание причины>)`. Причина описывается тем же правилом на один уровень вглубь: у `JsonRpcError` это код и стандартное имя, у прочих — класс. `describeFailureForDiagnostic` (`codelab_client_core`) так же описывает `ClientWorkspaceException`. При `full` ничего не меняется.
- **Проверка инварианта — поведенческие тесты с маркером** (D5). Ответ-ошибка агента с уникальными маркерами в `message` и `data` проходит через основные запросы (`session/new`, `session/load`, `session/prompt`, `session/set_config_option`). Маркера нет ни в `exception.message`, ни в журнале и диагностике при `metadataOnly`. Маркер `message` есть в тексте для пользователя, и этот текст совпадает с прежним. Транспорты проверяются так же: маркер во входящем кадре или в причине сбоя не попадает в `AcpTransportException.message`. Правило сторожа не вводится (D5, альтернативы).
- **Документация:** `docs/architecture/observability.md` получает новый §48б (stderr внешнего агента) и правку §48а. В `docs/architecture/error-handling.md` правятся §14, §20 и §40: инвариант `message`/`cause` и новый формат описания для журнала.

## Не входит

- **Буфер хвоста stderr в памяти и показ его пользователю при сбое старта или выходе процесса.** Это вариант (а), он отклонён решением пользователя 2026-11-30 (design.md, D1, альтернативы).
- **Уровень журнала эталонного профиля stdio.** `codelabAgentStdioProfile` передаёт агенту `CODELAB_LOG_LEVEL=DEBUG` (agent-transports «Референсный профиль codelab-agent»). Убрать его или оставить — отдельный вопрос (design.md, Open Questions), этот change профиль не меняет.
- **Типизированный сбой хранилища снимка рабочего пространства** (`WorkspaceRestorer`). Код ошибки ОС терять нечего: снимок desktop хранит `SharedPreferencesWorkspaceSnapshotStore`, а не файл в `codelab_client_io`, и `FileSystemException` до `WorkspaceRestorer` не доходит. CLI снимка не ведёт (design.md, D6).
- **Текст ответа-ошибки агента в журнале при `metadataOnly`.** Правило D3 `redesign-protocol-pane` остаётся в силе: этот change только разделяет текст CodeLab и текст агента по разным полям.
- **ACP.** Модели, методы, поля и фикстуры протокола не меняются. Агентская сторона (`codelab_agent_*`, `apps/codelab_agent`) не меняется.
- **CLI.** Отдельных правок нет: без `--verbose` логгер CLI молчит, с `--verbose` политика `full`. Вывод `describeFailure` в CLI не меняется (D3).

## Зависимость от `redesign-protocol-pane`

Change опирается на состояние ветки `feature/agent-error-text-metadata-only` (PR #457), то есть на ещё не влитые и не архивированные дельты `redesign-protocol-pane`:
- `describeFailureMetadata`, `describeFailureForDiagnostic`, `AcpClientApplication.protocolPayloads`, `AgentBackend.protocolPayloads`, `ShellDiagnostics.recordFailure`;
- MODIFIED «Protocol tracing выключен по умолчанию в release» (`structured-logging`);
- MODIFIED «Диагностика без секретов» (`acp-client-kit`).

Поэтому все дельты этого change оформлены как ADDED с новыми именами требований: так их можно проверить и архивировать независимо от текста, который меняет `redesign-protocol-pane`. Архивировать этот change СЛЕДУЕТ после `redesign-protocol-pane`.

Абзац D3 `redesign-protocol-pane` «Сообщение известных исключений CodeLab в `metadataOnly` не используется даже там, где оно — шаблон CodeLab…» этим change заменяется (D4). Пока оба change активны, действует правило этого change. При архивации абзац в архивной копии не правится, `observability.md` §48а ссылается на оба change.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `structured-logging`: ADDED «Stderr внешнего агента — канал диагностики», ADDED «Текст CodeLab в описании сбоя для журнала».
- `acp-protocol-client`: ADDED «Сообщение исключения ядра клиента — текст CodeLab».
- `agent-transports`: ADDED «Сообщение ошибки транспорта — текст CodeLab».
- `acp-client-kit`: ADDED «Сообщение исключения kit — текст CodeLab».

## Impact

- **`codelab_acp_transports`** (`[protocol]`): кода нет. Добавляются тесты-характеристики: `message` у `AcpTransportException` stdio и WebSocket не содержит текста кадра, stderr или причины.
- **`codelab_client_acp`** (`[client]`):
  - `_completePendingRequest`: `message` без текста агента;
  - новый публичный геттер `AcpClientApplicationException.userMessage`, на нём `toString()`;
  - `_mapApplicationFailure` берёт `userMessage`;
  - новый формат `describeFailureMetadata`;
  - тесты.

  Публичный API расширяется геттером. Значение `message` у исключения с ответом-ошибкой агента меняется, поэтому это поведенческое изменение для тех, кто читал `message` ради текста агента. Таких мест в monorepo, кроме `describeFailure` и `_mapApplicationFailure`, нет (design.md, Context).
- **`codelab_client_core`** (`[client]`): `describeFailure` берёт `userMessage`, `describeFailureForDiagnostic` описывает `ClientWorkspaceException`. Тесты `diagnostics_test.dart` и `workspace_failure_text_test.dart` переходят на новую форму исключения.
- **`apps/codelab_desktop`** (`[desktop]`): кода нет. `shell_diagnostics_test.dart` строит исключение в новой форме и проверяет текст CodeLab в журнале при `metadataOnly`.
- **`apps/codelab_cli`**, **`codelab_client_io`**, **`codelab_embedded`**: без изменений.
- **Сторож и граф:** новых зависимостей, пакетов и правил нет. Граф в `README.md` не меняется.
- **Журнал release:** записи о сбоях снова несут текст CodeLab. Строки stderr внешнего агента остаются в `application.log`, теперь как явно принятое правило.
