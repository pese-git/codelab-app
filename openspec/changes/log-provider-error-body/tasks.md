Порядок: 0 → 1 → 2 → 3 → 4 → 5 → 6. Задачи 3 и 4 можно делать параллельно после 1.6; 5 — после 4.2; 6 — последней. Пара 1.7–1.8 (видимая причина) не зависит от 1.3–1.6 и может идти первой.

Исполнители:
- `[agent]` — `agent-core-engineer`: `codelab_agent_core`, `codelab_agent_io`, `codelab_embedded`, `apps/codelab_agent`;
- `[client]` — `client-engineer`: `apps/codelab_cli` (задача 5).

Документацию в 0.1 правит `codelab-architect`, в 6.1 — `docs-writer`. Задач `[protocol]`, `[desktop]`, `[site]` нет: форма ACP, фикстуры, app и сайт не меняются (design.md, D1, D8, D9).

TDD (`codelab_agent_core/AGENTS.md` §2): каждая пара начинается с красного теста. Красный тест коммитится отдельно до кода — только по явной просьбе пользователя. Тесты-закрепления (поведение уже верное) помечены «зелёный сразу».

## 0. Документы

- [x] 0.1 `[agent]` Документы ядра до кода («сначала документ», `codelab_agent_core/AGENTS.md`; исполнитель — `codelab-architect`, после одобрения change; design.md, D2–D7):
  - `docs/architecture/proposals/agent-core/12-observability-and-errors.md`:
    - §12.3: строки `llm.provider_error`, `llm.provider_error.body`, `llm.provider_error.body_enabled` с полями;
    - §12.3: исключение из правила «тексты не на `info`» для записей явных режимов диагностики (D3);
    - §12.4.2: точка применения «тело HTTP-ошибки провайдера» и связь с PRV-16 (D7);
  - `docs/architecture/proposals/agent-core/02-llm-contract.md` §2.9: формат `errorMessage` с `(upstream: …)` и причиной (D9), для ошибок внутри потока — форма без статуса (D7; там же §2.8, ветки `error` обоих адаптеров), пределы 500 и 200 символов, политика эха (D5); полное тело — в лог по D2/D3; `LlmContext.logFields`;
  - `docs/architecture/proposals/agent-core/13-acp-adapter.md` §13.8: пример `data.codelab.message` с причиной; форма не меняется;
  - `docs/architecture/observability.md` §13: маскирование тела провайдера в ядре до `HostLogger`; таблица «где искать» (D10);
  - `packages/dart/codelab_agent_core/AGENTS.md` §5: новый внутренний потребитель распознавания (`maskInlineSecretSpans`).

## 1. Ядро: маскирование и записи (`codelab_agent_core`)

- [x] 1.1 `[agent]` Красные тесты маскирования (agent-llm «Тело HTTP-ошибки провайдера в режиме диагностики», сценарии «Ключ, заголовок и токены маскируются», «Секрет на границе чтения не утекает», «Управляющие символы текстового тела»): `test/llm/provider_error_body_mask_test.dart`. Функция `maskProviderErrorBody`:
  - JSON с `authorization` и `x-api-key` даёт `<redacted>`;
  - точный секрет даёт `[REDACTED]`;
  - `ghp_…`, `sk-…`, `Bearer …`, JWT и PEM внутри строки `metadata.raw` дают `[REDACTED:<tag>]`;
  - адрес с userinfo и `api_key=` теряет учётные данные, хост сохраняется;
  - переполнение участков заменяет всю строку;
  - обрезка до 2000 символов без разрыва суррогатной пары, `…`;
  - секрет на позиции 3990 тела длиной 5000 не оставляет подстрок длиной 4 и более;
  - у текстового тела `\u001b`, `\r` и C1 (`\u0085`) дают пробел, а не `U+FFFD`; нормализация до маскирования; `\n` экранируется как литерал `\n` (две буквы), настоящего перевода строки в `body` нет (уточнено по итогам ревью 2026-12-01, design.md «Изменения по итогам ревью», п. 1);
  - повторное маскирование ничего не меняет.
- [x] 1.2 `[agent]` Реализация 1.1 (design.md, D4):
  - `maskInlineSecretSpans` в `lib/src/config/inline_secrets.dart` — внутренняя, в барель не экспортируется; тест `inline_secrets_test.dart` закрепляет, что `show` барели не изменился;
  - `maskProviderErrorBody` в новом `lib/src/llm/providers/provider_error_log.dart` на `redactSecrets`, `maskUrl`, `isSecretLikeName`;
  - doc-комментарии по §15 корневого `AGENTS.md`.
- [x] 1.3 `[agent]` Красные тесты метаданных (agent-llm «Запись о HTTP-ошибке провайдера в логе», сценарии «Ответ OpenRouter 400 с метаданными провайдера», «Значение неверного формата опускается», «Ответ 200 без потока событий», «Каждая попытка повтора», «Сетевой сбой не охвачен»): `test/llm/provider_error_log_test.dart`. В записях HTTP-ошибок проверяется `source: http`. В тестах — `MockClient`, `RecordingLogger`, `FakeClock`, оба адаптера (`openaiChat`, `anthropicMessages`). Закрепления (зелёные сразу): `errorMessage`, `errorClass` и `retryAfter` совпадают с прежними для каждого статуса таблицы `error_classification_test.dart`.
- [x] 1.4 `[agent]` Реализация 1.3 (D2, D7): запись `llm.provider_error` из `acceptEventStream`. Логгер приходит параметром от адаптеров (`services.logger`). Проверки формата идентификаторов, `content_type` до `;`, `body_chars` и `body_truncated` из `readErrorBody`.
- [x] 1.5 `[agent]` Красные тесты режима (сценарии «Без режима тела нет», «В режиме тело записано»): `test/llm/provider_error_log_test.dart`.
  - `CoreLlmServices` без признака — записи `llm.provider_error.body` нет, маркер `PARAM-MARKER-5c1e` не встречается ни в одной записи, включая `fields` и `error`;
  - с `logProviderErrorBodies: true` — запись `info` с маркером в `body`.
- [x] 1.6 `[agent]` Реализация 1.5 (D3): поле `CoreLlmServices.logProviderErrorBodies` (по умолчанию `false`, `const`-конструктор сохраняется), запись `llm.provider_error.body`.
- [x] 1.7 `[agent]` Красные тесты видимой причины (agent-llm MODIFIED «Классификация ошибок провайдера», сценарии «Причина вышестоящего провайдера видна», «Только поле сообщения, без остального raw», «Текстовый raw — короткая первая строка», «Причина маскируется и обрезается», «Неверное имя вышестоящего провайдера опускается», «Переполнение у вышестоящего провайдера»; design.md, D5, D9):
  - `test/llm/error_classification_test.dart`, группа `describeHttpError`: новые случаи (OpenRouter с JSON-строкой `raw` Anthropic, `raw` — объект, `raw` — текст, дубль причины и `message`, `prompt_cache_key` в причине);
  - закрепления (зелёные сразу): прежние ожидания группы (`openai 401: Incorrect API key provided`, `local 503: Service Unavailable`, предел 2000, вычистка ключа), `openai_compatible_test.dart:298`, `overflow_detection_test.dart`, таблица классов — без изменений;
  - `test/llm/openai_compatible_test.dart`: `200` с JSON `error` и `metadata` — тот же формат через `streamErrorText`;
  - `test/loop/…`: отказ `400` OpenRouter с причиной `tool_use … tool_result` даёт один ремонт пар (`isPairingError`, D9).
- [x] 1.8 `[agent]` Реализация 1.7 (D9): извлечение `upstream` и `reason` в `http_support.dart` (`_ErrorInfo` читает `metadata`), маскирование причины функциями D4, сведение в одну строку, обрезка 500/200, порядок частей. `classifyHttpError` не меняется. Верхний `error.message` маскируется только точными секретами, как сейчас (Q6). Doc-комментарии `describeHttpError` и `streamErrorText` обновляются (§15).
- [x] 1.9 `[agent]` Красные тесты ошибок внутри потока на оба адаптера (agent-llm, сценарии «Причина в чанке потока OpenRouter», «Событие error Anthropic без metadata», «Ошибка внутри потока OpenAI-совместимого API», «Событие error Anthropic», «Тело ошибки внутри потока в режиме»; design.md, D7):
  - новые SSE-фикстуры `test/fixtures/sse/openai/error_chunk_upstream.sse` (чанк `Hi`, затем чанк `error` OpenRouter с `metadata.provider_name` и JSON-строкой `raw`, маркер в `param`, `api_key` в объекте) и `test/fixtures/sse/anthropic/error_event_upstream.sse` (событие `error` с `metadata` и литеральным токеном `ghp_…` в сообщении);
  - `test/llm/openai_compatible_test.dart`: на `error_chunk_upstream.sse` — `errorMessage` без статуса с `(upstream: …)` и причиной; `content == [TextContent('Hi')]`; одна запись `llm.provider_error` с `source: stream`, `http_status: 200`, `provider_request_id` из заголовка ответа; без режима — маркера нет ни в одной записи, в режиме — `llm.provider_error.body` с маркером и без значения `api_key`;
  - `test/llm/anthropic_test.dart`: то же на `error_event_upstream.sse`; токен в `errorMessage` и в `body` заменён на `[REDACTED:github]`;
  - закрепления (зелёные сразу): `error_chunk.sse` — `errorClass: server`, `errorMessage` содержит `Upstream overloaded`; `overloaded_error.sse` — `server`, `Overloaded`, `content == [TextContent('Par')]`; повтор после видимого вывода не делается (LLM-8).
- [x] 1.10 `[agent]` Реализация 1.9 (D7, D9): ветки `case 'error'` в `anthropic.dart` и `_handle` в `openai_compatible.dart` передают объект ошибки, исходный JSON события или чанка и логгер в общую точку `http_support.dart`. Там `streamErrorText` строит причину, пишутся записи `llm.provider_error` (`source: stream`) и, в режиме, `llm.provider_error.body`. `classifyStreamError` не меняется.

- [x] 1.11 `[agent]` Тесты по итогам ревью безопасности (design.md «Изменения по итогам ревью», пп. 1–4; agent-llm, сценарии «Управляющий символ не склеивает токен», «Управляющие символы в JSON-теле», «Ссылка-обёртка в теле не прячет секрет», «Оборванное значение секретного ключа в усечённом теле», «Секрет в имени JSON-ключа», «Текстовый raw — короткая первая строка», «Секрет на границе 200 символов текстового raw», «Усечённый JSON в raw — причина опускается», «raw — массив», «Неверное имя вышестоящего провайдера опускается», «Идентификатор, похожий на секрет, опускается», «Признак усечения чтения»). Исполнитель сверяет с уже написанными тестами `provider_error_body_mask_test.dart`, `provider_error_log_test.dart`, `error_classification_test.dart`, `inline_secrets_test.dart` и добавляет недостающие; для поведения, которое код уже реализует, тесты — закрепления (зелёные сразу). Красным ожидается только случай `provider_error_type`/`provider_error_code` с точным значением секрета конфигурации без шаблона §12.4 (`opaque0123456789`) — он уходит в 1.12.
- [x] 1.12 `[agent]` Реализация 1.11 (design.md D2, «Изменения по итогам ревью», п. 3): `ProviderErrorLog.write` передаёт `config.secrets` в `safeIdentifier` и для `error.code`, и для `error.type` (сейчас — только для `upstream_provider` и `provider_request_id`). Doc-комментарий `safeIdentifier` уже описывает оба признака.

## 2. Ядро: корреляция и сквозная проверка (`codelab_agent_core`)

- [x] 2.1 `[agent]` Красные тесты корреляции (сценарии «Ответ OpenRouter 400 …» — поля `session_id` и `step`; «Поля корреляции не уходят провайдеру»):
  - `test/llm/provider_error_log_test.dart`: `LlmContext(logFields: …)` даёт поля в обеих записях;
  - `test/llm/openai_request_test.dart` и `anthropic_test.dart`: тело и заголовки запроса побайтно совпадают с `logFields` и без них;
  - `test/loop/…`: шаг цикла с ответом `400` даёт `session_id` сессии и номер шага;
  - `test/compaction/…`: суммаризатор даёт `session_id`.
- [x] 2.2 `[agent]` Реализация 2.1 (D6): поле `LlmContext.logFields` (неизменяемое, по умолчанию `const {}`); заполнение в `agent_loop.dart` (контекст шага) и `summarizer.dart`; адаптеры добавляют поля к записям.
- [x] 2.3 `[agent]` Сквозной тест (сценарий «Полное тело не попадает в журнал и ACP»): `test/llm/provider_error_body_not_in_journal_test.dart`. Ход `AgentRuntime` на `MockClient` с ответом `400`, где `metadata.raw` — `{"error":{"message":"bad tool input","param":"PARAM-MARKER-5c1e"}}`, режим включён. `bad tool input` есть в `errorMessage`, `AgentError` и записях `MemorySessionStore`; маркера нет там и в контексте следующего запроса; маркер есть только в `llm.provider_error.body`. Ожидаемо зелёный после 1.8 и 2.2; если красный — исправление в ядре.
- [x] 2.4 `[agent]` ACP-проверка видимой причины (зелёный после 1.8): `codelab_agent_acp` тест сервера на `MockClient` — ответ `session/prompt` `-32603`, `data.codelab.message` содержит `(upstream: Anthropic): bad tool input`, `errorClass: badRequest`, `retryable: false`, других полей в `data.codelab` нет. Golden-фикстуры не меняются (их текст — из сценария модели).

## 3. Бинарь (`apps/codelab_agent`, `codelab_agent_io`)

- [x] 3.1 `[agent]` Красные тесты (agent-binary «Режим диагностики ошибок провайдера в бинаре», сценарии «Режим выключен по умолчанию», «Флаг включает тело», «Переменная без предупреждения»):
  - `serve_args_test.dart`: `--debug-llm-errors` и `CODELAB_DEBUG_LLM_ERRORS=1` включают признак, без них — `false`, уровень лога не меняется;
  - `codelab_agent_io` `environment_layer_test.dart`: переменная без `config.env.unknown`;
  - тест хоста на `--llm-script` или фейковом провайдере: запись `llm.provider_error.body_enabled` один раз при старте, `llm.provider_error.body` в stderr только с флагом;
  - сценарий «Тело в файле лога»: с `--log-file` запись в файле JSON Lines `0600`, других файлов нет.
- [x] 3.2 `[agent]` Реализация 3.1: флаг и справка (`may include fragments of the request`) в `serve_args.dart`, передача в `CoreLlmServices` в `agent_host.dart` (одни сервисы на процесс, перезагрузка конфига их переиспользует), запись `body_enabled`, переменная в `environment_layer.dart`.

## 4. Встроенный агент (`codelab_embedded`)

- [x] 4.1 `[agent]` Красные тесты (embedded-agent «Режим диагностики ошибок провайдера встроенного агента», сценарии «Встроенный агент без переменной», «Встроенный агент с переменной», «Параметр открывателя», «Режим переживает перезагрузку конфига»): `test/io/local_opener_…_test.dart` на `MockClient`. Лог открывателя, события клиента в паре `InProcessAcpLink`, ответ `session/prompt` без маркера; после перезагрузки конфига запись `body` остаётся.
- [x] 4.2 `[agent]` Реализация 4.1: параметр `debugLlmErrors` (по умолчанию `false`) и чтение `CODELAB_DEBUG_LLM_ERRORS` в `local_opener.dart`, поле в `EmbeddedHostServices`, передача в `CoreLlmServices` в `modelsFor` `create_embedded_agent.dart`, запись `body_enabled`. Барель `codelab_embedded.dart` не получает новых импортов.

## 5. CLI (`apps/codelab_cli`)

- [x] 5.1 `[client]` Красные тесты (codelab-cli «Флаг --debug-llm-errors встроенного агента CLI», сценарии «Флаг без --verbose», «Без флага», «Флаг и --debug-secrets»; design.md, D11):
  - `cli_args_test.dart`: флаг разбирается, справка упоминает фрагменты запроса;
  - `embedded_logger_test.dart`: фильтр событий — только `llm.provider_error*` (и `secrets.lookup` с `--debug-secrets`) без `--verbose`, с `--verbose` — всё;
  - `composition_root_test.dart` или e2e на сценарном открывателе: флаг доходит до `localEmbeddedAgentOpener(debugLlmErrors: true)`, stdout без маркера.
- [x] 5.2 `[client]` Реализация 5.1: флаг в `cli_args.dart`, передача в `composition_root.dart` и `run.dart`, обобщение `CliEmbeddedLogger.secretLookupsOnly` до набора разрешённых событий (без нового класса). `package:codelab_agent_*` не импортируется (PKG-4).

## 6. Документация и проверки

- [x] 6.1 `[agent]` Продуктовая документация (исполнитель — `docs-writer`, стандарт `.claude/skills/codelab-docs/SKILL.md`):
  - во все документы ниже — таблица «где искать записи» из design.md, D10, для своего хоста;
  - `docs/ops/environment.md` — переменная;
  - `apps/codelab_cli/doc/user/11-reference.md` — флаг `--debug-llm-errors`;
  - `apps/codelab_cli/doc/user/` и `apps/codelab_desktop/doc/` — раздел о тексте ошибки провайдера в ленте, если описан формат ошибки (новый вид `… (upstream: …): <причина>`);
  - `apps/codelab_agent/doc/operations.md` — флаг, переменная, записи, предупреждение об эхе запроса;
  - `apps/codelab_agent/doc/user/10-data-and-logs.md` — как диагностировать `Provider returned error`;
  - `apps/codelab_cli/doc/operations.md` — флаг и переменная, вывод без `--verbose`, перенаправление `2>` в файл;
  - `apps/codelab_desktop/doc/operations.md` — переменная при запуске, где искать запись (`application.log`, окно журнала);
  - `packages/dart/codelab_agent_core/doc/10-observability-and-errors.md` — события, `CoreLlmServices.logProviderErrorBodies`, `LlmContext.logFields`.
- [x] 6.2 `[agent]` Проверка затронутого (корневой `AGENTS.md` §21; исполнитель — `check-runner`):
  - `fvm dart format --set-exit-if-changed` по изменённым файлам;
  - `fvm dart analyze` в `codelab_agent_core`, `codelab_agent_io`, `codelab_embedded`, `apps/codelab_agent`, `apps/codelab_cli`; из-за изменения публичного API ядра — ещё в `codelab_agent_acp`, `codelab_agent_mcp`, `codelab_setup`;
  - тесты этих пакетов;
  - `melos run conformance:agent`, `conformance:embedded` (закрепляют, что ACP не изменился), `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`, `guard`;
  - `openspec validate log-provider-error-body --strict`.
