## Purpose

Планка тестирования и качества workspace, которой CodeLab придерживается сам: Melos-скрипты, по которым проверяется каждое изменение, и многоуровневое тестовое покрытие (протокол, core state, stdio-интеграция, Flutter UI).
## Requirements
### Requirement: Проверки workspace
CodeLab SHALL предоставлять Melos-скрипты проверок. Конфигурация Melos SHALL храниться в одном месте — секции `melos:` корневого `pubspec.yaml`.

Полная проверка `check` SHALL состоять из шагов `check-format`, `analyze`, `guard`, `prompts:check`, `l10n:check`, `test`, `test:e2e:cli:dart-agent`, `test:e2e:cli:embedded`, `protocol-conformance`, `conformance:client`, `conformance:agent`, `conformance:embedded` и `web-compile`. Полный прогон CI SHALL выполнять те же скрипты, что и `check` (требование «Непрерывная интеграция»).

`web-compile` SHALL компилировать в JavaScript и WebAssembly три точки web-smoke: ядра агента, моста встроенного агента и моста настроек (workspace-architecture «Границы пакетов monorepo»).

Вне `check` SHALL оставаться:
- прогоны на устройстве или симуляторе `test:e2e:app:*`;
- прогон против Python-агента `test:e2e:cli:python-agent`;
- сборки `build:agent` и `build:cli`.

Когда какие скрипты запускать перед pull request — `AGENTS.md` §21.

#### Scenario: Запускается полная проверка
- **WHEN** в развёрнутом workspace выполняется `fvm dart run melos run check`
- **THEN** выполняются все 13 шагов в указанном порядке, и каждый проходит либо сообщает конкретные, действенные ошибки

#### Scenario: Полный прогон CI совпадает с check
- **WHEN** тест сторожа сравнивает шаги `check` из `pubspec.yaml` со скриптами джобов полного прогона `fullJobs` (`tool/ci/ci_scope.dart`)
- **THEN** множества скриптов совпадают, а ни одного скрипта `test:e2e:app:*` и `test:e2e:cli:python-agent` в них нет (`ci_scope_test.dart`, «Полный прогон CI совпадает с check»)

#### Scenario: Один источник конфигурации Melos
- **WHEN** выполняется `fvm dart run melos list` или любой скрипт из прежнего `melos.yaml`
- **THEN** команда работает, а файла `melos.yaml` в корне нет

#### Scenario: Сборка бинаря агента
- **WHEN** выполняется `fvm dart run melos run build:agent`
- **THEN** появляется исполняемый файл `build/bin/codelab-agent`, который отвечает на `initialize` по stdio; скрипт не входит в `check` (design.md change `add-codelab-agent-binary`, D9)

#### Scenario: Сборка терминального клиента
- **WHEN** выполняется `fvm dart run melos run build:cli`
- **THEN** появляется исполняемый файл `build/bin/codelab`, который печатает версию по `--version`; скрипт не входит в `check`

#### Scenario: Отдельный прогон e2e CLI
- **WHEN** выполняется `fvm dart run melos run test:e2e:cli`
- **THEN** запускаются только тесты `apps/codelab_cli/test/e2e/` на Dart VM

#### Scenario: e2e CLI против Dart-агента
- **WHEN** выполняется `fvm dart run melos run test:e2e:cli:dart-agent`
- **THEN** тесты `apps/codelab_cli/test/e2e/` без тега `scripted-only` идут с `CODELAB_E2E_AGENT=dart` против `codelab-agent serve --stdio --llm-script`, скомпилированного в kernel на этот прогон

#### Scenario: e2e CLI против Python-агента
- **WHEN** выполняется `fvm dart run melos run test:e2e:cli:python-agent`
- **THEN** идут только тесты с тегом `python-agent` с `CODELAB_E2E_AGENT=python`; без установленного Python-агента они пропущены с причиной, а прогон зелёный

### Requirement: Модульные тесты протокола
CodeLab SHALL тестировать encode/decode протокола, обработку неизвестных полей, валидацию невалидных сообщений и отображение протокольных ошибок.

#### Scenario: Декодируются неизвестные поля
- **WHEN** валидное сообщение ACP включает `_meta` или совместимые с будущим поля
- **THEN** round-trip encode/decode сохраняет поддерживаемые данные расширения

#### Scenario: Декодируется невалидное сообщение
- **WHEN** получены невалидные данные ACP
- **THEN** тесты подтверждают типизированную протокольную ошибку вместо падения приложения

### Requirement: Тесты core state
CodeLab SHALL тестировать переходы состояния сессии, обработку дублирующихся событий потока, политику approval и пути отмены.

#### Scenario: Получено дублирующееся событие потока
- **WHEN** fake transport эмитирует одно и то же обновление-снимок (не чанк содержимого) дважды
- **THEN** видимое состояние содержит одну логическую запись сообщения/tool/approval

#### Scenario: Снимок возвращается к прежнему значению
- **WHEN** fake transport эмитирует `plan` A, `plan` B и снова `plan` A в одном ходе
- **THEN** тесты подтверждают, что текущий план равен A

#### Scenario: Получены одинаковые чанки содержимого
- **WHEN** fake transport эмитирует один и тот же `agent_message_chunk` дважды
- **THEN** тесты подтверждают, что в ходе две дельты и склеенный текст полный

#### Scenario: Отмена происходит при ожидающих approval
- **WHEN** отмена происходит при наличии ожидающих запросов разрешения
- **THEN** тесты подтверждают, что каждый запрос получает outcome cancelled

### Requirement: Интеграционные тесты stdio
CodeLab SHALL тестировать stdio-интеграцию с `codelab-agent` либо совместимым тестовым двойником, использующим ту же семантику запуска/профиля. E2E-тесты `apps/codelab_desktop/integration_test/` SHALL параметризоваться агентом через `--dart-define=CODELAB_E2E_AGENT=scripted|dart` (по умолчанию `scripted`) и помощник `integration_test/support/e2e_agent.dart`; в режиме `dart` агент — бинарь `CODELAB_E2E_AGENT_BIN` со сценарием `integration_test/llm_scripts/<режим>.json`. Тесты поведения именно scripted-агента SHALL иметь тег `scripted-only` и исключаться в режиме `dart`. Код `apps/codelab_desktop/lib` для этого НЕ SHALL меняться.

Скрипты прогона на устройстве `melos run test:e2e:app:*` НЕ SHALL входить в `check` и в `ci.yml` (требования «Проверки workspace», «Непрерывная интеграция»); сами тесты SHALL проходить `fvm dart analyze` в составе `analyze`. Приёмкой выпуска прогон SHALL быть локально на macOS и в CI на macOS и Windows отдельными workflow («Приёмка приложения на macOS в CI», «Приёмка приложения на Windows в CI»). В каких ветках запускать прогон на устройстве — `AGENTS.md` §21.

#### Scenario: Референсный агент инициализируется
- **WHEN** тест stdio-интеграции запускает настроенную команду
- **THEN** CodeLab завершает `initialize` ACP

#### Scenario: Prompt turn стримит
- **WHEN** интеграционный тест отправляет `session/prompt`
- **THEN** CodeLab получает потоковые `session/update` и финальный ответ на prompt

#### Scenario: Тест в режиме Dart-агента
- **WHEN** `permission_flow_test.dart` запускается с `CODELAB_E2E_AGENT=dart`
- **THEN** карточка одобрения показывает команду `echo hello` из аргументов вызова `exec` — она же заголовок вызова

#### Scenario: Тест только для scripted-агента
- **WHEN** e2e-прогон идёт с `--exclude-tags scripted-only`
- **THEN** тест `agent dying mid-turn` не запускается

#### Scenario: Интеграционные тесты app анализируются в каждом прогоне
- **WHEN** выполняется `fvm dart run melos run analyze`
- **THEN** файлы `apps/codelab_desktop/integration_test/` проходят статический анализ без запуска на устройстве

### Requirement: Тесты Flutter UI
CodeLab SHALL тестировать состояния соединения, поведение prompt composer, рендеринг потокового transcript, approvals, видимость отмены, состояния ошибок и layout workbench.

#### Scenario: Рендерится UI approval
- **WHEN** состояние approval передано в UI
- **THEN** inline approval в строке вызова виден с элементами approve/reject

#### Scenario: Рендерится следующее действие для состояния ошибки
- **WHEN** UI получает состояние disconnected или failed
- **THEN** он показывает понятную пользователю сводку и конкретное действие для восстановления

#### Scenario: Рендерится панель Protocol
- **WHEN** в буфере кадров есть запросы, уведомления и ошибка, а сборка теста задаёт политику payload `full` или `metadataOnly`
- **THEN** виджет-тест видит таблицу кадров с подписями и тоном ошибки, панель выбранного кадра с InfoBar своей политики и замаскированными значениями — без реального агента и без Flutter-плагинов


### Requirement: Непрерывная интеграция
CodeLab SHALL запускать CI (`.github/workflows/ci.yml`) на push в `master` и `develop`, на каждый pull request, ночью по расписанию (`schedule`) и вручную (`workflow_dispatch`). Все джобы `ci.yml` SHALL выполняться на `ubuntu-latest`: прогонов `test:e2e:app:*` в нём нет, macOS-джобы допустимы только в `app-e2e-macos.yml`, а тесты app на Windows и macOS идут вне `ci.yml` («Приёмка приложения на Windows в CI», «Приёмка приложения на macOS в CI»). Python-агента в CI нет.

Охват прогона SHALL считать `ciScope` (`tool/ci/ci_scope.dart`, вызов — `tool/ci/affected.dart` в джобе `scope`):
- **Полный прогон** — джобы `fullJobs` со всеми шагами `check` (требование «Проверки workspace») и джоб `site`. Он выполняется, если `ci.yml` передал причину полного прогона (любое событие, кроме `pull_request`; pull request в `master`; pull request из `release/*`) или изменён файл вне пакетов workspace, вне документации и вне `site/`.
- **Только документация** (`docs/`, `openspec/`, `.claude/`, `*.md` в корне; `AGENTS.md`, `README.md`, `CHANGELOG.md` в любом каталоге) — без Dart-джобов. Исключение — матрица целей `docs/architecture/proposals/agent-parity-goals.md`: её правка добавляет `guard` (требование «Ночная проверка доказательств в CI»).
- **Затронутое** — остальные pull request:
  - `format` — по всему репозиторию;
  - `analyze` и `test` — для изменённых пакетов и всех, кто от них зависит транзитивно по `dependencies` и `dev_dependencies`;
  - `guard` — всегда, с `prompts:check`, если изменено ядро агента;
  - `conformance` — корпуса затронутых ACP-слоёв, а `conformance:embedded` — если затронуты `codelab_cli` или `codelab_embedded`;
  - `l10n` — при изменении файлов локализации `codelab_desktop` или `codelab_ui`;
  - `web-compile` — при изменении пакета с web-smoke точкой входа (ядро агента, мост встроенного агента, мост настроек) или пакета, который попадает в сборку этой точки: зависимости и dev-зависимости самого пакета, дальше — транзитивно только `dependencies`;
  - `e2e-cli-dart` — если затронуты `codelab_cli` или `codelab_agent`;
  - `e2e-cli-embedded` — если затронуты `codelab_cli` или `codelab_embedded`.
- Признак джоба `site` SHALL считаться независимо от Dart-матрицы (project-site «Проверка сайта в CI»).

Итоговый джоб `ci` SHALL быть единственным обязательным статусом: он красный, если `scope` не `success` или если `checks`, `site` или `parity` не `success` и не `skipped`. Пропущенные джобы матрицы merge не блокируют. Процессные правила проверки перед pull request и чек-лист pull request — `AGENTS.md` §21 и `.github/pull_request_template.md`.

#### Scenario: Pull request с нарушением
- **WHEN** открыт pull request, в котором нарушен формат, анализ, тест, сторож или web-компиляция затронутого
- **THEN** соответствующий джоб матрицы красный, и итоговый джоб `ci` красный

#### Scenario: Изменение пакета сужает проверки
- **WHEN** pull request в `develop` меняет только `packages/flutter/codelab_ui/lib/`
- **THEN** `ciScope` возвращает джобы `format`, `analyze`, `test` и `guard`, а `analyze` и `test` идут для `codelab_desktop` и `codelab_ui` (`ci_scope_test.dart`, «a package change scopes analyze and test to it and its dependents»)

#### Scenario: Только документация
- **WHEN** pull request меняет только `docs/architecture/testing.md`, `openspec/changes/x/tasks.md`, `.claude/commands/check.md`, `apps/codelab_cli/AGENTS.md` и `README.md`
- **THEN** `ciScope` не возвращает ни одного Dart-джоба (`ci_scope_test.dart`, «documentation only needs no code jobs»)

#### Scenario: Файл вне пакетов даёт полный прогон
- **WHEN** pull request меняет `pubspec.lock`, `analysis_options.yaml`, `.github/workflows/ci.yml` или `tool/ci/ci_scope.dart`
- **THEN** `ciScope` возвращает все джобы `fullJobs` без сужения по пакетам и называет файл в причине (`ci_scope_test.dart`, «a file outside the packages runs everything unscoped»)

#### Scenario: Причина полного прогона
- **WHEN** `ciScope` получает причину полного прогона `push to develop`, а изменён только `docs/x.md`
- **THEN** прогон полный, причина — `push to develop`, джобов столько же, сколько в `fullJobs` (`ci_scope_test.dart`, «an explicit full reason runs everything»)

#### Scenario: e2e CLI по затронутому
- **WHEN** pull request в `develop` меняет `packages/dart/codelab_client_acp/lib/` или `packages/dart/codelab_agent_core/lib/`, от которых транзитивно зависят `codelab_cli` или `codelab_agent`
- **THEN** матрица содержит `e2e-cli-dart`, а pull request, затрагивающий только `packages/flutter/codelab_ui/lib/`, его не содержит (`ci_scope_test.dart`, «the CLI e2e runs when the CLI or the agent binary is affected»)

#### Scenario: macOS-джобы только в приёмке app
- **WHEN** тест сторожа читает `.github/workflows/ci.yml` и остальные файлы `.github/workflows/*.yml`
- **THEN** у каждого джоба `ci.yml` `runs-on` — `ubuntu-latest`, и ни в одном workflow, кроме `app-e2e-macos.yml`, нет `runs-on` с `macos` (`ci_scope_test.dart`, «macOS-джобы только в app-e2e-macos.yml»), а скрипты джобов `checks` — только скрипты `fullJobs` без `test:e2e:app:*` (сценарий «Полный прогон CI совпадает с check»)

#### Scenario: Сайт в CI
- **WHEN** CI запускается на pull request, который меняет `site/**` или опубликованную документацию
- **THEN** джоб `site` на `ubuntu-latest` собирает и проверяет сайт, и его падение делает итоговый джоб `ci` и pull request красными

### Requirement: Приёмка приложения на Windows в CI
CodeLab SHALL запускать тесты `apps/codelab_desktop/integration_test/` на Windows отдельным workflow `.github/workflows/app-e2e-windows.yml` на `windows-latest` скриптом `test:e2e:app:windows`. Workflow SHALL запускаться по `workflow_dispatch` и на pull request в `master`; на push, по расписанию и на pull request в `develop` — НЕ SHALL. Его джобы НЕ SHALL входить в `ci.yml`, итоговый джоб `ci`, `check` и `fullJobs`.

#### Scenario: Pull request в develop не запускает Windows-приёмку
- **WHEN** тест сторожа читает `.github/workflows/app-e2e-windows.yml`
- **THEN** в блоке `on:` есть только `workflow_dispatch` и `pull_request` с `branches: [master]`, нет `push` и `schedule`, все `runs-on` — `windows-latest`, а джоб вызывает `test:e2e:app:windows` (`ci_scope_test.dart`, «Windows-приёмка не идёт на pull request в develop»)

#### Scenario: Выпуск запускает Windows-приёмку
- **WHEN** открыт pull request из `release/<version>` в `master`
- **THEN** запускается workflow `app-e2e-windows`, его падение даёт красный статус этого workflow, а итоговый джоб `ci` от него не зависит

#### Scenario: Windows-скрипт вне полной проверки
- **WHEN** тест сторожа сравнивает шаги `check` со скриптами `fullJobs`
- **THEN** ни в одном из них нет `test:e2e:app:windows` (`ci_scope_test.dart`, «Полный прогон CI совпадает с check»)

### Requirement: Приёмка приложения на macOS в CI
CodeLab SHALL запускать тесты `apps/codelab_desktop/integration_test/` на macOS против scripted-агента отдельным workflow `.github/workflows/app-e2e-macos.yml` на хосте `macos-*` скриптом `test:e2e:app:macos` — раннером `tool/e2e/run_app_e2e.dart --device macos` («Раннер интеграционных тестов app по файлам»). Workflow SHALL запускаться по `workflow_dispatch` и на pull request в `master`; на push, по расписанию и на pull request в `develop` — НЕ SHALL. Его джобы НЕ SHALL входить в `ci.yml`, итоговый джоб `ci`, `check` и `fullJobs`. Шаг прогона SHALL быть красным, если сводка раннера содержит строку `FAILED integration_test/`, независимо от кода выхода `melos`. Debug-сборка SHALL подписываться ad-hoc переменными окружения `FLUTTER_XCODE_*` шага, без сертификатов и секретов в джобе.

#### Scenario: Pull request в develop не запускает macOS-приёмку
- **WHEN** тест сторожа читает `.github/workflows/app-e2e-macos.yml`
- **THEN** в блоке `on:` есть `workflow_dispatch`, нет `push` и `schedule`, `pull_request` — только с `branches: [master]`, все `runs-on` начинаются с `macos-`, а джоб вызывает `test:e2e:app:macos` и проверяет журнал на `^FAILED integration_test/` (`ci_scope_test.dart`, «macOS-приёмка не идёт на pull request в develop»)

#### Scenario: Выпуск запускает macOS-приёмку
- **WHEN** открыт pull request из `release/<version>` в `master`
- **THEN** запускается workflow `app-e2e-macos`, его падение даёт красный статус этого workflow, а итоговый джоб `ci` от него не зависит

#### Scenario: macOS-скрипт вне полной проверки
- **WHEN** тест сторожа сравнивает шаги `check` со скриптами `fullJobs`
- **THEN** ни в одном из них нет `test:e2e:app:macos` (`ci_scope_test.dart`, «Полный прогон CI совпадает с check»)

#### Scenario: Dart scripted-агента на macOS
- **WHEN** раннер строит аргументы `flutter test` для `--device macos`
- **THEN** аргументы содержат `-d macos` и `--dart-define=CODELAB_E2E_DART=` с путём, оканчивающимся на `.fvm/flutter_sdk/bin/dart` (`app_e2e_plan_test.dart`, задача 1.3)

#### Scenario: Упавший файл делает шаг красным
- **WHEN** сводка раннера в журнале шага содержит `FAILED integration_test/fs_flow_test.dart`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::`

### Requirement: Раннер интеграционных тестов app по файлам
Раннер `tool/e2e/run_app_e2e.dart --device <устройство> [файлы]` SHALL прогонять файлы `integration_test/*_test.dart` последовательно, по одному на вызов `flutter test <файл> -d <устройство>`, и все — даже после падения. Код `79` («No tests ran») SHALL считаться пропуском, другой ненулевой — падением; итог SHALL быть ненулевым при падении хотя бы одного файла. На Windows scripted-агент SHALL получать `CODELAB_E2E_DART` — `dart.exe` FVM-закреплённого SDK.

#### Scenario: Упавший файл не останавливает прогон
- **WHEN** раннер получает коды выхода `0`, `1` и `0` трёх файлов
- **THEN** итог по файлам — `passed`, `failed`, `passed`, а код выхода раннера — `1` (`app_e2e_plan_test.dart`, задача 2.1)

#### Scenario: Файл без тестов — пропуск
- **WHEN** раннер получает коды выхода `79` и `0`
- **THEN** итог — `skipped` и `passed`, код выхода раннера — `0` (`app_e2e_plan_test.dart`, задача 2.1)

#### Scenario: Dart scripted-агента на Windows
- **WHEN** раннер строит аргументы `flutter test` для `--device windows`
- **THEN** аргументы содержат `-d windows` и `--dart-define=CODELAB_E2E_DART=` с путём, оканчивающимся на `.fvm/flutter_sdk/bin/cache/dart-sdk/bin/dart.exe` (`app_e2e_plan_test.dart`, задача 2.1)

#### Scenario: Выбор файлов
- **WHEN** каталог `integration_test/` содержит `fs_flow_test.dart`, `flutter_test_config.dart`, `support/e2e_agent.dart` и `agents_pane_flow_test.dart`
- **THEN** раннер прогоняет `agents_pane_flow_test.dart`, затем `fs_flow_test.dart`; явно переданный файл вне этого набора — ошибка с именем файла до первого запуска (`app_e2e_plan_test.dart`, задача 2.1)

### Requirement: Клиентская conformance-проверка на корпусе фикстур
CodeLab SHALL проигрывать каждую golden-фикстуру с ролью `client` против `AcpClientApplication` тестом `packages/dart/codelab_client_acp/test/fixtures/client_fixture_conformance_test.dart`. Melos-скрипт `conformance:client` SHALL запускать эту проверку и SHALL входить в полную проверку `check` и в джоб CI `conformance`.

#### Scenario: Корпус этапа 0 проходит
- **WHEN** выполняется `fvm dart run melos run conformance:client`
- **THEN** все 12 фикстур этапа 0 с ролью `client` проходят

#### Scenario: Полная проверка включает клиентский прогон
- **WHEN** выполняется `fvm dart run melos run check` или джоб CI `conformance`
- **THEN** запускается и `protocol-conformance`, и `conformance:client`


### Requirement: Интеграционный тест Reconnect посреди хода
CodeLab SHALL проверять Reconnect посреди хода интеграционным тестом в `apps/codelab_desktop/integration_test/session_list_load_flow_test.dart` в режиме `CODELAB_E2E_AGENT=dart`. Тест SHALL сам запускать `codelab-agent serve --ws` со сценарием `--llm-script` долгого хода и `--sessions-dir` во временной папке и подключать app по WebSocket. Процесс агента переживает Reconnect, поэтому тест проверяет отмену хода самим агентом. В режиме `scripted` тест SHALL пропускаться.

#### Scenario: Reconnect посреди хода по WebSocket
- **WHEN** app отправляет промпт, сценарий агента отвечает с задержкой, а тест вызывает `Reconnect` до ответа
- **THEN** после переподключения активна та же сессия, лента показывает реплику и «Completed with stopReason cancelled.», `isPromptSubmitting` и `canCancel` — `false`, а следующий промпт получает ответ агента

### Requirement: Интеграционный тест списка и загрузки сессий
CodeLab SHALL проверять список и загрузку сессий интеграционным тестом `apps/codelab_desktop/integration_test/session_list_load_flow_test.dart` в обоих режимах e2e-агента. В режиме `scripted` агент — режим `withSessionList` из `codelab_acp_testing`, агент со списком и загрузкой сессий, которые переживают перезапуск его процесса. В режиме `dart` агент — бинарь `codelab-agent` со сценарием `--llm-script` и `--sessions-dir` во временной папке теста: без журнала на диске агент не объявляет `loadSession` (change `add-llm-script-session-store`). Тест SHALL покрывать сайдбар со списком сессий проекта, загрузку выбранной сессии, загрузку открытой сессии после `Reconnect` и перезапуск app с теми же `SharedPreferences`. Перед каждым e2e-тестом снимок рабочего пространства в `SharedPreferences` SHALL удаляться, чтобы восстановление одного теста не влияло на другой.

#### Scenario: Перезапуск app восстанавливает активную сессию
- **WHEN** тест создаёт две сессии, отправляет промпт в одну, закрывает корневой scope app и создаёт его заново с теми же значениями `SharedPreferences`, затем подключается
- **THEN** сайдбар показывает обе сессии, активная сессия загружена через `session/load`, и её транскрипт совпадает с транскриптом до перезапуска

#### Scenario: Снимок не переходит между тестами
- **WHEN** e2e-тест начинается после теста, который сохранил снимок рабочего пространства
- **THEN** подключение в новом тесте не запускает восстановление сессий прошлого теста

### Requirement: Интеграционный тест палитры с командами агента
CodeLab SHALL проверять команды агента в палитре интеграционным тестом `apps/codelab_desktop/integration_test/command_palette_flow_test.dart` (строка Must R-20 матрицы паритета) на scripted-агенте в режиме `withAvailableCommands` из `codelab_acp_testing`. Режим SHALL объявлять после `session/new` команды `compact` без `input` и `plan` с `input.hint` и отвечать на промпт `/compact` отчётом о сжатии. Файл SHALL содержать два теста (design.md change `add-agent-builtin-slash-commands`, D9): тест с тегом `scripted-only` — полный сценарий на scripted-агенте (вытеснение заглушки `/plan`, команда `plan` с `input.hint`); и тест без тега, который идёт во всех режимах (`scripted`, `dart`, `embedded`) и проверяет встроенную команду агента `compact`: вытеснение заглушки клиента `/compact`, вставку в композер без `session/prompt` и отправку промпта `/compact`. Ответ агента на `/compact` в разных режимах разный (отчёт scripted-агента; `Nothing to compact.` или `Compacted: …` у Dart-агента) и SHALL браться из помощника `integration_test/support/e2e_agent.dart`. Пропуск по `!isScripted` убирается: Dart-агент объявляет `compact` (capability `agent-slash-commands`, «Встроенные команды MVP»). Тест SHALL покрывать открытие палитры по `Ctrl/Cmd+K`, вытеснение заглушки клиента, вставку команды в композер без `session/prompt`, отправку, нечёткий поиск inline-триггера `/` и выполнение команды клиента без `session/prompt`.

#### Scenario: Команда агента доходит до агента
- **WHEN** агент объявил `compact`, пользователь открывает палитру `Ctrl/Cmd+K`, выбирает `compact` и отправляет промпт из композера
- **THEN** до отправки агент не получил `session/prompt`, после отправки получил `session/prompt` с текстом `/compact`, а лента показывает реплику `/compact` и ответ агента на неё

#### Scenario: Палитра против Dart-агента
- **WHEN** тест без тега идёт в режиме `CODELAB_E2E_AGENT=dart` или `embedded`
- **THEN** тест не пропускается: палитра показывает `/compact` агента вместо заглушки клиента, отправка даёт в ленте реплику `/compact` и ответ Dart-агента из помощника `e2e_agent.dart`

#### Scenario: Команда клиента выполняется в app
- **WHEN** пользователь выбирает в палитре `/new`
- **THEN** создаётся новая сессия, а агент не получает `session/prompt`

### Requirement: PTY-e2e терминального клиента
E2E-тесты `apps/codelab_cli/test/e2e/` SHALL запускать CLI как процесс (Dart VM, программа один раз компилируется в kernel) против агента, выбранного переменной окружения `CODELAB_E2E_AGENT`: `scripted` (по умолчанию) — scripted stdio-агент из `codelab_acp_testing`; `dart` — `codelab-agent serve --stdio` со сценарием `--llm-script` из `test/e2e/llm_scripts/`, запущенный из kernel без импорта `package:codelab_agent_*`; `python` — `codelab serve --stdio` из `PATH` с временным `CODELAB_HOME` и провайдером `mock`. Ожидания, которые у агентов различаются (текст ответа, заголовок и команда одобрения, итог одобрения, модели), SHALL браться из одного помощника `test/e2e/support/e2e_agent.dart`, а не из текстов конкретного агента в тестах. Тесты поведения, которое есть только у scripted-агента, и тесты, не зависящие от агента, SHALL иметь тег `scripted-only`; тесты обычного хода, которые идут и против Python-агента, — тег `python-agent`. Каждый сценарий `--llm-script` e2e CLI SHALL загружаться без ошибок (`apps/codelab_agent/test/llm_scripts_load_test.dart`); имена тестов SHALL совпадать с id критериев матрицы целей (`cli/<id>`). Интерактивные сценарии SHALL идти через псевдотерминал системной утилиты `script` (обвязка `test/e2e/support/pty_process.dart`), команда которой собирается по ОС в одном месте: BSD `script` на macOS, util-linux `script` на Linux. Без утилиты и на Windows PTY-тест SHALL пропускаться с сообщением, а не падать. Переводы строк PTY SHALL нормализоваться перед сравнением. E2E CLI SHALL входить в `melos run test` (Dart VM, `AGENTS.md` §21) и НЕ SHALL требовать устройства или симулятора. Тест против Python-агента SHALL пропускаться с сообщением, если агент не установлен (`codelab serve --help` не отвечает как Python-агент). Полноэкранный режим SHALL проверяться на трёх уровнях: модульными тестами чистого ядра экрана (`reduce`, `render`) без терминала и без `dart_tui`; тестами адаптера через `Program` с `withInput`/`withOutput`/`withWindowSize`/`withoutSignalHandler`, без терминала, где ответы терминала (kitty, modifyOtherKeys, bracketed paste) подаются байтами; дымовым PTY-e2e `cli/tui-smoke`.

#### Scenario: Обвязка даёт терминал
- **WHEN** `PtyProcess.start('sh', ['-c', 'test -t 0 && test -t 1; exit 3'], columns: 100, rows: 30)` на macOS или Linux
- **THEN** код выхода — `3`, а `tput cols` внутри обвязки печатает `100`

#### Scenario: Нет утилиты script
- **WHEN** `script` нет в `PATH`
- **THEN** PTY-тесты помечаются пропущенными с причиной, прогон зелёный

#### Scenario: Дымовой тест TUI
- **WHEN** `cli/tui-smoke` запускает `codelab --ui tui` в PTY 100×30 против scripted-агента, вводит промпт и Ctrl+D
- **THEN** ответ агента виден на экране, вывод содержит `ESC[?1049h`, затем `ESC[?1049l`, `ESC[?2004l` и `ESC[?25h`, код выхода `0`

#### Scenario: Тот же тест против Dart-агента
- **WHEN** `cli/repl-permission-allow-once` идёт с `CODELAB_E2E_AGENT=dart`
- **THEN** блок одобрения показывает команду `echo hello` из сценария, `y` разрешает вызов, а ход заканчивается выполненным вызовом `echo hello`

#### Scenario: Python-агент не установлен
- **WHEN** `CODELAB_E2E_AGENT=python`, а `codelab serve --help` не отвечает как Python-агент
- **THEN** тесты с тегом `python-agent` пропущены с причиной `Python agent (codelab serve) is not installed`, прогон зелёный

#### Scenario: Ответ Python-агента
- **WHEN** `cli/headless-print-basic` идёт с `CODELAB_E2E_AGENT=python` и установленным Python-агентом
- **THEN** stdout содержит `Mock response`, код выхода `0`

### Requirement: Встроенный режим в e2e и conformance
Встроенный агент SHALL проверяться на трёх уровнях (design.md change `add-embedded-agent-mode`, D10):
- **Пакет.** Тесты `packages/dart/codelab_embedded/test/` на Dart VM работают на `InProcessAcpLink`, временном `CODELAB_HOME` и `MockClient` провайдера и входят в `melos run test`.
- **CLI.**
  - E2E `apps/codelab_cli/test/e2e/` с `CODELAB_E2E_AGENT=embedded` запускают CLI из kernel тестовой точки входа `test/e2e/support/embedded_cli_main.dart`. Эта точка передаёт `runCodelab(…, embeddedOpener:)` открыватель `scriptedEmbeddedAgentOpener` со сценарием `test/e2e/llm_scripts/<сценарий>.json`, путь к которому задаёт переменная теста. Тесты с тегом `scripted-only` исключаются. Скрипт `melos run test:e2e:cli:embedded` входит в `melos run check`.
  - Скрипт `melos run conformance:embedded` — `codelab test-scenario packages/dart/codelab_acp_testing/fixtures/acp --agent embedded` — тоже входит в `check`.
- **App.**
  - Интеграционные тесты `apps/codelab_desktop/integration_test/` с `--dart-define=CODELAB_E2E_AGENT=embedded` подключаются типом `Embedded agent`. Поддержка `integration_test/support/e2e_agent.dart` передаёт `CodeLabBootstrap` scope с открывателем `scriptedEmbeddedAgentOpener`.
  - `fs_flow_test` и `terminal_flow_test` в этом режиме пропускаются с причиной: встроенный агент не шлёт `fs/*` и `terminal/*`.
  - Скрипт `melos run test:e2e:app:embedded` НЕ SHALL входить в `check` и в CI. Эти тесты SHALL проходить `fvm dart analyze` в составе `analyze`. В каких ветках их запускать на устройстве — `AGENTS.md` §21.

Рабочий код клиентов (`lib/`) НЕ SHALL импортировать `package:codelab_embedded/testing.dart`. Исключение — драйвер фикстур CLI `lib/src/scenario/`.

#### Scenario: E2E CLI против встроенного агента
- **WHEN** `cli/repl-permission-allow-once` идёт с `CODELAB_E2E_AGENT=embedded`
- **THEN** блок одобрения показывает команду из сценария, `y` разрешает вызов, ход заканчивается выполненным вызовом, а дочерний процесс агента не запускается

#### Scenario: check содержит встроенный режим
- **WHEN** выполняется `fvm dart run melos run check`
- **THEN** в шагах есть `test:e2e:cli:embedded` и `conformance:embedded`, и нет `test:e2e:app:embedded`

#### Scenario: Тестовый сценарий не попадает в app
- **WHEN** файл в `apps/codelab_desktop/lib/` импортирует `package:codelab_embedded/testing.dart`
- **THEN** `fvm dart run melos run guard` падает и называет файл и строку

### Requirement: Проверка доказательств матрицы целей
Тест `packages/dart/codelab_architecture_tests/test/parity_evidence_test.dart` SHALL разбирать матрицу целей `docs/architecture/proposals/agent-parity-goals.md` и проверять доказательства каждой строки Must (задача 9.1; design.md change `switch-default-agent-to-dart`, D2–D5).

**Разбор.**
- Тест SHALL брать строки с приоритетом `Must` из таблиц §3 (заголовок с колонкой «Приоритет») и все строки таблицы §4.1.
- Строка таблицы, у которой число ячеек отличается от заголовка, SHALL быть ошибкой разбора с номером строки файла, какой бы ни был её приоритет. Ячейки делятся по `|`, не экранированному `\`.
- Число найденных строк Must SHALL совпадать с итогом Must сводки §7; расхождение — ошибка разбора.
- Доказательства строки SHALL извлекаться из фрагментов в обратных кавычках колонки «Критерий приёмки»:
  - `acp/<id>`;
  - `cli/<id>`;
  - `core/<id>`;
  - `app:<файл>`;
  - путь файла теста (`packages/…_test.dart`, `apps/…_test.dart`);
  - шаблоны `acp/*` и `app:*`.
  Строка Must без единого доказательства SHALL получать статус `missing`. Строка закрыта, только если закрыто каждое её доказательство.

**Существование** проверяется в каждом запуске, без отчётов.
- Правила:
  - `acp/<id>` — есть `packages/dart/codelab_acp_testing/fixtures/acp/<id>.json`, и среди ролей фикстуры есть `agent`: строка матрицы — цель агента, а фикстуру без роли `agent` агентский корпус пропускает;
  - `cli/<id>` — в `apps/codelab_cli/test/e2e/` есть вызов `test(` или `group(`, не вложенный в тело другого `group(`, первый строковый литерал которого начинается с `cli/<id>`, а за id идёт конец литерала, `:` или пробел (id — начало полного имени теста в отчёте; design.md, D3, уточнение 2026-11-10);
  - `core/<id>` — то же в тестах `codelab_agent_core`, `codelab_agent_io`, `codelab_agent_acp`, `codelab_agent_mcp`, `codelab_embedded` и `apps/codelab_agent`;
  - `app:<файл>` — есть `apps/codelab_desktop/integration_test/<файл>`;
  - путь файла теста — файл есть.
- Упоминание id в комментарии НЕ SHALL считаться тестом.
- Исключений нет: каждое нарушение SHALL ронять тест строкой `<строка> <доказательство> missing`, строка без доказательств — `<строка> (no evidence) missing`, фикстура без роли `agent` — `<строка> acp/<id> has roles [<роли>] without "agent"`. Временного списка известных пробелов нет: храповик `knownGaps` удалён, когда закрылись его последние записи K-02 и R-08 (change `add-agent-builtin-slash-commands`, задача 4.1).

**Статус** проверяется только при заданной переменной `CODELAB_PARITY_RESULTS` — каталоге отчётов (требование «Машинные отчёты прогонов»).
- Без переменной группа статуса SHALL пропускаться с причиной `CODELAB_PARITY_RESULTS is not set: status is checked by the nightly parity job`.
- Если переменная задана, а каталога или файла `meta.json` нет, тест SHALL падать.
- Статус доказательства SHALL быть одним из пяти:
  - `pass` — в обязательном источнике (design.md, D5) есть хотя бы один пройденный тест id, ни одного пропущенного и ни одного упавшего в любом источнике;
  - `failed` — тест id упал в любом источнике или упал набор, в котором он лежит;
  - `skipped` — тест id пропущен в обязательном источнике либо в дополнительном с причиной вне перечня `allowedSkips`; для доказательства-пути файла теста — пропущен тест файла с причиной вне перечня `allowedSkips` (пропуск по перечню строку не открывает, решение Q8);
  - `not-run` — в обязательном источнике нет ни одного теста id, в том числе исключённого тегом `scripted-only`;
  - `missing` — доказательство не существует.
- Тест принадлежит id, если его полное имя в отчёте начинается с id, а за id идёт конец, `:` или пробел.
- Без переменной `CODELAB_PARITY_APP_RESULTS` доказательства `app:` SHALL получать статус `deferred`: он печатается, но тест не роняет. С переменной они проверяются по отчётам app.
- Тест SHALL падать, если хотя бы одно доказательство строки Must не `pass` и не `deferred`. Сообщение — строки `<строка> <доказательство> <статус> [<источник>] [<причина>]`, отсортированные по id строки, а первой строкой — содержимое `meta.json`.

Логика разбора и свёртки SHALL проверяться модульными тестами на временном дереве: своя матрица, фикстуры и отчёты. Настоящая матрица для них не нужна.

#### Scenario: Нет файла фикстуры
- **WHEN** строка Must временной матрицы ссылается на `acp/slash-help`, а файла фикстуры нет
- **THEN** проверка существования падает со строкой `R-08 acp/slash-help missing` (`evidence_test.dart`, «Нет файла фикстуры: R-08 acp/slash-help missing»)

#### Scenario: Фикстура без роли agent
- **WHEN** строка Must ссылается на `acp/x`, а у фикстуры `acp/x.json` только роль `client`
- **THEN** проверка существования падает строкой с `acp/x`, ролями фикстуры и `without "agent"` (`evidence_test.dart`, «фикстура без роли agent — не доказательство строки»)

#### Scenario: Id только в комментарии
- **WHEN** id `core/x` встречается в тестах только в комментарии `// core/x`
- **THEN** доказательство `core/x` — `missing`

#### Scenario: Id во вложенном тесте
- **WHEN** `test('core/x: …')` вложен в `group('другое имя', …)`, а других вызовов с `core/x` нет
- **THEN** доказательство `core/x` — `missing`: полное имя в отчёте начинается с `другое имя`

#### Scenario: Id во внешней группе
- **WHEN** `group('core/x', …)` стоит на верхнем уровне `main`, а внутри него тесты с другими именами
- **THEN** доказательство `core/x` существует

#### Scenario: Сломанная строка таблицы
- **WHEN** строка таблицы §3 содержит неэкранированный `|` внутри обратных кавычек, и число ячеек больше, чем в заголовке
- **THEN** тест падает с ошибкой разбора и номером строки файла

#### Scenario: Число строк Must не совпадает со сводкой
- **WHEN** во временной матрице 3 строки Must, а итог сводки §7 — 4
- **THEN** тест падает с ошибкой разбора

#### Scenario: Без отчётов
- **WHEN** `fvm dart run melos run guard` выполняется без `CODELAB_PARITY_RESULTS`
- **THEN** группа статуса пропущена с причиной, а прогон зелёный, если существование в порядке

#### Scenario: Каталог отчётов без meta.json
- **WHEN** `CODELAB_PARITY_RESULTS` указывает на пустой каталог
- **THEN** тест падает с сообщением об отсутствии `meta.json`

#### Scenario: Тест scripted-only в режиме dart
- **WHEN** единственный тест `cli/x` имеет тег `scripted-only` и потому отсутствует в `cli-dart.json`
- **THEN** доказательство `cli/x` — `not-run`, тест падает

#### Scenario: Падение в дополнительном источнике
- **WHEN** фикстура `acp/x` проходит в отчёте `conformance:agent`, но в `scenario-embedded.xml` у неё `failure`
- **THEN** доказательство `acp/x` — `failed` с источником `scenario-embedded.xml`

#### Scenario: Пропуск по спецификации в дополнительном источнике
- **WHEN** фикстура `acp/mcp-stdio-tool-call` проходит в `conformance:agent`, а в `scenario-embedded.xml` пропущена с причиной `setup.mcp cannot be passed to the agent process`
- **THEN** доказательство — `pass`

#### Scenario: Отчёты app не переданы
- **WHEN** задана только `CODELAB_PARITY_RESULTS`, а строка Must ссылается на `app:fs_flow_test.dart`
- **THEN** доказательство печатается как `deferred`, и тест из-за него не падает

### Requirement: Машинные отчёты прогонов
Если переменная окружения `CODELAB_TEST_REPORT_DIR` задана и не пуста, Melos-скрипты SHALL дополнительно писать машинные отчёты в этот каталог (design.md change `switch-default-agent-to-dart`, D6):
- `test` и `test:dart` — JSON-отчёт `package:test` (`--file-reporter json:`) на каждый пакет: `flutter/<пакет>.json` и `dart/<пакет>.json`;
- `conformance:agent` и `conformance:client` — `dart/<пакет>.conformance.json`;
- `test:e2e:cli:dart-agent` и `test:e2e:cli:embedded` — `cli-dart.json` и `cli-embedded.json`;
- `conformance:embedded` — JUnit `scenario-embedded.xml` (`codelab test-scenario --junit`);
- `test:e2e:app:dart-agent` и `test:e2e:app:embedded` — `app/<режим>/<файл>.json` на каждый файл (`<файл>` — имя файла теста целиком, например `fs_flow_test.dart.json`) и `app/<режим>/meta.json` с коммитом, версией macOS и временем.

Скрипт SHALL создавать нужные подкаталоги. Без переменной команды скриптов, их вывод и коды выхода SHALL оставаться прежними. Упавший тест SHALL попадать в отчёт, а код выхода скрипта — оставаться ненулевым.

#### Scenario: Без переменной
- **WHEN** `fvm dart run melos run test:e2e:cli:dart-agent` выполняется без `CODELAB_TEST_REPORT_DIR`
- **THEN** ни одного файла отчёта не создано, вывод и код выхода прежние

#### Scenario: Отчёт e2e CLI
- **WHEN** тот же скрипт выполняется с `CODELAB_TEST_REPORT_DIR=<tmp>`
- **THEN** `<tmp>/cli-dart.json` содержит события `testStart` и `testDone` с именами, начинающимися с `cli/`, и событие `done`

#### Scenario: Отчёт пакета через melos exec
- **WHEN** `fvm dart run melos run test:dart` выполняется с `CODELAB_TEST_REPORT_DIR=<tmp>`
- **THEN** для каждого пакета с каталогом `test` есть `<tmp>/dart/<имя пакета>.json`, и ни один файл не называется `.json` без имени

#### Scenario: Упавший тест в отчёте
- **WHEN** один тест набора падает при заданной переменной
- **THEN** в отчёте у него `testDone` с `result` `failure` или `error`, а скрипт завершается с ненулевым кодом

### Requirement: Ночная проверка доказательств в CI
CI SHALL ночью публиковать машинные отчёты и проверять по ним доказательства матрицы целей. Для событий `schedule` и `workflow_dispatch` в `.github/workflows/ci.yml` (design.md change `switch-default-agent-to-dart`, D7):
- каждый джоб матрицы `checks` SHALL выполняться с `CODELAB_TEST_REPORT_DIR` и публиковать каталог отчётов артефактом `parity-results-<джоб>` даже при падении джоба, кроме случая утечки секрета: если проверка утечек, выполненная в окружении джоба перед загрузкой, нашла значение секрета, артефакт НЕ SHALL публиковаться, а джоб SHALL быть красным;
- джоб `parity` SHALL запускаться после `checks`, в том числе после красного `checks`;
- `parity` SHALL собрать артефакты в `parity-results/` и записать `parity-results/meta.json` с полями `commit`, `ref`, `event`, `run_id`, `run_attempt`, `created_at`;
- `parity` SHALL выполнить `fvm dart test packages/dart/codelab_architecture_tests/test/parity_evidence_test.dart` с `CODELAB_PARITY_RESULTS=parity-results`;
- `parity` SHALL опубликовать `parity-results` артефактом со сроком хранения 90 дней и вывести итог в Step Summary; перед загрузкой он SHALL так же проверить утечки, и при утечке артефакт НЕ SHALL публиковаться.

Для `pull_request` и `push` переменная отчётов НЕ SHALL задаваться, а джоб `parity` НЕ SHALL запускаться. Агрегатор `ci` SHALL принимать результат `parity` `success` или `skipped`.

Правило охвата pull request (`tool/ci/ci_scope.dart`): изменение `docs/architecture/proposals/agent-parity-goals.md` SHALL добавлять джоб `guard`, даже если остальные изменённые файлы — только документация.

Проверка утечек (design.md change `switch-default-agent-to-dart`, D16) SHALL падать, если в файле каталога отчётов найдено значение длиной от 8 символов переменной окружения процесса из набора имён D16 (`TOKEN`, `KEY`, `SECRET` и другие, без учёта регистра; в сыром, JSON- и XML-экранированном виде), а также если в каталоге есть символическая ссылка. Маркер `sk-test-leak-` блокирует только в отчётах app; в отчётах CI он даёт предупреждение в логе. Само значение проверка НЕ SHALL печатать.

#### Scenario: Ночной запуск публикует отчёты
- **WHEN** CI запускается по `schedule`
- **THEN** у запуска есть артефакты `parity-results-<джоб>` для каждого джоба матрицы и итоговый артефакт `parity-results` с `meta.json`

#### Scenario: Pull request без parity
- **WHEN** CI запускается на pull request
- **THEN** джоб `parity` пропущен, артефактов `parity-results*` нет, а агрегатор `ci` зелёный при зелёных `checks`

#### Scenario: Красные checks ночью
- **WHEN** ночью падает джоб `e2e-cli-dart`
- **THEN** джоб `parity` всё равно выполняется и называет доказательства `cli/*` со статусом `failed` или `not-run`

#### Scenario: Правка только матрицы
- **WHEN** pull request меняет только `docs/architecture/proposals/agent-parity-goals.md`
- **THEN** `ciScope` возвращает джоб `guard`

#### Scenario: Секрет окружения в отчёте
- **WHEN** окружение содержит `FOO_TOKEN=sk-test-leak-0123456789`, и это значение встречается в файле `parity-results/`
- **THEN** `parity_evidence_test` падает с именем файла, а вывод не содержит `sk-test-leak-0123456789`
