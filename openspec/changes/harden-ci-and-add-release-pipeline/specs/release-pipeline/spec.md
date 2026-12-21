## ADDED Requirements

### Requirement: Согласованность версии выпуска
Версия выпуска SHALL быть одной для всех продуктов. Источники (design.md change `harden-ci-and-add-release-pipeline`, D11):
- поле `version` в `pubspec.yaml` `apps/codelab_desktop`, `apps/codelab_cli` и `apps/codelab_agent`; у `apps/codelab_desktop` берётся часть до `+` (номер сборки);
- `msix_version` в `apps/codelab_desktop/pubspec.yaml`: ровно четыре числа `MAJOR.MINOR.PATCH.N`, каждое не больше 65535. Первые три равны версии выпуска без суффикса пре-релиза, `N` — номеру сборки после `+` в `version` desktop; номер сборки обязателен;
- константы `cliVersion` (`apps/codelab_cli`), `agentVersion` (`apps/codelab_agent`) и `embeddedAgentVersion` (`packages/dart/codelab_embedded`).

Для этой версии SHALL существовать:
- раздел `CHANGELOG.md` с заголовком `## <версия> — YYYY-MM-DD`;
- новость `site/src/content/news/<версия>.md`, у которой `version` равна версии, а `date` — дате раздела `CHANGELOG.md`.

Версия SHALL иметь вид `MAJOR.MINOR.PATCH` с необязательным суффиксом пре-релиза (`-beta.N`). Суффикс пре-релиза в `msix_version` не входит. Проверку SHALL выполнять `tool/release/release_version.dart` (только `dart:io`). Сторож SHALL проверять настоящее дерево репозитория в каждом прогоне `guard` (`release_version_test.dart`). Версии библиотечных пакетов `packages/**` (кроме константы `embeddedAgentVersion`) НЕ SHALL проверяться. Ошибка SHALL называть файл источника и оба расходящихся значения.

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
- **WHEN** у desktop `version: 0.2.0-beta.1+1`, `msix_version: 0.2.0.1`, остальные источники — `0.2.0-beta.1`, а раздел и новость объявляют `0.2.0-beta.1`
- **THEN** проверка версии проходит

#### Scenario: Версия MSIX не соответствует
- **WHEN** у desktop `version: 0.2.0+3`, а `msix_version: 0.2.0.1`, `0.2.0` (три числа) или `0.2.0.70000`
- **THEN** проверка падает и называет `msix_version`, ожидаемое `0.2.0.3` и найденное значение

#### Scenario: Правка CHANGELOG или новости запускает сторож
- **WHEN** `ciScope` получает pull request в `develop`, который меняет только `CHANGELOG.md` или только `site/src/content/news/0.2.0.md`
- **THEN** матрица содержит джоб `guard`; для файла новости ещё и `site=true` (`ci_scope_test.dart`)

### Requirement: Workflow выпуска
Выпуск SHALL собирать workflow `.github/workflows/release.yml` (design.md, D8, D9, D21).

**События.** Только `push` тегов `v*` и `workflow_dispatch`. События `pull_request`, `schedule` и `push` веток НЕ SHALL встречаться.

**Независимость выпуска приложений.** Создание черновика НЕ SHALL требовать настройки реестра образов сайта или выполнения `site-deploy`. Указанные ниже ограничения для `site-deploy` действуют только при подключении публикации сайта по отдельному change `add-site-harbor-deployment`.

**Права и секреты.**
- `permissions:` верхнего уровня — `contents: read`.
- Права записи SHALL получать только:
  - `publish` — `contents: write`;
  - `attest` — `id-token: write` и `attestations: write`;
  - `site-deploy` — `id-token: write` и `attestations: write`, только если включена аттестация образа сайта;
  - `sign-windows` — `id-token: write`, только если подпись Authenticode идёт через OIDC (Q11 в `add-windows-authenticode-signing`).
- `verify` — `actions: read`.
- Ссылки `${{ secrets.… }}`, кроме `secrets.GITHUB_TOKEN`, SHALL встречаться только в джобах `sign-macos`, `sign-windows` и `site-deploy`. Окружение `release` SHALL использоваться только на теге в `publish`, `site-deploy` и при подписи в режиме `signed` соответствующей платформы.

**Раннеры и порядок.**
- `runs-on` каждого джоба SHALL быть образом с явной версией, без `-latest`.
- concurrency — группа по ref (для `workflow_dispatch` — ещё и с `github.run_id`, `testing-quality` «Гигиена workflow CI») без `cancel-in-progress`.
- Тестов app на устройстве в workflow НЕ SHALL быть (`testing-quality`, «Приёмка app только в своих workflow»).
- Порядок джобов:
  - джобы сборки зависят от `verify`;
  - `sign-macos`, `sign-windows` и `pack-windows` зависят от сборок и получают режим своей платформы из `verify`;
  - `checksums` зависит от `verify`, всех сборок, `sign-macos` и обеих ветвей Windows. Условие запуска SHALL явно требовать успеха `verify`, сборок, `sign-macos` и выбранной ветви Windows, статус `skipped` у второй ветви и отсутствие отмены запуска;
  - `attest` зависит от успешного `checksums`, `publish` — от успешных `checksums` и `attest` и получает оба режима от `verify`. Пропуск невыбранной ветви НЕ SHALL блокировать эти джобы.
- `publish` и `attest` SHALL выполняться только для события `push` тега.

#### Scenario: Форма workflow выпуска
- **WHEN** тест сторожа читает `.github/workflows/release.yml`
- **THEN** проверка проходит при всех условиях (`release_workflow_test.dart`):
  - в блоке `on:` только `push` с `tags: ['v*']` и `workflow_dispatch`;
  - верхний `permissions:` — `contents: read`;
  - `write` есть только у `publish`, `attest`, `site-deploy` и `sign-windows` (последний — только `id-token: write` при OIDC);
  - `secrets.`, кроме `secrets.GITHUB_TOKEN`, есть только в `sign-macos`, `sign-windows` и `site-deploy`;
  - ни один `runs-on` не оканчивается на `-latest`;
  - у `publish` есть условие на событие `push`

#### Scenario: Выпуск приложений без публикации сайта
- **WHEN** отправлен корректный тег выпуска, выполнены условия `verify`, `checksums` и `attest`, а публикация сайта не подключена
- **THEN** `publish` может создать черновик без настроек сайта, секретов реестра и результата `site-deploy`

#### Scenario: Секрет вне подписывающего джоба
- **WHEN** джоб `build-desktop` ссылается на `secrets.MACOS_CERTIFICATE_P12_BASE64`
- **THEN** `fvm dart run melos run guard` падает и называет джоб и секрет

#### Scenario: Выпуск не идёт на pull request
- **WHEN** в `release.yml` добавлено событие `pull_request`
- **THEN** `fvm dart run melos run guard` падает и называет событие

#### Scenario: Пробный прогон ничего не публикует
- **WHEN** `release.yml` запущен через `workflow_dispatch` на ветке `develop`
- **THEN** джобы сборки, `sign-macos` в пробном режиме, `pack-windows` и `checksums` выполняются без секретов выпуска, `sign-windows` пропущен, а артефакты доступны как артефакты запуска. `publish` и `attest` пропущены (`skipped`), GitHub Release не создаётся

### Requirement: Проверка тега до сборки
Джоб `verify` SHALL до запуска джобов сборки проверять для события `push` тега (design.md, D10):
- тег аннотированный;
- имя тега — `v<версия>`, где версия удовлетворяет «Согласованность версии выпуска» и совпадает с версией продуктов дерева тега (`tool/release/release_check.dart --tag <тег>`);
- коммит тега достижим из `origin/master`;
- запуск workflow `ci` по событию `push` для этого коммита завершён с итогом `success`.

Если запуск `ci` ещё идёт, `verify` SHALL ждать его завершения не дольше 60 минут. Любая неудача SHALL делать `verify` красным с аннотацией `::error::`, которая называет причину, и джобы сборки НЕ SHALL запускаться. Для `workflow_dispatch` `verify` SHALL проверять только согласованность версии дерева.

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

### Requirement: Режим подписи macOS
Джоб `verify` SHALL один раз определить режим macOS и передать его как выход `macos_signing_mode` для приложения, DMG, CLI и агента (design.md, D19а). Для тега решение SHALL зависеть только от числа `MAJOR` проверенной версии и точного значения `vars.MACOS_SIGNING_MODE` с учётом регистра. Суффикс версии, признак GitHub pre-release, наличие секретов и режим Windows НЕ SHALL влиять на это решение.

| Событие | `vars.MACOS_SIGNING_MODE` | Результат |
|---|---|---|
| Тег с `MAJOR = 0` | `unsigned` | `unsigned` |
| Тег с `MAJOR ≥ 1` | `unsigned` | `signed` и аннотация `::warning::` об обязательной подписи |
| Любой тег | `signed`, пусто или не задана | `signed` |
| Любой тег | другое значение | ошибка `verify` до сборки с указанием `MACOS_SIGNING_MODE` |
| `workflow_dispatch` | переменная не читается | `dry-run` |

Последующие джобы SHALL использовать только выход `verify`. Пустой, неизвестный или несовместимый с событием либо версией режим SHALL блокировать выпуск. `dry-run` НЕ SHALL использоваться на теге. Режим macOS НЕ SHALL менять выбор режима Windows.

#### Scenario: Режимы macOS и Windows независимы
- **WHEN** для тега `v0.2.0` или `v0.2.0-beta.1` только одна из двух переменных равна `unsigned`, а другая отсутствует, пуста или равна `signed`
- **THEN** `verify` выбирает `unsigned` только для явно указанной платформы. Для второй обязателен `signed`, включая отказ до сборки при выборе подписанной Windows до реализации `sign-windows`

#### Scenario: Обязательная подпись macOS с 1.0
- **WHEN** для `v1.0.0-rc.1`, `v1.0.0` или `v2.0.0-beta.1` задано `MACOS_SIGNING_MODE=unsigned`
- **THEN** `verify` предупреждает об игнорировании настройки macOS и выбирает `signed` для всех файлов macOS

#### Scenario: Ошибка настройки macOS
- **WHEN** на теге задано `MACOS_SIGNING_MODE=UNSIGNED`, `dry-run` или иное недопустимое значение
- **THEN** `verify` завершается ошибкой до сборки и называет `MACOS_SIGNING_MODE`

#### Scenario: Сторож проверяет режим macOS
- **WHEN** образец workflow повторно читает `vars.MACOS_SIGNING_MODE` после `verify`, разрешает `dry-run` на теге, допускает упаковку при пустом выходе, предоставляет окружение `release` или секреты Apple джобу `sign-macos` вне `signed` либо позволяет подменить итоговые файлы промежуточными
- **THEN** сторож отклоняет workflow (`release_workflow_test.dart`)

### Requirement: Режим подписи Windows
Джоб `verify` SHALL один раз определить режим всех файлов Windows для всех архитектур и передать его как output `windows_signing_mode`. На теге используется число `MAJOR` из проверенной версии выпуска. Признак GitHub pre-release и суффикс версии на выбор режима НЕ SHALL влиять.

| Событие | Переменная репозитория `vars.WINDOWS_SIGNING_MODE` | Режим | Джоб |
|---|---|---|---|
| Тег с `MAJOR = 0` | `unsigned` | `unsigned` | `pack-windows` |
| Тег с `MAJOR ≥ 1` | `unsigned` | `signed`, аннотация `::warning::` об обязательной подписи | `sign-windows` |
| Любой тег | `signed`, пусто или не задана | `signed` | `sign-windows` |
| Любой тег | другое значение | ошибка `verify` до сборки | ни один |
| `workflow_dispatch` | переменная не читается | `dry-run` | `pack-windows` |

Значения переменной SHALL сравниваться точно, с учётом регистра. До реализации `sign-windows` выбор `signed` SHALL завершать `verify` ошибкой до сборки. Последующие джобы SHALL использовать только выход `verify` для выбора режима. Отсутствие или недопустимое значение выхода, недоступность подписи, ошибка выбранного джоба или проверки подписи НЕ SHALL приводить к переходу в другой режим или созданию выпуска.

#### Scenario: Обязательная подпись до подключения провайдера
- **WHEN** для Windows выбран `signed`, а реализация Authenticode ещё не подключена
- **THEN** `verify` завершается ошибкой до сборки. Защитный `sign-windows` не получает окружение `release`, секреты или права записи и при неожиданном запуске завершается ошибкой. Переход к `pack-windows` запрещён

#### Scenario: Явный отказ от подписи до 1.0
- **WHEN** тег `v0.2.0` или `v0.2.0-beta.1` проверен и задано `unsigned`
- **THEN** только `pack-windows` готовит Windows ZIP, без подписи и без учётных данных Windows. При успехе остальных обязательных джобов `checksums`, `attest` и `publish` выполняются, несмотря на `skipped` у `sign-windows`

#### Scenario: Обязательная подпись с 1.0, включая кандидатов в релиз
- **WHEN** задано `unsigned` для `v1.0.0-rc.1`, `v1.0.0` или `v2.0.0-beta.1`
- **THEN** `verify` выдаёт предупреждение и выбирает `signed`. Из двух ветвей Windows разрешён только `sign-windows`

#### Scenario: Безопасный выбор на предварительном выпуске
- **WHEN** для `v0.2.0` значение не задано, пусто или равно `signed`
- **THEN** выбран `signed`. Если реализованный `sign-windows` не смог подписать хотя бы один обязательный файл, `pack-windows` пропущен, `checksums`, `attest` и `publish` не запускаются

#### Scenario: Ошибка конфигурации режима
- **WHEN** на теге задано `UNSIGNED` или неизвестное значение
- **THEN** `verify` завершается ошибкой до сборки и называет переменную `WINDOWS_SIGNING_MODE`

#### Scenario: Ручная проверка не зависит от настроек выпуска
- **WHEN** `workflow_dispatch` вызван для версии `1.0.0` с неизвестным значением переменной
- **THEN** `verify` выдаёт `dry-run`, ZIP собирает `pack-windows`, публикация не запускается

#### Scenario: Сторож не допускает повторного выбора режима
- **WHEN** в образце workflow один из джобов после `verify` читает `vars.WINDOWS_SIGNING_MODE` напрямую или выбирает упаковку без подписи при пустом выходе `verify`
- **THEN** сторож отклоняет workflow (`release_workflow_test.dart`)

#### Scenario: Сторож проверяет выбор одной ветви Windows
- **WHEN** в образце workflow выбранная ветвь может быть пропущена, заменена другой при ошибке или выполнена вместе с ней, либо `checksums` допускает любой из этих исходов или блокируется при штатном пропуске второй ветви
- **THEN** сторож отклоняет workflow (`release_workflow_test.dart`)

### Requirement: Артефакты выпуска
Джобы сборки SHALL собирать артефакты на нативном раннере каждой цели, без кросс-компиляции (design.md, D12, D20).

**Терминальный клиент и агент.**
- Сборка — скриптами `build:cli` и `build:agent` для целей `linux-x64`, `linux-arm64`, `macos-arm64`, `windows-x64`, `windows-arm64`.
- Имена:
  - для `linux-*` и `macos-arm64` — `codelab-<версия>-<цель>` и `codelab-agent-<версия>-<цель>` без архива;
  - для Windows — архивы `codelab-cli-<версия>-windows-x64.zip` и `codelab-cli-<версия>-windows-arm64.zip` с `codelab.exe` и `codelab-agent.exe`.
- До загрузки артефакта:
  - `codelab --version` SHALL печатать `codelab <версия>`;
  - `codelab-agent serve --stdio` SHALL отвечать на `initialize` ответом, где версия агента равна `<версия>`.

**App** — `flutter build <ОС> --release` в `apps/codelab_desktop`:
- macOS — `CodeLab-<версия>-macos-universal.dmg`;
- Windows — `codelab-app-<версия>-windows-x64.zip` и `codelab-app-<версия>-windows-arm64.zip`. В каждый архив входит весь каталог `build/windows/<архитектура>/runner/Release` (`codelab_desktop.exe`, `flutter_windows.dll`, `data\`, DLL плагинов). Оба архива собирает выбранный джоб Windows.
- Linux — `codelab-app-<версия>-linux-x64.tar.gz` и `codelab-app_<версия>_amd64.deb`.

Джоб `checksums` SHALL принимать универсальный DMG и оба бинарника `macos-arm64` только из успешного `sign-macos`. Все три файла SHALL входить в `SHA256SUMS` при любом режиме и в аттестации на теге. Промежуточный ZIP с `.app` НЕ SHALL входить в выпуск.

Оба Windows ZIP каждой цели SHALL содержать файлы из выбранного джоба («Подпись и нотаризация артефактов»). Сами архивы ZIP не подписываются. Оба SHALL входить в `SHA256SUMS` и в аттестации независимо от режима подписи на теге.

Публикация MSIX отложена до отдельного решения. Пакет `.msix` SHALL собираться джобом `build-desktop` на нативном раннере только для `workflow_dispatch` как отдельный диагностический артефакт запуска. Ни он, ни промежуточные сборки Windows НЕ SHALL попадать в перечень выпуска, входные файлы `checksums`, `SHA256SUMS`, аттестации или вложения GitHub Release. Проверка `msix_version` остаётся обязательной.

**Контрольные суммы.** Джоб `checksums` SHALL записать `SHA256SUMS`:
- строка на каждый файл выпуска, кроме самого `SHA256SUMS`, в виде `<sha256>  <имя файла>`;
- перевод строки LF, сортировка по имени файла.

При `push` тега и `workflow_dispatch` джоб `checksums` SHALL до записи `SHA256SUMS` проверить ровно 13 файлов по именам из этого требования (design.md, D13). Джоб SHALL сверять количество и имена файлов отдельно для каждого источника.

- `build-cli-linux-x64` и `build-cli-linux-arm64` поставляют по два бинарника своей архитектуры, `build-desktop-linux-x64` — DEB и TAR.GZ.
- Выбранный джоб Windows поставляет четыре ZIP.
- `sign-macos` поставляет DMG и два бинарника.

При неверном количестве файлов в источнике `checksums` SHALL завершиться с `::error::`, указав каталог и ожидаемые имена. При совпадении количества отсутствие обычного файла по ожидаемому пути, символическая ссылка или повтор имени в каталоге выпуска SHALL завершать проверку с `::error::` и указанием пути в источнике. При любой из этих ошибок джоб НЕ SHALL перезаписывать файлы, формировать `SHA256SUMS` или загружать `release-files`. Джобы `attest` и `publish` НЕ SHALL запускаться.

#### Scenario: Полный набор при независимом выборе подписи
- **WHEN** на теге `v0.2.0` с обеими целями Windows (`x64` и `arm64`) успешно подготовлены все файлы при любой допустимой комбинации режимов macOS и Windows
- **THEN** в `SHA256SUMS` и аттестациях присутствуют все 13 файлов, включая DMG, CLI и агента macOS из `sign-macos`. Подмена любого из этих трёх файлов промежуточным артефактом блокирует выпуск

#### Scenario: Неполный выпуск по тегу
- **WHEN** при `push` тега в скачанном артефакте `sign-macos` есть оба бинарника, но нет `CodeLab-<версия>-macos-universal.dmg`
- **THEN** `checksums` завершается с `::error::`. В списке ожидаемых файлов `sign-macos` есть имя DMG. `attest` и `publish` не запускаются, GitHub Release не создаётся

#### Scenario: Неполный комплект при ручном запуске
- **WHEN** при `workflow_dispatch` в `pack-windows` есть только три ZIP из четырёх, отсутствует `codelab-cli-<версия>-windows-arm64.zip`
- **THEN** `checksums` завершается с `::error::`, указывает каталог `pack-windows` и все четыре ожидаемых имени. `SHA256SUMS` и `release-files` не создаются

#### Scenario: Файлы получены из неверных источников
- **WHEN** при `push` тега или `workflow_dispatch` бинарники CLI Linux x64 и arm64 поменяли местами между артефактами сборки, сохранив имена и общее число файлов
- **THEN** `checksums` завершается с `::error::` и указывает ожидаемый путь к бинарнику в первом источнике, где обнаружена ошибка. Манифест не создаётся

#### Scenario: Версия бинаря не совпадает
- **WHEN** собранный `codelab` печатает `codelab 0.1.0`, а выпуск — `0.2.0`
- **THEN** джоб сборки этой цели красный, и артефакт не загружается

#### Scenario: Агент сообщает версию
- **WHEN** дымовая проверка подаёт собранному `codelab-agent serve --stdio` запрос `initialize`
- **THEN** ответ содержит версию агента `<версия>`, иначе джоб красный

#### Scenario: MSIX без тестового сертификата
- **WHEN** тест сторожа читает джоб `build-desktop` в `release.yml`
- **THEN** `msix:create` доступен только в пробном прогоне, с явными `--architecture x64` для `windows-x64`, `--sign-msix false`, `--build-windows false` и `--publisher` со значением из `vars.MSIX_PUBLISHER` или пробной заглушкой, без правки `pubspec.yaml` (`release_workflow_test.dart`)

#### Scenario: Только ZIP для Windows
- **WHEN** на теге любого режима в наборе выпуска есть оба Windows ZIP каждой цели и все обязательные файлы остальных платформ
- **THEN** отсутствие MSIX не мешает проверке полноты. Добавленный `.msix` или отсутствие любого ZIP делает `checksums` красным и блокирует выпуск

#### Scenario: Каждый файл в SHA256SUMS
- **WHEN** при `push` тега или `workflow_dispatch` джоб `checksums` получил все 13 файлов из ожидаемых источников
- **THEN** `SHA256SUMS` содержит ровно 13 строк, по одной на каждый файл выпуска, кроме самого манифеста. Строки отсортированы по имени, а `sha256sum -c SHA256SUMS` в каталоге выпуска проходит

### Requirement: Подпись и нотаризация артефактов
На теге `sign-macos` SHALL подписывать артефакты сертификатом владельца только в режиме `signed` для macOS (design.md, D19, D21, D22). Реализация Authenticode для Windows вынесена в `add-windows-authenticode-signing`.

**`sign-macos`** (`macos-15`) SHALL готовить все три файла macOS в одном джобе при любом режиме. Сборка приложения SHALL проверять наличие обеих архитектур `x86_64` и `arm64` до упаковки. После очистки временных файлов и до загрузки артефакта он SHALL повторно проверить версию CLI через `--version` и агента через `initialize` по требованию «Артефакты выпуска».

В режимах `unsigned` и `dry-run` джоб SHALL собрать DMG из приложения с сохранённой подписью ad hoc, подготовить исходные бинарники CLI и агента и выдать `::warning::` об отсутствии подписи Developer ID и нотаризации. Джоб НЕ SHALL получать окружение `release`, запрашивать или проверять секреты Apple, выполнять подпись Developer ID, нотаризацию, прикрепление тикета или проверки этих операций.

В режиме `signed` джоб SHALL выполнить следующие действия:
- подписать сертификатом Developer ID Application по порядку:
  - вложенный код `.app`;
  - сам `.app` — с `--options runtime --timestamp` и `macos/Runner/Release.entitlements`, без `--deep`;
  - бинари `codelab` и `codelab-agent` цели `macos-arm64`;
- отправить `.app` и бинари в `xcrun notarytool submit --wait`, прикрепить тикет к `.app` (`xcrun stapler staple`);
- собрать `.dmg` из подписанного приложения, подписать образ, нотаризовать и прикрепить к нему тикет.

**`pack-windows`** (`windows-2022`, только `unsigned` и `dry-run`) SHALL собирать те же два ZIP из исходных сборок без Authenticode и выдавать `::warning::` об отсутствии подписи Windows. Джоб НЕ SHALL получать окружение `release`, секреты выпуска или права записи, включая `id-token: write`. Выбор провайдера Authenticode (Q11 в `add-windows-authenticode-signing`) не требуется для этой упаковки.

**Проверка подписи macOS** в режиме `signed` SHALL выполняться до загрузки артефактов:
  - `codesign --verify --strict -vv` для `.app`;
  - `codesign -dvv` содержит `Authority=Developer ID Application` и флаг `runtime`;
  - `spctl -a -vv -t exec` для `.app` — `accepted`;
  - `xcrun stapler validate` для `.app` и `.dmg`.

**Секреты и окружение.**
- Для события `push` тега подписывающие джобы в режиме `signed` своей платформы SHALL работать в окружении `release` и получать секреты только оттуда.
- Если хотя бы один нужный секрет пуст, джоб SHALL падать до подписи с аннотацией `::error::`, которая называет имена отсутствующих секретов, но не значения. `checksums` и `publish` при этом НЕ SHALL выполняться.
- Для `workflow_dispatch` джобы `sign-macos` и `pack-windows` SHALL работать без окружения `release` и без секретов. Первый собирает `.dmg` из ad-hoc `.app` без подписи Developer ID, нотаризации и их проверки, второй упаковывает Windows ZIP. Оба выдают `::warning::` о неподписанной пробной сборке.
- Значения секретов, файлы сертификатов и временная связка ключей НЕ SHALL попадать в журналы и артефакты. Связка ключей и файлы сертификатов SHALL удаляться шагом `if: always()`.

#### Scenario: macOS без Developer ID до 1.0
- **WHEN** на теге `v0.2.0` обе переменные равны `unsigned` и секретов Apple нет
- **THEN** `sign-macos` без окружения `release` и без ключей Apple выдаёт предупреждение, собирает DMG из приложения с подписью ad hoc и проверяет оба бинарника. При успехе всех обязательных проверок выполняются `checksums`, `attest` и `publish`. Сам `publish` по-прежнему требует окружение `release`

#### Scenario: Подмена результата подписи macOS исключена
- **WHEN** для macOS выбран `signed`, но подпись, нотаризация, прикрепление тикета или проверка пропущены либо завершились ошибкой, или джоб отменён
- **THEN** повторной упаковки в `unsigned` или `dry-run` нет. `checksums`, `attest` и `publish` не выполняются

#### Scenario: Выпуск без секрета подписи
- **WHEN** `release.yml` запущен push тега `v0.2.0`, для macOS выбран `signed`, для Windows — `unsigned`, а в окружении `release` нет секрета `MACOS_CERTIFICATE_P12_BASE64`
- **THEN** `sign-macos` красный с аннотацией, которая называет `MACOS_CERTIFICATE_P12_BASE64`; `checksums` и `publish` не запускаются, GitHub Release не создаётся

#### Scenario: Пробный прогон без секретов
- **WHEN** `release.yml` запущен через `workflow_dispatch` при ошибочном значении `MACOS_SIGNING_MODE`
- **THEN** `verify` выдаёт `dry-run` для обеих платформ. `sign-macos` и `pack-windows` зелёные с аннотацией `::warning::` о неподписанной сборке; `.dmg`, `.msix`, архив app Windows и архив CLI Windows есть среди артефактов запуска

#### Scenario: Подпись macOS проверена
- **WHEN** `sign-macos` выполнен на теге в режиме `signed` с секретами Apple
- **THEN** журнал содержит успешные `codesign --verify`, `spctl` с `accepted` и `stapler validate` для `.app` и `.dmg`, иначе джоб красный

#### Scenario: Секрет не печатается
- **WHEN** тест сторожа читает шаги `sign-macos`
- **THEN** секреты передаются через `env:` шага, а не подставляются в текст команды `run:`, и есть шаг очистки с `if: always()` (`release_workflow_test.dart`)

### Requirement: Аттестации происхождения
Джоб `attest` SHALL после `checksums` и до `publish` создавать аттестацию происхождения `actions/attest-build-provenance` для каждого файла из `SHA256SUMS` (design.md, D26; §12.7.6). Права `id-token: write` и `attestations: write` SHALL быть только у этого джоба; исключения — названные в «Workflow выпуска» `site-deploy` (только при включённой аттестации образа сайта) и `sign-windows` (только `id-token: write` при OIDC). Для `workflow_dispatch` джоб НЕ SHALL выполняться. SBOM НЕ SHALL создаваться.

#### Scenario: Аттестация каждого файла
- **WHEN** выпуск `v0.2.0` опубликован
- **THEN** `gh attestation verify <файл> --repo <владелец>/<репозиторий>` проходит для каждого файла из `SHA256SUMS`

#### Scenario: Права аттестации только у attest
- **WHEN** тест сторожа читает `release.yml`
- **THEN** `attestations: write` и `id-token: write` есть у `attest`. Для `sign-windows` допустим только `id-token: write` при OIDC, для `site-deploy` оба права допустимы только при аттестации образа сайта. Другим джобам оба права запрещены (`release_workflow_test.dart`)

### Requirement: GitHub Release выпуска
Джоб `publish` SHALL работать в окружении `release` и создавать GitHub Release тега командой `gh release create`, без сторонних actions (design.md, D14):
- выпуск — черновик (`--draft`): публикует его владелец вручную;
- заголовок — `CodeLab <версия>`;
- тело:
  - текст раздела `CHANGELOG.md` этой версии без заголовка раздела, извлечённый `tool/release/release_check.dart --notes`;
  - примечание о проверке `SHA256SUMS` и аттестаций;
  - выбранные режимы подписи macOS и Windows по выходам `verify`;
  - для macOS в режиме `unsigned` — предупреждение об отсутствии подписи Developer ID и нотаризации и о том, что Gatekeeper может заблокировать запуск;
  - для Windows в режиме `unsigned` — явное предупреждение, что файлы Windows в ZIP не подписаны Authenticode и Windows может предупредить пользователя или заблокировать запуск;
- вложения — только файлы из `SHA256SUMS` и сам `SHA256SUMS`;
- версии ниже `1.0.0` и версии с суффиксом пре-релиза SHALL получать признак pre-release.

GitHub Releases — единственный канал распространения. Если GitHub Release для тега уже существует, `publish` SHALL завершаться ошибкой без изменения существующего выпуска.

#### Scenario: Тело выпуска из CHANGELOG
- **WHEN** `CHANGELOG.md` содержит разделы `## 0.2.0 — 2026-12-20` и `## 0.1.0 — 2026-11-29`, и `release_check.dart --notes` вызывается для `0.2.0`
- **THEN** вывод содержит текст раздела `0.2.0` до заголовка `## 0.1.0`, без строки `## 0.2.0 — 2026-12-20` и без текста раздела `0.1.0` (`release_version_test.dart`)

#### Scenario: Черновик pre-release до 1.0
- **WHEN** `publish` создаёт выпуск `0.2.0`
- **THEN** GitHub Release — черновик с признаком pre-release, и до ручной публикации владельцем он не виден публично

#### Scenario: Предупреждение об отсутствии подписи macOS
- **WHEN** `publish` создаёт черновик при `macos_signing_mode=unsigned`
- **THEN** в тексте есть предупреждение о Developer ID, нотаризации и Gatekeeper и инструкция проверки сумм и аттестаций. При `macos_signing_mode=signed` предупреждение о macOS отсутствует. Предупреждение о Windows определяется независимо

#### Scenario: Предупреждение об отсутствии подписи Windows
- **WHEN** `publish` создаёт черновик при `windows_signing_mode=unsigned`
- **THEN** текст предупреждает об отсутствии подписи Windows и содержит инструкцию проверки сумм и аттестаций. При `windows_signing_mode=signed` предупреждение о Windows отсутствует

#### Scenario: Выпуск уже существует
- **WHEN** GitHub Release для `v0.2.0` уже есть, и `publish` перезапущен
- **THEN** `publish` красный, а вложения и тело существующего выпуска не изменены
