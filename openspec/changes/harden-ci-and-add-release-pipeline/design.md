## Context

**Что есть (проверено по файлам и API GitHub 2026-12-07).**

- `ci.yml` — проверка кода:
  - джобы `scope` → `checks` (матрица из `tool/ci/affected.dart`) и `site` → `parity` → итоговый `ci`;
  - события: pull request, push в `master` и `develop`, ночь, `workflow_dispatch`;
  - права `contents: read`, `timeout-minutes` у каждого джоба;
  - concurrency с `run_id` для `workflow_dispatch` и `sha` для push.
- `app-e2e-{windows,macos,linux}.yml` — приёмка app на pull request в `master` и по `workflow_dispatch`:
  - права `contents: read`, лимит 120 минут;
  - группа concurrency — `app-e2e-<ос>-${{ github.ref }}` без `run_id`;
  - `persist-credentials: false` — только у Linux;
  - на macOS `brew install displayplacer` без версии, на Linux `apt-get install` без версий.
- `.github/actions/prepare` — `setup-dart`, кэш `~/fvm` и pub-cache по ключу `fvm-<os>-hash(.fvmrc, pubspec.lock)`, `dart pub global activate fvm` без версии, `fvm install`, `flutter pub get`, генерация кода.
- Все внешние actions подключены по тегу: `checkout@v4`, `setup-dart@v1`, `cache@v4`, `setup-node@v4`, `upload-artifact@v4`, `download-artifact@v4`. Закрепление по SHA отложено решением Q9 `add-linux-e2e-ci` на отдельную задачу для всех файлов `.github/`. `.github/dependabot.yml` нет.
- PR #592 (`feature/e2e-ci-shared-gate`, открыт) выносит критерий сводки раннера в `tool/e2e/ci_run_app_e2e.sh` и переводит на него тесты сторожа трёх workflow. Этот change считает PR влитым (задача 0.2) и критерий не трогает.
- Сторож CI: `ci_scope_test.dart` проверяет правила:
  - «Полный прогон CI совпадает с check»;
  - «macOS-джобы только в app-e2e-macos.yml»;
  - три теста «…-приёмка не идёт на pull request в develop»;
  - «Приёмка app только в своих workflow» — по всем workflow и composite actions.

  `testing.md` §74 прямо говорит: логика приёмки в общий action не выносится.
- Защита веток — один ruleset «git-flow: master и develop», общий для обеих веток:
  - запрет удаления и force push;
  - pull request обязателен, одобрений — 0, обсуждения должны быть закрыты;
  - обязательный статус — только `ci`;
  - методы merge — merge, squash и rebase.

  Защиты тегов, окружений (environments) и GitHub Pages нет. Репозиторий публичный, ветка по умолчанию — `develop`.
- Выпуск 0.1.0 собран вручную:
  - аннотированный тег `v0.1.0` на `master` (`a656d46e`);
  - раздел `CHANGELOG.md` `## 0.1.0 — 2026-11-29`;
  - новость `site/src/content/news/0.1.0.md` с той же датой;
  - во всех источниках версии — `0.1.0`: `pubspec.yaml` приложений (desktop — `0.1.0+1`), `msix_version: 0.1.0.1`, `cliVersion`, `agentVersion`, `embeddedAgentVersion`.

  Артефактов нет: «установщик появится с выпуском 1.0».
- Сборка уже описана скриптами Melos:
  - `build:cli` и `build:agent` — `scripts/build_bin.dart`, кроссплатформенно;
  - `build:windows`, `build:windows:msix` (тестовый сертификат);
  - `build:macos:dmg` (`create-dmg` из Homebrew), `build:macos:appstore`;
  - `build:linux` (`.tar.gz`), `build:linux:deb` (`dpkg-deb`, нужны `DEBFULLNAME`/`DEBEMAIL`), `build:linux:appimage`.
- Целевой выпуск 1.0 описан и принят: `12-7-release-and-distribution.md`. Там `release.yml` с джобами `verify-tag`, `build`, `sign`, `assemble`, `attest`, `publish-staging`, `smoke`, `promote`, окружение `release` с ручным одобрением, подписанный `SHA256SUMS`, каналы, `<base>` и инварианты REL-1…REL-11.

**Расхождения §12.7 с текущим состоянием.** Их надо учесть, а не скопировать:
1. REL-4 запрещает публичный релиз без подписи Developer ID и Authenticode. Решение владельца — 0.x без Developer ID. Разрешение — Q1.
2. В §12.7 ветка выпуска называется `main`, в репозитории — `master` (git flow, §22).
3. §12.7.8 требует заголовок Keep a Changelog `## [X.Y.Z] - YYYY-MM-DD`. Настоящий формат `CHANGELOG.md` — `## X.Y.Z — YYYY-MM-DD` (D10 `add-astro-site`).
4. Раннер `macos-13` для цели `macos-x64` выведен GitHub из эксплуатации (Q8).
5. Идентификатор `com.example.codelabApp` уже заменён на `com.openidealab.codelab` (0.1.0).

Исправление 2–5 и запись итога Q1 в §12.7.8 — задача документов этого change. Инварианты 1.0 не меняются.

**Ограничения владельца, не пересматриваются.**
- macOS 0.x — без sandbox и без Developer ID; подпись, нотаризация и App Store — к 1.0.
- `melos version` по пакетам — только отдельным change после 0.1.0.
- Сторож и `tool/ci` входят в охват: правило нового workflow добавляется вместе с ним.
- Device- и simulator-джобов на pull request в `develop` нет (§21).
- Секреты не хардкодятся; права — минимальные по джобам.

## Goals / Non-Goals

**Goals:**
- закрепить всё, что исполняется с токеном репозитория, и дать закреплённому механизм обновления;
- минимальные права и безопасные умолчания во всех workflow, проверяемые сторожем;
- выпуск по тегу: проверенный тег → артефакты трёх ОС и CLI/агента → суммы → GitHub Release с разделом `CHANGELOG.md`;
- согласованность версии выпуска — инвариант каждого коммита, а не ручная сверка;
- структура `release.yml`, которую задача 9.4 расширит до §12.7 (подпись, `assemble`, `attest`, `promote`) без переписывания;
- фаза 1 (укрепление CI) поставляется и откатывается независимо от фазы 2.

**Non-Goals:**
- подпись и нотаризация, установщики, каналы, `<base>`, самообновление — задача 9.4;
- `melos version`, общий файл версии, версии библиотек;
- изменение состава проверок `ci.yml` и событий приёмки app;
- настройка GitHub (rulesets, environments, Pages) — её выполняет владелец по `docs/ops/ci-and-release.md`.

## Decisions

### D1. Три фазы, первая независима

- **Фаза 1** меняет только существующие файлы `.github/`, добавляет `dependabot.yml` и тест сторожа `workflow_hygiene_test.dart`. Поведение проверок не меняется: те же джобы, события и критерии.
- **Фаза 2** добавляет `release.yml`, `tool/release/` и тесты к ним и зависит от фазы 1 только правилами гигиены, которые сразу распространяются на новый файл.
- **Фаза 3** — опции после решений владельца: сайт (Q4), аттестации (Q6).

Альтернатива — один большой pull request. Отклонена: укрепление CI полезно без выпуска, а выпуск зависит от решений Q1–Q9.

### D2. Actions закрепляются по полному SHA, обновления — Dependabot

Каждая ссылка на внешний action имеет вид `owner/repo@<40 hex> # vX.Y.Z`, включая actions внутри `prepare`. Комментарий нужен человеку и Dependabot: Dependabot обновляет SHA и комментарий вместе.

`.github/dependabot.yml`:
- `package-ecosystem: github-actions`;
- `directories: ["/", "/.github/actions/prepare"]`. Composite actions Dependabot по каталогу `/` не находит, поэтому сторож требует каталог для каждого `.github/actions/<имя>`;
- расписание `weekly`, группировка в один pull request;
- `target-branch: develop` по git flow: обновление — обычный pull request в `develop` с полным прогоном CI, потому что файл `.github/` лежит вне пакетов.

Экосистемы `npm` (`site/`) и `pub` — Q10.

Альтернативы:
- оставить теги — отклонена: тег переносим, а код action исполняется с `GITHUB_TOKEN`;
- Renovate — отклонена: второй инструмент и внешнее приложение там, где хватает встроенного Dependabot (§4);
- сторонние actions-«харденеры» — отклонены: ещё одна внешняя зависимость в цепочке, которую мы закрепляем.

### D3. Что закрепляется, а что печатается

Закрепляется то, что в нашей власти и не ломается от обновления образа раннера:
- SHA actions;
- версия FVM — одна переменная в `prepare`; сторож требует явную версию;
- Flutter — уже `.fvmrc`; Node — уже `site/.nvmrc`; npm — уже lock;
- образы раннеров релизных сборок (D12).

Системные пакеты apt и формулы Homebrew по версии не закрепляются:
- точные версии apt на `ubuntu-latest` исчезают из архива при обновлении образа, и закрепление сломало бы приёмку без изменения в репозитории;
- у Homebrew нет простого закрепления версии формулы.

Вместо этого:
- на Linux шаг диагностики печатает `dpkg-query -W` для перечня пакетов;
- на macOS `brew install` идёт с `HOMEBREW_NO_AUTO_UPDATE=1`, версия `displayplacer` печатается.

Образы раннеров приёмки остаются `-latest`: решения Q1 `add-linux-e2e-ci` и Q3 `add-macos-e2e-ci` не пересматриваются.

Альтернатива — заменить `displayplacer` своим кодом Swift на `CGConfigureDisplayWithDisplayMode`: workflow уже компилирует Swift для `NSScreen`. Отложена: это меняет недавно стабилизированную macOS-приёмку ради одной утилиты. Если `displayplacer` сломается, это будет видно по диагностике.

### D4. Минимальные права и токен

- `permissions:` верхнего уровня — у каждого workflow, без `write`.
- `write` — только на уровне джоба и только в `release.yml`:
  - `publish` — `contents: write`;
  - `site-deploy` — права хостинга по Q4.
- `actions/checkout` — всегда `persist-credentials: false`. Ни один существующий джоб не пушит. Джоб `scope` делает `git diff` по уже полученной истории (`fetch-depth: 0`), токен в `.git/config` ему не нужен.
- `verify` в `release.yml` получает `actions: read`: ему нужно читать запуски `ci` (D10).

Альтернатива — права по умолчанию для репозитория. Отклонена: правило должно быть видно в файле и проверяемо сторожем.

### D5. Concurrency приёмки как в `ci.yml`

Группа — `app-e2e-<ос>-${{ github.ref }}-${{ github.event_name == 'workflow_dispatch' && github.run_id || 'pr' }}`. `cancel-in-progress` по-прежнему только для `pull_request`. Ручные прогоны разбора одной ветки больше не вытесняют ожидающий запуск. Это то же решение, что в `ci.yml` (`testing.md` §74).

### D6. Кэш и лимиты

- В ключ кэша `prepare` добавляется `runner.arch`. Цели `linux-arm64` и `macos-arm64` (D12) иначе получили бы кэш FVM другой архитектуры по общему `restore-keys`.
- Других кэшей не добавляется: pub-cache и FVM уже кэшируются, npm кэширует `setup-node`.
- `timeout-minutes` уже есть у всех джобов; сторож делает это правилом.
- Лимит 120 минут у приёмки сужается задачами `add-*-e2e-ci` (5.5 и др.), не здесь.

### D7. Общие шаги приёмки — вход `link-sdk` у `prepare`, а не reusable workflow

После PR #592 в трёх `app-e2e-*.yml` повторяются checkout, `prepare`, «Link .fvm/flutter_sdk» и «Flutter doctor». У `prepare` появляется вход `link-sdk` (по умолчанию `'false'`), который делает:
- `fvm use --skip-pub-get --force`;
- `git checkout -- .fvmrc .gitignore`;
- `fvm flutter doctor -v`.

Запрещённых сторожем признаков приёмки в этих строках нет. Остальное остаётся в файлах workflow:
- события и `runs-on`;
- экран: Xvfb, `displayplacer`, `ChangeDisplaySettings`;
- ad-hoc подпись;
- шаг `tool/e2e/ci_run_app_e2e.sh test:e2e:app:<ос>`.

Альтернативы:
- reusable workflow (`workflow_call`) с входом ОС — отклонён:
  - `runs-on` и `on:` уходят за вход, и тесты сторожа «…не идёт на pull request в develop» теряют предмет проверки;
  - имена статусов меняются на `app-e2e-windows / <джоб>`, что ломает обязательные статусы в защите `master` (Q7);
  - логика приёмки уходит из файлов `app-e2e-*.yml` вопреки `testing.md` §74;
- матрица по ОС в одном файле — отклонена ранее (D1 `add-macos-e2e-ci`): раздельные статусы и шаги экрана;
- оставить как есть — допустимо, но три копии шага ссылки SDK уже расходились (комментарии и `persist-credentials`).

### D8. Структура `release.yml`

| Джоб | Раннер | Права | Что делает |
|---|---|---|---|
| `verify` | `ubuntu-24.04` | `contents: read`, `actions: read` | D10 |
| `build-cli` | матрица целей D12 | `contents: read` | `prepare`, `build:cli`, `build:agent`, дымовая проверка версии, переименование, `upload-artifact` |
| `build-desktop` | `macos-15`, `windows-2022`, `ubuntu-22.04` | `contents: read` | `prepare`, `flutter build <ос> --release`, упаковка по Q5, `upload-artifact` |
| `checksums` | `ubuntu-24.04` | `contents: read` | `download-artifact`, `SHA256SUMS` (D13), `upload-artifact` каталога выпуска |
| `publish` | `ubuntu-24.04` | `contents: write`; окружение по Q3 | D14; только `push` тега |
| `site-deploy` | `ubuntu-24.04` | по Q4 | фаза 3, project-site «Публикация сайта при выпуске» |

Имена джобов сохраняют соответствие §12.7.8: `verify` ≈ `verify-tag`, `build-*` ≈ `build`, `publish` ≈ `publish-staging`. Задача 9.4 вставит `sign`, `assemble`, `attest`, `smoke` и `promote` между ними, не меняя существующих. Сборка не повторяет `melos run test`: коммит тега прошёл полный `ci` на push в `master` (D10) и приёмку app на pull request в `master`.

Альтернатива — `melos run test` в каждом джобе сборки, как в §12.7.8. Отклонена для 0.x: это удвоило бы время на трёх ОС ради проверки, которую `verify` уже требует. 9.4 может вернуть её вместе с `smoke`.

### D9. События: тег мейнтейнера и пробный прогон

`release.yml` запускают `push: tags: ['v*']` и `workflow_dispatch`.

Тег ставит мейнтейнер вручную: `git tag -a vX.Y.Z` на merge commit `release/<версия>` → `master`, затем push. Так выпущен и `v0.1.0`. Почему не автоматическая постановка тега по merge в `master`:
- тег, созданный `GITHUB_TOKEN`, не запускает другие workflow, значит понадобился бы PAT или GitHub App — новый секрет с правом записи;
- выпуск — осознанное действие владельца.

Обратный merge `release/<версия>` → `develop` тоже ручной pull request по §22. Pull request, созданный `GITHUB_TOKEN`, не запускает `ci.yml`, и обязательный статус `ci` у него не появился бы. Step Summary `publish` напоминает об этом шаге.

`workflow_dispatch` — пробный прогон с любой ветки (`gh workflow run release --ref <ветка>`; файл должен быть в `develop`):
- `verify` проверяет только согласованность версии;
- сборка и `checksums` идут полностью;
- `publish` и `site-deploy` пропущены.

Это базовая линия до первого настоящего тега, как этапы `workflow_dispatch` у приёмки app (D7 `add-linux-e2e-ci`). Сборка артефактов на трёх ОС — не тест на устройстве, и на pull request `release.yml` не запускается, поэтому §21 соблюдён.

### D10. `verify`: что проверяется до сборки

Для `push` тега:
1. `git cat-file -t "refs/tags/$TAG"` = `tag` — тег аннотированный.
2. `fvm`-независимый запуск `dart tool/release/release_check.dart --tag "$TAG"` с пустым package config, как `affected.dart` в `ci.yml`. Он проверяет вид тега и согласованность версии дерева (D11).
3. `git merge-base --is-ancestor "$SHA" origin/master` — коммит достижим из `master`.
4. `gh api` — запуск workflow `ci` с `event=push`, `head_sha=$SHA`, ветка `master`, итог `success`. Если запуск идёт, `verify` опрашивает его раз в 60 с не дольше 60 минут (лимит джоба — 75). Нет запуска или итог не `success` — ошибка с ссылкой на запуск.

Приёмку app (`app-e2e-*`) `verify` не перепроверяет. Она шла на pull request в `master` по голове ветки, а не на merge commit. Гарантию даёт обязательный статус в защите `master` (Q7) и чек-лист выпуска в `docs/ops/ci-and-release.md`.

Альтернатива — искать pull request коммита через API и проверять его статусы `app-e2e-*`. Отклонена: хрупко для `hotfix/*` и повторных pull request; правило защиты ветки решает то же декларативно.

Альтернатива для п. 4 — падать сразу, если `ci` ещё идёт. Отклонена: мейнтейнер ставит тег сразу после merge, полный `ci` идёт больше 10 минут, и каждый выпуск начинался бы с ручного перезапуска.

### D11. Согласованность версии — `tool/release/`, инвариант сторожа

`tool/release/release_version.dart` — логика на `dart:io`, без пакетов, по образцу `tool/ci/ci_scope.dart`. Он:
- читает источники требования «Согласованность версии выпуска»: `version` трёх приложений, `msix_version`, три константы, раздел `CHANGELOG.md`, новость;
- сравнивает их;
- извлекает тело раздела `CHANGELOG.md` для примечаний выпуска.

`tool/release/release_check.dart` — CLI: `--tag <тег>` и `--notes <версия>`. Код выхода `0` или `1`, а `64` — ошибка использования, как `scripts/build_bin.dart`.

Тесты — `codelab_architecture_tests/test/release_version_test.dart`, по образцу `ci_scope_test.dart` для `tool/ci` и `app_e2e_plan_test.dart` для `tool/e2e`:
- модульные — на временном дереве;
- один тест — на настоящем дереве. Это делает согласованность инвариантом каждого коммита `develop` и `master`: версии меняются только в `release/*` и `hotfix/*`, и pull request оттуда всегда идёт полным прогоном.

Чтение одного файла `site/src/content/news/<версия>.md` по точному пути не противоречит сценарию project-site «Сторож не видит сайт»: сторож не обходит `site/` и не сообщает о его файлах.

Правило `ci_scope.dart`: изменение `CHANGELOG.md` или `site/src/content/news/**` добавляет `guard` к матрице. Без него pull request только с документацией не проверил бы согласованность. Прецедент — матрица целей и `guard`.

Что не проверяется:
- версии библиотечных пакетов — их будет вести `melos version` (решение владельца), и проверка здесь мешала бы тому change;
- `embeddedAgentVersion` проверяется: это версия агента, которую клиент видит в `initialize`, а не версия пакета.

Альтернативы:
- один файл `VERSION` с генерацией констант — отклонена: меняет сборку всех продуктов и предрешает change о `melos version`;
- проверка только в `release.yml` — отклонена: расхождение находилось бы после тега, а не в pull request `release/*`.

Каждый выпуск, включая `hotfix/*`, — раздел `CHANGELOG.md` и новость: project-site «Новости выпусков» требует новость на выпуск.

### D12. Цели сборки и образы раннеров

**CLI и агент** — нативный раннер на цель (§12.7.2), по умолчанию до решения Q8:

| Цель | Раннер |
|---|---|
| `linux-x64` | `ubuntu-22.04` (glibc 2.35 — нижняя граница, §12.7.2) |
| `linux-arm64` | `ubuntu-22.04-arm` |
| `macos-arm64` | `macos-15` |
| `windows-x64` | `windows-2022` |

**App:**
- macOS — `macos-15`, universal; проверка `lipo -archs` в журнале;
- Windows — `windows-2022`, x64;
- Linux — `ubuntu-22.04`, x64; системные пакеты — перечень `apps/codelab_desktop/linux/README.md`.

Образы релизных сборок закреплены версией, в отличие от приёмки. Нижняя граница glibc и SDK Xcode — свойство артефакта, а не теста.

**Подпись macOS — только ad-hoc:** `FLUTTER_XCODE_CODE_SIGN_IDENTITY: '-'`, пустые `DEVELOPMENT_TEAM` и `PROVISIONING_PROFILE_SPECIFIER`, как в приёмке (D4 `add-macos-e2e-ci`). `Release.entitlements` и `project.pbxproj` не меняются. Примечание выпуска говорит, что на macOS нужно снять карантин (`xattr -dr com.apple.quarantine`), а Windows SmartScreen предупредит о неизвестном издателе.

**Сборка и упаковка:**
- сборка — существующие скрипты Melos там, где они не тянут незакреплённых утилит: `build:cli`, `build:agent`, `build:windows`, `build:linux:deb` (`dpkg-deb` есть в образе);
- упаковка, которой в скриптах нет (zip Windows, `.dmg` через `hdiutil create -format UDZO`, переименование по схеме имён), — шаг workflow;
- `build:macos:dmg` в CI не используется: он требует `create-dmg` из Homebrew без версии. Скрипт остаётся для локальной сборки; согласовать его с `hdiutil` — Could вне этого change.

**Дымовая проверка CLI и агента:**
- `codelab --version` = `codelab <версия>`;
- агенту подаётся запрос `initialize` по stdio, в ответе проверяется версия агента. Метод и поле — существующие ACP (`initialize`, сведения о реализации агента `agent_host.dart`); новых методов нет.

**Схема имён — подмножество §12.7.2:**
- `codelab-<v>-<цель>[.exe]`, `codelab-agent-<v>-<цель>[.exe]`;
- `CodeLab-<v>-macos-universal.dmg`;
- `codelab-app-<v>-windows-x64.zip`;
- `codelab-app-<v>-linux-x64.tar.gz`, `codelab-app_<v>_amd64.deb`.

### D13. `SHA256SUMS` без подписи до 1.0

Формат — §12.7.4: вывод `sha256sum` (`<hex>  <имя>`), LF, сортировка по имени, все файлы выпуска, кроме самого `SHA256SUMS`. Сумма считается одной командой bash в `checksums` (`LC_ALL=C`), отдельный инструмент не нужен. Подпись P-256 и `SHA256SUMS.sig` — задача 9.4 (Q1). Примечание выпуска показывает команду проверки `sha256sum -c` (на Windows — `Get-FileHash`).

### D14. GitHub Release через `gh`, pre-release до 1.0

`publish` вызывает `gh release create "$TAG" --title "CodeLab $V" --notes-file notes.md [--prerelease] [--draft] <файлы>`. `gh` уже есть в образе раннера, поэтому сторонний action публикации не нужен — на одну внешнюю зависимость с правом записи меньше. `notes.md` состоит из `release_check.dart --notes "$V"` и фиксированного примечания о неподписанных сборках и проверке сумм.

Правила:
- признак `--prerelease` — для `<1.0.0` и версий с суффиксом;
- существующий выпуск тега — ошибка: не перезаписывать, по духу REL-5;
- черновик и окружение — Q9 и Q3.

### D15. Сторож

- **`workflow_hygiene_test.dart`** (новый файл) проверяет правила требования «Гигиена workflow CI». Он читает все `.github/workflows/*.yml` и `.github/actions/**/action.yml` построчно, без пакета `yaml` — как существующие тесты `ci_scope_test.dart`. Разбор отступов (джобы, `permissions:`, `concurrency:`) выносится в общий помощник `test/support/workflow_lines.dart` вместе с уже повторяющимся разбором `runs-on` и `on:` из `ci_scope_test.dart`; это рефакторинг без изменения проверок.
- **`release_workflow_test.dart`** — форма `release.yml` (требование «Workflow выпуска»).
- **`release_version_test.dart`** — D11.
- **`ci_scope_test.dart`:**
  - тест «macOS-джобы только в app-e2e-macos.yml» → «…и release.yml»: множество исключений из одного файла становится двумя;
  - новые тесты правила `guard` для `CHANGELOG.md` и новостей.
- `rules.dart` (импорты) и `pubspec_allowlist_test.dart` не меняются: новых пакетов, зависимостей и импортов между пакетами нет. Пакет сторожа зависимостей не получает.

### D16. Документы

- **`docs/ops/ci-and-release.md`** — новый, `docs-writer`; публикуется на сайте. Разделы:
  - workflow и когда они идут;
  - процесс выпуска шаг за шагом по §22;
  - пробный прогон;
  - **требуемая конфигурация GitHub:**
    - ruleset `develop` — `ci`;
    - отдельный ruleset `master` — `ci`, `app-e2e-windows`, `app-e2e-macos`, `app-e2e-linux`, метод merge commit;
    - ruleset тегов `v*`;
    - окружение по Q3;
    - Pages по Q4;
  - обращение с pull request Dependabot.

  Здесь же — текущее фактическое состояние ruleset из «Context», чтобы расхождение было видно.
- **`docs/architecture/testing.md` §74** — абзац о гигиене workflow (нормы — ссылкой на требование) и подраздел §74.2 «Выпуск»: уровень проверок выпуска, связь `verify` → `ci`, почему приёмка не перепроверяется (D10).
- **`12-7-release-and-distribution.md` §12.7.8** — «Переходный этап до 1.0»: ссылка на этот change, итог Q1 по REL-4, исправление расхождений 2–5 из «Context».
- **`AGENTS.md` §22** — только после одобрения пользователя: тег на merge commit запускает `release.yml`, выпуск проверяется `verify`, обратный merge — ручной pull request.
- **README и `doc/` приложений и сторожа** — `docs-writer`: `packages/dart/codelab_architecture_tests/README.md` (новые тесты), `apps/codelab_desktop/{macos,windows,linux}/README.md` (сборка выпуска в CI, имена артефактов), `docs/ops/README.md` (оглавление).

### D17. Публикация сайта — только из `release.yml`, после `publish`

Сайт собирается из документации ветки. Публикация по тегу совпадает с выпущенным состоянием: `master` = выпуск, а `develop` описывает невыпущенное. Хостинг (Q4) задаёт права и шаги джоба. Адрес и префикс — переменные репозитория `vars.SITE_URL` и `vars.SITE_BASE`, не секреты и не код. Джоб `site` в `ci.yml` по-прежнему не публикует (ADR-0003 §6).

Альтернатива — публикация на каждый push в `master`. Равноценна при git flow, но разносит выпуск и сайт по двум workflow. Отклонена ради одной точки выпуска.

### D18. Что не меняется

- `ci.yml`: состав джобов, `fullJobs`, `check`, итоговый `ci`, события, `FULL_REASON`.
- Приёмка app: события запуска, критерий сводки (`ci_run_app_e2e.sh`, PR #592), экран, лимиты.
- Скрипты Melos сборки — кроме использования в CI, их текст не меняется.
- Код `lib/` пакетов и приложений, `project.pbxproj`, entitlements, `msix_config`.
- Граф пакетов `README.md`.

**Затронутые пакеты по ADR-0002:** библиотечные пакеты `codelab_<сторона>_<слой>` не меняются; меняются только тесты `codelab_architecture_tests` (пакет без стороны, только тесты). Новый код — вне pub workspace: `tool/release/`, как `tool/ci/` и `tool/e2e/`. Направление зависимостей не меняется: `tool/release/` не импортирует пакеты, сторож импортирует `tool/release/` относительным путём, как `tool/ci/`.

## Risks / Trade-offs

- **Release-сборка app не проходила приёмку.** Приёмка идёт debug-сборкой, а выпуск — release; ошибка только release-режима (tree shaking, AOT, подпись) дойдёт до пользователя. Снижение:
  - пробный прогон D9 перед первым тегом;
  - ручной запуск артефактов на трёх ОС — пункт чек-листа выпуска в `docs/ops/ci-and-release.md`;
  - pre-release до 1.0.
- **Неподписанные артефакты.** Gatekeeper и SmartScreen предупреждают; пользователь может привыкнуть обходить предупреждения. Снижение: pre-release, явное примечание, `SHA256SUMS`; подпись — 9.4. Противоречие с REL-4 — Q1.
- **Закрепление по SHA без обновлений устаревает.** Снижение: Dependabot (D2). Каждый его pull request — полный прогон CI; приёмку app он не запускает, поэтому обновление actions, затрагивающее только `app-e2e-*`, проверится на следующем выпуске или по `workflow_dispatch`.
- **Гонка `verify` и `ci`.** Тег ставится до завершения `ci` на `master` — опрос до 60 минут. Сбой `ci` по инфраструктуре и его перезапуск: `verify` смотрит последний запуск для SHA. Перезапуск `verify` вручную после зелёного `ci` — штатный путь, описан в `docs/ops/`.
- **Отмена и повтор.** `release.yml` без `cancel-in-progress`. Повторный push того же тега невозможен без удаления тега (ruleset тегов, Q7). Перезапуск `publish` при существующем выпуске — ошибка, не перезапись (D14). Частичный выпуск (`publish` упал после создания) удаляется мейнтейнером вручную.
- **Раннеры.** `macos-13` выведен; `ubuntu-22.04-arm` и `windows-2022` — образы с известным сроком. Сдвиг образа виден по красному пробному прогону, а не молча.
- **Сторож строковым разбором YAML.** Ложные срабатывания на необычной вёрстке YAML. Снижение: один общий помощник (D15), негативные тесты на временных файлах, единый стиль файлов.
- **Нагрузка на `guard`.** Тест на настоящем дереве читает около восьми файлов — пренебрежимо.
- **Окна ACP, разрешений и данных** не затрагиваются: код продуктов не меняется. Дымовая проверка агента использует только существующий `initialize`.
- **Allowlist ядра (PKG-2) и web-безопасность** не затрагиваются: зависимостей и импортов в пакетах нет.

## Open Questions

Решения принимает владелец. До решения действует рекомендация, кроме Q1: без него `publish` не реализуется.

- **Q1. Выпуск неподписанных артефактов 0.x и REL-4.** REL-4 §12.7.9 запрещает публичный релиз без Developer ID и Authenticode. Владелец решил: macOS 0.x без Developer ID. Варианты:
  - (а) 0.x — GitHub pre-release с неподписанными сборками и примечанием; REL-4 действует для первого `stable` (1.0), что записывается в §12.7.8;
  - (б) 0.x — только исходники, `release.yml` до 1.0 работает в пробном режиме без `publish`;
  - (в) подписывать хотя бы Windows (Authenticode) уже в 0.x.

  **Рекомендация: (а).** Согласуется с дорожной картой: «первый `stable` — только с подписанными дистрибутивами». Решение владельца по macOS соблюдено.
- **Q2. Каналы публикации.** (а) только GitHub Releases; (б) плюс `<base>` §12.7.2 уже сейчас; (в) плюс Homebrew или Scoop. **Рекомендация: (а)**, `<base>` и каналы — с 9.4.
- **Q3. Секреты и защищённые окружения.** Секретов фаза 2 не требует. Варианты:
  - (а) окружение `release` для `publish` с правилом развёртывания «только теги `v*`» и обязательным ревьюером-владельцем — бесплатно для публичного репозитория и готово под секреты 9.4;
  - (б) без окружения: защита — только ruleset тегов.

  **Рекомендация: (а).**
- **Q4. Хостинг сайта.** Варианты:
  - (а) GitHub Pages проекта (`https://<владелец>.github.io/codelab-app/`; `SITE_BASE=/codelab-app/` уже проверяется в CI), публикация `actions/deploy-pages` из `site-deploy`, права `pages: write`, `id-token: write`, окружение `github-pages`;
  - (б) собственный домен поверх Pages — нужен домен (вопрос §11 предложения);
  - (в) другой статический хостинг с токеном — новый секрет;
  - (г) пока не публиковать.

  **Рекомендация: (а)** по тегу (D17). Домен — отдельно, когда будет решён для `<base>`.
- **Q5. Форматы артефактов app.**
  - macOS: (а) `.dmg` через `hdiutil`; (б) `.zip` с `.app`.
  - Windows: (а) `.zip` каталога `Release`; (б) MSIX — отклонён §12.7.2, тестовый сертификат; (в) Inno Setup — 9.4.
  - Linux: (а) `.tar.gz` и `.deb`; (б) плюс AppImage (`appimagetool` без закрепления).

  **Рекомендация: macOS (а), Windows (а), Linux (а).** Для `.deb` нужно поле `Maintainer` (`DEBFULLNAME`, `DEBEMAIL`): какое имя и адрес проекта указать — переменные репозитория, не личные данные в коде.
- **Q6. SBOM и аттестации происхождения.** Варианты:
  - (а) `actions/attest-build-provenance` для каждого файла `SHA256SUMS` (права `id-token: write`, `attestations: write` только у джоба `attest`), без SBOM;
  - (б) плюс SBOM CycloneDX (для Dart — сторонний генератор);
  - (в) ничего до 9.4.

  **Рекомендация: (а) в фазе 3.** Это SLSA Build L2 из §12.7.6 и почти бесплатно для публичного репозитория; SBOM — после выбора инструмента отдельным решением.
- **Q7. Политика обязательных статусов и защита.** Сейчас один ruleset на `master` и `develop` требует только `ci`. Добавить `app-e2e-*` в этот же ruleset нельзя: pull request в `develop` ждал бы статусов, которые там не запускаются. Рекомендация:
  - разделить ruleset: `develop` — `ci`; `master` — `ci`, `app-e2e-windows`, `app-e2e-macos`, `app-e2e-linux` и только метод merge commit (тег ставится на merge commit, обратный merge по §22 без конфликтов истории);
  - ruleset тегов `refs/tags/v*` — создание только владельцем, без удаления и перемещения;
  - число одобрений — 0 при одном мейнтейнере или 1, если ревьюеров больше.

  Настраивает владелец.
- **Q8. Цели CLI и агента.** §12.7.2 называет пять, но `macos-13` (`macos-x64`) выведен. Варианты:
  - (а) четыре цели D12 без `macos-x64`; на Intel-Mac бинарь `macos-arm64` не запускается, остаётся сборка из исходников;
  - (б) плюс `macos-x64` на платном или «intel»-образе GitHub, если доступен;
  - (в) плюс `macos-x64` кросс-компиляцией `dart compile exe --target-arch` — отклонена §12.7.2 (только нативные раннеры).

  **Рекомендация: (а)**, (б) — по доступности образа на момент реализации.
- **Q9. Черновик или опубликованный выпуск.** (а) `publish` создаёт черновик, владелец проверяет вложения и публикует вручную; (б) публикует сразу. **Рекомендация: (а) до 1.0**, вместе с Q3 (а) — двойная ручная точка не нужна. При окружении с ревьюером допустимо (б).
- **Q10. Экосистемы Dependabot.** (а) только `github-actions`; (б) плюс `npm` для `site/` (точные версии и lock сохраняются, группировка, ежемесячно); (в) плюс `pub`. **Рекомендация: (б).** `pub` не включать: обновление зависимостей Dart — решение по §4 и §19, а Flutter закреплён `.fvmrc`.
