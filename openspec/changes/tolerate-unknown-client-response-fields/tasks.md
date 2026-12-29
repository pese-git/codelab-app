Код и тесты написаны до оформления change: необходимость change выявило ревью.

## 1. Тесты (красные до правки)

- [x] 1.1 [protocol] `acp_client_env_test.dart`: незнакомые поля в ответах `fs/read_text_file`, `terminal/create`, `terminal/wait_for_exit`, `terminal/output`
- [x] 1.2 [protocol] `acp_client_env_test.dart`: неверная форма ответов `fs/read_text_file`, `terminal/wait_for_exit`, `terminal/output` (`terminal/create` — коммит 34290468)
- [x] 1.3 [protocol] `terminal_events_env_test.dart`: `pid` в ответе `terminal/create` у фонового запуска; `snapshot()` при неверной форме
- [x] 1.4 [protocol] `acp_permission_gate_test.dart`: незнакомое поле — отказ (фиксирует текущее поведение, красным не был)

## 2. Реализация

- [x] 2.1 [protocol] `_decode` поверх `decodeAcpResult` и перевод на него всех четырёх методов в `acp_client_env.dart` (D1–D3)

## 3. Документация

- [x] 3.1 `acp-boundary.md` §18, `13-acp-adapter.md` §13.9
- [x] 3.2 `codelab_agent_acp/doc/03-projection-and-client-requests.md`; `README.md`, `doc/02-compatibility.md` и doc-комментарий `tolerateUnknownRootFields` в `codelab_acp_protocol`

## 4. Проверка

- [x] 4.1 Формат, анализ и тесты `codelab_agent_acp` и `codelab_acp_protocol`; `guard`, `protocol-conformance`, `conformance:client`, `conformance:agent`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`
- [x] 4.2 Двойное ревью кода
- [x] 4.3 `openspec validate tolerate-unknown-client-response-fields --strict`
