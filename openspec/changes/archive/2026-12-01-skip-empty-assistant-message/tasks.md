Пары «тест → реализация»: сначала красный тест. Коммит красного теста — только по просьбе пользователя (`CLAUDE.md`). Сценарии — требование «Адаптер OpenAI-совместимого API» spec `agent-llm` (далее «Адаптер»). Все пути кода — в `packages/dart/codelab_agent_core`.

## 1. Документ (сначала документ, потом код — `AGENTS.md` ядра)

- [x] 1.1 `[agent]` (правит `codelab-architect`) `docs/architecture/proposals/agent-core/02-llm-contract.md` §2.7, шаг 3: заменить «Сообщение со `stopReason` `error`/`aborted` и без контента пропускается» на правило D4. Пропускается сообщение без текста и без вызовов, в том числе из одних рассуждений, при любом `stopReason`, потому что строгие серверы отвергают `content: null` без `tool_calls`. `docs/architecture/proposals/agent-core/17-10-providers.md`, Gemini: «Сообщение `error`/`aborted` без контента пропускается» → «Сообщение `model` без частей пропускается при любом `stopReason`» (D4).

## 2. Красные тесты

- [x] 2.1 `[agent]` `test/llm/openai_request_test.dart`: тест `a thinking-only assistant message is not sent with null content` (`length`, один `ThinkingContent`) уже добавлен и красный. Уточнить ожидание до точной формы: роли `['system', 'user', 'user']`, как у соседнего теста ошибки («Адаптер»: «Ответ из одного рассуждения не уходит в запрос»; D1).
- [x] 2.2 `[agent]` Там же — табличный тест по `stopReason` `stop`, `length`, `error`, `aborted`. Для каждого — `AssistantMessage` без текста и вызовов, с `ThinkingContent` и без него. В `messages` тела нет ни одного `assistant` («Адаптер»: «Пропуск не зависит от stopReason»; D1). Красные — `stop` и `length`. `stop` при прямом вызове адаптера мимо `buildPayload` сейчас уходит с `content: null`.
- [x] 2.3 `[agent]` Там же — регрессионный тест: `AssistantMessage` (`toolUse`, `ThinkingContent` и один `ToolCall`), затем его `ToolResultMessage`. Тело содержит `{"role":"assistant","content":null,"tool_calls":[…]}` и следом `tool` с тем же `tool_call_id` («Адаптер»: «Вызов без текста отправляется»; D3). Зелёный до и после.
- [x] 2.4 `[agent]` Там же — проверка, что `LlmContext.messages` после `_send` равен исходному списку и содержит сообщение с `ThinkingContent` («Адаптер»: «Транскрипт не меняется»; D2). Зелёный до и после.

## 3. Реализация

- [x] 3.1 `[agent]` `lib/src/llm/providers/openai_compatible.dart`, `_messages`, ветка `AssistantMessage`: убрать условие `failed` и пропускать сообщение при `text.isEmpty && calls.isEmpty`. `stopReason` из деконструкции убрать, если он больше не нужен. Комментарий на русском по `AGENTS.md` §15: почему пропуск не зависит от `stopReason` (рассуждения в Chat Completions не отправляются, строгие серверы отвергают `content: null` без `tool_calls`), ссылка на §2.7, шаг 3 и D1 change `skip-empty-assistant-message`. Тесты 2.1–2.4 зелёные, существующий `a failed assistant message without content is skipped` зелёный без правки.
- [x] 3.2 `[agent]` Проверки затронутого (§21):
  - `fvm dart format --set-exit-if-changed lib/src/llm/providers/openai_compatible.dart test/llm/openai_request_test.dart`;
  - `fvm dart analyze` в `packages/dart/codelab_agent_core`;
  - `fvm dart test` в `packages/dart/codelab_agent_core`.

  Публичный API и импорты не меняются, поэтому `guard`, `web-compile` и тесты зависимых пакетов не обязательны. Тело запроса проверяется и фикстурами агента: если `conformance:agent` использует OpenAI-совместимую scripted-модель с ответами `length` без текста, прогнать `melos run conformance:agent`. Полный `melos run check` — только по просьбе пользователя.

## 4. Завершение

- [x] 4.1 `[agent]` Сверить diff с `README.md` и `doc/` пакета `codelab_agent_core`. Тело запроса там не описано, правка не ожидается; если описано — передать документ `docs-writer`.
- [x] 4.2 `[agent]` `openspec validate skip-empty-assistant-message --strict` зелёный.
