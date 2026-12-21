Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — требование и сценарий дельты этого change или решение design.md.

Метки исполнителей:
- `[protocol]` — тесты `codelab_architecture_tests` для `.github/workflows/` и сами файлы `.github/` (как в `switch-default-agent-to-dart` и `align-cross-cutting-specs`: у CI нет отдельной зоны);
- `[desktop]` — раннер `tool/e2e/` и его тест, Melos-скрипт `test:e2e:app:windows`, обвязка и тесты `apps/codelab_desktop/integration_test/` (зона `desktop-engineer`: раннер существует только ради интеграционных тестов app);
- `[docs]` — `docs/architecture/**` и `openspec/**`, исполнитель `codelab-architect`; `AGENTS.md` — после одобрения пользователя; README и `doc/` app — `docs-writer`, это указано в задаче;
- `[agent]`, `[client]`, `[site]` — задач нет.

Что CI проверяет только на хосте GitHub (задачи 3.2, 3.3, 5.2): результат — ссылка на прогон Actions в отчёте исполнителя; утверждать «прошло» без прогона нельзя (`AGENTS.md` §21).

## 0. Условия старта

- [x] 0.1 `[docs]` Решения пользователя по Q1–Q7 (design.md, «Open Questions») внесены в design.md и, если меняют объём, в дельту и задачи.
- [ ] 0.2 `[docs]` Перед архивацией: если `align-cross-cutting-specs` уже заархивирован — взять из главной спеки его тексты «Непрерывная интеграция» и «Интеграционные тесты stdio» и внести в них две фразы этого change (design.md, «Context»); если нет — оставить напоминание исполнителю его архивации перенести эти фразы в его дельту. Реализацию это не блокирует.

## 1. Сторож для workflow (`[protocol]`, D7)

- [x] 1.1 `[protocol]` Тест (testing-quality «Непрерывная интеграция», сценарий «Джобов на macOS нет»): расширить «Джобов на macOS нет» в `ci_scope_test.dart` — для `ci.yml` прежняя проверка `ubuntu-latest`; для каждого `.github/workflows/*.yml` — нет `runs-on`, содержащего `macos`. Тест-ограничитель: на `develop` он зелёный сразу (macOS-джобов нет), поэтому красный путь показывается временной строкой `runs-on: macos-latest` во втором файле (тест падает и называет файл), строка удаляется. Имя теста не менять.
- [x] 1.2 `[protocol]` Тест (testing-quality «Приёмка приложения на Windows в CI», сценарий «Pull request в develop не запускает Windows-приёмку»): новый тест «Windows-приёмка не идёт на pull request в develop» в `ci_scope_test.dart` — строковый разбор `app-e2e-windows.yml`: в `on:` нет `push` и `schedule`; `pull_request`, если есть, только с `branches: [master]`; все `runs-on` — `windows-latest`; в шагах есть `test:e2e:app:windows`. Красный: файла нет. Реализация — задача 3.2.

## 2. Раннер по файлам (`[desktop]`, D3, D4)

- [x] 2.1 `[desktop]` Тест `packages/dart/codelab_architecture_tests/test/app_e2e_plan_test.dart` (сценарии «Упавший файл не останавливает прогон», «Файл без тестов — пропуск», «Dart scripted-агента на Windows», «Выбор файлов»): `fileOutcome` для `0`, `79`, `1`, `-1`; `runExitCode`; `e2eDartExecutable` для `windows: true/false`; `flutterTestArgs` содержит `<файл>`, `-d windows`, `--dart-define=CODELAB_E2E_DART=…dart.exe`; `appE2eFiles` сортирует, отбрасывает `flutter_test_config.dart` и `support/`, отвергает неизвестный файл ошибкой с его именем. Красный: файла `tool/e2e/app_e2e_plan.dart` нет.
- [x] 2.2 `[desktop]` Реализация `tool/e2e/app_e2e_plan.dart` — чистые функции без IO и пакетов, doc-комментарии по `AGENTS.md` §15 (почему по файлу — ссылка на D3 и эмпирику, почему `79` — пропуск).
- [x] 2.3 `[desktop]` Точка входа `tool/e2e/run_app_e2e.dart`: `--device`, список файлов, последовательный `Process.start('fvm', ['flutter', 'test', …], workingDirectory: 'apps/codelab_desktop', mode: ProcessStartMode.inheritStdio)`, `== <файл>` до каждого, итоговая таблица, запись в `GITHUB_STEP_SUMMARY`, если переменная задана, проверка наличия `dart` по вычисленному пути до первого запуска с подсказкой `fvm use --skip-pub-get --force`. Тест не нужен: логика — в 2.2; точка входа проверяется прогоном 2.5.
- [x] 2.4 `[desktop]` Melos-скрипт `test:e2e:app:windows` в корневом `pubspec.yaml` (D4). Тест «Полный прогон CI совпадает с check» зелёный без правок (префикс `test:e2e:app:`).
- [x] 2.5 `[desktop]` Локально на Windows: `fvm dart run tool/e2e/run_app_e2e.dart --device windows integration_test/agents_modes_settings_flow_test.dart` и `fvm dart run melos run test:e2e:app:windows`; в отчёте — таблица итогов. Проверки затронутого: `fvm dart format`, `fvm dart analyze` в `codelab_architecture_tests` и в `tool/e2e/` (`fvm dart analyze tool/e2e`), `fvm dart test` сторожа, `melos run guard`. Примечание при закрытии: полный `melos run test:e2e:app:windows` локально не запускался; итоги разбора по файлам — design.md, Q6/Q7; полный прогон — на хосте в задаче 3.2.

## 3. Workflow без события выпуска (`[protocol]`, D1, D2, D5, D6 шаг 1)

- [ ] 3.1 `[protocol]` `.github/actions/prepare/action.yml` (D5): `PATH` и путь кэша pub по `runner.os`; поведение на Linux не меняется. Проверка: зелёный `ci.yml` на pull request этой ветки (полный прогон из-за файла вне пакетов). (Реализовано; зелёный `ci.yml` на pull request ещё не получен — отметить после него.)
- [x] 3.2 `[protocol]` `.github/workflows/app-e2e-windows.yml` только с `workflow_dispatch` (D6 шаг 1): `permissions: contents: read`, `concurrency` (D2), `timeout-minutes: 120`, `runs-on: windows-latest`, шаги `checkout` → `prepare` → ссылка `.fvm/flutter_sdk` (`fvm use --skip-pub-get --force`, затем `git checkout -- .fvmrc .gitignore`) → `fvm flutter doctor -v` → `fvm dart run melos run test:e2e:app:windows`. Комментарии в файле — почему отдельный workflow и почему не на `develop` (D1, D2). Тесты 1.1 и 1.2 зелёные. Запуск `gh workflow run app-e2e-windows --ref feature/windows-e2e-ci` — только по просьбе пользователя; ссылка на прогон и таблица итогов — в отчёте (базовая линия, Q7).
- [ ] 3.3 `[desktop]` По первому прогону 3.2: сверить в журнале, что `_resizeWindow(e2eWindowSize)` получил метрики 1440×900 на экране хоста (design.md, «Risks»: экран `windows-latest` 1024×768). Если окно ужато — предложение правки обвязки `integration_test/` пользователю, `lib/` не меняется.

## 4. Разбор базовой линии (`[desktop]`, D6, Q5–Q7)

- [ ] 4.1 `[desktop]` Для каждого красного файла прогона 3.2 — причина в отчёте одной строкой: дефект обвязки или ожидания теста под Windows (пути, `cmd.exe`, `rawInputMarker: '/bin/bash'` в `e2e_agent.dart`, размер окна) или дефект приложения. Список разбора — в этом разделе как подзадачи 4.1.N, по одной на файл; `command_palette_flow_test` — первой (Q6).
- [ ] 4.2 `[desktop]` Дефект обвязки или теста: сначала воспроизведение (красный прогон файла на Windows), затем правка `integration_test/`, затем зелёный прогон этого файла на Windows и `fvm dart analyze` в `apps/codelab_desktop`; поведение на macOS не меняется (проверка — в `release/*`).
- [ ] 4.3 `[docs]` Дефект приложения: отдельная задача или OpenSpec change с воспроизведением в модульном или виджет-тесте; здесь — ссылка. Исключение конкретного теста только на Windows (`skip:` с причиной и issue) — только по решению пользователя Q5.

## 5. Включение на выпуске (`[protocol]`, D6 шаг 2)

- [x] 5.1 `[protocol]` Условие: два прогона `workflow_dispatch` подряд без `FAILED`. Добавить `pull_request: branches: [master]` в `app-e2e-windows.yml`; тест 1.2 зелёный (сценарий «Pull request в develop не запускает Windows-приёмку» в конечной форме).
- [ ] 5.2 `[protocol]` Проверка сценария «Выпуск запускает Windows-приёмку» — на первом pull request из `release/*` в `master` после merge (ссылка на прогон в этом пункте при закрытии). Обязательный статус в защите `master` — настройка пользователя (Q2), исполнитель её не меняет.

## 6. Документы (D8)

- [x] 6.1 `[docs]` `docs/architecture/testing.md`: термины (e2e app — macOS локально, Windows в CI), «Где в коде» (`test:e2e:app:windows`, `tool/e2e/`), §5, §32, §74 (инвариант относится к `ci.yml`; отдельный workflow; почему вне `ci`; «Джобов на macOS нет» читает все workflow), «TDD и итерации». Норму не пересказывать — ссылка на «Приёмка приложения на Windows в CI».
- [x] 6.2 `[docs]` `docs-writer`: `apps/codelab_desktop/doc/08-testing.md` (таблица уровней, раздел запуска с раннером и путём `dart.exe`, таблица проверок), `apps/codelab_desktop/doc/development.md`, `packages/dart/codelab_architecture_tests/README.md` (новый тест и `app_e2e_plan_test.dart`).
- [x] 6.3 `[desktop]` `apps/codelab_desktop/AGENTS.md` (строки о прогоне на устройстве только в `release/*`: 85, 132, 266) — добавить Windows-приёмку в CI ссылкой на §21; `.claude/agents/check-runner.md` — `test:e2e:app:windows` локально только на Windows и только по указанию оркестратора.
- [x] 6.4 `[docs]` `AGENTS.md` §21 по тексту D8 — только после явного одобрения пользователя.
- [x] 6.5 `[docs]` `openspec validate add-windows-e2e-ci --strict` зелёный (2026-12-03); перед архивацией — сверка 0.2 (не выполнена, см. 0.2).
