## MODIFIED Requirements

### Requirement: Адаптер OpenAI-совместимого API
Адаптер SHALL работать с любым сервером с `POST {baseUrl}/chat/completions` и SSE-стримингом (OpenAI, OpenRouter, Ollama, LM Studio, LiteLLM Proxy).

**Тело запроса** собирается по §2.7:
- системный промпт с ролью `systemRole`;
- текст пользователя строкой, картинки частями `image_url`, плейсхолдер для модели без картинок;
- вызовы ассистента в `tool_calls` с каноническим JSON аргументов;
- результаты как сообщения `tool`;
- `tools` и `tool_choice` — только при наличии инструментов;
- `stream_options.include_usage` и поле лимита ответа — по `ProviderConfig`.

Блоки рассуждения в тело запроса НЕ SHALL попадать. `AssistantMessage`, у которого склейка текстовых блоков пуста и нет вызовов, НЕ SHALL попадать в тело запроса при любом `stopReason`: ни с `content: null`, ни с пустой строкой. Пропуск SHALL действовать только на тело запроса: транскрипт и журнал сессии сообщение сохраняют. `AssistantMessage` с вызовами SHALL отправляться с `tool_calls` и с `content: null`, если текста нет (design.md change `skip-empty-assistant-message`, D1–D3).

**Разбор потока:**
- `reasoning_content`/`reasoning` — блок `thinking`, `content` — блок `text`;
- вызовы накапливаются по индексу и id. Повторно присланный кадр аргументов не удваивает JSON; новый id на занятом индексе открывает новый вызов; вызов без id получает `call_<n>`.

**Итог.** `finish_reason` отображается в итог по таблице §2.7; неизвестное значение — `ErrorEvent(unknown)` и лог `llm.finish_reason.unknown`. Usage считается с вычетом кэша из `input`.

#### Scenario: Вызов инструмента частями
- **WHEN** поток примера §2.7 (текст, вызов `read` в трёх фрагментах, `finish_reason: tool_calls`, usage в последнем чанке) разбирается адаптером
- **THEN** события идут как в примере: блок текста, блок вызова с аргументами `{"path": "a.txt"}`, `DoneEvent` со `stopReason: toolUse` и usage `input 388, cacheRead 512, output 40`

#### Scenario: Отказ фильтра
- **WHEN** поток завершается `finish_reason: content_filter`
- **THEN** поток завершается `ErrorEvent` с классом `terminalFinish` и текстом `Provider finish_reason: content_filter`

#### Scenario: Сервер вернул не поток
- **WHEN** ответ 200 пришёл с `Content-Type: text/html`
- **THEN** поток завершается `ErrorEvent` класса `badRequest` с подсказкой проверить `baseUrl`

#### Scenario: Ответ из одного рассуждения не уходит в запрос
- **WHEN** транскрипт — `user` «hi», `AssistantMessage` со `stopReason: length` и единственным блоком `ThinkingContent`, `user` «continue»
- **THEN** массив `messages` тела запроса — `system`, `user`, `user`; ассистентского сообщения с `content: null` без `tool_calls` в нём нет (`openai_request_test.dart: a thinking-only assistant message is not sent with null content`)

#### Scenario: Пропуск не зависит от stopReason
- **WHEN** в транскрипте `AssistantMessage` без текста и без вызовов со `stopReason` `stop`, `length`, `error` или `aborted`, в том числе с блоками `ThinkingContent`
- **THEN** ни одно из них не попадает в массив `messages` тела запроса

#### Scenario: Вызов без текста отправляется
- **WHEN** в транскрипте `AssistantMessage` со `stopReason: toolUse`, блоком `ThinkingContent` и одним `ToolCall`, за ним — его `ToolResultMessage`
- **THEN** тело запроса содержит `{"role":"assistant","content":null,"tool_calls":[…]}` с этим вызовом и следом сообщение `tool` с тем же `tool_call_id`

#### Scenario: Транскрипт не меняется
- **WHEN** адаптер собирает тело запроса из транскрипта с ответом «только рассуждение»
- **THEN** `LlmContext.messages` после запроса равен исходному, и сообщение остаётся в нём со своим `ThinkingContent`
