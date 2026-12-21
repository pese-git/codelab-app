## ADDED Requirements

### Requirement: Приёмка приложения на Linux в CI
CodeLab SHALL запускать тесты `apps/codelab_desktop/integration_test/` на Linux против scripted-агента отдельным workflow `.github/workflows/app-e2e-linux.yml` скриптом `test:e2e:app:linux` по `workflow_dispatch` и на pull request в `master`; на push, по расписанию, на pull request в `develop` и в `ci.yml`, `ci`, `check`, `fullJobs` — НЕ SHALL. Шаг прогона SHALL быть зелёным только при полной приёмке: сводка после `== Summary` содержит `PASSED integration_test/`, но не `FAILED` и `SKIPPED`.

#### Scenario: Pull request в develop не запускает Linux-приёмку
- **WHEN** тест сторожа читает `.github/workflows/app-e2e-linux.yml`
- **THEN** в блоке `on:` есть `workflow_dispatch` и `pull_request` только с `branches: [master]`, нет `push` и `schedule`, все `runs-on` начинаются с `ubuntu-`, а джоб вызывает `test:e2e:app:linux`, задаёт экран `-screen 0`, печатает экран `xdpyinfo`, через `tool/e2e/ci_run_app_e2e.sh` проверяет сводку журнала после `== Summary` на `^FAILED integration_test/`, `^SKIPPED integration_test/` и `^PASSED integration_test/`, задаёт `permissions:` с `contents: read` и не ссылается на `${{ secrets.` — секретов джоб не получает (`ci_scope_test.dart`, «Linux-приёмка не идёт на pull request в develop»)

#### Scenario: Выпуск запускает Linux-приёмку
- **WHEN** открыт pull request из `release/<version>` в `master`
- **THEN** запускается workflow `app-e2e-linux`, его падение даёт красный статус этого workflow, а итоговый джоб `ci` от него не зависит

#### Scenario: Linux-скрипт вне полной проверки
- **WHEN** тест сторожа сравнивает шаги `check` со скриптами `fullJobs`
- **THEN** ни в одном из них нет `test:e2e:app:linux` (`ci_scope_test.dart`, «Полный прогон CI совпадает с check»)

#### Scenario: Linux-скрипт идёт раннером по файлам
- **WHEN** запускается Melos-скрипт `test:e2e:app:linux`
- **THEN** он вызывает раннер `tool/e2e/run_app_e2e.dart --device linux` («Раннер интеграционных тестов app по файлам»), а не собственный цикл по файлам

#### Scenario: Dart scripted-агента на Linux
- **WHEN** раннер строит аргументы `flutter test` для `--device linux`
- **THEN** аргументы содержат `-d linux` и `--dart-define=CODELAB_E2E_DART=` с путём, оканчивающимся на `.fvm/flutter_sdk/bin/dart` (`app_e2e_plan_test.dart`, задача 1.2)

#### Scenario: Экран Xvfb задан явно и виден в журнале
- **WHEN** джоб `app-e2e-linux` запускает приложение
- **THEN** приложение идёт под виртуальным X-дисплеем Xvfb с размером экрана, заданным в workflow явно (`-screen 0 <ширина>x<высота>x<глубина>`), а шаг диагностики до прогона печатает размер этого экрана

#### Scenario: Окно e2e на Linux получает размер теста
- **WHEN** `flutter_test_config.dart` перед тестом вызывает `setContentSize` канала `codelab/e2e_window` с 1440×900 в debug-сборке на Linux под Xvfb
- **THEN** debug-сборка Linux-раннера отвечает на вызов, задавая области вида запрошенный логический размер: он становится 1440×900 в пределах 5 с, и тест не падает на «the screen may be too small» (прогон `app-e2e-linux` по `workflow_dispatch`, задача 4.3)

#### Scenario: Упавший файл делает шаг красным
- **WHEN** сводка раннера в журнале шага содержит `FAILED integration_test/fs_flow_test.dart`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::`

#### Scenario: Нулевой прогон делает шаг красным
- **WHEN** в журнале шага нет строки `== Summary` (раннер не дошёл до сводки) или сводка после неё не содержит ни одной строки `PASSED integration_test/`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::`, потому что нет сводки или в ней нет ни одной строки `PASSED integration_test/`

#### Scenario: Пропущенный файл делает шаг красным
- **WHEN** сводка после `== Summary` содержит 23 строки `SKIPPED integration_test/` (файлы вернули `79`) и одну `PASSED integration_test/`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::` с числом пропущенных файлов

#### Scenario: Пропуск отдельного теста не делает файл пропущенным
- **WHEN** в файле один тест пропущен на Linux через `skip:` с причиной, а остальные тесты файла исполнились
- **THEN** сводка содержит для файла `PASSED`, и пропуск шаг не краснит; файл, в котором не исполнился ни один тест, получает `SKIPPED`, и шаг его не принимает («Пропущенный файл делает шаг красным»)

#### Scenario: Ненулевой код melos при чистой сводке
- **WHEN** сводка после `== Summary` содержит только строки `PASSED integration_test/`, а `melos run` вернул ненулевой код
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::`; код `melos` проверяется после проверок сводки

#### Scenario: Строки до сводки не влияют на итог
- **WHEN** вывод тестов до строки `== Summary` содержит строку, начинающуюся с `PASSED integration_test/`, а после маркера сводки нет
- **THEN** шаг прогона красный: проверяется только хвост журнала после `== Summary`

## MODIFIED Requirements

### Requirement: Интеграционные тесты stdio
CodeLab SHALL тестировать stdio-интеграцию с `codelab-agent` либо совместимым тестовым двойником, использующим ту же семантику запуска/профиля. E2E-тесты `apps/codelab_desktop/integration_test/` SHALL параметризоваться агентом через `--dart-define=CODELAB_E2E_AGENT=scripted|dart` (по умолчанию `scripted`) и помощник `integration_test/support/e2e_agent.dart`; в режиме `dart` агент — бинарь `CODELAB_E2E_AGENT_BIN` со сценарием `integration_test/llm_scripts/<режим>.json`. Тесты поведения именно scripted-агента SHALL иметь тег `scripted-only` и исключаться в режиме `dart`. Код `apps/codelab_desktop/lib` для этого НЕ SHALL меняться.

Скрипты прогона на устройстве `melos run test:e2e:app:*` НЕ SHALL входить в `check` и в `ci.yml` (требования «Проверки workspace», «Непрерывная интеграция»); сами тесты SHALL проходить `fvm dart analyze` в составе `analyze`. Приёмкой выпуска прогон SHALL быть локально на macOS и в CI на macOS, Windows и Linux отдельными workflow («Приёмка приложения на macOS в CI», «Приёмка приложения на Windows в CI», «Приёмка приложения на Linux в CI»). В каких ветках запускать прогон на устройстве — `AGENTS.md` §21.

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

#### Scenario: Агент e2e по умолчанию — scripted
- **WHEN** e2e-тест app запускается без `--dart-define=CODELAB_E2E_AGENT` или с `--dart-define=CODELAB_E2E_AGENT=scripted`
- **THEN** помощник `integration_test/support/e2e_agent.dart` запускает scripted-агента

#### Scenario: Режим Dart-агента в e2e
- **WHEN** e2e-прогон идёт с `--dart-define=CODELAB_E2E_AGENT=dart`
- **THEN** помощник `integration_test/support/e2e_agent.dart` запускает бинарь `CODELAB_E2E_AGENT_BIN` со сценарием `integration_test/llm_scripts/<режим>.json`, а тесты с тегом `scripted-only` исключаются

#### Scenario: Где идёт приёмка выпуска
- **WHEN** выпуск проходит приёмку `test:e2e:app:*`
- **THEN** она идёт локально на macOS и в CI на macOS, Windows и Linux («Приёмка приложения на macOS в CI», «Приёмка приложения на Windows в CI», «Приёмка приложения на Linux в CI»).

### Requirement: Непрерывная интеграция
CodeLab SHALL запускать CI (`.github/workflows/ci.yml`) на push в `master` и `develop`, на каждый pull request, ночью по расписанию (`schedule`) и вручную (`workflow_dispatch`). Все джобы `ci.yml` SHALL выполняться на `ubuntu-latest`: прогонов `test:e2e:app:*` в нём нет, macOS-джобы допустимы только в `app-e2e-macos.yml`, а тесты app на Windows, macOS и Linux идут вне `ci.yml` («Приёмка приложения на Windows в CI», «Приёмка приложения на macOS в CI», «Приёмка приложения на Linux в CI»). Python-агента в CI нет.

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

#### Scenario: Приёмка app только в своих workflow
- **WHEN** тест сторожа читает строки-не-комментарии всех `.github/workflows/*.{yml,yaml}`, кроме `app-e2e-windows.yml`, `app-e2e-windows-arm64.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`, и всех composite actions `.github/actions/**/action.{yml,yaml}`
- **THEN** ни в одной нет `test:e2e:app:`, `run_app_e2e.dart`, `Xvfb`, `xvfb-run`, строки с `integration_test/` вместе с `-d linux`, `-d macos` или `-d windows` и строки по шаблону `flutter test .* -d ` — тесты app на Windows, macOS и Linux и виртуальный дисплей идут вне `ci.yml` (`ci_scope_test.dart`, «Приёмка app только в своих workflow»)
