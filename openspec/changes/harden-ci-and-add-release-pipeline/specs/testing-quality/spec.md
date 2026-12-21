## ADDED Requirements

### Requirement: Гигиена workflow CI
Файлы `.github/workflows/*.yml` и composite actions `.github/actions/**/action.yml` SHALL соблюдать правила цепочки поставки и минимальных прав (design.md change `harden-ci-and-add-release-pipeline`, D2–D7):
- каждая ссылка `uses:` на внешний action SHALL указывать полный SHA коммита из 40 шестнадцатеричных символов, за которым в той же строке идёт комментарий с тегом версии (`# vX.Y.Z`); локальные ссылки `./…` из правила исключены;
- `.github/dependabot.yml` SHALL объявлять:
  - экосистему `github-actions` с каталогами `/` и каждым каталогом `.github/actions/<имя>`;
  - экосистему `npm` с каталогом `/site`.

  Обе экосистемы — с `target-branch: develop`. Экосистему `pub` файл НЕ SHALL объявлять;
- активация FVM SHALL указывать явную версию, заданную в одном месте — `prepare`;
- каждый workflow SHALL задавать `permissions:` на верхнем уровне без прав записи; права записи (`write`) SHALL встречаться только на уровне джоба и только в джобах `release.yml`, названных требованием `release-pipeline` «Workflow выпуска»: `publish` — `contents: write`, `attest` — `attestations: write` и `id-token: write`, те же два права для `site-deploy` допустимы только при подключении аттестации образа сайта, `sign-windows` — только `id-token: write` (Authenticode через OIDC, Q11 в `add-windows-authenticode-signing`);
- каждый шаг `actions/checkout` SHALL задавать `persist-credentials: false`;
- каждый джоб SHALL задавать `timeout-minutes`;
- в workflow с событием `workflow_dispatch` группа `concurrency` SHALL включать `github.run_id` для этого события: два ручных запуска одной ветки не вытесняют и не отменяют друг друга;
- workflow приёмки app (`app-e2e-*.yml`) SHALL брать общие шаги из composite action `./.github/actions/prepare` с входом `link-sdk: 'true'` (design.md, D7) и НЕ SHALL содержать собственных шагов `fvm use` и `flutter doctor`.

Нарушение SHALL ронять сторож (`workflow_hygiene_test.dart`; правило `.github/dependabot.yml` — `dependabot_test.dart`) сообщением с путём файла, номером строки и названием правила.

#### Scenario: Action по тегу
- **WHEN** в `.github/workflows/ci.yml` есть строка `- uses: actions/checkout@v4`
- **THEN** `fvm dart run melos run guard` падает, и сообщение называет `.github/workflows/ci.yml`, номер строки и правило закрепления по SHA

#### Scenario: Action по SHA с тегом
- **WHEN** строка — `- uses: actions/checkout@<40 шестнадцатеричных символов> # v4.2.2`
- **THEN** правило закрепления выполнено

#### Scenario: Локальный action
- **WHEN** строка — `- uses: ./.github/actions/prepare`
- **THEN** правило закрепления к ней не применяется

#### Scenario: Composite action без каталога в Dependabot
- **WHEN** есть `.github/actions/prepare/action.yml`, а `.github/dependabot.yml` объявляет `github-actions` только для каталога `/`
- **THEN** сторож падает и называет каталог `/.github/actions/prepare`

#### Scenario: Dependabot для сайта
- **WHEN** `.github/dependabot.yml` не объявляет экосистему `npm` для каталога `/site` или объявляет экосистему `pub`
- **THEN** сторож падает и называет экосистему

#### Scenario: FVM без версии
- **WHEN** `prepare` активирует FVM командой `dart pub global activate fvm` без версии
- **THEN** сторож падает с правилом версии FVM

#### Scenario: Право записи в проверке кода
- **WHEN** в `.github/workflows/ci.yml` на любом уровне есть `contents: write`
- **THEN** сторож падает: права записи допустимы только в названных джобах `release.yml`

#### Scenario: Checkout с токеном в .git/config
- **WHEN** шаг `actions/checkout` в `app-e2e-macos.yml` не задаёт `persist-credentials: false`
- **THEN** сторож падает с путём файла и номером строки шага

#### Scenario: Джоб без лимита времени
- **WHEN** у джоба любого workflow нет `timeout-minutes`
- **THEN** сторож падает с именем файла и джоба

#### Scenario: Ручные запуски приёмки не вытесняют друг друга
- **WHEN** сторож читает блок `concurrency:` в `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`
- **THEN** выражение группы содержит `github.run_id` для события `workflow_dispatch`, а `cancel-in-progress` истинно только для `pull_request`

#### Scenario: Приёмка берёт общие шаги из prepare
- **WHEN** `app-e2e-linux.yml` вызывает `./.github/actions/prepare` без `link-sdk: 'true'` или содержит свой шаг `fvm use --force` либо `fvm flutter doctor -v`
- **THEN** сторож падает (`workflow_hygiene_test.dart`) с путём файла, номером строки и правилом общих шагов приёмки

#### Scenario: Упаковка macOS без привилегий
- **WHEN** в образце `release.yml` джоб `sign-macos` может получить окружение `release` или секреты Apple в режиме `unsigned` либо `dry-run`, в том числе через проверку наличия ключей на любом теге
- **THEN** сторож отклоняет workflow. Для доступа к окружению и секретам нужны одновременно событие `push` тега и `macos_signing_mode=signed` из `verify` независимо от режима Windows (`release_workflow_test.dart`)

#### Scenario: Упаковка Windows без привилегий
- **WHEN** джоб `pack-windows` в `release.yml` получает окружение `release`, ссылается на секреты подписи или объявляет любое право записи, включая `id-token: write`
- **THEN** сторож отклоняет workflow (`release_workflow_test.dart`)

#### Scenario: Подпись Windows получает только OIDC-токен
- **WHEN** джоб `sign-windows` в `release.yml` объявляет `contents: write` или `attestations: write`
- **THEN** сторож падает: из прав записи у `sign-windows` допустимо только `id-token: write` при использовании OIDC (`release_workflow_test.dart`)

## MODIFIED Requirements

### Requirement: Непрерывная интеграция
CodeLab SHALL запускать CI (`.github/workflows/ci.yml`) на push в `master` и `develop`, на каждый pull request, ночью по расписанию (`schedule`) и вручную (`workflow_dispatch`). Все джобы `ci.yml` SHALL выполняться на `ubuntu-latest`, и прогонов `test:e2e:app:*` в нём нет. Тесты app на устройстве идут вне `ci.yml`, только в workflow приёмки app («Приёмка приложения на Windows в CI», «Приёмка приложения на macOS в CI», «Приёмка приложения на Linux в CI»). macOS-джобы допустимы только в `app-e2e-macos.yml` и в workflow выпуска `release.yml`: там сборка артефактов без тестов app (`release-pipeline`, «Workflow выпуска»). Python-агента в CI нет.

Охват прогона SHALL считать `ciScope` (`tool/ci/ci_scope.dart`, вызов — `tool/ci/affected.dart` в джобе `scope`):
- **Полный прогон** — джобы `fullJobs` со всеми шагами `check` (требование «Проверки workspace») и джоб `site`. Он выполняется, если `ci.yml` передал причину полного прогона (любое событие, кроме `pull_request`; pull request в `master`; pull request из `release/*`) или изменён файл вне пакетов workspace, вне документации и вне `site/`.
- **Только документация** (`docs/`, `openspec/`, `.claude/`, `*.md` в корне; `AGENTS.md`, `README.md`, `CHANGELOG.md` в любом каталоге) — без Dart-джобов. Исключение — матрица целей `docs/architecture/proposals/agent-parity-goals.md`: её правка добавляет `guard` (требование «Ночная проверка доказательств в CI»).
- **Затронутое** — остальные pull request:
  - `format` — по всему репозиторию;
  - `analyze` и `test` — для изменённых пакетов и всех, кто от них зависит транзитивно по `dependencies` и `dev_dependencies`;
  - `guard` — всегда, с `prompts:check`, если изменено ядро агента;
  - `conformance` — корпуса затронутых ACP-слоёв, а `conformance:embedded` — если затронуты `codelab_cli` или `codelab_embedded`;
  - `l10n` — при изменении файлов локализации `codelab_desktop` или `codelab_ui`;
  - `web-compile` — при изменении пакета с web-smoke точкой входа (ядро агента, мост встроенного агента, мост настроек) или пакета, который попадает в сборку этой точки: зависимости и dev-зависимости самого пакета, дальше — транзитивно только `dependencies`;
  - `e2e-cli-dart` — если затронуты `codelab_cli` или `codelab_agent`;
  - `e2e-cli-embedded` — если затронуты `codelab_cli` или `codelab_embedded`.
- Признак джоба `site` SHALL считаться независимо от Dart-матрицы (project-site «Проверка сайта в CI»).

Итоговый джоб `ci` SHALL быть единственным обязательным статусом из `ci.yml`; статусы приёмки app — отдельные workflow, их обязательность в защите `master` — настройка GitHub, описанная в `docs/ops/ci-and-release.md`. Итоговый `ci` красный, если `scope` не `success` или если `checks`, `site` или `parity` не `success` и не `skipped`. Пропущенные джобы матрицы merge не блокируют. Процессные правила проверки перед pull request и чек-лист pull request — `AGENTS.md` §21 и `.github/pull_request_template.md`.

#### Scenario: Pull request с нарушением
- **WHEN** открыт pull request, в котором нарушен формат, анализ, тест, сторож или web-компиляция затронутого
- **THEN** соответствующий джоб матрицы красный, и итоговый джоб `ci` красный

#### Scenario: Изменение пакета сужает проверки
- **WHEN** pull request в `develop` меняет только `packages/flutter/codelab_ui/lib/`
- **THEN** `ciScope` возвращает джобы `format`, `analyze`, `test` и `guard`, а `analyze` и `test` идут для `codelab_desktop` и `codelab_ui` (`ci_scope_test.dart`, «a package change scopes analyze and test to it and its dependents»)

#### Scenario: Только документация
- **WHEN** pull request меняет только `docs/architecture/testing.md`, `openspec/changes/x/tasks.md`, `.claude/commands/check.md`, `apps/codelab_cli/AGENTS.md` и `README.md`
- **THEN** `ciScope` не возвращает ни одного Dart-джоба (`ci_scope_test.dart`, «documentation only needs no code jobs»)

#### Scenario: Файл вне пакетов даёт полный прогон
- **WHEN** pull request меняет `pubspec.lock`, `analysis_options.yaml`, `.github/workflows/ci.yml` или `tool/ci/ci_scope.dart`
- **THEN** `ciScope` возвращает все джобы `fullJobs` без сужения по пакетам и называет файл в причине (`ci_scope_test.dart`, «a file outside the packages runs everything unscoped»)

#### Scenario: Причина полного прогона
- **WHEN** `ciScope` получает причину полного прогона `push to develop`, а изменён только `docs/x.md`
- **THEN** прогон полный, причина — `push to develop`, джобов столько же, сколько в `fullJobs` (`ci_scope_test.dart`, «an explicit full reason runs everything»)

#### Scenario: e2e CLI по затронутому
- **WHEN** pull request в `develop` меняет `packages/dart/codelab_client_acp/lib/` или `packages/dart/codelab_agent_core/lib/`, от которых транзитивно зависят `codelab_cli` или `codelab_agent`
- **THEN** матрица содержит `e2e-cli-dart`, а pull request, затрагивающий только `packages/flutter/codelab_ui/lib/`, его не содержит (`ci_scope_test.dart`, «the CLI e2e runs when the CLI or the agent binary is affected»)

#### Scenario: macOS-хосты только в приёмке app и в выпуске
- **WHEN** тест сторожа читает `.github/workflows/ci.yml` и остальные файлы `.github/workflows/*.yml`
- **THEN** у каждого джоба `ci.yml` `runs-on` — `ubuntu-latest`, и ни в одном workflow, кроме `app-e2e-macos.yml` и `release.yml`, нет `runs-on` с `macos` (`ci_scope_test.dart`, «macOS-джобы только в app-e2e-macos.yml и release.yml»), а скрипты джобов `checks` — только скрипты `fullJobs` без `test:e2e:app:*` (сценарий «Полный прогон CI совпадает с check»)

#### Scenario: Сайт в CI
- **WHEN** CI запускается на pull request, который меняет `site/**` или опубликованную документацию
- **THEN** джоб `site` на `ubuntu-latest` собирает и проверяет сайт, и его падение делает итоговый джоб `ci` и pull request красными
