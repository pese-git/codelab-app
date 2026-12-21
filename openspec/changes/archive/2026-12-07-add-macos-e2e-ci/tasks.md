Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — требование и сценарий дельты этого change или решение design.md.

Метки исполнителей:
- `[ci]` — тесты `codelab_architecture_tests` для `.github/workflows/` и файлы `.github/`. **Зоны в таблице `CLAUDE.md` нет — исполнителя определяет оркестратор** и показывает пользователю до старта (прецедент `add-windows-e2e-ci`: `acp-protocol-engineer`);
- `[desktop]` — Melos-скрипт `test:e2e:app:macos`, `app_e2e_plan_test.dart`, обвязка `apps/codelab_desktop/integration_test/`, `apps/codelab_desktop/AGENTS.md` (зона `desktop-engineer`; раннер `tool/e2e/` существует ради интеграционных тестов app);
- `[docs]` — `docs/architecture/**` и `openspec/**`, исполнитель `codelab-architect`; `AGENTS.md` — после одобрения пользователя; README и `doc/` — `docs-writer`, это указано в задаче;
- `[protocol]`, `[agent]`, `[client]`, `[site]` — задач нет.

Что проверяется только на хосте GitHub (задачи 3.2, 3.3, 5.2): результат — ссылка на прогон Actions в отчёте исполнителя; утверждать «прошло» без прогона нельзя (`AGENTS.md` §21). Запуск `gh workflow run` — только по просьбе пользователя.

## 0. Условия старта

- [x] 0.1 `[docs]` Решения пользователя по Q1–Q7 (design.md, «Open Questions») внесены в design.md и, если меняют объём, в дельту и задачи.
- [ ] 0.2 `[docs]` Перед архивацией: `add-windows-e2e-ci` заархивирован раньше этого change (design.md, «Context»). Если между ними заархивирован `align-cross-cutting-specs`, взять из главной спеки тексты «Непрерывная интеграция» и «Интеграционные тесты stdio» и внести в них правки этой дельты. Реализацию это не блокирует.

## 1. Сторож (`[ci]`, `[desktop]`, D7)

- [x] 1.1 `[ci]` Тест (testing-quality «Непрерывная интеграция», сценарий «macOS-джобы только в приёмке app»): переименовать «Джобов на macOS нет» в «macOS-джобы только в app-e2e-macos.yml»; проверки `ci.yml` прежние; цикл по `.github/workflows/*.yml` пропускает `app-e2e-macos.yml`. Тест-ограничитель: на ветке он зелёный сразу; красный путь показывается временной строкой `runs-on: macos-latest` в `app-e2e-windows.yml` (тест падает и называет файл), строка удаляется. Обновить комментарий над тестом (ссылка на D7 этого change).
- [x] 1.2 `[ci]` Рефакторинг без изменения поведения: разбор `on:` и `runs-on` из теста «Windows-приёмка не идёт на pull request в develop» вынести в закрытую функцию файла теста, которую вызывает Windows-тест. Тест зелёный до и после; имя и утверждения не меняются (D7).
- [x] 1.3 `[desktop]` Тест `app_e2e_plan_test.dart` (сценарий «Dart scripted-агента на macOS»): `flutterTestArgs('integration_test/fs_flow_test.dart', 'macos', e2eDartExecutable('/repo', windows: false))` содержит `-d macos` и `--dart-define=CODELAB_E2E_DART=` с путём на `.fvm/flutter_sdk/bin/dart`. Характеризационный: зелёный сразу, код раннера не меняется (D7).
- [x] 1.4 `[ci]` Тест (testing-quality «Приёмка приложения на macOS в CI», сценарий «Pull request в develop не запускает macOS-приёмку»): новый тест «macOS-приёмка не идёт на pull request в develop» на функции из 1.2 — `app-e2e-macos.yml` существует; в `on:` есть `workflow_dispatch`, нет `push` и `schedule`, других событий, кроме `pull_request`, нет; `pull_request`, если есть, — только `branches: [master]`; все `runs-on` начинаются с `macos-`; есть `test:e2e:app:macos` и `^FAILED integration_test/`. Красный: файла нет. Реализация — 2.1 и 3.1.

## 2. Скрипт (`[desktop]`, D3)

- [x] 2.1 `[desktop]` Melos-скрипт `test:e2e:app:macos` в корневом `pubspec.yaml` по тексту D3, комментарий — почему раннер, а не bash-цикл. Тест «Полный прогон CI совпадает с check» зелёный без правок (сценарий «macOS-скрипт вне полной проверки»). Проверки: `fvm dart run melos run guard`, `fvm dart analyze` в `codelab_architecture_tests`. Локальный прогон скрипта на macOS — только по просьбе пользователя (`AGENTS.md` §21: прогон на устройстве в `feature/*` не выполняется).

## 3. Workflow без события выпуска (`[ci]`, D1, D2, D4, D5, D6 шаг 1)

- [x] 3.1 `[ci]` `.github/workflows/app-e2e-macos.yml` только с `workflow_dispatch`: `permissions: contents: read`, `concurrency` (D2), `timeout-minutes: 120`, `runs-on: macos-latest` (Q3); шаги `checkout` → `prepare` → ссылка `.fvm/flutter_sdk` (`fvm use --skip-pub-get --force`, `git checkout -- .fvmrc .gitignore`) → диагностика (`sw_vers`, `xcodebuild -version`, `system_profiler SPDisplaysDataType`, D5) → `fvm flutter doctor -v` → прогон `fvm dart run melos run test:e2e:app:macos 2>&1 | tee "$RUNNER_TEMP/app-e2e.log"` с `env` `FLUTTER_XCODE_*` (D4) и проверкой `^FAILED integration_test/` (D2). Комментарии в файле — почему отдельный workflow, почему не на `develop`, почему ad-hoc подпись (D1, D2, D4). Тесты 1.1 и 1.4 зелёные; `melos run guard`.
- [ ] 3.2 `[ci]` По просьбе пользователя — `gh workflow run app-e2e-macos --ref feature/add-macos-e2e-ci`; в отчёте ссылка на прогон, таблица итогов из Step Summary, длительность, версии из диагностики (базовая линия, D6). Отдельно — подтвердить сценарий «Упавший файл делает шаг красным» по первому прогону с падением или временным красным файлом на ветке, который затем удаляется.
- [ ] 3.3 `[desktop]` По первому прогону 3.2 (выполнен 2026-12-05: подпись и сборка прошли; экран 1024×768, все файлы упали на «too small»; в workflow добавлен шаг смены разрешения на 1920×1080 через `displayplacer`, нужен повторный прогон): (а) сборка прошла подпись (D4); если нет — причина из журнала и предложение пользователю, `project.pbxproj` не менять; (б) экран хоста и метрики окна 1440×900, падения «too small»/«overflowed» (D5); если окно ужато — варианты Q7 пользователю, `lib/` не меняется.

## 4. Разбор базовой линии (`[desktop]`, `[ci]`, D6)

- [ ] 4.1 `[desktop]` Для каждого красного файла прогона 3.2 — причина одной строкой: окружение CI (подпись, экран, TCC, время старта), обвязка или ожидание теста, дефект приложения. Список — подзадачи 4.1.N, по одной на файл.
- [ ] 4.2 `[desktop]` Дефект обвязки или теста: воспроизведение — красный файл в прогоне `workflow_dispatch` (3.2 или повторном; прогон одного файла в workflow не вводится), затем правка `integration_test/`, затем зелёный прогон workflow и `fvm flutter analyze` в `apps/codelab_desktop`; поведение на Windows не меняется (проверка — `app-e2e-windows` по `workflow_dispatch` по просьбе пользователя).
- [ ] 4.3 `[ci]` Дефект окружения CI: правка `app-e2e-macos.yml` (или `prepare` по `runner.os`, D8, с зелёным `ci.yml` на pull request); тесты 1.1 и 1.4 зелёные.
- [ ] 4.4 `[docs]` Дефект приложения: отдельная задача или OpenSpec change с воспроизведением в модульном или виджет-тесте; здесь — ссылка. Пропуск теста только в CI (`skip:` с причиной и issue) — только по решению пользователя.
- [ ] 4.5 `[ci]` После двух зелёных прогонов — сузить `timeout-minutes` до «длительность × 2» (Q6, решение).

## 5. Включение на выпуске (`[ci]`, D6 шаг 2)

- [x] 5.1 `[ci]` (выполнен 2026-12-05: прогоны https://github.com/pese-git/codelab-app/actions/runs/47545941895 и https://github.com/pese-git/codelab-app/actions/runs/47556314161 зелёные; сторож дополнен проверками `permissions: contents: read` и отсутствия `secrets.`) Условие: два прогона `workflow_dispatch` подряд без `FAILED`. Добавить `pull_request: branches: [master]` в `app-e2e-macos.yml`; тест 1.4 зелёный (сценарий «Pull request в develop не запускает macOS-приёмку» в конечной форме).
- [ ] 5.2 `[ci]` Проверка сценария «Выпуск запускает macOS-приёмку» — на первом pull request из `release/*` в `master` после merge (ссылка на прогон при закрытии). Обязательный статус в защите `master` — настройка пользователя (Q2), исполнитель её не меняет.

## 6. Документы (D9)

- [x] 6.1 `[docs]` `docs/architecture/testing.md`: термины, «Где в коде» (`test:e2e:app:macos`, `app-e2e-macos.yml`), §5, §32, §74 (новое имя теста сторожа, новое требование, абзац об отдельных workflow приёмки), «TDD и итерации». Норму не пересказывать — ссылка на «Приёмка приложения на macOS в CI».
- [x] 6.2 `[docs]` `docs-writer`: `apps/codelab_desktop/doc/08-testing.md` (таблица уровней, раздел про прогон на устройстве, новый раздел «macOS-приёмка в CI»: скрипт, один файл раннером, подпись `FLUTTER_XCODE_*`, экран; таблица проверок), `apps/codelab_desktop/doc/development.md`, `packages/dart/codelab_architecture_tests/README.md` (новое имя теста, новый тест, случай macOS в `app_e2e_plan_test.dart`).
- [x] 6.3 `[desktop]` `apps/codelab_desktop/AGENTS.md` (стр. 85, 132, 266) — macOS-приёмка в CI рядом с Windows ссылкой на §21; `.claude/agents/check-runner.md` — `test:e2e:app:macos` локально только в `release/*` и только по указанию оркестратора.
- [x] 6.4 `[docs]` (выполнен 2026-12-06 по одобрению пользователя) `AGENTS.md` §21 по тексту D9 — только после явного одобрения пользователя.
- [ ] 6.5 `[docs]` `openspec validate add-macos-e2e-ci --strict` зелёный; перед архивацией — сверка 0.2.
