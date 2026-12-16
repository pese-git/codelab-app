## Why

На ответ OpenRouter `400` пользователь видит только `openrouter 400: Provider returned error` (`errorClass: badRequest`, `retryable: false`). Это общее сообщение шлюза. Настоящая причина лежит в теле ответа: `error.metadata.raw` (ответ вышестоящего провайдера) и `error.metadata.provider_name`. Агент тело не сохраняет нигде. Цепочка (сверено с `develop`, `6c828584`):

- `packages/dart/codelab_agent_core/lib/src/llm/providers/http_support.dart`, `acceptEventStream`: при статусе не `200` читает тело (`readErrorBody`, до ~4000 символов), отдаёт его `classifyHttpError` и `describeHttpError` и больше не использует;
- `describeHttpError` берёт из тела только `error.message` (`_ErrorInfo.parse`), обрезает до 2000 символов, вычищает `ProviderConfig.secrets`. Поле `metadata` в `_ErrorInfo` не читается;
- ни одна запись лога ядра на HTTP-ошибку провайдера не пишется: `llm.request.end` из таблицы §12.3 `agent-core/12-observability-and-errors.md` не реализован, `llm.retry` несёт только класс;
- в журнал сессии (`~/.codelab/sessions/…/*.jsonl`) попадает `AssistantMessage.errorMessage` — та же строка `openrouter 400: Provider returned error`.

Итог: причину отказа нельзя установить ни по журналу сессии, ни по логу агента, ни по логу приложения. Это нарушение `AGENTS.md` §2 (приоритет 5) и §16: значимые protocol errors должны оставаться диагностируемыми.

## What Changes

- **Причина ошибки в `errorMessage`, а значит в ленте и ACP**, как в Claude Code (решение пользователя 2026-11-30; design.md, D9). Формат: `<provider> <status>: <message>[ (upstream: <upstream>)][: <reason>]`. Пример: `openrouter 400: Provider returned error (upstream: Anthropic): messages.1.content.0: tool_use input should be a valid dictionary`. Что входит:
  - `<upstream>` — `metadata.provider_name` проверенного формата;
  - `<reason>` — только поле сообщения из `metadata.raw` (`error.message`, `message`, строковое `error`), а у не-JSON `raw` — первая строка, не длиннее 200 символов. JSON-подобный `raw`, который не разобрался, причины не даёт. Сырое тело в видимый текст не идёт (D5);
  - причина сводится в одну строку, затем проходит маскирование D4 (точные секреты, `maskUrl`, шаблоны §12.4) и только потом обрезается до 500 символов (у текстового `raw` — до 200).

  Статус HTTP остаётся в начале. Форма ACP не меняется: `data.codelab.message` по-прежнему строка. Меняется требование agent-llm «Классификация ошибок провайдера» (MODIFIED).
- **Ошибки внутри потока** (решение пользователя 2026-12-01; D7): SSE-событие `error` Anthropic и чанк с `error` OpenAI-совместимого API, в том числе OpenRouter с `metadata.raw`, получают ту же причину в `errorMessage` (форма без статуса: `<provider>: <message>[ (upstream: …)][: <reason>]`), те же записи `llm.provider_error` (`source: stream`) и `llm.provider_error.body` (только в режиме) и то же маскирование. Сетевые сбои и отказ в редиректе вне scope: тела нет.
- **Запись `llm.provider_error` на каждую HTTP-ошибку провайдера** (`warning`, всегда, в том числе в release; design.md, D2). Поля — только метаданные, которые формирует наш код: `provider`, `model`, `http_status`, `error_class`, `content_type`, `body_chars`. Из тела и заголовков берутся короткие идентификаторы, если они проходят проверку формата: `provider_error_code`, `provider_error_type`, `upstream_provider` (`error.metadata.provider_name` OpenRouter) и `provider_request_id` (заголовки `x-request-id` или `request-id`). Свободного текста тела в записи нет.
- **Запись `llm.provider_error.body` — тело ответа после маскирования** (`info`, только в режиме диагностики; D3, D4). Режим по умолчанию выключен во всех хостах и сборках. Включают его явно, как `--debug` в Claude Code: переменная `CODELAB_DEBUG_LLM_ERRORS=1` (все хосты), флаг `codelab-agent serve --debug-llm-errors` и флаг `codelab --debug-llm-errors` встроенного агента CLI (D11). CLI без `--verbose` выводит в stderr только записи `llm.provider_error*`, как `--debug-secrets`. Уровень лога режим не меняет. В ядре признак передаётся полем `CoreLlmServices.logProviderErrorBodies` (по умолчанию `false`).
- **Маскирование тела существующими средствами ядра** (D4). Применяются точные значения `ProviderConfig.secrets` (`redactSecrets`) и участки литеральных секретов по таблице §12.4 (`inline_secrets.dart`: `sk-…`, GitHub, AWS, Google, Slack, JWT, `Bearer`, PEM, присваивание секрета, URL с паролем). Адреса проходят `maskUrl`: без userinfo, секретные параметры скрыты. У JSON-тела значения под секретными именами ключей (`isSecretLikeName`: `authorization`, `api_key`, `token` …) заменяются целиком. Управляющие символы до маскирования заменяются пробелом, перевод строки текстового тела экранируется. После маскирования тело обрезается до 2000 символов. Нового набора шаблонов нет.
- **Корреляция** (D6). `LlmContext` получает необязательное поле `logFields`. Его заполняют цикл (`session_id`, `step`) и суммаризатор сжатия (`session_id`). Адаптер добавляет эти поля к обеим записям. Провайдеру поля не отправляются.
- **Где искать записи** (D10):
  - `codelab-agent` — stderr и файл `--log-file` / `CODELAB_LOG_FILE` / `logging.file` (файла по умолчанию нет);
  - внешний агент app — журнал app;
  - app со встроенным агентом — `~/Library/Application Support/com.openidealab.codelab/logs/application.log` в release, консоль в debug, окно журнала;
  - CLI — stderr (в файл — перенаправлением `2>`).

  Таблица переходит в документацию.
- **Что не меняется** (D1). Не меняются `errorClass` и классификация, набор полей `AssistantMessage` и формат журнала, форма ACP (`-32603`, `data.codelab` с `errorClass`, `message`, `retryable`) и golden-фикстуры: их текст ошибки задаёт сценарий модели, а не HTTP-адаптер. Полное тело не попадает в текст, который видят пользователь и модель.
- **Документы** (задача 0.1, до кода): `agent-core/12-observability-and-errors.md` (§12.3: события и правило уровня, §12.4.2: точка применения), `agent-core/02-llm-contract.md` §2.9 (формат `errorMessage` с причиной), `agent-core/13-acp-adapter.md` §13.8 (пример `data.codelab.message`), `docs/architecture/observability.md` §13. Продуктовая документация (`docs-writer`, с таблицей «где искать» D10): `docs/ops/environment.md`, `apps/codelab_cli/doc/user/11-reference.md` (флаг), `apps/codelab_agent/doc/operations.md`, `apps/codelab_agent/doc/user/10-data-and-logs.md`, `apps/codelab_cli/doc/operations.md`, `apps/codelab_desktop/doc/operations.md`, `packages/dart/codelab_agent_core/doc/10-observability-and-errors.md`.

## Не входит

- **Сырое или полное тело в видимом тексте.** В `errorMessage` идёт только извлечённое сообщение (D9).
- **`errorClass: overflow` по причине из `raw`** (сжатие вместо отказа): отдельный change (design.md, Q7).
- **Маскирование шаблонами §12.4 и `maskUrl` верхнего `error.message`**: нет, закреплённые тексты не меняются (design.md, Q6).
- **Уровни маскирования `masked` / `relaxed` / `raw`**: нет, режим диагностики один, с полным маскированием (design.md, D12; `AGENTS.md` §10, §16).
- **Тело в журнале сессии** (отдельное поле JSONL). Отклонено в D1, решение пользователя 2026-12-01 (Q2).
- **Сетевые сбои, обрыв тела и отказ в редиректе:** тела нет (D7).
- **Общий `Redactor` P-10** (§12.4.1, после 1.0, решение R8-1) и редакция лога хоста `HostLogger`. Change переиспользует то, что уже есть в ядре, и не строит новый механизм.
- **Переключатель в интерфейсе app** и автоматическое включение режима в debug-сборке desktop — отклонено решением пользователя 2026-12-01 (Q3); режим включается только переменной или флагом.
- **Свой файл лога у CLI и встроенного агента app** (E-16, §12.3.1, после MVP).
- **Ключ конфигурации** `logging.*` для режима (D3, альтернативы).
- `llm.request.start` / `llm.request.end` из таблицы §12.3: успешные запросы этот change не логирует.
- Разбор тела ответа 429 (`llm.rate_limit.body`, PRV-16, §17.10.4.1). Это отдельный пункт после MVP. Этот change его не реализует и с ним не конфликтует (D7).

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-llm`: MODIFIED «Классификация ошибок провайдера» (формат `errorMessage` с причиной), ADDED «Запись о HTTP-ошибке провайдера в логе», ADDED «Тело HTTP-ошибки провайдера в режиме диагностики».
- `agent-binary`: ADDED «Режим диагностики ошибок провайдера в бинаре».
- `embedded-agent`: ADDED «Режим диагностики ошибок провайдера встроенного агента».
- `codelab-cli`: ADDED «Флаг --debug-llm-errors встроенного агента CLI».

## Impact

- **`codelab_agent_core`** (`[agent]`):
  - `CoreLlmServices.logProviderErrorBodies` и `LlmContext.logFields` — аддитивное расширение публичного API, необязательные параметры с безопасными значениями по умолчанию;
  - внутренний файл `lib/src/llm/providers/provider_error_log.dart`: разбор метаданных, маскирование тела, две записи; в барель не экспортируется (PKG-5);
  - внутренний помощник маскирования участков в `lib/src/config/inline_secrets.dart`, тоже не экспортируется (`AGENTS.md` пакета §5);
  - вызов из `acceptEventStream`; заполнение `logFields` в `agent_loop.dart` и `summarizer.dart`;
  - `describeHttpError` и `streamErrorText` (для `200` без потока и ошибок внутри потока) строят причину по D9;
  - ветки ошибок внутри потока: `case 'error'` в `anthropic.dart` и `_handle` в `openai_compatible.dart` пишут те же записи (D7).

  Затронутые тесты: `test/llm/anthropic_test.dart` (`overloaded_error.sse`: `contains('Overloaded')` — совместим), `test/llm/openai_compatible_test.dart` (`error_chunk.sse`: `contains('Upstream overloaded')` — совместим), новые SSE-фикстуры `test/fixtures/sse/openai/error_chunk_upstream.sse` (OpenRouter с `metadata.raw`) и `test/fixtures/sse/anthropic/error_event_upstream.sse`; `test/llm/error_classification_test.dart` (группа `describeHttpError`: прежние тексты без `metadata` остаются, добавляются случаи с причиной), `openai_compatible_test.dart:298` (`startsWith('openai 429: ')` — совместим), `overflow_detection_test.dart` (совместим, добавляется случай причины). Golden-фикстуры `codelab_acp_testing` (`acp/prompt-provider-error`, `acp/prompt-failed-provider-auth`, `acp/prompt-network-drop`) не меняются: их текст — из сценария модели.
- **`codelab_embedded`** (`[agent]`): `localEmbeddedAgentOpener` получает параметр `debugLlmErrors` (аддитивно, по образцу `debugSecrets`) и читает `CODELAB_DEBUG_LLM_ERRORS`; признак идёт в `CoreLlmServices` через `EmbeddedHostServices`.
- **`apps/codelab_cli`** (`[client]`): флаг `--debug-llm-errors`, передача в открыватель, фильтр событий `CliEmbeddedLogger` без `--verbose`.
- **`apps/codelab_agent`** (`[agent]`): флаг `--debug-llm-errors` и переменная в `serve_args.dart`, передача в `CoreLlmServices` в `agent_host.dart`.
- **`codelab_agent_io`** (`[agent]`): `CODELAB_DEBUG_LLM_ERRORS` входит в список известных переменных `environment_layer.dart`, иначе загрузка предупредит `config.env.unknown`.
- **`codelab_agent_acp`, `codelab_client_*`, `apps/codelab_desktop`, `codelab_acp_*`**: кода нет. Лента app и CLI показывает более длинный `message` как есть. Запись встроенного агента в app и CLI проходит существующее маскирование клиента (`CodeLabEmbeddedLogger`, `CliEmbeddedLogger`).
- **Сторож и граф:** новых зависимостей, пакетов и правил нет. `pubspec.yaml` не меняются, PKG-2 соблюдён, граф в `README.md` не меняется.
- **Web-безопасность:** импорты баррелей `codelab_agent_core` и `codelab_embedded` не меняются. Переменная окружения читается только в `lib/io.dart` открывателя и в бинаре.
