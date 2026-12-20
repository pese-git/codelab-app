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
- На момент снимка `sign-windows` отсутствовал. Выбор провайдера (Q11) и реализация подписи теперь относятся к `add-windows-authenticode-signing`.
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

**Приёмка app** (`app-e2e-windows.yml`) идёт на `windows-latest` x64; приёмки на arm64 нет (её вводит D10). Раннер `tool/e2e` путей `build/windows/x64` не содержит (`tool/e2e/app_e2e_plan.dart`, `e2eDartExecutable`).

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
- в выпуске есть ZIP приложения и ZIP CLI с агентом для обеих архитектур Windows в едином режиме подписи по D7;
- архитектура каждого Windows-бинаря доказывается в журнале, и тихая x64-сборка на ARM-раннере невозможна;
- имена x64-архивов сохраняются, публикация MSIX отложена до отдельного решения;
- сторож держит новые цели и явную архитектуру `msix:create`;
- приёмка app на arm64 отдельным workflow `app-e2e-windows-arm64.yml`, включаемая этапами (D10).

**Non-Goals:**
- `.msixbundle` (D5, отклонён по Q8);
- Windows 10 на ARM (Q7);
- код скриптов установки и самообновления (задача 9.4); здесь меняется только их описание (D12);
- код `lib/`, `scripts/build_bin.dart`, `msix_config`.

## Decisions

### D1. Отдельный change поверх `harden-ci-and-add-release-pipeline`; дельта — ADDED, а не MODIFIED

Capability `release-pipeline` вводит активный change `harden-ci-and-add-release-pipeline`, в `openspec/specs/` её ещё нет. Общие требования «Артефакты выпуска» и «Подпись и нотаризация артефактов» остаются в нём. Реализация Authenticode для Windows выделена в `add-windows-authenticode-signing` с отдельным требованием ADDED.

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
- влить работу в `harden-…` — отклонена: новая цель — самостоятельное решение с собственным откатом.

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
- только для `workflow_dispatch` — `build-desktop-${{ matrix.target }}-msix`.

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
  - `codelab-cli-<v>-windows-arm64.zip` с `codelab.exe` и `codelab-agent.exe`, как x64-архив (D12 `harden-…`).
- Промежуточные артефакты:
  - `build-cli-windows-arm64` и `build-desktop-windows-arm64` поступают в выбранный джоб по D7;
  - `build-desktop-windows-arm64-msix` доступен только в пробном прогоне как диагностика.
- Для x64 сохраняются имена двух ZIP. В обоих режимах все четыре архива входят в перечень полноты, `SHA256SUMS` и аттестации.

Примечание выпуска (D14 `harden-…`) в абзаце о форматах Windows добавляет:
- выбор по процессору: `windows-x64` — для процессоров Intel и AMD, `windows-arm64` — для ПК на ARM с Windows 11 (Q7);
- при `unsigned` — явное предупреждение, что файлы Windows не подписаны и Windows может предупредить пользователя.

Публикация MSIX для обеих архитектур отложена решением владельца от 2026-12-20. Решение Q6 о переходе между пакетами приостановлено до пересмотра формата поставки. В примечании нет ссылок на установку MSIX.

Альтернативы:
- `aarch64` — отклонена: в репозитории везде `arm64`;
- **`.msixbundle`** с обеими архитектурами — отклонена решением Q8 (2026-12-08). Нужен второй инструмент упаковки (`makeappx bundle`), подпись бандла и отдельная проверка. Поддержку бандлов в пакете `msix` 3.18.0 этот change не проверял. Два файла проще и повторяют схему zip.

### D6. `msix:create` всегда с явным `--architecture`

У `msix` 3.18.0 значение по умолчанию — `x64`, и пакет ищет `build\windows\x64\...` (факт 4). Без флага arm64-цель либо упадёт, либо упакует не тот каталог. Поэтому каждый вызов `msix:create` в `release.yml` передаёт `--architecture "$ARCH"`, где `ARCH` берётся из `matrix.arch` через `env:` шага. Сторож требует флаг у каждого вызова (D11).

Остальные параметры релиза не меняются (D20 `harden-…`): `--build-windows false`, `--sign-msix false`, `--publisher "$MSIX_PUBLISHER"`, `--output-name "codelab-app-$VERSION-$TARGET"`, `--output-path`. Вызов идёт из `apps/codelab_desktop` без `melos exec`. `identity_name`, `Publisher` и `msix_version` у двух архитектур одни.

Пакеты собираются только в `workflow_dispatch`, в `build-desktop` на раннере своей цели, без секретов и без окружения `release`. Для обеих архитектур используется один доступный пробному прогону `Publisher` или общая заглушка. Сверка архитектуры обязательна и для диагностики. Пакеты остаются артефактами прогона, не попадают в перечень выпуска, суммы и аттестации. На тегах упаковка MSIX не запускается.

### D7. Единый режим Windows для обеих архитектур

Решение владельца 2026-12-20. Для тега режим определяется один раз по проверенной версии и `vars.WINDOWS_SIGNING_MODE` в `verify` родительского workflow. Последующие джобы читают только выход `windows_signing_mode` из `verify`. Неверный или отсутствующий выход блокирует выпуск.

| Запуск | Режим | Джоб |
|---|---|---|
| Тег 0.x, явно `unsigned` | ZIP без подписи Windows | `pack-windows` |
| Любой разрешённый тег, `signed` или пустое значение | Подписанные файлы в ZIP | `sign-windows` |
| Тег с major ≥ 1, явно `unsigned` | Предупреждение и обязательная подпись, включая `1.0.0-rc.1` | `sign-windows` |
| Тег, неизвестное значение | Ошибка до сборки | Ни один |
| `workflow_dispatch` | `dry-run`, пробные ZIP без подписи и публикации, переменная не читается | `pack-windows` |

Каждый из двух джобов на `windows-2022` при выборе получает по два входа на архитектуру. `pack-windows` формирует ZIP приложения и CLI без окружения `release`, секретов подписи и OIDC. Для тега эти ZIP проходят те же проверки полноты и происхождения. Отсутствие сертификата не выбирает `unsigned`. Если подписание ещё не реализовано или завершилось ошибкой, подписанный выпуск блокируется. `checksums` принимает результат только при успехе выбранного джоба и пропуске другого. Ошибка, отмена или подмена результата не допускают публикации.

`sign-windows` (`windows-2022`) скачивает:
- `build-desktop-windows-x64` и `build-desktop-windows-arm64`;
- `build-cli-windows-x64` и `build-cli-windows-arm64`.

Для каждой архитектуры он выполняет порядок D20 `harden-…`:
1. Подпись Authenticode с отметкой RFC 3161 для `codelab_desktop.exe`, DLL плагинов (кроме `flutter_windows.dll`), `codelab.exe`, `codelab-agent.exe`.
2. Проверка подписей.
3. Сборка zip app и zip CLI.

Только `sign-windows` из этих двух джобов получает окружение `release` и доступ к удостоверению издателя, а при выборе OIDC — `id-token: write`. Одна точка одобрения окружения на всю подпись Windows (D21 `harden-…`).

Обе архитектуры подписываются одним сертификатом. На первом подписанном выпуске по тегу владелец проверяет Authenticode для обеих архитектур в рамках приёмки `add-windows-authenticode-signing`. Пробный прогон этот шаг не подтверждает.

Альтернативы:
- **матрица подписи** усложнила бы управление учётными данными и одобрениями. При несовместимости `signtool` с arm64 на x64-хосте потребуется отдельное решение до выпуска;
- **подпись в джобах сборки** — отклонена: секреты вне подписывающих джобов запрещены (D21 `harden-…`, сторож).

#### Выбор Authenticode для обеих архитектур (Q11, 2026-12-20)

Владелец ещё не выбрал способ подписи в [Q11 отдельного change](../add-windows-authenticode-signing/design.md#open-questions). Для решения нужны страна и тип издателя (физическое лицо или организация) и сведения о наличии действующего сертификата. Ключи, пароли и токены для этого не нужны. Совместимость с прежним `Publisher` проверяется при возвращении MSIX.

| Вариант | Когда подходит | Что потребуется в `sign-windows` |
|---|---|---|
| (а) Azure Artifact Signing | Рекомендуется, если издатель проходит [проверку Public Trust](https://learn.microsoft.com/en-us/azure/artifact-signing/quickstart). Для физических лиц доступны США и Канада, для организаций — страны из перечня Microsoft, включая Сингапур. [Basic](https://azure.microsoft.com/en-us/products/artifact-signing/) стоит 9,99 USD в месяц и включает до 5000 подписей. | [GitHub Action на Windows](https://github.com/Azure/artifact-signing-action) с OIDC и `id-token: write`, без постоянного секрета Azure в GitHub. |
| (б) Облачный удостоверяющий центр | Если (а) недоступен, запросить у провайдера подтверждение доступности, подходящего `Subject` и стоимости подписи обеих архитектур. | Например, [DigiCert KeyLocker через KSP](https://docs.digicert.com/en/digicert-keylocker/ci-cd-integrations-and-deployment-pipelines/scripts/github/scripts-for-signing-using-ksp-library-on-github.html) использует API-токен, клиентский сертификат и пароль в окружении `release`. Клиентский сертификат служит для аутентификации, ключ подписи остаётся у провайдера. |
| (в) Локальный `.pfx` с экспортируемым ключом подписи | Не подходит для нового публично доверенного сертификата. [CA/Browser Forum, §6.2.7.4.2](https://cabforum.org/working-groups/code-signing/requirements/) требует аппаратной защиты ключа. | Экспортируемый ключ подписи в GitHub не загружаем. |

При настройке повторно проверить условия провайдера и цены по [инструкции по выпуску](../../../docs/ops/ci-and-release.md#windows-способ-подписи-authenticode). Выбор Q11 нужен для задачи 2.10 `add-windows-authenticode-signing`. Упаковка ZIP без подписи, диагностические MSIX и локальные проверки 2.10 этого change от него не зависят. При возобновлении публикации MSIX [`Subject` должен совпадать с `Publisher`](https://learn.microsoft.com/windows/msix/package/create-certificate-package-signing).

### D8. `codelab` и `codelab-agent` под `windows-arm64`: предположение с обязательной проверкой

Решение пользователя 2026-12-08: CLI и агент входят в change. `build-cli` получает цель `windows-arm64` на `windows-11-arm` по D3. Скрипты `build:cli` и `build:agent` и `scripts/build_bin.dart` не меняются.

**Исходное предположение.** `dart compile exe` собирает под архитектуру Dart SDK, которым запущен. На `windows-11-arm` с arm64 Dart SDK результат — arm64-бинарь. Проба собирала только app. Архитектуру CLI и агента подтвердил прогон 48007614983 (tasks.md, 2.2).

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

Урок факта 2 применим и к установщику: PowerShell под эмуляцией x64 видит `PROCESSOR_ARCHITECTURE=AMD64`. Поэтому `install.ps1` ДОЛЖЕН определять архитектуру ОС, а не своего процесса. Конкретный способ сверяется с документацией Windows/.NET при реализации 9.4. Самообновление выбирает `target` по `Abi.current()` запущенного бинаря, поэтому x64-CLI, однажды поставленный на ARM-ПК, продолжит обновляться x64-артефактом. Переход на arm64 — переустановка (Q10, решение 2026-12-08). `codelab update` архитектуру по ОС не выбирает; архитектуру ОС, а не процесса, определяет только `install.ps1` (задача 9.4).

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

**Q4 отложен решением пользователя (2026-12-08): «потом разберём».** Разбор причины в этот change не входит, задачи на него нет. До решения Q4:
- предупреждения остаются неблокирующими;
- диагностика из этого D печатается в каждом прогоне выпуска и приёмки arm64;
- число предупреждений записывается в отчёты 3.1 и 8.4;
- если их число растёт или вместо предупреждения появляется ошибка сборки или приёмки, Q4 поднимается до merge соответствующего этапа. Обхода в workflow нет.

### D10. Приёмка app на arm64 — отдельный workflow `app-e2e-windows-arm64.yml`, этапами по схеме Linux

Решение пользователя по Q9 (2026-12-08): приёмка app на arm64 входит в change. Она устроена по образцу `add-linux-e2e-ci` (D1, D2, D7).

**Отдельный workflow, а не матрица в `app-e2e-windows.yml`** (как D1 `add-linux-e2e-ci`, D1 `add-macos-e2e-ci`):
- у каждой приёмки своя базовая линия, свой момент включения на pull request в `master` и свой статус: красный arm64 не маскирует зелёный x64;
- `app-e2e-windows.yml` и его тест сторожа («Windows-приёмка не идёт на pull request в develop», все `runs-on` — `windows-latest`) не меняются.

**Устройство workflow** — копия `app-e2e-windows.yml` с тремя отличиями:
- `runs-on: windows-11-arm` (Q3);
- на уровне джоба `env: PROCESSOR_ARCHITECTURE: ARM64` (D2). Без него `prepare` поставит x64 Dart SDK, `flutter test -d windows` соберёт x64-приложение, и приёмка тихо пройдёт под эмуляцией (факт 2). Scripted-агент e2e берёт `dart.exe` из того же SDK (`e2eDartExecutable`: `.fvm/flutter_sdk/bin/cache/dart-sdk/bin/dart.exe`), поэтому тоже станет arm64;
- шаг `pwsh` «Архитектура сборки приёмки» после прогона (`if: always()`): поле `Machine` у `apps/codelab_desktop/build/windows/arm64/runner/Debug/codelab_desktop.exe` равно `AA64`. Иначе — `::error::` и красный джоб. Каталог `arm64` и конфигурацию `Debug` выбирает `flutter test -d windows` для arm64-хоста. Точный путь сверяется по журналу первого прогона этапа 2 и фиксируется здесь.

Остальное как в `app-e2e-windows.yml`:
- `prepare` с `link-sdk: 'true'` (D7 `harden-…`);
- шаг смены разрешения экрана. На `windows-11-arm` он не проверялся: проверка — первый прогон этапа 2;
- `tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows` — тот же Melos-скрипт и критерий полной приёмки;
- `permissions: contents: read`, `persist-credentials: false`, concurrency с `run_id` для `workflow_dispatch` (D5 `harden-…`), `timeout-minutes: 120`, без секретов.

**Раннер `tool/e2e` код не меняет.** Прочитано 2026-12-08:
- `tool/e2e/run_app_e2e.dart`, `tool/e2e/app_e2e_plan.dart` и `tool/e2e/ci_run_app_e2e.sh` путей `build/windows/<arch>` не содержат. Раннер вызывает `fvm flutter test <файл> -d windows --dart-define=CODELAB_E2E_DART=<dart>`, а каталог сборки выбирает сам Flutter по архитектуре хоста;
- `apps/codelab_desktop/integration_test/support/e2e_agent.dart` получает Dart через `CODELAB_E2E_DART`, путей сборки тоже нет.

Путь `build/windows/arm64/...` нужен только новому шагу проверки архитектуры в workflow. Неточность в doc-комментарии и тексте usage `run_app_e2e.dart` (`--device <windows|macos>`, без `linux`) к этому change не относится.

**Этапы** (как D7 `add-linux-e2e-ci`). `workflow_dispatch` доступен только для файла из ветки по умолчанию, поэтому приёмка включается этапами через merge:
1. **Этап 1 — pull request в `develop`.** Workflow только с `workflow_dispatch`, тест сторожа, правка «Приёмка app только в своих workflow». Прогона на хосте до merge нет. Это переходное состояние: норма «на pull request в `master`» требования «Приёмка приложения на Windows arm64 в CI» ещё не выполнена, и тест сторожа допускает форму без `pull_request`.
2. **Этап 2 — базовая линия.** `gh workflow run app-e2e-windows-arm64 --ref develop` — только по просьбе пользователя. Нужны **три зелёных прогона подряд** по критерию полной приёмки (`ci_run_app_e2e.sh`). Разбор падений идёт следующими ветками `feature/<имя>` от `develop`. Правки `apps/codelab_desktop/lib/` при этом — отдельные changes. Скрытие падений (`continue-on-error`, автоповтор) не вводится.
3. **Этап 3 — включение на выпуске.** Отдельный pull request в `develop` добавляет `pull_request: branches: [master]`, тест сторожа делает это событие обязательным, документы переходят в конечную редакцию.

Отступление от СЛЕДУЕТ §22 «одна ветка — один change» то же, что у Linux (D7 `add-linux-e2e-ci`): приёмка идёт несколькими ветками `feature/*`. Прогоны `workflow_dispatch` для Windows в `feature/*` §21 допускает по явной просьбе пользователя, а прогон `--ref develop` §21 не ограничивает.

**Статус.** `app-e2e-windows-arm64` не входит в итоговый `ci`, `check` и `fullJobs`. Обязательным в защите `master` его делает пользователь; исполнитель настройки защиты веток не меняет (D27 `harden-…`). О текущем расхождении настроек — раздел «Замеченное расхождение (вне scope)».

**Спека** — D15.

Чек-лист 6.1 сохраняется. Приёмка на раннере использует debug-сборку и scripted-агента, поэтому не проверяет ZIP приложения и CLI из черновика выпуска.

### D11. Сторож

Правки `test/support/release_workflow.dart` и `release_workflow_test.dart`. Негативные случаи — на временных файлах, как у существующих правил.

1. **Перечни.** `expectedReleaseNameParts` содержит ZIP app и CLI для каждой архитектуры. Сторож отклоняет MSIX в составе выпуска, суммы для него, прямую загрузку промежуточных артефактов, независимый выбор режима для arm64 и публикацию при ошибке выбранного джоба D7.
2. **`msix:create`** (`releaseMsixViolations`, `releaseMsixDryRunViolations`):
   - шаги упаковки, проверки и загрузки MSIX допускаются только при `workflow_dispatch` для Windows в `build-desktop`;
   - `--architecture` берётся из `matrix.arch` через `env:`, имя — `codelab-app-$VERSION-$TARGET` с `TARGET` из `matrix.target`.
3. **Новое правило «Windows arm64 в сборке (D3, D4, D8)»** — для джобов `build-desktop` и `build-cli`:
   - в `include` матрицы есть `target: windows-arm64` с `os: windows-11-arm` и `processor-architecture: ARM64`; у `build-desktop` ещё `arch: arm64`;
   - у целей `windows-x64` — `processor-architecture: AMD64`;
   - на уровне джоба `PROCESSOR_ARCHITECTURE` берётся из `matrix.processor-architecture`;
   - есть шаг Windows с проверкой поля `Machine`: он содержит `AA64` и `8664`;
   - в шагах `build-desktop` нет литерала `build/windows/x64`;
   - у шагов проверки PE нет `continue-on-error`, а `if` — только `runner.os == 'Windows'` или `always()`;
   - в `build-desktop` есть шаг, сверяющий `ProcessorArchitecture` манифеста MSIX с `$env:ARCH`.

   Как разбирать `include` построчным помощником `workflow_lines.dart`, решает исполнитель. Если помощник не видит матрицы, он расширяется в той же задаче без изменения существующих проверок.

Не меняются:
- `rules.dart` и `pubspec_allowlist_test.dart`: пакетов и зависимостей нет;
- `ci_scope.dart`: `.github/**` уже даёт полный прогон. `ci_scope_test.dart` меняется только ради приёмки arm64 (D15). Правило «macOS только в приёмке и выпуске» новые цели не касается;
- `workflow_hygiene_test.dart`. Удаление `windows-arm64-probe.yml` его не ломает: тест перебирает существующие файлы. Метку `windows-11-arm` правило `-latest` пропускает;
- `release_smoke_test.dart` и `tool/release/smoke_agent.dart`: дымовая проверка от архитектуры не зависит.

### D12. Документы

- **`12-7-release-and-distribution.md`** (codelab-architect):
  - §12.7.2 — нативные ZIP для обеих архитектур, режимы D7, MSIX только в диагностике, выбор Dart SDK по D2 и D8;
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
- **README сторожа** (docs-writer) — правило D11.3 и тест приёмки arm64 (D15).
- **Решения Q6 и Q7 в пользовательских текстах** (docs-writer):
  - `docs/ops/ci-and-release.md`, `apps/codelab_desktop/windows/README.md` и примечание выпуска (задача 2.7) называют только Windows 11 на ARM;
  - выбор двух ZIP, предупреждение о неподписанных файлах при `unsigned`, отсутствие установщика MSIX.
- **Приёмка arm64** (D10):
  - `docs/architecture/testing.md` §74 (codelab-architect) — абзац о `app-e2e-windows-arm64.yml` по образцу Linux, в редакции этапа 1, затем этапа 3;
  - `docs/ops/ci-and-release.md` (docs-writer) — строка workflow в таблице и команда `gh workflow run`;
  - `AGENTS.md` §21 (codelab-architect, только после одобрения пользователя, на этапе 3) — четвёртый workflow приёмки в перечне.
- **Не меняются:** `docs/user/`, `site/`, README и `doc/` `apps/codelab_cli` и `apps/codelab_agent` — архитектура Windows там не упоминается (Context). Новость пишется в `release/*` (§22).

### D13. Пробный workflow удаляется

`windows-arm64-probe.yml` в комментарии называет себя временным, «после ответа удаляется или превращается в change». Ответ получен и записан здесь (proposal.md, «Why»). Файл удаляется в фазе A. Ссылки на его прогоны остаются в документах как источники фактов.

### D15. Спека приёмки на arm64 — ADDED в `testing-quality`; MODIFIED «Непрерывной интеграции» — при архивации

Требования о приёмке app на Windows и macOS есть в главной спеке `testing-quality`. Требование о Linux и новая редакция «Непрерывной интеграции» с перечнем `app-e2e-windows.yml`, `app-e2e-macos.yml`, `app-e2e-linux.yml` пока живут только в дельтах активных changes: `add-linux-e2e-ci` и `harden-ci-and-add-release-pipeline`, где оба делают MODIFIED «Непрерывной интеграции».

Поэтому этот change, как в D1:
- **ADDED «Приёмка приложения на Windows arm64 в CI»** в `testing-quality`. В требовании названы события, раннер, `PROCESSOR_ARCHITECTURE`, проверка архитектуры и то, что джобы вне `ci.yml`, `ci`, `check` и `fullJobs`. Там же норма о том, что `app-e2e-windows-arm64.yml` — четвёртый workflow, где допустимы тесты app на устройстве. Это явное дополнение перечня «Непрерывной интеграции»;
- **MODIFIED «Непрерывной интеграции» сейчас не делается.** Третья параллельная редакция одного требования в трёх активных changes потеряла бы норму при архивации. Задача 0.4: при архивации, после `add-linux-e2e-ci` и `harden-…`, взять текст из главной спеки и добавить `app-e2e-windows-arm64.yml` в перечень и в сценарий «Приёмка app только в своих workflow».

Сторож:
- новый тест в `ci_scope_test.dart` «Windows arm64-приёмка не идёт на pull request в develop» — по образцу «Linux-приёмка не идёт на pull request в develop»;
- в тесте «Приёмка app только в своих workflow» к исключениям добавляется `app-e2e-windows-arm64.yml`.

### D14. Что не меняется

- `.github/actions/prepare/action.yml`, `ci.yml`, `app-e2e-windows.yml`, `app-e2e-macos.yml`, `app-e2e-linux.yml`.
- `tool/ci/`, `tool/e2e/` (D10), `tool/release/`: версия MSIX общая, `release_version.dart` не меняется.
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

  Снижение:
  - приёмка `app-e2e-windows-arm64.yml` (D10) после этапа 2 покрывает debug-сборку app с scripted-агентом;
  - чек-лист 6.1 владелец выполняет на своём ARM-ПК до публикации выпуска (Q5, решение 2026-12-08). Выпуск остаётся черновиком до ручной проверки (D14 `harden-…`). Выпуска с пометкой «не проверено на устройстве» нет.
- **`dart compile exe` под arm64 не проверен** (D8). Снижение: PE `0xAA64` и дымовые проверки до загрузки; несовпадение делает джоб красным, а не выпуск неверным.
- **`PROCESSOR_ARCHITECTURE=ARM64` для x64-процессов под эмуляцией** (Git Bash, MSBuild, CMake, node actions): переменная говорит им неправду о собственной архитектуре. Сборка app в пробе прошла (факт 3), побочные эффекты в других шагах и в `build-cli` не исследованы. Снижение — проверка D4 на каждом файле и журнал пробного прогона.
- **`AMD64` на `windows-x64`** ожидается без эффекта, так как совпадает с собственным значением раннера. Подтверждение — пробный прогон 3.1: PE `0x8664`, манифест `x64`, тот же состав каталога `Release` и те же дымовые проверки.
- **Нативная библиотека `pty2` собирается hook** под цель Flutter. Её архитектуру проба не проверяла. Снижение: D4 проверяет каждую `.dll` каталога `Release`.
- **Подпись arm64 на x64-хосте** требует проверки при первом подписанном выпуске. При ошибке выпуск останавливается (D7).
- **Тихая x64-сборка** (факт 2) закрыта проверкой D4 и правилом сторожа D11.3 для обоих джобов.
- **Предупреждения `Can't load Kernel binary`** (D9) — причина неизвестна. Снижение: диагностика и отчёт. Если разбор покажет влияние на артефакт — отдельный change.
- **Метка `windows-11-arm` не закрепляет образ.** Проба шла на `windows-11-vs2026-arm64`, и GitHub может сменить образ под меткой. Требование «образ с явной версией» (`harden-…`, «Workflow выпуска») метка формально проходит: в ней есть версия ОС. Но смена Visual Studio или SDK под ней возможна без коммита. Других меток Windows arm64 этот change не проверял. **Принятый риск** (Q3, решение 2026-12-08): метка принимается как есть, образ не закрепляется — как у Linux-приёмки. Сдвиг образа виден по диагностике: строка `Image:` в журнале шага «Set up job» каждого джоба на `windows-11-arm`. Пробный прогон перед каждым выпуском показывает сдвиг, а D4 ловит смену архитектуры.
- **Время и стоимость.** В выпуске два ARM-джоба, каждый с `prepare` 11–15 минут без кэша; ещё около часа ARM-минут — прогон приёмки arm64. Полные длительности не измерены (отчёты 3.1, 8.4). Для публичного репозитория раннер бесплатен (факт 1), условия для приватного не проверены. **Принятый риск** (Q2, решение 2026-12-08): выпуск зависит от раннера `windows-11-arm`, в том числе если репозиторий станет приватным. Стоимость и доступность раннера тогда — ответственность владельца, а не обход в workflow. Выпуск ждёт самый медленный джоб сборки.
- **Переход с x64-MSIX на arm64-MSIX** отложен вместе с публикацией пакетов. До её возвращения потребуется проверить сохранность данных при удалении пакета и пересмотреть Q6.
- **Приёмка arm64 может не стать зелёной быстро.** Шаг смены разрешения экрана, канал окна и плагины на `windows-11-arm` не проверялись. Снижение: этапы D10; до этапа 3 приёмка не обязательна для выпуска, а разбор падений — отдельными ветками и changes.
- **x64-CLI, уже стоящий на ARM-ПК,** самообновлением на arm64 не перейдёт (D8, Q10). Пока самообновления нет, риск относится к будущей задаче 9.4.
- **Windows 10 на ARM.** Поддержка нативных arm64-сборок Flutter и Dart там не проверена. По решению Q7 (2026-12-08) заявляется только Windows 11 на ARM.
- **Отмена, гонки и повтор** выпуска не меняются: результаты Windows поступают в `checksums` через выбранный джоб D7. Одноимённые файлы двух артефактов — уже ошибка (D13 `harden-…`), а имена arm64 не пересекаются с x64.
- **Безопасность.** Секретов, прав и окружений не добавляется. arm64-сборки, как и x64, идут без кэша (`cache: 'false'`). Для подписи обеих архитектур применяется единая политика родительского change. ACP, разрешения, containment, данные пользователя, allowlist ядра (PKG-2) и web-безопасность не затрагиваются: код продуктов и зависимости не меняются.

## Open Questions

- **Q2. Приватный репозиторий.** Если репозиторий станет приватным, условия и стоимость минут `windows-11-arm` не проверены. Устраивает ли владельца зависимость выпуска от этого раннера?
- **Q3. Метка без версии образа.** Принять `windows-11-arm` как единственную проверенную метку (риск выше) или сначала поискать метку с закреплённым образом?
- **Q4. Предупреждения Kernel binary.** Принять как неблокирующие с диагностикой (D9) или до merge разобрать причину отдельной задачей, возможно с правкой `prepare`?
- **Q5. ARM-ПК для ручной проверки.** Есть ли у владельца ARM-ПК для чек-листа 6.1? Если нет — выпускать arm64-файлы с пометкой «не проверено на устройстве» или не включать их до проверки?
- **Q6. Переход x64-MSIX → arm64-MSIX.** Отложен 2026-12-20 до возобновления поставки MSIX.
- **Q7. Windows 10 на ARM.** Заявлять поддержку или только Windows 11 на ARM? Рекомендация — только Windows 11, пока не проверено.
- **Q8. `.msixbundle`.** Нужен ли со временем один файл с обеими архитектурами? Рекомендация — нет, пока GitHub Releases — единственный канал (D14 `harden-…`).
- **Q9. Приёмка app на arm64.** Нужна ли со временем `app-e2e-windows-arm64` и статус в ruleset `master`? Рекомендация — решить после первого выпуска с arm64-файлами (D10).
- **Q10. Переход x64-CLI на arm64 при самообновлении.** Оставить переустановку (рекомендация) или задаче 9.4 научить `codelab update` предпочитать архитектуру ОС, а не процесса?

Q1 первой редакции (CLI и агент `windows-arm64`) закрыт решением пользователя 2026-12-08: входят в change (D8).

Решения пользователя 2026-12-08 по Q2–Q10:

- **Q2, решение (2026-12-08): да.** Зависимость выпуска от раннера `windows-11-arm` принимается. Риск стоимости и доступности остаётся в «Risks» как принятый.
- **Q3, решение (2026-12-08): да.** Метка `windows-11-arm` принимается как есть. Образ не закрепляется, как у Linux-приёмки. Сдвиг образа виден по строке `Image:` в журнале шага «Set up job» («Risks»).
- **Q4, решение (2026-12-08): отложено («потом разберём»).** Вопрос остаётся открытым. Предупреждения неблокирующие, с диагностикой. Что делать до решения — D9. Отдельной задачи на разбор в этом change нет.
- **Q5, решение (2026-12-08): ARM-ПК есть.** Чек-лист 6.1 выполняет владелец на своём ARM-ПК до публикации выпуска. Вариант «выпуск с пометкой „не проверено“» не нужен («Risks»).
- **Q6, решение (2026-12-08): удалить x64-пакет перед установкой arm64.** Историческое решение. С 2026-12-20 MSIX исключён из примечаний и приёмки выпуска (D5).
- **Q7, решение (2026-12-08): только Windows 11.** Windows 10 на ARM не заявляется (Non-Goals, D5, D12).
- **Q8, решение (2026-12-08): нет.** `.msixbundle` не нужен — отклонённая альтернатива D5.
- **Q9, решение (2026-12-08): приёмка входит, по схеме Linux.** Отдельный workflow `app-e2e-windows-arm64.yml` и три этапа:
  - этап 1 — только `workflow_dispatch` на `windows-11-arm`;
  - этап 2 — базовая линия из трёх зелёных прогонов подряд;
  - этап 3 — отдельным pull request в `develop` добавляется `pull_request: branches: [master]`.

  Статус не входит в итоговый `ci`. Обязательным в защите `master` его делает пользователь (D10, D15; задачи 8.x).
- **Q10, решение (2026-12-08): переустановка.** `codelab update` архитектуру по ОС не выбирает. Задача 9.4 (`install.ps1`) определяет архитектуру ОС, а не процесса (D8, D12).

Открытым остаётся только Q4.

## Замеченное расхождение (вне scope)

По данным пользователя на 2026-12-08 есть расхождение. Исполнитель этого change настройки GitHub не проверял.
- `docs/ops/ci-and-release.md` («Требуемая конфигурация GitHub») пишет, что в `master` обязательны статусы `ci`, `app-e2e-windows`, `app-e2e-macos`, `app-e2e-linux`. Это требуемое состояние D27 `harden-…`.
- Фактически ruleset репозитория `git-flow: master и develop` (id 25658192) требует только `ci`. Классической защиты ветки `master` нет. Это совпадает с «Context» `harden-…` на 2026-12-07: раздельные rulesets — задача владельца 1.19 `harden-…`, она открыта.

Этот change ни документ, ни настройки не правит. Будущий статус `app-e2e-windows-arm64` (D10) обязательным станет только после того, как владелец настроит ruleset `master`. Решить отдельно: выполнить 1.19 `harden-…` или уточнить формулировку `docs/ops/ci-and-release.md`, чтобы требуемое и текущее состояние не читались как одно.
