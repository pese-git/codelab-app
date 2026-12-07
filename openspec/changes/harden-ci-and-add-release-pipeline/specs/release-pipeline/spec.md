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

**Права и секреты.**
- `permissions:` верхнего уровня — `contents: read`.
- Права записи SHALL получать только:
  - `publish` — `contents: write`;
  - `attest` — `id-token: write` и `attestations: write`;
  - `site-deploy` — `id-token: write` и `attestations: write`, только если включена аттестация образа сайта (project-site «Публикация сайта при выпуске»);
  - `sign-windows` — `id-token: write`, только если подпись Authenticode идёт через OIDC (design.md, Q11 (а)).
- `verify` — `actions: read`.
- Ссылки `${{ secrets.… }}`, кроме `secrets.GITHUB_TOKEN`, SHALL встречаться только в джобах `sign-macos`, `sign-windows` и `site-deploy`. Только эти джобы и `publish` SHALL объявлять окружение `release` для события `push`.

**Раннеры и порядок.**
- `runs-on` каждого джоба SHALL быть образом с явной версией, без `-latest`.
- concurrency — группа по ref (для `workflow_dispatch` — ещё и с `github.run_id`, `testing-quality` «Гигиена workflow CI») без `cancel-in-progress`.
- Тестов app на устройстве в workflow НЕ SHALL быть (`testing-quality`, «Приёмка app только в своих workflow»).
- Порядок джобов:
  - джобы сборки зависят от `verify`;
  - подписывающие джобы — от джобов сборки;
  - `checksums` — от всех джобов сборки и подписи;
  - `publish` — от `checksums` и `attest`.
- `publish`, `attest` и `site-deploy` SHALL выполняться только для события `push` тега.

#### Scenario: Форма workflow выпуска
- **WHEN** тест сторожа читает `.github/workflows/release.yml`
- **THEN** проверка проходит при всех условиях (`release_workflow_test.dart`):
  - в блоке `on:` только `push` с `tags: ['v*']` и `workflow_dispatch`;
  - верхний `permissions:` — `contents: read`;
  - `write` есть только у `publish`, `attest`, `site-deploy` и `sign-windows` (последний — только `id-token: write`);
  - `secrets.`, кроме `secrets.GITHUB_TOKEN`, есть только в `sign-macos`, `sign-windows` и `site-deploy`;
  - ни один `runs-on` не оканчивается на `-latest`;
  - у `publish` есть условие на событие `push`

#### Scenario: Секрет вне подписывающего джоба
- **WHEN** джоб `build-desktop` ссылается на `secrets.MACOS_CERTIFICATE_P12_BASE64`
- **THEN** `fvm dart run melos run guard` падает и называет джоб и секрет

#### Scenario: Выпуск не идёт на pull request
- **WHEN** в `release.yml` добавлено событие `pull_request`
- **THEN** `fvm dart run melos run guard` падает и называет событие

#### Scenario: Пробный прогон ничего не публикует
- **WHEN** `release.yml` запущен через `workflow_dispatch` на ветке `develop`
- **THEN** джобы сборки, подписи (в режиме без секретов, «Подпись и нотаризация артефактов») и `checksums` выполняются, а артефакты доступны как артефакты запуска. `publish`, `attest` и `site-deploy` пропущены (`skipped`), GitHub Release не создаётся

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

### Requirement: Артефакты выпуска
Джобы сборки SHALL собирать артефакты на нативном раннере каждой цели, без кросс-компиляции (design.md, D12, D20).

**Терминальный клиент и агент.**
- Сборка — скриптами `build:cli` и `build:agent` для целей `linux-x64`, `linux-arm64`, `macos-arm64`, `windows-x64`.
- Имена:
  - для `linux-*` и `macos-arm64` — `codelab-<версия>-<цель>` и `codelab-agent-<версия>-<цель>` без архива;
  - для `windows-x64` — архив `codelab-cli-<версия>-windows-x64.zip` с подписанными `codelab.exe` и `codelab-agent.exe`.
- До загрузки артефакта:
  - `codelab --version` SHALL печатать `codelab <версия>`;
  - `codelab-agent serve --stdio` SHALL отвечать на `initialize` ответом, где версия агента равна `<версия>`.

**App** — `flutter build <ОС> --release` в `apps/codelab_desktop`:
- macOS — `CodeLab-<версия>-macos-universal.dmg`;
- Windows — `codelab-app-<версия>-windows-x64.zip`: весь каталог `build/windows/x64/runner/Release` (`codelab_desktop.exe`, `flutter_windows.dll`, `data\`, DLL плагинов), архив собирает шаг workflow; и `codelab-app-<версия>-windows-x64.msix`. Его собирает `msix:create` пакета `msix` с параметрами релиза `--build-windows false --sign-msix false --publisher <vars.MSIX_PUBLISHER>` поверх `msix_config`, без правки `pubspec.yaml`. Подписывает пакет `sign-windows`, а не тестовый сертификат пакета `msix`;
- Linux — `codelab-app-<версия>-linux-x64.tar.gz` и `codelab-app_<версия>_amd64.deb`.

`.dmg`, `.msix`, архив app Windows и архив CLI Windows SHALL собираться из уже подписанного содержимого («Подпись и нотаризация артефактов»). Архивы zip сами не подписываются и SHALL входить в `SHA256SUMS` и в аттестации.

**Контрольные суммы.** Джоб `checksums` SHALL записать `SHA256SUMS`:
- строка на каждый файл выпуска, кроме самого `SHA256SUMS`, в виде `<sha256>  <имя файла>`;
- перевод строки LF, сортировка по имени файла.

До записи `SHA256SUMS` джоб `checksums` SHALL сверять файлы выпуска с полным перечнем имён этого требования. Для события `push` тега недостающий файл SHALL делать `checksums` красным с аннотацией `::error::`, которая называет недостающие имена, и `publish` при этом НЕ SHALL выполняться; для `workflow_dispatch` — аннотация `::warning::` с теми же именами. Выпуск по тегу без подписанных артефактов поэтому невозможен, даже пока подписывающих джобов в workflow нет (design.md, D8, D13).

#### Scenario: Неполный выпуск по тегу
- **WHEN** `release.yml` запущен push тега, а среди артефактов нет `CodeLab-<версия>-macos-universal.dmg`
- **THEN** `checksums` красный с аннотацией `::error::`, которая называет `CodeLab-<версия>-macos-universal.dmg`; `publish` не запускается, GitHub Release не создаётся

#### Scenario: Версия бинаря не совпадает
- **WHEN** собранный `codelab` печатает `codelab 0.1.0`, а выпуск — `0.2.0`
- **THEN** джоб сборки этой цели красный, и артефакт не загружается

#### Scenario: Агент сообщает версию
- **WHEN** дымовая проверка подаёт собранному `codelab-agent serve --stdio` запрос `initialize`
- **THEN** ответ содержит версию агента `<версия>`, иначе джоб красный

#### Scenario: MSIX без тестового сертификата
- **WHEN** тест сторожа читает джоб `sign-windows` в `release.yml`
- **THEN** вызов `msix:create` содержит `--sign-msix false`, `--build-windows false` и `--publisher` со значением из `vars.MSIX_PUBLISHER` (`release_workflow_test.dart`)

#### Scenario: Zip app собран из подписанного каталога
- **WHEN** `sign-windows` выполнен для события `push` с секретами, и архив `codelab-app-<версия>-windows-x64.zip` распакован
- **THEN** в нём есть `codelab_desktop.exe`, `flutter_windows.dll` и каталог `data`, а `signtool verify /pa` для `codelab_desktop.exe` из архива проходит

#### Scenario: Каждый файл в SHA256SUMS
- **WHEN** `checksums` собрал артефакты всех джобов сборки и подписи
- **THEN** `SHA256SUMS` содержит ровно по строке на каждый файл, кроме себя, строки отсортированы по имени, а `sha256sum -c SHA256SUMS` в каталоге выпуска проходит

### Requirement: Подпись и нотаризация артефактов
Подписывающие джобы SHALL подписывать артефакты сертификатами владельца (design.md, D19, D21, D22).

**`sign-macos`** (`macos-15`):
- подписывает Developer ID Application по порядку:
  - вложенный код `.app`;
  - сам `.app` — с `--options runtime --timestamp` и `macos/Runner/Release.entitlements`, без `--deep`;
  - бинари `codelab` и `codelab-agent` цели `macos-arm64`;
- отправляет `.app` и бинари в `xcrun notarytool submit --wait`, сшивает тикет с `.app` (`xcrun stapler staple`);
- собирает `.dmg`, подписывает, нотаризует и сшивает его.

**`sign-windows`** (`windows-2022`):
- подписывает Authenticode с отметкой времени RFC 3161 в каталоге `Release` `codelab_desktop.exe` и DLL плагинов, собранные сборкой (кроме `flutter_windows.dll`); подписывает `codelab.exe` и `codelab-agent.exe`;
- после проверки этих подписей собирает из подписанного каталога архив app, архив CLI и `.msix`;
- подписывает `.msix` тем же сертификатом;
- атрибут `Publisher` манифеста `.msix` SHALL побайтно совпадать с Subject сертификата подписи; расхождение SHALL делать джоб красным с аннотацией, где оба значения.

**Проверка подписи** — до загрузки артефактов:
- macOS:
  - `codesign --verify --strict -vv` для `.app`;
  - `codesign -dvv` содержит `Authority=Developer ID Application` и флаг `runtime`;
  - `spctl -a -vv -t exec` для `.app` — `accepted`;
  - `xcrun stapler validate` для `.app` и `.dmg`;
- Windows — `signtool verify /pa` для каждого подписанного файла и `.msix`, проверка наличия отметки времени RFC 3161 у каждой подписи, плюс сравнение `Publisher` манифеста с Subject подписи.

**Секреты и окружение.**
- Для события `push` тега подписывающие джобы SHALL работать в окружении `release` и получать секреты только оттуда.
- Если хотя бы один нужный секрет пуст, джоб SHALL падать до подписи с аннотацией `::error::`, которая называет имена отсутствующих секретов, но не значения. `checksums` и `publish` при этом НЕ SHALL выполняться.
- Для `workflow_dispatch` подписывающие джобы SHALL работать без окружения и без секретов:
  - собирать `.dmg` из ad-hoc `.app`, а `.msix` — с `--sign-msix false` и публикатором `vars.MSIX_PUBLISHER` или заглушкой; такой `.msix` не устанавливается, он проверяет только упаковку;
  - пропускать подпись, нотаризацию и их проверку с аннотацией `::warning::` о неподписанной пробной сборке.
- Значения секретов, файлы сертификатов и временная связка ключей НЕ SHALL попадать в журналы и артефакты. Связка ключей и файлы сертификатов SHALL удаляться шагом `if: always()`.

#### Scenario: Выпуск без секрета подписи
- **WHEN** `release.yml` запущен push тега `v0.2.0`, а в окружении `release` нет секрета `MACOS_CERTIFICATE_P12_BASE64`
- **THEN** `sign-macos` красный с аннотацией, которая называет `MACOS_CERTIFICATE_P12_BASE64`; `checksums` и `publish` не запускаются, GitHub Release не создаётся

#### Scenario: Пробный прогон без секретов
- **WHEN** `release.yml` запущен через `workflow_dispatch`
- **THEN** `sign-macos` и `sign-windows` зелёные с аннотацией `::warning::` о неподписанной сборке; `.dmg`, `.msix`, архив app Windows и архив CLI Windows есть среди артефактов запуска

#### Scenario: Подпись macOS проверена
- **WHEN** `sign-macos` выполнен для события `push` с секретами
- **THEN** журнал содержит успешные `codesign --verify`, `spctl` с `accepted` и `stapler validate` для `.app` и `.dmg`, иначе джоб красный

#### Scenario: Подпись Windows проверена
- **WHEN** `sign-windows` выполнен для события `push` с секретами
- **THEN** `signtool verify /pa` проходит для `codelab_desktop.exe` и DLL плагинов в каталоге `Release`, для `codelab.exe`, `codelab-agent.exe` и `.msix`, каждая подпись имеет отметку времени RFC 3161, а `Publisher` манифеста совпадает с Subject подписи; иначе джоб красный

#### Scenario: Секрет не печатается
- **WHEN** тест сторожа читает шаги `sign-macos` и `sign-windows`
- **THEN** секреты передаются через `env:` шага, а не подставляются в текст команды `run:`, и есть шаг очистки с `if: always()` (`release_workflow_test.dart`)

### Requirement: Аттестации происхождения
Джоб `attest` SHALL после `checksums` и до `publish` создавать аттестацию происхождения `actions/attest-build-provenance` для каждого файла из `SHA256SUMS` (design.md, D26; §12.7.6). Права `id-token: write` и `attestations: write` SHALL быть только у этого джоба; исключения — названные в «Workflow выпуска» `site-deploy` (аттестация образа сайта) и `sign-windows` (только `id-token: write` при OIDC). Для `workflow_dispatch` джоб НЕ SHALL выполняться. SBOM НЕ SHALL создаваться.

#### Scenario: Аттестация каждого файла
- **WHEN** выпуск `v0.2.0` опубликован
- **THEN** `gh attestation verify <файл> --repo <владелец>/<репозиторий>` проходит для каждого файла из `SHA256SUMS`

#### Scenario: Права аттестации только у attest
- **WHEN** тест сторожа читает `release.yml`
- **THEN** `attestations: write` есть только у `attest` и `site-deploy`, а `id-token: write` — только у `attest`, `site-deploy` и `sign-windows` (`release_workflow_test.dart`)

### Requirement: GitHub Release выпуска
Джоб `publish` SHALL работать в окружении `release` и создавать GitHub Release тега командой `gh release create`, без сторонних actions (design.md, D14):
- выпуск — черновик (`--draft`): публикует его владелец вручную;
- заголовок — `CodeLab <версия>`;
- тело:
  - текст раздела `CHANGELOG.md` этой версии без заголовка раздела, извлечённый `tool/release/release_check.dart --notes`;
  - примечание о проверке `SHA256SUMS` и аттестаций;
- вложения — все артефакты и `SHA256SUMS`;
- версии ниже `1.0.0` и версии с суффиксом пре-релиза SHALL получать признак pre-release.

GitHub Releases — единственный канал распространения. Если GitHub Release для тега уже существует, `publish` SHALL завершаться ошибкой без изменения существующего выпуска.

#### Scenario: Тело выпуска из CHANGELOG
- **WHEN** `CHANGELOG.md` содержит разделы `## 0.2.0 — 2026-12-20` и `## 0.1.0 — 2026-11-29`, и `release_check.dart --notes` вызывается для `0.2.0`
- **THEN** вывод содержит текст раздела `0.2.0` до заголовка `## 0.1.0`, без строки `## 0.2.0 — 2026-12-20` и без текста раздела `0.1.0` (`release_version_test.dart`)

#### Scenario: Черновик pre-release до 1.0
- **WHEN** `publish` создаёт выпуск `0.2.0`
- **THEN** GitHub Release — черновик с признаком pre-release, и до ручной публикации владельцем он не виден публично

#### Scenario: Выпуск уже существует
- **WHEN** GitHub Release для `v0.2.0` уже есть, и `publish` перезапущен
- **THEN** `publish` красный, а вложения и тело существующего выпуска не изменены
