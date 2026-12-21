## Why

До фазы A выпуск собирал Desktop, CLI и агента для Windows только под x64. На ARM-ПК они требовали эмуляции. Нативная цель снимает эту зависимость.

Пробный workflow `windows-arm64-probe.yml` (PR #608, ветка `feature/windows-arm64-build`) проверил на GitHub Actions сборку **app**. Что доказано прогонами:
1. Раннер `windows-11-arm` (образ `windows-11-vs2026-arm64`) существует, и `dart-lang/setup-dart` ставит на нём нативный Dart `windows_arm64`. Для публичного репозитория раннер бесплатен; условия для приватного не проверялись.
2. Без настройки app тихо собирается под x64 (прогон 47904026352): путь `build\windows\x64\...`, PE `Machine: 0x8664`, манифест MSIX `ProcessorArchitecture="x64"`.
   - Почему: Flutter 3.47.0 выбирает цель Windows только по архитектуре своего Dart-процесса, флага `--target-platform` для Windows у него нет.
   - arm64 Dart Flutter скачивает (`bin/internal/update_dart_sdk.ps1`), только если `$env:PROCESSOR_ARCHITECTURE -eq "ARM64"`. Шаги в Git Bash работают как x64 под эмуляцией и видят `AMD64`.
3. С `env: PROCESSOR_ARCHITECTURE: ARM64` на уровне джоба (прогоны 47917730464, 47920976531) Flutter скачал `dart-sdk-windows-arm64.zip`. `flutter build windows --release` собрал `build\windows\arm64\runner\Release\codelab_desktop.exe` с PE `Machine: 0xAA64`, нативные плагины собрались без ошибок.
4. `msix` 3.18.0 по умолчанию берёт `architecture = x64` и ищет `build\windows\x64\...`. С `--build-windows false --architecture arm64` пакет собирается с `ProcessorArchitecture="arm64"`.
5. В журнале arm64-прогонов шесть раз встретилось `Can't load Kernel binary: Invalid kernel binary format version (expected 141, found 138)`. Сборку это не ломало, причина не выяснена.

Сборку CLI и агента на ARM подтвердил прогон фазы A (tasks.md, 2.2).

## What Changes

- **Новая цель `windows-arm64` для app, CLI и агента** — нативный раннер `windows-11-arm`, без кросс-компиляции:
  - app — в матрице `build-desktop` (D2, D3);
  - `codelab` и `codelab-agent` — в матрице `build-cli` (D8).

  Обе матрицы выставляют `PROCESSOR_ARCHITECTURE=ARM64` на уровне джоба. Для app это доказано (факт 3). Для CLI это нужно потому, что `build:cli`/`build:agent` (`scripts/build_bin.dart`) компилируют тем Dart, который запустил скрипт, — `fvm dart` из Flutter SDK, а не Dart из `setup-dart` (D8). Цель `windows-x64` получает из той же матрицы своё значение `AMD64`. Пути и имена артефактов берутся из матрицы, а не из литерала `x64`.
- **Доказательство архитектуры — свойство артефакта** (D4), как `lipo -archs` у macOS. До загрузки артефакта шаг читает поле `Machine` PE-заголовка и сверяет его с целью: `0xAA64` для arm64, `0x8664` для x64. Проверяются:
  - каждый `.exe` и `.dll` каталога `Release` app, включая нативную библиотеку `pty2`, которую собирает hook;
  - `codelab.exe` и `codelab-agent.exe`;
  - в пробном прогоне у диагностических `.msix` — `ProcessorArchitecture` в `AppxManifest.xml`.

  Тихая x64-сборка на ARM-раннере делает джоб красным. Дымовые проверки CLI и агента (`--version`, `initialize`) идут на самом ARM-раннере, то есть запускают arm64-бинари.
- **Файлы выпуска** (D5). Для arm64 к двум x64-архивам добавляются `codelab-app-<версия>-windows-arm64.zip` со всем каталогом `Release` и `codelab-cli-<версия>-windows-arm64.zip` с `codelab.exe` и `codelab-agent.exe`. Четыре ZIP обязательны в перечне полноты, `SHA256SUMS` и аттестациях.
- **Подпись Windows** (решение владельца 2026-12-20, D7). Только для проверенной версии 0.x допускается явный `vars.WINDOWS_SIGNING_MODE=unsigned`. По умолчанию подпись обязательна. С major 1, включая `1.0.0-rc.1`, пропуск подписи запрещён. Оба варианта едины для x64 и arm64. Ошибка подписи останавливает выпуск.
- **MSIX** (D6). Публикация отложена до отдельного решения. Только `workflow_dispatch` проверяет упаковку неподписанных пакетов с явным `--architecture`, отдельно от файлов выпуска.
- **Примечание выпуска** (D5) указывает архитектуру ZIP и предупреждает, если файлы Windows не подписаны.
- **Сторож** (D11), правки `test/support/release_workflow.dart`:
  - перечень полноты и промежуточные артефакты;
  - `--architecture` и имя `.msix` по цели;
  - новое правило целей `windows-arm64` в `build-desktop` и `build-cli`: раннер, `PROCESSOR_ARCHITECTURE` из матрицы, проверка PE, нет литерала `build/windows/x64` в шагах.
- **Диагностика** предупреждений `Can't load Kernel binary` (D9): версии Dart из `setup-dart` и из Flutter печатаются в журнал. Предупреждения не подавляются.
- **Приёмка app на arm64** (D10, D15; решение Q9 2026-12-08) — новый workflow `.github/workflows/app-e2e-windows-arm64.yml` по схеме Linux-приёмки (`add-linux-e2e-ci`, D1, D2, D7). Устройство:
  - `windows-11-arm`, `PROCESSOR_ARCHITECTURE=ARM64` на уровне джоба;
  - тот же `test:e2e:app:windows` через `tool/e2e/ci_run_app_e2e.sh`;
  - проверка `Machine: 0xAA64` у сборки приёмки.

  Включается этапами:
  1. только `workflow_dispatch`;
  2. базовая линия — три зелёных прогона подряд;
  3. отдельным pull request в `develop` добавляется `pull_request: branches: [master]`.

  Статус `app-e2e-windows-arm64` не входит в итоговый `ci`. Обязательным в защите `master` его делает пользователь. Сторож — новый тест «Windows arm64-приёмка не идёт на pull request в develop» и исключение в «Приёмка app только в своих workflow». Код раннера `tool/e2e` не меняется: путей `build/windows/<arch>` в нём нет.
- **Пробный workflow `windows-arm64-probe.yml` удаляется** (D13).
- **Документы** (D12):
  - `12-7-release-and-distribution.md` — §12.7.2 (нативный `windows-arm64` для app, CLI и агента; таблица целей; раскладка «6 целей»), §12.7.5 (определение архитектуры в `install.ps1` — по ОС, а не по процессу под эмуляцией);
  - `12-6-cli-desktop-extras.md` §12.6.4 — цель `windows-arm64` в списке артефактов самообновления;
  - `docs/architecture/testing.md` §74 (приёмка arm64) и §74.2 (выпуск);
  - `AGENTS.md` §21 — четвёртый workflow приёмки, только после одобрения пользователя, на этапе 3;
  - `docs/ops/ci-and-release.md`;
  - `apps/codelab_desktop/windows/README.md`;
  - README сторожа.

  В `docs/user/`, `site/`, README и `doc/` `apps/codelab_cli` и `apps/codelab_agent` архитектура Windows не упоминается — правок там нет.

## Не входит

- **Настройка защиты `master`.** Статус `app-e2e-windows-arm64` обязательным делает пользователь, исполнитель rulesets не меняет. Расхождение `docs/ops/ci-and-release.md` с текущим ruleset — design.md, «Замеченное расхождение (вне scope)».
- **Изменения `app-e2e-windows.yml`:** x64-приёмка остаётся на `windows-latest`. e2e-тесты CLI в CI остаются в `ci.yml` на `ubuntu-latest`.
- **`.msixbundle`** с обеими архитектурами в одном файле — отклонён (D5, решение Q8).
- **Windows 10 на ARM** — не заявляется (решение Q7).
- **Разбор предупреждений `Can't load Kernel binary`** — отложен (решение Q4, D9).
- **Скрипты установки** `install.sh`/`install.ps1` и самообновление CLI (`codelab update`): кода ещё нет (задача 9.4, §12.6.4, §12.7.5). Change только правит их описание в §12.6.4 и §12.7.5.
- **Изменения кода** `apps/codelab_desktop/lib/`, `apps/codelab_cli/`, `apps/codelab_agent/`, `msix_config`, `scripts/build_bin.dart`, `.github/actions/prepare/action.yml`, `ci.yml`, существующих `app-e2e-*.yml`, `tool/ci/`, `tool/e2e/`, `tool/release/`. Сведения «О программе» уже показывают `Windows arm64` по `Abi.windowsArm64` (`build_info.dart`).
- **Новость сайта:** её пишут в `release/*` (§22).

## Влияние на пользователя

- На ARM-ПК с Windows 11 пользователь распаковывает ZIP для `windows-arm64`. Для x64 доступны ZIP с прежними именами.
- В неподписанных предварительных выпусках возможны предупреждения Windows. Контрольные суммы и аттестации доступны для обоих вариантов.
- Установочные пакеты MSIX не публикуются.
- Поддерживается только Windows 11 на ARM (решение Q7).
- Внешний агент, которого app запускает процессом, может быть любой архитектуры: ACP по stdio от архитектуры не зависит.

## Риски (подробно — design.md, «Risks / Trade-offs»)

- Запуск arm64-сборок на настоящем ARM-ПК не проверялся. Не проверены app, встроенный агент, терминал ConPTY (`pty2`), плагины, `codelab` с TUI (`dart_tui` через FFI к `kernel32.dll`). Снижение — приёмка arm64 (D10) и чек-лист 6.1 на ARM-ПК владельца до публикации (решение Q5).
- Проверка на раннере (задачи 2.2 и 8.5) не заменяет приёмку на ARM-ПК.
- Подпись arm64-файлов на `windows-2022` проверяется при первом подписанном выпуске (D7).
- Причина предупреждений `Can't load Kernel binary` не выяснена.
- Метка `windows-11-arm` не закрепляет версию образа.
- Время и стоимость: `prepare` на arm64 идёт 11–15 минут, выпуск собирается без кэша, ARM-джобов в выпуске два, плюс около часа на приёмку. Полные длительности не измерены. Условия для приватного репозитория не проверены — принятый риск (решение Q2). Метка образа без версии — тоже принятый риск (решение Q3).

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `release-pipeline` — ADDED «Цель выпуска windows-arm64», «Проверка архитектуры Windows-бинарей», «Файлы выпуска Windows arm64», «Архитектура пакетов MSIX», «Подпись файлов Windows arm64», «Примечание выпуска об архитектурах Windows». Capability вводит change `harden-ci-and-add-release-pipeline`; этот change архивируется после него (D1).
- `testing-quality` — ADDED «Приёмка приложения на Windows arm64 в CI» (D15). MODIFIED «Непрерывной интеграции» (четвёртый workflow приёмки в перечне) вносится при архивации, после `add-linux-e2e-ci` и `harden-…`: оба сейчас правят это требование.

## Impact

- **CI:**
  - меняется `.github/workflows/release.yml` — матрицы сборки, выбор `pack-windows` или `sign-windows`, `checksums` и примечание `publish`.
  - новый `.github/workflows/app-e2e-windows-arm64.yml` (этапами, D10);
  - удаляется `.github/workflows/windows-arm64-probe.yml`;
  - файлы `.github/` дают полный прогон `ci.yml` — ожидаемо.
- **Сторож.** Меняются `packages/dart/codelab_architecture_tests/test/support/release_workflow.dart` и `release_workflow_test.dart`; возможно, `test/support/workflow_lines.dart` (разбор `matrix.include`). `ci_scope_test.dart` получает тест arm64-приёмки и исключение в «Приёмка app только в своих workflow» (D15). Не меняются `rules.dart`, `pubspec_allowlist_test.dart`, `workflow_hygiene_test.dart`.
- **Пакеты и граф** в `README.md` не меняются (ADR-0002 не затронут).
- **ACP, разрешения, containment, данные пользователя, allowlist ядра (PKG-2), web-безопасность** не затрагиваются.
- **Зависимость от changes.** Общую политику Windows задаёт `harden-ci-and-add-release-pipeline`. Для упаковки ZIP и пробного MSIX выбор провайдера Q11 не требуется. Для подписанного выпуска нужна задача 2.10 отдельного change `add-windows-authenticode-signing`.
