## ADDED Requirements

### Requirement: Согласованность версии выпуска
Версия выпуска SHALL быть одной для всех продуктов. Источники (design.md change `harden-ci-and-add-release-pipeline`, D11):
- поле `version` в `pubspec.yaml` `apps/codelab_desktop`, `apps/codelab_cli` и `apps/codelab_agent`; у `apps/codelab_desktop` берётся часть до `+` (номер сборки);
- первые три числа `msix_version` в `apps/codelab_desktop/pubspec.yaml`;
- константы `cliVersion` (`apps/codelab_cli`), `agentVersion` (`apps/codelab_agent`) и `embeddedAgentVersion` (`packages/dart/codelab_embedded`).

Для этой версии SHALL существовать:
- раздел `CHANGELOG.md` с заголовком `## <версия> — YYYY-MM-DD`;
- новость `site/src/content/news/<версия>.md`, у которой `version` равна версии, а `date` — дате раздела `CHANGELOG.md`.

Версия SHALL иметь вид `MAJOR.MINOR.PATCH` с необязательным суффиксом пре-релиза (`-beta.N`); у `msix_version` суффикс не сравнивается. Проверку SHALL выполнять `tool/release/release_version.dart` (только `dart:io`). Сторож SHALL проверять настоящее дерево репозитория в каждом прогоне `guard` (`release_version_test.dart`). Версии библиотечных пакетов `packages/**` (кроме константы `embeddedAgentVersion`) НЕ SHALL проверяться. Ошибка SHALL называть файл источника и оба расходящихся значения.

#### Scenario: Согласованное дерево
- **WHEN** `fvm dart run melos run guard` выполняется на дереве, где все источники содержат `0.1.0`, в `CHANGELOG.md` есть раздел `## 0.1.0 — 2026-11-29`, а `site/src/content/news/0.1.0.md` объявляет `version: 0.1.0` и `date: "2026-11-29"`
- **THEN** проверка версии проходит

#### Scenario: Расходится константа
- **WHEN** во временном дереве `cliVersion` равна `0.2.0`, а остальные источники — `0.1.0`
- **THEN** проверка падает, и сообщение называет `apps/codelab_cli/lib/src/cli_args.dart`, `0.2.0` и `0.1.0`

#### Scenario: Нет раздела CHANGELOG
- **WHEN** все источники во временном дереве — `0.2.0`, а в `CHANGELOG.md` есть только раздел `## 0.1.0 — 2026-11-29`
- **THEN** проверка падает с сообщением об отсутствии раздела `0.2.0` в `CHANGELOG.md`

#### Scenario: Нет новости или другая дата
- **WHEN** раздел `## 0.2.0 — 2026-12-20` есть, а файла `site/src/content/news/0.2.0.md` нет, или у него `date: "2026-12-21"`
- **THEN** проверка падает и называет путь новости и расхождение

#### Scenario: Номер сборки desktop не учитывается
- **WHEN** у `apps/codelab_desktop` `version: 0.2.0+7`, `msix_version: 0.2.0.7`, а остальные источники — `0.2.0`
- **THEN** проверка версии проходит

#### Scenario: Пре-релиз
- **WHEN** все источники — `0.2.0-beta.1`, `msix_version: 0.2.0.1`, а раздел и новость объявляют `0.2.0-beta.1`
- **THEN** проверка версии проходит

#### Scenario: Правка CHANGELOG или новости запускает сторож
- **WHEN** `ciScope` получает pull request в `develop`, который меняет только `CHANGELOG.md` или только `site/src/content/news/0.2.0.md`
- **THEN** матрица содержит джоб `guard`; для файла новости ещё и `site=true` (`ci_scope_test.dart`)

### Requirement: Workflow выпуска
Выпуск SHALL собирать workflow `.github/workflows/release.yml` (design.md, D8, D9):
- события запуска — только `push` тегов `v*` и `workflow_dispatch`; события `pull_request`, `schedule` и `push` веток НЕ SHALL встречаться;
- `permissions:` верхнего уровня — `contents: read`;
- права записи SHALL получать только джоб `publish` (`contents: write`) и, если он есть, джоб `site-deploy` (права публикации сайта по решению о хостинге);
- джоб `verify` — `actions: read`;
- ссылки `${{ secrets.… }}`, кроме `secrets.GITHUB_TOKEN`, НЕ SHALL встречаться;
- `runs-on` каждого джоба SHALL быть образом с явной версией, без `-latest`;
- concurrency — группа по ref (для `workflow_dispatch` — ещё и с `github.run_id`, `testing-quality` «Гигиена workflow CI») без `cancel-in-progress`;
- тестов app на устройстве в workflow НЕ SHALL быть (`testing-quality`, «Приёмка app только в своих workflow»);
- джобы сборки SHALL зависеть от `verify`, `publish` — от всех джобов сборки и `checksums`;
- `publish` и `site-deploy` SHALL выполняться только для события `push` тега.

#### Scenario: Форма workflow выпуска
- **WHEN** тест сторожа читает `.github/workflows/release.yml`
- **THEN** в блоке `on:` есть только `push` с `tags: ['v*']` и `workflow_dispatch`; верхний `permissions:` — `contents: read`; `write` есть только у джобов `publish` и `site-deploy`; нет `secrets.`, кроме `secrets.GITHUB_TOKEN`; ни один `runs-on` не оканчивается на `-latest`; у `publish` есть условие на событие `push` (`release_workflow_test.dart`)

#### Scenario: Выпуск не идёт на pull request
- **WHEN** в `release.yml` добавлено событие `pull_request`
- **THEN** `fvm dart run melos run guard` падает и называет событие

#### Scenario: Пробный прогон ничего не публикует
- **WHEN** `release.yml` запущен через `workflow_dispatch` на ветке `develop`
- **THEN** джобы сборки и `checksums` выполняются, артефакты доступны как артефакты запуска, а `publish` и `site-deploy` пропущены (`skipped`), и GitHub Release не создаётся

### Requirement: Проверка тега до сборки
Джоб `verify` SHALL до запуска джобов сборки проверять для события `push` тега (design.md, D10):
- тег аннотированный;
- имя тега — `v<версия>`, где версия удовлетворяет «Согласованность версии выпуска» и совпадает с версией продуктов дерева тега (`tool/release/release_check.dart --tag <тег>`);
- коммит тега достижим из `origin/master`;
- запуск workflow `ci` по событию `push` для этого коммита завершён с итогом `success`.

Если запуск `ci` ещё идёт, `verify` SHALL ждать его завершения не дольше 60 минут. Любая неудача SHALL делать `verify` красным с аннотацией `::error::`, которая называет причину, и джобы сборки НЕ SHALL запускаться. Для `workflow_dispatch` `verify` SHALL проверять только согласованность версии дерева, без тега, `master` и `ci`.

#### Scenario: Тег не совпадает с версией
- **WHEN** `release_check.dart --tag v0.2.1` запускается на дереве с версией `0.2.0`
- **THEN** код выхода ненулевой, и сообщение содержит `v0.2.1` и `0.2.0` (`release_version_test.dart`)

#### Scenario: Имя тега не semver
- **WHEN** `release_check.dart --tag v0.2` или `--tag 0.2.0`
- **THEN** код выхода ненулевой, и сообщение называет ожидаемый вид `v<MAJOR.MINOR.PATCH>[-<пре-релиз>]` (`release_version_test.dart`)

#### Scenario: Лёгкий тег
- **WHEN** мейнтейнер пушит неаннотированный тег `v0.2.0`
- **THEN** `verify` красный с аннотацией о неаннотированном теге, джобы сборки не запускаются

#### Scenario: Коммит вне master
- **WHEN** тег `v0.2.0` стоит на коммите ветки `release/0.2.0`, ещё не влитом в `master`
- **THEN** `verify` красный с аннотацией о том, что коммит недостижим из `origin/master`

#### Scenario: Красный ci на коммите тега
- **WHEN** запуск `ci` по push в `master` для коммита тега завершился `failure`
- **THEN** `verify` красный и называет запуск `ci`, джобы сборки не запускаются

### Requirement: Артефакты выпуска
Джобы сборки SHALL собирать артефакты на нативном раннере каждой цели, без кросс-компиляции (design.md, D12, D13).

**Терминальный клиент и агент.**
- Сборка — скриптами `build:cli` и `build:agent`, для каждой цели из перечня design.md (D12).
- Имена — `codelab-<версия>-<цель>` и `codelab-agent-<версия>-<цель>`, на Windows с `.exe`.
- До загрузки артефакта:
  - `codelab --version` SHALL печатать `codelab <версия>`;
  - `codelab-agent serve --stdio` SHALL отвечать на `initialize` ответом, где версия агента равна `<версия>`.

**App.** Сборка — `flutter build <ОС> --release` в `apps/codelab_desktop` на Windows, macOS и Linux, упаковка — в форматах из решения design.md (Q5).
- macOS-сборка SHALL подписываться только ad-hoc переменными окружения `FLUTTER_XCODE_*` шага, без Developer ID, нотаризации, сертификатов и секретов в джобе.
- В примечаниях выпуска SHALL быть сказано, что сборки не подписаны.

**Контрольные суммы.** Джоб `checksums` SHALL записать `SHA256SUMS`:
- строка на каждый файл выпуска, кроме самого `SHA256SUMS`, в виде `<sha256>  <имя файла>`;
- перевод строки LF, сортировка по имени файла.

#### Scenario: Версия бинаря не совпадает
- **WHEN** собранный `codelab` печатает `codelab 0.1.0`, а выпуск — `0.2.0`
- **THEN** джоб сборки этой цели красный, и артефакт не загружается

#### Scenario: Агент сообщает версию
- **WHEN** дымовая проверка подаёт собранному `codelab-agent serve --stdio` запрос `initialize`
- **THEN** ответ содержит версию агента `<версия>`, иначе джоб красный

#### Scenario: Ad-hoc подпись macOS без секретов
- **WHEN** тест сторожа читает джоб сборки app для macOS в `release.yml`
- **THEN** шаг сборки задаёт `FLUTTER_XCODE_CODE_SIGN_IDENTITY: '-'`, а джоб не ссылается на `secrets.` (`release_workflow_test.dart`)

#### Scenario: Каждый файл в SHA256SUMS
- **WHEN** `checksums` собрал артефакты всех джобов сборки
- **THEN** `SHA256SUMS` содержит ровно по строке на каждый файл, кроме себя, строки отсортированы по имени, а `sha256sum -c SHA256SUMS` в каталоге выпуска проходит

### Requirement: GitHub Release выпуска
Джоб `publish` SHALL создавать GitHub Release тега командой `gh release create`, без сторонних actions (design.md, D14):
- заголовок — `CodeLab <версия>`;
- тело:
  - текст раздела `CHANGELOG.md` этой версии без заголовка раздела, извлечённый `tool/release/release_check.dart --notes`;
  - примечание о неподписанных сборках и о проверке `SHA256SUMS`;
- вложения — все артефакты и `SHA256SUMS`;
- версии ниже `1.0.0` и версии с суффиксом пре-релиза SHALL публиковаться с признаком pre-release.

Если GitHub Release для тега уже существует, `publish` SHALL завершаться ошибкой без изменения существующего выпуска. Создаётся ли выпуск черновиком и в каком окружении идёт `publish`, задаёт решение design.md (Q3, Q9).

#### Scenario: Тело выпуска из CHANGELOG
- **WHEN** `CHANGELOG.md` содержит разделы `## 0.2.0 — 2026-12-20` и `## 0.1.0 — 2026-11-29`, и `release_check.dart --notes` вызывается для `0.2.0`
- **THEN** вывод содержит текст раздела `0.2.0` до заголовка `## 0.1.0`, без строки `## 0.2.0 — 2026-12-20` и без текста раздела `0.1.0` (`release_version_test.dart`)

#### Scenario: Версия до 1.0 — pre-release
- **WHEN** `publish` создаёт выпуск `0.2.0`
- **THEN** GitHub Release имеет признак pre-release

#### Scenario: Выпуск уже существует
- **WHEN** GitHub Release для `v0.2.0` уже есть, и `publish` перезапущен
- **THEN** `publish` красный, а вложения и тело существующего выпуска не изменены
