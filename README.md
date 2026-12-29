# CodeLab

Monorepo CodeLab на Dart и Flutter: desktop-клиент (`apps/codelab_desktop`) для работы с AI-агентами по ACP (Agent Client Protocol) и встраиваемое ядро Dart-агента, которое подключается к клиентам через ACP. Решение и план — ADR-0001 (`docs/architecture/adr/0001-embed-dart-agent-core-behind-acp.md`) и дорожная карта `docs/architecture/proposals/delivery-roadmap.md`.

Готовые сборки для macOS, Windows и Linux доступны в [GitHub Releases](https://github.com/pese-git/codelab-app/releases). Выберите выпуск и архитектуру, затем [проверьте файл перед установкой](docs/user/run-from-source.md#проверка-загрузки). История выпусков — в [CHANGELOG.md](CHANGELOG.md).

## Структура

Пакеты называются по схеме `codelab_<сторона>_<слой>` (ADR-0002, `docs/architecture/adr/0002-name-packages-codelab-side-layer.md`): сторона — `acp` (общий протокольный слой), `client` или `agent`; слой — `core` (логика без IO), `io` (адаптеры `dart:io`), `acp` (проекция стороны в протокол).

| Путь | Что это |
|---|---|
| [`apps/codelab_desktop`](apps/codelab_desktop/README.md) | Flutter Desktop клиент ACP |
| [`apps/codelab_cli`](apps/codelab_cli/README.md) | терминальный клиент `codelab` на чистом Dart: REPL, headless `-p`, драйвер фикстур `test-scenario`, `config check` |
| [`apps/codelab_agent`](apps/codelab_agent/README.md) | бинарь Dart-агента: `codelab-agent serve --stdio \| --ws` |
| [`packages/dart/codelab_acp_protocol`](packages/dart/codelab_acp_protocol/README.md) | типизированные модели ACP JSON-RPC, кодеки и валидация |
| [`packages/dart/codelab_acp_transports`](packages/dart/codelab_acp_transports/README.md) | транспорты ACP; `io.dart` — stdio и WebSocket |
| [`packages/dart/codelab_process`](packages/dart/codelab_process/README.md) | завершение дерева дочерних процессов (`ProcessTree`): `SIGTERM`, общий срок, `SIGKILL`, `taskkill` на Windows; лист графа без стороны, `dart:io` |
| [`packages/dart/codelab_acp_testing`](packages/dart/codelab_acp_testing/README.md) | fake-транспорты, фикстуры и помощники conformance-тестов |
| [`packages/dart/codelab_client_acp`](packages/dart/codelab_client_acp/README.md) | протокольный клиент `AcpClientApplication`: domain, состояние и use cases |
| [`packages/dart/codelab_client_core`](packages/dart/codelab_client_core/README.md) | общий клиентский слой без UI и IO для desktop и CLI, web-безопасный: рабочее пространство, соединение, сессии, транскрипт, очередь промптов, одобрения, инспектор, формат пользовательских тем |
| [`packages/dart/codelab_client_io`](packages/dart/codelab_client_io/README.md) | `dart:io`-адаптеры клиента: файлы, процессы, транспорты, хранилища профилей и недавних проектов, каталог тем |
| [`packages/dart/codelab_agent_core`](packages/dart/codelab_agent_core/README.md) | встраиваемое ядро Dart-агента на чистом Dart: LLM, цикл, инструменты, разрешения, сессии |
| [`packages/dart/codelab_agent_io`](packages/dart/codelab_agent_io/README.md) | `dart:io`-реализации портов ядра агента: файлы, процессы, журналы сессий, загрузка конфигурации (`ConfigLoader`), файлы проекта (`AGENTS.md`, шаблоны команд, определения агентов), общие подкоманды `config` |
| [`packages/dart/codelab_agent_acp`](packages/dart/codelab_agent_acp/README.md) | ACP-сервер агента: проекция `AgentRuntime` в протокол |
| [`packages/dart/codelab_agent_mcp`](packages/dart/codelab_agent_mcp/README.md) | MCP-клиент агента без `dart:io`: протокол MCP, streamable HTTP, проекция инструментов MCP в инструменты ядра; stdio-процесс сервера приходит портом из `codelab_agent_io` |
| [`packages/dart/codelab_setup`](packages/dart/codelab_setup/README.md) | мост настроек агента для клиентов: реэкспорт чистых типов конфигурации и общих подкоманд `config`, мастер провайдера (`ProviderSetupFlow`, пресеты, проверка `/models`), модели страниц Providers и MCP servers и их запись (`ProviderSetupCommitter`, `McpServerCommitter`, `McpServerRemover`); `io.dart` — `ClientSecretAccess` и IO-адаптеры |
| [`packages/dart/codelab_embedded`](packages/dart/codelab_embedded/README.md) | мост встроенного агента для клиентов: агент в процессе клиента через `InProcessAcpLink`; основной барель web-безопасен, `io.dart` — настольный открыватель, `testing.dart` — сценарий модели для тестов |
| [`packages/dart/codelab_architecture_tests`](packages/dart/codelab_architecture_tests/README.md) | сторож границ пакетов и схемы имён (`melos run guard`) |
| [`packages/flutter/codelab_ui`](packages/flutter/codelab_ui/README.md) | Fluent UI виджеты рабочего места |
| `openspec/` | спецификации поведения и активные изменения |
| [`docs/`](docs/README.md) | указатель документации: архитектура, руководства пользователя и эксплуатации, референсные протоколы (ACP, A2A, MCP, Agent Skills), backlog, дизайн, интеграции, исторический `codelab-spec.md` |
| `site/` | сайт CodeLab на Astro: главная, возможности, документация из `docs/user/`, `docs/ops/`, README и `doc/` приложений и пакетов без копий, новости; вне pub workspace (ADR-0003, `docs/architecture/adr/0003-build-project-site-with-astro-in-monorepo.md`) |

Документация пакета и приложения — `README.md` в его каталоге; сквозные руководства — [`docs/user/README.md`](docs/user/README.md) и [`docs/ops/README.md`](docs/ops/README.md).

### Граф зависимостей

Стрелка ведёт от пакета к его зависимости. Показаны рабочие зависимости (`dependencies`) без транзитивных: если `A → B → C`, прямое ребро `A → C` не рисуется. `codelab_acp_testing` как dev-зависимость подключают почти все пакеты; на графе это не показано.

```mermaid
flowchart TD
  desktop[codelab_desktop]
  cli[codelab_cli]
  agent[codelab_agent]

  ui[codelab_ui]
  client_io[codelab_client_io]
  agent_io[codelab_agent_io]

  client_core[codelab_client_core]
  agent_acp[codelab_agent_acp]
  agent_mcp[codelab_agent_mcp]
  setup[codelab_setup]
  embedded[codelab_embedded]

  testing[codelab_acp_testing]
  client_acp[codelab_client_acp]
  agent_core[codelab_agent_core]

  transports[codelab_acp_transports]
  arch[codelab_architecture_tests]
  protocol[codelab_acp_protocol]
  process[codelab_process]

  desktop --> ui
  desktop --> client_io
  cli --> client_io
  cli --> setup
  desktop --> embedded
  desktop --> setup
  cli --> embedded
  embedded --> agent_acp
  embedded --> agent_io
  embedded --> agent_mcp
  setup --> agent_io
  setup --> agent_core
  agent --> agent_io
  agent --> agent_acp
  agent --> agent_mcp
  client_io --> client_core
  agent_io --> agent_core
  client_core --> client_acp
  agent_acp --> agent_core
  agent_mcp --> agent_core
  agent_acp --> transports
  testing --> client_acp
  client_acp --> transports
  transports --> protocol
  transports --> process
  client_io --> process
  agent_io --> process

  classDef testonly stroke-dasharray:1 3

  class testing,arch testonly
```

Сторону пакета видно по имени: `codelab_acp_*` — общий протокольный слой, `codelab_client_*` и `codelab_ui` — клиент, `codelab_agent_*` — агент; приложения, сторож, мосты и `codelab_process` — без стороны. Точечная рамка — пакет только для тестов. Схема без цветов, чтобы читаться в светлой и тёмной теме. Мосты между сторонами (ADR-0002, без префикса `codelab_agent_`):

- `codelab_cli` → `codelab_setup` и `codelab_desktop` → `codelab_setup` — мост настроек (change `add-agent-configuration`, D14; ребро app — change `add-provider-setup-ui`, D20): клиенты получают типы и подкоманды `config` и хранилище секретов агента через него, а не импортом `codelab_agent_*`. В app его IO-барель `codelab_setup/io.dart` импортирует только composition root `lib/app/`, а `dart:io` и этот барель запрещены в `lib/features/settings/presentation/` (SETUP-9);
- `codelab_desktop` → `codelab_embedded` и `codelab_cli` → `codelab_embedded` — мост встроенного агента (change `add-embedded-agent-mode`, D1–D3). Рёбра `codelab_embedded` к `codelab_agent_core`, `codelab_acp_protocol` и `codelab_acp_transports` транзитивны (через `codelab_agent_acp` и `codelab_agent_io`) и не рисуются.

- `codelab_acp_transports`, `codelab_client_io`, `codelab_agent_io` → `codelab_process` — завершение дерева процессов (change `add-client-process-tree-termination`, D1, D10). `codelab_process` — лист: ни от одного пакета `codelab_*` он не зависит, а зависеть от него вправе только эти три пакета (обратный allowlist сторожа); из транспорта его видит только `lib/src/io/`, поэтому основной барель `codelab_acp_transports` остаётся web-безопасным.

Кроме показанного, dev-зависимости: `codelab_agent_acp` берёт `codelab_client_acp`, `codelab_agent_io` и `codelab_agent_mcp` — conformance-тест агента гоняет настоящий клиент против настоящего сервера; `codelab_embedded` берёт `codelab_client_acp` и `codelab_client_core` для замера 7.8 (`benchmark/`).

Клиентская и агентская ветки сходятся на `codelab_acp_transports` и `codelab_acp_protocol`, а агентскую сторону клиенты видят только через мосты `codelab_setup` и `codelab_embedded`: `package:codelab_agent_*` клиенты не импортируют, а пакеты `codelab_agent_*` в зависимостях `codelab_desktop` и `codelab_cli` запрещены allowlist сторожа (`AGENTS.md` §5; design.md change `add-embedded-agent-mode`, D3). `codelab_agent_core` не зависит даже от протокола, а `codelab_ui` — ни от одного внутреннего пакета. Границы проверяет `codelab_architecture_tests`; при добавлении пакета или новой зависимости граф обновляется вместе с правилом сторожа.

## Начало работы

Для работы с [приложением](docs/user/run-from-source.md#установка-desktop) или [терминальным клиентом](docs/user/run-from-source.md#установка-cli) достаточно встроенного агента. Для подключения стороннего клиента по ACP [установите отдельный агент](docs/user/run-from-source.md#установка-агента). В Windows он входит в ZIP терминального клиента.

Настройка, переход с Python-агента и подключение Zed описаны в [руководстве пользователя](docs/user/README.md). Ниже — шаги для разработчиков репозитория.

Flutter SDK закреплён в `.fvmrc` и ставится через [FVM](https://fvm.app); monorepo управляется [Melos](https://melos.invertase.dev) из секции `melos:` корневого `pubspec.yaml`.

```bash
fvm install
fvm flutter pub get
fvm dart run melos exec -c 1 --depends-on=build_runner -- "fvm dart run build_runner build --delete-conflicting-outputs"
fvm dart run melos run guard
```

Сгенерированный код (`*.freezed.dart`) в git не хранится — третья команда создаёт его после checkout. Четвёртая — короткий прогон сторожа архитектуры: границы пакетов и зависимости. Полная проверка monorepo — `fvm dart run melos run check`, она идёт больше 10 минут; перед pull request из `feature/*` достаточно проверить затронутое (`AGENTS.md` §21). `check` запускает формат, анализ, сторож архитектуры, проверку промптов ядра, тесты, protocol conformance, прогон golden-фикстур ACP в роли клиента (`conformance:client`) и агента (`conformance:agent`) и web-компиляцию ядра; интеграционные тесты в `feature/*` и `hotfix/*` идут только на Dart VM. Прогон приложения на устройстве или симуляторе — `fvm dart run melos run test:e2e:app:<имя>` (список — `fvm dart run melos run --list`) — выполняется только в ветке `release/<version>` (`AGENTS.md` §21).

## Правила разработки

- Обязательные правила для разработчиков и AI-агентов — `AGENTS.md`.
- Весь состав документации — [`docs/README.md`](docs/README.md).
- Архитектура — `docs/architecture/README.md`; ядро агента — `docs/architecture/proposals/agent-core-architecture.md`.
- Поведение продукта — `openspec/specs/`; изменения — через OpenSpec change (`AGENTS.md` §17).
- Ветвление — git flow: `feature/*` от `develop`, pull request в `develop` (`AGENTS.md` §22).

## История изменений

Изменения по выпускам — [`CHANGELOG.md`](CHANGELOG.md).

## Лицензия

Код распространяется по лицензии MIT — см. [`LICENSE`](LICENSE). Учёт воспроизведённых внешних фрагментов — [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md).

Политика конфиденциальности — [`PRIVACY.md`](PRIVACY.md) ([`PRIVACY.ru.md`](PRIVACY.ru.md)); условия использования — [`TERMS.md`](TERMS.md) ([`TERMS.ru.md`](TERMS.ru.md)). Условия справочные, принимать их не нужно.
