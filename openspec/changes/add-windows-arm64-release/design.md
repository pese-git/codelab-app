## Context

Состояние `develop` на 2026-12-08 (`9f4bb0a1`, после PR #608). Ветка change — `feature/add-windows-arm64-release`. Объём уточнён пользователем 2026-12-08: CLI `codelab` и агент `codelab-agent` под `windows-arm64` входят в change.

**Выпуск сейчас** (`.github/workflows/release.yml`, change `harden-ci-and-add-release-pipeline`, фаза 2):
- `build-cli` — матрица `linux-x64` (`ubuntu-22.04`), `linux-arm64` (`ubuntu-22.04-arm`), `macos-arm64` (`macos-15`), `windows-x64` (`windows-2022`). Шаги:
  - `prepare` с `cache: 'false'`;
  - `fvm dart run melos run build:cli` и `build:agent`;
  - дымовые `--version` и `initialize` (`tool/release/smoke_agent.dart`).

  Для Windows `codelab.exe` и `codelab-agent.exe` уходят без архива в `build-cli-windows-x64`. Архив собирает будущий `sign-windows`.
- `build-desktop` — матрица `macos-universal` (`macos-15`), `windows-x64` (`windows-2022`), `linux-x64` (`ubuntu-22.04`). В шагах Windows путь `apps/codelab_desktop/build/windows/x64/runner/Release` записан литералом: «Проверка каталога Release» и `upload-artifact`.
- Временный шаг «Упаковка MSIX без подписи» (задача 2.9) живёт в `build-desktop` и вызывает `msix:create` без `--architecture`, с `--output-name codelab-app-$VERSION-windows-x64`. Имя артефакта `build-desktop-windows-x64-msix` тоже записано литералом.
- `sign-windows` ещё нет: задача 2.10 ждёт ответа на Q11 о способе Authenticode.
- `checksums` сверяет перечень полноты: `codelab-app-$VERSION-windows-x64.{msix,zip}`, `codelab-cli-$VERSION-windows-x64.zip` и остальные. Выпуск по тегу до фазы 3 закрыт этой проверкой (D8 `harden-…`).
- Ключ кэша `prepare` содержит `runner.arch` (D6 `harden-…`), а выпуск кэш не использует.

**Как собираются `codelab` и `codelab-agent`.** `scripts/build_bin.dart` запускается через `fvm dart run` и вызывает `Platform.resolvedExecutable compile exe …`. Компилирует тот Dart, который исполняет скрипт, то есть Dart SDK внутри Flutter SDK из `.fvmrc`, а не Dart из `setup-dart`. Это прямо записано в doc-комментарии скрипта: «чтобы `Platform.resolvedExecutable` указывал на Dart из SDK проекта». Значит, на ARM-раннере архитектуру CLI определяет тот же выбор Dart SDK, что и у Flutter (факт 2).

**Нативные зависимости** (по `pubspec.yaml` пакетов и приложений, `pubspec.lock`):
- `apps/codelab_cli` зависит от `dart_tui` 3.0.0. Он использует `dart:ffi` и `DynamicLibrary.open('kernel32.dll')` для режима консоли Windows (`lib/src/windows_terminal.dart`). Это FFI к системной библиотеке без собственного нативного кода; `kernel32.dll` есть в системе любой архитектуры. Сборки нативного кода нет, поэтому `dart compile exe` здесь не зависит от тулчейна C.
- `apps/codelab_agent` и библиотечные пакеты `packages/dart/*`, в том числе `codelab_embedded`, `codelab_agent_io`, `codelab_client_io`, нативных зависимостей не имеют. Внешние зависимости — чистый Dart: `args`, `async`, `http`, `yaml`, `yaml_edit`, `crypto`, `fpdart`, `web_socket_channel`, `structured_log` и т. п. Активный change `add-agent-os-secret-backends` может это изменить; его влияние сверяется при его реализации.
- `apps/codelab_desktop` зависит от `pty2` 0.8.1. Это hook сборки (`hook/build.dart`, `native_toolchain_c`, `code_assets`), который компилирует C под цель. Ещё есть плагины Flutter с C++ (`desktop_drop`, `file_selector`, `url_launcher`, `system_theme` и др.). По факту 3 сборка app с ними прошла, но архитектуру собранной библиотеки `pty2` проба отдельно не проверяла.

**Сторож** (`packages/dart/codelab_architecture_tests/test/support/release_workflow.dart`):
- `expectedReleaseNameParts` — фрагменты имён, которые обязан содержать перечень `checksums`;
- `intermediateArtifacts` — артефакты, которые `checksums` не берёт (`build-cli-windows-x64`, `build-desktop-windows-x64` и др.);
- `releaseMsixViolations` — флаги `msix:create`;
- `releaseMsixDryRunViolations` — временный шаг. Правило требует литерал `--output-name codelab-app-$VERSION-windows-x64`;
- правило `runs-on` запрещает только `-latest`.

`ci_scope.dart` для `release.yml` особых правил не имеет: файл под `.github/` даёт полный прогон `ci.yml`.

**Приёмка app** (`app-e2e-windows.yml`) идёт на `windows-latest` x64. Раннер `tool/e2e` путей `build/windows/x64` не содержит (`tool/e2e/app_e2e_plan.dart`, `e2eDartExecutable`).

**App.** `build_info.dart` уже отображает `Abi.windowsArm64` как `arm64`: «О программе» покажет `Windows arm64` без правки кода. `msix_config` архитектуру не задаёт.

**Где сказано «Windows ARM64 получает windows-x64» или подразумевается только x64.** Это перечень правок D12:
- `docs/architecture/proposals/dart-agent-and-clients/12-7-release-and-distribution.md`:
  - §12.7.2 — фраза «Windows на ARM64 получает `windows-x64` (эмуляция)», таблица целей CLI (пять целей, `windows-x64`), раскладка `releases/<version>/` («5 целей», `CodeLab-<version>-windows-x64-setup.exe`);
  - §12.7.5, шаг 1 алгоритма — определение платформы установщиком: для `install.ps1` архитектура не описана;
- `docs/architecture/proposals/dart-agent-and-clients/12-6-cli-desktop-extras.md` §12.6.4, шаг 4 — список `target` самообновления без `windows-arm64`;
- `docs/architecture/testing.md` §74.2 — «`build-cli` (четыре цели D12)», состав `build-desktop`;
- `docs/ops/ci-and-release.md`:
  - строки `build-cli` и `build-desktop`;
  - перечень закреплённых образов;
  - артефакт `build-desktop-windows-x64-msix`;
  - таблица файлов выпуска;
- `apps/codelab_desktop/windows/README.md` — «Сборка в CI», «Сборка MSIX в CI». Строка 51 уже говорит, что на ARM-хосте каталог `arm64`. Локальный `build:windows:msix` на ARM-хосте без `--architecture arm64` ищет каталог `x64`.

В `docs/user/`, `site/src/`, README и `doc/` `apps/codelab_cli` и `apps/codelab_agent` упоминаний архитектуры Windows нет. Кода скриптов установки и самообновления ещё нет (задача 9.4).

**Доказанные факты пробы** перечислены в proposal.md («Why», п. 1–5) со ссылками на прогоны. Ниже на них ссылаются как на «факт N».

## Goals / Non-Goals

**Goals:**
- в выпуске есть нативные arm64 `.zip` и `.msix` app и `.zip` CLI с агентом, подписанные тем же сертификатом, что x64;
- архитектура каждого Windows-бинаря доказывается в журнале, и тихая x64-сборка на ARM-раннере невозможна;
- x64-файлы и их имена не меняются;
- сторож держит новые цели и явную архитектуру `msix:create`.

**Non-Goals:**
- приёмка app на arm64 (D10);
- `.msixbundle` (D5);
- код скриптов установки и самообновления (задача 9.4); здесь меняется только их описание (D12);
- код `lib/`, `scripts/build_bin.dart`, `msix_config`.

## Decisions

### D1. Отдельный change поверх `harden-ci-and-add-release-pipeline`; дельта — ADDED, а не MODIFIED

Capability `release-pipeline` вводит активный change `harden-ci-and-add-release-pipeline`, в `openspec/specs/` её ещё нет. Тексты «Артефакты выпуска» и «Подпись и нотаризация артефактов» ещё будут правиться задачами 2.9 и 2.10 того change.

Этот change добавляет шесть требований, по одному поведению на требование (лимит длины текста `openspec validate --strict`):
- «Цель выпуска windows-arm64»;
- «Проверка архитектуры Windows-бинарей»;
- «Файлы выпуска Windows arm64»;
- «Архитектура пакетов MSIX»;
- «Подпись файлов Windows arm64»;
- «Примечание выпуска об архитектурах Windows».

Они явно дополняют два названных требования: цели, перечень полноты, подпись и примечание.

Альтернативы:
- MODIFIED двух требований с полным текстом — отклонена: копия устареет при первой правке 2.9 или 2.10, и при архивации одна из редакций молча потеряет норму;
- влить работу в `harden-…` — отклонена: тот change почти закрыт и ждёт решений владельца (Q11, Q4b). Новая цель — самостоятельное решение с собственным откатом.

Порядок архивации: `harden-…` раньше этого change (задача 0.2).

### D2. Нативная сборка на `windows-11-arm`; arm64 Dart через `PROCESSOR_ARCHITECTURE=ARM64` на уровне джоба

Flutter 3.47.0 выбирает цель Windows по архитектуре своего Dart-процесса. arm64 Dart он скачивает только при `PROCESSOR_ARCHITECTURE=ARM64`, а шаги Git Bash видят `AMD64` (факт 2). Переменная на уровне джоба доходит до всех шагов, включая composite `prepare`, где идут `fvm install` и первый `flutter pub get`. Так в кэш FVM попадает arm64 Dart SDK. Для app это проверено прогонами 47917730464 и 47920976531 (факт 3).

Норма D12 `harden-…` «нативный раннер, без кросс-компиляции» соблюдается для app и CLI.

Альтернативы:
- **шаги в нативном `pwsh`** — отклонена. Не проверено, какую архитектуру видит `pwsh` на образе и наследуют ли её дочерние процессы Flutter. Пришлось бы переписать `prepare`, общий для всех workflow, на `pwsh`, а сторож разбирает шаги `bash`;
- **переменная на уровне шага** у каждого шага с Flutter или `fvm dart` — отклонена. Шаг легко забыть. Передача `env:` шага в шаги composite action здесь не проверялась;
- **кросс-сборка на x64-хосте** — для app невозможна: у `flutter build windows` во Flutter 3.47.0 нет флага `--target-platform` (факт 2). Для CLI отклонена нормой D12 `harden-…`;
- **другой способ установки Flutter** (сторонний action вместо FVM) — отклонена: второй механизм установки SDK при утверждённом FVM (`AGENTS.md` §4, §20). Проблему выбора Dart он не снимает.

### D3. Расширение матриц `build-desktop` и `build-cli`, а не отдельные джобы

В `include` обеих матриц добавляется цель `windows-arm64` с `os: windows-11-arm`. Обе цели Windows в обеих матрицах получают поле `processor-architecture`: `AMD64` или `ARM64`. В `build-desktop` у них есть ещё поле `arch` (`x64` или `arm64`): каталог `build/windows/<arch>/runner/Release` и значение `--architecture` у `msix:create`.

На уровне джоба — `env: PROCESSOR_ARCHITECTURE: ${{ matrix.processor-architecture }}`:
- у целей `windows-x64` значение `AMD64` равно собственному значению x64-раннера, и поведение сборки не должно меняться. Подтверждение — пробный прогон: PE `0x8664`, манифест `x64` (задача 3.1);
- у целей macOS и Linux поле не задано. Переменная получает пустое значение, а на этих ОС её никто не читает.

Литералы `x64` в шагах Windows заменяются полем матрицы через `env:` шага: в `run:` выражений `${{` нет, правило D4 `harden-…`. Имена артефактов:
- `build-cli-${{ matrix.target }}` — так уже сейчас;
- `build-desktop-${{ matrix.target }}`;
- `build-desktop-${{ matrix.target }}-msix`.

Альтернативы:
- **отдельные джобы `build-desktop-windows-arm64` и `build-cli-windows-arm64`** — отклонена. Они повторили бы шаги Windows. Правила сторожа о `build-desktop` и `build-cli` (временный MSIX, имена, `cache: 'false'`, дымовые проверки) пришлось бы распространять на копии, и правка одного джоба без другого прошла бы незамеченной;
- **выражение `${{ matrix.target == 'windows-arm64' && 'ARM64' || '' }}`** — отклонена. На `windows-x64` оно дало бы пустое `PROCESSOR_ARCHITECTURE`, а эту переменную читают инструменты сборки, например определение хоста MSVC. Последствия пустого значения не проверялись. Явное `AMD64` безопаснее.

Лимиты: у `build-desktop` 60 минут, у `build-cli` 30. `prepare` на arm64 без кэша идёт 11–15 минут, полные длительности не измерены. Если пробный прогон 3.1 покажет запас меньше 15 минут, лимит джоба поднимается, и это записывается в отчёт 3.1. Для `build-cli` это вероятно.

### D4. Архитектура — свойство артефакта: PE `Machine` и `ProcessorArchitecture`

Факт 2 показал, что ошибка архитектуры не роняет сборку: на ARM-раннере тихо выходит x64. Поэтому архитектура проверяется на каждом файле, как `lipo -archs` у macOS (D12 `harden-…`). Шаг `pwsh` читает смещение PE-заголовка (`0x3C`) и поле `Machine`, печатает `<файл>: Machine: 0x<hex>` и сверяет с ожидаемым: `AA64` для arm64, `8664` для x64. Расхождение — `::error::` с именем файла и обоими значениями, выход `1` до загрузки. Способ чтения тот же, что в пробе (`windows-arm64-probe.yml`, шаг «Target architecture of built exe»). Логика одна на оба джоба и пишется одинаково в обоих шагах (§13: отдельный скрипт `tool/` ради двадцати строк не нужен). Если она разойдётся, общий скрипт выносится отдельной задачей.

Что проверяется:
- **`build-desktop`** — каждый `.exe` и `.dll` каталога `Release`:
  - `codelab_desktop.exe`;
  - `flutter_windows.dll` — бинарь движка, его архитектура тоже должна совпасть;
  - DLL плагинов и нативная библиотека `pty2`, собранная hook (`native_toolchain_c`).

  Hook собирает C под цель Flutter, и проверка каждой DLL ловит случай, когда hook собрал x64, а `codelab_desktop.exe` — arm64. Проба этого не проверяла;
- **`build-cli`** — `codelab.exe` и `codelab-agent.exe` до дымовой проверки;
- **после `msix:create`** — пакет открывается как zip, и `ProcessorArchitecture` в `AppxManifest.xml` сверяется с `arch`.

Проверка идёт и для `windows-x64`: смена образа `windows-2022` или Flutter не подменит архитектуру молча.

Альтернатива — `dumpbin /headers`. Отклонена: нужна среда Visual Studio в `PATH`, а чтение PE из `pwsh` от SDK не зависит.

### D5. Имена цели и файлов

- Цель — `windows-arm64`, как у `linux-arm64` и `macos-arm64` и как имя `Abi.windowsArm64`.
- Файлы выпуска:
  - `codelab-app-<v>-windows-arm64.zip`;
  - `codelab-app-<v>-windows-arm64.msix`;
  - `codelab-cli-<v>-windows-arm64.zip` с `codelab.exe` и `codelab-agent.exe`, как x64-архив (D12 `harden-…`).
- Промежуточные артефакты:
  - `build-cli-windows-arm64` — входы `sign-windows`;
  - `build-desktop-windows-arm64` — входы `sign-windows`;
  - `build-desktop-windows-arm64-msix` — временный неподписанный `.msix` до 2.10, в выпуск не идёт.
- x64-имена не меняются.

Примечание выпуска (D14 `harden-…`) в абзаце о форматах Windows добавляет выбор по процессору: `windows-x64` — для процессоров Intel и AMD, `windows-arm64` — для ПК на ARM. Абзац выводится по-прежнему, только если в выпуске есть `.msix` или `.zip`.

Альтернативы:
- `aarch64` — отклонена: в репозитории везде `arm64`;
- **`.msixbundle`** с обеими архитектурами — отложена (Q8). Нужен второй инструмент упаковки (`makeappx bundle`), подпись бандла и отдельная проверка. Поддержку бандлов в пакете `msix` 3.18.0 этот change не проверял. Два файла проще и повторяют схему zip.

### D6. `msix:create` всегда с явным `--architecture`

У `msix` 3.18.0 значение по умолчанию — `x64`, и пакет ищет `build\windows\x64\...` (факт 4). Без флага arm64-цель либо упадёт, либо упакует не тот каталог. Поэтому каждый вызов `msix:create` в `release.yml` передаёт `--architecture "$ARCH"`, где `ARCH` берётся из `matrix.arch` через `env:` шага. Сторож требует флаг у каждого вызова (D11).

Остальные параметры релиза не меняются (D20 `harden-…`): `--build-windows false`, `--sign-msix false`, `--publisher "$MSIX_PUBLISHER"`, `--output-name "codelab-app-$VERSION-$TARGET"`, `--output-path`. Вызов идёт из `apps/codelab_desktop` без `melos exec`. `identity_name`, `Publisher` и `msix_version` у двух архитектур одни.

**Где упаковывается:**
- **до задачи 2.10** — временный шаг в `build-desktop` на раннере своей цели. Для arm64 это `windows-11-arm`, где упаковка проверена (факт 4);
- **после 2.10** — в `sign-windows` из подписанного каталога (D20 `harden-…`), для обеих архитектур на одном хосте (D7). Упаковка arm64-пакета на x64-хосте `windows-2022` не проверена. Упаковка не исполняет содержимое пакета, поэтому ожидается, что она пройдёт; первым это подтверждает пробный прогон после 2.10 (задача 4.3). Если упаковка не проходит — запасной вариант D7.

### D7. Подпись: один `sign-windows` для обеих архитектур

`sign-windows` (`windows-2022`) скачивает:
- `build-desktop-windows-x64` и `build-desktop-windows-arm64`;
- `build-cli-windows-x64` и `build-cli-windows-arm64`.

Для каждой архитектуры он выполняет порядок D20 `harden-…`:
1. Подпись `codelab_desktop.exe`, DLL плагинов (кроме `flutter_windows.dll`), `codelab.exe`, `codelab-agent.exe`.
2. Проверка подписей.
3. Сборка zip app и zip CLI.
4. `msix:create --architecture <arch>`.
5. Подпись и проверка `.msix`, сверка `Publisher`.

Сертификат, секреты, окружение `release` и `id-token: write` (при Q11 (а)) — прежние. Одна точка одобрения окружения на всю подпись Windows (D21 `harden-…`).

Authenticode подписывает файл PE независимо от его архитектуры. Подпись arm64-файлов на x64-хосте ожидается штатной, но в CI она впервые проверяется на первом выпуске по тегу (2.14 `harden-…`). Пробный прогон не подписывает (D21 `harden-…`). До 2.14 владелец может проверить подпись arm64 `.exe` локально по runbook (D25 `harden-…`).

Альтернативы:
- **матрица `sign-windows` по архитектуре** (arm64 на `windows-11-arm`) — запасной вариант, если `msix:create` или `signtool` не работают с arm64 на x64-хосте. Цена: вторая настройка учётных данных подписи и, возможно, второе одобрение окружения. Сколько одобрений даёт матрица в одном окружении, не проверялось;
- **подпись в джобах сборки** — отклонена: секреты вне подписывающих джобов запрещены (D21 `harden-…`, сторож).

### D8. `codelab` и `codelab-agent` под `windows-arm64`: предположение с обязательной проверкой

Решение пользователя 2026-12-08: CLI и агент входят в change. `build-cli` получает цель `windows-arm64` на `windows-11-arm` по D3. Скрипты `build:cli` и `build:agent` и `scripts/build_bin.dart` не меняются.

**Предположение.** `dart compile exe` собирает под архитектуру Dart SDK, которым запущен. На `windows-11-arm` с arm64 Dart SDK результат — arm64-бинарь. Прогонами это **не проверено**: проба собирала только app.

**Отличие от app — где берётся Dart.** Нативный arm64 Dart из `setup-dart` (факт 1) для CLI не используется. `build_bin.dart` вызывает `Platform.resolvedExecutable`, а через `fvm dart run` это Dart SDK внутри Flutter SDK из `.fvmrc` (Context). Значит, CLI, как и app, нуждается в `PROCESSOR_ARCHITECTURE=ARM64`: без него Flutter скачает x64 Dart SDK (факт 2), и `dart compile exe` под эмуляцией, вероятнее всего, соберёт x64. Переменная выставляется на уровне джоба `build-cli` тем же полем матрицы (D3). Предупреждения `expected 141, found 138` (факт 5, D9) подтверждают, что версии Dart из `setup-dart` и из Flutter SDK различаются. Это ещё одна причина не компилировать CLI Dart-ом `setup-dart`: бинарь собирался бы не той версией SDK, что закреплена `.fvmrc`.

**Обязательная проверка** — до загрузки артефакта, в `build-cli (windows-arm64)`:
- PE `Machine: 0xAA64` у `codelab.exe` и `codelab-agent.exe` (D4);
- дымовые проверки `codelab --version` и `initialize` агенту по stdio (D12 `harden-…`) на самом ARM-раннере. Они запускают arm64-бинари нативно, в том числе инициализацию `dart_tui` и встроенного агента.

Если проверка покажет x64 и при `PROCESSOR_ARCHITECTURE=ARM64`, джоб красный (D4). Причина и решение записываются в этот D, и меняется только способ выбора Dart. Например, вызывается `dart.exe` из `.fvm/flutter_sdk/bin/cache/dart-sdk/bin/` с проверкой его архитектуры; цель и имена остаются.

**Нативные зависимости CLI и агента** (Context). У `codelab_agent` и встроенного агента (`codelab_embedded` и пакеты `codelab_agent_*`) их нет — чистый Dart, сборке под arm64 ничего не мешает. У `codelab` — `dart_tui` с FFI к `kernel32.dll` (`SetConsoleMode`): сборке не мешает, работа на ARM-консоли проверяется дымовой проверкой только в части `--version`, а raw-режим TUI — ручным чек-листом 6.1. `pty2` — зависимость только app (терминал app), не CLI.

**Эмуляция x64 на ARM** больше не нужна ни app, ни CLI. x64-файлы на ARM-ПК по-прежнему запускаются там, где Windows эмулирует x64. Этот change не утверждает, на каких версиях Windows это так (Q7).

**Распространение CLI.** Новая цель видна контрактам, которых в коде ещё нет. Их описание правится в D12:
- список `target` самообновления (§12.6.4, шаг 4);
- определение платформы в `install.ps1` (§12.7.5, шаг 1).

Урок факта 2 применим и к установщику: PowerShell под эмуляцией x64 видит `PROCESSOR_ARCHITECTURE=AMD64`. Поэтому `install.ps1` ДОЛЖЕН определять архитектуру ОС, а не своего процесса. Конкретный способ сверяется с документацией Windows/.NET при реализации 9.4. Самообновление выбирает `target` по `Abi.current()` запущенного бинаря, поэтому x64-CLI, однажды поставленный на ARM-ПК, продолжит обновляться x64-артефактом. Переход на arm64 — переустановка (Q10).

### D9. Предупреждения `Can't load Kernel binary`

Факт 5: шесть строк `Invalid kernel binary format version (expected 141, found 138)` в `prepare` и при вызовах `fvm dart`/`flutter`, сборка не падала. Рабочая гипотеза, не проверенная:
- VM Dart из `setup-dart` (формат 141) загружает snapshot, собранный Dart из Flutter SDK (формат 138), или наоборот, например snapshot пакета в `.dart_tool` или глобальной активации `fvm`;
- `pub` после отказа пересобирает snapshot, поэтому ошибки нет.

Почему это проявилось только на arm64, неизвестно.

Решение в этом change:
- **не подавлять.** Строка остаётся в журнале;
- **диагностика.** В `build-desktop` и `build-cli` для целей Windows печатаются `dart --version` (из `setup-dart`) и `fvm dart --version` (из Flutter), а в отчёт пробного прогона 3.1 записывается число предупреждений по джобам;
- **не блокировать.** Архитектуру артефактов доказывает D4, а версию CLI и агента — дымовая проверка. Компиляция идёт Dart из Flutter SDK (D8).

Если разбор покажет, что артефакт собирается не тем Dart или snapshot кешируется между SDK, исправление идёт отдельным change. Кандидаты — закрепить `sdk:` у `setup-dart` на версию Dart из `.fvmrc` или вызывать `fvm` не через глобальную активацию. Оба меняют `prepare` для всех workflow, поэтому в этот change не входят (Q4).

### D10. Приёмка app на arm64 не входит

`app-e2e-windows.yml` остаётся на `windows-latest` x64. Технических препятствий в раннере нет: путей `x64` в `tool/e2e` нет, а `flutter test -d windows` собирает под архитектуру хоста, если выставлен `PROCESSOR_ARCHITECTURE=ARM64`. Не входит по трём причинам:
- новый обязательный статус ruleset `master` (D27 `harden-…`) — решение владельца;
- около часа ARM-минут на каждый pull request в `master`;
- приёмка release-сборки и сейчас не идёт: приёмка — debug, Risks `harden-…`.

Для CLI нативную работу на arm64 частично покрывают дымовые проверки D8. До решения Q9 нативные arm64-сборки проверяются пробным прогоном (D4, D8) и ручным чек-листом на ARM-ПК перед первым выпуском с arm64-файлами (задача 6.1).

### D11. Сторож

Правки `test/support/release_workflow.dart` и `release_workflow_test.dart`. Негативные случаи — на временных файлах, как у существующих правил.

1. **Перечни.** `expectedReleaseNameParts` дополняется `windows-arm64.msix`, `codelab-app-$VERSION-windows-arm64.zip` и `codelab-cli-$VERSION-windows-arm64.zip`. `intermediateArtifacts` дополняется `build-cli-windows-arm64` и `build-desktop-windows-arm64`.
2. **`msix:create`** (`releaseMsixViolations`, `releaseMsixDryRunViolations`):
   - каждый вызов содержит `--architecture` со значением из переменной шага, которая берётся из `matrix.arch`;
   - `--output-name` — `codelab-app-$VERSION-$TARGET` с `TARGET` из `matrix.target` или прежний литерал `…-windows-x64`.
3. **Новое правило «Windows arm64 в сборке (D3, D4, D8)»** — для джобов `build-desktop` и `build-cli`:
   - в `include` матрицы есть `target: windows-arm64` с `os: windows-11-arm` и `processor-architecture: ARM64`; у `build-desktop` ещё `arch: arm64`;
   - у целей `windows-x64` — `processor-architecture: AMD64`;
   - на уровне джоба `PROCESSOR_ARCHITECTURE` берётся из `matrix.processor-architecture`;
   - есть шаг Windows с проверкой поля `Machine`: он содержит `AA64` и `8664`;
   - в шагах `build-desktop` нет литерала `build/windows/x64`.

   Как разбирать `include` построчным помощником `workflow_lines.dart`, решает исполнитель. Если помощник не видит матрицы, он расширяется в той же задаче без изменения существующих проверок.

Не меняются:
- `rules.dart` и `pubspec_allowlist_test.dart`: пакетов и зависимостей нет;
- `ci_scope.dart` и `ci_scope_test.dart`: `.github/**` уже даёт полный прогон, правило «macOS только в приёмке и выпуске» новые цели не касается;
- `workflow_hygiene_test.dart`. Удаление `windows-arm64-probe.yml` его не ломает: тест перебирает существующие файлы. Метку `windows-11-arm` правило `-latest` пропускает;
- `release_smoke_test.dart` и `tool/release/smoke_agent.dart`: дымовая проверка от архитектуры не зависит.

### D12. Документы

- **`12-7-release-and-distribution.md`** (codelab-architect):
  - §12.7.2 — фраза «Windows на ARM64 получает `windows-x64` (эмуляция)» заменяется: app, `codelab` и `codelab-agent` выпускаются нативно под `windows-x64` и `windows-arm64`. В таблицу целей CLI добавляется `windows-arm64` (`windows-11-arm`, Authenticode, `PROCESSOR_ARCHITECTURE=ARM64` из-за выбора Dart SDK во Flutter, D2, D8). Раскладка `releases/<version>/` — «6 целей» и app Windows обеих архитектур. Раздел «App · Windows» уже устарел относительно MSIX (задача 2.15 `harden-…`), эта правка добавляет только архитектуру;
  - §12.7.5, шаг 1 — `install.ps1` определяет архитектуру ОС, а не своего процесса (под эмуляцией x64 процесс видит `AMD64`), `ARM64` → `arm64`; способ сверить при 9.4 (D8);
  - ссылка на этот change.
- **`12-6-cli-desktop-extras.md` §12.6.4, шаг 4** (codelab-architect) — `windows-arm64` в списке `target`; примечание: x64-CLI на ARM-ПК обновляется x64-артефактом, переход — переустановкой (D8, Q10).
- **`docs/architecture/testing.md` §74.2** (codelab-architect) — пять целей `build-cli`, цель `windows-arm64` в `build-desktop`, проверка архитектуры D4, правило сторожа D11.3.
- **`docs/ops/ci-and-release.md`** (docs-writer):
  - строки `build-cli` и `build-desktop`;
  - образы раннеров с `windows-11-arm` и оговоркой о метке без версии образа;
  - имена промежуточных артефактов;
  - таблица файлов выпуска;
  - разбор сбоя «проверка `Machine`».
- **`apps/codelab_desktop/windows/README.md`** (docs-writer):
  - «Сборка в CI» и «Сборка MSIX в CI» для двух архитектур;
  - на ARM-хосте локальный `build:windows:msix` требует `--architecture arm64`;
  - какой файл выпуска выбрать.
- **README сторожа** (docs-writer) — правило D11.3.
- **Не меняются:** `docs/user/`, `site/`, README и `doc/` `apps/codelab_cli` и `apps/codelab_agent` — архитектура Windows там не упоминается (Context). Новость пишется в `release/*` (§22).

### D13. Пробный workflow удаляется

`windows-arm64-probe.yml` в комментарии называет себя временным, «после ответа удаляется или превращается в change». Ответ получен и записан здесь (proposal.md, «Why»). Файл удаляется в фазе A. Ссылки на его прогоны остаются в документах как источники фактов.

### D14. Что не меняется

- `.github/actions/prepare/action.yml`, `ci.yml`, `app-e2e-*.yml`.
- `tool/ci/`, `tool/e2e/`, `tool/release/`: версия MSIX общая, `release_version.dart` не меняется.
- `scripts/build_bin.dart`, скрипты Melos `build:cli`, `build:agent`, `build:windows`, `build:windows:msix`.
- `apps/codelab_desktop/lib/`, `apps/codelab_cli/`, `apps/codelab_agent/`, `msix_config`.
- Граф пакетов `README.md` и ADR-0002: пакеты не затронуты, направление зависимостей прежнее.

## Risks / Trade-offs

- **arm64-сборки на настоящем ARM-ПК не запускались.** Проба доказала сборку и архитектуру файла app. Дымовые проверки D8 докажут только запуск `codelab --version` и `initialize` агента на ARM-раннере. Не проверены:
  - запуск app;
  - встроенный агент в app;
  - внешний агент из app;
  - терминал `pty2`/ConPTY;
  - `desktop_drop`, `file_selector`, `url_launcher`, `system_theme` во время работы;
  - «О программе» с `Windows arm64`;
  - TUI `codelab` в raw-режиме консоли (`dart_tui`, FFI к `kernel32.dll`).

  Снижение: ручной чек-лист 6.1 до первого выпуска с arm64-файлами. Выпуск остаётся черновиком до ручной проверки (D14 `harden-…`). Если ARM-ПК нет (Q5), arm64-файлы помечаются в примечании как непроверенные на устройстве, или выпуск идёт без них — решение владельца.
- **`dart compile exe` под arm64 не проверен** (D8). Снижение: PE `0xAA64` и дымовые проверки до загрузки; несовпадение делает джоб красным, а не выпуск неверным.
- **`PROCESSOR_ARCHITECTURE=ARM64` для x64-процессов под эмуляцией** (Git Bash, MSBuild, CMake, node actions): переменная говорит им неправду о собственной архитектуре. Сборка app в пробе прошла (факт 3), побочные эффекты в других шагах и в `build-cli` не исследованы. Снижение — проверка D4 на каждом файле и журнал пробного прогона.
- **`AMD64` на `windows-x64`** ожидается без эффекта, так как совпадает с собственным значением раннера. Подтверждение — пробный прогон 3.1: PE `0x8664`, манифест `x64`, тот же состав каталога `Release` и те же дымовые проверки.
- **Нативная библиотека `pty2` собирается hook** под цель Flutter. Её архитектуру проба не проверяла. Снижение: D4 проверяет каждую `.dll` каталога `Release`.
- **Упаковка и подпись arm64 на x64-хосте** не проверены (D6, D7). Упаковку проверит пробный прогон после 2.10, подпись — первый выпуск по тегу. Запасной вариант — матрица `sign-windows` (D7).
- **Тихая x64-сборка** (факт 2) закрыта проверкой D4 и правилом сторожа D11.3 для обоих джобов.
- **Предупреждения `Can't load Kernel binary`** (D9) — причина неизвестна. Снижение: диагностика и отчёт. Если разбор покажет влияние на артефакт — отдельный change.
- **Метка `windows-11-arm` не закрепляет образ.** Проба шла на `windows-11-vs2026-arm64`, и GitHub может сменить образ под меткой. Требование «образ с явной версией» (`harden-…`, «Workflow выпуска») метка формально проходит: в ней есть версия ОС. Но смена Visual Studio или SDK под ней возможна без коммита. Других меток Windows arm64 этот change не проверял (Q3). Снижение: пробный прогон перед каждым выпуском показывает сдвиг, а D4 ловит смену архитектуры.
- **Время и стоимость.** Теперь два ARM-джоба, каждый с `prepare` 11–15 минут без кэша. Полные длительности не измерены (отчёт 3.1). Для публичного репозитория раннер бесплатен (факт 1), условия для приватного не проверены (Q2). Выпуск ждёт самый медленный джоб сборки.
- **Переход пользователя с x64-MSIX на arm64-MSIX.** Идентичность пакета включает архитектуру, а семейство пакета — нет. Как Windows ведёт себя при установке arm64-пакета той же версии поверх x64-пакета (замена, отказ, установка рядом) и сохраняются ли данные пакета, не проверено (Q6). Снижение: пункт чек-листа 6.1 и инструкция в README и примечании по его итогам.
- **x64-CLI, уже стоящий на ARM-ПК,** самообновлением на arm64 не перейдёт (D8, Q10). Пока самообновления нет, риск относится к будущей задаче 9.4.
- **Windows 10 на ARM.** Поддержка нативных arm64-сборок Flutter и Dart там не проверена (Q7). Документы называют Windows 11.
- **Отмена, гонки и повтор** выпуска не меняются: новые джобы матриц — ещё два параллельных входа `checksums`. Одноимённые файлы двух артефактов — уже ошибка (D13 `harden-…`), а имена arm64 не пересекаются с x64.
- **Безопасность.** Секретов, прав и окружений не добавляется. arm64-сборки, как и x64, идут без кэша (`cache: 'false'`). Подписывающий джоб прежний. ACP, разрешения, containment, данные пользователя, allowlist ядра (PKG-2) и web-безопасность не затрагиваются: код продуктов и зависимости не меняются.

## Open Questions

- **Q2. Приватный репозиторий.** Если репозиторий станет приватным, условия и стоимость минут `windows-11-arm` не проверены. Устраивает ли владельца зависимость выпуска от этого раннера?
- **Q3. Метка без версии образа.** Принять `windows-11-arm` как единственную проверенную метку (риск выше) или сначала поискать метку с закреплённым образом?
- **Q4. Предупреждения Kernel binary.** Принять как неблокирующие с диагностикой (D9) или до merge разобрать причину отдельной задачей, возможно с правкой `prepare`?
- **Q5. ARM-ПК для ручной проверки.** Есть ли у владельца ARM-ПК для чек-листа 6.1? Если нет — выпускать arm64-файлы с пометкой «не проверено на устройстве» или не включать их до проверки?
- **Q6. Переход x64-MSIX → arm64-MSIX.** Что обещать пользователю, который уже поставил x64-пакет на ARM-ПК: удалить x64-пакет перед установкой или установка поверх? Ответ — по итогам пункта чек-листа 6.1.
- **Q7. Windows 10 на ARM.** Заявлять поддержку или только Windows 11 на ARM? Рекомендация — только Windows 11, пока не проверено.
- **Q8. `.msixbundle`.** Нужен ли со временем один файл с обеими архитектурами? Рекомендация — нет, пока GitHub Releases — единственный канал (D14 `harden-…`).
- **Q9. Приёмка app на arm64.** Нужна ли со временем `app-e2e-windows-arm64` и статус в ruleset `master`? Рекомендация — решить после первого выпуска с arm64-файлами (D10).
- **Q10. Переход x64-CLI на arm64 при самообновлении.** Оставить переустановку (рекомендация) или задаче 9.4 научить `codelab update` предпочитать архитектуру ОС, а не процесса?

Q1 первой редакции (CLI и агент `windows-arm64`) закрыт решением пользователя 2026-12-08: входят в change (D8).
