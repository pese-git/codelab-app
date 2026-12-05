## Why

Интеграционные тесты приложения `apps/codelab_desktop/integration_test/` (24 файла `*_test.dart`) идут настоящим приложением на Windows и macOS в GitHub CI — отдельными workflow `.github/workflows/app-e2e-windows.yml` и `.github/workflows/app-e2e-macos.yml` (changes `add-windows-e2e-ci` и `add-macos-e2e-ci`, шаг 1 D6: только `workflow_dispatch`). На Linux настоящее приложение не проверяется ничем, хотя Linux — целевая платформа desktop: в `apps/codelab_desktop/linux/` есть раннер GTK, а скрипты `build:linux`, `build:linux:deb`, `build:linux:appimage` собирают выпуск (`apps/codelab_desktop/linux/README.md`).

Что мешает сейчас:
- нет workflow и Melos-скрипта для Linux-приёмки; раннер `tool/e2e/run_app_e2e.dart` уже принимает `--device linux` (`isValidE2eDevice`) и для не-Windows берёт `.fvm/flutter_sdk/bin/dart` (`e2eDartExecutable`), но его никто так не вызывает;
- в раннере `linux/runner/my_application.cc` нет канала `codelab/e2e_window`: `integration_test/flutter_test_config.dart` перед каждым тестом вызывает `setContentSize` и на Linux получит `MissingPluginException` — каждый тест упадёт в `setUp`. Канал есть только у macOS (`MainFlutterWindow.swift`) и Windows (`flutter_window.cpp`, коммит `521d5c8d`), оба — только в debug-сборке;
- у хоста `ubuntu-*` нет экрана: приложению GTK нужен X-сервер. Опыт двух других ОС — экран по умолчанию не подходит: на Windows окно ужималось до 1028×749 и 22 из 25 файлов падали на «the screen may be too small», на macOS первый прогон упал целиком на экране 1024×768. Значит, размер виртуального экрана задаётся явно и печатается в диагностике;
- норма о приёмке на Linux не названа: спека `testing-quality` «Непрерывная интеграция» говорит только про Windows и macOS, а сторож `ci_scope_test.dart` отличает приёмку app от `ci.yml` по `runs-on` (`windows-latest`, `macos-*`). Linux-приёмка идёт на том же `ubuntu-latest`, что и `ci.yml`, поэтому признак «по `runs-on`» её не отделяет — нужен признак по содержимому workflow.

## What Changes

- **Отдельный workflow `.github/workflows/app-e2e-linux.yml`** на `ubuntu-latest` (D1, D2) по образцу Windows и macOS: один джоб, `permissions: contents: read`, своя группа `concurrency`, `timeout-minutes: 120`, без секретов. Запуск — `workflow_dispatch`; после двух зелёных прогонов подряд — ещё pull request в `master` (D7). На pull request в `develop`, на push и по расписанию — НЕ запускается. В итоговый джоб `ci` из `ci.yml`, `check` и `fullJobs` не входит.
- **Виртуальный дисплей** (D3): отдельный шаг запускает `Xvfb` с явным экраном `-screen 0 1920x1080x24` и выставляет `DISPLAY` для следующих шагов; шаг диагностики печатает размер экрана (`xdpyinfo`), рендерер GL (`glxinfo -B`) и версии инструментов. Оконный менеджер на шаге 1 не ставится; `openbox` — только по журналу первого прогона (Q3, решение).
- **Системные пакеты** (D5): `apt-get install` списка из `apps/codelab_desktop/linux/README.md` (clang, cmake, ninja-build, pkg-config, libgtk-3-dev, liblzma-dev, libstdc++-12-dev) плюс `xvfb`, `x11-utils`, `mesa-utils`. Подпись не нужна.
- **Канал `codelab/e2e_window` в Linux-раннере** (D4): debug-сборка (`#ifndef NDEBUG`) отвечает на `setContentSize`, задавая области `FlView` логический размер 1440×900 — Linux-пара `MainFlutterWindow.swift` и `flutter_window.cpp`. `lib/` не меняется, release-сборка канала не содержит.
- **Melos-скрипт `test:e2e:app:linux`** — все файлы против scripted-агента тем же раннером: `fvm dart run tool/e2e/run_app_e2e.dart --device linux` (D6). Раннер и его план не меняются.
- **Сторож** (D8): новый тест «Linux-приёмка не идёт на pull request в develop» (события, `runs-on` с `ubuntu-`, скрипт, проверка `^FAILED integration_test/`, явный размер экрана `-screen 0`); новый тест «Приёмка app только в своих workflow» — `test:e2e:app:`, `run_app_e2e.dart` и Xvfb встречаются только в `app-e2e-*.yml`; в `app_e2e_plan_test.dart` — случай `-d linux`.
- **Спека `testing-quality`**: ADDED «Приёмка приложения на Linux в CI»; MODIFIED «Непрерывная интеграция» и «Интеграционные тесты stdio» — в редакции `add-macos-e2e-ci` с точечной правкой.
- **Документы и процесс** (D10): `docs/architecture/testing.md`, правка `AGENTS.md` §21 (отдельная задача, только после одобрения пользователя), продуктовая документация app и сторожа — `docs-writer`.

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
- **Приложение:** `apps/codelab_desktop/linux/runner/my_application.cc` — канал `codelab/e2e_window` только в debug (D4); комментарий `integration_test/flutter_test_config.dart` о платформах канала. `lib/` не меняется. `integration_test/` — только по итогам разбора базовой линии (D7).
- **Тесты:** `packages/dart/codelab_architecture_tests/test/ci_scope_test.dart` (два новых теста на общем разборе `_readWorkflow`), `app_e2e_plan_test.dart` (случай Linux). Правила `rules.dart` и allowlist-ы не меняются.
- **Граф пакетов** (`README.md`) не меняется: новых пакетов и зависимостей нет.
- **Документы:** `docs/architecture/testing.md`; `AGENTS.md` §21 (после одобрения); `apps/codelab_desktop/doc/08-testing.md`, `apps/codelab_desktop/doc/development.md`, `apps/codelab_desktop/AGENTS.md`, `packages/dart/codelab_architecture_tests/README.md`, `.claude/agents/check-runner.md`.
- **Порядок архивации:** MODIFIED этого change взяты из дельты `add-macos-e2e-ci`, а она — из `add-windows-e2e-ci`; этот change архивируется последним из трёх (design.md, «Context», задача 0.2).
