# codelab_architecture_tests

Сторож границ monorepo: пакет без кода в `lib/`, только тесты. Они падают, если пакет или приложение импортирует запрещённое, тянет лишнюю зависимость или нарушает схему имён. Так границы из [`AGENTS.md`](../../../AGENTS.md) §5 проверяются автоматически, а не на ревью.

Устройство сторожа, таблица правил, разбор сообщений о нарушениях и рецепты описывает [руководство разработчика](doc/README.md).

## Что проверяют тесты

| Файл теста | Что проверяет |
|---|---|
| `test/import_guard_test.dart` | В `lib/` каждого пакета из таблицы `rules` нет запрещённых импортов (`dart:io`, `package:flutter/`, IO-бареля `package:codelab_acp_transports/io.dart` и т. п.). Рядом лежат негативные тесты: они создают временный пакет с нарушением и проверяют, что сторож его находит |
| `test/import_scanner_test.dart` | Сам сканер: `import`, `export`, `part`, условные импорты, исключения `exclude` и запечатывание `sealExclude` |
| `test/pubspec_allowlist_test.dart` | Секция `dependencies` в `pubspec.yaml` ядра агента, `codelab_agent_io`, `codelab_agent_acp`, `codelab_agent_mcp`, `apps/codelab_agent`, `codelab_client_core`, `codelab_client_io`, `apps/codelab_cli`, `codelab_setup`, `codelab_embedded` содержит только разрешённые пакеты. У `apps/codelab_desktop` проверяются только зависимости `codelab_*`: пакеты `codelab_agent_*` туда не попадают |
| `test/package_naming_test.dart` | Каждый член pub workspace называется `codelab_…`, а имя пакета совпадает с именем каталога (ADR-0002). Запрещённые префиксы `package:codelab_…` в правилах указывают на существующие пакеты: после переименования устаревший префикс иначе молча перестал бы что-либо запрещать |
| `test/host_assembly_guard_test.dart` | HOST-6: `apps/codelab_agent` и `codelab_embedded` собирают ядро агента только через `buildAgentCore`, без ручных `ToolRegistry(`, `Agent(`, `AgentRuntime(` |
| `test/parity_evidence_test.dart` | Каждая строка Must матрицы `docs/architecture/proposals/agent-parity-goals.md` ссылается на существующее доказательство. Проверку статуса по отчётам ночного прогона включает переменная `CODELAB_PARITY_RESULTS` |
| `test/ci_scope_test.dart` | Логика `tool/ci/ci_scope.dart`: какие джобы CI запускать по списку изменённых файлов. Правка корневого `CHANGELOG.md` или файлов `site/src/content/news/` запускает джоб `guard` без остальных Dart-джобов (их читает `release_version_test.dart`); `CHANGELOG.md` пакета джобов по-прежнему не запускает. Семь проверок workflow: «Полный прогон CI совпадает с check» (шаги `check` из `pubspec.yaml` равны скриптам полного прогона CI, среди них нет `test:e2e:app:*` и `test:e2e:cli:python-agent`); «macOS-джобы только в app-e2e-macos.yml» (`runs-on` каждого джоба `ci.yml` — `ubuntu-latest`, а `runs-on` с `macos` нет ни в одном файле `.github/workflows/`, кроме `app-e2e-macos.yml`); «Windows-приёмка не идёт на pull request в develop» (разбирает `.github/workflows/app-e2e-windows.yml`: в `on:` нет `push` и `schedule`, `pull_request` допустим только с `branches: [master]`, все `runs-on` — `windows-latest`, есть шаг `test:e2e:app:windows`); «macOS-приёмка не идёт на pull request в develop» (то же для `.github/workflows/app-e2e-macos.yml`: все `runs-on` начинаются с `macos-`, есть шаг `test:e2e:app:macos` и проверка журнала на `^FAILED integration_test/`); «Linux-приёмка не идёт на pull request в develop» (разбирает `.github/workflows/app-e2e-linux.yml`: события `workflow_dispatch` и `pull_request` с `branches: [master]` (оба обязательны), все `runs-on` начинаются с `ubuntu-`, в коде есть `test:e2e:app:linux`, явный размер экрана Xvfb (`-screen 0 `) с проверкой `xdpyinfo`, разбор сводки раннера (`== Summary`, `^FAILED integration_test/`, `^SKIPPED integration_test/`, `^PASSED integration_test/`), права `contents: read` и ни одного `secrets.`); «Windows arm64-приёмка не идёт на pull request в develop» (разбирает `.github/workflows/app-e2e-windows-arm64.yml`: файл существует; в `on:` обязателен `workflow_dispatch`, нет `push` и `schedule`, `pull_request` обязателен и только с `branches: [master]`; все `runs-on` — `windows-11-arm`; у каждого джоба в `env` `PROCESSOR_ARCHITECTURE: ARM64`; в коде есть `tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows` и проверка `AA64`; права `contents: read` и ни одного `secrets.`); «Приёмка app только в своих workflow» (ищет приёмку app во всех файлах `.github/workflows/`, кроме четырёх `app-e2e-*.yml`, и в composite actions `.github/actions/**/action.yml`; признаки: `test:e2e:app:`, `run_app_e2e.dart`, `xvfb`, `flutter test … -d <устройство>` — любое устройство, а также `integration_test/` вместе с `-d (linux|macos|windows)`). |
| `test/workflow_hygiene_test.dart` | Гигиена workflow CI: правила над всеми `.github/workflows/*.yml` и composite actions `.github/actions/**/action.yml`. Каждое правило — функция из `test/support/workflow_hygiene.dart`; нарушение печатается как `файл:строка: правило: …`. Правила: внешний `uses:` закреплён полным SHA (40 hex) с комментарием `# vX.Y.Z` в той же строке, локальные `./…` не проверяются (D2); у каждого workflow есть `permissions: contents: read` на верхнем уровне, права записи (`contents`, `attestations`) и `write-all` запрещены везде, кроме джобов `publish`, `attest` и `site-deploy` файла `release.yml`; джобу `sign-windows` разрешён только `id-token: write` (D4, Q11а); у каждого джоба есть `timeout-minutes` (D4); у каждого `actions/checkout` есть `persist-credentials: false` (D4); `prepare` активирует FVM командой с `"$FVM_VERSION"`, а непустая `FVM_VERSION` задана в `env:` шага, литерал версии в команде запрещён (D3); в `key:` и `restore-keys:` шага `actions/cache` есть `runner.arch` (D6); в каждом workflow с `workflow_dispatch` группа `concurrency` содержит `github.run_id` для `workflow_dispatch`, а `cancel-in-progress` истинно только для `pull_request` (D5); каждый `app-e2e-*.yml` вызывает `./.github/actions/prepare` с `link-sdk: 'true'` и не содержит своих шагов `fvm use` и `flutter doctor` (D7). Для каждого правила есть негативные и позитивные тесты на временных файлах, последняя группа проверяет настоящие файлы репозитория |
| `test/dependabot_test.dart` | `.github/dependabot.yml` (D2): файл существует; запись `github-actions` есть для `/` и для каждого каталога composite action (`/.github/actions/<имя>`, список берётся из `.github/actions/*/action.yml`, а не из константы); есть запись `npm` для `/site`; экосистемы `pub` нет; у каждой записи `target-branch: develop`. Тесты на временных файлах и проверка настоящего репозитория |
| `test/release_version_test.dart` | Согласованность версии выпуска (D10, D11) логикой `tool/release/release_version.dart` и `release_check.dart`. Негативные сценарии идут на временном дереве: расхождение версии `apps/codelab_cli`, `apps/codelab_agent`, `codelab_desktop` (без номера сборки `+N`) и констант `cliVersion`, `agentVersion`, `embeddedAgentVersion`; нет раздела `## <версия> — <дата>` в `CHANGELOG.md`; нет новости `site/src/content/news/<версия>.md`, её `version` или `date` отличаются; `msix_version` не равен `<MAJOR.MINOR.PATCH>.<номер сборки>`; имя тега не `v<версия>`. Проверяются коды выхода `release_check` (0, 1, 64) и `--notes`. Последний тест читает настоящее дерево: правка версии без CHANGELOG и новости ломает его на каждом коммите |
| `test/release_workflow_test.dart` | Форма `.github/workflows/release.yml` правилами из `test/support/release_workflow.dart`: негативные тесты на временных образцах и проверка настоящего файла. Правила: события только `push` тегов `v*` и `workflow_dispatch` (без `pull_request`, `schedule`, веток); обязательные джобы `verify`, `build-cli`, `build-desktop`, `sign-macos`, `pack-windows`, `sign-windows`, `checksums`, `attest`, `publish`, образы без `-latest`, нет `test:e2e:app`, `concurrency` с `run_id` и без отмены, порядок `needs`, условие `push` у публикующих джобов; права (верх — только `contents: read`, запись только у своих джобов); `secrets.*` и окружение `release` только у своих джобов; `msix:create` (в том числе `--architecture`); цель Windows arm64 в сборке; секрет через `env:` и очистка; свойства безопасности выпуска |
| `test/signing_modes_test.dart` | Запускает `tool/release/signing_modes.dart` без зависимостей. Проверяет независимый выбор `macos_signing_mode` и `windows_signing_mode` по тегу и настройкам `MACOS_SIGNING_MODE` и `WINDOWS_SIGNING_MODE`, границу `v1.0.0-rc.1` и ручной `dry-run`. При ошибке настройки оба выхода должны остаться пустыми |
| `test/release_macos_test.dart` | Проверяет `tool/release/macos.sh` с подменой инструментов Apple. Режим `unsigned` допустим только на теге, совпадающем с версией `0.x`. Для успеха нотаризации нужны статус `Accepted` и код выхода 0 |
| `test/release_smoke_test.dart` | Дымовая проверка агента `tool/release/smoke_agent.dart`, которую вызывает `build-cli`: фальшивый агент во временном каталоге отвечает на `initialize` совпадающей версией (успех), другой версией, без `agentInfo`, молчит (таймаут) или не запускается; агенту передаётся минимальная конфигурация во временном `CODELAB_HOME` без ключа, каталог удаляется после запуска |
| `test/app_e2e_plan_test.dart` | Правила раннера Windows-, macOS- и Linux-приёмки из `tool/e2e/app_e2e_plan.dart`: `fileOutcome` (коды 0, 79 и остальные), `runExitCode` (упавший файл не прерывает прогон, итог 1), `e2eDartExecutable` (`dart.exe` в кэше SDK на Windows, `bin/dart` на других ОС), `flutterTestArgs` (файл, `-d`, `--dart-define=CODELAB_E2E_DART=…`; случаи macOS и Linux: `-d macos` или `-d linux` и путь, оканчивающийся на `.fvm/flutter_sdk/bin/dart`), `appE2eFiles` (сортировка, без `flutter_test_config.dart` и `support/`, неизвестный файл — ошибка с его именем) |
| `test/legal_documents_test.dart` | Форма корневых `PRIVACY.md`, `PRIVACY.ru.md`, `TERMS.md`, `TERMS.ru.md`: первая строка с датой редакции, порядок заголовков, одна дата у пары, нет слов согласия; корневой `README.md` ссылается на документы |
| `test/ui_literals_test.dart` | В `apps/codelab_desktop/lib/app` целиком, в `presentation/` фич desktop и в `codelab_ui` нет английских литералов интерфейса мимо каталога ARB, кроме записей `test/support/ui_literals_allowlist.txt` с причиной |
| `test/report_leaks_test.dart` | Отчёты прогонов не содержат секретов. Без `CODELAB_REPORT_LEAKS_DIR` тест пропускается |

Среди правил `rules.dart`: `package:codelab_setup/io.dart` запрещён во всём `apps/codelab_cli/lib`, кроме `src/run.dart`, и в `apps/codelab_cli/bin`; `packages/flutter/codelab_ui/lib` не импортирует `package:desktop_drop/`.

Правила импортов собраны в одной таблице `rules` (`test/support/rules.dart`). Каждое правило — `PackageRule`:

| Поле | Значение |
|---|---|
| `dir` | пакет (сканируется его `lib/`) или каталог внутри `lib/`, `bin/` — путь от корня репозитория |
| `forbidden` | запрещённые префиксы URI |
| `exclude` | файлы и каталоги (с `/` на конце), на которые запрет не действует: IO-барель и его реализация, сценарный слой |
| `sealExclude` | `true` (по умолчанию) — остальной код пакета не может ссылаться на файлы из `exclude`; `false` — `exclude` только снимает запрет |

Помощники тестов workflow лежат в `test/support/`:

| Файл | Назначение |
|---|---|
| `release_workflow.dart` | Правила workflow выпуска (см. выше) над `WorkflowLines`; обязательные джобы и таблицы допустимых прав, секретов и окружений |
| `workflow_lines.dart` | `WorkflowLines`: построчный разбор workflow и composite action без пакета `yaml` (его нет в зависимостях сторожа): события `on:`, `runs-on`, джобы, шаги с `env:` и `uses:`, блоки верхнего уровня. Рассчитан на стиль репозитория (отступ в два пробела, блочные списки шагов); синтаксис YAML не проверяет, строки-комментарии не считает данными |
| `workflow_hygiene.dart` | `workflowFiles(root)` — перечень проверяемых файлов — и функции правил гигиены (`pinViolations`, `permissionsViolations`, `timeoutViolations`, `persistCredentialsViolations`, `fvmVersionViolations`, `cacheArchViolations`, `concurrencyViolations`, `e2ePrepareViolations`); пустой список — правило выполнено |
| `dependabot.dart` | `dependabotViolations(root)` и построчный разбор записей `updates` (`package-ecosystem`, `directory`/`directories`, `target-branch`) |

Правила `release.yml` — в `release_workflow.dart`: `releaseEventsViolations`, `releaseJobsViolations`, `releasePermissionsViolations`, `releaseSecretScopeViolations`, `releaseSafetyViolations`, `releaseMacosViolations`, `releaseWindowsModeViolations`, `releaseMsixViolations`, `releaseMsixDryRunViolations`, `releaseWindowsArm64Violations`, `releaseSecretHandlingViolations`. Каждое возвращает строки `файл:строка: правило: …`. `releaseSafetyViolations` (D6, D8, D14, D21) проверяет: каждый `prepare` с `cache: 'false'`; `download-artifact` без маски `pattern:`, а `checksums` не берёт промежуточные артефакты сборки (входы `sign-*`) и не копирует по маске; в `checksums` есть перечень полноты D12; `publish` сверяет тег с `github.sha` и выполняет `sha256sum -c SHA256SUMS`.

- Для аттестаций (D26) сторож требует `attest` только на теге после успешного `checksums`, права `id-token: write` и `attestations: write`, проверку сумм и передачу `release/SHA256SUMS` в `actions/attest-build-provenance`. Джоб `publish` должен зависеть от успеха `attest` и включать команду `gh attestation verify` в примечания выпуска.
- `releaseMacosViolations` проверяет зависимости `sign-macos`, выбор режима в `verify`, раздельные шаги `signed`, `unsigned` и `dry-run`, очистку и дымовую проверку. Доступ к окружению `release` и секретам Apple разрешён только на теге в режиме `signed`. Для `unsigned` в примечаниях нужно предупреждение о Gatekeeper. Для `checksums` обязательны успешный `sign-macos`, DMG и оба бинарника из его артефакта.
- `releaseWindowsModeViolations` проверяет выбор режима в `verify`, изоляцию `pack-windows` от секретов, загрузку каталога `Release` до создания MSIX, условия `checksums` и предупреждение SmartScreen в примечаниях. До подключения Authenticode режим `signed` блокируется. Для `unsigned` и `dry-run` обязательны четыре ZIP (Desktop и CLI для x64 и arm64). MSIX и исходные каталоги сборки не входят в `SHA256SUMS`.
- `releaseMsixViolations` и `releaseMsixDryRunViolations` проверяют диагностическую упаковку без подписи в `build-desktop`. Для `msix:create` архитектура передаётся явно через `--architecture "$ARCH"` из `matrix.arch`. Упаковка, проверка архитектуры и загрузка пакета разрешены только при `workflow_dispatch` в режиме `dry-run`.
- Правило `releaseWindowsArm64Violations` («Windows arm64 в сборке») проверяет джобы `build-cli` и `build-desktop`: в матрице есть цель `windows-arm64` на `windows-11-arm` с `processor-architecture: ARM64` (у `build-desktop` ещё `arch: arm64`), у `windows-x64` — `processor-architecture: AMD64`; `PROCESSOR_ARCHITECTURE` джоба берётся из `matrix.processor-architecture`; есть шаг Windows, который сверяет поле `Machine` (`AA64` и `8664`); у шагов проверки архитектуры запрещены `continue-on-error` и произвольное `if`; в `build-desktop` обязателен шаг, который сверяет `ProcessorArchitecture` пакета MSIX с `$env:ARCH`; в шагах `build-desktop` нет литерала `build/windows/x64`. Сообщение называет джоб и недостающее.

Новое правило гигиены добавляется функцией в `workflow_hygiene.dart`, тестами на временных файлах (негатив и позитив) и вызовом в группе «настоящие workflow и actions». Что эти правила означают для CI — [CI и выпуск](../../../docs/ops/ci-and-release.md).

Списки допустимых зависимостей лежат не в `rules.dart`, а в константах `*Allowlist` в начале `test/pubspec_allowlist_test.dart`.

## Как запустить

Из корня репозитория:

```bash
fvm dart run melos run guard
```

Скрипт выполняет `fvm dart test packages/dart/codelab_architecture_tests`. Тот же набор можно запустить из каталога пакета:

```bash
cd packages/dart/codelab_architecture_tests
fvm dart test
```

Один файл или один тест:

```bash
fvm dart test test/workflow_hygiene_test.dart
fvm dart test test/import_guard_test.dart
fvm dart test test/import_guard_test.dart --name "codelab_client_core"
```

Чистый прогон занимает около десяти секунд и заканчивается строкой `All tests passed!` (число тестов растёт вместе с правилами):

```text
00:08 +366 ~3: All tests passed!
```

Три пропуска (`~3`): `report_leaks_test.dart` без `CODELAB_REPORT_LEAKS_DIR` и две проверки статуса в `parity_evidence_test.dart` без `CODELAB_PARITY_RESULTS`.

## Как читать нарушение

Нарушение импорта — это строка `файл:строка -> URI` с путём от корня репозитория. Тест падает с таким списком в `reason`. Формат зафиксирован в негативных тестах пакета:

```text
pkg/lib/a.dart:1 -> dart:io
pkg/lib/a.dart:2 -> package:flutter/widgets.dart
```

Суффикс `(excluded file)` значит нарушение запечатывания: файл ссылается на файл из `exclude` правила, которому такая ссылка запрещена. Например, основной барель `codelab_embedded` не должен подтягивать `lib/io.dart`.

Нарушение allowlist выглядит как `not in allowlist: <пакеты>`. Лишний пакет надо убрать из `dependencies`. Расширять allowlist без OpenSpec change нельзя.

Нарушение имён: строки вида `<каталог> -> <имя пакета>` или устаревший префикс `package:codelab_…`.

## Как добавить правило для нового пакета

Кратко:

1. Добавьте пакет в `workspace:` корневого `pubspec.yaml` под схемой имён `codelab_<сторона>_<слой>` (`AGENTS.md` §5).
2. Добавьте `PackageRule` в `test/support/rules.dart` и негативный тест в `test/import_guard_test.dart`.
3. Если пакет ограничивает зависимости, добавьте `*Allowlist` и тест в `test/pubspec_allowlist_test.dart`.
4. Обновите корневые `README.md` и `AGENTS.md` §5, выполните `melos bootstrap` и `melos run guard`.

Скелеты кода, проверенные запуском, и подробности — в [рецепте руководства](doc/01-rules-and-extending.md#как-добавить-правило-для-нового-пакета). Тест правила падает, если `dir` не существует, а `package_naming_test.dart` — если префикс в `forbidden` не указывает ни на один пакет.

## Место в архитектуре

Пакет не входит в граф зависимостей рабочего кода: его никто не импортирует. Он только читает исходники и `pubspec.yaml` других пакетов от корня репозитория. Корень находит `repoRoot()` — ближайший каталог вверх с `workspace:` в `pubspec.yaml`, поэтому тесты работают и из корня, и из каталога пакета. `ci_scope_test.dart` импортирует `tool/ci/ci_scope.dart` из корня репозитория.

Зависимости (`pubspec.yaml`): только `dev_dependencies` — `test`, `path`, `lints`.

## Смотрите также

- [`AGENTS.md`](../../../AGENTS.md) §5 — границы пакетов и список запретов, которые проверяет сторож.
- [`docs/architecture/layers-and-dependencies.md`](../../../docs/architecture/layers-and-dependencies.md) — слои и направление зависимостей.
- [CI и выпуск](../../../docs/ops/ci-and-release.md) — как устроены workflow, которые проверяют тесты гигиены.
- README защищаемых пакетов: [`codelab_agent_core`](../codelab_agent_core/README.md), [`codelab_embedded`](../codelab_embedded/README.md), [`codelab_setup`](../codelab_setup/README.md), [`codelab_client_core`](../codelab_client_core/README.md), [`codelab_client_io`](../codelab_client_io/README.md), [`codelab_agent_mcp`](../codelab_agent_mcp/README.md).
