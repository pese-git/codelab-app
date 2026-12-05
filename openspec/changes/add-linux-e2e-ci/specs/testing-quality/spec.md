## ADDED Requirements

### Requirement: Приёмка приложения на Linux в CI
CodeLab SHALL запускать тесты `apps/codelab_desktop/integration_test/` на Linux против scripted-агента отдельным workflow `.github/workflows/app-e2e-linux.yml` на хосте `ubuntu-*` скриптом `test:e2e:app:linux` — раннером `tool/e2e/run_app_e2e.dart --device linux` («Раннер интеграционных тестов app по файлам»). Workflow SHALL запускаться по `workflow_dispatch` и на pull request в `master`; на push, по расписанию и на pull request в `develop` — НЕ SHALL. Его джобы НЕ SHALL входить в `ci.yml`, итоговый джоб `ci`, `check` и `fullJobs`. Приложение SHALL идти под виртуальным X-дисплеем Xvfb с размером экрана, заданным в workflow явно (`-screen 0 <ширина>x<высота>x<глубина>`), а шаг диагностики до прогона SHALL печатать размер этого экрана. Шаг прогона SHALL быть зелёным только при полной приёмке: в журнале шага есть строка `== Summary`, а сводка после неё содержит хотя бы одну строку `PASSED integration_test/` и ни одной строки `FAILED integration_test/` или `SKIPPED integration_test/`; иначе шаг SHALL быть красным с аннотацией `::error::`, даже если `melos` вернул `0`. Ненулевой код выхода `melos` SHALL делать шаг красным после этих проверок. Согласованный пропуск на Linux допустим только у отдельных тестов (`skip:` с причиной), файл без единого исполненного теста шаг не принимает. Debug-сборка Linux-раннера SHALL отвечать на `setContentSize` канала `codelab/e2e_window`, задавая области вида запрошенный логический размер. Секретов джоб НЕ SHALL получать.

#### Scenario: Pull request в develop не запускает Linux-приёмку
- **WHEN** тест сторожа читает `.github/workflows/app-e2e-linux.yml`
- **THEN** в блоке `on:` есть `workflow_dispatch` и `pull_request` только с `branches: [master]`, нет `push` и `schedule`, все `runs-on` начинаются с `ubuntu-`, а джоб вызывает `test:e2e:app:linux`, задаёт экран `-screen 0` печатает экран `xdpyinfo`, проверяет сводку журнала после `== Summary` на `^FAILED integration_test/`, `^SKIPPED integration_test/` и `^PASSED integration_test/`, задаёт `permissions:` с `contents: read` и не ссылается на `${{ secrets.` (`ci_scope_test.dart`, «Linux-приёмка не идёт на pull request в develop»)

#### Scenario: Выпуск запускает Linux-приёмку
- **WHEN** открыт pull request из `release/<version>` в `master`
- **THEN** запускается workflow `app-e2e-linux`, его падение даёт красный статус этого workflow, а итоговый джоб `ci` от него не зависит

#### Scenario: Linux-скрипт вне полной проверки
- **WHEN** тест сторожа сравнивает шаги `check` со скриптами `fullJobs`
- **THEN** ни в одном из них нет `test:e2e:app:linux` (`ci_scope_test.dart`, «Полный прогон CI совпадает с check»)

#### Scenario: Dart scripted-агента на Linux
- **WHEN** раннер строит аргументы `flutter test` для `--device linux`
- **THEN** аргументы содержат `-d linux` и `--dart-define=CODELAB_E2E_DART=` с путём, оканчивающимся на `.fvm/flutter_sdk/bin/dart` (`app_e2e_plan_test.dart`, задача 1.2)

#### Scenario: Окно e2e на Linux получает размер теста
- **WHEN** `flutter_test_config.dart` перед тестом вызывает `setContentSize` с 1440×900 в debug-сборке на Linux под Xvfb
- **THEN** логический размер вида становится 1440×900 в пределах 5 с, и тест не падает на «the screen may be too small» (прогон `app-e2e-linux` по `workflow_dispatch`, задача 4.3)

#### Scenario: Упавший файл делает шаг красным
- **WHEN** сводка раннера в журнале шага содержит `FAILED integration_test/fs_flow_test.dart`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::`

#### Scenario: Нулевой прогон делает шаг красным
- **WHEN** в журнале шага нет строки `== Summary` (раннер не дошёл до сводки) или сводка после неё не содержит ни одной строки `PASSED integration_test/`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::`

#### Scenario: Пропущенный файл делает шаг красным
- **WHEN** сводка после `== Summary` содержит 23 строки `SKIPPED integration_test/` (файлы вернули `79`) и одну `PASSED integration_test/`, а `melos run` вернул `0`
- **THEN** шаг прогона завершается с ошибкой и аннотацией `::error::` с числом пропущенных файлов

#### Scenario: Строки до сводки не влияют на итог
- **WHEN** вывод тестов до строки `== Summary` содержит строку, начинающуюся с `PASSED integration_test/`, а после маркера сводки нет
- **THEN** шаг прогона красный: проверяется только хвост журнала после `== Summary`

## MODIFIED Requirements

### Requirement: Интеграционные тесты stdio
CodeLab SHALL тестировать stdio-интеграцию с `codelab-agent` либо совместимым тестовым двойником, использующим ту же семантику запуска/профиля. E2E-тесты `apps/codelab_desktop/integration_test/` SHALL параметризоваться агентом через `--dart-define=CODELAB_E2E_AGENT=scripted|dart` (по умолчанию `scripted`) и помощник `integration_test/support/e2e_agent.dart`; в режиме `dart` агент — бинарь `CODELAB_E2E_AGENT_BIN` со сценарием `integration_test/llm_scripts/<режим>.json`. Тесты поведения именно scripted-агента SHALL иметь тег `scripted-only` и исключаться в режиме `dart`. Код `apps/codelab_desktop/lib` для этого НЕ SHALL меняться. Прогон `test:e2e:app:*` SHALL быть приёмкой выпуска: локально на macOS, в CI на macOS, Windows и Linux («Приёмка приложения на macOS в CI», «Приёмка приложения на Windows в CI», «Приёмка приложения на Linux в CI»); в feature-ветке — статический анализ.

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
CodeLab SHALL запускать CI (`.github/workflows/ci.yml`) на каждый pull request и на push в `master` и `develop`. Обязательные джобы `format`, `analyze`, `test`, `conformance`, `guard`, `web-compile` и `e2e-cli-dart` SHALL запускать соответствующие Melos-скрипты на FVM-закреплённом SDK; `e2e-cli-dart` — `test:e2e:cli:dart-agent`. Обязательный джоб `site` SHALL проверять сайт `site/` на Node из `site/.nvmrc` (project-site «Проверка сайта в CI»; design.md change `add-astro-site`, D13); итоговый джоб `ci` SHALL ждать его наравне с джобами матрицы. Python-агента в CI нет, и прогон против него в CI НЕ SHALL запускаться. Ночной запуск по расписанию SHALL прогонять те же джобы. Джобы `ci.yml` SHALL идти на `ubuntu-latest`, интеграционные тесты в нём — на Dart VM; macOS-джобы допустимы только в `app-e2e-macos.yml`; тесты app на Windows, macOS и Linux — вне `ci.yml`: прогон `test:e2e:app:*`, раннер `run_app_e2e.dart`, прямой `flutter test` интеграционных тестов app на устройстве (`-d linux`, `-d macos`, `-d windows`) и виртуальный дисплей Xvfb допустимы только в `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml` («Приёмка приложения на Windows в CI», «Приёмка приложения на macOS в CI», «Приёмка приложения на Linux в CI»). Шаблон pull request SHALL содержать чек-лист: OpenSpec change, тесты, сторонний код.

#### Scenario: Pull request с нарушением
- **WHEN** открыт pull request, в котором нарушен формат, анализ, тест, сторож или web-компиляция
- **THEN** соответствующий джоб CI красный

#### Scenario: Интеграционные тесты на Dart VM
- **WHEN** `ci.yml` запускается на pull request, push или по расписанию
- **THEN** интеграционные тесты чистых Dart-пакетов (реальные процессы и сокеты `codelab_acp_transports`) выполняются в джобе `test` на `ubuntu-latest`, а джобов на macOS в `ci.yml` нет

#### Scenario: macOS-джобы только в приёмке app
- **WHEN** тест сторожа читает `.github/workflows/ci.yml` и остальные файлы `.github/workflows/*.yml`
- **THEN** у каждого джоба `ci.yml` `runs-on` — `ubuntu-latest`, и ни в одном workflow, кроме `app-e2e-macos.yml`, нет `runs-on` с `macos` (`ci_scope_test.dart`, «macOS-джобы только в app-e2e-macos.yml»)

#### Scenario: Приёмка app только в своих workflow
- **WHEN** тест сторожа читает строки-не-комментарии всех `.github/workflows/*.yml`, кроме `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`
- **THEN** ни в одной нет `test:e2e:app:`, `run_app_e2e.dart`, `Xvfb`, `xvfb-run`, строки с `integration_test/` вместе с `-d linux`, `-d macos` или `-d windows` и строки по шаблону `flutter test .* -d ` (`ci_scope_test.dart`, «Приёмка app только в своих workflow»)

#### Scenario: Шаблон pull request
- **WHEN** автор открывает pull request на GitHub
- **THEN** описание заполнено чек-листом из `.github/pull_request_template.md` с пунктами об OpenSpec change, тестах и стороннем коде

#### Scenario: e2e CLI против Dart-агента в CI
- **WHEN** CI запускается на pull request
- **THEN** джоб `e2e-cli-dart` на `ubuntu-latest` прогоняет e2e терминального клиента против Dart-агента, и его падение делает pull request красным

#### Scenario: Сайт в CI
- **WHEN** CI запускается на pull request, который меняет `site/**` или опубликованную документацию
- **THEN** джоб `site` на `ubuntu-latest` собирает и проверяет сайт, и его падение делает итоговый джоб `ci` и pull request красными
