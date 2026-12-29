## Why

Интеграционные тесты приложения `apps/codelab_desktop/integration_test/` (24 файла `*_test.dart`) на macOS идут только на машине разработчика и только как ручная приёмка в `release/<version>` (`AGENTS.md` §21). На Windows те же файлы уже идут в GitHub CI отдельным workflow `.github/workflows/app-e2e-windows.yml` (change `add-windows-e2e-ci`, шаг 1 D6: только `workflow_dispatch`; прогоны 2026-12-04 и 2026-12-05 — 21–32 минуты, последние два зелёные).

Для macOS этого нет, и это закреплено нормами:
- спека `testing-quality` «Непрерывная интеграция» в редакции `add-windows-e2e-ci`: «macOS-джобов нет ни в одном workflow», сценарий «Джобов на macOS нет»; тест сторожа `ci_scope_test.dart` «Джобов на macOS нет» читает все `.github/workflows/*.yml` и запрещает `runs-on` с `macos`;
- `AGENTS.md` §21 «Интеграционные тесты по типу ветки»: «GitHub CI НЕ ДОЛЖЕН содержать device-, simulator- или macOS-джобов тестов для pull request в `develop`»; приёмка на macOS — локально `test:e2e:app:*`.

Из-за этого:
- приёмка выпуска на основной платформе разработки зависит от того, прогнал ли кто-то скрипты локально, и её результат не виден в pull request выпуска;
- нет ни одного скрипта, который прогоняет на macOS все файлы против scripted-агента: именованные `test:e2e:app:<имя>` покрывают 16 файлов из 24, а `test:e2e:app:dart-agent` и `test:e2e:app:embedded` идут с `--exclude-tags scripted-only` и в других режимах агента. Восемь файлов — `agents_modes_settings`, `agents_pane`, `connection_profiles`, `embedded_provider_settings`, `mcp_settings`, `session_list_load`, `settings_navigation`, `skills_settings` — в scripted-режиме на macOS не запускает никакой скрипт;
- раннер `tool/e2e/run_app_e2e.dart` уже принимает `--device macos` и для не-Windows берёт `.fvm/flutter_sdk/bin/dart` (`tool/e2e/app_e2e_plan.dart`, `e2eDartExecutable`), но на macOS его никто не вызывает.

Что известно заранее и проверяется первым прогоном (базовая линия, D6):
- подпись: цель `Runner` в `macos/Runner.xcodeproj` — `CODE_SIGN_STYLE = Manual`, команда `ZZ786DRM9C` и профиль `CodeLab Mac AppStore` для `sdk=macosx*` во всех конфигурациях, включая `Debug`; как Xcode разрешит это на машине без профиля, «не проверялось» (`apps/codelab_desktop/doc/operations.md`). На хосте GitHub профиля нет;
- размер окна: `integration_test/flutter_test_config.dart` задаёт окну 1440×900 через канал `codelab/e2e_window` (`MainFlutterWindow.swift`, только debug); экран хоста `macos-*` неизвестен — на Windows для этого понадобилась смена режима дисплея;
- каталог одной командой на macOS не идёт («Failed to foreground app; open returned 1», комментарий скрипта `test:e2e:app:dart-agent`), по файлу — идёт; раннер это уже учитывает.

## What Changes

- **Отдельный workflow `.github/workflows/app-e2e-macos.yml`** на `macos-latest` (D1, D2) по образцу Windows: один джоб, `permissions: contents: read`, своя группа `concurrency`, `timeout-minutes: 120`. Запуск — `workflow_dispatch`; после двух зелёных прогонов подряд — ещё pull request в `master` (D6). На pull request в `develop`, на push и по расписанию — НЕ запускается. В итоговый джоб `ci` из `ci.yml`, `check` и `fullJobs` не входит.
- **Melos-скрипт `test:e2e:app:macos`** — все файлы против scripted-агента тем же раннером: `fvm dart run tool/e2e/run_app_e2e.dart --device macos` (D3). Раннер и его план не меняются. Именованные macOS-скрипты и bash-циклы `dart-agent`/`embedded` не меняются.
- **Подпись debug-сборки в CI** — ad-hoc через переменные окружения `FLUTTER_XCODE_*` шага workflow, без правки проекта Xcode (D4).
- **Диагностика экрана** — шаг печатает разрешение дисплея хоста до прогона; смена режима дисплея не вводится заранее, решение — по базовой линии (D5).
- **Сторож** (D7): тест «Джобов на macOS нет» становится «macOS-джобы только в app-e2e-macos.yml» — `ci.yml` по-прежнему весь на `ubuntu-latest`, `runs-on` с `macos` допустим только в `app-e2e-macos.yml`; новый тест «macOS-приёмка не идёт на pull request в develop» — события, `runs-on` и скрипт нового workflow; в `app_e2e_plan_test.dart` — случай `-d macos` с `bin/dart`.
- **Спека `testing-quality`**: ADDED «Приёмка приложения на macOS в CI»; MODIFIED «Непрерывная интеграция» и «Интеграционные тесты stdio» — в редакции `add-windows-e2e-ci` с точечной правкой фраз о macOS.
- **Документы и процесс** (D9): `docs/architecture/testing.md`, правка `AGENTS.md` §21 «Интеграционные тесты по типу ветки» (отдельная задача, после одобрения пользователя), продуктовая документация app и сторожа — `docs-writer`.

## Не входит

- Прогон macOS-приёмки на pull request в `develop`, на push и ночью: норма §21 «GitHub CI НЕ ДОЛЖЕН содержать device-, simulator- или macOS-джобов тестов для pull request в `develop`» сохраняется.
- Режимы `dart` и `embedded` в CI (`test:e2e:app:dart-agent`, `test:e2e:app:embedded`), машинные отчёты `CODELAB_TEST_REPORT_DIR` и джоб `parity` по CI-прогону macOS: матрица целей по-прежнему читает локальные отчёты app (`testing.md` §74.1) — Q4.
- Замена локальной приёмки на macOS в `release/*` прогоном CI (Q5): по решению пользователя локальный прогон остаётся обязательным до двух выпусков с зелёной macOS-приёмкой в CI.
- Перевод именованных macOS-скриптов и bash-циклов на раннер (Q4 `add-windows-e2e-ci` остаётся в силе).
- Правка подписи в `macos/Runner.xcodeproj`, сертификаты и секреты в CI, нотаризация, App Sandbox (отложены до 1.0).
- Объединение Windows- и macOS-приёмки в один workflow с матрицей (D1, альтернатива).
- Исправление красных на macOS тестов как часть этого change: базовая линия и разбор — задачи этого change (D6); правки, меняющие `apps/codelab_desktop/lib/`, — отдельные changes.
- Изменение кода `apps/codelab_desktop/lib/`, ACP, permissions.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `testing-quality` — ADDED «Приёмка приложения на macOS в CI»; MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio».

## Impact

- **CI:** новый `.github/workflows/app-e2e-macos.yml`. `ci.yml`, `.github/actions/prepare/action.yml` и `app-e2e-windows.yml` не меняются (D8: ветка `prepare` для не-Windows уже подходит macOS; проверяется первым прогоном). Новый файл вне пакетов даёт полный прогон `ci.yml` в pull request (`ci_scope.dart`) — ожидаемо.
- **Инструменты:** Melos-скрипт `test:e2e:app:macos` в корневом `pubspec.yaml`; `tool/e2e/` без изменений.
- **Тесты:** `packages/dart/codelab_architecture_tests/test/ci_scope_test.dart` (переименование и сужение «Джобов на macOS нет», новый тест macOS-workflow, общий помощник разбора с Windows-тестом), `app_e2e_plan_test.dart` (случай macOS). Правила `rules.dart` и allowlist-ы не меняются.
- **Приложение:** `apps/codelab_desktop/integration_test/` — только по итогам разбора базовой линии (D6); `lib/` и `macos/` не меняются.
- **Граф пакетов** (`README.md`) не меняется: новых пакетов и зависимостей нет.
- **Документы:** `docs/architecture/testing.md`; `AGENTS.md` §21 (после одобрения); `apps/codelab_desktop/doc/08-testing.md`, `apps/codelab_desktop/doc/development.md`, `packages/dart/codelab_architecture_tests/README.md`, `apps/codelab_desktop/AGENTS.md`, `.claude/agents/check-runner.md`.
- **Порядок архивации:** MODIFIED этого change взяты из дельты `add-windows-e2e-ci`, поэтому он архивируется после него; если между ними архивируется `align-cross-cutting-specs`, его правки переносятся в эту дельту (design.md, «Context», задача 0.2).
