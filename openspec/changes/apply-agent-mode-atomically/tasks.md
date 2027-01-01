## 1. Тесты (красные до реализации)

- [x] 1.1 [agent] `prompt()` сразу после `setAgent` с `mode: plan`: `write` первого шага отклонён (D1).
- [x] 1.2 [agent] `prompt()` сразу после `setModel`: первый запрос идёт к новой модели; ошибка смены ход не останавливает; закрытие во время ожидания даёт `StateError`; встроенная команда не ждёт (D1).
- [x] 1.3 [agent] Граница шага во время записи `config_change` и во время записи `model_change`: шаг не видит нового агента с прежним режимом (D2).
- [x] 1.4 [agent] Сбой `config_change`: агент, режим и модель прежние, повтор применяет всё; сбой `model_change`: режим действует и записан (D3).

## 2. Реализация

- [x] 2.1 [agent] Ждать очередь смен в `prompt()` (D1).
- [x] 2.2 [agent] Применять выбор агента одним участком после записи `config_change` (D2, D3).
- [x] 2.3 [protocol] Ждать очередь смен моста до `AgentSession.prompt()`; `config_options_agent_test.dart` (D4).

## 3. Документы

- [x] 3.1 [agent] Обновить `doc/03-request-flow.md` и `doc/algorithms/{turn,settings,sessions,plan}.md` пакета `codelab_agent_core`, `doc/02-session-bridge.md` пакета `codelab_agent_acp`, `13-acp-adapter.md`.

## 4. Проверка

- [x] 4.1 Тесты ядра, ACP-сервера, `codelab_embedded` и сторожа, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`.
- [x] 4.2 `openspec validate --strict` и двойное ревью; замечания внесены.
