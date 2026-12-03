## Why

Интеграционные тесты приложения `apps/codelab_desktop/integration_test/` (24 файла `*_test.dart`) сейчас идут только на macOS и только локально: скрипты `test:e2e:app:*` вызывают `flutter test … -d macos`, а прогон — ручная приёмка в `release/<version>` (`AGENTS.md` §21). Все джобы `.github/workflows/ci.yml` идут на `ubuntu-latest`, и это закреплено спекой `testing-quality` («Непрерывная интеграция», сценарий «Джобов на macOS нет») и тестом сторожа `ci_scope_test.dart`.

Из-за этого:
- настоящее приложение на Windows не проверяется ничем, хотя Windows — целевая платформа desktop (раннер `windows/runner/`, недавний канал `codelab/e2e_window` в `flutter_window.cpp` для e2e-размера окна);
- приёмка выпуска зависит от машины разработчика с macOS; на GitHub-хостах `windows-latest` есть рабочий стол, и Flutter-приложение Windows там запускается без устройства и симулятора;
- Windows-специфичные регрессии (пути `C:\…`, `cmd.exe`, `dart.exe`) находятся только вручную. Локальный прогон по файлам на Windows (`e2e_windows_per_file.log` в корне рабочей копии, 2026-12-03 11:10, после merge #563) показал красные файлы, а не один: `command_palette_flow_test`, `embedded_provider_settings_flow_test`, `fs_flow_test`, `mcp_settings_flow_test`, `multi_session_concurrency_flow_test`, `onboarding_flow_test`, `open_project_flow_test`; зелёные — `agents_modes_settings_flow_test`, `connection_profiles_flow_test`; `agents_pane_flow_test` пропущен целиком; на `permission_flow_test` журнал обрывается.

Эмпирика локального прогона (2026-12-03):
- `flutter test integration_test -d windows` на весь каталог запускает только первый файл, следующие падают «Unable to start the app on the device / log reader stopped»; запуск по одному файлу работает — как и на macOS (комментарий скрипта `test:e2e:app:dart-agent`);
- scripted-агенту нужен `--dart-define=CODELAB_E2E_DART=<путь к dart.exe>` из `.fvm/flutter_sdk/bin/cache/dart-sdk/bin/`;
- сборка — около 70 с на файл, то есть порядка часа на весь каталог.

## What Changes

- **Отдельный workflow `.github/workflows/app-e2e-windows.yml`** на `windows-latest` (D1, D2). Запускается вручную (`workflow_dispatch`) и — после зелёной базовой линии (D6) — на pull request в `master` (выпуск из `release/*` и hotfix). На pull request в `develop`, на push и ночью он НЕ запускается (ночь — не в этом change, решение Q1). В итоговый джоб `ci` из `ci.yml` он не входит, обязательный статус защиты `develop` не меняется.
- **Кроссплатформенный раннер `tool/e2e/run_app_e2e.dart`** (D3): прогон файлов `integration_test/` по одному на вызов `fvm flutter test <файл> -d <устройство>`, код 79 — пропуск файла, итог ненулевой, если упал хоть один файл, все файлы прогоняются всегда; на Windows путь к `dart.exe` FVM-закреплённого SDK. Логика выбора и итога — чистые функции в `tool/e2e/app_e2e_plan.dart`, тест — в `codelab_architecture_tests` (как `tool/ci/ci_scope.dart`). Нужен потому, что Melos на Windows выполняет `run:` через `cmd.exe` (`melos-8.3.0/lib/src/common/utils.dart`), и bash-циклы существующих скриптов там не работают.
- **Melos-скрипт `test:e2e:app:windows`** — все файлы против scripted-агента (D4). Один файл — тот же раннер с аргументом-файлом. Скрипт вне `check` и вне `fullJobs`.
- **Шаг `prepare` работает на Windows** (D5): кэш и `PATH` FVM по `runner.os` (на Windows pub cache — `%LOCALAPPDATA%\Pub\Cache`).
- **Сторож** (D7): тест «Джобов на macOS нет» читает все `.github/workflows/*.yml`; новый тест «Windows-приёмка не идёт на pull request в develop» проверяет события и `runs-on` нового workflow.
- **Спека `testing-quality`**: ADDED «Приёмка приложения на Windows в CI»; MODIFIED «Непрерывная интеграция» и «Интеграционные тесты stdio» — `ci.yml` по-прежнему без macOS и без `test:e2e:app:*`, Windows-приёмка названа отдельным workflow.
- **Документы и процесс** (D8): `docs/architecture/testing.md` (термины, «Где в коде», §5, §32, §74, TDD и итерации) и правка `AGENTS.md` §21 «Интеграционные тесты по типу ветки». Правка `AGENTS.md` — отдельная задача и требует одобрения пользователя.

## Не входит

- Прогон Windows-приёмки на pull request в `develop` и в суженном CI по затронутому: норма §21 «GitHub CI НЕ ДОЛЖЕН содержать device-джобов тестов для pull request в `develop`» сохраняется.
- Режимы `dart` и `embedded` на Windows (`test:e2e:app:dart-agent`, `test:e2e:app:embedded`): `build:agent` на Windows и отчёты `app/<режим>/` не проверялись (Q3). Первая итерация — scripted-агент.
- Машинные отчёты `CODELAB_TEST_REPORT_DIR` и джоб `parity` для Windows-прогона: матрица целей читает отчёты app с macOS (`testing.md` §74.1), её состав не меняется.
- Перевод macOS-скриптов `test:e2e:app:*` на новый раннер (Q4): изменить их без машины с macOS нельзя проверить в `feature/*`.
- Linux-приёмка приложения.
- Исправление каждого красного на Windows теста как часть этого change: причины не выяснены; базовая линия и разбор — задачи этого change (D6), а исправления, меняющие поведение `lib/`, — отдельные changes или implementation-only правки по результату разбора.
- Изменение кода `apps/codelab_desktop/lib/`, ACP, permissions.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `testing-quality` — ADDED «Приёмка приложения на Windows в CI»; MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio».

## Impact

- **CI:** новый `.github/workflows/app-e2e-windows.yml`; `.github/actions/prepare/action.yml` (пути FVM по ОС). `ci.yml` не меняется; изменение новых файлов вне пакетов даёт полный прогон `ci.yml` в pull request (`ci_scope.dart`, «a file outside the packages runs everything unscoped») — это ожидаемо.
- **Инструменты:** `tool/e2e/app_e2e_plan.dart`, `tool/e2e/run_app_e2e.dart` (только `dart:io`, без пакетов); Melos-скрипт `test:e2e:app:windows` в корневом `pubspec.yaml`.
- **Тесты:** `packages/dart/codelab_architecture_tests/test/ci_scope_test.dart` (расширение «Джобов на macOS нет»), новый `app_e2e_plan_test.dart`. Правила `rules.dart` и allowlist-ы не меняются: новых пакетов и зависимостей нет.
- **Приложение:** `apps/codelab_desktop/integration_test/` — только по итогам разбора базовой линии (D6), без изменения `lib/`.
- **Граф пакетов** (`README.md`) не меняется.
- **Документы:** `docs/architecture/testing.md`; `AGENTS.md` §21 (после одобрения); `apps/codelab_desktop/doc/08-testing.md`, `apps/codelab_desktop/AGENTS.md` (строки «на устройстве только в `release/*`»), `.claude/agents/check-runner.md` — `docs-writer` и владельцы зон по шагу 2а.
- **Порядок архивации:** `align-cross-cutting-specs` меняет те же требования «Непрерывная интеграция» и «Интеграционные тесты stdio». Тексты MODIFIED этого change — главная спека с правкой одной фразы; change, архивируемый вторым, переносит в свою дельту правку первого (design.md, «Context»).
