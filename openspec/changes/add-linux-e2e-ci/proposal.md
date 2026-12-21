## Why

**Итог аудита на 2026-12-21** (`develop`, `78155f8e`). Linux-приёмка реализована. После исправления показа окна три последовательных ручных прогона прошли по 24 файла без падений и пропущенных файлов. [PR #586](https://github.com/pese-git/codelab-app/pull/586) включил приёмку на pull request в `master`. Статус `app-e2e-linux` обязателен для слияния в `master`. Проверка запуска на настоящем pull request из `release/*` остаётся открытой (6.2). Подтверждения и пробелы в отчётах собраны в [отчёте об аудите](audit.md).

### Исходное состояние на 2026-12-06

Интеграционные тесты приложения `apps/codelab_desktop/integration_test/` (24 файла `*_test.dart`) идут настоящим приложением на Windows и macOS в GitHub CI — отдельными workflow `.github/workflows/app-e2e-windows.yml` и `.github/workflows/app-e2e-macos.yml` (changes `add-windows-e2e-ci` и `add-macos-e2e-ci`; пока только `workflow_dispatch`). На Linux настоящее приложение не проверяется ничем, хотя Linux — целевая платформа desktop: в `apps/codelab_desktop/linux/` есть раннер GTK, а скрипты `build:linux`, `build:linux:deb`, `build:linux:appimage` собирают выпуск (`apps/codelab_desktop/linux/README.md`).

**Исходные ограничения**

- нет workflow и Melos-скрипта для Linux-приёмки; раннер `tool/e2e/run_app_e2e.dart` уже принимает `--device linux` (`isValidE2eDevice`) и для не-Windows берёт `.fvm/flutter_sdk/bin/dart` (`e2eDartExecutable`), но его никто так не вызывает;
- в раннере `linux/runner/my_application.cc` нет канала `codelab/e2e_window`: `integration_test/flutter_test_config.dart` перед каждым тестом вызывает `setContentSize` и на Linux получит `MissingPluginException` — каждый тест упадёт в `setUp`. Канал есть только у macOS (`MainFlutterWindow.swift`) и Windows (`flutter_window.cpp`, коммит `521d5c8d`), оба — только в debug-сборке;
- у хоста `ubuntu-*` нет экрана: приложению GTK нужен X-сервер. Подтверждённый опыт Windows — экран хоста по умолчанию не подходит: окно ужималось до 1028×749, и 22 из 25 файлов падали на «the screen may be too small» (комментарий шага `Set display resolution` в `app-e2e-windows.yml`). Для macOS это пока ожидание: экран первого прогона сверяют задачи 3.2 и 3.3 `add-macos-e2e-ci`, они открыты. Значит, размер виртуального экрана задаётся явно, печатается в диагностике и сверяется с заданным;
- норма о приёмке на Linux не названа: спека `testing-quality` «Непрерывная интеграция» говорит только про Windows и macOS, а сторож `ci_scope_test.dart` отличает приёмку app от `ci.yml` по `runs-on` (`windows-latest`, `macos-*`). Linux-приёмка идёт на том же `ubuntu-latest`, что и `ci.yml`, поэтому признак «по `runs-on`» её не отделяет — нужен признак по содержимому workflow.

## What Changes

Ниже приведён план по этапам. В [решениях D2 и D8](design.md#decisions) учтены последующие изменения общей проверки сводки и настройки CI.

- **Отдельный workflow `.github/workflows/app-e2e-linux.yml`** на `ubuntu-latest` (D1, D2) по образцу Windows и macOS: один джоб, `permissions: contents: read`, `checkout` без сохранения токена (`persist-credentials: false`), своя группа `concurrency`, без секретов. После замеров лимит задания снижен со 120 до 47 минут (Q4, 5.5). Запуск — `workflow_dispatch`; после двух зелёных прогонов подряд — ещё pull request в `master` (D7). `workflow_dispatch` доступен, только когда файл workflow есть в ветке по умолчанию (`develop`), поэтому change идёт этапами (D7): этап 1 — pull request в `develop` с workflow, каналом окна, сторожем и скриптом; этап 2 — прогоны и разбор базовой линии после merge; этап 3 — включение на pull request в `master`. На pull request в `develop`, на push и по расписанию — НЕ запускается. В итоговый джоб `ci` из `ci.yml`, `check` и `fullJobs` не входит.
- **Виртуальный дисплей** (D3): отдельный шаг запускает `Xvfb` с явным экраном `-screen 0 1920x1080x24` в отдельной сессии (`setsid nohup`, журнал в `$RUNNER_TEMP/xvfb.log`, PID сохраняется), выставляет `DISPLAY` для следующих шагов и падает, если `xdpyinfo` показывает другой размер; шаг диагностики печатает размер экрана, рендерер GL (`glxinfo -B`) и версии инструментов; перед прогоном workflow сверяет сохранённый PID с первым полем вывода `pgrep -a -x Xvfb` и проверяет ответ сервера через `xdpyinfo`. Шаг `if: always()` печатает `xvfb.log` и проверяет, жив ли процесс. Оконный менеджер в workflow этапа 1 не ставится; `openbox` — только по журналу первого прогона этапа 2 (Q3, решение).
- **Системные пакеты** (D5): `apt-get install` списка из `apps/codelab_desktop/linux/README.md` (clang, cmake, ninja-build, pkg-config, libgtk-3-dev, liblzma-dev, libstdc++-12-dev) плюс `xvfb`, `x11-utils`, `mesa-utils`. Подпись не нужна.
- **Канал `codelab/e2e_window` в Linux-раннере** (D4): debug-сборка (`#ifndef NDEBUG`) отвечает на `setContentSize`, задавая области `FlView` логический размер 1440×900 — Linux-пара `MainFlutterWindow.swift` и `flutter_window.cpp`; неверные аргументы — ошибка `bad-args`. `lib/` не меняется; release-сборка канала не содержит — как у macOS и Windows, это решение D4, а не норма спеки.
- **Melos-скрипт `test:e2e:app:linux`** — все файлы против scripted-агента тем же раннером: `fvm dart run tool/e2e/run_app_e2e.dart --device linux` (D6). Раннер и его план не меняются.
- **Проверка журнала прогона** (D2): по хвосту журнала после `== Summary` шаг зелёный только при полной приёмке — сводка есть, нет строк `FAILED integration_test/` и `SKIPPED integration_test/`, есть хотя бы одна `PASSED integration_test/`; нулевой прогон и файлы, вернувшие `79` (в том числе 23 из 24), не дают ложного «зелёного». Согласованный пропуск — только отдельных тестов (`skip:`, задача 5.4). Код `melos` сохраняется до проверок. В задаче 4.2 [три диагностических запуска](audit.md) на отдельной ветке подтвердили отклонение ошибочных сводок при нулевом коде Melos. Постоянный workflow запускает полный набор тестов.
- **Сторож** (D8): новый тест «Linux-приёмка не идёт на pull request в develop» (события, `runs-on` с `ubuntu-`, вызов общего скрипта проверки сводки, явный размер экрана `-screen 0` и `xdpyinfo`, `permissions: contents: read`, нет `${{ secrets.`; после этапа 3 — обязательный `pull_request: branches: [master]`); новый тест «Приёмка app только в своих workflow» — `test:e2e:app:`, `run_app_e2e.dart`, Xvfb и прямой `flutter test` интеграционных тестов на устройстве (`integration_test/` вместе с `-d linux|macos|windows`) встречаются только в `app-e2e-*.yml` (тест читает и composite actions `.github/actions/**/action.yml`, чтобы вынос шага в action не обходил его); в `app_e2e_plan_test.dart` — случай `-d linux`.
- **Спека `testing-quality`.** Новое требование «Приёмка приложения на Linux в CI» и два блока MODIFIED на основе действующей спецификации. К «Непрерывной интеграции» и «Интеграционным тестам stdio» добавлена Linux-приёмка с сохранением ранее принятых сценариев (design.md, «Context»).
- **Документы и процесс** (D10). [PR #587](https://github.com/pese-git/codelab-app/pull/587) обновил §21 и инструкции Desktop. Пункты 0.1 и 0.3 закрыты 2026-12-21 по просьбе владельца. В [отчёте](audit.md#закрытие-пунктов-01-и-03) сохранены ограничения исторических данных.

## Не входит

- Прогон Linux-приёмки на pull request в `develop`, на push и ночью: норма §21 «GitHub CI НЕ ДОЛЖЕН содержать device-, simulator- или macOS-джобов тестов для pull request в `develop`» сохраняется и для Linux.
- Джоб Linux-приёмки в `ci.yml`, даже на том же `ubuntu-latest` (D1, альтернатива B).
- Режимы `dart` и `embedded` в CI (`test:e2e:app:dart-agent`, `test:e2e:app:embedded`), машинные отчёты для `parity` по прогону Linux (как Q4 `add-macos-e2e-ci`).
- Локальная приёмка на Linux в `release/*`: Linux, как Windows, проверяет только CI.
- Сборка и проверка выпускных пакетов Linux (`.deb`, `.AppImage`) в CI.
- Объединение приёмок трёх ОС в один workflow с матрицей (D1, альтернатива A).
- Исправление красных на Linux тестов как часть этого change: базовая линия и разбор — задачи этого change (D7); правки `apps/codelab_desktop/lib/` — отдельные changes.
- Изменение кода `apps/codelab_desktop/lib/`, ACP, permissions; правка `.github/actions/prepare/action.yml` (D9), `ci.yml`, `app-e2e-windows.yml`, `app-e2e-macos.yml`.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `testing-quality` — ADDED «Приёмка приложения на Linux в CI»; MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio».

## Impact

- **CI:** новый `.github/workflows/app-e2e-linux.yml`. `ci.yml`, `prepare`, Windows- и macOS-workflow не меняются. Новый файл вне пакетов даёт полный прогон `ci.yml` в pull request (`ci_scope.dart`) — ожидаемо.
- **Инструменты:** Melos-скрипт `test:e2e:app:linux` в корневом `pubspec.yaml`; `tool/e2e/` без изменений.
- **Приложение:** `apps/codelab_desktop/linux/runner/my_application.cc` — канал `codelab/e2e_window` только в debug (D4); устаревшие комментарии `integration_test/flutter_test_config.dart` (платформы канала, размер окна по умолчанию, кто ужимает окно). Код канала попадает в `develop` этапом 1 до первой сборки на Linux в CI (D7, «Risks»). `lib/` не меняется. `integration_test/` — только по итогам разбора базовой линии (D7).
- **Тесты:** `packages/dart/codelab_architecture_tests/test/ci_scope_test.dart` (два новых теста на общем разборе `WorkflowLines.read`), `app_e2e_plan_test.dart` (случай Linux). Правила `rules.dart` и allowlist-ы не меняются.
- **Граф пакетов** (`README.md`) не меняется: новых пакетов и зависимостей нет.
- **Документы:** `docs/architecture/testing.md`; `AGENTS.md` §21 (после одобрения); `apps/codelab_desktop/doc/08-testing.md`, `apps/codelab_desktop/doc/development.md`, `apps/codelab_desktop/AGENTS.md`, `packages/dart/codelab_architecture_tests/README.md`, `packages/dart/codelab_architecture_tests/doc/01-rules-and-extending.md`, `.claude/agents/check-runner.md`.
- **Порядок архивации.** `add-windows-e2e-ci`, `add-macos-e2e-ci` и `align-cross-cutting-specs` уже в архиве. Этот change синхронизируется до `harden-ci-and-add-release-pipeline` (design.md, «Context», задача 0.2).
