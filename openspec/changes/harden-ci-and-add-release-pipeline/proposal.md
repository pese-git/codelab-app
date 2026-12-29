## Why

**Итог на 2026-12-21.** [CodeLab v0.1.1](https://github.com/pese-git/codelab-app/releases/tag/v0.1.1) стал первым выпуском через `release.yml`. В [отчёте](release-0.1.1.md) приведены результаты проверки 13 файлов и их происхождения. Ручная приёмка готовых сборок остаётся открытой (2.14).

### Исходное состояние на 2026-12-07

Проверка кода в CI уже работает: `ci.yml` проверяет затронутое на pull request и всё — на push, ночью и по запросу. Приёмка app на Windows, macOS и Linux идёт на pull request в `master` (`app-e2e-*.yml`). Но до промышленного уровня pipeline «код → релиз» недотягивает в двух местах.

**1. Цепочка поставки CI не закреплена.** Проверено по файлам на 2026-12-07:
- actions подключаются по плавающему тегу (`actions/checkout@v4`, `dart-lang/setup-dart@v1`, `actions/cache@v4`, `actions/setup-node@v4`, `actions/upload-artifact@v4`, `actions/download-artifact@v4`), а не по SHA коммита. Закрепление по SHA отложено решением Q9 change `add-linux-e2e-ci` как «отдельная задача для всех файлов `.github/`» — эта задача здесь;
- `prepare` ставит FVM командой `dart pub global activate fvm` без версии;
- `.github/dependabot.yml` нет;
- `persist-credentials: false` у `actions/checkout` есть только в `app-e2e-linux.yml`;
- группа concurrency `app-e2e-*.yml` — по `github.ref` без `run_id`: два `workflow_dispatch` одной ветки ждут друг друга, и новый запуск вытесняет ожидающий. В `ci.yml` это уже решено;
- шаги хоста (ссылка `.fvm/flutter_sdk` и `flutter doctor`) повторяются в трёх `app-e2e-*.yml`. Критерий сводки раннера выносит в `tool/e2e/ci_run_app_e2e.sh` PR #592 (ещё не влит).

**2. Релизного pipeline нет.** Выпуск 0.1.0 собран вручную: тег `v0.1.0` на `master`, артефактов и установщика нет. Версия записана в семи местах, и их согласованность никто не проверяет:
- `version` в `pubspec.yaml` трёх приложений;
- `msix_version`;
- константы `cliVersion`, `agentVersion`, `embeddedAgentVersion`;
- раздел `CHANGELOG.md`;
- новость сайта.

До выполнения 1.19 общий набор правил для обеих веток требовал только статус `ci`, хотя приёмка app — условие выпуска.

## What Changes

Решения владельца от 2026-12-07 (design.md, D19–D27) включают в охват подпись Developer ID и нотаризацию macOS (ключ API App Store Connect), выбор режима подписи Windows и упаковку ZIP и аттестации происхождения. Учётные данные заводит владелец по runbook `docs/ops/ci-and-release.md` (D25); агенты их не создают.

**Фаза 1 — укрепление существующего CI.** Поставляется независимо от фазы 2.
- Все внешние actions закрепляются по полному SHA с комментарием-тегом (D2). Dependabot обновляет `github-actions` и `npm` в `site/`.
- Версия FVM закрепляется в `prepare`. Версии системных пакетов печатаются в диагностике (D3).
- Права минимальные: у каждого workflow `permissions:` верхнего уровня, права записи — только у названных джобов `release.yml`. У каждого checkout — `persist-credentials: false`, у каждого джоба — `timeout-minutes` (D4).
- В группу concurrency приёмки для `workflow_dispatch` добавляется `run_id` (D5).
- В ключ кэша `prepare` добавляется архитектура раннера (D6).
- Ссылка SDK и `flutter doctor` уходят во вход `link-sdk` у `prepare` (D7).
- Сторож — новый тест `workflow_hygiene_test.dart` (D15).

**Фаза 2 — выпуск по git flow `AGENTS.md` §22.** Новый `.github/workflows/release.yml`:
- **Запуски:** `push` тега `v*` и `workflow_dispatch` — пробный прогон без публикации (D9).
- **Джобы:** `verify` → `build-cli` и `build-desktop` → `sign-macos` и одна из веток Windows (`sign-windows` или `pack-windows`) → `checksums` → `attest` → `publish` (D8, D26).
- **`verify`** до сборки проверяет (D10):
  - тег аннотированный;
  - коммит тега есть в `master`;
  - итоговый `ci` на этом коммите зелёный;
  - версия тега совпадает с версией продуктов.
- **Подпись и упаковка** (D19–D22). Подписывающие джобы работают в защищённом окружении `release`: только теги `v*`, обязательный ревьюер-владелец. Секреты есть только там.
  - macOS (решение 2026-12-21, D19а). Чтобы выпускать предварительные версии до получения сертификата Apple, на тегах `0.x` можно явно задать `vars.MACOS_SIGNING_MODE=unsigned` независимо от Windows. Тогда DMG содержит приложение с подписью ad hoc, все три файла поставляются без Developer ID и нотаризации, а примечание предупреждает о Gatekeeper. По умолчанию и с major 1 (включая `1.0.0-rc.1`) обязательны Developer ID и нотаризация. Ошибка блокирует выпуск, переход к `unsigned` запрещён. Состав файлов, контрольные суммы, аттестации и правила Linux не меняются.
  - Windows (решение 2026-12-20, D20): только для `0.x` на теге можно явно разрешить ZIP без Authenticode через `vars.WINDOWS_SIGNING_MODE=unsigned`. По умолчанию и при major ≥ 1, включая `1.0.0-rc.1`, подпись обязательна. Ошибка подписи блокирует выпуск. Режим общий для всех архитектур, о неподписанных файлах предупреждаем в примечании выпуска. До подключения Authenticode `verify` отклоняет Windows `signed` до сборки, без перехода к `unsigned`.
  - На теге обязательны учётные данные выбранных подписывающих джобов. Пробный прогон всегда идёт без секретов и публикации.
- **Артефакты** (D12, D20):
  - `codelab` и `codelab-agent` для `linux-x64`, `linux-arm64`, `macos-arm64`, `windows-x64` и `windows-arm64`;
  - Windows: CLI и агент — один ZIP с обоими `.exe` на каждую архитектуру;
  - app: macOS `.dmg`, Windows ZIP всего каталога `Release` (D20а), Linux `.tar.gz` и `.deb`. Публикация MSIX отложена до отдельного решения. Только `workflow_dispatch` проверяет упаковку MSIX вне файлов выпуска, `SHA256SUMS` и аттестаций;
  - `SHA256SUMS`.
- **GitHub Release** (D14): черновик с признаком pre-release до 1.0 и телом из `CHANGELOG.md`. Публикует владелец вручную. Канал распространения один — GitHub Releases.
- **Согласованность версии** проверяет `tool/release/release_version.dart` в каждом прогоне `guard` (D11). Правка `CHANGELOG.md` и новостей запускает `guard`.
- Сторож проверяет форму `release.yml`. Правило «macOS только в `app-e2e-macos.yml`» расширяется на `release.yml` (D15).

**Фаза 3** (D26) добавляет аттестации происхождения файлов выпуска через `actions/attest-build-provenance`.

**Настройки GitHub** выполняет владелец по `docs/ops/ci-and-release.md` (D27):
- раздельные rulesets: `develop` — `ci`; `master` — `ci` и четыре `app-e2e-*` (Windows x64 и arm64, macOS, Linux), только merge commit;
- отдельные правила создания и неизменности тегов `v*`;
- окружение `release`.

**Документы.**
- Новый `docs/ops/ci-and-release.md`.
- `docs/architecture/testing.md` §74.
- `12-7-release-and-distribution.md` §12.7.8 и REL-4: независимые исключения для macOS и Windows `0.x` (D19а, D20), поставка ZIP, отложенный MSIX (решение 2026-12-20).
- `AGENTS.md` §22 — после одобрения пользователя.

## Не входит

- Выбор провайдера Authenticode (Q11), реализация и приёмка подписи Windows перенесены в [`add-windows-authenticode-signing`](../add-windows-authenticode-signing/proposal.md). Первый выпуск `0.x` с явным `WINDOWS_SIGNING_MODE=unsigned` и архивация этого change не требуют подключения провайдера.
- Публикация сайта в Harbor перенесена в [`add-site-harbor-deployment`](../add-site-harbor-deployment/proposal.md) (D17). Первый выпуск приложений и архивация этого change от неё не зависят. Проверка сайта в CI и новость выпуска сохраняются.
- Подпись `SHA256SUMS` ключом P-256, каналы `stable`/`beta`/`pinned`, `<base>`, `install.sh`/`install.ps1`, самообновление, App Store и App Sandbox — задача 9.4 по §12.7, отдельный change.
- Версии пакетов через `melos version` по пакетам — отдельный change (решение владельца). Общего файла версии и проверки версий библиотек здесь нет.
- Автоматическая постановка тега и автоматический обратный merge в `develop` (D9).
- Изменение состава `ci.yml`, `check`, `fullJobs`, событий `app-e2e-*.yml`, критерия сводки раннера (PR #592) и ad-hoc подписи debug-сборок приёмки. Device- и simulator-джобов на pull request в `develop` по-прежнему нет (§21).
- SBOM (решение владельца), AppImage, `.msi`, Inno Setup.

## Capabilities

### New Capabilities

- `release-pipeline` — workflow выпуска по тегу, проверка тега, артефакты, подпись и нотаризация, контрольные суммы, аттестации, GitHub Release, согласованность версии выпуска.

### Modified Capabilities

- `testing-quality` — ADDED «Гигиена workflow CI»; MODIFIED «Непрерывная интеграция» (macOS-хосты допустимы и в `release.yml`).

## Impact

- **CI:**
  - меняются `.github/workflows/ci.yml`, `app-e2e-{linux,macos,windows}.yml` и `.github/actions/prepare/action.yml`;
  - новые `.github/workflows/release.yml` и `.github/dependabot.yml`;
  - файлы вне пакетов дают полный прогон `ci.yml` — ожидаемо.
- **Инструменты:** новый каталог `tool/release/` (`release_version.dart`, `release_check.dart`; только `dart:io`). Правило `guard` в `tool/ci/ci_scope.dart`.
- **Упаковка:** параметры диагностической сборки MSIX передаются аргументами `msix:create` (D20). `msix_config` для разработки не меняется, кроме возможного ключа `publisher` по задаче 2.9. `project.pbxproj`, entitlements и `lib/` не меняются.
- **Тесты:** в `packages/dart/codelab_architecture_tests/test/` — новые `workflow_hygiene_test.dart`, `release_version_test.dart`, `release_workflow_test.dart`, правки `ci_scope_test.dart`. `rules.dart` и `pubspec_allowlist_test.dart` не меняются.
- **Граф пакетов** в `README.md` не меняется.
- **Документы:** `docs/ops/ci-and-release.md` (новый), `docs/ops/README.md`, `docs/architecture/testing.md` §74, §12.7.2 и §12.7.8, README сторожа и `apps/codelab_desktop/{macos,windows,linux}/README.md`, `AGENTS.md` §22 (после одобрения).
- **Зависимость от других changes:** фаза 1 начинается после merge PR #592. Этот change архивируется после `add-linux-e2e-ci` (задача 0.3).
