Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — сценарий из дельты `release-pipeline` этого change (шесть ADDED-требований, design.md D1) или решение design.md.

Метки исполнителей:
- `[ci]` — агент `ci-engineer`: `.github/workflows/`, тесты сторожа `codelab_architecture_tests` про workflow;
- `[docs]` — `docs-writer` (README и `doc/` приложений и пакетов, `docs/ops/`) или `codelab-architect` (`docs/architecture/**`, `openspec/**`); исполнитель назван в задаче;
- «Владелец» — действия пользователя: запуск прогонов, ручные проверки на устройстве;
- `[protocol]`, `[agent]`, `[client]`, `[desktop]`, `[site]` — задач нет: код продуктов, `scripts/build_bin.dart`, `msix_config` и сайт не меняются (design.md, D14).

Что проверяется только на хосте GitHub (3.1, 4.3, 8.4–8.6), — ссылка на прогон Actions в отчёте исполнителя. Утверждать «прошло» без прогона нельзя (`AGENTS.md` §21). Запуск `gh workflow run` — только по просьбе пользователя.

**Редакция 2026-12-20.** Отмеченные задачи 1–3 и 5.1–5.6 фиксируют результаты фазы A до изменения политики Windows. Прежнее включение MSIX в перечень и инструкции перехода Q6 сохраняются здесь как история. Обновления по D5–D7 и D11–D12 перечислены отдельно в 4 и 5.7–5.8.

Фазы:
- **Фаза A** — 1.x, 2.x, 3.x, 5.x. Не зависит от задачи 2.10 `add-windows-authenticode-signing`, вливается в `develop` одним pull request из `feature/add-windows-arm64-release`.
- **Фаза B** — 4.1–4.3 вместе с общим выбором режима и упаковкой в `harden-…`. Для 4.4–4.5 дополнительно нужны 0.3 и решение по Q11 в `add-windows-authenticode-signing`.
- **Приёмка arm64** — 8.x, три этапа (design.md, D10):
  - этап 1 (8.1–8.3) — в том же pull request, что фаза A, или отдельным;
  - этап 2 (8.4, 8.5) — после merge этапа 1;
  - этап 3 (8.6–8.8) — отдельный pull request в `develop`.

  Change архивируется после этапа 3.

## 0. Условия старта

- [x] 0.1 `[docs]` (codelab-architect) Ответы пользователя на Q2–Q10 внесены в design.md 2026-12-08 («Open Questions», строки «Qn, решение»). Q9 расширил объём: D10, D15, дельта `testing-quality`, группа задач 8. Q6 и Q7 вошли в дельту `release-pipeline` («Примечание выпуска об архитектурах Windows») и в задачи 2.7, 5.4, 5.5, 6.1. Открытым остаётся только Q4 (отложен, D9).
- [ ] 0.2 `[docs]` (codelab-architect) Перед архивацией: `harden-ci-and-add-release-pipeline` архивирован раньше этого change, capability `release-pipeline` есть в `openspec/specs/` (D1). Требование этого change ADDED, поэтому при архивации текст не пересобирается. Нужно проверить, что «Артефакты выпуска» и «Подпись и нотаризация артефактов» в главной спеке ему не противоречат: перечень целей CLI, имена `windows-x64`, перечень полноты.
- [ ] 0.4 `[docs]` (codelab-architect) Перед архивацией, после `add-linux-e2e-ci` и `harden-…` (D15): в дельту `testing-quality` этого change добавить MODIFIED «Непрерывная интеграция». Текст берётся из главной спеки на момент архивации. Меняются только перечень workflow приёмки (добавить `app-e2e-windows-arm64.yml`) и сценарий «Приёмка app только в своих workflow»; проверить, что остальные нормы не потеряны.
- [ ] 0.3 `[ci]` Перед 4.4–4.5: после решения по Q11 начата или влита задача 2.10 `add-windows-authenticode-signing`. Проверки arm64 и реализацию подписи согласовать в рамках одного общего джоба `sign-windows`.

## 1. Сторож — красные тесты (`[ci]`, D11)

- [x] 1.1 `[ci]` Тест — `release_workflow_test.dart`, сценарии «Неполный выпуск без arm64» и «Промежуточный артефакт arm64 в выпуске». На временном образце `checksums` без любого из имён `codelab-app-$VERSION-windows-arm64.msix`, `codelab-app-$VERSION-windows-arm64.zip`, `codelab-cli-$VERSION-windows-arm64.zip` в перечне полноты — нарушение, сообщение называет имя. Скачивание `build-cli-windows-arm64` или `build-desktop-windows-arm64` в `checksums` — нарушение «промежуточный артефакт». Тест «настоящий release.yml / свойства безопасности выпуска» красный. Правка — `expectedReleaseNameParts` и `intermediateArtifacts` (D11.1).
- [x] 1.2 `[ci]` Тест — сценарий «msix:create без явной архитектуры» для `releaseMsixViolations` и `releaseMsixDryRunViolations`. Нарушения:
  - вызов без `--architecture`;
  - `--architecture` с литералом вместо переменной шага из `matrix.arch`.

  Допустимо `--output-name "codelab-app-$VERSION-$TARGET"` с `env: TARGET: ${{ matrix.target }}` и прежний литерал `…-windows-x64` (D6, D11.2). Существующие случаи группы «MSIX в build-desktop» дополняются флагом и остаются зелёными. Настоящий `release.yml` красный.
- [x] 1.3 `[ci]` Тест — сценарии «Цель arm64 удалена из матрицы» и «Проверка архитектуры удалена», новое правило «Windows arm64 в сборке (D3, D4, D8)» для `build-desktop` и `build-cli`. Нарушения по очереди на временных образцах, сообщение называет джоб и недостающее:
  - нет `target: windows-arm64`;
  - `os` не `windows-11-arm`;
  - нет `processor-architecture: ARM64` (у `build-desktop` ещё `arch: arm64`);
  - у `windows-x64` не `AMD64`;
  - `PROCESSOR_ARCHITECTURE` джоба не из `matrix.processor-architecture`;
  - нет шага Windows с `AA64` и `8664`;
  - литерал `build/windows/x64` в шаге `build-desktop`.

  Если `workflow_lines.dart` не разбирает `strategy.matrix.include`, помощник расширяется здесь же, а существующие тесты, использующие помощник, остаются зелёными. Настоящий `release.yml` красный.

## 2. Реализация `release.yml`, фаза A (`[ci]`)

- [x] 2.1 `[ci]` `build-cli` (D3, D8; сценарий «Нативная сборка CLI и агента arm64»):
  - цель `windows-arm64` на `windows-11-arm`;
  - `processor-architecture` у обеих целей Windows;
  - `env: PROCESSOR_ARCHITECTURE` на уровне джоба;
  - комментарий по §15: почему CLI тоже нужна переменная — `build_bin.dart` компилирует Dart из Flutter SDK, а не из `setup-dart` (D8).
- [x] 2.2 `[ci]` Шаг `pwsh` «Архитектура codelab.exe и codelab-agent.exe» в `build-cli` до дымовой проверки (D4, D8; сценарий «Тихая x64-сборка на ARM-раннере»): `<файл>: Machine: 0x<hex>` в журнал, сверка с целью, `::error::` и выход `1`. Обязательная проверка предположения D8: если на `windows-11-arm` вышел не `0xAA64`, задача не закрывается. Причина и решение записываются в D8, способ выбора Dart правится, и 2.1–2.2 повторяются.
  Выполнено 2026-12-08: прогон [48007614983](https://github.com/pese-git/codelab-app/actions/runs/48007614983) на `develop` — `codelab.exe` и `codelab-agent.exe` на `windows-11-arm`: `Machine: 0xAA64`; предположение D8 подтверждено.
- [x] 2.3 `[ci]` `build-desktop` (D2, D3; сценарий «Нативная сборка app arm64»):
  - цель `windows-arm64` на `windows-11-arm`;
  - поля `arch` и `processor-architecture` у обеих целей Windows;
  - `env: PROCESSOR_ARCHITECTURE` на уровне джоба;
  - пути `build/windows/$ARCH/runner/Release` через `env:` шагов;
  - `upload-artifact` — `build-desktop-${{ matrix.target }}`;
  - комментарии со ссылками на D2–D4 и прогоны пробы.
- [x] 2.4 `[ci]` Шаг `pwsh` «Архитектура каталога Release» в `build-desktop` (D4): `Machine` у каждого `.exe` и `.dll`, в том числе `flutter_windows.dll` и библиотеки `pty2`; сверка с `ARCH`; `::error::` с файлом и значениями. Тест 1.3 зелёный.
- [x] 2.5 `[ci]` Временная упаковка MSIX в `build-desktop` (D6; сценарий «Архитектура пакета MSIX»):
  - `--architecture "$ARCH"`;
  - `--output-name "codelab-app-$VERSION-$TARGET"`;
  - артефакт `build-desktop-${{ matrix.target }}-msix`;
  - шаг сверки `ProcessorArchitecture` в `AppxManifest.xml` с `ARCH`.

  Тест 1.2 зелёный.
- [x] 2.6 `[ci]` `checksums`: три arm64-имени в перечне полноты; комментарий TODO(2.10) о скачивании итоговых файлов `sign-windows` дополнен arm64 (D5). Тест 1.1 зелёный.
- [x] 2.7 `[ci]` Абзац «Форматы для Windows» в шаге `publish` «Описание выпуска» (D5; сценарий «Примечание называет архитектуры Windows»): `windows-x64` — Intel/AMD, `windows-arm64` — ПК на ARM с Windows 11 (Q7), для app и CLI. Сценарий «Переход с x64-пакета»: сначала удалить x64-`.msix`, затем установить arm64-`.msix`, поверх не ставить (Q6). Если сторож проверяет текст абзаца, тест идёт первым и красный. Иначе — проверка ревью с записью в отчёт.
- [x] 2.8 `[ci]` Диагностика D9 в `build-cli` и `build-desktop` для целей Windows: `dart --version` и `fvm dart --version` до сборки. Подавлений предупреждений нет.
- [x] 2.9 `[ci]` Удалить `.github/workflows/windows-arm64-probe.yml` (D13). `workflow_hygiene_test.dart`, `ci_scope_test.dart` и `release_workflow_test.dart` зелёные.
- [x] 2.10 `[ci]` Локальные проверки §21:
  - `fvm dart format --set-exit-if-changed` изменённых файлов сторожа;
  - `fvm dart analyze` в `packages/dart/codelab_architecture_tests`;
  - `fvm dart test` этого пакета;
  - `fvm dart run melos run guard`;
  - `openspec validate add-windows-arm64-release --strict`.

  Проверено 2026-12-20 на `5f9c5376`. Форматирование не изменило ни один из четырёх файлов в `test/` сторожа (`release_workflow_test.dart`, `ci_scope_test.dart`, `support/release_workflow.dart`, `support/workflow_lines.dart`). Анализ без замечаний. В каждом из двух прогонов (`dart test` пакета и `guard`) прошли 769 тестов, 3 пропущены. Строгая проверка OpenSpec прошла.

  В описании pull request — перечень и пометка, что полный `check` не запускался.

## 3. Пробный прогон до merge (Владелец, отчёт — `[ci]`)

- [x] 3.1 По просьбе пользователя: `gh workflow run release --ref feature/add-windows-arm64-release`. `release.yml` уже есть в `develop`, поэтому `workflow_dispatch` с ветки доступен. Отчёт:
  - ссылка на прогон, итоги всех джобов; `publish` — `skipped`;
  - `build-cli (windows-arm64)`: `Machine: 0xAA64` у `codelab.exe` и `codelab-agent.exe`, дымовые `--version` и `initialize` зелёные, артефакт `build-cli-windows-arm64`. Это проверка предположения D8;
  - `build-desktop (windows-arm64)`: `Machine: 0xAA64` у всех `.exe`/`.dll`, `ProcessorArchitecture="arm64"`, артефакты `build-desktop-windows-arm64` и `build-desktop-windows-arm64-msix`;
  - цели `windows-x64` обоих джобов: `Machine: 0x8664`, `ProcessorArchitecture="x64"`, тот же состав каталога `Release` и те же дымовые проверки, что в прогоне 47795145803 (D3: `AMD64` без эффекта);
  - `checksums`: `::warning::` о неполном перечне называет и arm64-имена — до 2.10 ожидаемо;
  - длительности `prepare` и всего джоба по каждой цели Windows; если запас до `timeout-minutes` меньше 15 минут — поднять лимит (D3) и повторить;
  - число строк `Can't load Kernel binary` по джобам и вывод `dart --version` / `fvm dart --version` (D9).

  Сценарий «Тихая x64-сборка на ARM-раннере» на хосте не воспроизводится: его закрывают тест 1.3 и ревью шагов 2.2 и 2.4.

## 4. Фаза B — упаковка и подпись arm64 (D5–D7, D11)

- [x] 4.1 `[ci]` Красные тесты `release_workflow_test.dart` для обеих архитектур. Проверить выбор режима на `v0.1.1` (пустое значение, `signed`, `unsigned`, опечатка), `v1.0.0-rc.1`, `v1.0.0` и следующей основной версии. Отклонять пропажу любого из четырёх ZIP, MSIX в списке выпуска, суммах или аттестациях, отсутствие предупреждения о неподписанных файлах, выбор разных режимов для архитектур и приём архивов из неверного джоба. Для `workflow_dispatch` сохранить проверки D6 и запретить доступ к подписи.
  - Красные тесты зафиксированы в `03dcbcb0`. Локально прошли 16 проверок CLI выбора режима и 75 тестов `release_workflow_test.dart`. Сторож отклоняет MSIX и промежуточные файлы в `checksums`, `publish` и тестовом образце будущего `attest`.
- [ ] 4.2 `[ci]` Согласовать со сторожем и общей реализацией `harden-…` единственный выбор режима. Расширить `pack-windows` на arm64, сохранить PE-проверки, ограничить MSIX диагностикой D6, обновить перечень, суммы, аттестации и примечание (Windows 11, имена ZIP, предупреждение при `unsigned`, без перехода Q6). Не допускать публикации при недоступной обязательной подписи. Тесты 4.1 зелёные.
  - Реализованы единый режим, упаковка обеих архитектур, ограничения MSIX, проверка источника и состава в `checksums` и примечание в `publish`. На тестовых данных локально проверены содержимое четырёх ZIP (PowerShell) и 10 контрольных сумм (Bash). Аттестации остаются в 3.5 `harden-ci-and-add-release-pipeline`. Режим `signed` заблокирован до выбора провайдера и реализации подписи. Результаты пробного прогона приведены в 4.3.
- [x] 4.3 Владелец, отчёт — `[ci]`. По явной просьбе выполнить пробный `workflow_dispatch` после 4.2. Сохранить ссылку, проверить четыре ZIP из `pack-windows`, отсутствие предупреждений о недостающих Windows-файлах, пропуск подписи и публикации. Два диагностических MSIX имеют соответствующие `ProcessorArchitecture` и одинаковые `Name`, `Publisher`, `Version`, в `SHA256SUMS` их нет.
  - Выполнено 2026-12-20. Пробный [прогон 50606063664](https://github.com/pese-git/codelab-app/actions/runs/50606063664) на `develop` (`92f15fcb`, версия `0.1.0`) завершился успешно. Джобы `sign-windows` и `publish` пропущены. Предупреждение о недостающих файлах касалось только macOS.
  - Локально сверены все 10 сумм из `SHA256SUMS`. Четыре ZIP Desktop и CLI из `pack-windows` совпали с копиями в `release-files`. Во всех 18 файлах EXE и DLL поле PE `Machine` соответствует цели (`0x8664` для x64, `0xAA64` для arm64).
  - У диагностических MSIX значения `ProcessorArchitecture` равны `x64` и `arm64`. В обоих манифестах совпадают `Name` (`com.openidealab.codelab`), `Publisher` (`CN=CodeLab Dry Run`) и `Version` (`0.1.0.1`). В `release-files` и `SHA256SUMS` пакетов MSIX нет.
- [ ] 4.4 `[ci]` После 0.3 красные тесты для сценариев «Подпись arm64 проверена» и «Подмена результата подписи исключена». Отклонять отсутствие входов arm64, упаковку до проверки подписи, продолжение после ошибки подписи или отмены и попытку заменить результат на `unsigned`.
- [ ] 4.5 `[ci]` В общем `sign-windows` реализовать D7 для arm64 тем же сертификатом, что и x64. Проверить обе архитектуры до упаковки, тесты 4.4 зелёные. Владелец проверяет подписи и отметки RFC 3161 из обоих ZIP arm64 при первом подписанном выпуске по тегу (приёмка `add-windows-authenticode-signing`). Пробный запуск не подтверждает подпись.

## 5. Документы (`[docs]`, D12)

- [x] 5.1 `[docs]` (codelab-architect) `12-7-release-and-distribution.md`, после фазы A:
  - §12.7.2 — app, `codelab` и `codelab-agent` нативно под `windows-x64` и `windows-arm64` вместо «Windows на ARM64 получает `windows-x64` (эмуляция)»;
  - таблица целей CLI с `windows-arm64` (`windows-11-arm`, Authenticode) и причиной `PROCESSOR_ARCHITECTURE=ARM64`;
  - раскладка `releases/<version>/` — «6 целей», файлы app Windows обеих архитектур;
  - §12.7.5, шаг 1 — `install.ps1` определяет архитектуру ОС, а не своего процесса;
  - ссылка на change.
- [x] 5.2 `[docs]` (codelab-architect) `12-6-cli-desktop-extras.md` §12.6.4, шаг 4: `windows-arm64` в списке `target`; примечание о x64-CLI на ARM-ПК (D8, Q10).
- [x] 5.3 `[docs]` (codelab-architect) `docs/architecture/testing.md` §74.2: пять целей `build-cli`, цель `windows-arm64` в `build-desktop`, проверка архитектуры D4, правило сторожа D11.3.
- [x] 5.4 `[docs]` (docs-writer) `docs/ops/ci-and-release.md`:
  - строки `build-cli` и `build-desktop`;
  - образы раннеров с `windows-11-arm` и оговоркой о метке без версии образа (D3, Risks);
  - имена промежуточных артефактов `build-cli-windows-arm64`, `build-desktop-windows-<arch>[-msix]`;
  - таблица файлов выпуска;
  - разбор сбоя «проверка `Machine`/`ProcessorArchitecture`»;
  - поддерживается только Windows 11 на ARM (Q7);
  - переход x64-`.msix` → arm64-`.msix`: удалить x64-пакет, затем установить arm64; поверх не ставить (Q6). Предупреждение о данных app — по итогам 6.1;
  - строка `app-e2e-windows-arm64.yml` в таблице workflow и команда `gh workflow run app-e2e-windows-arm64 --ref <ветка>` — в редакции этапа 1, конечная — в 8.7.

  Проверка фактов — architecture-reviewer.
- [x] 5.5 `[docs]` (docs-writer) `apps/codelab_desktop/windows/README.md`:
  - «Сборка в CI» и «Сборка MSIX в CI» для двух архитектур;
  - локальная упаковка на ARM-хосте: `msix:create --architecture arm64`, иначе пакет ищет каталог `x64` (факт 4);
  - какой файл выпуска выбрать по процессору;
  - только Windows 11 на ARM (Q7);
  - переход x64 → arm64: удалить x64-пакет, затем установить arm64; поверх не ставить (Q6).
- [x] 5.6 `[docs]` (docs-writer) `packages/dart/codelab_architecture_tests/README.md` — правило D11.3, `--architecture` у `msix:create` и тест «Windows arm64-приёмка не идёт на pull request в develop» (8.1).
- [x] 5.7 `[docs]` (codelab-architect) Вместе с 4.2 обновить §12.7.2 и §74.2 по D12. Отразить единый режим, перечень из четырёх ZIP и пробную упаковку MSIX.
- [x] 5.8 `[docs]` (docs-writer) Вместе с 4.2 обновить `docs/ops/ci-and-release.md`, `apps/codelab_desktop/windows/README.md` и README сторожа. Убрать инструкции по переходу между MSIX из выпуска, разделить выбор ZIP и диагностику MSIX, описать предупреждения при `unsigned` и проверку сумм и аттестаций.
- Новость сайта и `CHANGELOG.md` в этом change не пишутся: раздел выпуска и новость готовятся в `release/*` (§22, D10 `add-astro-site`). `docs/user/`, `site/`, README и `doc/` `apps/codelab_cli` и `apps/codelab_agent` не меняются: архитектура Windows там не упоминается (D12).

## 6. Первый выпуск с arm64-файлами (Владелец)

- [ ] 6.1 До ручной публикации черновика выпуска (D14 `harden-…`) владелец выполняет чек-лист на своём ARM-ПК с Windows 11 (Q5, решение 2026-12-08). Выпуска с пометкой «не проверено» нет: пока чек-лист не пройден, черновик не публикуется. App:
  - сверить суммы и аттестации обоих ZIP arm64, проверить режим подписи по D7 и предупреждение при `unsigned`, убедиться в отсутствии MSIX в черновике;
  - распаковать `codelab-app-<v>-windows-arm64.zip` и запустить `codelab_desktop.exe`;
  - «О программе» показывает `Windows arm64`;
  - встроенный агент: промпт и ответ;
  - внешний `codelab-agent.exe` arm64 из `codelab-cli-<v>-windows-arm64.zip`;
  - терминал (`pty2`);
  - выбор файла, перетаскивание, открытие ссылки;
  - завершить приложение и проверить удаление распакованной копии.

  CLI:
  - `codelab --version`;
  - REPL с TUI в Windows Terminal и в `cmd` (raw-режим `dart_tui`);
  - `codelab -p` со встроенным агентом;
  - `codelab-agent serve --stdio` с внешним клиентом.

  Отчёт — в описании выпуска или в задаче 2.14 `harden-…`. Найденные дефекты — отдельные changes, не обход в workflow.

## 8. Приёмка app на arm64 (`[ci]`, D10, D15; решение Q9)

Этап 1 — pull request в `develop`; прогона на хосте до merge нет.

- [x] 8.1 `[ci]` Тест — `ci_scope_test.dart`, новый тест «Windows arm64-приёмка не идёт на pull request в develop» по образцу «Linux-приёмка не идёт на pull request в develop» (testing-quality «Приёмка приложения на Windows arm64 в CI», сценарий «Pull request в develop не запускает arm64-приёмку»). Проверяется:
  - `app-e2e-windows-arm64.yml` существует;
  - в `on:` есть `workflow_dispatch`, нет `push` и `schedule`, `pull_request` — только `branches: [master]`;
  - все `runs-on` — `windows-11-arm`;
  - на уровне джоба `PROCESSOR_ARCHITECTURE: ARM64`;
  - в строках-не-комментариях есть `tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows` и шаг с `AA64` (сценарий «Приёмка идёт arm64-сборкой»);
  - `permissions:` с `contents: read`, нет `${{ secrets.`;
  - `prepare` с `link-sdk: 'true'` — это уже проверяет правило D7 `harden-…`.

  До этапа 3 тест допускает форму без `pull_request` (переходное состояние D10). Красный: файла нет.
- [x] 8.2 `[ci]` Тест — в «Приёмка app только в своих workflow» (`ci_scope_test.dart`) к исключениям добавляется `app-e2e-windows-arm64.yml` (сценарий «arm64-приёмка в своём workflow»). Негативный случай — та же строка `test:e2e:app:windows` в `ci.yml` — по-прежнему нарушение. Тест красный, пока 8.3 не добавил workflow с признаками приёмки, — либо, если первым идёт 8.3, сначала красный 8.2.
- [x] 8.3 `[ci]` Реализация `.github/workflows/app-e2e-windows-arm64.yml` по D10 — копия `app-e2e-windows.yml` со своими отличиями:
  - только `workflow_dispatch`;
  - `runs-on: windows-11-arm`, `env: PROCESSOR_ARCHITECTURE: ARM64` на уровне джоба;
  - concurrency `app-e2e-windows-arm64-${{ github.ref }}-…` с `run_id` (D5 `harden-…`), `timeout-minutes: 120`, `persist-credentials: false`;
  - `prepare` с `link-sdk: 'true'`, шаг смены разрешения экрана;
  - `tool/e2e/ci_run_app_e2e.sh test:e2e:app:windows`;
  - шаг `pwsh` `if: always()` «Архитектура сборки приёмки» — `Machine` у `apps/codelab_desktop/build/windows/arm64/runner/Debug/codelab_desktop.exe` равно `AA64`, иначе `::error::`. Если файла нет по этому пути, шаг печатает найденные `codelab_desktop.exe` под `build/windows/` и падает; путь уточняется по журналу 8.4 и записывается в D10;
  - диагностика D9.

  Код `tool/e2e/run_app_e2e.dart`, `tool/e2e/app_e2e_plan.dart` и `tool/e2e/ci_run_app_e2e.sh` не меняется: путей `build/windows/<arch>` в них нет, каталог сборки выбирает `flutter test -d windows` (прочитано, D10). Тесты 8.1, 8.2, `workflow_hygiene_test.dart` и локальные проверки §21 (как 2.10) зелёные.

Этап 2 — после merge этапа 1; каждый прогон — только по просьбе пользователя.

- [x] 8.4 Владелец, отчёт — `[ci]`. Базовая линия: `gh workflow run app-e2e-windows-arm64 --ref develop`. Отчёт:
  - ссылка на прогон;
  - сводка раннера по файлам;
  - `Machine: 0xAA64` и фактический путь сборки приёмки;
  - режим экрана после смены разрешения;
  - длительность;
  - число строк `Can't load Kernel binary` (D9);
  - `Image:` из «Set up job» (Q3).
- [x] 8.5 `[ci]` Разбор падений базовой линии — следующими ветками `feature/<имя>` от `develop`. Правки `apps/codelab_desktop/lib/` — отдельные changes, а не обход в workflow (без `continue-on-error` и автоповтора). Условие перехода к этапу 3: **три зелёных прогона подряд** по критерию полной приёмки (`ci_run_app_e2e.sh`), ссылки в отчёте.
  Выполнено 2026-12-08: три зелёных прогона подряд на `develop` (24 из 24 файлов, `Machine: 0xAA64`): [48011043442](https://github.com/pese-git/codelab-app/actions/runs/48011043442), [48021134720](https://github.com/pese-git/codelab-app/actions/runs/48021134720), [48021143035](https://github.com/pese-git/codelab-app/actions/runs/48021143035). Образ `windows-11-vs2026-arm64` 20261127.230.1; 5 строк `Can't load Kernel binary` на прогон (D9).

Этап 3 — отдельный pull request в `develop`.

- [x] 8.6 `[ci]` Тест 8.1 делает `pull_request: branches: [master]` обязательным — красный. Реализация: событие в `app-e2e-windows-arm64.yml`, concurrency с `cancel-in-progress` только для `pull_request`, как у `app-e2e-windows.yml`. Тест зелёный.
- [x] 8.7 `[docs]` Конечная редакция документов приёмки:
  - `docs/architecture/testing.md` §74 (codelab-architect);
  - `docs/ops/ci-and-release.md` (docs-writer);
  - `AGENTS.md` §21 — четвёртый workflow приёмки в перечне (codelab-architect, только после одобрения пользователя; дата и формулировка одобрения записываются здесь).
    Одобрение пользователя получено 2026-12-08 («да, приступай к этапу 3» в ответ на вопрос, одобряет ли он добавить `app-e2e-windows-arm64.yml` четвёртым workflow приёмки в перечень `AGENTS.md` §21); правка внесена оркестратором: перечень в абзацах про приёмку выпуска и про отдельные workflow.
- [ ] 8.8 Владелец. Сделать статус `app-e2e-windows-arm64` обязательным в защите `master`, если нужно. Исполнитель rulesets не меняет. Сначала — решение по design.md, «Замеченное расхождение (вне scope)».
  Расхождение в документе устранено 2026-12-08 по решению пользователя: `docs/ops/ci-and-release.md` («Требуемая конфигурация GitHub») теперь явно отделяет требуемое состояние от действующего (ruleset 25658192 требует только `ci`) и включает `app-e2e-windows-arm64` в целевой набор `master`. Сами настройки не менялись; пункт остаётся открытым до задачи 1.19 `harden-…`.

## 7. Завершение

- [ ] 7.1 `[docs]` (codelab-architect) `openspec validate add-windows-arm64-release --strict` зелёный. Перед архивацией — 0.2, 0.4, этап 3 приёмки (8.6–8.7) и ссылки на прогоны 3.1, 4.3, 8.4, 8.5.
