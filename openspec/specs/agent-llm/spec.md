# agent-llm Specification

## Purpose
LLM-контракт ядра Dart-агента: модель сообщений и её каноническая JSON-форма, `StreamFunction`, которая не бросает исключений и выдаёт ровно одно терминальное событие, грамматика событий потока со снимками, адаптеры OpenAI-совместимого API и Anthropic Messages API, классификация ошибок, сторожевые таймеры, повтор, резервная модель, usage, стоимость, кэш промпта, уровень рассуждения, статический каталог моделей и детерминированная модель для тестов (`agent-core-architecture` §2).
## Requirements
### Requirement: Модель сообщений и каноническая JSON-форма
Ядро SHALL описывать транскрипт неизменяемыми типами:
- `UserMessage` (блоки `TextContent`, `ImageContent`);
- `AssistantMessage` (блоки `TextContent`, `ThinkingContent`, `ToolCall`; `model`, `usage`, `stopReason`, `rawStopReason`, `errorMessage`, `errorClass`, `timestamp`);
- `ToolResultMessage` (`toolCallId`, `toolName`, блоки, `isError`).

`StopReason` SHALL принимать значения `stop`, `length`, `toolUse`, `error`, `aborted`. `LlmErrorClass` SHALL принимать значения `network`, `timeout`, `rateLimited`, `overflow`, `auth`, `badRequest`, `server`, `terminalFinish`, `aborted`, `unknown`.

Каждый тип SHALL иметь каноническую JSON-форму с дискриминатором (`type` у блока, `role` у сообщения) по таблице `agent-core-architecture` §2.2:
- поля со значением `null` при записи опускаются;
- отсутствующее поле при чтении равно `null` или значению по умолчанию;
- неизвестные поля при чтении игнорируются.

#### Scenario: Сообщения переживают сериализацию
- **WHEN** транскрипт из пользовательского сообщения с картинкой, ответа ассистента с рассуждением и подписью, вызова инструмента и результата инструмента сериализуется в JSON и читается обратно
- **THEN** прочитанный транскрипт равен исходному, а в JSON нет полей со значением `null`

#### Scenario: Неизвестное поле при чтении
- **WHEN** JSON сообщения содержит поле, которого нет в модели
- **THEN** сообщение читается без ошибки, поле игнорируется

#### Scenario: Списки неизменяемы
- **WHEN** код пытается изменить `content` прочитанного сообщения
- **THEN** операция бросает `UnsupportedError`

### Requirement: Контракт StreamFunction
`StreamFunction` — функция `(ModelRef, LlmContext, {CancelToken? cancel})` → `AssistantMessageEventStream`. Каждый адаптер и декоратор SHALL соблюдать контракт:
- поток возвращается синхронно;
- функция никогда не бросает — ни синхронно, ни через `result`; любой сбой становится `ErrorEvent` (LLM-1);
- работа начинается не раньше следующего microtask;
- в потоке ровно одно терминальное событие (`DoneEvent` или `ErrorEvent`), и оно последнее (LLM-2).

`EventStream.result` SHALL всегда завершаться: значением терминального события или `StateError`, если поток закрыт без терминала; без необработанной ошибки, даже если `result` никто не ждёт (LLM-3). События, отправленные до подписки, НЕ SHALL теряться. `push` после терминала SHALL игнорироваться.

#### Scenario: Поток закрыт без терминала
- **WHEN** производитель вызывает `end()` без терминального события
- **THEN** `result` завершается `StateError`, и обработчик необработанных ошибок зоны не вызывается

#### Scenario: События до подписки
- **WHEN** производитель отправляет `StartEvent` и `DoneEvent` до того, как потребитель подписался
- **THEN** потребитель получает оба события по порядку

#### Scenario: Исключение внутри разбора
- **WHEN** разбор чанка ответа провайдера бросает исключение
- **THEN** адаптер завершает поток `ErrorEvent`, а вызов и `result` не бросают

### Requirement: Грамматика событий и снимки
Поток SHALL подчиняться грамматике §2.3:
- первое событие — `StartEvent` или, при сбое до заголовков, `ErrorEvent`;
- блоки открываются `BlockStartEvent` с `index` и `BlockKind` (`text`, `thinking`, `toolCall`), дополняются `BlockDeltaEvent` и закрываются `BlockEndEvent` с тем же `index`;
- одновременно может быть открыто несколько блоков;
- перед `DoneEvent` все блоки закрыты (LLM-5).

Каждое событие SHALL нести неизменяемый снимок `partial` ответа на момент события (LLM-4). Построение снимка НЕ SHALL копировать накопленный ответ на каждую дельту. `ToolCall.arguments` в `BlockEndEvent` и `DoneEvent` SHALL быть разобранным JSON-объектом. Неразбираемые аргументы SHALL давать `{}` и пометку в `errorMessage`; частичный JSON наружу НЕ SHALL уходить (LLM-6).

#### Scenario: Парность блоков и один терминал
- **WHEN** адаптер разбирает ответ с текстом и двумя вызовами инструментов, фрагменты которых перемешаны
- **THEN** у каждого `BlockStartEvent` есть `BlockEndEvent` с тем же `index`, терминальное событие одно и последнее, `partial` каждого события содержит контент до этого события

#### Scenario: Неразбираемые аргументы
- **WHEN** аргументы вызова инструмента в ответе — незавершённый JSON
- **THEN** `BlockEndEvent` несёт `ToolCall` с `arguments: {}`, а итоговое сообщение — пометку в `errorMessage`

### Requirement: Декодирование SSE
`SseDecoder` SHALL превращать поток строк в `ServerSentEvent(event, data, id)` по правилам §2.6:
- разделители строк `\n`, `\r`, `\r\n`, в том числе `\r\n`, разрезанный границей чанка;
- BOM отбрасывается только в самом начале потока;
- строки-комментарии (`:`) игнорируются;
- срезается ровно один пробел после двоеточия;
- многострочный `data` склеивается через `\n`;
- `id` с `U+0000` отбрасывается;
- поле без двоеточия даёт пустое значение;
- незавершённое событие в конце потока отбрасывается.

#### Scenario: Нарезка не меняет результат
- **WHEN** один и тот же SSE-поток подаётся целиком, по одному символу и случайными кусками
- **THEN** декодер выдаёт одинаковую последовательность событий

#### Scenario: Пример §2.6
- **WHEN** на вход идут чанки `"﻿data: a\r"`, `"\ndata:b\n\n: ping\n"`, `"event: x\ndata: c\n\n"`
- **THEN** декодер выдаёт `ServerSentEvent(data: "a\nb")` и `ServerSentEvent(event: "x", data: "c")`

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

### Requirement: Адаптер Anthropic Messages API
Адаптер SHALL отправлять `POST {baseUrl}/v1/messages` с заголовками `x-api-key`, `anthropic-version` и при необходимости `anthropic-beta`.

**Транскрипт преобразуется по §2.8:**
- подряд идущие сообщения одной роли сливаются;
- серия результатов инструментов становится одним `user`-сообщением с блоками `tool_result`;
- id вызовов нормализуются одной детерминированной функцией;
- пустые текстовые блоки опускаются;
- рассуждения другого диалекта или без подписи отбрасываются;
- подписи и `redacted_thinking` возвращаются только своему API.

**Разбор потока.** Именованные события (`message_start`, `content_block_*`, `message_delta`, `message_stop`, `ping`, `error`) разбираются по таблице §2.8:
- `signature_delta` меняет снимок без события;
- неизвестное событие игнорируется;
- `stop_reason` отображается в итог по таблице §2.8 (`model_context_window_exceeded` — `overflow`, `refusal` — `terminalFinish`).

#### Scenario: Рассуждение с подписью
- **WHEN** поток содержит блок `thinking` с `thinking_delta` и `signature_delta`, затем `tool_use`
- **THEN** итоговое сообщение содержит `ThinkingContent` с подписью и `api: anthropicMessages` и `ToolCall` с разобранными аргументами, а в следующем запросе этот блок уходит как `thinking` с той же подписью

#### Scenario: Перегрузка сервера
- **WHEN** поток содержит событие `error` с типом `overloaded_error`
- **THEN** поток завершается `ErrorEvent` класса `server`

### Requirement: Классификация ошибок провайдера
Класс ошибки SHALL ставиться один раз на границе адаптера по таблице §2.9. Декораторы SHALL решать о повторе и переключении только по `LlmErrorClass`, а не по тексту. Классы:
- сеть до ответа и обрыв тела — `network`;
- watchdog и HTTP 408 — `timeout`;
- HTTP 429 и `rate_limit_error` — `rateLimited`;
- 5xx (кроме 501 и 505), `overloaded_error`, `api_error` и неразбираемый JSON чанка — `server`;
- 400/404/405/413/415/422/501/505 и редирект на чужой origin — `badRequest`; при признаке переполнения — `overflow`;
- 401/403 — `auth`;
- `content_filter`/`refusal`/`safety` — `terminalFinish`;
- неизвестный finish reason — `unknown`;
- отмена — `aborted`.

Класс SHALL зависеть только от статуса и верхнего объекта `error` тела, но не от причины, извлечённой из `error.metadata.raw`.

`errorMessage` HTTP-ошибки SHALL иметь вид `<provider> <status>: <message>[ (upstream: <upstream>)][: <reason>]` (design.md change `log-provider-error-body`, D9):
- `<message>` — `error.message` тела; без него — тело или `HTTP <status>`. Он SHALL обрезаться до 2000 символов;
- `<upstream>` — `error.metadata.provider_name`, только если значение проходит формат идентификатора `^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,63}$`, не распознаётся `literalSecretTag` и не содержит точного значения из `ProviderConfig.secrets`;
- `<reason>` — сообщение из `error.metadata.raw`:
  - если `raw` — JSON-объект, массив или строка, которая после `trim` начинается с `{` или `[`, строка разбирается как JSON; у массива берётся первый элемент-объект; из объекта берётся строка по путям `error.message`, `message` или строковое `error`;
  - если строка начинается с `{` или `[`, но не разбирается как JSON, или в разобранном значении нет этих путей, причина SHALL опускаться; сырой текст такой строки НЕ SHALL входить в `errorMessage`;
  - иначе берётся первая непустая строка `raw`;
  - другие поля `raw` и `metadata` НЕ SHALL входить в `errorMessage`. Причина SHALL опускаться, если после маскирования она пуста, совпадает с `<message>` или входит в него;
- `<reason>` SHALL обрабатываться в порядке: (1) управляющие символы C0, `U+007F` и C1 (`U+0080`–`U+009F`), включая `\n`, `\r` и `\t`, заменяются пробелом, пробелы сводятся; (2) маскирование всей строки: точные значения `ProviderConfig.secrets`, `maskUrl` для адресов, пары JSON с секретным именем и участки литеральных секретов по таблице §12.4; (3) обрезка: причина из JSON — до 500 символов с `…`, причина из текстового `raw` — строго до 200 символов без `…`; обе без разрыва суррогатной пары. Обрезка НЕ SHALL выполняться до маскирования;
- статус HTTP SHALL оставаться в начале строки.

Ключ API провайдера и значения заголовков НЕ SHALL попадать в `errorMessage`. Верхний `<message>` маскируется только точными значениями `ProviderConfig.secrets`, как раньше; шаблоны §12.4 и `maskUrl` применяются только к `<reason>`.

Ответ `200` без `text/event-stream` с JSON-объектом `error`, SSE-событие `error` Anthropic и чанк с `error` OpenAI-совместимого API SHALL давать `errorMessage` без статуса: `<provider>: <message>[ (upstream: <upstream>)][: <reason>]`. Здесь `<message>` — `error.message`, иначе `error.type`, иначе `provider error`. `<upstream>` и `<reason>` строятся по тем же правилам. Класс таких ошибок SHALL по-прежнему ставить `classifyStreamError` по верхнему объекту `error` (design.md change `log-provider-error-body`, D7).

#### Scenario: Таблица классов
- **WHEN** адаптер получает каждый статус и тип ошибки из таблицы §2.9
- **THEN** `ErrorEvent` несёт класс из таблицы

#### Scenario: Ключ не утекает в ошибку
- **WHEN** сервер отвечает 401 и повторяет в теле ошибки присланный ключ API
- **THEN** `errorMessage` не содержит значения ключа

#### Scenario: Причина вышестоящего провайдера видна
- **WHEN** провайдер `openrouter` отвечает `400` с телом `{"error":{"code":400,"message":"Provider returned error","metadata":{"provider_name":"Anthropic","raw":"{\"type\":\"error\",\"error\":{\"type\":\"invalid_request_error\",\"message\":\"messages.1.content.0: tool_use input should be a valid dictionary\"}}"}}}`
- **THEN** `errorMessage` — `openrouter 400: Provider returned error (upstream: Anthropic): messages.1.content.0: tool_use input should be a valid dictionary`, а `errorClass` — `badRequest`

#### Scenario: Без metadata текст прежний
- **WHEN** `openai` отвечает `401` с телом `{"error":{"message":"Incorrect API key provided"}}`
- **THEN** `errorMessage` — `openai 401: Incorrect API key provided`

#### Scenario: Только поле сообщения, без остального raw
- **WHEN** `metadata.raw` — `{"error":{"message":"bad tool input","param":"PARAM-MARKER-5c1e","details":[{"x":"y"}]}}`
- **THEN** `errorMessage` заканчивается на `: bad tool input` и не содержит `PARAM-MARKER-5c1e`

#### Scenario: Текстовый raw — короткая первая строка
- **WHEN** `metadata.raw` — строка не JSON из 3 строк, первая длиной 600 символов из букв без секретов
- **THEN** причина в `errorMessage` — ровно первые 200 символов первой строки, без `…`, и не содержит текста второй и третьей строк

#### Scenario: Секрет на границе 200 символов текстового raw
- **WHEN** `metadata.raw` — строка не JSON, первая строка которой — 189 букв, пробел и токен `ghp_` с 36 символами (токен начинается на позиции 190 и пересекает предел 200), затем ещё текст
- **THEN** причина не длиннее 200 символов, не содержит ни `ghp_`, ни одной подстроки токена длиной 4 и более символов; на месте токена — маркер `[REDACTED:github]` или его начало, обрезанное пределом

#### Scenario: Усечённый JSON в raw — причина опускается
- **WHEN** `openrouter` отвечает `400` с `error.message` `Provider returned error`, `metadata.provider_name` `Anthropic` и `metadata.raw` — строкой `{"error":{"message":"bad tool input","param":"PARAM-MARKER-5c1e"` (без закрывающих скобок)
- **THEN** `errorMessage` — ровно `openrouter 400: Provider returned error (upstream: Anthropic)`: без причины, без `bad tool input`, `PARAM-MARKER-5c1e` и `{"error"`

#### Scenario: raw — массив
- **WHEN** `metadata.raw` — строка `[{"error":{"message":"quota exceeded","details":[{"reason":"DETAIL-MARKER-7a2b"}]}}]`
- **THEN** `errorMessage` заканчивается на `: quota exceeded` и не содержит `DETAIL-MARKER-7a2b`; если массив не содержит объекта (`["a","b"]`), причина опускается

#### Scenario: Причина маскируется и обрезается
- **WHEN** извлечённое сообщение `raw` содержит значение ключа провайдера, токен `ghp_` и 36 символов после него, адрес `https://user:pa55w0rd@proxy.test/x`, символ `\u001b` и перевод строки, а его длина — 2000 символов
- **THEN** в `errorMessage` нет значения ключа, токена, `pa55w0rd`, `\u001b` и `\n`, а причина после `: ` не длиннее 501 символа (500 и `…`)

#### Scenario: Неверное имя вышестоящего провайдера опускается
- **WHEN** `metadata.provider_name` — `Anthropic\nfake=1`, или `sk-proj-0123456789abcdefghijklmn` (проходит формат, но распознаётся `literalSecretTag`), или строка, содержащая значение ключа провайдера из `ProviderConfig.secrets`
- **THEN** `errorMessage` не содержит `(upstream:` и значения ключа

#### Scenario: Причина в чанке потока OpenRouter
- **WHEN** провайдер `openrouter` отвечает `200` с `text/event-stream`, после чанка с текстом `Hi` приходит чанк `{"error":{"code":502,"message":"Provider returned error","metadata":{"provider_name":"Google AI Studio","raw":"{\"error\":{\"message\":\"Internal error encountered.\",\"status\":\"INTERNAL\"}}"}}}`
- **THEN** `errorMessage` — `openrouter: Provider returned error (upstream: Google AI Studio): Internal error encountered.`, класс — тот, что даёт `classifyStreamError` для этого объекта, а содержимое `[TextContent('Hi')]` сохранено

#### Scenario: Событие error Anthropic без metadata
- **WHEN** поток Anthropic содержит событие `error` с `{"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}`
- **THEN** `errorMessage` — `<provider>: Overloaded`, класс — `server`, как раньше

#### Scenario: Переполнение у вышестоящего провайдера
- **WHEN** `openrouter` отвечает `400` с общим `error.message`, а извлечённая причина `raw` — `prompt is too long: 250000 tokens > 200000 maximum`
- **THEN** `errorClass` — `badRequest` (класс по верхнему `error`), а `isContextOverflow` для этого сообщения истинно: статус в начале и фраза переполнения в причине

### Requirement: Отмена доходит до HTTP-запроса
Ядро НЕ SHALL создавать `http.Client`: все запросы SHALL идти через клиент хоста из `CoreLlmServices` (LLM-10). Отмена через `CancelToken` SHALL давать `ErrorEvent` со `stopReason: aborted` и `errorClass: aborted` в пределах одного цикла событий после отмены, отменять подписку на тело ответа и закрывать запрос (LLM-7). Редиректы SHALL обрабатываться вручную: только same-origin (схема, хост и порт совпадают) и не больше пяти; иначе — `badRequest` `redirect to another origin is not allowed`.

#### Scenario: Отмена посреди ответа
- **WHEN** во время стрима ответа `MockClient` токен отменяют
- **THEN** поток завершается `ErrorEvent(aborted)` до следующего события провайдера, подписка на тело отменена, и запрос закрыт (`openai_compatible_test.dart: cancel mid-stream yields ErrorEvent(aborted) and closes the request`)

#### Scenario: Редирект на чужой хост
- **WHEN** сервер отвечает 307 с `Location` на другой хост
- **THEN** запрос к другому хосту не отправляется, поток завершается `ErrorEvent` класса `badRequest`

### Requirement: Сторожевые таймеры стрима
`withWatchdogs` SHALL давать каждой попытке дочерний токен отмены и следить за двумя таймерами:
- `connect` — от вызова до первого события; по умолчанию 30 с;
- `idle` — между событиями внутреннего потока; по умолчанию 120 с.

`idle` SHALL сбрасываться `StartEvent` и каждым событием блока любого вида, включая рассуждение, и только ими: keep-alive его НЕ SHALL сбрасывать. У модели с `hiddenReasoning` до первого контентного блока SHALL действовать `idleReasoning` (по умолчанию 600 с) (LLM-16).

Срабатывание SHALL отменять только попытку и переписывать её `aborted` в `ErrorEvent` класса `timeout` с текстом §2.10.1 или §2.10.5. Пользовательская отмена SHALL оставаться `aborted`.

#### Scenario: Нет заголовков
- **WHEN** ответ не приходит 30 с по `FakeClock`
- **THEN** поток завершается `ErrorEvent` класса `timeout` с текстом `connect_stall: no response headers within 30 s (connect watchdog)`

#### Scenario: Рассуждение не считается простоем
- **WHEN** модель шлёт дельты рассуждения каждые 100 с в течение 400 с при `idle` 120 с
- **THEN** `timeout` не наступает; а при одних `ping` каждые 30 с `timeout` наступает через 120 с после последнего события

#### Scenario: Закрытое рассуждение
- **WHEN** у модели с `hiddenReasoning` после `StartEvent` 500 с нет событий, затем приходит текст
- **THEN** запрос не прерывается; а при 600 с тишины поток завершается `timeout` с текстом про hidden reasoning

### Requirement: Повтор только до видимого вывода
`withTransientRetry` SHALL повторять попытку только до фиксации: первый `BlockStartEvent` или `DoneEvent`. `StartEvent` SHALL буферизоваться до фиксации и уходить наружу ровно один раз.

После фиксации ни один декоратор НЕ SHALL повторять запрос и НЕ SHALL переключать модель (LLM-8). Классы `aborted`, `overflow`, `auth`, `badRequest`, `terminalFinish` НЕ SHALL повторяться (LLM-9).

**Бюджеты:**
- `network`, `timeout`, `server`, `unknown` — `maxAttempts` (по умолчанию 4 попытки) с задержкой equal jitter §2.10.2;
- `rateLimited` — отдельный бюджет `rateLimitRetries`.

**`Retry-After`.** Значение берётся из `retry-after-ms` или `retry-after` (секунды или HTTP-date). Значение больше `maxRetryAfter` прекращает повторы. Задержка повтора SHALL прерываться отменой хода.

**Итог.** Итоговая ошибка SHALL содержать историю попыток. Usage неудачных попыток SHALL суммироваться в итог.

#### Scenario: Сбой до и после вывода
- **WHEN** первая попытка обрывается сетевой ошибкой до первого блока, вторая — после первого блока
- **THEN** первая повторяется, а ошибка второй уходит наружу без повтора (`decorators_test.dart: network error before first block is retried, after first block is surfaced`)

#### Scenario: Неповторяемые классы
- **WHEN** попытка завершается `content_filter`, 401, переполнением или отменой
- **THEN** повторной попытки нет

#### Scenario: Долгий Retry-After
- **WHEN** ответ 429 несёт `Retry-After: 200`, а `maxRetryAfter` — 120 с
- **THEN** декоратор не ждёт и сразу отдаёт итоговую ошибку `rateLimited`

### Requirement: Резервная модель
`withFallback(chain, forModel, onNotice)` SHALL пробовать модели цепочки по порядку. Цепочка из одной модели SHALL делать декоратор прозрачным.

Переход к следующей модели происходит при `ErrorEvent` до фиксации с классом `rateLimited`, `server`, `network`, `timeout`, `auth` или `unknown`, если следующая модель есть. Переход SHALL сообщаться `FallbackNotice(from, to, cause)` без дополнительной задержки. Классы `aborted`, `overflow`, `badRequest`, `terminalFinish` НЕ SHALL переключать модель. Ошибка после фиксации SHALL уходить потребителю как есть.

Итоговое сообщение SHALL нести `ModelRef` модели, которая ответила, и сумму usage всех моделей.

#### Scenario: 429 до вывода
- **WHEN** модель A отвечает 429 до вывода, а модель B отвечает текстом
- **THEN** вызывается `onNotice(A → B, rateLimited)`, а итоговое сообщение несёт `ModelRef` модели B

#### Scenario: Ошибка после вывода не переключает
- **WHEN** модель A обрывается после первого блока
- **THEN** модель B не вызывается

### Requirement: Переполнение контекста
`isContextOverflow(message, contextWindow)` SHALL признавать переполнение по правилам §2.11:
- класс `overflow`, поставленный адаптером;
- ошибка 400/413/422 с одной из фраз переполнения без признаков rate limit;
- «тихое» переполнение: `stop` при `input + cacheRead > contextWindow`;
- `length` с нулевым output при входе не меньше 99 % окна.

Адаптер SHALL ставить по этим правилам `errorClass: overflow`. Тихие случаи SHALL становиться `ErrorEvent`.

#### Scenario: Фраза переполнения с признаком rate limit
- **WHEN** ошибка 400 содержит `context length` и `tokens per minute`
- **THEN** это не переполнение

#### Scenario: Тихое переполнение
- **WHEN** ответ завершился `stop`, а `input + cacheRead` больше окна модели
- **THEN** сообщение получает класс `overflow` и уходит как `ErrorEvent`

### Requirement: Usage и стоимость
`Usage` SHALL хранить `input` без кэшированных токенов, `output` (включая рассуждение), `cacheRead`, `cacheWrite`, необязательный `reasoning` и `UsageCost` в долларах. Стоимость SHALL считаться как сумма по категориям «токены × ставка / 10⁶»: в `finish` и в `fail`, потому что частичный ответ тоже стоит денег. При неизвестных ценах (`ModelRef.cost == null`) стоимость SHALL быть 0. Usage шага SHALL быть суммой всех попыток и моделей.

#### Scenario: Формула стоимости
- **WHEN** ответ с usage `input 1000, output 500, cacheRead 2000` получен от модели с ценами `3 / 15 / 0.3` за миллион
- **THEN** стоимость равна `0.003 + 0.0075 + 0.0006` долларов

### Requirement: Кэш промпта
Адаптер Anthropic SHALL ставить `cache_control: {"type": "ephemeral"}` не больше чем на три блока:
- системный промпт;
- последнее определение инструмента;
- последний блок последнего `user`-сообщения из транскрипта.

Блоки, которые существуют только в payload, SHALL стоять после этой метки.

Адаптер OpenAI-совместимого API SHALL отправлять `prompt_cache_key = context.cacheKey` только при `ProviderConfig.promptCacheKey == true` и непустом ключе; иначе поля в теле НЕ SHALL быть (LLM-12). Значение по умолчанию флага — `true` для хоста `api.openai.com` и `false` для остальных.

Одинаковый снимок транскрипта и набор инструментов SHALL давать побайтово одинаковые системный промпт и список схем в payload (LLM-11). `cacheRead` и `cacheWrite` SHALL заполняться из usage провайдера.

#### Scenario: Метки Anthropic
- **WHEN** три последовательных запроса одной сессии собираются из растущего транскрипта
- **THEN** в каждом ровно три метки на указанных местах, а `system` и `tools` побайтово одинаковы во всех трёх

#### Scenario: Ключ только при флаге
- **WHEN** запрос к `https://api.openai.com/v1` с `cacheKey: "sess-1"` и к `http://localhost:11434/v1` с тем же ключом собираются с флагами по умолчанию
- **THEN** первое тело содержит `"prompt_cache_key": "sess-1"`, второе — нет

### Requirement: Параметр уровня рассуждения
Адаптер SHALL отправлять параметр рассуждения только модели с `supportsReasoning` и непустым `ModelRef.reasoningEffort` (LLM-15). Форма параметра:
- Anthropic, `ModelRef.thinkingMode: adaptive`: `thinking: {"type": "adaptive", "display": "summarized"}` и `output_config: {"effort": <уровень>}`, без `budget_tokens`;
- Anthropic, `ModelRef.thinkingMode: budget`: `thinking` с бюджетом 2048 / 8192 / 16384 для `low` / `medium` / `high`, ограниченным `max_tokens − 1024`; бюджет меньше 1024 рассуждение не включает;
- `reasoningFormat: openai`: `reasoning_effort`;
- `reasoningFormat: openrouter`: `reasoning.effort`;
- `reasoningFormat: none`: ничего.

Значение `reasoningFormat` по умолчанию — `openrouter` для хоста `openrouter.ai`, иначе `openai`.

#### Scenario: Модель без рассуждения
- **WHEN** запрос собирается для модели без `supportsReasoning`
- **THEN** тело не содержит ни `thinking`, ни `output_config`, ни `reasoning_effort`, ни `reasoning`

#### Scenario: Адаптивное рассуждение Anthropic
- **WHEN** модель Anthropic с `thinkingMode: adaptive` и `maxOutputTokens: 1800` получает `reasoningEffort: high`
- **THEN** тело содержит `"thinking": {"type": "adaptive", "display": "summarized"}` и `"output_config": {"effort": "high"}` и не содержит `budget_tokens`

#### Scenario: Бюджет ограничен лимитом ответа
- **WHEN** модель Anthropic с `thinkingMode: budget` и `maxOutputTokens: 4096` получает `reasoningEffort: high`
- **THEN** `budget_tokens` равен 3072

### Requirement: Статический каталог моделей
Порт `ModelCatalog` SHALL быть единственным источником `ModelRef` для ядра. `StaticModelCatalog` SHALL работать без сети (LLM-13).

**Список моделей:** модели конфига или флагов бинаря в порядке объявления, дубликаты `ModelId` отбрасываются.

**`resolve`.** Каждое поле `ModelRef` (`contextWindow`, `maxOutputTokens`, `cost`, `supportsImages`, `supportsReasoning`, `hiddenReasoning`, `thinkingMode`) SHALL разрешаться первым непустым значением по порядку источников:
1. явное значение конфига;
2. встроенный каталог (точный id, затем самый длинный префикс-ключ до `-` или конца, затем то же для части после последнего `/`);
3. безопасные значения: окно 32 000, лимит ответа 4 096, без картинок и рассуждения, `thinkingMode: adaptive`, цены неизвестны.

Затем `maxOutputTokens := min(maxOutputTokens, contextWindow − 1024)`, но не меньше 256. Использование безопасного значения, кроме цен и `thinkingMode`, SHALL давать одну запись `llm.catalog.default_used` на модель за процесс. Модель вне списка SHALL давать `null`. `refresh()` статического каталога SHALL ничего не делать.

#### Scenario: Неизвестная модель
- **WHEN** модель из конфига отсутствует во встроенном каталоге и не имеет явных полей
- **THEN** `resolve` даёт безопасные значения, и `Logger` получает ровно одно предупреждение `llm.catalog.default_used` (`static_model_catalog_test.dart: unknown model resolves to safe defaults with one warning`)

#### Scenario: Префикс встроенного каталога
- **WHEN** разрешается модель `anthropic/claude-opus-5-5-20260101`, а во встроенной таблице есть ключ `claude-opus-5-5`
- **THEN** окно и лимит ответа берутся из этой записи

#### Scenario: Корректность встроенной таблицы
- **WHEN** проверяется каждая запись встроенного каталога
- **THEN** окно больше 0, а лимит ответа меньше окна, а у моделей Claude 5.x `thinkingMode: adaptive`

### Requirement: Фабрика и закрытые адаптеры
Хост SHALL получать функцию модели только через фабрики ядра:
- `createStreamFunction(ProviderConfig, CoreLlmServices)` — один провайдер;
- `createRoutedStreamFunction(List<ProviderConfig>, CoreLlmServices, {unavailable})` — несколько провайдеров конфигурации (design.md change `add-agent-configuration`, D11).

Фабрика одного провайдера собирает цепочку §2.10: адаптер → `withWatchdogs` → `withTransientRetry` → `withFallback`. `CoreLlmServices` несёт `http.Client`, `Clock`, `Random` и `Logger` хоста. Публичный барель ядра НЕ SHALL экспортировать `lib/src/llm/providers/*` (PKG-5).

Маршрутизирующая фабрика SHALL:
- выбирать цепочку `createStreamFunction` по `ModelRef.provider` и создавать её при первом запросе к провайдеру;
- для провайдера из `unavailable` (id → причина) возвращать поток с ошибкой класса `auth` и текстом причины без HTTP-запроса;
- для провайдера вне списка возвращать поток с ошибкой `badRequest` `unknown provider <id>`.

#### Scenario: Барель не раскрывает адаптеры
- **WHEN** проверяется файл `lib/codelab_agent_core.dart`
- **THEN** в нём нет экспорта `src/llm/providers/`

#### Scenario: Фабрика собирает устойчивую цепочку
- **WHEN** функция из фабрики получает сетевой сбой до вывода, а затем успешный ответ
- **THEN** потребитель видит один `StartEvent` и успешный ответ, а `Logger` — одну запись `llm.retry`

#### Scenario: Маршрут по провайдеру
- **WHEN** маршрутизирующая функция с провайдерами `a` (`MockClient` на `https://a.test`) и `b` (`https://b.test`) получает запрос модели `b/m`
- **THEN** HTTP-запрос уходит только на `https://b.test`, цепочка провайдера `a` не создана

#### Scenario: Провайдер без ключа
- **WHEN** провайдер `openai` передан в `unavailable` с причиной `API key variable OPENAI_API_KEY is not set`, а запрос идёт к модели `openai/gpt-4o`
- **THEN** поток завершается ошибкой класса `auth` с этим текстом, HTTP-клиент не получил ни одного запроса

### Requirement: Детерминированная модель для тестов
`ScriptedStreamFunction` SHALL строить ответы модели из сценария в формате блока `llm` golden-фикстуры (`agent-core-architecture` §14.7) и экспортироваться только из `package:codelab_agent_core/testing.dart`.

**Порядок шагов.** n-й запрос к модели получает n-й шаг. `expect` шага — утверждение о запросе (последнее сообщение, результат инструмента, список схем). Несовпадение SHALL давать провал с diff ожидаемого и фактического запроса. Лишний запрос и неиспользованный шаг SHALL давать провал.

**Ответы:**
- текст режется на дельты по 16 символов;
- `delayMs` идёт по `FakeClock`;
- `waitForCancel` ждёт отмены и даёт `ErrorEvent(aborted)`;
- `error` даёт `ErrorEvent` с указанным классом;
- в `text` и `thinking` подставляются `${cwd}` и `${sessionId}`.

#### Scenario: Шаги строго по порядку
- **WHEN** сценарий из двух шагов обслуживает два запроса
- **THEN** первый запрос получает первый шаг, второй — второй, независимо от содержимого запросов (`scripted_stream_function_test.dart: steps are served strictly in order`)

#### Scenario: Провал expect
- **WHEN** последнее сообщение запроса не содержит текст из `expect.lastMessage.$textContains`
- **THEN** проверка падает с diff ожидаемого и фактического запроса (`scripted_stream_function_test.dart: expect mismatch fails with request diff`)

#### Scenario: Лишний запрос и неиспользованный шаг
- **WHEN** модель запрашивают больше раз, чем шагов в сценарии, или меньше
- **THEN** проверка сценария падает и называет лишний запрос или неиспользованный шаг

### Requirement: Запись о HTTP-ошибке провайдера в логе
Адаптер провайдера SHALL писать запись лога `llm.provider_error` уровня `warning` (design.md change `log-provider-error-body`, D2, D7):
- на каждый HTTP-ответ провайдера со статусом не `200` и на ответ `200` без `text/event-stream` — с `source: http`;
- на каждое SSE-событие `error` Anthropic и каждый чанк с `error` OpenAI-совместимого API — с `source: stream`, `http_status: 200` и `content_type: text/event-stream`. «Телом» считается JSON события или чанка.

Запись пишется в том числе на каждую попытку перед повтором. Запись SHALL писаться независимо от режима диагностики и сборки хоста.

Поля записи:
- `source` (`http` или `stream`), `provider`, `model`, `http_status`, `error_class` (`LlmErrorClass.name`);
- `content_type` — медиатип до `;`;
- `body_chars` — длина прочитанного тела, и `body_truncated: true`, только если после достижения предела чтения пришёл ещё хотя бы один непустой кусок тела и он отброшен; тело, уложившееся в предел ровно, усечённым не считается;
- если значение есть и проходит проверку формата: `provider_error_code` (`error.code`), `provider_error_type` (`error.type`), `upstream_provider` (`error.metadata.provider_name`), `provider_request_id` (заголовок `x-request-id`, иначе `request-id`);
- поля `LlmContext.logFields`.

Формат идентификатора — `^[A-Za-z0-9][A-Za-z0-9 ._:/-]{0,63}$`, у `provider_request_id` — `^[A-Za-z0-9._:-]{1,128}$`. Значение другого формата SHALL опускаться. Значение, которое проходит формат, но распознаётся `literalSecretTag` или содержит точное непустое значение из `ProviderConfig.secrets`, SHALL опускаться целиком (fail closed), а не маскироваться. Запись НЕ SHALL содержать текст тела, `error.message`, `error.metadata.raw`, значения заголовков, кроме `provider_request_id` и `content_type`, и адрес запроса.

`LlmContext` SHALL иметь необязательное поле `logFields` (по умолчанию пустое). Цикл агента SHALL заполнять его `session_id` и `step`, суммаризатор сжатия — `session_id`. `logFields` НЕ SHALL влиять на тело и заголовки запроса к провайдеру.

#### Scenario: Ответ OpenRouter 400 с метаданными провайдера
- **WHEN** фейковый `http.Client` отвечает `400` с заголовками `content-type: application/json; charset=utf-8` и `x-request-id: gen-abc123`, с телом `{"error":{"code":400,"message":"Provider returned error","metadata":{"provider_name":"Anthropic","raw":"{\"error\":{\"message\":\"bad tool input\",\"param\":\"PARAM-MARKER-5c1e\"}}"}}}`, а `LlmContext.logFields` — `{session_id: s1, step: 2}`
- **THEN** лог содержит одну запись `llm.provider_error` уровня `warning` с `provider`, `model`, `http_status: 400`, `error_class: badRequest`, `content_type: application/json`, `provider_error_code: 400`, `upstream_provider: Anthropic`, `provider_request_id: gen-abc123`, `session_id: s1`, `step: 2`; ни одно поле не содержит `PARAM-MARKER-5c1e`, `bad tool input` и `Provider returned error`

#### Scenario: Значение неверного формата опускается
- **WHEN** тело ответа `400` содержит `"provider_name": "Anthropic\nfake=1"`, а `x-request-id` — строку длиной 300 символов
- **THEN** запись `llm.provider_error` не содержит полей `upstream_provider` и `provider_request_id`

#### Scenario: Идентификатор, похожий на секрет, опускается
- **WHEN** `ProviderConfig.secrets` содержит значение заголовка `opaque0123456789` (формат без шаблона §12.4), тело ответа `400` содержит `"provider_name": "sk-proj-0123456789abcdefghijklmn"`, `"code": "AKIAABCDEFGHIJKLMNOP"` и `"type": "opaque0123456789"`, а `x-request-id` — `req-opaque0123456789`
- **THEN** запись `llm.provider_error` не содержит полей `upstream_provider`, `provider_error_code`, `provider_error_type` и `provider_request_id`, и ни одно поле не содержит `opaque0123456789`, `sk-proj-0123456789abcdefghijklmn` и `AKIAABCDEFGHIJKLMNOP`

#### Scenario: Признак усечения чтения
- **WHEN** тело ответа `400` ровно 4000 символов приходит одним куском, а в другом случае за куском в 4000 символов приходит ещё один непустой кусок
- **THEN** в первом случае запись `llm.provider_error` не содержит `body_truncated`, во втором — содержит `body_truncated: true`

#### Scenario: Ответ 200 без потока событий
- **WHEN** провайдер отвечает `200` с `content-type: application/json` и телом `{"error":{"type":"invalid_request_error","message":"m"}}`
- **THEN** пишется запись `llm.provider_error` с `http_status: 200`, `provider_error_type: invalid_request_error` и `error_class: badRequest`

#### Scenario: Каждая попытка повтора
- **WHEN** политика повтора разрешает две попытки, и провайдер дважды отвечает `503`
- **THEN** лог содержит две записи `llm.provider_error` с `http_status: 503`, между ними — запись `llm.retry`

#### Scenario: Ошибка внутри потока OpenAI-совместимого API
- **WHEN** провайдер отвечает `200` с `text/event-stream` и заголовком `x-request-id: req-9`, а поток после чанка `Hi` содержит чанк `{"error":{"message":"Upstream overloaded","type":"server_error","code":"overloaded"}}`
- **THEN** лог содержит одну запись `llm.provider_error` с `source: stream`, `http_status: 200`, `content_type: text/event-stream`, `provider_error_code: overloaded`, `provider_error_type: server_error`, `provider_request_id: req-9`, `error_class: server` и без текста `Upstream overloaded`

#### Scenario: Событие error Anthropic
- **WHEN** поток Anthropic содержит событие `error` с типом `overloaded_error`
- **THEN** лог содержит одну запись `llm.provider_error` с `source: stream`, `provider_error_type: overloaded_error` и `error_class: server`

#### Scenario: Сетевой сбой не охвачен
- **WHEN** `http.Client` бросает `ClientException` до ответа, или поток тела обрывается
- **THEN** записи `llm.provider_error` нет; `errorMessage` — как раньше (`connection failed: <тип>`)

#### Scenario: Поля корреляции не уходят провайдеру
- **WHEN** один и тот же запрос отправляется с `logFields` `{session_id: s1, step: 2}` и без них
- **THEN** тела и заголовки обоих HTTP-запросов совпадают побайтно

### Requirement: Тело HTTP-ошибки провайдера в режиме диагностики
`CoreLlmServices` SHALL иметь признак `logProviderErrorBodies` (по умолчанию `false`). При `true` адаптер SHALL писать вслед за каждой записью `llm.provider_error` (HTTP и поток) запись `llm.provider_error.body` уровня `info`. У ошибки внутри потока тело — JSON события или чанка. В записи — те же `provider`, `model`, `http_status`, поля `LlmContext.logFields`, а также `body` (тело после маскирования) и `body_truncated` (design.md change `log-provider-error-body`, D3, D4). При `false` запись `llm.provider_error.body` НЕ SHALL писаться, и текст тела НЕ SHALL попадать ни в одну запись лога, кроме того, что уже вошло в `errorMessage`.

Маскирование тела SHALL выполняться средствами ядра, без нового набора шаблонов, по шагам:
0. До маскирования управляющие символы C0 (кроме `\n` и `\t`), `U+007F` и C1 (`U+0080`–`U+009F`) SHALL заменяться пробелом, а не `U+FFFD`: у текстового тела — во всём теле, у JSON-тела — в каждой строке-значении и в каждом имени ключа.
1. У JSON-тела (объект или массив) имя ключа SHALL проходить шаг 2, значение под ключом с секретным именем (`isSecretLikeName`) SHALL заменяться на `<redacted>` целиком. Строка, которая начинается с `{` или `[` и разбирается как JSON, обходится так же; прочие строковые значения проходят шаг 2; результат кодируется обратно в JSON. Текстовое тело, в том числе не разобравшийся JSON, проходит шаг 2 целиком, после чего каждый перевод строки `\n` SHALL заменяться двумя символами `\n` (обратная косая и `n`), чтобы тело не подделывало строки лога; `\t` сохраняется.
2. Точные значения `ProviderConfig.secrets` заменяются на `[REDACTED]`. Каждый адрес `http(s)://…` проходит `maskUrl`. Затем `maskInlineSecretSpans`:
   - пары JSON `"имя": "значение"` с секретным именем, в том числе экранированные (`\"имя\":\"значение\"`) и с оборванным значением без закрывающей кавычки, SHALL получать значение `[REDACTED:json-key]` до закрывающей кавычки или до конца текста;
   - участки литеральных секретов по таблице §12.4 (`inline_secrets.dart`) по всему тексту заменяются на `[REDACTED:<tag>]`; `${…}` в теле и причине НЕ SHALL считаться ссылкой конфигурации и маскируется как обычный текст;
   - при переполнении числа участков вся строка заменяется на `<redacted: too many secrets>`.
3. Тело обрезается до 2000 символов после маскирования, без разрыва суррогатной пары. `body_truncated` записи `llm.provider_error.body` — `true`, если обрезано маскированное тело или чтение (requirement «Запись о HTTP-ошибке провайдера в логе»).

Независимо от признака в `errorMessage`, `AgentError`, журнал сессии, следующий запрос к модели и ACP-вывод агента (ответ `session/prompt`, `session/update`) из тела SHALL попадать только части, перечисленные в requirement «Классификация ошибок провайдера».

#### Scenario: Без режима тела нет
- **WHEN** `logProviderErrorBodies` — `false`, и провайдер отвечает `400` с телом, где в `metadata.raw` поле `param` равно `PARAM-MARKER-5c1e`
- **THEN** ни одна запись лога не содержит `PARAM-MARKER-5c1e`, записи `llm.provider_error.body` нет

#### Scenario: В режиме тело записано
- **WHEN** `logProviderErrorBodies` — `true`, и ответ тот же
- **THEN** запись `llm.provider_error.body` уровня `info` содержит `PARAM-MARKER-5c1e` в поле `body`, `http_status: 400` и поля `logFields`

#### Scenario: Ключ, заголовок и токены маскируются
- **WHEN** в режиме ключ провайдера `sk-live-0123456789abcdefghij`, а тело `400` повторяет его, содержит `"authorization":"Bearer abcdefghijklmnop123"`, строку `ghp_` и 36 символов токена GitHub внутри `metadata.raw`, а также адрес `https://user:pa55w0rd@proxy.test/v1?api_key=zzzzzzzz`
- **THEN** `body` не содержит ни значения ключа, ни `abcdefghijklmnop123`, ни токена GitHub, ни `pa55w0rd`, ни `zzzzzzzz`; значение ключа заменено на `[REDACTED]`, значение `authorization` — на `<redacted>`, токен GitHub — на `[REDACTED:github]`, а хост `proxy.test` адреса сохранён

#### Scenario: Секрет на границе чтения не утекает
- **WHEN** в режиме тело длиной 5000 символов содержит значение ключа провайдера, начинающееся на позиции 3990
- **THEN** `body` не длиннее 2001 символа (2000 и `…`), `body_truncated: true`, и ни одна подстрока ключа длиной 4 и более символов в `body` не входит

#### Scenario: Полное тело не попадает в журнал и ACP
- **WHEN** ход агента в режиме `logProviderErrorBodies: true` завершается ответом провайдера `400`, где `metadata.raw` — `{"error":{"message":"bad tool input","param":"PARAM-MARKER-5c1e"}}`
- **THEN** `errorMessage`, событие `AgentError`, записи журнала сессии и ответ ACP `session/prompt` (`data.codelab.message`) содержат `bad tool input`, но не содержат `PARAM-MARKER-5c1e`; маркер есть только в записи `llm.provider_error.body`

#### Scenario: Тело ошибки внутри потока в режиме
- **WHEN** в режиме чанк потока OpenAI-совместимого API — `{"error":{"message":"m","metadata":{"raw":"{\"error\":{\"message\":\"r\",\"param\":\"PARAM-MARKER-5c1e\"}}"},"api_key":"sk-live-0123456789abcdefghij"}}`
- **THEN** запись `llm.provider_error.body` с `source: stream` содержит `PARAM-MARKER-5c1e` и не содержит значения `api_key`; `errorMessage` содержит `: r` и не содержит `PARAM-MARKER-5c1e`; без режима маркера нет ни в одной записи лога

#### Scenario: Управляющие символы текстового тела
- **WHEN** в режиме провайдер отвечает `502` с телом `text/plain` `bad\u001b[31m gateway\r\nlevel=error\u0085x`
- **THEN** `body` — `bad [31m gateway \nlevel=error x`, где `\n` — два символа (обратная косая и `n`); `body` не содержит `\u001b`, `\r`, `\u0085`, `U+FFFD` и настоящего перевода строки

#### Scenario: Управляющий символ не склеивает токен
- **WHEN** в режиме текстовое тело содержит `Authorization: Bearer\u0000abcdefghijklmnop123`
- **THEN** `body` содержит `Bearer [REDACTED:bearer]` и не содержит `abcdefghijklmnop123`

#### Scenario: Управляющие символы в JSON-теле
- **WHEN** в режиме JSON-тело — `{"error":{"message":"a\u0085b","x\u0007y":"z"}}` (`\u0085` и `\u0007` — экранирование JSON)
- **THEN** `body` — корректный JSON, строка сообщения в нём — `a b`, имя ключа — `x y`

#### Scenario: Ссылка-обёртка в теле не прячет секрет
- **WHEN** в режиме текстовое тело содержит `${sk-ant-0123456789abcdefghijklmn}`
- **THEN** `body` содержит `[REDACTED:sk]` и не содержит `0123456789abcdefghijklmn`

#### Scenario: Оборванное значение секретного ключа в усечённом теле
- **WHEN** в режиме тело не разбирается как JSON, потому что оборвано внутри значения: `{"error":{"message":"m","password":"hunter2hunter2hunt`
- **THEN** `body` содержит `"password":"[REDACTED:json-key]` и не содержит `hunter2`

#### Scenario: Секрет в имени JSON-ключа
- **WHEN** в режиме JSON-тело — `{"error":{"sk-proj-0123456789abcdefghijklmn":"x"}}`
- **THEN** `body` содержит `[REDACTED:sk]` и не содержит `0123456789abcdefghijklmn`

