## Why

OpenAI-совместимый адаптер (`packages/dart/codelab_agent_core/lib/src/llm/providers/openai_compatible.dart`, `_messages`) отправляет ассистентское сообщение без текста и без вызовов как `{"role":"assistant","content":null}`. OpenRouter с апстримом Alibaba отвечает на такой запрос `400 Provider returned error (upstream: Alibaba): The content field is a required field.` Сессия после этого не может продолжиться: сообщение остаётся в транскрипте, и каждый следующий промпт получает ту же ошибку.

Случай из журнала сессии (`2026-11-30T14-03-29-203Z_01M8PC941KVGTEA8Y7G96T5TSJ.jsonl`):

- строка 117 — `AssistantMessage` со `stopReason: length` и единственным блоком `ThinkingContent` (около 17 000 символов). Модель потратила лимит ответа на рассуждение и не дала ни текста, ни вызова;
- строка 118 — сжатие контекста, строка 117 остаётся после `firstKeptId`;
- строки 120–128 — пять подряд `badRequest` на каждый следующий промпт пользователя.

Строки 97 (`toolUse`: thinking и вызов) и 99 (`stop`: thinking и текст) к ошибке не причастны: у первой есть `tool_calls`, у второй непустой `content`.

Почему сообщение доходит до адаптера. Сборка payload цикла (`buildPayload`, `lib/src/loop/payload_builder.dart`) удаляет пустые ответы только со `stopReason` `stop` и `toolUse` (`isEmptyCompletion`, требование «Пустой ответ модели» spec `agent-loop`). Адаптер пропускает пустые сообщения только со `stopReason` `error` и `aborted` (`agent-core/02-llm-contract.md` §2.7, шаг 3). Ответ `length` без текста и вызовов не покрыт ни одним правилом. Блоки рассуждения Chat Completions не отправляет, поэтому от такого сообщения остаётся `content: null`.

Адаптер Anthropic этой ошибки не имеет: сообщение без отправляемых блоков он не добавляет (`add` при `blocks.isEmpty`).

## What Changes

- OpenAI-совместимый адаптер не включает в тело запроса `AssistantMessage`, у которого нет ни непустого текста, ни вызовов, при любом `stopReason`. Нынешний пропуск для `error`/`aborted` становится частным случаем общего правила (D1).
- Фильтр работает только при сборке тела запроса. Транскрипт в памяти, журнал JSONL, `session/load`, сжатие контекста и ремонт парности не меняются (D2).
- Сообщения с `tool_calls` проходят как сейчас, с `content: null` при отсутствии текста. Это форма OpenAI для вызова без текста, и пары вызов/результат остаются целыми (D3).
- Требование «Адаптер OpenAI-совместимого API» spec `agent-llm` называет правило явно и получает сценарии: ответ «только рассуждение» со `stopReason: length` и `stop`, сообщение с вызовом без текста.
- `docs/architecture/proposals/agent-core/02-llm-contract.md` §2.7, шаг 3: правило пропуска формулируется через отправляемое содержимое, а не через `stopReason`. Правило Gemini в `17-10-providers.md` выравнивается так же (D4).

Уже испорченные сессии вроде указанной восстанавливаются без миграции: сообщение остаётся в журнале, но в запрос больше не попадает.

## Что НЕ входит

- Поведение цикла при ответе `length` без текста и вызовов. `isEmptyCompletion`, повторы с подсказкой (LOOP-15) и `TurnEnded(maxTokens)` не меняются (D2, Q1).
- `buildPayload` и общий фильтр в цикле: правило зависит от диалекта провайдера (D1).
- Адаптер Anthropic: его поведение уже соответствует правилу. Отдельный вопрос, принимает ли Anthropic подписанное рассуждение без текста последним блоком ассистента, — Q2.
- Сообщение с текстом только из пробелов. Оно уходит строкой и не нарушает требование `content` (D1, альтернативы).
- ACP, протокольные модели, публичный API ядра, формат журнала сессий и клиенты.

## Impact

- Код: `packages/dart/codelab_agent_core/lib/src/llm/providers/openai_compatible.dart`, функция `_messages` — одно условие и комментарий.
- Тесты: `packages/dart/codelab_agent_core/test/llm/openai_request_test.dart` — красный тест `a thinking-only assistant message is not sent with null content` уже добавлен; добавляются тесты для `stop` и для вызова без текста.
- Spec: `agent-llm`, требование «Адаптер OpenAI-совместимого API» (MODIFIED).
- Документы: `docs/architecture/proposals/agent-core/02-llm-contract.md` §2.7, `docs/architecture/proposals/agent-core/17-10-providers.md` (Gemini). `README.md` и `doc/` пакета тело запроса не описывают; правка не нужна.
- Зависимости, импорты и правила сторожа не меняются.
