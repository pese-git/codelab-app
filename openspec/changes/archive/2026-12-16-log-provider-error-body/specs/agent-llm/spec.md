## MODIFIED Requirements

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

## ADDED Requirements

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
