## Purpose

Архитектурная форма CodeLab на уровне всего репозитория: границы пакетов monorepo, слоистая Clean Architecture внутри них, дисциплина SOLID/KISS/DRY, удерживающая эти границы осмысленными, настройка dependency injection через CherryPick и стандартные библиотеки моделирования (`fpdart`, `freezed`), которыми держится типизация состояния и результатов.
## Requirements
### Requirement: Границы пакетов monorepo
CodeLab SHALL использовать Dart/Flutter/FVM/Melos monorepo с разделёнными пакетами `codelab_acp_protocol`, `codelab_acp_transports`, `codelab_client_acp`, `codelab_acp_testing`, `codelab_ui`, `codelab_desktop`. В нём также SHALL быть пакеты Dart-агента `codelab_agent_core`, `codelab_agent_io`, `codelab_agent_acp` и `codelab_agent_mcp`, общий клиентский слой `codelab_client_core` (чистый Dart) и его `dart:io`-адаптеры `codelab_client_io`, приложение бинаря агента `apps/codelab_agent` (чистый Dart), мост встроенного агента `codelab_embedded` (основной барель web-безопасен; design.md change `add-embedded-agent-mode`, D1, D2), терминальный клиент `apps/codelab_cli` (чистый Dart) и пакет архитектурных проверок `codelab_architecture_tests`. Каждый пакет SHALL быть указан в `workspace:` корневого `pubspec.yaml`. `codelab_acp_testing` SHALL быть только `dev_dependency` других пакетов и приложений; единственное исключение — `apps/codelab_cli`, команда которого `test-scenario` проигрывает фикстуры в рабочем бинаре.

#### Scenario: Пакеты workspace присутствуют
- **WHEN** реализация разворачивает workspace
- **THEN** репозиторий содержит все требуемые пакеты, и у каждого есть собственный `pubspec.yaml`

#### Scenario: Чистые Dart-пакеты остаются свободными от Flutter
- **WHEN** запускается статический анализ для `packages/dart/*`
- **THEN** ни один чистый Dart-пакет не импортирует Flutter, `fluent_ui`, Bloc или код UI приложения

#### Scenario: Ядро агента собирается для web
- **WHEN** выполняется `fvm dart run melos run web-compile`
- **THEN** точка входа `packages/dart/codelab_agent_core/test/web_smoke/main.dart` компилируется в JavaScript и в WebAssembly без ошибок

#### Scenario: Web-smoke выполняет шаг модели
- **WHEN** точка входа web-smoke запускается
- **THEN** она проходит один шаг модели на `ScriptedStreamFunction` через основной барель и `package:codelab_agent_core/testing.dart` и печатает итоговый текст ответа, не используя `dart:io`

#### Scenario: Web-smoke проводит ход с инструментом
- **WHEN** точка входа web-smoke запускается
- **THEN** она проводит ход через `buildAgentCore` на `MemoryExecutionEnv`: scripted модель вызывает `read`, получает содержимое файла и отвечает текстом; итоговый текст печатается без `dart:io`

#### Scenario: Бинарь агента — чистый Dart
- **WHEN** запускается сторож для `apps/codelab_agent`
- **THEN** ни один файл `lib/` приложения не импортирует `package:flutter/`, а `bin/` содержит только точку входа поверх бареля `lib/`

#### Scenario: Клиентский слой собирается без Flutter и dart:io
- **WHEN** запускается сторож для `packages/dart/codelab_client_core`
- **THEN** ни один файл `lib/` пакета не импортирует `dart:io`, `package:flutter/` и `package:codelab_acp_transports/io.dart`, а его `dependencies` — подмножество allowlist пакета

#### Scenario: Терминальный клиент — чистый Dart без ядра агента
- **WHEN** запускается сторож для `apps/codelab_cli`
- **THEN** ни один файл `lib/` приложения не импортирует `package:flutter/` и `package:codelab_agent_`, а `bin/` содержит только точку входа поверх бареля `lib/`

#### Scenario: MCP-клиент агента без dart:io
- **WHEN** запускается сторож для `packages/dart/codelab_agent_mcp`
- **THEN** ни один файл `lib/` пакета не импортирует `dart:io` и `package:flutter/`, а его `dependencies` — подмножество allowlist пакета

#### Scenario: Основной барель встроенного агента собирается для web
- **WHEN** выполняется `fvm dart run melos run web-compile`
- **THEN** точка входа `packages/dart/codelab_embedded/test/web_smoke/main.dart` компилируется в JavaScript и в WebAssembly без ошибок (профиль `embedded-cli`, суженный до памяти; design.md change `add-embedded-agent-mode`, D3)

### Requirement: Границы Clean Architecture
CodeLab SHALL следовать Clean Architecture с гексагональными границами, где `Domain` и `Application` не зависят от `Presentation` или конкретной `Infrastructure`.

#### Scenario: Domain зависит только от абстракций
- **WHEN** use case нуждается в поведении transport, логирования, approval или persistence
- **THEN** он зависит от порта/интерфейса, а не от конкретного адаптера

#### Scenario: Infrastructure подключается в composition root
- **WHEN** приложение запускается
- **THEN** конкретные адаптеры подключаются в composition root `apps/codelab_desktop`

### Requirement: Ограничения SOLID, KISS и DRY
CodeLab SHALL соблюдать SOLID, KISS и DRY как ограничения реализации, не создавая преждевременных абстракций или god-сервисов.

#### Scenario: Ответственность сервиса остаётся узкой
- **WHEN** добавляется сервис
- **THEN** у него одна чёткая ответственность, и он не совмещает протокол, transport, состояние, approvals и побочные эффекты UI

#### Scenario: Общая логика централизована
- **WHEN** реализуются кодеки ACP, переходы состояний или переиспользуемые UI-примитивы
- **THEN** они централизованы соответственно в `codelab_acp_protocol`, `codelab_client_acp` или `codelab_ui/atomics`

### Requirement: CherryPick как dependency injection
CodeLab SHALL использовать CherryPick v4.x.x как DI-framework, настроенный в composition root приложения.

#### Scenario: Жизненный цикл root scope
- **WHEN** Flutter-приложение запускается и завершает работу
- **THEN** root scope CherryPick создаётся при bootstrap и закрывается при shutdown

#### Scenario: Domain избегает обращения к service locator
- **WHEN** классу domain или application нужны зависимости
- **THEN** он получает их через конструкторы или фабрики, а не через произвольный доступ к service locator

### Requirement: Стандартные библиотеки моделирования
CodeLab SHALL использовать `fpdart` для типизированных восстановимых результатов/опций и `freezed` для immutable-состояния, DTO и union-моделей там, где это повышает типобезопасность.

#### Scenario: Восстановимая ошибка моделируется типом
- **WHEN** use case может завершиться неудачей без падения приложения
- **THEN** он возвращает типизированный результат вроде `Either`, а не бросает неструктурированные исключения

#### Scenario: Union-состояние моделируется типом
- **WHEN** состояние сессии, prompt turn или approval имеет несколько вариантов
- **THEN** оно представлено immutable типизированными моделями, пригодными для исчерпывающей обработки

### Requirement: Автоматический сторож границ пакетов
CodeLab SHALL проверять границы пакетов тестом `packages/dart/codelab_architecture_tests`, а не только ревью.

Сторож SHALL:
- обходить все файлы `lib/**/*.dart` каждого пакета из единой таблицы правил, включая файлы `part` и точки входа верхнего уровня;
- разбирать директивы `import`, `export`, `part` и каждую альтернативу условного импорта;
- сообщать каждое нарушение в виде `файл:строка -> URI`.

Правила пакетов:
- **`codelab_agent_core`** НЕ SHALL импортировать `dart:io`, `dart:isolate`, `dart:ffi`, `dart:html`, `dart:js_interop`, `package:web/`, `package:flutter/`, `package:codelab_acp_protocol/`, `package:codelab_acp_transports/`, `package:yaml/`, `package:yaml_edit/` и `package:toml/` (CFG-5: разборщики конфигурации — только в `codelab_agent_io`). `package:path/` SHALL импортироваться только из `lib/src/env/host_paths.dart` — модуля перевода путей хоста (design.md change `unify-host-paths`, D2). Его `dependencies` SHALL быть подмножеством `{http, meta, collection, async, crypto, path}`.
- **`codelab_agent_io`** НЕ SHALL импортировать `package:flutter/`, `package:codelab_acp_` и `package:codelab_client_`. Его `dependencies` SHALL быть подмножеством `{codelab_agent_core, path, meta, async, yaml, yaml_edit}`: `toml` из allowlist убран, `codelab.toml` агент не читает (design.md change `add-agent-configuration`, D2, D12).
- **`codelab_agent_acp`** НЕ SHALL импортировать `dart:io`, `dart:isolate`, `dart:ffi`, `dart:html`, `dart:js_interop`, `package:web/`, `package:flutter/` и `package:codelab_acp_transports/io.dart` (PKG-3). Его `dependencies` SHALL быть подмножеством `{codelab_agent_core, codelab_acp_protocol, codelab_acp_transports, meta, async}`.
- **`codelab_agent_mcp`** НЕ SHALL импортировать `dart:io`, `dart:isolate`, `dart:ffi`, `dart:html`, `dart:js_interop`, `package:web/`, `package:flutter/`, `package:codelab_acp_transports/io.dart`, `package:codelab_acp_`, `package:codelab_client_` и `package:codelab_agent_io/` (PKG-3; design.md change `add-agent-mcp-client`, D14). Его `dependencies` SHALL быть подмножеством `{codelab_agent_core, http, meta, async}`.
- **Бинарь `apps/codelab_agent`** НЕ SHALL импортировать `package:flutter/`, `package:fluent_ui/`, `package:codelab_client_acp/` и `package:codelab_ui/`. Его `dependencies` SHALL быть подмножеством `{codelab_agent_core, codelab_agent_io, codelab_agent_acp, codelab_agent_mcp, codelab_acp_protocol, codelab_acp_transports, args, http, async, meta}`. В его `lib/` и `bin/` НЕ SHALL встречаться `ToolRegistry(`, `Agent(` и `AgentRuntime(`: ядро собирается только через `buildAgentCore` (HOST-6).
- **`codelab_client_core`** НЕ SHALL импортировать `dart:io`, `dart:isolate`, `dart:ffi`, `dart:html`, `dart:js_interop`, `package:web/`, `package:flutter/` и `package:codelab_acp_transports/io.dart`. `package:path/` SHALL импортироваться только из `lib/src/files/project_files_rules.dart` и `lib/src/transcript/tool_row.dart` и только через явные контексты `p.posix` и `p.windows` (design.md change `unify-client-host-paths`, D4). Его `dependencies` SHALL быть подмножеством `{codelab_client_acp, codelab_acp_protocol, codelab_acp_transports, freezed_annotation, meta, collection, async, path}`.
- **`codelab_client_io`** НЕ SHALL импортировать `package:flutter/`. Его `dependencies` SHALL быть подмножеством `{codelab_client_core, codelab_client_acp, codelab_acp_protocol, codelab_acp_transports, path, meta}`.
- **Терминальный клиент `apps/codelab_cli`** НЕ SHALL импортировать `package:flutter/`, `package:fluent_ui/`, `package:codelab_ui/` и `package:codelab_agent_`. Его `dependencies` SHALL быть подмножеством `{codelab_client_core, codelab_client_io, codelab_client_acp, codelab_acp_protocol, codelab_acp_transports, codelab_acp_testing, codelab_setup, codelab_embedded, dart_tui, args, async, path, meta}`; `package:codelab_acp_testing/` и `package:codelab_embedded/testing.dart` SHALL импортироваться только из `lib/src/scenario/`, `package:codelab_embedded/io.dart` — только из `lib/src/composition_root.dart`; `package:dart_tui/` SHALL импортироваться только из `lib/src/tui/`, `package:codelab_setup/io.dart` — только из `lib/src/run.dart` (правило сторожа), а файлы ядра экрана `lib/src/tui/core/` НЕ SHALL импортировать ни `package:dart_tui/`, ни `dart:io`.
- **Мост `codelab_setup`** (настройки агента для клиентов, `dart-agent-and-clients` §12.4.2): файлы `lib/` вне `lib/io.dart` и `lib/src/io/` НЕ SHALL импортировать `dart:io`, `dart:isolate`, `dart:ffi`, `dart:html`, `dart:js_interop`, `package:web/`, `package:flutter/`, `package:codelab_acp_transports/io.dart`, `package:codelab_agent_io/`, `package:codelab_acp_` и `package:codelab_client_`, а также ссылаться на файлы `lib/io.dart` и `lib/src/io/`. `lib/io.dart` и `lib/src/io/` НЕ SHALL импортировать `package:flutter/`, `package:codelab_acp_` и `package:codelab_client_`. Основной барель и файлы вне `lib/io.dart` и `lib/src/io/` НЕ SHALL импортировать `package:http/io_client.dart` и `package:http/browser_client.dart`: клиент HTTP для `dart:io` даёт только `io.dart` (`ioProviderCheck`; design.md change `add-provider-setup-ui`, D8). Его `dependencies` SHALL быть подмножеством `{codelab_agent_core, codelab_agent_io, http, meta}` (`http` — для проверки `/models` мастера провайдера, change `add-provider-setup-ui`, D8).
- **Мост встроенного агента `codelab_embedded`** (design.md change `add-embedded-agent-mode`, D1–D3): файлы `lib/` вне `lib/io.dart`, `lib/src/io/`, `lib/testing.dart` и `lib/src/testing/` НЕ SHALL импортировать `dart:io`, `dart:isolate`, `dart:ffi`, `dart:html`, `dart:js_interop`, `package:web/`, `package:flutter/`, `package:codelab_acp_transports/io.dart`, `package:codelab_agent_io/` и `package:codelab_client_`, а также ссылаться на эти четыре места. Весь `lib/` НЕ SHALL импортировать `package:flutter/`, `package:fluent_ui/`, `package:codelab_ui/` и `package:codelab_client_`. Его `dependencies` SHALL быть подмножеством `{codelab_agent_core, codelab_agent_io, codelab_agent_acp, codelab_agent_mcp, codelab_acp_protocol, codelab_acp_transports, http, meta, async}`. В его `lib/` НЕ SHALL встречаться `ToolRegistry(`, `Agent(` и `AgentRuntime(` (HOST-6).
- **Расширение allowlist** любого из этих множеств SHALL проходить через OpenSpec change.
- **Клиент `apps/codelab_desktop`** НЕ SHALL импортировать `package:codelab_agent_*` напрямую; `package:codelab_embedded/io.dart` и `package:codelab_setup/io.dart` SHALL импортироваться только из `lib/app/` (composition root), а `package:codelab_embedded/testing.dart` — ни одним файлом `lib/`. Файлы `lib/features/settings/presentation/` НЕ SHALL импортировать `dart:io` и `package:codelab_setup/io.dart` (SETUP-9). Пакеты монорепо в его `dependencies` (имена `codelab_*`) SHALL быть подмножеством `{codelab_client_acp, codelab_client_core, codelab_client_io, codelab_acp_protocol, codelab_acp_transports, codelab_embedded, codelab_setup, codelab_ui}`: пакеты `codelab_agent_*` в зависимостях app запрещены, агентскую сторону app получает только через мосты `codelab_embedded` (сборка агента, design.md change `add-embedded-agent-mode`, D3) и `codelab_setup` (настройки агента, design.md change `add-provider-setup-ui`, D20). Сторонние зависимости app этим правилом не ограничиваются.

#### Scenario: Нарушение в ядре обнаружено
- **WHEN** файл в `packages/dart/codelab_agent_core/lib/` импортирует `dart:io`, в том числе как альтернативу условного импорта
- **THEN** `fvm dart run melos run guard` падает и указывает файл, строку и запрещённый URI

#### Scenario: Сторож сам проверен на нарушении
- **WHEN** запускается негативный тест сторожа на временном пакете с `import 'a.dart' if (dart.library.io) 'dart:io';`
- **THEN** сканер возвращает ровно одно нарушение `lib/src/x.dart:1 -> dart:io`

#### Scenario: Зависимость вне allowlist
- **WHEN** в `dependencies` файла `packages/dart/codelab_agent_core/pubspec.yaml` или `packages/dart/codelab_agent_io/pubspec.yaml` появляется пакет вне allowlist этого пакета, например `toml` у `codelab_agent_io`
- **THEN** `pubspec_allowlist_test.dart` падает и называет лишний пакет

#### Scenario: IO-пакет агента импортирует ACP
- **WHEN** файл в `packages/dart/codelab_agent_io/lib/` импортирует `package:codelab_acp_protocol/`
- **THEN** сторож сообщает нарушение

#### Scenario: Клиент импортирует ядро напрямую
- **WHEN** файл в `apps/codelab_desktop/lib/` импортирует `package:codelab_agent_core/`
- **THEN** сторож сообщает нарушение

#### Scenario: ACP-адаптер импортирует dart:io
- **WHEN** файл в `packages/dart/codelab_agent_acp/lib/` импортирует `dart:io` или `package:codelab_acp_transports/io.dart`
- **THEN** сторож сообщает нарушение

#### Scenario: Бинарь собирает ядро вручную
- **WHEN** файл в `apps/codelab_agent/lib/` содержит `AgentRuntime(`
- **THEN** сторож падает и называет файл и строку (HOST-6)

#### Scenario: Клиентский слой импортирует dart:io
- **WHEN** файл в `packages/dart/codelab_client_core/lib/` импортирует `dart:io` или `package:codelab_acp_transports/io.dart`
- **THEN** сторож сообщает нарушение

#### Scenario: IO-адаптеры клиента импортируют Flutter
- **WHEN** файл в `packages/dart/codelab_client_io/lib/` импортирует `package:flutter/`
- **THEN** сторож сообщает нарушение

#### Scenario: Терминальный клиент импортирует ядро агента
- **WHEN** файл в `apps/codelab_cli/lib/` импортирует `package:codelab_agent_core/`
- **THEN** сторож сообщает нарушение

#### Scenario: Тестовый пакет вне драйвера фикстур
- **WHEN** файл в `apps/codelab_cli/lib/src/repl/` импортирует `package:codelab_acp_testing/`
- **THEN** сторож сообщает нарушение

#### Scenario: Пакет TUI вне адаптера
- **WHEN** файл в `apps/codelab_cli/lib/src/repl/` или в `apps/codelab_cli/lib/src/tui/core/` импортирует `package:dart_tui/`
- **THEN** сторож сообщает нарушение

#### Scenario: MCP-клиент импортирует dart:io
- **WHEN** файл в `packages/dart/codelab_agent_mcp/lib/`, включая `lib/testing.dart`, импортирует `dart:io` или `package:codelab_acp_protocol/`
- **THEN** сторож сообщает нарушение

#### Scenario: Зависимость MCP-клиента вне allowlist
- **WHEN** в `dependencies` файла `packages/dart/codelab_agent_mcp/pubspec.yaml` появляется `json_rpc_2`
- **THEN** `pubspec_allowlist_test.dart` падает и называет `json_rpc_2`

#### Scenario: Ядро импортирует разборщик конфигурации
- **WHEN** файл в `packages/dart/codelab_agent_core/lib/` импортирует `package:yaml/yaml.dart`
- **THEN** сторож сообщает нарушение

#### Scenario: Основной барель моста импортирует IO-пакет агента
- **WHEN** файл `packages/dart/codelab_setup/lib/codelab_setup.dart` импортирует `package:codelab_agent_io/codelab_agent_io.dart`, а `lib/io.dart` — тоже
- **THEN** сторож сообщает ровно одно нарушение — для основного бареля

#### Scenario: Основной барель встроенного агента импортирует IO-пакет
- **WHEN** файл `packages/dart/codelab_embedded/lib/codelab_embedded.dart` или `lib/src/agent.dart` импортирует `package:codelab_agent_io/codelab_agent_io.dart`, а `lib/io.dart` — тоже
- **THEN** сторож сообщает нарушения только для файлов вне `lib/io.dart`

#### Scenario: Встроенный агент собирает ядро вручную
- **WHEN** файл в `packages/dart/codelab_embedded/lib/` содержит `ToolRegistry(`
- **THEN** сторож падает и называет файл и строку (HOST-6)

#### Scenario: IO-барель встроенного агента вне composition root
- **WHEN** файл `apps/codelab_cli/lib/src/repl/repl.dart` или `apps/codelab_desktop/lib/features/workbench/application/connection_cubit.dart` импортирует `package:codelab_embedded/io.dart`
- **THEN** сторож сообщает нарушение

#### Scenario: Пакет агента в зависимостях app
- **WHEN** в `dependencies` файла `apps/codelab_desktop/pubspec.yaml` появляется `codelab_agent_core`
- **THEN** `pubspec_allowlist_test.dart` падает и называет `codelab_agent_core`, а зависимость `codelab_embedded` нарушением не считается

#### Scenario: IO-барель моста настроек вне composition root app
- **WHEN** файл `apps/codelab_desktop/lib/features/settings/application/provider_settings_cubit.dart` импортирует `package:codelab_setup/io.dart`, а `apps/codelab_desktop/lib/app/app_scope.dart` — тоже
- **THEN** сторож сообщает ровно одно нарушение — для файла вне `lib/app/`

#### Scenario: dart:io в presentation настроек
- **WHEN** файл в `apps/codelab_desktop/lib/features/settings/presentation/` импортирует `dart:io`
- **THEN** сторож сообщает нарушение (SETUP-9)

#### Scenario: Мост настроек в зависимостях app
- **WHEN** в `dependencies` файла `apps/codelab_desktop/pubspec.yaml` есть `codelab_setup` и `codelab_embedded`
- **THEN** `pubspec_allowlist_test.dart` не сообщает нарушения, а `codelab_agent_io` в том же файле по-прежнему нарушение

#### Scenario: http в мосте настроек
- **WHEN** в `dependencies` файла `packages/dart/codelab_setup/pubspec.yaml` есть `http`, а основной барель `lib/codelab_setup.dart` импортирует `package:http/http.dart`
- **THEN** сторож и `pubspec_allowlist_test.dart` нарушений не сообщают; импорт `package:http/io_client.dart` из `lib/src/provider/` — нарушение, а из `lib/src/io/` — нет

#### Scenario: Зависимость моста встроенного агента вне allowlist
- **WHEN** в `dependencies` файла `packages/dart/codelab_embedded/pubspec.yaml` появляется `codelab_client_core`
- **THEN** `pubspec_allowlist_test.dart` падает и называет `codelab_client_core`

#### Scenario: package:path в ядре вне модуля путей хоста
- **WHEN** файл `packages/dart/codelab_agent_core/lib/src/tools/read_tool.dart` импортирует `package:path/path.dart`, а `lib/src/env/host_paths.dart` — тоже
- **THEN** сторож сообщает ровно одно нарушение — для `read_tool.dart`

#### Scenario: path в зависимостях ядра
- **WHEN** в `dependencies` файла `packages/dart/codelab_agent_core/pubspec.yaml` есть `path`, а в `packages/dart/codelab_agent_acp/pubspec.yaml` — тоже
- **THEN** `pubspec_allowlist_test.dart` сообщает нарушение только для `codelab_agent_acp`

#### Scenario: package:path в kit вне файлов путей
- **WHEN** файл `packages/dart/codelab_client_core/lib/src/workspace/client_workspace.dart` импортирует `package:path/path.dart`, а `lib/src/files/project_files_rules.dart` и `lib/src/transcript/tool_row.dart` — тоже
- **THEN** сторож сообщает ровно одно нарушение — для `client_workspace.dart`

#### Scenario: path в зависимостях kit
- **WHEN** в `dependencies` файла `packages/dart/codelab_client_core/pubspec.yaml` есть `path`, а в `packages/dart/codelab_client_core/pubspec.yaml` появляется `codelab_client_io`
- **THEN** `pubspec_allowlist_test.dart` называет `codelab_client_io` и не называет `path`

### Requirement: Ядро клиента не зависит от языка интерфейса
`codelab_client_core` и `codelab_client_acp` НЕ SHALL импортировать `package:intl/` и `package:flutter_localizations/`. Локализованный текст строит хост (desktop) по типизированным данным ядра. CLI показывает английские тексты ядра. Нарушение SHALL ловить сторож `codelab_architecture_tests` (`melos run guard`).

Каталоги сообщений и сгенерированный код локализации SHALL жить только в `apps/codelab_desktop/lib/l10n/` и `packages/flutter/codelab_ui/lib/src/l10n/`. Сгенерированный код SHALL совпадать с каталогами ARB; это проверяет скрипт Melos `l10n:check` в составе `check`.

#### Scenario: intl в ядре клиента
- **WHEN** файл в `packages/dart/codelab_client_core/lib/` импортирует `package:intl/intl.dart`
- **THEN** `melos run guard` падает и называет файл и импорт

#### Scenario: Устаревший сгенерированный код
- **WHEN** в `app_en.arb` изменён текст сообщения, а `lib/l10n/app_localizations_en.dart` не перегенерирован
- **THEN** `melos run l10n:check` завершается с ошибкой и называет файл

### Requirement: Onboarding app без dart:io
Код `apps/codelab_desktop/lib/features/onboarding/` НЕ SHALL импортировать `dart:io`: файлы, хранилище секретов и `shared_preferences` onboarding получает только портами (`OnboardingProbe`, `OnboardingPreferences`), а их адаптеры лежат в `lib/app/` и `lib/core/platform/` (SETUP-9; design.md change `add-app-onboarding`, D15). Сторож `codelab_architecture_tests` SHALL проверять это правилом в `test/support/rules.dart`; запрет `package:codelab_setup/io.dart` вне `lib/app/` действует для этого каталога по существующему правилу app.

#### Scenario: dart:io в onboarding
- **WHEN** файл в `apps/codelab_desktop/lib/features/onboarding/application/` импортирует `dart:io`
- **THEN** `melos run guard` сообщает нарушение и называет файл

#### Scenario: IO-барель моста в onboarding
- **WHEN** файл в `apps/codelab_desktop/lib/features/onboarding/presentation/` импортирует `package:codelab_setup/io.dart`
- **THEN** `melos run guard` сообщает нарушение, а тот же импорт в `apps/codelab_desktop/lib/app/onboarding_probe.dart` нарушением не является

### Requirement: Плагин перетаскивания из ОС только в адаптере платформы
В `apps/codelab_desktop/lib` импорт `package:desktop_drop/` SHALL быть разрешён только файлу `core/platform/os_drop_region.dart` (адаптер `OsDropRegion`). Остальной код app получает от него список путей и колбэки входа и выхода перетаскивания. Типы плагина (`DropTarget`, `DropDoneDetails`, `XFile` плагина) за пределы адаптера НЕ SHALL выходить (AGENTS.md §11, `platform-integration.md` §8, §37; design.md change `add-empty-project-screen`, D3). Нарушение SHALL ловить сторож `codelab_architecture_tests` (`melos run guard`) правилом в `test/support/rules.dart`. `packages/flutter/codelab_ui` от плагина НЕ SHALL зависеть.

#### Scenario: Плагин в виджете рабочего места
- **WHEN** файл `apps/codelab_desktop/lib/features/workbench/presentation/widgets/open_project_screen.dart` импортирует `package:desktop_drop/desktop_drop.dart`
- **THEN** `melos run guard` сообщает нарушение и называет файл и импорт

#### Scenario: Плагин в адаптере
- **WHEN** импорт `package:desktop_drop/desktop_drop.dart` есть только в `apps/codelab_desktop/lib/core/platform/os_drop_region.dart`
- **THEN** `melos run guard` нарушений этого правила не находит

