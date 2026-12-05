## Context

Состояние ветки `feature/add-macos-e2e-ci` на 2026-12-05 (от `develop`, `8dc91b11`).

Что есть сейчас:
- `.github/workflows/ci.yml` — джобы `scope`, `checks`, `site`, `parity`, итоговый `ci`; все на `ubuntu-latest`.
- `.github/workflows/app-e2e-windows.yml` (change `add-windows-e2e-ci`, шаг 1 D6) — один джоб на `windows-latest`, только `workflow_dispatch`; шаги `checkout` → `prepare` → ссылка `.fvm/flutter_sdk` (`fvm use --skip-pub-get --force`, затем `git checkout -- .fvmrc .gitignore`) → смена режима дисплея (PowerShell, не меньше 1600×1000) → `fvm flutter doctor -v` → `fvm dart run melos run test:e2e:app:windows | tee` и вторая проверка: строка `^FAILED integration_test/` в журнале делает шаг красным, даже если код выхода melos до шага не дошёл. Прогоны `gh run list --workflow app-e2e-windows.yml` 2026-12-04…05: 21–32 минуты, последние два — `success`.
- `ci_scope_test.dart`: «Джобов на macOS нет» — все `runs-on` в `ci.yml` равны `ubuntu-latest`, и ни в одном `.github/workflows/*.yml` нет `runs-on` с `macos`; «Windows-приёмка не идёт на pull request в develop» — строковый разбор `on:` (только `workflow_dispatch` и `pull_request` с `branches: [master]`), все `runs-on` — `windows-latest`, есть `test:e2e:app:windows`; «Полный прогон CI совпадает с check» отсекает скрипты с префиксом `test:e2e:app:`.
- Раннер `tool/e2e/run_app_e2e.dart --device <устройство> [файлы]` и чистые функции `tool/e2e/app_e2e_plan.dart`: последовательный прогон по файлу, `79` — пропуск, итог `1` при любом падении, сводка в `GITHUB_STEP_SUMMARY`; `e2eDartExecutable(windows: false)` — `.fvm/flutter_sdk/bin/dart`; `isValidE2eDevice` принимает `macos`. Тест — `app_e2e_plan_test.dart`, случаи `-d` только для `windows`.
- Melos-скрипты macOS (корневой `pubspec.yaml`): 15 именованных `test:e2e:app:<имя>` на 16 файлов (`usage` — два файла), каждый `flutter test <файл> -d macos --dart-define=CODELAB_E2E_DART=../../.fvm/flutter_sdk/bin/dart`; `test:e2e:app:dart-agent` и `test:e2e:app:embedded` — bash-цикл по всем файлам с `--exclude-tags scripted-only`. Скрипта «все файлы против scripted-агента на macOS» нет; восемь файлов в scripted-режиме на macOS не запускаются ничем (proposal.md).
- `.github/actions/prepare/action.yml`: кэш `~/fvm` и pub cache по `runner.os`; `PATH` — `$PUB_CACHE/bin`, если `setup-dart` его выставил, иначе на не-Windows `$HOME/.pub-cache/bin`. Ветка для macOS та же, что для Linux.
- Подпись macOS: на уровне проекта `CODE_SIGN_IDENTITY = "-"`, у цели `Runner` во всех конфигурациях `CODE_SIGN_STYLE = Manual`, `DEVELOPMENT_TEAM[sdk=macosx*] = ZZ786DRM9C`, `PROVISIONING_PROFILE_SPECIFIER[sdk=macosx*] = "CodeLab Mac AppStore"`; App Sandbox выключен (`DebugProfile.entitlements`). `doc/operations.md`: поведение без профиля на машине сборки «не проверялось».
- `flutter_tools` закреплённого SDK (3.47.0): `build_macos.dart` передаёт в `xcodebuild` переменные окружения `FLUTTER_XCODE_<НАСТРОЙКА>=<значение>` как настройки сборки (`environmentVariablesAsXcodeBuildSettings`, `ios/xcodeproj.dart`; комментарий там прямо называет подпись в CI).
- Окно: `flutter_test_config.dart` перед каждым тестом вызывает `setContentSize` 1440×900 через `codelab/e2e_window` (`MainFlutterWindow.swift`, `#if DEBUG`).
- Репозиторий публичный (`gh repo view`: `PUBLIC`): стандартные хосты GitHub, включая macOS, для него не тарифицируются; множитель минут macOS (~10× Linux) касается приватных репозиториев и форков в приватных организациях.

Активные changes на тех же требованиях:

| Change | Пересечение |
|---|---|
| `add-windows-e2e-ci` | ADDED «Приёмка приложения на Windows в CI», «Раннер интеграционных тестов app по файлам»; MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio» |
| `align-cross-cutting-specs` | MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio», «Проверки workspace», «Встроенный режим в e2e и conformance» |

Тексты MODIFIED этого change — дельта `add-windows-e2e-ci` с точечной правкой: в «Непрерывной интеграции» фраза «macOS-джобов нет ни в одном workflow» → «macOS-джобы есть только в `app-e2e-macos.yml`», сценарии «Интеграционные тесты на Dart VM» (уточнено: в `ci.yml`) и «Джобов на macOS нет» → «macOS-джобы только в приёмке app»; в «Интеграционных тестах stdio» — «локально на macOS и на Windows в CI» → «локально на macOS, в CI на macOS и Windows». Остальной текст и сценарии сохранены. Каждое MODIFIED заменяет блок целиком, поэтому этот change ОБЯЗАН архивироваться после `add-windows-e2e-ci`; если между ними заархивирован `align-cross-cutting-specs`, перед архивацией его тексты этих требований берутся за основу и в них вносятся те же правки (задача 0.2). Ссылки на требования `add-windows-e2e-ci` (ADDED) в этой дельте тоже требуют, чтобы он был заархивирован первым.

## Goals / Non-Goals

**Goals:**
- приложение macOS проходит все интеграционные тесты против scripted-агента в GitHub CI как приёмка выпуска, тем же раннером и тем же устройством workflow, что Windows;
- защита `develop`, состав `check`, `fullJobs`, итоговый статус `ci` и Windows-приёмка не меняются;
- норма «где допустимы macOS-джобы» названа в спеке вместе с тестом сторожа.

**Non-Goals:**
- macOS-джоб на pull request в `develop`, на push или по расписанию;
- режимы `dart` и `embedded` в CI, отчёты для `parity`;
- отказ от локальной приёмки на macOS в `release/*` (Q5);
- правка подписи проекта Xcode, сертификаты, секреты;
- изменение `apps/codelab_desktop/lib/` и `macos/`.

## Decisions

### D1. Отдельный workflow `app-e2e-macos.yml`

Файл `.github/workflows/app-e2e-macos.yml` с одним джобом `app-e2e-macos`.

Почему:
- шаги различаются по ОС: смена режима дисплея (PowerShell, `user32.dll`) есть только у Windows, подпись через `FLUTTER_XCODE_*` (D4) — только у macOS;
- базовая линия и шаг 2 D6 у каждой ОС свои: Windows может перейти на pull request в `master` раньше macOS, и это одна строка в своём файле, а не условие в матрице;
- статус в защите `master` — отдельный по ОС (Q2 `add-windows-e2e-ci`), красный macOS не маскирует зелёный Windows;
- тест сторожа разбирает файл целиком, без знания о матрице; уже реализованный `app-e2e-windows.yml` и его тест не меняются.

*Альтернатива A:* один `app-e2e.yml` с `strategy.matrix.os: [windows-latest, macos-latest]`. Отклонено: шаги по ОС через `if: runner.os == …`, общий набор событий для обеих ОС (шаг 2 D6 нельзя сделать раздельно), переименование действующего Windows-workflow и его теста, спека и `AGENTS.md` §21 уже называют `app-e2e-windows.yml`.
*Альтернатива B:* джоб в `ci.yml`. Отклонено по тем же причинам, что D1 `add-windows-e2e-ci`: инвариант «все джобы `ci.yml` на `ubuntu-latest`», `scope` → `checks` → `ci`, риск попасть в `fullJobs`.

Повторение структуры Windows-workflow (около 15 строк шагов) принимается: общий composite action ради двух файлов дал бы абстракцию с ветвлением по ОС внутри (§13).

### D2. События, раннер, лимиты

Шаг 1 D6:

```yaml
on:
  workflow_dispatch:
```

Шаг 2 D6 (задача 5.1) — добавляется `pull_request: branches: [master]`. `push`, `schedule` и pull request в `develop` workflow не запускают — как у Windows (D2, Q1 `add-windows-e2e-ci`).

- `runs-on: macos-latest` — по аналогии с `windows-latest`; образ хоста и версия Xcode печатаются шагом диагностики (`sw_vers`, `xcodebuild -version`, `fvm flutter doctor -v`). Образ не закрепляется (Q3, решение): сдвиг `macos-latest` виден по диагностике. Сторож проверяет только, что все `runs-on` файла начинаются с `macos-`: смена образа — решение workflow, а не нормы.
- `permissions: contents: read`; секретов джоб не получает (D4 их не требует).
- `concurrency`: группа `app-e2e-macos-${{ github.ref }}`, `cancel-in-progress` только для `pull_request` — как у Windows.
- `timeout-minutes: 120` — как у Windows; Windows-прогон занял 21–32 минуты. После двух зелёных прогонов таймаут сужается до «длительность × 2» (Q6, решение; задача 4.5) — это настройка workflow, не норма.
- Итоговая проверка журнала — та же, что у Windows: `tee "$RUNNER_TEMP/app-e2e.log"` и `grep -q '^FAILED integration_test/'` → `::error::` и `exit 1`. Причина та же: код выхода раннера через `melos run` до шага не доходил (коммит `fb89217b`).

*Альтернатива:* сразу `pull_request` в `master`. Отклонено: базовая линия неизвестна (подпись, экран), красный статус выпуска без разбора приучает его игнорировать (D6 `add-windows-e2e-ci`).

### D3. Melos-скрипт `test:e2e:app:macos` на существующем раннере

```yaml
test:e2e:app:macos:
  description: Run every codelab_desktop macOS integration test against the scripted agent, one file per flutter test run (release acceptance in CI; not part of check; change add-macos-e2e-ci, D3).
  run: fvm dart run tool/e2e/run_app_e2e.dart --device macos
```

- Раннер, `app_e2e_plan.dart` и их правила («по файлу», «79 — пропуск», «итог 1 при падении», сводка в Step Summary) не меняются: они уже не зависят от ОС. Путь `dart` — `.fvm/flutter_sdk/bin/dart`, как в именованных macOS-скриптах; ссылку `.fvm/flutter_sdk` создаёт шаг workflow (`fvm use --skip-pub-get --force`, затем `git checkout -- .fvmrc .gitignore`).
- Один файл — `fvm dart run tool/e2e/run_app_e2e.dart --device macos integration_test/<файл>`; именованные `test:e2e:app:<имя>:macos` не вводятся (как D4 `add-windows-e2e-ci`).
- Имя `test:e2e:app:macos` начинается с `test:e2e:app:` — вне `check` и `fullJobs` без правок теста «Полный прогон CI совпадает с check».
- Существующие именованные macOS-скрипты и циклы `dart-agent`/`embedded` не трогаются: их замена на раннер — Q4 `add-windows-e2e-ci`, вне объёма. Новый скрипт — дополнение, локальная приёмка в `release/*` пользуется им наравне с остальными.

*Альтернатива:* bash-цикл в `run:` по образцу `test:e2e:app:dart-agent`. Отклонено: на macOS он бы работал, но это третья копия правила «по файлу, 79 — пропуск» рядом с раннером, у которого правило покрыто тестом.

### D4. Подпись debug-сборки через `FLUTTER_XCODE_*`

Шаг прогона получает окружение:

```yaml
env:
  FLUTTER_XCODE_CODE_SIGN_IDENTITY: '-'
  FLUTTER_XCODE_DEVELOPMENT_TEAM: ''
  FLUTTER_XCODE_PROVISIONING_PROFILE_SPECIFIER: ''
```

`flutter_tools` передаёт их в `xcodebuild` как `CODE_SIGN_IDENTITY=-` и т. д.; настройки командной строки старше настроек цели, в том числе условных `[sdk=macosx*]`. Итог — ad-hoc подпись без команды и профиля, которой хватает для запуска debug-сборки на том же хосте.

Почему так:
- на хосте GitHub нет профиля `CodeLab Mac AppStore` и сертификата команды; ручная подпись цели `Runner` без них, скорее всего, остановит сборку (`doc/operations.md`: «не проверялось» — проверит первый прогон);
- проект Xcode и локальная сборка разработчика не меняются; релизная подпись (`build:macos:*`) не затронута;
- секреты в workflow публичного репозитория не нужны.

Если первый прогон покажет, что сборка проходит и без переопределения, переменные всё равно остаются: поведение не должно зависеть от того, что установлено на образе хоста.

*Альтернатива A:* импорт сертификата и профиля из секретов в временный keychain. Отклонено: секреты подписи в джобе, который запускается на pull request, ради debug-сборки теста; прямо против «секретов джоб не получает» (D2).
*Альтернатива B:* перевести `Debug` цели `Runner` на `Automatic`/ad-hoc в `project.pbxproj`. Отклонено: меняет локальную сборку и настройки подписи, которые отложены до 1.0 отдельным решением.

### D5. Экран хоста: сначала диагностика, затем решение

Тесты задают окну 1440×900 точек. На Windows виртуальный дисплей был меньше, окно ужималось, и 22 из 25 файлов падали на «the screen may be too small»; понадобился шаг смены режима дисплея. Для `macos-*` размер экрана в документации GitHub не закреплён.

Решение:
- шаг диагностики до прогона печатает `sw_vers` и `xcodebuild -version`; экран печатает шаг смены разрешения через `NSScreen` (`system_profiler SPDisplaysDataType` на `macos-latest` пуст);
- *Итог первого прогона (2026-12-05):* экран хоста 1024×768, видимая область 1024×674, окно ужималось до 1440×645, все 25 файлов падали на «the screen may be too small»; режимы дисплея — до 1920×1080. По Q7 выбран вариант (а): шаг «Set display resolution» ставит `displayplacer` через Homebrew и переключает дисплей на 1920×1080;
- (исходный план) шаг смены разрешения заранее не вводился: на macOS нет штатного CLI для этого, сторонняя утилита (`displayplacer` через Homebrew) — новая внешняя зависимость CI, и неизвестно, нужна ли она;
- задача 3.3 сверяет в журнале первого прогона экран и падения «too small»/«overflowed». Если окно ужимается — варианты предлагаются пользователю (Q7): (а) шаг смены разрешения; (б) e2e-размер окна по экрану в обвязке `integration_test/` (не в `lib/`); (в) другой образ хоста.

*Альтернатива:* сразу добавить `displayplacer`. Отклонено: зависимость без подтверждённой причины; первый прогон бесплатен для публичного репозитория и даёт факт.

### D6. Базовая линия до включения на pull request в `master`

Как D6 `add-windows-e2e-ci`:
1. Workflow с одним `workflow_dispatch`. Прогон `feature/add-macos-e2e-ci` даёт базовую линию по файлам; каждый красный файл разбирается: дефект окружения CI (подпись, экран, права TCC, время старта) — правка workflow; дефект обвязки или теста — правка `integration_test/`; дефект приложения — отдельная задача или change с воспроизведением в модульном или виджет-тесте.
2. После двух прогонов `workflow_dispatch` подряд без `FAILED` добавляется `pull_request: branches: [master]` (задача 5.1); сценарий «Выпуск запускает macOS-приёмку» становится проверяемым.

Скрытие падений (`continue-on-error`, список известных падений в раннере) не вводится. Пропуск теста только в CI — решение о поведении с причиной в самом тесте (`skip:` с issue) и только по решению пользователя.

Отличие от Windows: на macOS уже есть локальная приёмка в `release/*`. CI-прогон её дополняет и в этом change не заменяет (Q5): `test:e2e:app:dart-agent` и `test:e2e:app:embedded` пишут отчёты для `parity` и в CI не идут.

### D7. Сторож

- «Джобов на macOS нет» → **«macOS-джобы только в app-e2e-macos.yml»**: для `ci.yml` прежние проверки (все `runs-on` — `ubuntu-latest`, джобы `scope`, `checks`, `site`, `parity`, `ci`); для остальных `.github/workflows/*.yml`, кроме `app-e2e-macos.yml`, `runs-on` без `macos`. Имя меняется, потому что прежнее стало бы ложным; на него ссылаются спека (сценарий заменяется этой дельтой), `testing.md` §74 и README сторожа (задачи 6.x). Сценарий дельты `add-windows-e2e-ci` с прежним именем теста заменяется этой дельтой при архивации (Context).
- Новый тест **«macOS-приёмка не идёт на pull request в develop»**: `app-e2e-macos.yml` существует; в `on:` есть `workflow_dispatch`, нет `push` и `schedule`, других событий, кроме `pull_request`, нет; `pull_request`, если есть, — только `branches: [master]`; все `runs-on` начинаются с `macos-`; есть шаг с `test:e2e:app:macos`; есть проверка `^FAILED integration_test/` (второй рубеж D2 — без неё зелёный шаг при упавших файлах возможен).
- Разбор `on:` и `runs-on` из Windows-теста выносится в закрытую функцию файла теста (`_acceptanceWorkflow(file)` → события, ветки `pull_request`, `runs-on`, строки), которую вызывают оба теста. Имя, утверждения и поведение Windows-теста не меняются. Это не «абстракция на вырост»: второй потребитель появляется в этом же change, а копия разбора разошлась бы при первой правке.
- `app_e2e_plan_test.dart`: случай `flutterTestArgs(…, 'macos', e2eDartExecutable('/repo', windows: false))` — `-d macos` и путь на `.fvm/flutter_sdk/bin/dart`. Тест характеризационный и зелёный сразу: код раннера не меняется (§1 `testing.md`, исключение (а)).
- Новое правило в `rules.dart` не нужно: новых пакетов и импортов между пакетами нет. Allowlist-ы не меняются.

### D8. Шаг `prepare` не меняется

На macOS работает та же ветка, что на Linux: `PUB_CACHE` от `setup-dart` или `$HOME/.pub-cache/bin`; кэш с ключом `fvm-${{ runner.os }}-…` не смешивается с Linux и Windows. Генерация кода (`build_runner`) идёт под `/bin/sh`. Если первый прогон покажет обратное — минимальная правка `prepare` по `runner.os` с проверкой зелёного `ci.yml` (как задача 3.1 `add-windows-e2e-ci`). CocoaPods и Xcode есть на образе `macos-*`; `pod install` делает `flutter build`.

### D9. Документы и процесс

Нормы процесса — в `AGENTS.md` §21; предлагаемый текст (задача 6.4, только после явного одобрения пользователя):
- «Ветка `release/<version>` — исключение»: «…полный `melos run check` и приёмку на macOS `test:e2e:app:*` (см. ниже), без отдельной просьбы; Windows-приёмку и macOS-приёмку против scripted-агента выполняет CI» (Q5, решение: локальная приёмка на macOS остаётся обязательной до двух выпусков с зелёной macOS-приёмкой в CI; её замена — отдельная правка §21);
- «Прогон на реальном устройстве или симуляторе добавляется только в ветке `release/<version>` как приёмка выпуска: локально на macOS (`test:e2e:app:*`) и в CI на Windows и macOS (`app-e2e-windows.yml`, `app-e2e-macos.yml` на pull request в `master`)»;
- «GitHub CI НЕ ДОЛЖЕН содержать device-, simulator- или macOS-джобов тестов для pull request в `develop`. Приёмка приложения на Windows и macOS идёт отдельными workflow `app-e2e-windows.yml` (`windows-latest`) и `app-e2e-macos.yml` (`macos-*`) — на pull request в `master` и по `workflow_dispatch`; в итоговый статус `ci` они не входят»;
- «В `feature/*` и `hotfix/*` Windows- и macOS-прогон по `workflow_dispatch` МОЖЕТ запускаться по явной просьбе пользователя для разбора; условием merge в `develop` он НЕ ДОЛЖЕН быть».

`docs/architecture/testing.md`: термины (стр. 22), «Где в коде» (стр. 33: `test:e2e:app:macos`, workflow), §5 (стр. 159), §32 (стр. 673), §74 (стр. 1241–1245: имя теста, новое требование; абзац стр. 1283–1292 — macOS-приёмка тем же устройством, почему отдельный файл, D1), «TDD и итерации» (стр. 1614). Норму не пересказывать — ссылка на «Приёмка приложения на macOS в CI».

Продуктовая документация (`docs-writer`, шаг 2а): `apps/codelab_desktop/doc/08-testing.md` (таблица уровней стр. 17, раздел стр. 292, новый раздел «macOS-приёмка в CI» рядом с Windows: скрипт, подпись `FLUTTER_XCODE_*`, экран; таблица проверок стр. 432–437), `apps/codelab_desktop/doc/development.md` (стр. 25), `packages/dart/codelab_architecture_tests/README.md` (стр. 17–18). Правила зон — `apps/codelab_desktop/AGENTS.md` (стр. 85, 132, 266) и `.claude/agents/check-runner.md` (стр. 37: `test:e2e:app:macos` локально только в `release/*` или по указанию оркестратора).

### D10. Что не меняется

- Граф пакетов в `README.md`, ADR-0002: новых пакетов нет; `tool/e2e/` не меняется.
- Web-безопасность пакетов, allowlist зависимостей ядра (PKG-2): не затронуты.
- ACP, permissions, containment: код продукта не меняется; e2e по-прежнему проверяют containment `fs/*` настоящим приложением.
- `ci.yml`, `app-e2e-windows.yml`, `prepare` (D8), защита `develop`.

## Risks / Trade-offs

- **Подпись** (D4) — основной риск первого прогона. Если ad-hoc переопределение не сработает (например, из-за настроек Pods), прогон красный до первого файла; разбор — задача 3.3, без правки `project.pbxproj` без решения пользователя.
- **Экран хоста** (D5) — неизвестен; возможна та же картина, что на Windows (массовые «too small»).
- **TCC и фокус.** Хост GitHub работает под залогиненным пользователем с GUI-сессией, но запуск приложения может упасть на «Failed to foreground app» или запросах доступа (папки, сеть). Тесты используют временные каталоги и фейковые выборщики; сигнал — по файлам в Step Summary. Автоматический повтор упавшего файла не вводится: он скрыл бы гонку.
- **Стоимость и очередь.** Публичный репозиторий — минуты стандартных хостов не тарифицируются; для приватной копии или форка macOS-минуты считаются с множителем ~10× Linux. У бесплатного плана мало одновременных macOS-джобов — прогон может ждать очередь. Поэтому только `workflow_dispatch` и выпуски (D2).
- **Сдвиг `macos-latest`** на новый образ меняет Xcode без коммита в репозитории; диагностика печатает версии, закрепление отклонено (Q3, решение).
- **Журналы публичны.** Временный `CODELAB_HOME`, тестовые токены, артефакты не загружаются, секретов нет. Pull request в `master` из форка идёт событием `pull_request` с токеном только на чтение; `pull_request_target` не используется.
- **Полный прогон `ci.yml`** при правке workflow — ожидаемо (`ci_scope.dart`).
- **Порядок архивации** с `add-windows-e2e-ci` и `align-cross-cutting-specs` (Context).
- **Ссылка на старое имя теста** в дельте `add-windows-e2e-ci` до архивации этого change; снимается архивацией в порядке из Context.

## Open Questions

- **Q1. Стоимость.** Репозиторий публичный, минуты стандартных macOS-хостов бесплатны; ограничение — очередь одновременных macOS-джобов. Достаточно ли `workflow_dispatch` + pull request в `master`, или нужен ещё ручной лимит (например, запуск только из `release/*` по `workflow_dispatch`)? Рекомендация: как у Windows, без дополнительного лимита.
- **Q1, решение (2026-12-05): по рекомендации.** Дополнительного лимита нет: workflow запускают только `workflow_dispatch` и — после шага 2 D6 — pull request в `master` (D2, тест 1.4), как у Windows.
- **Q2. Обязательный статус `master`.** Делать ли `app-e2e-macos` обязательным в защите `master` после шага 2 D6? Рекомендация: да, как Windows (Q2 `add-windows-e2e-ci`); настройку выставляет пользователь.
- **Q2, решение (2026-12-05): по рекомендации.** Статус `app-e2e-macos` становится обязательным в защите `master` после двух зелёных прогонов; настройку выставляет пользователь, исполнитель защиту веток не меняет (задача 5.2). Код и дельта от решения не зависят.
- **Q3. Образ хоста.** `macos-latest` (рекомендация: как `windows-latest`, версии видны в диагностике) или закреплённый `macos-<N>` (предсказуемый Xcode, ручное обновление)? Сторож допускает любой `macos-*`.
- **Q3, решение (2026-12-05): `macos-latest`.** Образ не закрепляется; версии macOS и Xcode печатает шаг диагностики (D2, D5), сдвиг образа — принятый риск («Risks»). Сторож по-прежнему допускает любой `macos-*` (D7).
- **Q4. Режимы `embedded` и `dart` в CI на macOS.** Скрипты уже работают на macOS локально; `embedded` не требует бинаря. Рекомендация: не в этом change; `embedded` — следующим шагом после зелёного scripted, отчёты для `parity` — отдельно.
- **Q4, решение (2026-12-05): по рекомендации.** Ни `embedded`, ни `dart` в CI на macOS — не в этом change: workflow проверяет только scripted-агента (`test:e2e:app:macos`), как в «Не входит» `proposal.md` и Non-Goals. `embedded` — следующим change после зелёного scripted, отчёты для `parity` — отдельно.
- **Q5. Локальная приёмка на macOS в `release/*`.** После шага 2 D6 CI прогоняет scripted-режим на macOS. Оставлять ли локальный прогон именованных scripted-скриптов обязательным? Рекомендация: оставить до двух выпусков с зелёной macOS-приёмкой в CI, затем решить отдельной правкой §21; `dart-agent` и `embedded` локально остаются в любом случае (Q4).
- **Q5, решение (2026-12-05): по рекомендации.** Локальная приёмка на macOS в `release/*` (`test:e2e:app:*`) остаётся обязательной до двух выпусков с зелёной macOS-приёмкой в CI; затем — отдельная правка §21. `dart-agent` и `embedded` локально остаются в любом случае. Текст §21 в D9 (задача 6.4) сохраняет локальную приёмку.
- **Q6. Таймаут.** 120 минут, как у Windows. Сузить после двух прогонов до «длительность × 2»? Рекомендация: да, задачей 4.x, без изменения нормы.
- **Q6, решение (2026-12-05): по рекомендации.** Стартовый `timeout-minutes: 120`; после двух зелёных прогонов (базовая линия) сужается до «длительность × 2» задачей 4.5. Норма спеки от этого не меняется.
- **Q7. Если экран мал.** Предпочтительный вариант D5: (а) смена разрешения в workflow сторонней утилитой; (б) размер окна по экрану в обвязке тестов; (в) другой образ. Решение — после первого прогона.
- **Q7, решение (2026-12-05): после первого прогона.** Вариант выбирается по журналу прогона 3.2 (экран хоста, падения «too small»/«overflowed»); задача 3.3 предлагает пользователю (а), (б) или (в) из D5. Заранее шаг смены разрешения не вводится (D5).
