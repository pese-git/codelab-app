Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — требование и сценарий дельты или решение design.md.

**Пути и исполнители.** Меток `[protocol]`, `[agent]`, `[client]`, `[desktop]` в этом change нет. Метка `[site]` — только у публикации сайта (фаза 3). Исполнитель остальных задач указан в тексте:
- **CI** — `.github/workflows/*.yml`, `.github/actions/prepare/action.yml`, `.github/dependabot.yml`, `tool/release/**`, тесты `packages/dart/codelab_architecture_tests/test/{workflow_hygiene,dependabot,release_version,release_workflow,ci_scope}_test.dart` и `test/support/{workflow_lines,workflow_hygiene,dependabot}.dart`. Исполнитель — `ci-engineer` (зона CI в таблице `CLAUDE.md`); джоб `site` и ветка сайта в `tool/ci/ci_scope.dart` остаются у `site-engineer`.
- **desktop-engineer** — параметры релизной сборки MSIX (`apps/codelab_desktop/pubspec.yaml`, `apps/codelab_desktop/windows/README.md`) и шаги сборки, подписи и упаковки app в `release.yml`, если владелец CI-зоны их передаёт: знание `apps/codelab_desktop/{macos,windows,linux}/`.
- **site-engineer** — правило `tool/ci/ci_scope.dart` для `site/src/content/news/**` (ветка сайта, зона по `CLAUDE.md`) и задачи `[site]`, включая `site/Dockerfile`.
- **codelab-architect** — `docs/architecture/**`, `openspec/**`; `AGENTS.md` — только после одобрения пользователя.
- **docs-writer** — `docs/ops/**`, README и `doc/` приложений и пакетов.
- **Владелец** — настройки GitHub (rulesets, окружение `release`, секреты, переменные репозитория), запуск `gh workflow run`, одобрение развёртываний, ручная публикация черновика выпуска.

Что проверяется только на хосте GitHub (1.16, 2.13, 2.14, 3.3, 3.5): результат — ссылка на запуск Actions в отчёте исполнителя. Утверждать «прошло» без запуска нельзя (§21). `workflow_dispatch` доступен только для workflow из `develop`, поэтому прогоны — после merge фазы.

## 0. Условия старта

- [x] 0.1 (codelab-architect) Решения владельца по Q1–Q10 первой редакции внесены в design.md (2026-12-07; D2, D12, D14, D17, D19–D22, D26, D27), дельты и задачи обновлены.
- [x] 0.1а (codelab-architect) Ответы на Q4a (Harbor → D17), Q5a (→ D23), Q12 (→ D24) внесены в design.md (2026-12-07); runbook для владельца — D25 и задача 2.16а.
- [ ] 0.1б (codelab-architect) Ответ на Q11 внесён в design.md с датой: выбран вариант Authenticode, имена секретов и переменных в D21 уточнены. При (а) `id-token: write` у `sign-windows` уже допущен дельтой, сторож 2.6 его разрешает. Без Q11 не начинается реализация `sign-windows`. Выбор режима, ZIP без подписи и диагностика MSIX от Q11 не зависят. Фазу 1 и runbook это не блокирует.
- [x] 0.1г (codelab-architect) Ответ на Q13 — включить `.zip` каталога `Release` — внесён в design.md (D20а, 2026-12-07), дельта и задачи обновлены.
- [ ] 0.1в (codelab-architect) Ответ на Q4b записан в design.md. Задачи репозитория он не блокирует: охват заканчивается push в Harbor; ответ попадает в `docs/ops/` задачей 3.3.
- [x] 0.2 (CI) До задач 1.12–1.13 и любых правок `app-e2e-*.yml`: PR #592 влит в `develop` — `git log origin/develop -- tool/e2e/ci_run_app_e2e.sh` не пуст. Если PR закрыт без merge — остановиться и вернуть вопрос архитектору (D7).
- [ ] 0.3 (codelab-architect) Перед архивацией: `add-linux-e2e-ci` архивирован раньше этого change. MODIFIED «Непрерывная интеграция» собран 2026-12-07 из главной спеки после архивации `align-cross-cutting-specs` (в рабочем дереве на момент подготовки не закоммичена). Изменены только:
  - норма о macOS-хостах и сценарий «macOS-хосты только в приёмке app и в выпуске»;
  - упоминание Linux-приёмки;
  - «единственный обязательный статус из `ci.yml`».

  При архивации сверить с главной спекой после `add-linux-e2e-ci`. Реализацию это не блокирует.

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
- [x] 1.16 (Владелец, отчёт — CI) Выполнено на ветке до merge (прогоны `workflow_dispatch` на `feature/harden-ci-and-add-release-pipeline`, все success: ci https://github.com/pese-git/codelab-app/actions/runs/47707084637, linux …/47707089429, macos …/47707093410, windows …/47707097320). Исходная формулировка: после merge фазы 1: `gh workflow run ci --ref develop` и три `gh workflow run app-e2e-<ос> --ref develop`. Ссылки, зелёные итоги, строки диагностики 1.14.
- [x] 1.17 (codelab-architect) `docs/architecture/testing.md` §74 — гигиена workflow: нормы ссылкой на требование, обоснование D2–D7.
- [x] 1.18 (docs-writer) `packages/dart/codelab_architecture_tests/README.md` — `workflow_hygiene_test.dart`. Новый `docs/ops/ci-and-release.md` — разделы «Workflow», «Требуемая конфигурация GitHub» (D27 и текущее состояние из design.md «Context»), «Pull request Dependabot». Строка в `docs/ops/README.md`.
- [ ] 1.19 (Владелец) Настройки D27 для веток: раздельные rulesets `develop` (`ci`) и `master` (`ci` и три `app-e2e-*`, только merge commit), ruleset тегов `v*`. Можно сразу после фазы 1: от `release.yml` не зависят. Исполнитель их не меняет.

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
  - Windows: `windows-2022`, `build:windows`, каталог `Release` в артефакт. Обновление упаковки по решению 2026-12-20 — задачи 2.8а–2.10;
  - Linux: `ubuntu-22.04`, пакеты из `linux/README.md`, `build:linux:deb` с `vars.DEBFULLNAME`/`DEBEMAIL` (D23: пробный прогон — заглушка и `::warning::`, тег без переменных — `::error::`), `.tar.gz`.
- [x] 2.8а `[ci]` (CI) Красные тесты выбора режима D20 и структуры workflow в стороже. Проверить пустое значение и `signed`, явный `unsigned` на `v0.1.1`, игнорирование с предупреждением на `v1.0.0-rc.1`, `v1.0.0` и `v2.0.0`, ошибку на неизвестном значении. Проверить независимость от GitHub pre-release, отсутствие чтения переменной на `workflow_dispatch`, блокировку `signed` до появления `sign-windows`. Для `pack-windows` исключить секреты, `release`, OIDC и переход после сбоя подписи.
- [x] 2.8б `[ci]` (CI) Реализация D20. В `verify` на теге после сверки версии однократно читать `vars.WINDOWS_SIGNING_MODE`, передать `windows_signing_mode` всем потребителям. Реализовать `pack-windows` для `unsigned` и `dry-run` с упаковкой двух ZIP каждой архитектуры. До реализации 2.10 для Windows при выборе `signed` завершать `verify` ошибкой. Сохранить узел `sign-windows` в графе по D8 с аварийным завершением при неожиданном запуске, проверить это тестом. Тесты 2.8а зелёные.
- [x] 2.9 (desktop-engineer) Диагностическая сборка MSIX в `build-desktop` только для `workflow_dispatch` (D20).
  - После загрузки каталога для ZIP шаг запускает `fvm dart run msix:create` из `apps/codelab_desktop` напрямую. Через `melos exec` обрезалось имя издателя ([прогон 47836322530](https://github.com/pese-git/codelab-app/actions/runs/47836322530)). Параметры `msix_config` для локальной разработки сохранены.
  - В [прогоне 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) для x64 и arm64 переданы `--build-windows false`, `--sign-msix false`, `--architecture` и `--publisher`. В журналах нет вызовов `signtool`. Проверены SHA-256 обоих диагностических артефактов и содержимое MSIX. В обоих отсутствует `AppxSignature.p7x`.
  - В обоих `AppxManifest.xml` совпадают `MinVersion="10.0.17763.0"` (Windows 10 1809), `Name="com.openidealab.codelab"`, `Version="0.1.0.1"` и `Publisher="CN=CodeLab Dry Run"`. Значения `ProcessorArchitecture` соответствуют целям `x64` и `arm64`.
  - `release_workflow_test.dart` проверяет параметры, изоляцию MSIX от ZIP и ограничение шагов пробным режимом. Проверка версии остаётся в 2.1. Границы проверки описаны в документации по 2.16. Установка не проверялась, публикация MSIX требует отдельного решения.
- [ ] 2.10 (CI или desktop-engineer) Реализация `sign-macos` и отдельно `sign-windows` по D19–D22. Часть macOS независима от Q11. Для Windows после Q11 дополнить тесты 2.8а проверками подписи и отказа при ошибках до упаковки, затем реализовать подписывающий джоб и заменить временную защиту 2.8б проверкой доступности подписи.
  - Часть macOS реализована. В [прогоне 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410/job/156307184226) GitHub принял пустое имя окружения для `workflow_dispatch` (D21). В `sign-macos` пропущены проверка учётных данных и подпись Developer ID с нотаризацией. Упаковка DMG из приложения с подписью ad hoc, очистка и дымовая проверка CLI и агента прошли.
  - Для Windows остаются выбор провайдера Q11 и реализация `sign-windows`. Проверки с настоящими учётными данными выполняются по 2.14.
  - проверка секретов первым шагом: `push` — ошибка с именами, `workflow_dispatch` — предупреждение и неподписанный режим;
  - временная связка ключей, подпись по порядку, `notarytool`, `stapler`, `hdiutil`;
  - нотаризация через ключ API App Store Connect (D24);
  - Windows только для `signed` на теге. Подписать `codelab_desktop.exe`, DLL плагинов (кроме `flutter_windows.dll`), `codelab.exe`, `codelab-agent.exe`. Проверить `signtool verify /pa /v` и наличие отметки времени RFC 3161 (способ записать в D22). После проверки собрать ZIP приложения и CLI по D20. При сбое любой цели запретить выпуск;
  - проверки D22, очистка `if: always()`.

  Первую проверку подписи Windows в CI записать при первом теге с `signed`. Для macOS подпись и нотаризация проверяются на первом теге (2.14).

  В D21 зафиксировано условное выражение для `environment`. Тесты 2.6 зелёные.
- [x] 2.11 (CI) Тест — сценарий «Тело выпуска из CHANGELOG» и случай «нет раздела для `--notes`». Красный → реализация `--notes` в `release_check.dart`. Зелёный. Реализация `--notes` вошла в 2а (PR #598), поэтому тест характеризационный: зелёный сразу, поведение при отсутствии раздела проверяют его негативные случаи.
- [x] 2.11а `[ci]` (CI) Красные тесты D13–D14. Выбранная ветка Windows пропущена или обе запущены, ошибка или отмена выбранной ветки, пропуск обязательных зависимостей, потерянный ZIP, диагностический MSIX или промежуточный файл в комплекте, нет предупреждения о неподписанных исполняемых файлах. Проверить успешную сборку обоих комплектов и отсутствие MSIX в суммах, аттестациях и публикации.
  - Красные тесты зафиксированы в `03dcbcb0`. Локально прошли 75 тестов `release_workflow_test.dart`, включая дополнительные проверки запрета MSIX и промежуточных файлов в `checksums`, `publish` и образце будущего `attest`. Реализация аттестаций остаётся в 3.5.
- [x] 2.12 (CI) Реализация (D13, D14; D8 — промежуточное состояние фазы 2):
  - На тестовых данных локально выполнены шаги из workflow. PowerShell собрал четыре ZIP с ожидаемым содержимым и отклонил 7 ошибочных вариантов. В Bash сошлись 10 сумм, 14 ошибочных вариантов отклонены. Примечание проверено для `unsigned` и `signed`. Режим `signed` заблокирован по 2.8б до решения Q11 и реализации 2.10. До подключения `attest` в 3.5 публикацию по тегу блокирует последний шаг `checksums` после загрузки `release-files`.
  - 2026-12-21 локально проверен `macos.sh dry-run` на входных артефактах [прогона 50606063664](https://github.com/pese-git/codelab-app/actions/runs/50606063664). Образ прошёл `hdiutil verify`. Совпали содержимое приложения, права файлов и ссылки (89 записей), подтверждены обе архитектуры приложения и четырёх фреймворков. Прошли `codelab --version`, `smoke_agent.dart` и 81 тест workflow. В локальной проверке шага `checksums` совпали все 13 сумм, отклонены шесть неверных наборов файлов.
  - В [прогоне 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) `checksums` сформировал `release-files` без предупреждений о недостающих файлах. Все 13 сумм совпали в CI и при независимой локальной сверке. Каждый файл совпал с исходным артефактом своего задания. В комплекте шесть файлов Linux, четыре ZIP Windows и три файла macOS, а также отдельный `SHA256SUMS`. Диагностические MSIX в комплект и суммы не попали.
  - [x] `publish` (D14): окружение `release`, `--draft`, `--prerelease` для `<1.0.0` и суффикса, ошибка при существующем выпуске, сверка тега с `github.sha` и `sha256sum -c`, напоминание об обратном merge, условие `push`; `checksums` (D13) — Linux-файлы, проверка полноты по перечню D12 (сценарий «Неполный выпуск по тегу»: для `push` — `::error::`, для `workflow_dispatch` — `::warning::`), правило сторожа на перечень. Тесты 2.6, 1.2, 1.4 зелёные;
  - [x] `checksums` проверяет успешность обязательных зависимостей и ровно одной выбранной ветки Windows, загружает оба ZIP каждой архитектуры только из неё. Включить `.dmg` и бинарники CLI `macos-arm64`. Промежуточные файлы и `.msix` исключить по D13. В `publish` вывести режим и предупреждение для `unsigned` по D14. Тесты 2.11а зелёные.

- [x] 2.13 (Владелец, отчёт — CI) Пробный прогон без секретов выпуска и публикации (D8, D13, D21).
  - [Прогон 50654265410](https://github.com/pese-git/codelab-app/actions/runs/50654265410) от 2026-12-21 (Asia/Singapore). Запущен `release.yml` через `workflow_dispatch` на `develop` (`1647123f`, версия `0.1.0`). За 15 мин 19 с успешно завершились 13 заданий. `sign-windows` и `publish` пропущены, GitHub Release не создан.
  - Дымовые проверки CLI и агента прошли на всех пяти целях. Сборка Desktop для macOS заняла 10 мин, `sign-macos` — 50 с, `pack-windows` — 15 с, `checksums` — 26 с. Полный состав и проверка сумм записаны в 2.12.
  - **macOS.** Образ `CodeLab-0.1.0-macos-universal.dmg` прошёл `hdiutil verify`. При монтировании только для чтения проверены ссылка на `/Applications` и совпадение приложения с исходной сборкой (89 записей, включая права файлов и символьные ссылки). У приложения и четырёх фреймворков `lipo -archs` показал `x86_64 arm64`. Оба бинарника командной строки — arm64.
  - **Windows и Linux.** Локально проверены четыре ZIP и архитектуры всех 18 EXE и DLL (x64 и arm64). Проверены архитектуры CLI и агента Linux (x64 и arm64), содержимое `.deb` и `.tar.gz` для x64. В пробном режиме использованы заглушки издателя MSIX и поля Maintainer пакета `.deb`.
  - Запуск Desktop на macOS и Linux, установка `.deb` и запуск распакованного приложения Windows со встроенным агентом, внешним агентом и терминалом вручную не проверялись.
  - Ранее по просьбе владельца пункт отмечен по [прогону 47795145803](https://github.com/pese-git/codelab-app/actions/runs/47795145803) от 2026-12-07. Тогда в суммы вошли только файлы Linux, а `checksums` предупредил о неполном комплекте.
- 2.14 (первый выпуск по тегу) перенесена в конец фазы 3, после 3.5 (D8: решение владельца 2026-12-07).
- [ ] 2.15 (codelab-architect) `testing.md` §74.2 «Выпуск» — абзац о `release.yml` и `tool/release/` внесён в фазе 2б; дополняется после 2.10 и 3.5 (подпись, `attest`). `12-7-release-and-distribution.md`:
  - Обновлены §74.2, §12.7.2, §12.7.8 и REL-4 в части Windows. Описаны режимы упаковки и проверки macOS и блокировка публикации до 3.5. Остаются сверка остальных расхождений, подпись Windows и аттестации.
  - §12.7.8 и REL-4 — до первого тега описать исключение D20 для Windows `0.x`, обязательность подписи при major ≥ 1, независимость от флага pre-release;
  - расхождения 1–4 design.md «Context»;
  - §12.7.2 — поставка приложения и CLI в ZIP. MSIX отложен до отдельного решения.
- [ ] 2.16 (docs-writer) **Частично выполнено 2026-12-07** для промежуточного workflow. Обновить раздел «Порядок выпуска и разбор сбоев» и runbook `docs/ops/ci-and-release.md` по D20–D22, примечания выпуска D14 и README платформ. Сверка фактов — architecture-reviewer.
  - Обновлены инструкции для ZIP, выбора режима и диагностической сборки MSIX, руководство по выпуску и README macOS для `sign-macos` и пробной сборки DMG. Порядок работы с провайдером подписи и фактические проверки D22 зависят от Q11 и 2.10.
  - процесс выпуска;
  - пробный прогон;
  - секреты окружения `release` — только имена и кто создаёт;
  - перезапуск `verify`, удаление частичного черновика.

  `apps/codelab_desktop/{macos,windows,linux}/README.md` — сборка и подпись в CI, имена артефактов. В Windows README:
  - режимы подписи, выбор `WINDOWS_SIGNING_MODE`, граница major 1 и отсутствие автоматического перехода к выпуску без подписи;
  - отложенная публикация MSIX, параметры диагностической упаковки и `Publisher` для пробного прогона;
  - правило `msix_version` (`N` = номер сборки);
  - минимум Windows 10 1809; ошибка при недоверенном издателе — исправить `apps/codelab_desktop/windows/README.md:115`: вместо одного `0x800B010A` — «обычно `0x800B010A` или `0x800B0109`» (D20; как в runbook 2.16а);
  - Inno Setup в выпуск не входит;
  - ZIP как единственный формат распространения Windows, проверка целостности и происхождения, предупреждение для неподписанных приложений, данные и обновление. Ручная команда `Compress-Archive` в README согласуется с релизным архивом;
  - обновить примечание выпуска и при необходимости `docs/user/run-from-source.md`, а также README сторожа.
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
  - **Windows — сравнение вариантов Q11 с рекомендацией design.md:**
    - (а) Azure Trusted Signing (Artifact Signing): учётная запись и профиль сертификата, проверка личности или организации, приложение Entra ID с федеративным удостоверением для репозитория и окружения `release`, роль подписывающего; `vars.` — идентификаторы tenant, client, subscription, endpoint, имя учётной записи и профиля; секретов нет;
    - (б) облачная подпись УЦ (SSL.com eSigner, DigiCert KeyLocker и т. п.): заказ OV/EV, проверка, включение облачной подписи; секреты по документации провайдера;
    - (в) `.pfx` — только если УЦ его выдаёт: `WINDOWS_CERTIFICATE_PFX_BASE64`, `WINDOWS_CERTIFICATE_PASSWORD`;
    - для каждого варианта — какие секреты и переменные завести и какой шаг их использует (`sign-windows`, 2.10); локальная проверка подписанного файла `signtool verify /pa /v <файл>`;
    - **публикатор MSIX (исторический план, отложено по D20):** как получить точный Subject (DN) выбранного сертификата — портал Trusted Signing (профиль сертификата), `certutil -dump`, `Get-PfxCertificate <файл> | Select-Object Subject` — и записать его без изменений (порядок и пробелы) в `vars.MSIX_PUBLISHER`; проверка после выпуска — `Get-AppxPackageManifest` или `Get-AuthenticodeSignature` установленного пакета; почему недоверенный издатель даёт `0x800B010A`.
  - **Заведение секретов:**
    - в окружение `release` (Settings → Environments → release → Secrets), не в секреты репозитория;
    - переменные — в `vars.`;
    - проверка — пробный прогон не подписывает, первый тег без секрета падает с именем секрета (D21); подпись и нотаризация в CI впервые проверяются на первом выпуске по тегу (2.14), до него — локальные проверки владельца.
  - **Ротация и отзыв:** что делать при истечении или компрометации; отметка времени сохраняет прежние подписи; при возобновлении поставки MSIX Subject нового сертификата Authenticode сверить с `vars.MSIX_PUBLISHER` до ротации — смена Subject ломает обновление MSIX поверх и требует нового change (Risks design.md).
- [ ] 2.17 (codelab-architect, после одобрения пользователя) `AGENTS.md` §22: тег на merge commit в `master` запускает `release.yml`; одобрение окружения `release`; ручная публикация черновика; обратный merge — ручной pull request.

## 3. Фаза 3 — аттестации и сайт (D26, D17)

- [ ] 3.1 `[site]` (site-engineer) Тест — `release_workflow_test.dart`: сценарии project-site «Только latest не допускается», «Базовый образ закреплён», «Пробный прогон не публикует сайт», «Красный publish не публикует сайт», «Нет учётных данных Harbor», плюс правило «секреты только в названных джобах». Проверяется:
  - `site-deploy` после `publish`, только для `push`, окружение `release`;
  - `vars.SITE_URL`/`SITE_BASE`/`HARBOR_URL`/`HARBOR_PROJECT`/`SITE_IMAGE_NAME`;
  - секреты `HARBOR_ROBOT_*` через `env:`;
  - action входа в реестр закреплён по SHA;
  - `npm ci --ignore-scripts`, `npm run verify`, `docker build`, `docker push` тега версии.

  Красный.
- [ ] 3.2 `[site]` (site-engineer) Реализация (D17):
  - `site/Dockerfile`: базовый образ статического сервера по digest, `USER` не root, копия `site/dist`, конфигурация сервера с учётом `SITE_BASE`;
  - джоб `site-deploy`: проверка секретов и переменных первым шагом, `docker/login-action` по SHA, `docker build`, `docker push` тега `<версия>` (и `latest` только дополнительно, если владелец захочет), digest в Step Summary;
  - опционально `actions/attest-build-provenance` по digest с `push-to-registry`, если Harbor принимает referrers.

  Тест 3.1 и гигиена зелёные. Локально — `docker build site/` и запуск образа с проверкой, что `/` и `<SITE_BASE>` отдают страницы (если Docker есть у исполнителя; иначе — в отчёте).
- [ ] 3.3 `[site]` (Владелец, отчёт — site-engineer)
  - Владелец настраивает: robot-учётная запись Harbor с правом push/pull только в проект сайта, правило неизменяемости тегов версии, секреты `HARBOR_ROBOT_NAME`/`HARBOR_ROBOT_SECRET` в окружении `release`, `vars.HARBOR_URL`/`HARBOR_PROJECT`/`SITE_IMAGE_NAME`/`SITE_URL`/`SITE_BASE`.
  - На следующем выпуске — ссылка на запуск и digest; сценарий «Выпуск публикует образ сайта».
  - docs-writer дополняет `docs/ops/ci-and-release.md` разделом «Образ сайта в Harbor» — и выбранной схемой доставки на хост по Q4b, когда она будет решена.
- [ ] 3.4 (CI) Тест — `release_workflow_test.dart`: сценарий «Права аттестации только у attest», `attest` после `checksums` и до `publish`, только `push`. Красный.
- [ ] 3.5 (CI) Реализация `attest` (`actions/attest-build-provenance` по SHA, D26). На следующем выпуске — сценарий «Аттестация каждого файла» (`gh attestation verify`), ссылка в отчёте.

- [ ] 2.14 (Владелец, отчёт — CI) Первый тег только после фазы 3, при наличии `sign-macos`, `attest` и выбранной ветки Windows (D8). Владелец настраивает окружение `release`, обязательные учётные данные и выбранный режим D20 до постановки тега. Отчёт по §22:
  - ссылки на запуск и черновик выпуска;
  - проверка macOS, полноты `SHA256SUMS`, pre-release по D14 и аттестации каждого файла. Зафиксировать режим Windows. Проверку Authenticode выполнить на первом теге с `signed`;
  - решение по entitlements CLI (D19) записано архитектором;
  - проверить ZIP приложения и CLI каждой архитектуры, убедиться в отсутствии MSIX в черновике, суммах и аттестациях;
  - распаковать приложение и CLI, проверить запуск, встроенный и внешний агент, терминал, `%APPDATA%` и `~/.codelab`. Для `signed` проверить подписи и отметки времени, для `unsigned` — предупреждение в примечаниях.

  Сценарии «Выпуск без секрета подписи», «Лёгкий тег», «Коммит вне master», «Красный ci на коммите тега», «Выпуск уже существует» — на временном теге `v0.0.0-ci.N` только при согласии владельца; иначе — ревью кода с пометкой «не проверено прогоном».

## 4. Завершение

- [ ] 4.1 (codelab-architect) `openspec validate harden-ci-and-add-release-pipeline --strict` зелёный. Перед архивацией — 0.3 и ссылки на прогоны 1.16, 2.13, 2.14, 3.3, 3.5.
