## Context

**Что есть (проверено по файлам и API GitHub 2026-12-07).**

- `ci.yml` — проверка кода:
  - джобы `scope` → `checks` (матрица из `tool/ci/affected.dart`) и `site` → `parity` → итоговый `ci`;
  - события: pull request, push в `master`/`develop`, ночь, `workflow_dispatch`;
  - права `contents: read`, `timeout-minutes` у каждого джоба;
  - concurrency с `run_id` для `workflow_dispatch` и `sha` для push.
- `app-e2e-{windows,macos,linux}.yml` — приёмка app на pull request в `master` и по `workflow_dispatch`:
  - права `contents: read`, лимит 120 минут;
  - группа concurrency — `app-e2e-<ос>-${{ github.ref }}` без `run_id`;
  - `persist-credentials: false` — только у Linux;
  - `brew install displayplacer` и `apt-get install` без версий;
  - debug-сборка macOS подписывается ad-hoc (`FLUTTER_XCODE_*`, D4 `add-macos-e2e-ci`).
- `.github/actions/prepare` — `setup-dart`, кэш `~/fvm` и pub-cache по ключу `fvm-<os>-hash(.fvmrc, pubspec.lock)`, `dart pub global activate fvm` без версии, `fvm install`, `flutter pub get`, генерация кода.
- Все внешние actions подключены по тегу. Закрепление по SHA отложено решением Q9 `add-linux-e2e-ci` на отдельную задачу для всех файлов `.github/`. `.github/dependabot.yml` нет.
- PR #592 (`feature/e2e-ci-shared-gate`, открыт) выносит критерий сводки раннера в `tool/e2e/ci_run_app_e2e.sh`. Этот change считает PR влитым (задача 0.2) и критерий не трогает.
- Сторож CI: `ci_scope_test.dart` проверяет правила:
  - «Полный прогон CI совпадает с check»;
  - «macOS-джобы только в app-e2e-macos.yml»;
  - три теста «…-приёмка не идёт на pull request в develop»;
  - «Приёмка app только в своих workflow» — по всем workflow и composite actions.

  `testing.md` §74: логика приёмки в общий action не выносится.
- Защита веток — один ruleset «git-flow: master и develop», общий для обеих веток:
  - запрет удаления и force push;
  - pull request обязателен, одобрений — 0, обсуждения должны быть закрыты;
  - обязательный статус — только `ci`;
  - методы merge — merge, squash и rebase.

  Защиты тегов, окружений и Pages нет. Репозиторий публичный, ветка по умолчанию — `develop`.
- Выпуск 0.1.0 собран вручную:
  - аннотированный тег `v0.1.0` на `master` (`a656d46e`);
  - `## 0.1.0 — 2026-11-29` в `CHANGELOG.md`;
  - новость `site/src/content/news/0.1.0.md` с той же датой;
  - во всех источниках версии — `0.1.0`: desktop `0.1.0+1`, `msix_version: 0.1.0.1`, `cliVersion`, `agentVersion`, `embeddedAgentVersion`.

  Артефактов нет.
- Сборка в скриптах Melos:
  - `build:cli` и `build:agent` — `scripts/build_bin.dart`;
  - `build:windows`, `build:windows:msix` (тестовый сертификат);
  - `build:macos:dmg` (`create-dmg` из Homebrew), `build:macos:appstore`;
  - `build:linux` (`.tar.gz`), `build:linux:deb` (`dpkg-deb`, `DEBFULLNAME`/`DEBEMAIL`), `build:linux:appimage`.
- Целевой выпуск 1.0 описан и принят: `12-7-release-and-distribution.md`. Там `release.yml` с джобами `verify-tag`, `build`, `sign`, `assemble`, `attest`, `publish-staging`, `smoke`, `promote`, окружение `release` с ручным одобрением, подписанный `SHA256SUMS`, каналы, `<base>` и инварианты REL-1…REL-11.

**Решения владельца 2026-12-07** (ответы на Q1–Q10 первой редакции; оформлены как D19–D27):
- Сертификаты Developer ID (macOS) и Authenticode (Windows) предоставляет владелец. Подпись и нотаризация входят в этот pipeline.
- Прежнее ограничение «0.1.0 без Developer ID, подпись отложена до 1.0» для выпусков через `release.yml` снимается. REL-4 §12.7.9 соблюдается, противоречия с §12.7 нет.
- App Sandbox и App Store по-прежнему отложены: `Release.entitlements` без песочницы, как в §12.7.2.

**Расхождения §12.7 с текущим состоянием.** Исправляются задачей документов, а не копируются:
1. В §12.7 ветка выпуска называется `main`, в репозитории — `master` (§22).
2. §12.7.8 требует заголовок Keep a Changelog `## [X.Y.Z] - YYYY-MM-DD`. Настоящий формат — `## X.Y.Z — YYYY-MM-DD` (D10 `add-astro-site`).
3. Раннер `macos-13` (`macos-x64`) выведен; цели по решению владельца — четыре (D12).
4. Идентификатор `com.example.codelabApp` уже заменён на `com.openidealab.codelab`.
5. Установщик Windows: §12.7.2 выбрал Inno Setup и отклонил MSIX (виртуализация файловой системы и идентичность пакета мешают внешним агентам, `codelab` из `PATH` и записи в `~/.codelab`). Владелец выбрал MSIX (решение 2026-12-07, D20). Риски этого выбора и их проверка — D20 и «Risks».

**Ограничения, не пересматриваются.**
- `melos version` по пакетам — отдельным change.
- Сторож и `tool/ci` — в охвате: правило нового workflow добавляется вместе с ним.
- Device- и simulator-джобов на pull request в `develop` нет (§21).
- Секреты только в защищённом окружении, никогда в репозитории; права — минимальные по джобам.

## Goals / Non-Goals

**Goals:**
- закрепить всё, что исполняется с токеном репозитория, и дать закреплённому механизм обновления;
- минимальные права и безопасные умолчания во всех workflow, проверяемые сторожем;
- выпуск по тегу:
  - проверенный тег;
  - артефакты трёх ОС и CLI/агента;
  - подпись и нотаризация;
  - суммы и аттестации;
  - черновик GitHub Release с разделом `CHANGELOG.md`;
- согласованность версии выпуска — инвариант каждого коммита;
- структура `release.yml`, которую задача 9.4 расширит до §12.7 (`assemble`, подпись `SHA256SUMS`, `smoke`, `promote`) без переписывания;
- фаза 1 поставляется и откатывается независимо от фазы 2.

**Non-Goals:**
- подпись `SHA256SUMS` P-256, установщики-скрипты, каналы, `<base>`, самообновление, App Store — задача 9.4;
- `melos version`, общий файл версии, версии библиотек;
- изменение состава проверок `ci.yml` и событий приёмки app;
- SBOM.

## Decisions

### D1. Три фазы, первая независима

- **Фаза 1** меняет только существующие файлы `.github/`, добавляет `dependabot.yml` и `workflow_hygiene_test.dart`. Поведение проверок не меняется.
- **Фаза 2** добавляет `release.yml` с подписью, `tool/release/`, параметры релизной сборки MSIX и тесты к ним.
- **Фаза 3:**
  - аттестации (D26);
  - публикация сайта (D17) — после Q4a.

Альтернатива — один большой pull request. Отклонена: укрепление CI полезно без выпуска, а подпись зависит от заведённых владельцем секретов.

### D2. Actions закрепляются по полному SHA, обновления — Dependabot

Каждая ссылка на внешний action имеет вид `owner/repo@<40 hex> # vX.Y.Z`, включая actions внутри `prepare`.

`.github/dependabot.yml` (решение владельца по Q10):
- `github-actions` с `directories: ["/", "/.github/actions/prepare"]` — composite actions Dependabot по `/` не находит;
- `npm` с каталогом `/site`: точные версии и lock сохраняются, `npm run verify` в джобе `site` проверяет `check:versions`;
- обе экосистемы с `target-branch: develop` и группировкой; расписание — `weekly` для actions, `monthly` для npm;
- `pub` не объявляется: обновление зависимостей Dart — решение по §4 и §19, Flutter закреплён `.fvmrc`.

Альтернативы:
- теги — отклонена: тег переносим, а action исполняется с `GITHUB_TOKEN`;
- Renovate — отклонена: второй инструмент там, где хватает Dependabot (§4);
- сторонние «харденеры» — отклонены: ещё одна внешняя зависимость.

### D3. Что закрепляется, а что печатается

Закрепляется:
- SHA actions;
- версия FVM — одна переменная в `prepare`;
- версия пакета `msix` — уже `pubspec.lock` (D20);
- Flutter (`.fvmrc`), Node (`site/.nvmrc`), npm (lock);
- образы раннеров релизных сборок (D12).

Системные пакеты apt и формулы Homebrew по версии не закрепляются: версии apt исчезают из архива при обновлении образа, у Homebrew нет простого закрепления. Вместо этого:
- на Linux — `dpkg-query -W` для перечня пакетов в диагностике;
- на macOS — `HOMEBREW_NO_AUTO_UPDATE=1` и печать версии `displayplacer`.

Образы приёмки остаются `-latest`: решения Q1 `add-linux-e2e-ci` и Q3 `add-macos-e2e-ci` не пересматриваются.

### D4. Минимальные права и токен

- `permissions:` верхнего уровня — у каждого workflow, без `write`.
- `write` — только на уровне джоба и только в `release.yml`:
  - `publish` — `contents: write`;
  - `attest` — `id-token: write`, `attestations: write`;
  - `site-deploy` — `id-token: write`, `attestations: write`, только при аттестации образа сайта (D17);
  - `sign-windows` — только `id-token: write` и только если Authenticode идёт через OIDC (Q11 (а)); `contents: write` и `attestations: write` у него нет.

  Перечень совпадает с дельтой `release-pipeline` «Workflow выпуска»; сторож проверяет его в `release_workflow_test.dart` (D15).
- `actions/checkout` — всегда `persist-credentials: false`. Ни один джоб не пушит; `scope` делает `git diff` по уже полученной истории.
- `verify` получает `actions: read`.

### D5. Concurrency приёмки как в `ci.yml`

Группа — `app-e2e-<ос>-${{ github.ref }}-${{ github.event_name == 'workflow_dispatch' && github.run_id || 'pr' }}`, `cancel-in-progress` только для `pull_request`.

### D6. Кэш и лимиты

- В ключ кэша `prepare` добавляется `runner.arch` — для целей `linux-arm64` и `macos-arm64`.
- Других кэшей не добавляется.
- `timeout-minutes` — правило сторожа.
- **Сборка выпуска идёт без кэша.** Каждый вызов `prepare` в `release.yml` — с `cache: 'false'`; это правило сторожа (`releaseSafetyViolations`). Почему: кэш `actions/cache` общий для workflow ветки, и его может записать любой джоб `ci.yml` или pull request, исполняющий чужой код (зависимости, actions). Восстановленный в релизную сборку кэш SDK и `pub` — путь отравления подписываемых артефактов (cache poisoning). Цена — минуты на скачивание Flutter и пакетов на каждой цели; для выпуска она приемлема.

  Альтернатива — отдельный ключ кэша для выпуска. Отклонена: ключ не изолирует запись, а `restore-keys` по префиксу подхватили бы кэш других workflow.

### D7. Общие шаги приёмки — вход `link-sdk` у `prepare`

Вход `link-sdk` (по умолчанию `'false'`) делает `fvm use --skip-pub-get --force`, `git checkout -- .fvmrc .gitignore` и `fvm flutter doctor -v`. Признаков приёмки, запрещённых сторожем, в этих строках нет. В файлах `app-e2e-*.yml` остаются события, `runs-on`, экран, ad-hoc подпись и шаг `ci_run_app_e2e.sh`.

Альтернативы:
- reusable workflow — отклонён: прячет `on:`/`runs-on` от сторожа и меняет имена статусов, а они обязательны в ruleset `master` (D27);
- матрица по ОС — отклонена ранее (D1 `add-macos-e2e-ci`).

### D8. Структура `release.yml`

| Джоб | Раннер | Права / окружение | Что делает |
|---|---|---|---|
| `verify` | `ubuntu-24.04` | `contents: read`, `actions: read` | D10 |
| `build-cli` | матрица целей D12 | `contents: read` | `prepare`, `build:cli`, `build:agent`, дымовая проверка, переименование, `upload-artifact` |
| `build-desktop` | `macos-15`, `windows-2022`, `ubuntu-22.04` | `contents: read` | `flutter build <ос> --release`. Linux — упаковка `.tar.gz` и `.deb`; macOS и Windows — неупакованный бандл в артефакт |
| `sign-macos` | `macos-15` | `contents: read`; `release` для `push` | D19, D21, D22: подпись `.app` и бинарей CLI `macos-arm64`, нотаризация, `.dmg`, подпись и нотаризация `.dmg`, проверка |
| `sign-windows` | `windows-2022` | `contents: read`; `release` для `push` | D19–D22, D20, D20а: Authenticode `codelab_desktop.exe`, DLL плагинов, `codelab.exe`, `codelab-agent.exe`; zip app и zip CLI из подписанного; `msix:create` без подписи с публикатором сертификата; подпись `.msix`; проверка |
| `checksums` | `ubuntu-24.04` | `contents: read` | D13 |
| `attest` | `ubuntu-24.04` | `id-token: write`, `attestations: write` | D26, только `push` |
| `publish` | `ubuntu-24.04` | `contents: write`; `release` | D14, только `push` |
| `site-deploy` | `ubuntu-24.04` | `contents: read` (+ `id-token`/`attestations: write` при аттестации образа); `release` | D17: образ сайта → push в Harbor, только `push` |

Имена соответствуют §12.7.8: `verify` ≈ `verify-tag`, `build-*` ≈ `build`, `sign-*` ≈ `sign`, `publish` ≈ `publish-staging`. Задача 9.4 добавит `assemble` (подпись `SHA256SUMS`), `smoke` и `promote`, не меняя существующих.

Упаковка `.dmg`, `.msix` и zip CLI Windows идёт в подписывающих джобах, потому что контейнер должен содержать уже подписанное содержимое. Сборка не повторяет `melos run test`: коммит тега прошёл полный `ci` на `master` (D10) и приёмку app на pull request в `master`.

**Промежуточное состояние фазы 2: выпуск по тегу намеренно невозможен до 2.10 и 3.5.** Решение владельца (2026-12-07): первый выпуск по тегу — только после фазы 3, когда в `release.yml` есть `sign-macos`, `sign-windows` (2.10) и `attest` (3.5). До этого `release.yml` содержит `verify`, `build-cli`, `build-desktop`, `checksums` и `publish`, и выпуск по тегу закрыт так:
- `checksums` сверяет файлы выпуска с полным перечнем имён D12 (проверка полноты; правило сторожа требует перечень). Подписанных `.dmg`, `.msix`, zip app и zip CLI Windows и бинарей CLI `macos-arm64` до 2.10 нет, поэтому для `push` тега `checksums` красный с `::error::` и именами недостающих файлов, а `publish` не запускается. Неподписанный выпуск по тегу не создаётся (REL-4, D21);
- для `workflow_dispatch` та же проверка даёт `::warning::` о неполном перечне, и пробный прогон проверяет сборку Linux-файлов и `SHA256SUMS` (2.13);
- зависимость `publish` от `attest` сторож требует, только если джоб `attest` есть в файле (D26). До 3.5 его нет, и `publish` зависит от `checksums`; задача 3.5 добавляет `attest` в `needs` `publish`, и правило начинает действовать.

Почему спецификация не ослабляется. Требования «Workflow выпуска» (порядок `publish` после `checksums` и `attest`), «Подпись и нотаризация артефактов» и «Аттестации происхождения» описывают целевое состояние, и оно выполняется к моменту первого выпуска по тегу (2.14 — после 3.5). Промежуточный `release.yml` нарушить их выпуском не может: выпуска по тегу до этого не бывает, это закрепляет сценарий «Неполный выпуск по тегу» требования «Артефакты выпуска». Change архивируется только после 3.5 (4.1), поэтому в главную спеку условное состояние не попадает. Условность правил сторожа — свойство поэтапной реализации, а не нормы: правило, которое требовало бы `attest` до его появления, делало бы сторож красным на каждом коммите фазы 2.

Альтернативы:
- выпуск по тегу без подписи до фазы 3 (сначала GitHub Release неподписанных Linux-файлов) — отклонена владельцем: противоречит REL-4 и D21;
- отложить `publish` до фазы 3 — отклонена: `publish` и его проверки (тег = `github.sha`, `sha256sum -c`, существующий выпуск) проверяются сторожем и ревью уже сейчас, а фаза 3 добавляет только `needs`.

### D9. События: тег мейнтейнера и пробный прогон

`push: tags: ['v*']` и `workflow_dispatch`.

Тег ставит мейнтейнер вручную: `git tag -a vX.Y.Z` на merge commit в `master`. Тег, созданный `GITHUB_TOKEN`, не запускает workflow, а PAT — лишний секрет с правом записи. Обратный merge в `develop` — ручной pull request: pull request от `GITHUB_TOKEN` не запускает `ci.yml`. Step Summary `publish` напоминает об этом шаге.

`workflow_dispatch` — пробный прогон с любой ветки:
- `verify` проверяет только версию;
- сборка выполняется полностью;
- подпись идёт в режиме без секретов (D21);
- `checksums` выполняется;
- `attest`, `publish` и `site-deploy` пропущены.

Сборка на трёх ОС — не тест на устройстве, и на pull request `release.yml` не идёт, поэтому §21 соблюдён.

### D10. `verify`: что проверяется до сборки

Для `push` тега:
1. `git cat-file -t "refs/tags/$TAG"` = `tag`.
2. `dart tool/release/release_check.dart --tag "$TAG"` с пустым package config, как `affected.dart`.
3. `git merge-base --is-ancestor "$SHA" origin/master`.
4. `gh api` — запуск `ci` с `event=push`, `head_sha=$SHA`, ветка `master`, итог `success`. Пока запуск идёт, опрос раз в 60 с не дольше 60 минут (лимит джоба — 75).

Приёмку app `verify` не перепроверяет: она шла на pull request в `master`. Гарантию даёт обязательный статус ruleset `master` (D27).

Альтернативы:
- искать pull request коммита и его статусы — отклонена: хрупко для `hotfix/*`;
- падать сразу при идущем `ci` — отклонена: каждый выпуск начинался бы с перезапуска.

### D11. Согласованность версии — `tool/release/`, инвариант сторожа

`tool/release/release_version.dart` — логика на `dart:io`, по образцу `tool/ci/ci_scope.dart`. Он читает источники требования «Согласованность версии выпуска», сравнивает их и извлекает тело раздела `CHANGELOG.md`. `tool/release/release_check.dart` — CLI: `--tag`, `--notes`, коды `0`/`1`/`64`.

Тесты — `release_version_test.dart` в стороже: модульные на временном дереве и один тест на настоящем дереве (инвариант каждого коммита). Чтение `site/src/content/news/<версия>.md` по точному пути не противоречит сценарию «Сторож не видит сайт»: сторож не обходит `site/`. Правило `ci_scope.dart`: `CHANGELOG.md` и `site/src/content/news/**` добавляют `guard`.

Версии библиотечных пакетов не проверяются: это зона будущего `melos version`. `embeddedAgentVersion` проверяется: это версия агента, которую видит клиент в `initialize`.

Правило `msix_version`:
- ровно четыре числа `MAJOR.MINOR.PATCH.N`, каждое не больше 65535;
- первые три равны версии выпуска без суффикса пре-релиза;
- `N` равен номеру сборки после `+` в `version` desktop, а он обязателен (D20).

Каждый выпуск, включая `hotfix/*`, — раздел `CHANGELOG.md` и новость (project-site «Новости выпусков»).

Альтернативы:
- файл `VERSION` с генерацией констант — отклонена: предрешает change о `melos version`;
- проверка только в `release.yml` — отклонена: ошибка находилась бы после тега.

### D12. Цели сборки и образы раннеров

**CLI и агент** — решение владельца по Q8, нативный раннер на цель:

| Цель | Раннер |
|---|---|
| `linux-x64` | `ubuntu-22.04` (glibc 2.35 — нижняя граница, §12.7.2) |
| `linux-arm64` | `ubuntu-22.04-arm` |
| `macos-arm64` | `macos-15` |
| `windows-x64` | `windows-2022` |

**App:**
- macOS — `macos-15`, universal; `lipo -archs` в журнале;
- Windows — `windows-2022`, x64;
- Linux — `ubuntu-22.04`, x64; пакеты — перечень `apps/codelab_desktop/linux/README.md`.

Образы релизных сборок закреплены: нижняя граница glibc и SDK Xcode — свойство артефакта.

`build-desktop` для macOS собирает с ad-hoc подписью (`FLUTTER_XCODE_*`, без секретов, как в приёмке). Developer ID ставит `sign-macos` поверх (`codesign --force`), поэтому сборочный джоб секретов не получает.

**Сборка и упаковка:**
- сборка — скрипты Melos, где они не тянут незакреплённых утилит: `build:cli`, `build:agent`, `build:windows`, `build:linux:deb`;
- `.dmg` — `hdiutil create -format UDZO` в `sign-macos`. `build:macos:dmg` с `create-dmg` в CI не используется и остаётся для локальной сборки.

**Дымовая проверка CLI и агента:**
- `codelab --version`;
- `initialize` агенту по stdio с проверкой версии агента. Метод и поле существуют в ACP и в `agent_host.dart`, новых методов нет.

**Имена:**
- `codelab-<v>-<цель>`, `codelab-agent-<v>-<цель>` — цели `linux-*` и `macos-arm64`;
- `CodeLab-<v>-macos-universal.dmg`;
- `codelab-app-<v>-windows-x64.msix`;
- `codelab-app-<v>-windows-x64.zip` — весь подписанный каталог `Release` (D20а);
- CLI и агент Windows — `codelab-cli-<v>-windows-x64.zip` с подписанными `codelab.exe` и `codelab-agent.exe`. Для остальных целей бинари идут без архива, как в §12.7.2.
- `codelab-app-<v>-linux-x64.tar.gz`, `codelab-app_<v>_amd64.deb`.

### D13. `SHA256SUMS` без подписи P-256

Формат — §12.7.4: `sha256sum` с `LC_ALL=C`, `<hex>  <имя>`, LF, сортировка по имени. Подпись `SHA256SUMS.sig` ключом P-256 — задача 9.4 (`assemble`), владелец её в охват не включал. Целостность до 9.4 дают Authenticode, Developer ID и аттестации (D26).

До `SHA256SUMS` `checksums` сверяет файлы с полным перечнем имён D12: для `push` тега недостающий файл — `::error::`, для `workflow_dispatch` — `::warning::` (D8, промежуточное состояние фазы 2). Одноимённый файл в двух артефактах — ошибка, перезаписи нет.

### D14. Черновик GitHub Release через `gh`, pre-release до 1.0

Решения владельца по Q2 и Q9. `publish` вызывает:

```
gh release create "$TAG" --draft --title "CodeLab $V" --notes-file notes.md [--prerelease] <файлы>
```

- `--prerelease` — для `<1.0.0` и версий с суффиксом.
- `notes.md` состоит из `release_check.dart --notes "$V"` и фиксированного примечания:
  - проверка `SHA256SUMS` (`sha256sum -c`, `Get-FileHash`) и `gh attestation verify`;
  - два формата Windows — `.msix` и `.zip` — и их отличия (D20а).

  Абзац о `SHA256SUMS` есть всегда. Абзац о `gh attestation verify` добавляется только вместе с джобом `attest` (3.5): обещать проверку аттестаций, которых нет, нельзя, и сторож не пропускает этот текст без джоба. Абзац о форматах Windows выводится, только если среди файлов выпуска есть `.msix` или `.zip` (после 2.10). В целевом состоянии (первый выпуск по тегу, D8) оба абзаца есть, и требование «GitHub Release выпуска» выполнено полностью.
- Публикует черновик владелец вручную. Канал один — GitHub Releases.
- Существующий выпуск тега — ошибка, не перезапись (по духу REL-5).

`gh` есть в образе — сторонний action публикации не нужен.

### D15. Сторож

- **`workflow_hygiene_test.dart`** — требование «Гигиена workflow CI», построчный разбор; правила — `test/support/workflow_hygiene.dart`. Сюда же входит правило D7: каждый `app-e2e-*.yml` вызывает `./.github/actions/prepare` с `link-sdk: 'true'` и не содержит своих `fvm use` и `flutter doctor`. Правило `.github/dependabot.yml` вынесено в `dependabot_test.dart` (`test/support/dependabot.dart`): другой файл и другой формат записей. Общий помощник `test/support/workflow_lines.dart` забирает и повторяющийся разбор из `ci_scope_test.dart`.
- **`release_workflow_test.dart`** — требования «Workflow выпуска», «Подпись и нотаризация артефактов» (секреты через `env:`, шаг очистки, окружение), «Аттестации происхождения» (права), «Артефакты выпуска» (параметры `msix:create`: `--sign-msix false`, `--publisher` из `vars.MSIX_PUBLISHER`) и, в фазе 3, project-site «Публикация сайта при выпуске».
- **`release_version_test.dart`** — D11.
- Правила к ещё не реализованным джобам (`sign-*`, `attest`) проверяются, только если джоб есть в файле; обязательны `verify`, `build-cli`, `build-desktop`, `checksums`, `publish` (D8, промежуточное состояние фазы 2; D26).
- **`ci_scope_test.dart`:**
  - «macOS-джобы только в app-e2e-macos.yml и release.yml»;
  - правило `guard` для `CHANGELOG.md` и новостей.
- `rules.dart` и `pubspec_allowlist_test.dart` не меняются.

### D16. Документы

- **`docs/ops/ci-and-release.md`** — новый, `docs-writer`; публикуется на сайте. Разделы:
  - workflow;
  - процесс выпуска по §22;
  - пробный прогон;
  - секреты окружения `release`: только имена и кто их создаёт, без значений;
  - требуемая конфигурация GitHub (D27) и текущее фактическое состояние;
  - Dependabot;
  - «Подпись: настройка учётных данных» — runbook владельца (D25, задача 2.16а).
- **`docs/architecture/testing.md`** — §74 (гигиена) и §74.2 «Выпуск».
- **`12-7-release-and-distribution.md`** — §12.7.8 «Переходный этап до 1.0»:
  - решение владельца 2026-12-07 (подпись в 0.x, REL-4 соблюдается);
  - расхождения 1–5 из «Context»;
  - §12.7.2 — MSIX вместо Inno Setup (снятие отклонения MSIX решением владельца, D20).
- **`AGENTS.md` §22** — после одобрения пользователя.
- **README:** сторожа, `apps/codelab_desktop/{macos,windows,linux}/README.md`. В macOS README раздел про DMG и Developer ID сверяется с подписью в CI.

### D17. Публикация сайта — собственный хостинг, джоб после `publish`

Решения владельца по Q4 и Q4a (2026-12-07): собственный хостинг, доставка — образ OCI в реестр Harbor.

**Что делает `site-deploy`** — идёт после `publish`, только для `push`, в окружении `release`:
1. **Сборка сайта:** `npm ci --ignore-scripts` и `npm run verify` в `site/` с `vars.SITE_URL` и `vars.SITE_BASE`.
2. **Образ:**
   - `docker build` по `site/Dockerfile` (новый файл, зона `site-engineer`);
   - каталог `site/dist` копируется в минимальный образ статического сервера: базовый образ закреплён по digest (`FROM <образ>@sha256:…`), сервер работает не от root, в образе только статика и конфигурация сервера;
   - Docker есть в образе раннера `ubuntu-24.04`, сторонний action сборки не нужен.
3. **Теги:**
   - обязательный тег — версия выпуска `<версия>` (без префикса `v`);
   - `latest` допустим только дополнительно к нему и в отчёте не используется: на хост образ тянется по digest (Q4b).

   В Harbor для проекта СЛЕДУЕТ включить неизменяемость тегов по шаблону версии. Это настройка владельца (D27).
4. **Вход в реестр:** `docker/login-action`, закреплённый по SHA (гигиена). Robot-учётная запись Harbor с правом только push/pull в проект сайта:
   - секреты окружения `release`: `HARBOR_ROBOT_NAME`, `HARBOR_ROBOT_SECRET`;
   - адрес, проект и имя образа — `vars.HARBOR_URL`, `vars.HARBOR_PROJECT`, `vars.SITE_IMAGE_NAME`.

   Пустой секрет или переменная — ошибка до сборки образа с именами отсутствующих (без значений).
5. **Push** тегов и запись digest (`<HARBOR_URL>/<HARBOR_PROJECT>/<SITE_IMAGE_NAME>@sha256:…`) в Step Summary — его берёт деплой на хосте (Q4b).
6. **Аттестация образа (опционально):** `actions/attest-build-provenance` по digest с `push-to-registry: true`. Права `id-token: write` и `attestations: write` у `site-deploy` — только если шаг включён. Шаг включается, когда Harbor владельца принимает OCI referrers/артефакты аттестаций; если не принимает, аттестация остаётся только в GitHub (`push-to-registry: false`). Подпись образа cosign/notation в охват не входит.

**Что вне охвата.** Всё, что происходит после push — кто и как тянет образ на хост, — вне репозитория (Q4b). Охват репозитория заканчивается push в Harbor и digest в Step Summary.

Джоб `site` в `ci.yml` по-прежнему не публикует (ADR-0003 §6). Публикация по тегу совпадает с выпущенным состоянием: `develop` описывает невыпущенное.

Альтернативы:
- rsync/ssh (рекомендация прошлой редакции) — отклонена решением владельца;
- `docker/build-push-action` — отклонена: лишний сторонний action при доступном `docker build`/`docker push`.

### D23. Поле `Maintainer` пакета `.deb` — переменные репозитория

Решение владельца по Q5a (2026-12-07): имя и адрес берутся из `vars.DEBFULLNAME` и `vars.DEBEMAIL`. Это не секреты, и в коде и workflow личных данных нет. Значения задаёт владелец.

Без переменных:
- пробный прогон собирает `.deb` с заглушкой (`CodeLab CI <noreply@invalid>`) и выводит `::warning::`;
- выпуск по тегу падает в `build-desktop` для Linux с `::error::`, которая называет отсутствующую переменную.

### D24. Нотаризация — ключ API App Store Connect

Решение владельца по Q12 (2026-12-07): ключ API App Store Connect (`.p8`, Key ID, Issuer ID), а не Apple ID с паролем приложения. Ключ отзывается отдельно и не привязан к личной учётной записи. Имена `APPSTORE_KEY_ID`/`APPSTORE_ISSUER_ID` уже используются в `deploy:macos:appstore`. Роль ключа — минимальная, достаточная для `notarytool`.

### D25. Учётные данные подписи создаёт владелец; runbook — в `docs/ops/`

Учётные записи создаёт и настраивает только владелец: Apple Developer Program, сертификат Developer ID, ключ API App Store Connect, сертификат или облачная подпись Authenticode (Q11), robot-учётная запись Harbor. Для этого нужны его личные учётные записи и платёжные данные. Агенты эти учётные данные не создают, не запрашивают и не хранят; они пишут workflow и документацию.

Пошаговый runbook с проверочными командами и без значений секретов — раздел «Подпись: настройка учётных данных» в `docs/ops/ci-and-release.md` (задача 2.16а, `docs-writer`). Настройка не блокирует фазу 1.

### D19. Подпись входит в pipeline; сертификаты предоставляет владелец

Решение владельца 2026-12-07 по Q1:
- **macOS** — Developer ID Application, hardened runtime, нотаризация `notarytool` и `stapler`, порядок §12.7.2 (без `--deep`, вложенный код раньше `.app`).
- **Windows** — Authenticode SHA-256 с отметкой времени RFC 3161 на `codelab_desktop.exe` и DLL плагинов (до упаковки), `codelab.exe`, `codelab-agent.exe` и пакете `.msix`. Архивы zip не подписываются (D20а).

Что не подписывается:
- `flutter_windows.dll` — готовый бинарь движка Flutter, мы его не собираем, поэтому нашим сертификатом не подписывается. DLL плагинов, собранные нашей сборкой из исходников, подписываются вместе с `codelab_desktop.exe` (решение владельца 2026-12-07, D20а);
- `codelab` и `codelab-agent` для Linux — подписи уровня ОС на Linux нет (§12.7.2), целостность дают суммы и аттестации.

Бинари CLI `macos-arm64` подписываются с hardened runtime и нотаризуются в zip без сшивания: голый Mach-O тикет не принимает (§12.7.2).

**Entitlements бинарей CLI под hardened runtime.** По умолчанию — без entitlements. Если AOT-бинарь `dart compile exe` под hardened runtime не стартует, минимальное нужное право выбирается по журналу первого выпуска по тегу (2.14, после фазы 3) и записывается в этот D с причиной. Пробный прогон `workflow_dispatch` идёт без окружения и без секретов (D21) и ничего не подписывает, поэтому «прогона с подписью» до 2.14 не бывает; до него владелец МОЖЕТ проверить запуск AOT-бинаря под hardened runtime локально своим сертификатом (runbook, D25). JIT и `disable-library-validation` у app не включаются (§12.7.2).

Альтернатива — отложить подпись до 1.0 (прежняя редакция). Снята решением владельца.

### D20. Windows — подписанный MSIX средствами пакета `msix`

Решение владельца 2026-12-07: установщик Windows — MSIX. Он уже собирается в репозитории: скрипт `build:windows:msix` вызывает `fvm dart run msix:create`, dev-зависимость `msix` (`^3.18.0`, версия закреплена `pubspec.lock`), блок `msix_config` в `apps/codelab_desktop/pubspec.yaml`:
- `identity_name: com.openidealab.codelab`;
- `publisher_display_name: CodeLab`;
- `msix_version: 0.1.0.1`;
- `sign_msix: true` — для разработки подписывает тестовым сертификатом пакета;
- `install_certificate: false`.

`.msi`/WiX и Inno Setup не используются.

**Релизная сборка переопределяется параметрами командной строки, без правки `pubspec.yaml` для разработки.** `msix:create` читает аргументы раньше `msix_config` (проверено по `msix` 3.18.0, `lib/src/configuration.dart`):
- `--sign-msix false` — пакет не подписывает тестовым сертификатом;
- `--publisher "<DN>"` — при `sign_msix=false` обязателен: пакет падает без публикатора;
- `--build-windows false` — упаковывает уже собранный и подписанный каталог `Release`;
- `--output-name` и `--output-path` — имя и каталог по схеме D12.

`--version` не передаётся: источник — `msix_version` в pubspec, его сверяет D11. Вызов идёт из `apps/codelab_desktop` напрямую (`working-directory`), **не** через `melos exec`: он режет аргументы по пробелам, и публикатор `CN=CodeLab Dry Run` обрезался до `CN=CodeLab` (найдено пробным прогоном 47836322530); `--publisher` передаётся в двойных кавычках. Локальный `build:windows:msix` остаётся прежним и по-прежнему подписывает тестовым сертификатом.

**Публикатор = Subject сертификата.** Атрибут `Publisher` манифеста MSIX ДОЛЖЕН побайтно совпадать с полем Subject (DN) сертификата Authenticode, иначе `signtool sign` отклоняет пакет. Поэтому:
- DN хранится в переменной репозитория `vars.MSIX_PUBLISHER` — не секрет, это публичная часть сертификата;
- workflow передаёт его в `--publisher`;
- владелец берёт DN из выбранного сертификата (Q11):
  - (а) Trusted Signing — Subject профиля сертификата в портале Azure;
  - (б) облачный сертификат УЦ — Subject из выданного сертификата (`certutil -dump` или свойства сертификата);
  - (в) `.pfx` — `Get-PfxCertificate` → `Subject`;
- первым шагом после подписи `sign-windows` извлекает `Publisher` из `AppxManifest.xml` пакета и сравнивает с Subject подписи (`Get-AuthenticodeSignature`). Расхождение — `::error::` с обоими DN.

Runbook (2.16а) и `apps/codelab_desktop/windows/README.md` объясняют это владельцу.

**Порядок в `sign-windows`:**
1. Подписать в каталоге `Release` всё, что собирает наша сборка: `codelab_desktop.exe` и DLL плагинов (кроме `flutter_windows.dll`, D19). Подписать `codelab.exe` и `codelab-agent.exe`.
2. Проверить подписи шага 1: `signtool verify /pa /v` и наличие отметки времени (D22).
3. Собрать из подписанного каталога:
   - `codelab-app-<v>-windows-x64.zip` (D20а);
   - zip CLI.
4. `msix:create --build-windows false --sign-msix false --publisher "$MSIX_PUBLISHER" …` — из того же подписанного каталога.
5. Подписать `.msix` по варианту Q11 (signtool + KSP провайдера, action Trusted Signing или `.pfx`).
6. Проверить: `signtool verify /pa /v` и наличие отметки времени для `.msix` (D22), совпадение публикатора.

Архивы не подписываются: формат zip подписи Authenticode не несёт. Их целостность дают подписи файлов внутри, `SHA256SUMS` и аттестации (D26).

Пробный прогон без секретов (D21): шаги 1, 2, 5 и 6 пропускаются с `::warning::`, а пакет собирается с `--sign-msix false` и публикатором `vars.MSIX_PUBLISHER` или заглушкой `CN=CodeLab Dry Run`. Такой неподписанный `.msix` установить нельзя — это ожидаемо, он проверяет только упаковку.

**Характеристики MSIX** вместо прежнего решения «per-user `.msi`»:
- установка для текущего пользователя без прав администратора;
- обновление поверх — по `identity_name` и росту версии пакета;
- чистое удаление через «Приложения»;
- поддержка — Windows 10 1809 и новее (минимальная версия манифеста `msix`);
- установка только пакета с подписью доверенного издателя. Сертификат публичного УЦ или Trusted Signing доверен по умолчанию; иначе `Add-AppxPackage` падает с ошибкой доверия — обычно `0x800B010A` или `0x800B0109` (точный код зависит от причины: цепочка не строится до корня или корень не доверен; сверить с документацией Windows). `apps/codelab_desktop/windows/README.md` сейчас называет только `0x800B010A` — правка в задаче 2.16;
- идентичность пакета включает издателя (`Publisher`): пакет с другим Subject — другой пакет, он не обновляет установленный поверх (риск ротации — «Risks / Trade-offs»).

**Версия MSIX** — `MAJOR.MINOR.PATCH.N`, четыре числа до 65535. `N` равен номеру сборки из `version` desktop (`0.1.0+1` → `0.1.0.1`). Суффикс пре-релиза в версию MSIX не входит. Номер сборки обязан расти между выпусками одной `MAJOR.MINOR.PATCH` (например, `0.2.0-beta.1+1` → `0.2.0.1`, `0.2.0-beta.2+2` → `0.2.0.2`), иначе MSIX не обновится поверх. Правило — в D11 и требовании «Согласованность версии выпуска».

Альтернативы:
- `.msi` на WiX (прошлая редакция) — отменена решением владельца;
- Inno Setup (§12.7.2) — отменена тем же решением;
- `.zip` каталога `Release` как дополнение к MSIX — принят решением владельца по Q13, D20а.

### D20а. Дополнительный `.zip` каталога `Release` — неупакованный путь

Решение владельца 2026-12-07 по Q13: рядом с `.msix` выпускается `codelab-app-<v>-windows-x64.zip`. Это весь каталог `apps/codelab_desktop/build/windows/x64/runner/Release` после подписи: `codelab_desktop.exe`, `flutter_windows.dll`, `data\` и DLL плагинов.

**Как собирается.** Шагом workflow в `sign-windows` (`Compress-Archive` PowerShell) после подписи, без нового скрипта Melos — так же, как `.dmg` и zip CLI.
- Почему не скрипт: архив нужен только выпуску и только из подписанного каталога, а локально `windows/README.md` уже даёт команду `Compress-Archive`.
- Скрипт `build:windows:zip` дал бы второй путь, не совпадающий с релизным (локально без подписи) — лишняя церемония (§13).
- Новых зависимостей нет: PowerShell есть в образе.

**Чем отличается от MSIX.** Zip запускается неупакованным, ровно как сборка, которую проверяет приёмка app:
- запись в `%APPDATA%`/`%LOCALAPPDATA%` не перенаправляется;
- данные app (`shared_preferences`, журналы) лежат там же, где у сборки из исходников;
- обновления нет — новая версия распаковывается поверх или рядом;
- удаление — удаление каталога;
- работает на Windows ниже 1809 в пределах поддержки Flutter;
- права администратора не нужны;
- SmartScreen оценивает подписанный `codelab_desktop.exe` по репутации издателя.

Данные zip-установки и MSIX-установки разные: перенос между форматами не делается.

**Документация.** Публичная документация (`apps/codelab_desktop/windows/README.md`, примечания выпуска, при необходимости `docs/user/`) ДОЛЖНА называть оба формата и их отличия: где хранятся данные, как обновлять и удалять, требования к Windows (2.16).

Альтернатива — только MSIX (рекомендация прошлой редакции) — отменена решением владельца.

### D21. Секреты только в окружении `release`; поведение без секретов

Секреты создаёт владелец в окружении `release`. В репозитории, переменных репозитория и журналах их нет. Имена:

| Секрет | Для чего | Джоб |
|---|---|---|
| `MACOS_CERTIFICATE_P12_BASE64` | сертификат Developer ID Application с ключом, `.p12` в base64 | `sign-macos` |
| `MACOS_CERTIFICATE_PASSWORD` | пароль `.p12` | `sign-macos` |
| `APPSTORE_API_KEY_P8_BASE64` | ключ API App Store Connect для `notarytool`, `.p8` в base64 | `sign-macos` |
| `APPSTORE_KEY_ID`, `APPSTORE_ISSUER_ID` | идентификаторы ключа API (те же имена, что у `deploy:macos:appstore`) | `sign-macos` |
| набор Authenticode по Q11 | (а) Trusted Signing — секретов нет: OIDC, идентификаторы в `vars.`; (б) облачная подпись УЦ — учётные данные провайдера, имена по его документации; (в) `WINDOWS_CERTIFICATE_PFX_BASE64`, `WINDOWS_CERTIFICATE_PASSWORD` | `sign-windows` |
| `HARBOR_ROBOT_NAME`, `HARBOR_ROBOT_SECRET` | robot-учётная запись Harbor для push образа сайта (D17) | `site-deploy` |

Не секреты, а переменные репозитория (`vars.`):
- `APPLE_TEAM_ID`;
- `HARBOR_URL`, `HARBOR_PROJECT`, `SITE_IMAGE_NAME`;
- `MSIX_PUBLISHER` — Subject (DN) сертификата Authenticode (D20);
- идентификаторы Azure при Q11 (а);
- `SITE_URL`, `SITE_BASE`;
- `DEBFULLNAME`, `DEBEMAIL` (Q5a).

Пароль временной связки ключей macOS генерируется в джобе и нигде не хранится.

**Обращение с секретами:**
- передаются в шаг через `env:`, не подставляются в текст `run:`;
- файлы сертификатов пишутся в `$RUNNER_TEMP`;
- временная связка ключей и файлы удаляются шагом `if: always()`;
- сторож проверяет `env:` и шаг очистки (D15).

**Поведение без секретов:**
- **`push` тега.** Первый шаг подписывающего джоба проверяет, что все нужные секреты не пусты. Иначе — `::error::missing signing secrets: <имена>` без значений, джоб красный. `checksums`, `attest` и `publish` не запускаются. Выпуска без подписи по тегу не бывает (REL-4). Пока подписывающих джобов нет (до 2.10), то же гарантирует проверка полноты в `checksums` (D8, D13).
- **`workflow_dispatch`.** Окружение `release` разрешено только тегам `v*` (D27), поэтому пробный прогон идёт без окружения и без секретов:
  - `.dmg` собирается из ad-hoc `.app`, `.msix` — из неподписанных `.exe` с `--sign-msix false` (D20);
  - подпись, нотаризация и их проверка пропускаются с `::warning::unsigned dry-run build`.

  Так пробный прогон проверяет сборку и упаковку до появления секретов. Подпись, нотаризацию и их проверку он не выполняет: «пробного прогона с подписью» нет. В CI они впервые проверяются на первом выпуске по тегу (2.14, после фазы 3); до него корректность учётных данных владелец проверяет локальными командами runbook (D25).
- **Привязка окружения только к `push`.** Предпочтительно выражение в `environment:`. Если GitHub не принимает пустое имя окружения для `workflow_dispatch`, джоб делится на два с общим скриптом упаковки: `sign-*` (`push`, окружение `release`) и `package-*-unsigned` (`workflow_dispatch`). Выбор фиксируется при реализации (задача 2.10) и проверяется сторожем.

**Ревью.** Окружение требует одобрения владельца на каждое развёртывание. `sign-macos` и `sign-windows` идут параллельно и одобряются вместе; `publish` и `site-deploy` — второй точкой. Двойное одобрение — осознанная цена: подпись и публикация — разные решения.

Альтернатива — проверить секреты до сборки отдельным джобом в окружении. Отклонена: лишняя точка одобрения; цена позднего падения — минуты сборки.

### D22. Проверка подписи — шаги подписывающих джобов

Проверки по §12.7.10:
- **macOS:**
  - `codesign --verify --strict -vv` для `.app`;
  - `codesign -dvv` содержит `flags=0x10000(runtime)` и `Authority=Developer ID Application`;
  - `spctl -a -vv -t exec` для `.app` и `spctl -a -vv -t open --context context:primary-signature` для `.dmg` — `accepted`;
  - `xcrun stapler validate` для обоих;
  - `codesign --verify` и запуск `--version` для бинарей CLI.
- **Windows** — `signtool verify /pa /v` для `codelab_desktop.exe` и DLL плагинов, `codelab.exe`, `codelab-agent.exe` и `.msix`, плюс совпадение `Publisher` манифеста с Subject подписи (D20).
  - Наличие отметки времени RFC 3161 проверяется тоже, но **ключ `signtool verify` для неё не зафиксирован**: ключ `/tsp` в прежней редакции не подтверждён документацией. Проверка отметки времени — по документации `signtool` на дату реализации 2.10 (ключ сверить); выбранный способ (ключ `signtool` или чтение отметки времени из `Get-AuthenticodeSignature`, поле `TimeStamperCertificate`) записывается в этот D с источником.

Падение проверки делает джоб красным до загрузки артефактов.

### D26. Аттестации происхождения — да, SBOM — нет

Решение владельца по Q6. Джоб `attest` (фаза 3) вызывает `actions/attest-build-provenance` (по SHA) для каждого файла `SHA256SUMS`, после `checksums` и до `publish`. Права `id-token: write` и `attestations: write` есть только у него. Проверка пользователем — `gh attestation verify` (§12.7.6). SBOM не создаётся.

Правило сторожа «`publish` зависит от `checksums` и `attest`» условное: зависимость от `attest` требуется, только если джоб `attest` есть в `release.yml`. До 3.5 его нет, и выпуск по тегу закрыт проверкой полноты в `checksums` (D8, промежуточное состояние фазы 2). Задача 3.5 добавляет `attest` в `needs` `publish` и абзац о `gh attestation verify` в примечание выпуска (D14).

### D27. Требуемая конфигурация GitHub

Решения владельца по Q3 и Q7. Настраивает владелец; change описывает конфигурацию в `docs/ops/ci-and-release.md` и не меняет её сам.
- **Ruleset `develop`:**
  - pull request, обязательный статус `ci`;
  - запрет удаления и force push.
- **Ruleset `master`:**
  - pull request, обязательные статусы `ci`, `app-e2e-windows`, `app-e2e-macos`, `app-e2e-linux`;
  - только метод merge commit;
  - запрет удаления и force push.

  Ruleset отдельный: в общем pull request в `develop` ждали бы статусов приёмки, которые там не запускаются.
- **Ruleset тегов `refs/tags/v*`:** создание только владельцем, запрет удаления и перемещения.
- **Окружение `release`:**
  - правило развёртывания — только теги `v*`;
  - обязательный ревьюер — владелец;
  - секреты D21.
- **Harbor** (D17): robot-учётная запись с правом только push/pull в проект сайта; правило неизменяемости тегов версии; при аттестации образа — поддержка OCI referrers.

### D18. Что не меняется

- `ci.yml`: состав, `fullJobs`, `check`, итоговый `ci`, события.
- Приёмка app: события, критерий сводки (PR #592), экран, лимиты, ad-hoc подпись debug-сборки.
- Текст скриптов Melos сборки, `project.pbxproj`, entitlements, код `lib/`. `msix_config` меняется только по задаче 2.9: возможный ключ `publisher` для локальной сборки без подписи — по итогам; релиз переопределяет параметры аргументами (D20).
- Граф пакетов `README.md`.

**Пакеты по ADR-0002.** Библиотечные пакеты `codelab_<сторона>_<слой>` не меняются, меняются только тесты `codelab_architecture_tests`. Новый код вне pub workspace: `tool/release/`, `site/Dockerfile` (не Dart). Направление зависимостей прежнее: сторож импортирует `tool/release/` относительным путём, как `tool/ci/`.

(Решения по Q2, Q8, Q9 и Q10 вошли в D14, D12 и D2; по Q4a — в D17, по Q5a — в D23, по Q12 — в D24.)

## Risks / Trade-offs

- **Release-сборка app не проходила приёмку** (приёмка — debug). Снижение: пробный прогон (неподписанные release-артефакты), ручной запуск подписанных артефактов первого выпуска по тегу (2.14) на трёх ОС по чек-листу, черновик выпуска до ручной публикации.
- **Hardened runtime и AOT-бинари Dart.** `dart compile exe` под hardened runtime может потребовать entitlement. Пробный прогон этого не покажет: он идёт без секретов и не подписывает (D21). Подпись и нотаризация в CI впервые проверяются на первом выпуске по тегу (2.14, после фазы 3); до него — локальные проверки владельца по runbook (D25): подпись своим сертификатом с `--options runtime` и запуск `--version`. Решение пишется в D19 с причиной; выпуск 2.14 остаётся черновиком до ручной проверки, поэтому красный `sign-macos` ничего не публикует.
- **Подпись бинарей `dart compile exe`.** Если формат бинаря несовместим с `codesign` на закреплённом SDK, это красный `sign-macos` с причиной в журнале, а не тихий дефект.
- **MSIX и поведение app в пакете.** Приёмка идёт неупакованной debug-сборкой и проверяет путь zip (D20а) — тот же неупакованный запуск, только в release-режиме. Поведение в пакете она не ловит. §12.7.2 отклонял MSIX ради поведения, которое меняется в пакете полного доверия:
  - запись в `%APPDATA%`/`%LOCALAPPDATA%` перенаправляется в каталог пакета — затрагивает `shared_preferences` и журналы app, и, возможно, дочерние процессы, если они запускаются в контексте пакета;
  - запуск внешних агентов и терминалов из пакета;
  - `codelab` в `PATH` MSIX не ставит — CLI поставляется отдельным zip.

  Запись в `~/.codelab` (профиль пользователя вне AppData) не виртуализируется, но это проверяется.

  Снижение: отдельный чек-лист MSIX в первом подписанном выпуске (2.14) — установка `.msix`, подключение встроенного и внешнего агента, терминал, расположение `~/.codelab` и данных app, обновление поверх, удаление. До исправления несовместимости у пользователя есть zip. Обнаруженная несовместимость — отдельный change, не обход в workflow.
- **Два формата Windows — разные данные.** Пользователь, сменивший zip на MSIX или обратно, не увидит прежних настроек app: AppData виртуализирована только в MSIX. Снижение: отличия названы в документации и примечаниях выпуска (D20а); переноса нет.
- **Zip без подписи контейнера.** Подменённый архив обнаруживается по `SHA256SUMS` и аттестации, а подменённый `.exe` внутри — по Authenticode.
- **Доверенный издатель.** Без публичного сертификата или Trusted Signing `.msix` не устанавливается (обычно `0x800B010A` или `0x800B0109`, D20), поэтому неподписанный пакет пробного прогона установить нельзя. Расхождение `Publisher` и Subject ломает подпись — проверка D20.
- **Версия MSIX не растёт** при повторной сборке одной версии — обновление не ставится. Снижение — правило номера сборки D11/D20.
- **Windows ниже 10 1809** не поддерживается — в примечаниях выпуска.
- **Authenticode (Q11).** Условия Trusted Signing и УЦ меняются. Выбранный вариант может оказаться недоступен владельцу — тогда переход к (б) меняет только шаг `sign-windows` и набор секретов, но не структуру workflow.
- **Harbor.** Неизменяемость тегов и поддержка OCI referrers (для аттестации образа) зависят от версии и настроек Harbor владельца. Без referrers аттестация образа остаётся только в GitHub (D17). Отсутствие правила неизменяемости позволило бы перезаписать тег версии — пункт чек-листа D27.
- **Отзыв или истечение сертификатов** — выпуск падает в `sign-*` с понятной причиной. Отметка времени сохраняет действительность уже выпущенных подписей.
- **Смена Subject сертификата Authenticode при ротации.** Идентичность MSIX включает издателя (`Publisher` = Subject, D20). Новый сертификат с другим Subject (другое имя организации, другой УЦ или переход между вариантами Q11) даёт другой пакет: у пользователей он не обновляет установленный `.msix` поверх, а ставится рядом с отдельными данными. Снижение: Subject НЕ меняется без нового OpenSpec change (миграция пользователей, примечание выпуска); перед ротацией владелец сверяет Subject нового сертификата с `vars.MSIX_PUBLISHER` и с `Publisher` последнего выпущенного `.msix` (runbook D25, «Ротация и отзыв»). Совпадение Subject при ротации того же издателя сохраняет обновление поверх; сверить с документацией MSIX на дату ротации.
- **Утечка секретов.** Секреты только в окружении с ревьюером и только для тегов `v*`, через `env:`, с очисткой `if: always()`, без загрузки временных файлов в артефакты. Сторож проверяет форму; GitHub маскирует значения в журнале.
- **Закреплённое без обновлений устаревает.** Снижение — Dependabot. Его pull request не запускают приёмку app и `release.yml`; обновление action подписи пробный прогон не проверит (он не подписывает, D21) — оно проверится на ближайшем выпуске по тегу, который остаётся черновиком до ручной проверки.
- **Гонка `verify` и `ci`.** Опрос до 60 минут; повторный запуск `verify` — штатный путь.
- **Отмена и повтор.** Без `cancel-in-progress`. Существующий выпуск не перезаписывается. Частичный черновик удаляет владелец.
- **Раннеры с конечным сроком** (`ubuntu-22.04-arm`, `windows-2022`) — сдвиг виден по пробному прогону.
- **Строковый разбор YAML в стороже** — общий помощник и негативные тесты.
- **ACP, разрешения, containment и данные пользователя** не затрагиваются: код продуктов не меняется, дымовая проверка — существующий `initialize`.
- **Allowlist ядра (PKG-2) и web-безопасность** не затрагиваются.

## Open Questions

Решения получены 2026-12-07 и оформлены выше:
- Q1 → D19, D21, D22;
- Q2, Q9 → D14;
- Q3, Q7 → D27;
- Q4 → D17;
- Q5 → D12, D20;
- Q6 → D26;
- Q8 → D12;
- Q10 → D2;
- Q4a → D17;
- Q5a → D23;
- Q12 → D24;
- Q13 → D20а.

Открыты два вопроса.

- **Q4b. Доставка образа сайта из Harbor на хост.** Охват репозитория заканчивается push и digest в Step Summary (D17). Варианты:
  - (а) деплой на хосте владельца вне репозитория, по digest:
    - вебхук Harbor на push в проект запускает на хосте скрипт `docker pull <образ>@sha256:…` и перезапуск;
    - либо GitOps (Argo CD/Flux) с ручным обновлением digest в репозитории инфраструктуры;
  - (б) watchtower или аналог, следящий за тегом — тянет по тегу, а не по digest, и обновляет без контроля;
  - (в) ручной `docker pull` по digest из Step Summary;
  - (г) джоб в `release.yml`, который сам заходит на хост (SSH) и перезапускает контейнер — ещё один секрет с доступом к хосту.

  **Рекомендация: (а) с pull по digest.** Обновление идёт на хосте владельца, CI не получает доступа к серверу. Для 0.x допустимо (в). Watchtower по `latest` не использовать. Ответ на Q4b задачи репозитория не блокирует: 3.1–3.3 заканчиваются push в Harbor. Ответ записывается в `docs/ops/ci-and-release.md` (задача 3.3).
- **Q11. Способ подписи Authenticode.** Всё ниже — по общедоступным условиям провайдеров на момент подготовки. **Применимость к владельцу или организации проверить на дату настройки:** страна, тип владельца, возраст организации, цены. Варианты:
  - **(а) Azure Trusted Signing (Artifact Signing).**
    - Как работает: сервис Microsoft, сертификат выпускает и хранит Microsoft, ключ в HSM. Вход из GitHub — OIDC (федеративное удостоверение Microsoft Entra ID): секретов в GitHub не хранится.
    - Ограничения: требования к стране и типу владельца (организация или индивидуальный разработчик), к проверке личности или организации; для организаций — к сроку существования. Ежемесячная плата.
    - Workflow: `azure/login` и action подписи Trusted Signing, закреплённые по SHA.
    - Переменные `vars.`: `AZURE_TENANT_ID`, `AZURE_CLIENT_ID`, `AZURE_SUBSCRIPTION_ID`, адрес сервиса (endpoint), имя учётной записи подписи, имя профиля сертификата.
    - У `sign-windows` появляется `id-token: write` — правка дельты «Workflow выпуска» и сторожа в задаче 2.10.
  - **(б) Облачная подпись сертификатом OV/EV удостоверяющего центра** (SSL.com eSigner, DigiCert KeyLocker и аналоги).
    - Как работает: ключ в HSM УЦ, подпись через утилиту или KSP провайдера с `signtool`.
    - Секреты: учётные данные провайдера в окружении `release`, имена по документации провайдера. Например, для eSigner — логин, пароль, идентификатор учётных данных, секрет TOTP; для KeyLocker — API-ключ, клиентский сертификат и пароль, отпечаток сертификата.
    - Годовая плата за сертификат и подписи. Меньше ограничений по стране.
  - **(в) Локальный `.pfx`.**
    - Секреты: `WINDOWS_CERTIFICATE_PFX_BASE64`, `WINDOWS_CERTIFICATE_PASSWORD`.
    - Только если УЦ ещё выдаёт сертификат с экспортируемым ключом. По требованиям CA/B Forum с 2023 года новые OV/EV-сертификаты для подписи кода выдаются с ключом в аппаратном хранилище, так что вариант, скорее всего, недоступен.

  Шаг `sign-windows` (2.10) при любом варианте:
  - подпись `codelab_desktop.exe`, `codelab.exe`, `codelab-agent.exe`, затем `.msix`: SHA-256, отметка времени RFC 3161;
  - Subject сертификата задаёт `vars.MSIX_PUBLISHER` (D20).
  - проверка `signtool verify /pa /v` и наличия отметки времени — по документации `signtool` на дату реализации 2.10 (ключ сверить; `/tsp` не подтверждён, D22).

  **Рекомендация: (а), если владелец проходит по условиям Trusted Signing**: нет хранимых секретов, ключ у Microsoft, низкая цена. **Иначе (б).** (в) — только при подтверждённой доступности.

  Задача 2.10 в части Windows зависит от Q11. Runbook (2.16а) описывает все три варианта, настройка фазу 1 не блокирует.
