## ADDED Requirements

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

## MODIFIED Requirements

### Requirement: Интеграционные тесты stdio
CodeLab SHALL тестировать stdio-интеграцию с `codelab-agent` либо совместимым тестовым двойником, использующим ту же семантику запуска/профиля. E2E-тесты `apps/codelab_desktop/integration_test/` SHALL параметризоваться агентом через `--dart-define=CODELAB_E2E_AGENT=scripted|dart` (по умолчанию `scripted`) и помощник `integration_test/support/e2e_agent.dart`; в режиме `dart` агент — бинарь `CODELAB_E2E_AGENT_BIN` со сценарием `integration_test/llm_scripts/<режим>.json`. Тесты поведения именно scripted-агента SHALL иметь тег `scripted-only` и исключаться в режиме `dart`. Код `apps/codelab_desktop/lib` для этого НЕ SHALL меняться. Прогон `test:e2e:app:*` SHALL быть приёмкой выпуска: локально на macOS и на Windows в CI («Приёмка приложения на Windows в CI»); в feature-ветке — статический анализ.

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

### Requirement: Непрерывная интеграция
CodeLab SHALL запускать CI (`.github/workflows/ci.yml`) на каждый pull request и на push в `master` и `develop`. Обязательные джобы `format`, `analyze`, `test`, `conformance`, `guard`, `web-compile` и `e2e-cli-dart` SHALL запускать соответствующие Melos-скрипты на FVM-закреплённом SDK; `e2e-cli-dart` — `test:e2e:cli:dart-agent`. Обязательный джоб `site` SHALL проверять сайт `site/` на Node из `site/.nvmrc` (project-site «Проверка сайта в CI»; design.md change `add-astro-site`, D13); итоговый джоб `ci` SHALL ждать его наравне с джобами матрицы. Python-агента в CI нет, и прогон против него в CI НЕ SHALL запускаться. Ночной запуск по расписанию SHALL прогонять те же джобы. Джобы `ci.yml` SHALL идти на `ubuntu-latest`, интеграционные тесты в нём — на Dart VM; macOS-джобов нет ни в одном workflow; тесты app на Windows — вне `ci.yml` («Приёмка приложения на Windows в CI»). Шаблон pull request SHALL содержать чек-лист: OpenSpec change, тесты, сторонний код.

#### Scenario: Pull request с нарушением
- **WHEN** открыт pull request, в котором нарушен формат, анализ, тест, сторож или web-компиляция
- **THEN** соответствующий джоб CI красный

#### Scenario: Интеграционные тесты на Dart VM
- **WHEN** `ci.yml` запускается на pull request, push или по расписанию
- **THEN** интеграционные тесты чистых Dart-пакетов (реальные процессы и сокеты `codelab_acp_transports`) выполняются в джобе `test` на `ubuntu-latest`, а джобов на macOS в workflow нет

#### Scenario: Джобов на macOS нет
- **WHEN** тест сторожа читает `.github/workflows/ci.yml` и остальные файлы `.github/workflows/*.yml`
- **THEN** у каждого джоба `ci.yml` `runs-on` — `ubuntu-latest`, и ни в одном workflow нет `runs-on` с `macos` (`ci_scope_test.dart`, «Джобов на macOS нет»)

#### Scenario: Шаблон pull request
- **WHEN** автор открывает pull request на GitHub
- **THEN** описание заполнено чек-листом из `.github/pull_request_template.md` с пунктами об OpenSpec change, тестах и стороннем коде

#### Scenario: e2e CLI против Dart-агента в CI
- **WHEN** CI запускается на pull request
- **THEN** джоб `e2e-cli-dart` на `ubuntu-latest` прогоняет e2e терминального клиента против Dart-агента, и его падение делает pull request красным

#### Scenario: Сайт в CI
- **WHEN** CI запускается на pull request, который меняет `site/**` или опубликованную документацию
- **THEN** джоб `site` на `ubuntu-latest` собирает и проверяет сайт, и его падение делает итоговый джоб `ci` и pull request красными
