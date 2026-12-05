Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — требование и сценарий дельты этого change или решение design.md.

Метки исполнителей:
- `[ci]` — тесты `codelab_architecture_tests` для `.github/workflows/` и файлы `.github/`. **Зоны в таблице `CLAUDE.md` нет — исполнителя определяет оркестратор** и показывает пользователю до старта (прецедент `add-windows-e2e-ci` и `add-macos-e2e-ci`: `acp-protocol-engineer`);
- `[desktop]` — Melos-скрипт `test:e2e:app:linux`, `app_e2e_plan_test.dart`, раннер `apps/codelab_desktop/linux/runner/`, обвязка `apps/codelab_desktop/integration_test/`, `apps/codelab_desktop/AGENTS.md` (зона `desktop-engineer`; раннер `tool/e2e/` существует ради интеграционных тестов app);
- `[docs]` — `docs/architecture/**` и `openspec/**`, исполнитель `codelab-architect`; `AGENTS.md` — после одобрения пользователя; README и `doc/` — `docs-writer`, это указано в задаче;
- `[protocol]`, `[agent]`, `[client]`, `[site]` — задач нет.

Что проверяется только на хосте GitHub (задачи 3.1 — сборка канала, 4.2, 4.3, 6.2): результат — ссылка на прогон Actions в отчёте исполнителя; утверждать «прошло» без прогона нельзя (`AGENTS.md` §21). Linux-раннер нельзя собрать на машине разработчика с macOS. Запуск `gh workflow run` — только по просьбе пользователя.

## 0. Условия старта

- [ ] 0.1 `[docs]` Решения пользователя по Q1–Q8 (design.md, «Open Questions») внесены в design.md и, если меняют объём, в дельту и задачи.
- [ ] 0.2 `[docs]` Перед архивацией: `add-windows-e2e-ci` и `add-macos-e2e-ci` заархивированы раньше этого change, в этом порядке (design.md, «Context»). Если между ними заархивирован `align-cross-cutting-specs`, взять из главной спеки тексты «Непрерывная интеграция» и «Интеграционные тесты stdio» и внести в них правки этой дельты. Реализацию это не блокирует.

## 1. Сторож (`[ci]`, `[desktop]`, D8)

- [ ] 1.1 `[ci]` Тест (testing-quality «Непрерывная интеграция», сценарий «Приёмка app только в своих workflow»): новый тест «Приёмка app только в своих workflow» — в строках-не-комментариях всех `.github/workflows/*.yml`, кроме `app-e2e-windows.yml`, `app-e2e-macos.yml`, `app-e2e-linux.yml`, нет `test:e2e:app:`, `run_app_e2e.dart`, `Xvfb`, `xvfb-run`; сообщение называет файл и строку. Тест-ограничитель: на ветке зелёный сразу; красный путь показывается временной строкой `run: fvm dart run melos run test:e2e:app:linux` в `ci.yml` (тест падает и называет файл), строка удаляется. Комментарий над тестом — почему признак по содержимому, а не по `runs-on` (D8).
- [ ] 1.2 `[desktop]` Тест `app_e2e_plan_test.dart` (сценарий «Dart scripted-агента на Linux»): `flutterTestArgs('integration_test/fs_flow_test.dart', 'linux', e2eDartExecutable('/repo', windows: false))` содержит `-d linux` и `--dart-define=CODELAB_E2E_DART=` с путём на `.fvm/flutter_sdk/bin/dart`. Характеризационный: зелёный сразу, код раннера не меняется (D8).
- [ ] 1.3 `[ci]` Тест (testing-quality «Приёмка приложения на Linux в CI», сценарий «Pull request в develop не запускает Linux-приёмку»): новый тест «Linux-приёмка не идёт на pull request в develop» на `_readWorkflow` — `app-e2e-linux.yml` существует; в `on:` есть `workflow_dispatch`, нет `push` и `schedule`, других событий, кроме `pull_request`, нет; `pull_request`, если есть, — только `branches: [master]`; все `runs-on` начинаются с `ubuntu-`; в строках-не-комментариях есть `test:e2e:app:linux`, `-screen 0 ` и `^FAILED integration_test/`. Красный: файла нет. Реализация — 2.1 и 4.1.

## 2. Скрипт (`[desktop]`, D6)

- [ ] 2.1 `[desktop]` Melos-скрипт `test:e2e:app:linux` в корневом `pubspec.yaml` по тексту D6, комментарий — почему раннер, а не bash-цикл. Тест «Полный прогон CI совпадает с check» зелёный без правок (сценарий «Linux-скрипт вне полной проверки»). Проверки: `fvm dart run melos run guard`, `fvm dart analyze` в `codelab_architecture_tests`. Локально скрипт не запускается (нужен Linux с X-сервером).

## 3. Канал окна в Linux-раннере (`[desktop]`, D4)

- [ ] 3.1 `[desktop]` Тест — существующий `_resizeWindow` в `integration_test/flutter_test_config.dart` (сценарий «Окно e2e на Linux получает размер теста»): без канала каждый тест падает в `setUp` с `MissingPluginException`, при неверной геометрии — с «the screen may be too small» (исключения (б), (г) TDD `testing.md`; видимый красный прогон до канала не делается — Q6, решение). Реализация: канал `codelab/e2e_window` в `apps/codelab_desktop/linux/runner/my_application.cc` под `#ifndef NDEBUG` — `FlMethodChannel` со `fl_standard_method_codec_new()`, метод `setContentSize` с `width`/`height` (`double`, логические пиксели), иначе `not implemented`; размер области `FlView` с поправкой на разницу выделений окна и вида, `gtk_window_resize`; поле канала и освобождение в `dispose` — под тем же условием (`-Wall -Werror`). Doc-комментарий по §15 (почему, для чего, как; пара `MainFlutterWindow.swift` и `flutter_window.cpp`). Обновить комментарий `flutter_test_config.dart` о раннерах канала; код теста не меняется. Сборка проверяется прогоном 4.2; release-сборка (`build:linux`) канала не содержит.

## 4. Workflow без события выпуска (`[ci]`, D1, D2, D3, D5, D7 шаг 1)

- [ ] 4.1 `[ci]` `.github/workflows/app-e2e-linux.yml` только с `workflow_dispatch`: `permissions: contents: read`, `concurrency` (D2), `timeout-minutes: 120` (Q4, решение), `runs-on: ubuntu-latest` (Q1, решение); шаги `checkout` → `prepare` → системные пакеты (`apt-get install` по D5, без кэша apt и сторонних actions — Q5, решение) → ссылка `.fvm/flutter_sdk` (`fvm use --skip-pub-get --force`, `git checkout -- .fvmrc .gitignore`) → виртуальный дисплей (D3, Q2, решение: `Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp` отдельным шагом, `DISPLAY` в `$GITHUB_ENV`; без оконного менеджера — Q3, решение) → диагностика (ОС, `clang`, `cmake`, `ninja`, `pkg-config --modversion gtk+-3.0`, `DISPLAY`, `xdpyinfo | grep dimensions`, `glxinfo -B`; D5) → `fvm flutter doctor -v` → прогон `fvm dart run melos run test:e2e:app:linux 2>&1 | tee "$RUNNER_TEMP/app-e2e.log"` с проверкой `^FAILED integration_test/` (D2). Комментарии в файле — почему отдельный workflow при том же `ubuntu-latest`, почему не на `develop`, почему экран задан явно (D1, D2, D3). Тесты 1.1 и 1.3 зелёные; `melos run guard`.
- [ ] 4.2 `[ci]` По просьбе пользователя — `gh workflow run app-e2e-linux --ref feature/add-linux-e2e-ci`; в отчёте ссылка на прогон, таблица итогов из Step Summary, длительность, вывод диагностики (размер экрана, рендерер GL, версии) — базовая линия D7. Отдельно — подтвердить сценарий «Упавший файл делает шаг красным» по первому прогону с падением или временным красным файлом на ветке, который затем удаляется.
- [ ] 4.3 `[desktop]` По первому прогону 4.2: (а) сборка Linux прошла, включая канал 3.1 под `-Werror`; если нет — причина из журнала; (б) экран из диагностики совпадает с заданным, падений «too small»/`MissingPluginException` нет (сценарий «Окно e2e на Linux получает размер теста»); (в) нет зависания кадров и падений, связанных с фокусом, D-Bus или GL; если есть — варианты Q8 (решение: выбор по журналу) пользователю, `openbox` — первый кандидат (Q3, решение); `lib/` не меняется.

## 5. Разбор базовой линии (`[desktop]`, `[ci]`, D7)

- [ ] 5.1 `[desktop]` Для каждого красного файла прогона 4.2 — причина одной строкой: окружение CI (пакеты, экран, GL, менеджер окон, D-Bus, время старта), обвязка или ожидание теста (пути, оболочка, шрифты), дефект приложения. Список — подзадачи 5.1.N, по одной на файл.
- [ ] 5.2 `[desktop]` Дефект обвязки или теста: воспроизведение — красный файл в прогоне `workflow_dispatch` (4.2 или повторном), затем правка `integration_test/`, затем зелёный прогон и `fvm flutter analyze` в `apps/codelab_desktop`; поведение на Windows и macOS не меняется (проверка — `app-e2e-windows` и `app-e2e-macos` по `workflow_dispatch` по просьбе пользователя).
- [ ] 5.3 `[ci]` Дефект окружения CI: правка `app-e2e-linux.yml` (пакеты, менеджер окон `openbox`, `dbus-run-session` — по выбору пользователя на задаче 4.3, Q8, решение); если меняется список пакетов сборки — та же правка в `apps/codelab_desktop/linux/README.md` (`docs-writer`). Тесты 1.1 и 1.3 зелёные.
- [ ] 5.4 `[docs]` Дефект приложения: отдельная задача или OpenSpec change с воспроизведением в модульном или виджет-тесте; здесь — ссылка. Пропуск теста только на Linux (`skip:` с причиной и issue) — только по решению пользователя.
- [ ] 5.5 `[ci]` После двух зелёных прогонов — сузить `timeout-minutes` до «длительность × 2» (Q4, решение).

## 6. Включение на выпуске (`[ci]`, D7 шаг 2)

- [ ] 6.1 `[ci]` Условие: два прогона `workflow_dispatch` подряд без `FAILED`. Добавить `pull_request: branches: [master]` в `app-e2e-linux.yml`; тест 1.3 зелёный (сценарий «Pull request в develop не запускает Linux-приёмку» в конечной форме).
- [ ] 6.2 `[ci]` Проверка сценария «Выпуск запускает Linux-приёмку» — на первом pull request из `release/*` в `master` после merge (ссылка на прогон при закрытии). Обязательный статус в защите `master` — настройка пользователя (Q7, решение: обязательный), исполнитель её не меняет.

## 7. Документы (D10)

- [ ] 7.1 `[docs]` `docs/architecture/testing.md`: «Где в коде» (`test:e2e:app:linux`, `app-e2e-linux.yml`), §5, §32, §74 (новое требование, тесты «Linux-приёмка не идёт на pull request в develop» и «Приёмка app только в своих workflow», абзац: отдельный файл при том же `ubuntu-latest`, признак сторожа по содержимому), «TDD и итерации» (исключение (б): CI на Windows, macOS и Linux). Норму не пересказывать — ссылка на «Приёмка приложения на Linux в CI».
- [ ] 7.2 `[docs]` `docs-writer`: `apps/codelab_desktop/doc/08-testing.md` (таблица уровней, канал `codelab/e2e_window` на трёх ОС, новый раздел «Linux-приёмка в CI»: скрипт, один файл раннером, Xvfb и размер экрана, системные пакеты; таблица проверок), `apps/codelab_desktop/doc/development.md`, `packages/dart/codelab_architecture_tests/README.md` (два новых теста, случай Linux в `app_e2e_plan_test.dart`).
- [ ] 7.3 `[desktop]` `apps/codelab_desktop/AGENTS.md` (стр. 85, 132, 266) — Linux-приёмка в CI рядом с Windows и macOS ссылкой на §21, канал окна в трёх раннерах только в debug; `.claude/agents/check-runner.md` — `test:e2e:app:linux` локально не запускается, только CI по указанию оркестратора.
- [ ] 7.4 `[docs]` `AGENTS.md` §21 по тексту D10 — **только после отдельного явного одобрения пользователя**; если к этому моменту §21 уже изменён задачей 6.4 `add-macos-e2e-ci` — правка поверх неё.
- [ ] 7.5 `[docs]` `openspec validate add-linux-e2e-ci --strict` зелёный; перед архивацией — сверка 0.2.
