# CI и выпуск

Как устроены workflow GitHub Actions репозитория, чем закреплены их версии и какие настройки GitHub нужны, чтобы проверки действительно защищали ветки. Документ для тех, кто сопровождает CI. Выпуск по тегу (`release.yml`) — change `harden-ci-and-add-release-pipeline`; его промежуточное состояние описано в разделе «Выпуск по тегу». Подпись, секреты и полный порядок выпуска появятся вместе с реализацией фазы 3.

## Workflow

Все файлы лежат в `.github/workflows/`. Общие шаги подготовки окружения — composite action `.github/actions/prepare`.

| Файл | Когда запускается | Что делает |
|---|---|---|
| `ci.yml` | pull request, push в `master` и `develop`, ночью (03:00 UTC), `workflow_dispatch` | Проверка кода и сайта; итоговый статус `ci` |
| `app-e2e-linux.yml`, `app-e2e-macos.yml`, `app-e2e-windows.yml` | pull request в `master`, `workflow_dispatch` | Приёмка настольного приложения на реальном устройстве своей ОС. Статусы — `app-e2e-linux`, `app-e2e-macos`, `app-e2e-windows` |
| `release.yml` | push тега `v*`, `workflow_dispatch` | Сборка выпуска: джобы `verify`, `build-cli`, `build-desktop`, `checksums`, `publish`. **Тег `v*` ставить нельзя** — см. «Выпуск по тегу». На pull request не запускается |

Приёмка не запускается на pull request в `develop` и не входит в итоговый статус `ci`. Приёмку приложения можно описывать только в трёх файлах `app-e2e-*.yml`: сторож `codelab_architecture_tests` падает, если её признаки найдены в другом workflow или composite action.

### Связь джобов в `ci.yml`

```mermaid
flowchart LR
    scope --> checks
    scope --> site
    checks --> parity
    scope --> ci
    checks --> ci
    site --> ci
    parity --> ci
```

- `scope` читает список изменённых файлов (`tool/ci/affected.dart`, правила — `tool/ci/ci_scope.dart`) и выдаёт матрицу для `checks` и признак `site`.
- `checks` — матрица джобов: `format`, `analyze`, `test`, `conformance`, `guard`, `l10n`, `web-compile`, `e2e-cli-dart`, `e2e-cli-embedded`. Каждый джоб запускает скрипты Melos через `fvm dart run melos run`.
- `site` собирает и проверяет сайт (`npm run verify` в `site/`). Джоб идёт параллельно с `checks`.
- `parity` проверяет по отчётам `checks`, что у строк Must матрицы целей есть доказательства. Идёт только ночью и по `workflow_dispatch`.
- `ci` — единственный статус для защиты ветки. Он красный, если `scope` не прошёл или любой из `checks`, `site`, `parity` закончился не успехом и не пропуском. Пропущенный джоб не мешает: например, правка только документации вне сайта не запускает `checks`.

### Как читать охват по затронутому

Pull request из `feature/*` и `hotfix/*` в `develop` проверяет только затронутое: изменённые пакеты и пакеты, которые от них зависят. Таблицу выбранных джобов `scope` пишет в Step Summary прогона; причина полного прогона — в поле `reason`.

Полный прогон выполняется, когда:

- событие не pull request: push в `master` или `develop`, ночной запуск, `workflow_dispatch`;
- pull request идёт в `master`;
- pull request идёт из ветки `release/*`;
- изменён файл вне пакетов pub workspace и вне документации и `site/`.

Локально те же правила можно воспроизвести из корня репозитория:

```bash
fvm dart run tool/ci/affected.dart --base origin/develop
```

### Общая подготовка: `prepare`

Composite action `.github/actions/prepare` ставит Dart, поднимает кэш `~/fvm` и pub-cache, активирует FVM, устанавливает Flutter SDK из `.fvmrc`, выполняет `flutter pub get` и генерирует код (без него `*.freezed.dart` отсутствуют, и пакеты не компилируются).

Вход `link-sdk` (по умолчанию `'false'`) нужен приёмке приложения. Со значением `'true'` action дополнительно связывает `.fvm/flutter_sdk` (раннер `tool/e2e` берёт путь к `dart` оттуда), возвращает `.fvmrc` и `.gitignore`, которые правит `fvm use`, и печатает `flutter doctor -v`. Все три файла `app-e2e-*.yml` вызывают `prepare` с `link-sdk: 'true'` и не повторяют эти шаги у себя.

### Скрипт `tool/e2e/ci_run_app_e2e.sh`

Приёмка запускается через него, а не прямым вызовом Melos. Скрипт принимает имя скрипта Melos и проверяет итоговую сводку раннера независимо от кода выхода:

```bash
tool/e2e/ci_run_app_e2e.sh test:e2e:app:linux
```

Прогон считается полным, только если одновременно:

- в журнале есть сводка `== Summary`;
- в ней нет строк `FAILED integration_test/`;
- в ней нет строк `SKIPPED integration_test/` (файл не запустил ни одного теста, код 79);
- есть хотя бы одна строка `PASSED integration_test/`;
- `melos` завершился с кодом 0.

Любое нарушение печатает `::error::` с причиной и завершает шаг с ненулевым кодом. Журнал скрипт пишет в `app-e2e.log` каталога `RUNNER_TEMP`. Строки `PASSED`, `FAILED`, `SKIPPED` из вывода самих тестов не учитываются: берётся только хвост после `== Summary`.

### Ручные запуски

Любой workflow из таблицы можно запустить на нужной ветке через GitHub CLI:

```bash
gh workflow run ci.yml --ref <ветка>
gh workflow run app-e2e-linux.yml --ref <ветка>
gh workflow run app-e2e-macos.yml --ref <ветка>
gh workflow run app-e2e-windows.yml --ref <ветка>
```

`ci.yml` по `workflow_dispatch` выполняется полностью и кладёт отчёты проверок в артефакты. Ручной запуск приёмки в `feature/*` нужен для разбора и не является условием merge.

Ручные запуски не вытесняют друг друга: правило действует для каждого workflow с `workflow_dispatch`. У `ci.yml` группа `concurrency` включает `run_id` для `workflow_dispatch`, `sha` для push и отдельное имя для ночного запуска; у приёмки группа — `app-e2e-<ОС>-<ref>-<run_id или pr>`. Отменяются только прогоны pull request (`cancel-in-progress` истинно только для события `pull_request`): новый push в ветку делает старый прогон бессмысленным.

## Закрепление версий и обновления

- **Actions закреплены полным SHA.** Каждая внешняя ссылка выглядит как `owner/repo@<40 hex> # vX.Y.Z`, включая actions внутри `prepare`. Тег можно переставить на другой коммит, а action исполняется с токеном workflow. Новую ссылку записывайте так же: SHA коммита тега и комментарий с версией в той же строке. Локальные `./…` закрепления не требуют.
- **Версия FVM — в одном месте.** Она задана переменной `FVM_VERSION` в шаге «Activate FVM» файла `.github/actions/prepare/action.yml`. Чтобы обновить FVM, меняют только это значение. Версия на машине разработчика может отличаться. Flutter закреплён `.fvmrc`, Node сайта — `site/.nvmrc`, пакеты сайта — `site/package-lock.json`.
- **Кэш зависит от архитектуры.** Ключ кэша `prepare` содержит ОС, `runner.arch` и хэш `.fvmrc` и `pubspec.lock`, чтобы ARM-раннеры не подхватывали кэш x64.
- **Права токена.** У каждого workflow на верхнем уровне `permissions: contents: read`, у каждого джоба есть `timeout-minutes`, каждый `actions/checkout` идёт с `persist-credentials: false`. Право записи (`contents: write`, `attestations: write`) допустимо только в джобах `publish`, `attest` и `site-deploy` `release.yml` (сейчас из них есть `publish`). Единственное исключение — `sign-windows`: ему разрешён только `id-token: write` для OIDC-подписи (Trusted Signing), без других прав записи.
- **Системные пакеты** (apt, Homebrew) по версии не закрепляются, образы приёмки остаются `-latest`.

Принятые незакреплённые зависимости: пакеты brew и apt на раннерах и контрольная сумма (хеш) установщика FVM. Риск принят осознанно; версия FVM при этом закреплена в одном месте (`FVM_VERSION`). Если появится требование воспроизводимости выше, начинайте с этих двух пунктов.

Всё перечисленное проверяет сторож — [`codelab_architecture_tests`](../../packages/dart/codelab_architecture_tests/README.md): `workflow_hygiene_test.dart` и `dependabot_test.dart`; форму `release.yml` — `release_workflow_test.dart`. Нарушение печатается как `файл:строка: правило: …`. Запуск:

```bash
fvm dart test packages/dart/codelab_architecture_tests/test/workflow_hygiene_test.dart
fvm dart test packages/dart/codelab_architecture_tests/test/dependabot_test.dart
```

### Pull request Dependabot

Настройка лежит в `.github/dependabot.yml`:

| Экосистема | Каталоги | Расписание |
|---|---|---|
| `github-actions` | `/` и `/.github/actions/prepare` | раз в неделю, одним сгруппированным pull request |
| `npm` | `/site` | раз в месяц, одним сгруппированным pull request |

Все pull request идут в `develop` (`target-branch: develop`). Каталог `/.github/actions/prepare` перечислен явно: composite actions Dependabot по `/` не находит. Экосистемы `pub` нет: обновление зависимостей Dart — отдельное решение, а не автоматическое.

Чтобы добавить composite action, создайте `.github/actions/<имя>/action.yml` и добавьте `/.github/actions/<имя>` в `directories` записи `github-actions`. Без записи падает `dependabot_test.dart`. Pull request Dependabot для `github-actions` правит файлы в `.github/`, а они лежат вне пакетов pub workspace, поэтому `scope` выбирает полный прогон (с сторожем): он убедится, что ссылка осталась закреплённой по SHA с комментарием версии. Только затронутое проверяется у pull request npm для `/site`.

## Требуемая конфигурация GitHub

Эти настройки задаёт владелец репозитория в GitHub; из репозитория они не видны, и документ описывает требуемое состояние, а не проверенное. Без них проверки есть, но ничего не блокируют.

| Что | Сейчас | Требуется |
|---|---|---|
| Ruleset веток | один общий для `master` и `develop` | отдельные: `develop` — статус `ci`; `master` — `ci` и три `app-e2e-*` |
| Обязательные статусы | только `ci` | см. строку выше |
| Методы merge | merge, squash, rebase | `master` — только merge commit |
| Защита тегов `v*` | нет | ruleset `refs/tags/v*` |
| Окружение `release` | нет | есть (правило развёртывания — теги `v*`, ревьюер — владелец) |

| Ruleset | Цель | Требования |
|---|---|---|
| `develop` | ветка `develop` | pull request обязателен; обязательный статус `ci`; запрет удаления и force push |
| `master` | ветка `master` | pull request обязателен; обязательные статусы `ci`, `app-e2e-windows`, `app-e2e-macos`, `app-e2e-linux`; единственный метод merge — merge commit; запрет удаления и force push |
| теги | `refs/tags/v*` | создание только владельцем; запрет удаления и перемещения |

Правила для `develop` и `master` разделены намеренно. В общем ruleset pull request в `develop` ждал бы статусов приёмки, которые на нём не запускаются, и не мог бы слиться. Имена обязательных статусов совпадают с именами джобов `app-e2e-*`; переименование джоба сломает защиту, поэтому приёмка не выносится в reusable workflow.

## Выпуск по тегу

Workflow `.github/workflows/release.yml` реализует выпуск по change `harden-ci-and-add-release-pipeline` (решения D8–D14). Сейчас он собран частично: подписи и аттестации ещё нет.

> **Тег `v*` ставить нельзя до фазы 3.** В `release.yml` нет джобов подписи `sign-*` и аттестации `attest`, поэтому джоб `checksums` по тегу намеренно падает на проверке полноты файлов (D12): подписанных `.dmg`, `.msix`, zip app и zip CLI Windows и бинарей CLI `macos-arm64` нет. Джоб `publish` после этого не запускается, GitHub Release не создаётся. Так задумано: неподписанный выпуск не создаётся. Решение владельца от 2026-12-07 (design.md, D8): первый выпуск по тегу — только после фазы 3.

### Джобы

```mermaid
flowchart LR
    verify --> build-cli
    verify --> build-desktop
    build-cli --> checksums
    build-desktop --> checksums
    checksums --> publish
```

| Джоб | Что делает |
|---|---|
| `verify` | Версия во всех источниках согласована (`tool/release/release_check.dart`). Для тега дополнительно: тег аннотированный, его имя совпадает с версией, коммит достижим из `origin/master`, полный `ci` на этом коммите зелёный (ожидание до 60 минут) |
| `build-cli` | `codelab` и `codelab-agent` на нативном раннере каждой цели (`linux-x64`, `linux-arm64`, `macos-arm64`, `windows-x64`), дымовая проверка (`codelab --version`, `initialize` агенту по stdio), загрузка артефакта |
| `build-desktop` | Приложение на `macos-15` (универсальный бинарь, архитектуры проверяются `lipo -archs`), `windows-2022` и `ubuntu-22.04`. Для Linux — `.tar.gz` и `.deb`. Это сборка, а не тест на устройстве |
| `checksums` | Собирает файлы выпуска, сверяет их с полным перечнем имён и считает `SHA256SUMS`. Скачивает артефакты по явным именам |
| `publish` | Только для тега, в окружении `release`: сверяет тег с коммитом запуска и суммы файлов, затем создаёт черновик GitHub Release |

Образы раннеров закреплены (`ubuntu-22.04`, `macos-15`, `windows-2022`), а не `-latest`. Выпуск не отменяется новым запуском (`cancel-in-progress: false`).

### Пробный прогон

Проверить сборку можно с любой ветки, не ставя тег:

```bash
gh workflow run release.yml --ref develop
```

Что делает пробный прогон (`workflow_dispatch`):

- `verify` проверяет только согласованность версии в дереве; проверок тега нет;
- `build-cli` и `build-desktop` собирают все цели;
- `checksums` собирает только файлы Linux (подписанных пока нет) и считает `SHA256SUMS`;
- `publish` пропускается (`skipped`): он идёт только для тега.

Ожидаемо, что в журнале `checksums` есть `::warning::Пробный прогон: в выпуске нет файлов: …` со списком недостающих файлов: по тегу то же условие было бы ошибкой. Артефакты прогона хранятся 7 дней (`retention-days: 7`): они нужны только следующим джобам и для разбора.

### Переменные репозитория для `.deb`

Поле `Maintainer` пакета `.deb` берётся из переменных репозитория (не секретов) `DEBFULLNAME` и `DEBEMAIL`; значения задаёт владелец (D23). Без них:

- пробный прогон собирает `.deb` с заглушкой `CodeLab CI <noreply@invalid>` и печатает `::warning::`;
- тег падает в `build-desktop` для Linux с `::error::`, которая называет отсутствующие переменные.

### Сборка без кэша

Каждый вызов `prepare` в `release.yml` идёт с `cache: 'false'` (D6). Кэш `actions/cache` общий для workflow ветки, и его мог записать джоб `ci.yml` или pull request с чужим кодом; восстановленный в подписываемую сборку кэш был бы путём отравления артефактов. Цена — минуты на скачивание Flutter и пакетов на каждой цели. Правило проверяет сторож (`releaseSafetyViolations`).

### Что здесь пока не описано

Секреты и сертификаты подписи, джобы `sign-macos`, `sign-windows`, `attest`, публикация сайта, порядок первого выпуска и работа с черновиком Release после фазы 3 в документ не вошли: они не реализованы. Раздел дополнят вместе с ними.

## Смотрите также

- [Запуск из исходников](../user/run-from-source.md) — те же команды `fvm` и Melos локально.
- [Сторож `codelab_architecture_tests`](../../packages/dart/codelab_architecture_tests/README.md) — правила и запуск проверок workflow.
