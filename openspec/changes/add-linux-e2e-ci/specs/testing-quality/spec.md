## ADDED Requirements

### Requirement: Приёмка приложения на Linux в CI
CodeLab SHALL запускать тесты `apps/codelab_desktop/integration_test/` на Linux против scripted-агента отдельным workflow `.github/workflows/app-e2e-linux.yml` скриптом `test:e2e:app:linux` по `workflow_dispatch` и на pull request в `master`; на push, по расписанию, на pull request в `develop` и в `ci.yml`, `ci`, `check`, `fullJobs` — НЕ SHALL. Шаг прогона SHALL быть зелёным только при полной приёмке: сводка после `== Summary` содержит `PASSED integration_test/`, но не `FAILED` и `SKIPPED`.

#### Scenario: Pull request в develop не запускает Linux-приёмку
- **WHEN** тест сторожа читает `.github/workflows/app-e2e-linux.yml`
- **THEN** в блоке `on:` есть `workflow_dispatch` и `pull_request` только с `branches: [master]`, нет `push` и `schedule`, все `runs-on` начинаются с `ubuntu-`, а джоб вызывает `test:e2e:app:linux`, задаёт экран `-screen 0`, печатает экран `xdpyinfo`, проверяет сводку журнала после `== Summary` на `^FAILED integration_test/`, `^SKIPPED integration_test/` и `^PASSED integration_test/`, задаёт `permissions:` с `contents: read` и не ссылается на `${{ secrets.` — секретов джоб не получает (`ci_scope_test.dart`, «Linux-приёмка не идёт на pull request в develop»)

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
CodeLab SHALL тестировать stdio-интеграцию с `codelab-agent` либо совместимым тестовым двойником, использующим ту же семантику запуска/профиля. E2E-тесты `apps/codelab_desktop/integration_test/` SHALL параметризоваться агентом (`scripted` или `dart`), а тесты поведения именно scripted-агента — иметь тег `scripted-only`; код `apps/codelab_desktop/lib` для этого НЕ SHALL меняться. Прогон `test:e2e:app:*` SHALL быть приёмкой выпуска; в feature-ветке — статический анализ.

#### Scenario: Референсный агент инициализируется
- **WHEN** тест stdio-интеграции запускает настроенную команду
- **THEN** CodeLab завершает `initialize` ACP

#### Scenario: Prompt turn стримит
- **WHEN** интеграционный тест отправляет `session/prompt`
- **THEN** CodeLab получает потоковые `session/update` и финальный ответ на prompt

#### Scenario: Агент e2e по умолчанию — scripted
- **WHEN** e2e-тест app запускается без `--dart-define=CODELAB_E2E_AGENT` или с `--dart-define=CODELAB_E2E_AGENT=scripted`
- **THEN** помощник `integration_test/support/e2e_agent.dart` запускает scripted-агента

#### Scenario: Режим Dart-агента в e2e
- **WHEN** e2e-прогон идёт с `--dart-define=CODELAB_E2E_AGENT=dart`
- **THEN** помощник `integration_test/support/e2e_agent.dart` запускает бинарь `CODELAB_E2E_AGENT_BIN` со сценарием `integration_test/llm_scripts/<режим>.json`, а тесты с тегом `scripted-only` исключаются

#### Scenario: Тест в режиме Dart-агента
- **WHEN** `permission_flow_test.dart` запускается с `CODELAB_E2E_AGENT=dart`
- **THEN** карточка одобрения показывает команду `echo hello` из аргументов вызова `exec` — она же заголовок вызова

#### Scenario: Тест только для scripted-агента
- **WHEN** e2e-прогон идёт с `--exclude-tags scripted-only`
- **THEN** тест `agent dying mid-turn` не запускается

#### Scenario: Где идёт приёмка выпуска
- **WHEN** выпуск проходит приёмку `test:e2e:app:*`
- **THEN** она идёт локально на macOS и в CI на macOS, Windows и Linux («Приёмка приложения на macOS в CI», «Приёмка приложения на Windows в CI», «Приёмка приложения на Linux в CI»), а в feature-ветке e2e-тесты app только проходят статический анализ

### Requirement: Непрерывная интеграция
CodeLab SHALL запускать CI (`.github/workflows/ci.yml`) на каждый pull request, на push в `master` и `develop` и ночью по расписанию с теми же обязательными джобами `format`, `analyze`, `test`, `conformance`, `guard`, `web-compile`, `e2e-cli-dart` и `site`. Джобы `ci.yml` SHALL идти на `ubuntu-latest`, интеграционные тесты в нём — на Dart VM; тесты app на устройстве SHALL идти только в `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`.

#### Scenario: Pull request с нарушением
- **WHEN** открыт pull request, в котором нарушен формат, анализ, тест, сторож или web-компиляция
- **THEN** соответствующий джоб CI красный

#### Scenario: Обязательные джобы на Melos-скриптах
- **WHEN** CI запускает обязательные джобы `format`, `analyze`, `test`, `conformance`, `guard`, `web-compile` и `e2e-cli-dart`
- **THEN** каждый из них вызывает соответствующий Melos-скрипт на FVM-закреплённом SDK, а `e2e-cli-dart` — `test:e2e:cli:dart-agent`

#### Scenario: Ночной запуск
- **WHEN** `ci.yml` запускается по расписанию
- **THEN** прогоняются те же обязательные джобы, что на pull request

#### Scenario: Python-агента в CI нет
- **WHEN** CI запускается на pull request, push или по расписанию
- **THEN** ни один джоб не запускает прогон против Python-агента

#### Scenario: Интеграционные тесты на Dart VM
- **WHEN** `ci.yml` запускается на pull request, push или по расписанию
- **THEN** интеграционные тесты чистых Dart-пакетов (реальные процессы и сокеты `codelab_acp_transports`) выполняются в джобе `test` на `ubuntu-latest`, а джобов на macOS в `ci.yml` нет

#### Scenario: macOS-джобы только в приёмке app
- **WHEN** тест сторожа читает `.github/workflows/ci.yml` и остальные файлы `.github/workflows/*.yml`
- **THEN** у каждого джоба `ci.yml` `runs-on` — `ubuntu-latest`, и ни в одном workflow, кроме `app-e2e-macos.yml`, нет `runs-on` с `macos` (`ci_scope_test.dart`, «macOS-джобы только в app-e2e-macos.yml»)

#### Scenario: Приёмка app только в своих workflow
- **WHEN** тест сторожа читает строки-не-комментарии всех `.github/workflows/*.yml`, кроме `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`, и всех composite actions `.github/actions/**/action.yml`
- **THEN** ни в одной нет `test:e2e:app:`, `run_app_e2e.dart`, `Xvfb`, `xvfb-run`, строки с `integration_test/` вместе с `-d linux`, `-d macos` или `-d windows` и строки по шаблону `flutter test .* -d ` — тесты app на Windows, macOS и Linux и виртуальный дисплей идут вне `ci.yml` (`ci_scope_test.dart`, «Приёмка app только в своих workflow»)

#### Scenario: Шаблон pull request
- **WHEN** автор открывает pull request на GitHub
- **THEN** описание заполнено чек-листом из `.github/pull_request_template.md` с пунктами об OpenSpec change, тестах и стороннем коде

#### Scenario: e2e CLI против Dart-агента в CI
- **WHEN** CI запускается на pull request
- **THEN** джоб `e2e-cli-dart` на `ubuntu-latest` прогоняет e2e терминального клиента против Dart-агента, и его падение делает pull request красным

#### Scenario: Сайт в CI
- **WHEN** CI запускается на pull request, который меняет `site/**` или опубликованную документацию
- **THEN** джоб `site` на `ubuntu-latest` собирает и проверяет сайт, и его падение делает итоговый джоб `ci` и pull request красными

#### Scenario: Сайт на Node из site/.nvmrc
- **WHEN** джоб `site` проверяет `site/`
- **THEN** он идёт на Node из `site/.nvmrc` (project-site «Проверка сайта в CI»; design.md change `add-astro-site`, D13), а итоговый джоб `ci` ждёт его наравне с джобами матрицы
