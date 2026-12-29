Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — требование и сценарий дельты или решение design.md.

**Пути и исполнители.** Меток `[protocol]`, `[agent]`, `[client]`, `[desktop]` в этом change нет. Исполнители указаны в тексте.
- **CI** — `.github/workflows/*.yml`, `.github/actions/prepare/action.yml`, `.github/dependabot.yml`, `tool/release/**`, тесты `packages/dart/codelab_architecture_tests/test/{workflow_hygiene,dependabot,release_version,release_workflow,ci_scope}_test.dart` и `test/support/{workflow_lines,workflow_hygiene,dependabot}.dart`. Исполнитель — `ci-engineer` (зона CI в таблице `CLAUDE.md`); джоб `site` и ветка сайта в `tool/ci/ci_scope.dart` остаются у `site-engineer`.
- **desktop-engineer** — параметры релизной сборки MSIX (`apps/codelab_desktop/pubspec.yaml`, `apps/codelab_desktop/windows/README.md`) и шаги сборки, подписи и упаковки app в `release.yml`, если владелец CI-зоны их передаёт: знание `apps/codelab_desktop/{macos,windows,linux}/`.
- **site-engineer** — правило `tool/ci/ci_scope.dart` для `site/src/content/news/**` (ветка сайта, зона по `CLAUDE.md`).
- **codelab-architect** — `docs/architecture/**`, `openspec/**`; `AGENTS.md` — только после одобрения пользователя.
- **docs-writer** — `docs/ops/**`, README и `doc/` приложений и пакетов.
- **Владелец** — настройки GitHub (rulesets, окружение `release`, секреты, переменные репозитория), запуск `gh workflow run`, одобрение развёртываний, ручная публикация черновика выпуска.

Что проверяется только на хосте GitHub (1.16, 2.13, 2.14, 3.5): результат — ссылка на запуск Actions в отчёте исполнителя. Утверждать «прошло» без запуска нельзя (§21). `workflow_dispatch` доступен только для workflow из `develop`, поэтому прогоны — после merge фазы.

## 0. Условия старта

Задача 0.1б (Q11) и часть 2.10 для Windows перенесены в [`add-windows-authenticode-signing`](../add-windows-authenticode-signing/proposal.md) вместе с проверкой подписей и отметок времени на первом подписанном выпуске Windows. Номера сохранены. Перенос не меняет D20 и защиту 2.8б.

- [x] 0.1 (codelab-architect) Решения владельца по Q1–Q10 первой редакции внесены в design.md (2026-12-07; D2, D12, D14, D17, D19–D22, D26, D27), дельты и задачи обновлены.
- [x] 0.1а (codelab-architect) Ответы на Q4a (см. перенос в D17), Q5a (→ D23), Q12 (→ D24) внесены в design.md (2026-12-07); runbook для владельца — D25 и задача 2.16а.
- [x] 0.1г (codelab-architect) Ответ на Q13 — включить `.zip` каталога `Release` — внесён в design.md (D20а, 2026-12-07), дельта и задачи обновлены.
- [x] 0.2 (CI) До задач 1.12–1.13 и любых правок `app-e2e-*.yml`: PR #592 влит в `develop` — `git log origin/develop -- tool/e2e/ci_run_app_e2e.sh` не пуст. Если PR закрыт без merge — остановиться и вернуть вопрос архитектору (D7).
- [ ] 0.3 (codelab-architect) Перед архивацией дождаться архивации `add-linux-e2e-ci`. [Приёмка Linux](https://github.com/pese-git/codelab-app/actions/runs/50783822737) на [PR #689](https://github.com/pese-git/codelab-app/pull/689) прошла. В [задачах Linux](../add-linux-e2e-ci/tasks.md) ещё открыт пункт 6.2. После переноса его дельты в основную спецификацию сверить MODIFIED «Непрерывная интеграция» с актуальной `testing-quality`. Сохранить изменения по хостам macOS, приёмке Linux и единственному обязательному статусу из `ci.yml`.

## 1. Фаза 1 — укрепление CI (отдельный pull request, независим от фазы 2; D1–D7, D15)

- [x] 1.1 (CI) Общий помощник `test/support/workflow_lines.dart`: разбор `runs-on`, `on:`, джобов, `permissions:`, `concurrency:`, `environment:`, `env:` шагов и `uses:` построчно. Повторяющийся разбор из `ci_scope_test.dart` переносится без изменения проверок; `ci_scope_test.dart` зелёный до и после. Геттеры `WorkflowJob.environment` и `WorkflowStep.envNames` фазе 1 не нужны: их использует `release_workflow_test.dart` в фазе 2 (2.6 — окружение `release` и секреты через `env:`), `ci-engineer` не дублирует этот разбор.
- [x] 1.2 (CI) Тест — `workflow_hygiene_test.dart`, закрепление SHA: сценарии «Action по тегу», «Action по SHA с тегом», «Локальный action». Негативные случаи — на временных файлах. Проверка настоящего `.github/` красная.
- [x] 1.3 (CI) Реализация: все внешние `uses:` в `ci.yml`, `app-e2e-*.yml` и `prepare` закреплены по SHA с `# vX.Y.Z`. SHA — для тега той же мажорной версии, что сейчас (D2). 1.2 зелёный.
- [x] 1.4 (CI) Тест — сценарии «Право записи в проверке кода», «Джоб без лимита времени», «Checkout с токеном в .git/config». Красный по `persist-credentials` (`ci.yml`, `app-e2e-macos.yml`, `app-e2e-windows.yml`). Права и лимиты уже соблюдены — эта часть характеризационная, её проверяют негативные случаи.
- [x] 1.5 (CI) Реализация: `persist-credentials: false` у каждого checkout (D4). По журналу pull request проверить, что `git diff origin/develop` в `scope` работает. 1.4 зелёный.
- [x] 1.6 (CI) Тест — сценарий «FVM без версии».
- [x] 1.7 (CI) Реализация: версия FVM — одна переменная в `prepare`; ключ кэша и `restore-keys` с `runner.arch` (D3, D6). 1.6 зелёный, `runner.arch` проверяет тот же тест.
- [x] 1.8 (CI) Тест — сценарий «Ручные запуски приёмки не вытесняют друг друга».
- [x] 1.9 (CI) Реализация: concurrency трёх `app-e2e-*.yml` по D5. 1.8 и три теста приёмки зелёные.
- [x] 1.10 (CI) Тест — сценарии «Composite action без каталога в Dependabot» и «Dependabot для сайта».
- [x] 1.11 (CI) Реализация: `.github/dependabot.yml` — `github-actions` (`/`, `/.github/actions/prepare`, `weekly`) и `npm` (`/site`, `monthly`), группировка, `target-branch: develop` (D2). 1.10 зелёный.
- [x] 1.12 (CI) Тест (после 0.2): каждый `app-e2e-*.yml` вызывает `prepare` с `link-sdk: 'true'` и не содержит своих `fvm use` и `flutter doctor` (D7).
- [x] 1.13 (CI) Реализация: вход `link-sdk` у `prepare`, удаление шагов из трёх workflow. 1.12, «Приёмка app только в своих workflow» и три теста приёмки зелёные.
- [x] 1.14 (CI) Диагностика D3, проверяется ревью и прогоном 1.16: `dpkg-query -W` в Linux-приёмке; `HOMEBREW_NO_AUTO_UPDATE=1` и версия `displayplacer` в macOS-приёмке.
- [x] 1.15 (CI) Локальные проверки §21: формат изменённых файлов, `fvm dart analyze` в `codelab_architecture_tests`, `fvm dart run melos run guard`. В описании pull request — перечень и пометка, что полный `check` не запускался.
- [x] 1.16 (Владелец, отчёт — CI) Выполнено на ветке до merge (прогоны `workflow_dispatch` на `feature/harden-ci-and-add-release-pipeline`, все success: ci https://github.com/pese-git/codelab-app/actions/runs/47707084637, linux https://github.com/pese-git/codelab-app/actions/runs/47707089429, macos https://github.com/pese-git/codelab-app/actions/runs/47707093410, windows https://github.com/pese-git/codelab-app/actions/runs/47707097320). Исходная формулировка: после merge фазы 1: `gh workflow run ci --ref develop` и три `gh workflow run app-e2e-<ос> --ref develop`. Ссылки, зелёные итоги, строки диагностики 1.14.
- [x] 1.17 (codelab-architect) `docs/architecture/testing.md` §74 — гигиена workflow: нормы ссылкой на требование, обоснование D2–D7.
- [x] 1.18 (docs-writer) `packages/dart/codelab_architecture_tests/README.md` — `workflow_hygiene_test.dart`. Новый `docs/ops/ci-and-release.md` — разделы «Workflow», «Требуемая конфигурация GitHub» (D27 и текущее состояние из design.md «Context»), «Pull request Dependabot». Строка в `docs/ops/README.md`.
- [x] 1.19 (Владелец) Настроить и проверить отдельные rulesets по D27. Обе ветки требуют pull request, запрет удаления и force push. Для `develop` обязателен `ci`. Для `master` обязательны `ci`, `app-e2e-windows`, `app-e2e-windows-arm64`, `app-e2e-macos`, `app-e2e-linux` и слияние только через merge commit. Теги `v*` создаёт только владелец, их нельзя удалить или переместить.
  - 2026-12-21 (Asia/Singapore) по просьбе владельца настроены и повторно проверены через GitHub API правила `develop` (25658192), `master` (30070716), создания тегов (30070725) и запрета их изменения и удаления (30070721). Обязательные статусы привязаны к GitHub Actions. Проверены действующие правила веток и исключение владельца только для создания тегов. Тестовые теги не создавались. Выполнен также пункт 8.8 `add-windows-arm64-release`.

## 2. Фаза 2 — выпуск по тегу (D8–D14, D19–D22, D15)

- [x] 2.1 (CI) Тест — `release_version_test.dart` на временном дереве: сценарии «Расходится константа», «Нет раздела CHANGELOG», «Нет новости или другая дата», «Номер сборки desktop не учитывается», «Пре-релиз», «Версия MSIX не соответствует», «Тег не совпадает с версией», «Имя тега не semver». Красный.
- [x] 2.2 (CI) Реализация: `tool/release/release_version.dart` и `tool/release/release_check.dart` (`--tag`, коды `0`/`1`/`64`, doc-комментарии §15) (D11). 2.1 зелёный.
- [x] 2.3 (CI) Тест на настоящем дереве — «Согласованное дерево». Зелёный сразу: характеризационный инвариант, поведение при расхождении проверяет 2.1.
- [x] 2.4 (site-engineer) Тест — `ci_scope_test.dart`, сценарий «Правка CHANGELOG или новости запускает сторож». Красный.
- [x] 2.5 (site-engineer) Реализация правила в `tool/ci/ci_scope.dart` (D11). 2.4 и группа `site` зелёные.
- [x] 2.6 (CI) Тест — `release_workflow_test.dart`: сценарии «Форма workflow выпуска», «Секрет вне подписывающего джоба», «Выпуск не идёт на pull request», «MSIX без тестового сертификата», «Секрет не печатается». Переименование теста macOS в `ci_scope_test.dart` — сценарий «macOS-хосты только в приёмке app и в выпуске». Красный.
- [x] 2.7 (CI) Реализация `release.yml`, часть 1:
  - события, права, concurrency;
  - `verify` по D10;
  - `build-cli` — четыре цели D12, дымовые проверки `--version` и `initialize`, `upload-artifact` с `retention-days: 7`.

  Гигиена 1.2, 1.4 и сценарии формы 2.6 зелёные.
- [x] 2.8 (CI или desktop-engineer) Реализация `build-desktop` по D12:
  - macOS: `macos-15`, ad-hoc `FLUTTER_XCODE_*`, `lipo -archs`, `.app` в артефакт;
  - Windows: `windows-2022`, `build:windows`, каталог `Release` в артефакт. Обновление упаковки по решению 2026-12-20 — задачи 2.8а–2.9;
  - Linux: `ubuntu-22.04`, пакеты из `linux/README.md`, `build:linux:deb` с `vars.DEBFULLNAME`/`DEBEMAIL` (D23: пробный прогон без переменных — заглушка и `::warning::`, тег без переменных — `::error::`), `.tar.gz`.
- [x] 2.8а `[ci]` (CI) Красные тесты выбора режима D20 и структуры workflow в стороже. Проверить пустое значение и `signed`, явный `unsigned` на `v0.1.1`, игнорирование с предупреждением на `v1.0.0-rc.1`, `v1.0.0` и `v2.0.0`, ошибку на неизвестном значении. Проверить независимость от GitHub pre-release, отсутствие чтения переменной на `workflow_dispatch`, блокировку `signed` до появления `sign-windows`. Для `pack-windows` исключить секреты, `release`, OIDC и переход после сбоя подписи.
- [x] 2.8б `[ci]` (CI) Реализация D20. В `verify` на теге после сверки версии однократно читать `vars.WINDOWS_SIGNING_MODE`, передать `windows_signing_mode` всем потребителям. Реализовать `pack-windows` для `unsigned` и `dry-run` с упаковкой двух ZIP каждой архитектуры. До подключения Authenticode в `add-windows-authenticode-signing` при выборе `signed` завершать `verify` ошибкой. Сохранить узел `sign-windows` в графе по D8 с аварийным завершением при неожиданном запуске, проверить это тестом. Тесты 2.8а зелёные.
- [x] 2.9 (desktop-engineer) Диагностическая сборка MSIX в `build-desktop` только для `workflow_dispatch` (D20).
  - После загрузки каталога для ZIP шаг запускает `fvm dart run msix:create` из `apps/codelab_desktop` напрямую. Через `melos exec` обрезалось имя издателя ([прогон 47836322530](https://github.com/pese-git/codelab-app/actions/runs/47836322530)). Параметры `msix_config` для локальной разработки сохранены.
  - В [прогоне 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) для x64 и arm64 переданы `--build-windows false`, `--sign-msix false`, `--architecture` и `--publisher`. В журналах нет вызовов `signtool`. Проверены SHA-256 обоих диагностических артефактов и содержимое MSIX. В обоих отсутствует `AppxSignature.p7x`.
  - В обоих `AppxManifest.xml` совпадают `MinVersion="10.0.17763.0"` (Windows 10 1809), `Name="com.openidealab.codelab"`, `Version="0.1.0.1"` и `Publisher="CN=CodeLab Dry Run"`. Значения `ProcessorArchitecture` соответствуют целям `x64` и `arm64`.
  - `release_workflow_test.dart` проверяет параметры, изоляцию MSIX от ZIP и ограничение шагов пробным режимом. Проверка версии остаётся в 2.1. Границы проверки описаны в документации по 2.16. Установка не проверялась, публикация MSIX требует отдельного решения.
- [x] 2.10 (CI или desktop-engineer) Реализация `sign-macos` по D19–D22.
  - Реализация macOS и выбор режима по D19а готовы. Повторная проверка после 2.10б описана в 2.13. До 2.10б все теги требовали Developer ID и нотаризации. В [прогоне 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410/job/156307184226) GitHub принял пустое имя окружения для `workflow_dispatch` (D21). В `sign-macos` пропущены проверка учётных данных и подпись Developer ID с нотаризацией. Упаковка DMG из приложения с подписью ad hoc, очистка и дымовая проверка CLI и агента прошли.
  - проверка секретов первым шагом только для выбранной подписи на теге. В `unsigned` и `dry-run` — предупреждение без доступа к ключам платформы;
  - временная связка ключей, подпись по порядку, `notarytool`, `stapler`, `hdiutil`;
  - нотаризация через ключ API App Store Connect (D24);
  - проверки D22, очистка `if: always()`.

  Для macOS подпись и нотаризация проверяются на первом теге с `signed` для macOS (2.14).

  В D21 зафиксировано условное выражение для `environment`. Тесты 2.6 зелёные.
- [x] 2.10а `[ci]` Красные тесты D19а для выбора режима и сторожа `release_workflow_test.dart`. Проверить пустую и отсутствующую настройку, `signed`, `unsigned`, опечатку и `dry-run` на тегах `v0.1.1`, `v1.0.0-rc.1`, `v1.0.0`, `v2.0.0` и `v2.0.0-beta.1`. Проверить предупреждение при игнорировании `unsigned`, все четыре сочетания режимов с Windows на `0.x` и независимость ручного прогона от обеих переменных. Отклонять доступ к ключам Apple или окружению в `unsigned` и `dry-run`, подмену результата подписи, потерю файла, отсутствие дымовых проверок или предупреждения Gatekeeper.
  - Красные тесты выбора режима, workflow и `macos.sh` зафиксированы в `b003cee5`.
- [x] 2.10б `[ci]` Реализовать D19а в `tool/release/` и `release.yml`. Определять режим в `verify`, передавать `macos_signing_mode` в `sign-macos` и `publish`, ограничить окружение и секреты по D21. Различать тег `unsigned` и ручной `dry-run` при общей упаковке без Developer ID. Сохранить отказ при любой ошибке подписи, обязательные проверки состава всех 13 файлов и блокировку до 3.5. Обновить сторож, добиться зелёных тестов 2.10а, локально проверить упаковку, отказы и примечания D14 для обоих режимов.
  - 2026-12-21. `tool/release/signing_modes.dart` выбирает режимы обеих платформ. Локально проверены примечания для четырёх сочетаний `signed` и `unsigned`. На входах [прогона 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) собраны два DMG, для имитации тега `v0.1.0` в режиме `unsigned` и для `dry-run`. В каждом случае прошли `hdiutil verify`, сверка 89 записей приложения, проверка обеих архитектур, CLI и агента, всех 13 сумм и отказа на шести некорректных комплектах. Это была локальная проверка до слияния PR #677.
  - После слияния [проверка на GitHub](https://github.com/pese-git/codelab-app/actions/runs/50665664127/job/156343110669) прошла в режиме `dry-run`. На тех же входных файлах локально выполнен `macos.sh unsigned` с имитацией тега `v0.1.0` и `MACOS_SIGNING_MODE=unsigned`. Оба DMG прошли `hdiutil verify`. Для каждого из трёх файлов SHA-256 совпал с соответствующим файлом из CI. Сравнивались исполняемый файл приложения внутри DMG, CLI и агент. Настоящий тег не создавался.
- [x] 2.11 (CI) Тест — сценарий «Тело выпуска из CHANGELOG» и случай «нет раздела для `--notes`». Красный → реализация `--notes` в `release_check.dart`. Зелёный. Реализация `--notes` вошла в 2а (PR #598), поэтому тест характеризационный: зелёный сразу, поведение при отсутствии раздела проверяют его негативные случаи.
- [x] 2.11а `[ci]` (CI) Красные тесты D13–D14. Выбранная ветка Windows пропущена или обе запущены, ошибка или отмена выбранной ветки, пропуск обязательных зависимостей, потерянный ZIP, диагностический MSIX или промежуточный файл в комплекте, нет предупреждения о неподписанных исполняемых файлах. Проверить успешную сборку обоих комплектов и отсутствие MSIX в суммах, аттестациях и публикации.
  - Красные тесты зафиксированы в `03dcbcb0`. Локально прошли 75 тестов `release_workflow_test.dart`, включая дополнительные проверки запрета MSIX и промежуточных файлов в `checksums`, `publish` и образце будущего `attest`. Реализация аттестаций описана в 3.5.
- [x] 2.12 (CI) Реализация (D8, D13, D14):
  - На тестовых данных локально выполнены шаги из workflow. PowerShell собрал четыре ZIP с ожидаемым содержимым и отклонил 7 ошибочных вариантов. В Bash сошлись 10 сумм, 14 ошибочных вариантов отклонены. Примечание проверено для `unsigned` и `signed`. Режим Windows `signed` заблокирован по 2.8б до подключения Authenticode в `add-windows-authenticode-signing`. До подключения `attest` в 3.5 публикацию по тегу блокировал последний шаг `checksums` после загрузки `release-files`.
  - 2026-12-21 локально проверен `macos.sh dry-run` на входных артефактах [прогона 50606063664](https://github.com/pese-git/codelab-app/actions/runs/50606063664). Образ прошёл `hdiutil verify`. Совпали содержимое приложения, права файлов и ссылки (89 записей), подтверждены обе архитектуры приложения и четырёх фреймворков. Прошли `codelab --version`, `smoke_agent.dart` и 81 тест workflow. В локальной проверке шага `checksums` совпали все 13 сумм, отклонены шесть неверных наборов файлов.
  - В [прогоне 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) `checksums` сформировал `release-files` без предупреждений о недостающих файлах. Все 13 сумм совпали в CI и при независимой локальной сверке. Каждый файл совпал с исходным артефактом своего задания. В комплекте шесть файлов Linux, четыре ZIP Windows и три файла macOS, а также отдельный `SHA256SUMS`. Диагностические MSIX в комплект и суммы не попали.
  - Повторно после 2.10б [задание checksums](https://github.com/pese-git/codelab-app/actions/runs/50665664127/job/156343346823) собрало 13 файлов и отдельный `SHA256SUMS`. Скачанный манифест совпал с журналом CI, локальный пересчёт подтвердил 13 из 13 сумм. В комплекте DMG и два бинарника macOS arm64, четыре ZIP Windows (Desktop и CLI для x64 и arm64), четыре бинарника Linux (CLI и агент для x64 и arm64), DEB и TAR.GZ Linux x64. Оба диагностических MSIX загружены отдельно.
  - [x] `publish` (D14): окружение `release`, `--draft`, `--prerelease` для `<1.0.0` и суффикса, ошибка при существующем выпуске, сверка тега с `github.sha` и `sha256sum -c`, напоминание об обратном merge, условие `push`; `checksums` (D13) проверяет все 13 файлов по перечню D12 и их источники. Неполный комплект при `push` тега и `workflow_dispatch` завершает проверку с `::error::` до записи `SHA256SUMS`. Перечень проверяет сторож. Тесты 2.6, 1.2, 1.4 зелёные;
  - 2026-12-21 шаг Bash из `checksums` проверен локально на тестовых файлах с именами из манифеста [прогона 50679456677](https://github.com/pese-git/codelab-app/actions/runs/50679456677). Для `workflow_dispatch` (`dry-run`) и `push` (`unsigned`, `signed`) полный комплект дал 13 верных сумм. В каждом режиме отклонены 17 вариантов до записи манифеста. Поочерёдно исключали каждый файл, добавляли MSIX, меняли местами источники двух файлов, подставляли символическую ссылку или меняли имя DMG. Проверялся только шаг сборки комплекта, без подписи и публикации.
  - [x] `checksums` проверяет успешность обязательных зависимостей и ровно одной выбранной ветки Windows, загружает оба ZIP каждой архитектуры только из неё. Включить `.dmg` и бинарники CLI `macos-arm64`. Промежуточные файлы и `.msix` исключить по D13. В `publish` вывести режим и предупреждение для `unsigned` по D14. Тесты 2.11а зелёные.

- [x] 2.13 (Владелец, отчёт — CI) Пробный прогон без секретов выпуска и публикации (D8, D13, D21).
  - **После настройки окружения и переменных.** [Прогон 50685363676](https://github.com/pese-git/codelab-app/actions/runs/50685363676) от 2026-12-21 (Asia/Singapore), `workflow_dispatch` на `develop` (`8023ec2e`, версия `0.1.0`). Успешны 13 из 16 заданий. Пропущены `sign-windows`, `attest` и `publish`. Список выпусков до и после прогона пуст.
  - Манифест из `release-files` совпал с [журналом checksums](https://github.com/pese-git/codelab-app/actions/runs/50685363676/job/156405776942). Локально подтверждены все 13 сумм. Проверены четыре ZIP Windows с 18 файлами EXE и DLL для x64 и arm64, CLI и агент Linux для обеих архитектур, CLI и агент macOS arm64. DMG прошёл `hdiutil verify`. В приложении версии `0.1.0` подтверждены архитектуры `x86_64` и `arm64` и подпись ad hoc.
  - DEB и TAR.GZ побайтно совпали с результатом [сборки Linux x64](https://github.com/pese-git/codelab-app/actions/runs/50685363676/job/156400229913). В `control` пакета `codelab-app_0.1.0_amd64.deb` проверено поле `Maintainer: OpenIdeaLab <support@openidealab.com>`. Предупреждения о подстановке заглушки не было.

  - **После подключения аттестаций.** [Прогон 50679456677](https://github.com/pese-git/codelab-app/actions/runs/50679456677) от 2026-12-21 (Asia/Singapore), `workflow_dispatch` на `develop` (`352f8975`, версия `0.1.0`). Обе попытки успешны. В каждой попытке успешно завершились 13 из 16 заданий, пропущены `sign-windows`, `attest` и `publish`. Список выпусков до и после запуска пуст, черновик не создан.
  - Скачанный `SHA256SUMS` совпал с журналами `checksums` обеих попыток. Локально подтверждены все 13 сумм. Проверены четыре ZIP Windows и архитектуры 18 EXE и DLL, бинарники Linux x64 и arm64, пакеты DEB и TAR.GZ x64, CLI и агент macOS arm64. Два диагностических MSIX остались вне комплекта.
  - Образ `CodeLab-0.1.0-macos-universal.dmg` прошёл `hdiutil verify`. При подключении только для чтения подтверждены версия приложения `0.1.0`, архитектуры `x86_64` и `arm64`, подпись ad hoc и ссылка на `/Applications`.

  - **После изменения режима подписи.** [Прогон 50665664127](https://github.com/pese-git/codelab-app/actions/runs/50665664127) от 2026-12-21 (Asia/Singapore) на `develop` (`7ecb3a84`, версия `0.1.0`). Успешны 13 заданий, пропущены `sign-windows` и `publish`. Выпуск не создан. В `workflow_dispatch` обе платформы используют `dry-run` независимо от переменных репозитория. Проверка с намеренно ошибочной настройкой на GitHub не проводилась.
  - В `sign-macos` пропущены проверка учётных данных, упаковка для тега `unsigned` и подпись с нотаризацией. Прошли пробная упаковка, очистка и дымовая проверка CLI и агента. Скачанный `CodeLab-0.1.0-macos-universal.dmg` (38 594 908 байт) подключён только для чтения. Проверены ссылка на `/Applications`, версия `0.1.0`, архитектуры `x86_64` и `arm64` основного бинарника и подпись ad hoc. Сравнение с локальной сборкой приведено в 2.10б, состав комплекта — в 2.12.
  - В прогоне 50665664127 задания `attest` ещё не было. Его пропуск подтверждён в прогоне 50679456677.

  **Предыдущая проверка до 2.10б**

  - [Прогон 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) от 2026-12-21 (Asia/Singapore). Запущен `release.yml` через `workflow_dispatch` на `develop` (`1647123f`, версия `0.1.0`). За 15 мин 19 с успешно завершились 13 заданий. `sign-windows` и `publish` пропущены, GitHub Release не создан.
  - Дымовые проверки CLI и агента прошли на всех пяти целях. Сборка Desktop для macOS заняла 10 мин, `sign-macos` — 50 с, `pack-windows` — 15 с, `checksums` — 26 с. Полный состав и проверка сумм записаны в 2.12.
  - **macOS.** Образ `CodeLab-0.1.0-macos-universal.dmg` прошёл `hdiutil verify`. При монтировании только для чтения проверены ссылка на `/Applications` и совпадение приложения с исходной сборкой (89 записей, включая права файлов и символьные ссылки). У приложения и четырёх фреймворков `lipo -archs` показал `x86_64 arm64`. Оба бинарника командной строки — arm64.
  - **Windows и Linux.** Локально проверены четыре ZIP и архитектуры всех 18 EXE и DLL (x64 и arm64). Проверены архитектуры CLI и агента Linux (x64 и arm64), содержимое `.deb` и `.tar.gz` для x64. В пробном режиме использованы заглушки издателя MSIX и поля Maintainer пакета `.deb`.
  - Ранее по просьбе владельца пункт отмечен по [прогону 47795145803](https://github.com/pese-git/codelab-app/actions/runs/47795145803) от 2026-12-07. Тогда в суммы вошли только файлы Linux, а `checksums` предупредил о неполном комплекте.

  **Остаётся проверить вручную** запуск Desktop на macOS и Linux, установку `.deb` и запуск распакованного приложения Windows со встроенным агентом, внешним агентом и терминалом. Проверка содержимого архивов в прогоне 50679456677 не подтверждает запуск приложений.

- Приёмка первого выпуска по тегу (2.14) описана после 3.5. Проверку аттестаций всех файлов на теге проводят в ходе этой приёмки (D8).
- [x] 2.15 (codelab-architect) Сверены `testing.md` §74.2 и `12-7-release-and-distribution.md` с реализацией macOS и `attest`. Устранены расхождения 1–4 из Context. Проверены ветка `master`, формат заголовка `CHANGELOG.md`, пять целей CLI и агента, четыре цели Desktop и идентификатор приложения `com.openidealab.codelab`. Уточнены ZIP для обеих архитектур Windows, диагностический MSIX, исключения `unsigned` только для `0.x` и правила D27.
- [x] 2.16 (docs-writer) Обновлены `docs/ops/ci-and-release.md` и README macOS, Windows и Linux. Факты проверены architecture-reviewer 2026-12-21. В `docs/user/run-from-source.md` и README сторожа изменения не потребовались.
  - Описаны пробный прогон, проверка сумм и аттестаций, настройки окружения владельцем, повторный запуск `verify` и разбор частичного черновика. Примечания D14 сверены с `release.yml`.
  - В README Windows проверены состав ZIP и ручная упаковка, выбор режима подписи, предупреждения, данные и обновление, исключение Inno Setup, диагностическая упаковка MSIX, `Publisher`, `msix_version`, минимум Windows 10 1809 для манифеста и ошибки доверия `0x800B010A` и `0x800B0109`. Для ARM поддерживается Windows 11. Документация выбранного провайдера относится к `add-windows-authenticode-signing`.
- [x] 2.16а (docs-writer; проверка фактов — architecture-reviewer) Выполнено 2026-12-07: раздел написан, проверка фактов architecture-reviewer выполнена, правки внесены (в том числе: подпись впервые проверяется на 2.14, ключ отметки времени `signtool` не зафиксирован, коды `0x800B010A`/`0x800B0109`, смена Subject при ротации). Исходная формулировка: `docs/ops/ci-and-release.md`, раздел «Подпись: настройка учётных данных» (D25). Это runbook для владельца, не код. Без реальных значений, личных данных и путей; пометки «выполняет владелец: нужны личные учётные записи и платёжные данные» и «условия провайдеров проверить на дату настройки». Шаги:
  - **macOS — Developer ID:**
    - участие в Apple Developer Program;
    - CSR из «Связки ключей» (Keychain Access → Certificate Assistant);
    - выпуск сертификата Developer ID Application в портале разработчика и установка;
    - экспорт `.p12` с паролем;
    - `base64` → секрет `MACOS_CERTIFICATE_P12_BASE64`, пароль → `MACOS_CERTIFICATE_PASSWORD`;
    - Team ID → `vars.APPLE_TEAM_ID`;
    - проверка: `security find-identity -v -p codesigning` показывает `Developer ID Application: … (<TEAM_ID>)`.
  - **macOS — ключ API App Store Connect:**
    - Users and Access → Integrations → Team Keys, роль не выше нужной для `notarytool`;
    - `.p8` скачивается один раз и хранится офлайн;
    - `base64` → `APPSTORE_API_KEY_P8_BASE64`, Key ID → `APPSTORE_KEY_ID`, Issuer ID → `APPSTORE_ISSUER_ID`;
    - проверка: `xcrun notarytool history --key <путь к .p8> --key-id <KEY_ID> --issuer <ISSUER_ID>` отвечает без ошибки авторизации.
  - **Windows — сравнение вариантов Q11** (решение перенесено в `add-windows-authenticode-signing`):
    - (а) Azure Trusted Signing (Artifact Signing): учётная запись и профиль сертификата, проверка личности или организации, приложение Entra ID с федеративным удостоверением для репозитория и окружения `release`, роль подписывающего; `vars.` — идентификаторы tenant, client, subscription, endpoint, имя учётной записи и профиля; секретов нет;
    - (б) облачная подпись УЦ (SSL.com eSigner, DigiCert KeyLocker и т. п.): заказ OV/EV, проверка, включение облачной подписи; секреты по документации провайдера;
    - (в) `.pfx` — только если УЦ его выдаёт: `WINDOWS_CERTIFICATE_PFX_BASE64`, `WINDOWS_CERTIFICATE_PASSWORD`;
    - для каждого варианта — какие секреты и переменные завести и какой шаг их использует (будущий `sign-windows`); локальная проверка подписанного файла `signtool verify /pa /v <файл>`;
    - **публикатор MSIX (исторический план, отложено по D20):** как получить точный Subject (DN) выбранного сертификата — портал Trusted Signing (профиль сертификата), `certutil -dump`, `Get-PfxCertificate <файл> | Select-Object Subject` — и записать его без изменений (порядок и пробелы) в `vars.MSIX_PUBLISHER`; проверка после выпуска — `Get-AppxPackageManifest` или `Get-AuthenticodeSignature` установленного пакета; почему недоверенный издатель даёт `0x800B010A`.
  - **Заведение секретов:**
    - в окружение `release` (Settings → Environments → release → Secrets), не в секреты репозитория;
    - переменные — в `vars.`;
    - проверка — пробный прогон не подписывает, тег с обязательной подписью без нужного секрета падает с именем секрета (D21); подпись и нотаризация в CI впервые проверяются на первом подписанном для платформы выпуске (2.14), до него — локальные проверки владельца.
  - **Ротация и отзыв:** что делать при истечении или компрометации; отметка времени сохраняет прежние подписи; при возобновлении поставки MSIX Subject нового сертификата Authenticode сверить с `vars.MSIX_PUBLISHER` до ротации — смена Subject ломает обновление MSIX поверх и требует нового change (Risks design.md).
- [x] 2.17 По просьбе владельца в `AGENTS.md` §22 уточнены merge commit в `master`, отправка аннотированного тега для запуска `release.yml`, одобрение окружения `release`, ручная публикация проверенного черновика и ручной pull request из `release/<version>` в `develop`.

## 3. Фаза 3 — аттестации происхождения (D26)

Задачи 0.1в и 3.1–3.3 перенесены в [`add-site-harbor-deployment`](../add-site-harbor-deployment/proposal.md) (D17). Нумерация сохранена для ссылок.

- [x] 3.4 (CI) Тесты D26 в `release_workflow_test.dart` проверяют права, запуск `attest` только на теге после `checksums`, источник файлов, зависимость `publish` от успеха аттестации и инструкцию D14. В отдельном коммите `36430776` до реализации упали 17 из 106 тестов.
- [x] 3.5 (CI) Аттестации происхождения (D26). Приёмка пройдена на `v0.1.1` 2026-12-21.
  - В `release.yml` джоб `attest` проверяет суммы и передаёт `release/SHA256SUMS` в закреплённый по SHA `actions/attest-build-provenance`. Создание черновика требует успешного `attest`. В примечание добавлена команда проверки происхождения.
  - Повторная проверка 2.13 выполнена. В [прогоне 50679456677](https://github.com/pese-git/codelab-app/actions/runs/50679456677) задания `attest` и `publish` получили `skipped`. Сценарий «Пробный прогон ничего не публикует» подтверждён. Фактические аттестации в таком запуске не создаются.
  - В [задании attest](https://github.com/pese-git/codelab-app/actions/runs/50800353134/job/156782161158) создана [аттестация всех 13 файлов](https://github.com/pese-git/codelab-app/attestations/84586918). Локально `gh attestation verify` прошёл для каждого файла из `SHA256SUMS` с проверкой workflow, тега и коммита. Суммы опубликованных вложений совпали с проверенным комплектом. [Отчёт по §22](release-0.1.1.md).

- [ ] 2.14 (Владелец, отчёт — CI) Приёмка первого выпуска по тегу (D8, D19а, D20, D27). [Выпуск v0.1.1](https://github.com/pese-git/codelab-app/releases/tag/v0.1.1) опубликован. [Отчёт по §22](release-0.1.1.md) отделяет результаты автоматических проверок от оставшейся ручной приёмки.
  - **Выполнено 2026-12-21.** В [прогоне 50800353134](https://github.com/pese-git/codelab-app/actions/runs/50800353134) подтверждены оба режима `unsigned`, упаковка DMG без доступа к ключам Apple и четыре ZIP без Authenticode. Проверены состав выпуска без MSIX, 13 сумм и аттестации (3.5), ожидание одобрения в `release`, создание черновика, отметка Pre-release и предупреждения Gatekeeper и SmartScreen в примечаниях D14. Пройдены дымовые проверки CLI и агента. Пять сценариев отказа из отчёта проверены по коду, без прогона на временном теге `v0.0.0-ci.N`. Для такого прогона нужно отдельное согласие владельца.
  - **Осталось для v0.1.1.** Установить DEB на Linux. На macOS, Windows и Linux проверить запуск приложения и CLI из опубликованных пакетов, работу со встроенным и внешним агентом, терминал и размещение данных в `%APPDATA%` и `~/.codelab` на соответствующих платформах. Для macOS проверить приложение из DMG и оба бинарника, для Windows распаковать и проверить ZIP обеих архитектур. Записать результаты по платформам в отчёт.
  - **Первый тег с macOS в режиме `signed`.** Проверить окружение `release`, Developer ID, hardened runtime, нотаризацию, тикеты и проверки D22. Архитектор записывает решение по entitlements CLI в D19. К `v0.1.1` этот режим не применялся.

## 4. Завершение

- [ ] 4.1 (codelab-architect) Строгая валидация прошла 2026-12-21. Перед архивацией завершить 0.3 и 2.14 и повторить `openspec validate harden-ci-and-add-release-pipeline --strict` после сверки дельты. Ссылки на прогоны приведены в 1.16, 2.13, 2.14 и 3.5.
