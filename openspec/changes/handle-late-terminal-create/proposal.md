## Why

Агент запускает команду у клиента запросом ACP `terminal/create` (`AcpClientExecutionEnv.exec`, §13.9). Ожидание ответа прекращается в двух случаях:
- истёк `AcpTimeouts.terminalCreate` (30 с) — `exec` возвращает `ExecError(spawnFailed)`;
- ход отменён во время ожидания (`CancelToken` в `ExecOptions.cancel`) — `exec` возвращает `ExecError(aborted)`.

В обоих случаях `PendingRequests.fail` забывает id запроса. Если клиент всё-таки создал терминал и ответил позже, ответ уходит в «неизвестный id»: `InboundRouter` пишет `acp.frame.bad` с `reason: unknown response id` и отбрасывает кадр. `terminalId` агент не узнаёт, поэтому ни `terminal/kill`, ни `terminal/release` не отправляются. Команда модели (например, dev-сервер) продолжает работать у пользователя без учёта до разрыва соединения: клиент CodeLab завершает терминалы только при отключении (acp-terminal-client, «Завершение активных процессов при disconnect/dispose»), а сторонний клиент может не завершать их вовсе.

Это нарушает и ACP: «The Agent **MUST** release the terminal using `terminal/release` when it's no longer needed» (`docs/protocols/acp/protocol/10-Terminal.md`). И правило ENV-7/ACP-9 этого репозитория: `terminal/release` уходит на любом пути.

Изъян найден ревью безопасности итерации 3 change `add-background-jobs` (риск «Поздний ответ `terminal/create`», открытый вопрос Q20; уровень LOW). Фоновые задачи во внешнем режиме (`AcpClientBackgroundEnv.spawn`, итерация 3) повторяют тот же вызов `terminal/create` с тем же таймаутом. Пользователь решил исправить это отдельным change для обоих путей.

## What Changes

- Изолировать повторные идентификаторы терминалов и поколения загрузки, чтобы старый реплей не задерживал новый ход и не менял его владельца.

- **Поздний ответ на брошенный `terminal/create` освобождает терминал** (spec agent-acp-server, ADDED «Поздний ответ на terminal/create»). После таймаута или отмены ожидания соединение помнит id запроса `terminal/create` и `sessionId` из его параметров. Если позже приходит успешный ответ с `terminalId`, агент сразу отправляет по этому соединению `terminal/release` с тем же `sessionId`. По ACP `terminal/release` сам завершает ещё работающую команду, поэтому `terminal/kill` не нужен (design.md, D3).
- **Поздняя ошибка** клиента на такой запрос только забывает id. Кадров нет.
- **Учёт ограничен.** Не больше 64 брошенных запросов на соединение: при переполнении вытесняется самый старый, с логом. Разрыв соединения очищает учёт без кадров: отправлять некуда, а клиент CodeLab сам завершает терминалы при отключении. Срока жизни у записи нет — поздний ответ через любое время всё ещё означает живой процесс (D4).
- **Наблюдаемость.** Новое событие лога `acp.terminal.late_create` (`session_id`, `request_id`, `terminal_id` как локальная метка при наличии, `outcome`: `release`, `rejected`, `malformed`, `evicted`). Команда, аргументы, `cwd` и `env` в лог не попадают: в `env` лежат секреты `exec.secrets`. Сбой позднего `terminal/release` пишется существующим `acp.terminal.release_failed` и соединение не ломает. Брошенный `terminal/create` больше не даёт `acp.frame.bad`.
- **Один общий путь.** Механизм живёт в слое соединения: `PendingRequests` (учёт брошенных id) и `ClientRequests.createTerminal` (единственный вызов `terminal/create` пакета). Оба env вызывают его и получают поведение без дублирования (D1, D2). Итерация 3 `add-background-jobs` уже влита, поэтому фоновый env переведён на этот вызов здесь же (D8).
- **`exec` держится соединения, создавшего терминал** (ADDED «Соединение терминала exec»). Раньше `terminal/wait_for_exit`, `kill`, `output` и `release` брали текущие запросы сессии. Если `session/load` приходил сразу после разрыва, они уходили новому клиенту с чужим `terminalId` (D10).
- **Вопрос разрешения не теряется при гонке с `session/load`** (ADDED «Повтор вопроса при загрузке во время разрыва»). Если новое соединение загружало сессию одновременно с разрывом, агент отказывал сам вместо повтора вопроса (D11). То же для загрузки, которую новое соединение не довело до конца: ход больше не остаётся за закрытым соединением или без срока ожидания. Новое событие лога — `acp.session.load_abandoned`.
- **Терминал прежнего клиента не показывается новому** (ADDED «Показ терминала только создавшему соединению»). После переподключения клиент мог получить чужой `terminalId` (D12).
- **Документы.** `agent-core/13-acp-adapter.md` §13.9, §13.10 и список событий `acp` в `12-observability-and-errors.md` обновляются в этом change. Документация пакета `codelab_agent_acp` (`doc/03-projection-and-client-requests.md`, `doc/05-extending-and-troubleshooting.md`) — в задачах.

При брошенном `terminal/create` результат `exec` для модели не меняется: по-прежнему `spawnFailed` при таймауте и `aborted` при отмене. Меняется только то, что процесс у клиента больше не остаётся без владельца.

## Не входит

- Новые методы, поля или расширения ACP. Используется только `terminal/release` из `10-Terminal.md`.
- Поздние ответы на другие запросы агента: `fs/read_text_file`, `fs/write_text_file`, `terminal/output`, `terminal/kill`, `terminal/release`, `session/request_permission`. Ресурса у клиента они не оставляют, а у разрешения решение принимается один раз (PERM-4). Их обработка (`acp.frame.bad`) не меняется.
- Изменение значений `AcpTimeouts` и отказ от таймаута `terminal/create` (D5, D6).
- Клиентская сторона (`codelab_client_*`, app, CLI). Клиент CodeLab уже выполняет `terminal/release` для существующего `terminalId` (acp-terminal-client, «Release освобождает ресурсы»).
- Встроенный агент с `AcpServerConfig.localEnv`: `terminal/*` клиенту он не шлёт.
- Само внешнее исполнение фоновых задач — это итерация 3 change `add-background-jobs`. Здесь только перевод её `spawn` на общий вызов (D8).

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-acp-server` — ADDED «Поздний ответ на terminal/create», «Соединение терминала exec», «Повтор вопроса при загрузке во время разрыва», «Показ терминала только создавшему соединению»; MODIFIED «Фоновые команды через терминал клиента» (финальный кадр повторяет только терминалы текущего соединения).

## Impact

- **Код:** `packages/dart/codelab_agent_acp/lib/src/connection/pending_requests.dart`, `connection/client_requests.dart`, `acp_client_env.dart` (общий `_createTerminal` для `exec` и `spawn` вызывает `ClientRequests.createTerminal`), `session_bridge.dart` (`reattach`, `waitForReconnect`), `agent_server.dart` (`session/load`).
- **Тесты:** `packages/dart/codelab_agent_acp/test/` — новые `late_terminal_create_test.dart`, `exec_reconnect_test.dart`, `bridge_reconnect_test.dart`, `terminal_reconnect_test.dart`, сценарий гонки в `detach_test.dart`, юнит-тест `PendingRequests`, расширение `FakeClient` в `test/support/client_channel.dart` (ответ ошибкой на придержанный запрос).
- **Зависимости:** новых нет; граф пакетов в `README.md` не меняется; правило сторожа не нужно.
- **ACP:** контракт не меняется. Агент начинает выполнять «MUST release» и там, где раньше не мог.
- **Документы:** `docs/architecture/proposals/agent-core/13-acp-adapter.md` (§13.9, §13.10), `12-observability-and-errors.md` (события `acp`); `packages/dart/codelab_agent_acp/README.md` и `doc/01`–`doc/05`.
