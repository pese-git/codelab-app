## Why

Проверка кода в CI уже работает: `ci.yml` проверяет затронутое на pull request и всё — на push, ночью и по запросу. Приёмка app на Windows, macOS и Linux идёт на pull request в `master` (`app-e2e-*.yml`). Но до промышленного уровня pipeline «код → релиз» недотягивает в двух местах.

**1. Цепочка поставки CI не закреплена.** Проверено по файлам на 2026-12-07:
- actions подключаются по плавающему тегу (`actions/checkout@v4`, `dart-lang/setup-dart@v1`, `actions/cache@v4`, `actions/setup-node@v4`, `actions/upload-artifact@v4`, `actions/download-artifact@v4`), а не по SHA коммита. Перенос тега меняет код, который исполняется с токеном репозитория. Закрепление по SHA отложено решением Q9 change `add-linux-e2e-ci` как «отдельная задача для всех файлов `.github/`»; эта задача — здесь;
- `prepare` ставит FVM командой `dart pub global activate fvm` без версии;
- `.github/dependabot.yml` нет: закреплённые версии некому обновлять;
- `persist-credentials: false` у `actions/checkout` есть только в `app-e2e-linux.yml`;
- concurrency у `app-e2e-*.yml` — группа по `github.ref` без `run_id`. Отмены нет, но два `workflow_dispatch` одной ветки ждут друг друга в одной группе, а новый запуск вытесняет ожидающий. В `ci.yml` это уже решено;
- шаги хоста повторяются в трёх `app-e2e-*.yml`: ссылка `.fvm/flutter_sdk` и `flutter doctor`. Критерий сводки раннера выносит в `tool/e2e/ci_run_app_e2e.sh` открытый PR #592 (ветка `feature/e2e-ci-shared-gate`); в `develop` он ещё не влит.

**2. Релизного pipeline нет.** Выпуск 0.1.0 собран вручную: тег `v0.1.0` поставлен вручную на `master`, установщика и артефактов нет («Установка — пока только из исходников», `site/src/content/news/0.1.0.md`). Версия записана в семи местах, и их согласованность никто не проверяет:
- `version` в `pubspec.yaml` трёх приложений;
- `msix_version`;
- константы `cliVersion`, `agentVersion`, `embeddedAgentVersion`;
- раздел `CHANGELOG.md`;
- новость сайта.

Есть и противоречие в настройках: защита веток (ruleset «git-flow: master и develop») требует только статус `ci`, хотя приёмка app по спеке — условие выпуска.

## What Changes

**Фаза 1 — укрепление существующего CI.** Поставляется независимо от фазы 2.
- Все внешние actions в `.github/workflows/*.yml` и `.github/actions/**/action.yml` закрепляются по полному SHA с комментарием-тегом. Обновления приходят от Dependabot (`.github/dependabot.yml`, экосистема `github-actions`; D2).
- Версия FVM закрепляется в `prepare` в одном месте. Системные пакеты (apt, Homebrew) по версии не закрепляются: их версии печатаются в диагностике (D3).
- Права минимальные: у каждого workflow `permissions:` верхнего уровня, права записи — только у названных джобов `release.yml`. У каждого `actions/checkout` — `persist-credentials: false`, у каждого джоба — `timeout-minutes` (D4).
- В группу concurrency `app-e2e-*.yml` для `workflow_dispatch` добавляется `run_id`, как в `ci.yml` (D5).
- В ключ кэша `prepare` добавляется архитектура раннера (D6).
- Общие шаги хоста приёмки (ссылка SDK и `flutter doctor`) уходят во вход `link-sdk` у `prepare`. Логика приёмки остаётся в файлах workflow (D7).
- Сторож — новый тест `workflow_hygiene_test.dart` с правилами выше (D15).

**Фаза 2 — выпуск по git flow `AGENTS.md` §22.**
- Новый `.github/workflows/release.yml`. Запуски: `push` тега `v*` и `workflow_dispatch` (пробный прогон без публикации). Джобы: `verify` → `build-cli` (матрица целей) и `build-desktop` (Windows, macOS, Linux) → `checksums` → `publish` (D8–D14).
- `verify` до сборки проверяет:
  - тег аннотированный;
  - коммит тега есть в `master`;
  - итоговый `ci` на этом коммите зелёный;
  - версия тега совпадает с версией продуктов.
- Артефакты:
  - `codelab` и `codelab-agent` на нативном раннере каждой цели, с дымовой проверкой версии;
  - app для трёх ОС;
  - `SHA256SUMS`;
  - GitHub Release с телом из раздела `CHANGELOG.md`.

  Версии до 1.0 выходят как pre-release, macOS-сборка подписана только ad-hoc (решение владельца).
- Согласованность версии проверяет `tool/release/release_version.dart` (D11):
  - `pubspec.yaml` приложений, `msix_version`, константы версий;
  - раздел `CHANGELOG.md`;
  - новость `site/src/content/news/<версия>.md`.

  Сторож проверяет согласованность в каждом прогоне `guard`, а `ci_scope.dart` запускает `guard` при правке `CHANGELOG.md` и новостей.
- Сторож проверяет форму `release.yml`. Правило «macOS только в `app-e2e-macos.yml`» расширяется на `release.yml`: там сборка, тестов app нет (D15).

**Фаза 3 — после решений владельца** (Q4, Q6):
- публикация сайта джобом `site-deploy` (`[site]`);
- аттестации происхождения.

**Документы.**
- `docs/ops/ci-and-release.md` (`docs-writer`): процесс выпуска, требуемая конфигурация rulesets, окружений и защиты тегов, обращение с PR Dependabot.
- `docs/architecture/testing.md` §74: гигиена workflow и уровень «выпуск».
- `docs/architecture/proposals/dart-agent-and-clients/12-7-release-and-distribution.md` §12.7.8: переходный этап до 1.0 и расхождения, D16.
- `AGENTS.md` §22 — после одобрения пользователя.

## Не входит

- Подпись Developer ID, нотаризация, App Store и App Sandbox для macOS — отложены до 1.0 (решение владельца). Authenticode для Windows, подпись `SHA256SUMS` ключом P-256, каналы `stable`/`beta`/`pinned`, `<base>`, `install.sh`/`install.ps1` и самообновление — задача 9.4 по §12.7, отдельный change.
- Версии пакетов через `melos version` по пакетам — отдельный change после 0.1.0 (решение владельца). Этот change не вводит общий файл версии и не проверяет версии библиотечных пакетов.
- Автоматическая постановка тега и автоматический обратный merge в `develop`. Тег и обратный pull request остаются ручными шагами мейнтейнера (D9).
- Изменение состава `ci.yml`, `check`, `fullJobs`, событий запуска `app-e2e-*.yml`, критерия сводки раннера (PR #592) и прогонов app на устройстве. Device- и simulator-джобов на pull request в `develop` по-прежнему нет (§21).
- Настройка rulesets, окружений и Pages в GitHub. Это действия владельца; change описывает требуемую конфигурацию в `docs/ops/`.
- SBOM (Q6), AppImage, MSIX и установщик Windows (Q5).

## Capabilities

### New Capabilities

- `release-pipeline` — workflow выпуска по тегу, проверка тега, артефакты, контрольные суммы, GitHub Release, согласованность версии выпуска.

### Modified Capabilities

- `testing-quality` — ADDED «Гигиена workflow CI»; MODIFIED «Непрерывная интеграция» (macOS-хосты допустимы и в `release.yml`).
- `project-site` — ADDED «Публикация сайта при выпуске» (фаза 3; текст уточняется после Q4).

## Impact

- **CI:** `.github/workflows/ci.yml` и `app-e2e-{linux,macos,windows}.yml` — закрепление, права, concurrency, общий вход `prepare`. `.github/actions/prepare/action.yml` — версия FVM, вход `link-sdk`, ключ кэша. Новые `.github/workflows/release.yml` и `.github/dependabot.yml`. Любой файл вне пакетов даёт полный прогон `ci.yml` (`ci_scope.dart`) — ожидаемо.
- **Инструменты:** новый каталог `tool/release/` (`release_version.dart` — логика, `release_check.dart` — CLI). Только `dart:io`, как `tool/ci/`. В `tool/ci/ci_scope.dart` — правило «`CHANGELOG.md` и `site/src/content/news/**` добавляют `guard`».
- **Тесты:** в `packages/dart/codelab_architecture_tests/test/` — новые `workflow_hygiene_test.dart`, `release_version_test.dart`, `release_workflow_test.dart`; правки `ci_scope_test.dart`. `rules.dart` и `pubspec_allowlist_test.dart` не меняются: новых пакетов и импортов нет.
- **Пакеты и приложения:** код `lib/` не меняется. Граф пакетов в `README.md` не меняется.
- **Документы:** `docs/ops/ci-and-release.md` (новый), `docs/ops/README.md`, `docs/architecture/testing.md` §74, §12.7.8, `packages/dart/codelab_architecture_tests/README.md`, `apps/codelab_desktop/{macos,windows,linux}/README.md`, `AGENTS.md` §22 (после одобрения).
- **Зависимость от других changes:** фаза 1 начинается после merge PR #592. MODIFIED «Непрерывная интеграция» опирается на текст дельты `add-linux-e2e-ci`. Поэтому этот change архивируется после `add-linux-e2e-ci` и после `align-cross-cutting-specs`, если тот архивируется раньше; тексты сверяются при архивации (задача 0.3).
