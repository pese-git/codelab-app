Код и тесты написаны до этого change; он оформляет их контракт. Отмеченные задачи выполнены в ветке `feature/extract-session-compaction`.

## 1. Ядро

- [x] 1.1 [agent] Не запускать фоновое сжатие у закрывающейся сессии (D3); `after_turn_close_race_test.dart`.
- [x] 1.2 [agent] Не начинать ход в сессии, закрытой во время ожидания сжатия или смены MCP-серверов (D3); `after_turn_close_race_test.dart`, `set_mcp_servers_test.dart`.
- [x] 1.3 [agent] Прерывать фоновое сжатие отменой ожидающего `prompt()` и писать `compaction.cancelled` (D1, D2, D5); `after_turn_cancel_wait_test.dart`, `compactor_test.dart`, `set_mcp_servers_test.dart`.

## 2. ACP-сервер

- [x] 2.1 [protocol] Отвечать `-32002` или `cancelled` при закрытии до начала хода и не терять сбой хода в логе (D4); `session_load_delete_race_test.dart`, `bridge_turn_failure_test.dart`.
- [x] 2.2 [protocol] Проверить отмену ожидающего `session/prompt` через сервер; `prompt_cancel_while_compacting_test.dart`.

## 3. Документы

- [x] 3.1 [agent] Обновить `README.md` и `doc/` пакетов `codelab_agent_core` и `codelab_agent_acp`.
- [x] 3.2 [agent] Обновить `09-compaction.md`, `12-observability-and-errors.md` и `13-acp-adapter.md`.

## 4. Проверка

- [x] 4.1 Тесты ядра, ACP-сервера, `codelab_embedded` и сторожа, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`.
- [x] 4.2 Двойное ревью кода.
- [x] 4.3 `openspec validate --strict` и двойное ревью change; замечания внесены.
- [x] 4.4 Одобрение change пользователем (2026-12-29).

## 5. Изоляция отмены (D6)
- [x] 5.1 Привязать отмену к конкретному ходу и проверить позднюю отмену в `prompt_cancellation_test.dart`.
- [x] 5.2 До вызова встроенной команды проверить отмену и покрыть ожидание сжатия для `/status` и `/config reload`.
