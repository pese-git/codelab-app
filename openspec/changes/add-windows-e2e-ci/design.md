## Context

Состояние `develop` на 2026-12-03 (`b1ed257a`), ветка `feature/windows-e2e-ci`.

Что есть сейчас:
- `.github/workflows/ci.yml` — джобы `scope`, `checks` (матрица `fullJobs` или затронутое), `site`, `parity`, итоговый `ci`; все на `ubuntu-latest`. Тест сторожа «Джобов на macOS нет» (`ci_scope_test.dart`) читает только `ci.yml`.
- Скрипты `test:e2e:app:*` (корневой `pubspec.yaml`) — `fvm flutter test … -d macos --dart-define=CODELAB_E2E_DART=../../.fvm/flutter_sdk/bin/dart`; многофайловые (`usage`, `dart-agent`, `embedded`) — bash-цикл по файлам с кодом 79 как пропуском.
- `integration_test/flutter_test_config.dart` перед каждым тестом задаёт окну 1440×900 через канал `codelab/e2e_window`; на Windows канал есть в debug-сборке раннера (`flutter_window.cpp`, `#ifdef _DEBUG`, коммит `521d5c8d`).
- `integration_test/support/e2e_agent.dart`: scripted-агент запускается командой `String.fromEnvironment('CODELAB_E2E_DART', defaultValue: 'dart')`, путь приводится к абсолютному.
- Melos 8.3.0 выполняет `run:` на Windows через `cmd.exe` (`lib/src/common/utils.dart`, `persistent_shell.dart`), на остальных ОС — через `/bin/sh`.
- `.github/actions/prepare/action.yml`: кэш `~/fvm`, `~/.pub-cache`, `PATH` += `$HOME/.pub-cache/bin`. На Windows `dart pub global activate` кладёт исполняемые в `%LOCALAPPDATA%\Pub\Cache\bin`, поэтому `fvm` не найдётся.

Локальная эмпирика на Windows (2026-12-03) — в `proposal.md`. Главное: каталог целиком одной командой не идёт, по файлу — идёт; базовая линия красная не только на `command_palette_flow_test` (журнал `e2e_windows_per_file.log`: 7 из 9 завершённых файлов красные, журнал обрывается на `permission_flow_test`). Причины не разобраны. Наблюдение для разбора, не вывод: помощник `e2e_agent.dart` ждёт в сырых данных вызова маркер `rawInputMarker: '/bin/bash'`, то есть часть ожиданий scripted-режима написана под POSIX.

Активные changes на тех же требованиях:

| Change | Пересечение |
|---|---|
| `align-cross-cutting-specs` (28/33) | MODIFIED `testing-quality` «Непрерывная интеграция», «Интеграционные тесты stdio», «Проверки workspace», «Встроенный режим в e2e и conformance» |
| `switch-default-agent-to-dart` | ADDED-требования «Машинные отчёты прогонов», «Ночная проверка доказательств в CI» — этот change их не трогает |

Тексты MODIFIED этого change — главная спека с точечной правкой одной фразы в каждом требовании: «Непрерывная интеграция» — «интеграционные тесты в CI только на Dart VM, macOS-тестов app в CI нет» → «джобы `ci.yml` на `ubuntu-latest`, macOS-джобов нет ни в одном workflow, Windows-приёмка вне `ci.yml`» и сценарий «Джобов на macOS нет»; «Интеграционные тесты stdio» — «прогон на устройстве только в `release/<version>`» → «прогон — приёмка выпуска: macOS локально, Windows в CI». Остальной текст и все сценарии сохранены: `openspec validate --strict` запрещает MODIFIED терять сценарии главной спеки и расти сверх её длины. Версия `align-cross-cutting-specs` не взята за основу: её дельта сама не проходит `--strict` на тех же требованиях (теряет сценарии главной спеки).

Следствие — конфликт архивации: каждое MODIFIED заменяет блок целиком, и change, заархивированный вторым, затрёт фразу первого. Поэтому второй по порядку архивации ОБЯЗАН перенести в свою дельту правку первого (задача 0.2). Если первым архивируется `align-cross-cutting-specs`, то в этой дельте берётся его текст «Непрерывная интеграция» и «Интеграционные тесты stdio», и в него вносятся те же две фразы.

## Goals / Non-Goals

**Goals:**
- приложение Windows проходит интеграционные тесты в GitHub CI как приёмка выпуска;
- защита `develop`, состав `check`, `fullJobs` и итоговый статус `ci` не меняются;
- нормы, которые проверяет сторож, названы в спеке вместе с тестом.

**Non-Goals:**
- device-джоб на pull request в `develop`;
- режимы `dart` и `embedded` на Windows, Linux-приёмка, отчёты для `parity`;
- изменение `apps/codelab_desktop/lib/`.

## Decisions

### D1. Отдельный workflow, а не джоб в `ci.yml`

Windows-приёмка — файл `.github/workflows/app-e2e-windows.yml` с одним джобом `app-e2e-windows` на `windows-latest`.

Почему:
- `ci.yml` устроен вокруг `scope` → `checks` → итоговый `ci`; Windows-джоб не сужается по затронутому и не должен влиять на `ci`. В отдельном файле это видно из структуры, а не из условий `if:` у каждого шага;
- инвариант «все джобы `ci.yml` на `ubuntu-latest`» и тест сторожа остаются верными без исключений;
- у нового workflow своя группа `concurrency` и свой `timeout-minutes`; прогон на час не держит очередь `ci`.

*Альтернатива A:* джоб в `ci.yml` с `if: github.base_ref == 'master' || github.event_name == 'workflow_dispatch'`, не входящий в `needs` итогового `ci`. Отклонено: тест «Джобов на macOS нет» потребовал бы исключения по имени джоба, а условие события у джоба легко сломать правкой соседних (`FULL_REASON`, `concurrency`).
*Альтернатива B:* джоб в матрице `checks`. Отклонено: матрица идёт на одном `runs-on`, и попадание в `fullJobs` сделало бы Windows-приёмку частью `check` и полного прогона `develop` — против §21.

### D2. События: `workflow_dispatch` и pull request в `master`

```yaml
on:
  workflow_dispatch:
  pull_request:
    branches: [master]
```

- По git flow (`AGENTS.md` §22) в `master` идут pull request только из `release/*` и `hotfix/*`, то есть ровно выпуски. Отдельный фильтр по `head_ref` не нужен.
- Pull request из `release/*` обратно в `develop` Windows-приёмку не запускает: тот же коммит уже проверен на pull request в `master`.
- `workflow_dispatch` — прогон любой ветки по запросу (`gh workflow run app-e2e-windows --ref <ветка>`), в том числе `feature/windows-e2e-ci` для базовой линии (D6) и разбора регрессии.
- `push`, `schedule` и pull request в `develop` workflow не запускают. Ночь — Q1.
- `concurrency`: группа `app-e2e-windows-${{ github.ref }}`; `cancel-in-progress` только для `pull_request` (новый push в ветку выпуска делает старый прогон бессмысленным), `workflow_dispatch` не отменяется — как в `ci.yml`.
- `permissions: contents: read`; секретов джоб не получает.
- `timeout-minutes: 120`: 24 файла `*_test.dart` × (~70 с сборки + прогон) ≈ 50–60 минут, запас на холодный кэш.

Статус workflow на pull request в `master` — отдельная проверка. Делать ли её обязательной в защите `master` — настройка GitHub, а не код (Q2).

*Альтернатива:* запуск на каждый pull request в `develop`, затрагивающий `apps/codelab_desktop` или `codelab_ui`. Отклонено: ~час Windows-минут на pull request, нестабильность UI-тестов на хостах блокировала бы merge, и это прямо против §21.

### D3. Раннер на Dart: `tool/e2e/run_app_e2e.dart`

Почему не Melos-скрипт с циклом: Melos на Windows исполняет `run:` через `cmd.exe`, bash-синтаксис (`for …; do`, `{ …; }`, `$?`) там не работает. Писать второй цикл на `cmd`/PowerShell — две реализации одного правила «по файлу, 79 — пропуск». Скрипт на Dart с `dart:io` одинаково работает на всех ОС и тестируется.

Устройство — по образцу `tool/ci/` (`ci_scope.dart` + `affected.dart`):
- `tool/e2e/app_e2e_plan.dart` — чистые функции без IO:
  - `appE2eFiles(List<String> listing, {List<String> only})` — отсортированные `integration_test/*_test.dart` без `flutter_test_config.dart` и `support/`; явно переданные файлы — только из этого набора, иначе ошибка с именем файла;
  - `e2eDartExecutable(String repoRoot, {required bool windows})` — `.fvm/flutter_sdk/bin/cache/dart-sdk/bin/dart.exe` на Windows, `.fvm/flutter_sdk/bin/dart` на остальных ОС (как в macOS-скриптах);
  - `flutterTestArgs(file, device, dart, {extra})` — аргументы одного вызова `flutter test <файл> -d <устройство> --dart-define=CODELAB_E2E_DART=<путь>`;
  - `fileOutcome(int exitCode)` — `passed` (0), `skipped` (79, «No tests ran» из `package:test`: файл целиком `scripted-only` или пропущен), `failed` (остальное);
  - `runExitCode(List<FileOutcome>)` — `0`, если нет `failed`, иначе `1`.
- `tool/e2e/run_app_e2e.dart` — точка входа: аргументы `--device <windows|macos>` (обязателен) и необязательный список файлов; для каждого файла `Process.start('fvm', …, workingDirectory: apps/codelab_desktop, mode: inheritStdio)`, печать `== <файл>` до и итоговой таблицы `PASSED|SKIPPED|FAILED <файл>` после; при `GITHUB_STEP_SUMMARY` — та же таблица в Markdown. Отсутствие `dart` по вычисленному пути — ошибка до первого запуска с подсказкой `fvm use --skip-pub-get --force` (`apps/codelab_desktop/doc/08-testing.md`).
- Только `dart:io`, без пакетов: запуск `fvm dart run tool/e2e/run_app_e2e.dart` в workspace разрешает пакеты, но скрипт от них не зависит.
- Тест — `packages/dart/codelab_architecture_tests/test/app_e2e_plan_test.dart`, импорт `../../../../tool/e2e/app_e2e_plan.dart`, как у `ci_scope_test.dart`.

Последовательный прогон обязателен: два приложения Windows одновременно делят рабочий стол, фокус и порт VM service; параллельный запуск — источник гонок, а не ускорение.

*Альтернатива:* `pwsh`-скрипт в шаге workflow. Отклонено: локально на Windows его не вызвать тем же Melos-скриптом, логику пропуска и итога не покрыть тестом, и это вторая реализация цикла.
*Альтернатива:* `flutter test integration_test -d windows` одной командой. Отклонено эмпирически: после первого файла «Unable to start the app on the device».

### D4. Melos-скрипт `test:e2e:app:windows`

```yaml
test:e2e:app:windows:
  description: Run every codelab_desktop Windows integration test against the scripted agent, one file per flutter test run (release acceptance in CI; not part of check).
  run: fvm dart run tool/e2e/run_app_e2e.dart --device windows
```

- Один файл: `fvm dart run tool/e2e/run_app_e2e.dart --device windows integration_test/fs_flow_test.dart`. Двадцать шесть именованных Windows-скриптов по образцу macOS не вводятся: список дублировал бы каталог и расходился бы с ним (новый файл автоматически попадает в общий прогон). Нужны ли именованные — Q4.
- Скрипт начинается с `test:e2e:app:` и потому вне `check` и вне `fullJobs` по существующим нормам («Проверки workspace»; тест «Полный прогон CI совпадает с check» отсекает префикс).
- Режим агента — по умолчанию `scripted`; `--dart-define=CODELAB_E2E_AGENT` не передаётся.

### D5. Шаг `prepare` на Windows

`.github/actions/prepare/action.yml` используется и `ci.yml`, и новым workflow, поэтому правка минимальная и не меняет поведение на Linux:
- `PATH`: на Windows — `$LOCALAPPDATA\Pub\Cache\bin`, иначе прежний `$HOME/.pub-cache/bin`;
- кэш: путь pub cache по `runner.os`; ключ уже содержит `runner.os`, кэши Linux и Windows не смешиваются;
- шаг «Generate code» без изменений: `melos exec` с одной командой без bash-синтаксиса работает и под `cmd.exe`.
- Ссылку `.fvm/flutter_sdk`, которую ждёт раннер, создаёт отдельный шаг Windows-workflow (`fvm use --skip-pub-get --force`, затем `git checkout -- .fvmrc .gitignore`, как в `08-testing.md`), а не `prepare`: Linux-джобам она не нужна.

Компиляция Windows-приложения требует Visual Studio с «Desktop development with C++»; на `windows-latest` она есть. Шаг `fvm flutter config --enable-windows-desktop` не нужен на закреплённом SDK, если `flutter doctor` уже видит Windows; workflow печатает `fvm flutter doctor -v` до прогона для диагностики.

### D6. Базовая линия до включения на pull request в `master`

Пока прогон на Windows красный, workflow на pull request в `master` делал бы каждый выпуск красным или приучал бы игнорировать статус. Поэтому включение идёт в два шага:
1. Workflow с одним `workflow_dispatch` (задачи 3.x). Прогон `feature/windows-e2e-ci` даёт базовую линию по файлам; каждый красный файл разбирается: дефект теста или обвязки под Windows (пути, `cmd.exe`, ожидание `/bin/bash`, размер окна) — правка в `integration_test/`; дефект приложения — отдельная задача или change с воспроизведением в модульном или виджет-тесте.
2. Когда все файлы `passed` или `skipped` в двух прогонах подряд, событие `pull_request: branches: [master]` добавляется (задача 5.1), и сценарий спеки «Выпуск запускает Windows-приёмку» становится проверяемым.

Скрытие падений через `skip:` в тестах или список «известных падений» в раннере не вводится: тест, пропущенный только на Windows, — это решение о поведении, и оно требует причины в самом тесте (`skip: 'reason'` с номером issue), а не в обвязке CI. Если базовую линию не удастся сделать зелёной в разумный срок — Q5.

*Альтернатива:* сразу на pull request в `master` с `continue-on-error: true`. Отклонено: статус всегда зелёный, сигнал теряется.
*Альтернатива:* список известных падений с храповиком в раннере. Отклонено: храповик `knownGaps` уже удалён из сторожа (`align-cross-cutting-specs`), и второй такой механизм — та же стоимость поддержки.

### D7. Сторож

- Тест «Джобов на macOS нет» (`ci_scope_test.dart`) расширяется: для `ci.yml` — как сейчас, все `runs-on` — `ubuntu-latest`; для любого файла `.github/workflows/*.yml` — нет `runs-on` с `macos`. Имя теста сохраняется (на него ссылаются спека и `testing.md` §74).
- Новый тест «Windows-приёмка не идёт на pull request в develop»: в `app-e2e-windows.yml` блок `on:` содержит только `workflow_dispatch` и `pull_request` с `branches: [master]` (без `push`, `schedule`, без `pull_request` без фильтра), все `runs-on` — `windows-latest`, а скрипт — `test:e2e:app:windows`. Разбор — строковый, без пакета `yaml`, как у существующих тестов `ci_scope_test.dart`. До шага 2 D6 тест допускает и форму без `pull_request`.
- Новое правило в `rules.dart` не нужно: новых пакетов и импортов между пакетами нет. Allowlist-ы не меняются.

### D8. Документы и процесс

Нормы процесса живут только в `AGENTS.md` §21 (`align-cross-cutting-specs`, D1), поэтому:
- `AGENTS.md` §21, «Интеграционные тесты по типу ветки» — предлагаемый текст (задача 6.4, требует одобрения пользователя):
  - пункт о GitHub CI: «GitHub CI НЕ ДОЛЖЕН содержать device-, simulator- или macOS-джобов тестов для pull request в `develop`. Приёмка приложения на Windows идёт отдельным workflow `app-e2e-windows.yml` на `windows-latest` — на pull request в `master` и по `workflow_dispatch`; в итоговый статус `ci` она не входит»;
  - пункт о `release/<version>`: «прогон на реальном устройстве или симуляторе добавляется только в ветке `release/<version>`: локально на macOS (`test:e2e:app:*`) и в CI на Windows (`app-e2e-windows.yml` на pull request в `master`)»;
  - в `feature/*` и `hotfix/*` Windows-прогон по `workflow_dispatch` МОЖЕТ запускаться по явной просьбе пользователя для разбора; условием merge в `develop` он НЕ ДОЛЖЕН быть;
  - «Проверка перед pull request»: перечень для `release/*` — «полный `melos run check` и приёмку на macOS `test:e2e:app:*`; Windows-приёмку выполняет CI».
- `docs/architecture/testing.md`: термины (стр. 21–22: e2e app — macOS локально и Windows в CI), «Где в коде» (стр. 33: `test:e2e:app:windows`, `tool/e2e/`), §5 (стр. 159), §32 (стр. 673), §74 (стр. 1241, 1244: инвариант про `ci.yml`, отдельный workflow, почему вне `ci`), «TDD и итерации» (стр. 1600–1601). Норму не пересказывать — ссылка на требование «Приёмка приложения на Windows в CI».
- Продуктовая документация (`docs-writer`, шаг 2а): `apps/codelab_desktop/doc/08-testing.md` (таблица уровней, «Запуск», таблица проверок), `apps/codelab_desktop/doc/development.md`; правила зоны — `apps/codelab_desktop/AGENTS.md` (стр. 85, 132, 266) и `.claude/agents/check-runner.md` — их владельцы.

### D9. Что не меняется

- Граф пакетов в `README.md`, ADR-0002: новых пакетов нет; `tool/e2e/` — инструменты репозитория рядом с `tool/ci/`, не пакет workspace.
- Web-безопасность пакетов, allowlist зависимостей ядра (PKG-2): не затронуты.
- ACP, permissions, containment: код продукта не меняется; e2e-тесты по-прежнему проверяют containment `fs/*` настоящим приложением.

## Risks / Trade-offs

- **Нестабильность UI-тестов на хостах Windows** (фокус, время старта, антивирус) → прогон последовательный, сигнал — по файлам в Step Summary, а приёмка не блокирует `develop`. Повторный запуск упавшего файла автоматически не делается: повтор скрыл бы гонку.
- **Разрешение экрана хоста.** У `windows-latest` экран по умолчанию 1024×768, а e2e просит окно 1440×900. Windows обычно не ужимает окно по `SetWindowPos`, но это не проверено → задача 3.3 сверяет метрики вида в первом прогоне; если окно ужимается — решение в обвязке (`e2eWindowSize`), а не в `lib/`.
- **Стоимость.** ~час `windows-latest` на выпуск; для приватного репозитория минуты Windows считаются с множителем → только выпуски и запрос (D2).
- **Полный прогон `ci.yml` при правке workflow или `tool/e2e/`**: файлы вне пакетов дают полный прогон (`ci_scope.dart`). Это приемлемо и не требует нового класса файлов.
- **Журналы прогона публичны в Actions.** Тесты используют временный `CODELAB_HOME` и тестовые токены; артефакты в первой итерации не загружаются, секретов джоб не получает. Если отчёты понадобятся — через `report_leaks_test.dart`, как в `ci.yml` (D16 `switch-default-agent-to-dart`).
- **Расхождение macOS- и Windows-циклов** (bash и Dart) — принято решением Q4 до отдельного change.
- **Порядок архивации** с `align-cross-cutting-specs` (Context).

## Open Questions

- **Q1. Ночной запуск.** Добавлять ли `schedule` (например, раз в неделю или каждую ночь) после зелёной базовой линии? Плюс — регрессия Windows видна до выпуска; минус — Windows-минуты и красная ночь без владельца. Рекомендация: не в этом change; вернуться после двух выпусков.
- **Q1, решение (2026-12-03): по рекомендации.** `schedule` в этом change не добавляется; workflow запускают только `workflow_dispatch` и — после шага 2 D6 — pull request в `master` (D2, тест 1.2). К ночному запуску вернуться после двух выпусков отдельным change.
- **Q2. Обязательный статус `master`.** Делать ли статус `app-e2e-windows` обязательным в защите `master` после шага 2 D6? Это настройка репозитория, её выполняет пользователь. Рекомендация: да, после двух зелёных прогонов.
- **Q2, решение (2026-12-03): по рекомендации.** Статус `app-e2e-windows` становится обязательным в защите `master` после двух зелёных прогонов; настройку выставляет пользователь, исполнитель защиту веток не меняет (задача 5.2). Код и дельта от решения не зависят.
- **Q3. Режимы `dart` и `embedded` на Windows.** `embedded` не требует бинаря и проверяет профиль по умолчанию — дешёвое расширение; `dart` требует `build:agent` на Windows (`codelab-agent.exe`, не проверено). Рекомендация: `embedded` — следующим шагом этого же workflow после зелёного scripted; `dart` — отдельно.
- **Q3, решение (2026-12-03): ни `embedded`, ни `dart` — не в этом change.** Workflow проверяет только scripted-агента (`test:e2e:app:windows`), как в «Не входит» `proposal.md` и Non-Goals. `embedded` и `dart` на Windows — последующие changes; `embedded` — первым, как более дешёвый.
- **Q4. Именованные Windows-скрипты и перевод macOS-скриптов на раннер.** Нужны ли `test:e2e:app:<имя>:windows` для каждого файла, как у macOS, и переводить ли macOS-скрипты на `run_app_e2e.dart --device macos`? Рекомендация: нет и отдельно (нужна проверка на macOS в `release/*`).
- **Q4, решение (2026-12-03): по рекомендации.** Именованные `test:e2e:app:<имя>:windows` не вводятся: один скрипт `test:e2e:app:windows` и запуск одного файла через `run_app_e2e.dart` (D4). macOS-скрипты на раннер в этом change не переводятся; расхождение циклов bash и Dart остаётся принятым риском («Risks») до отдельного change с проверкой на macOS в `release/*`.
- **Q5. Красная базовая линия.** Если часть файлов не удаётся исправить быстро: (а) исправлять все до включения на pull request в `master` (рекомендация, D6); (б) `skip:` с причиной и issue в конкретных тестах только на Windows (`Platform.isWindows` в тесте, не в `lib/`); (в) включить на `master` как непредупреждающую проверку. Нужно решение пользователя.
- **Q5, решение (2026-12-03): частично (б).** Падения не из-за дефекта, а из-за спецификации: бэкенд секретов `file` на Windows недоступен (`agent-secrets`, «Бэкенд file», D7, D14), поэтому тесты, которым нужен `openFileSecrets()` (`connection_profiles`, `embedded_provider_settings`, `mcp_settings`, `onboarding`), на Windows пропускаются через `E2eAgent.current.skipFileSecrets` (`Platform.isWindows` в обвязке теста, не в `lib/`). Пропуск снимет отдельный change с Windows-бэкендом секретов. Остальные красные файлы по-прежнему исправляются до включения (а).
- **Q6/Q7, итог локального разбора (2026-12-03).** Чистый прогон `integration_test/` по одному файлу на Windows: 24 файла, 21 прошёл, 3 пропущены целиком, 0 упали. Причины красной базы были в обвязке тестов, `lib/` не менялся: (1) `parseShellWords` съедает `` в пути агента — в `e2e_agent.dart` путь передаётся с `/` (дефект разбора для пользовательского поля Args на Windows остаётся и требует отдельного change); (2) каталог с живым агентом не удаляется на Windows — `deleteTempDirectory` с повторами; (3) `/bin/chmod` — пропуск на Windows; (4) бэкенд секретов `file` недоступен на Windows (см. Q5) и `terminal/kill` ждёт POSIX `sleep` и сигналы — эти тесты пропускаются на Windows. `command_palette_flow_test` после (1) проходит, отдельной причины у него не было. Прогон на хосте `windows-latest` по-прежнему обязателен (размер окна, Q-риск).
- **Q6. `command_palette_flow_test` на Windows** — оба теста файла падают (`[E]` через ~20 с каждый), причина не выяснена. Это предусловие шага 2 D6, а не скрытое исключение. Требуется разбор (задача 4.x); если причина — поведение `lib/` (например, сочетание `Ctrl+K` на Windows), это отдельный change по `agent-workbench-ui`.
- **Q7. Расхождение эмпирики.** По постановке падает один `command_palette_flow_test`, а журнал `e2e_windows_per_file.log` показывает семь красных файлов. Журнал записан после merge #562 и #563, но на рабочей копии с незакоммиченными изменениями (сгенерированные регистраторы плагинов) и не доведён до конца. Нужен прогон в чистом окружении — первый `workflow_dispatch` (задача 3.2); от него зависит объём раздела 4 `tasks.md`.
