Задачи с кодом идут парами «тест → реализация» (TDD, `packages/dart/codelab_agent_core/AGENTS.md` §2). Красный тест — отдельный коммит до кода; коммит — только по просьбе пользователя. В скобках — сценарий из дельты `release-pipeline` этого change (шесть ADDED-требований, design.md D1) или решение design.md.

Метки исполнителей:
- `[ci]` — агент `ci-engineer`: `.github/workflows/`, тесты сторожа `codelab_architecture_tests` про workflow;
- `[docs]` — `docs-writer` (README и `doc/` приложений и пакетов, `docs/ops/`) или `codelab-architect` (`docs/architecture/**`, `openspec/**`); исполнитель назван в задаче;
- «Владелец» — действия пользователя: запуск прогонов, ручные проверки на устройстве;
- `[protocol]`, `[agent]`, `[client]`, `[desktop]`, `[site]` — задач нет: код продуктов, `scripts/build_bin.dart`, `msix_config` и сайт не меняются (design.md, D14).

Что проверяется только на хосте GitHub (3.1, 4.3), — ссылка на прогон Actions в отчёте исполнителя. Утверждать «прошло» без прогона нельзя (`AGENTS.md` §21). Запуск `gh workflow run` — только по просьбе пользователя.

Фазы:
- **Фаза A** — 1.x, 2.x, 3.x, 5.x. Не зависит от задачи 2.10 `harden-ci-and-add-release-pipeline`, вливается в `develop` одним pull request из `feature/add-windows-arm64-release`.
- **Фаза B** — 4.x. Вместе с задачей 2.10 `harden-…` или после неё.

## 0. Условия старта

- [ ] 0.1 `[docs]` (codelab-architect) Ответы пользователя на Q2–Q10 (design.md, «Open Questions») внесены в design.md с датой. Если они меняют объём, обновлены дельта и задачи. Фаза A может идти до ответов. Без ответа на Q5 не начинается 6.1.
- [ ] 0.2 `[docs]` (codelab-architect) Перед архивацией: `harden-ci-and-add-release-pipeline` архивирован раньше этого change, capability `release-pipeline` есть в `openspec/specs/` (D1). Требование этого change ADDED, поэтому при архивации текст не пересобирается. Нужно проверить, что «Артефакты выпуска» и «Подпись и нотаризация артефактов» в главной спеке ему не противоречат: перечень целей CLI, имена `windows-x64`, перечень полноты.
- [ ] 0.3 `[ci]` Перед фазой B: задача 2.10 `harden-…` (Windows-часть, после Q11) начата или влита. Если `sign-windows` уже реализован, фаза B правит существующий джоб, а не создаёт его.

## 1. Сторож — красные тесты (`[ci]`, D11)

- [ ] 1.1 `[ci]` Тест — `release_workflow_test.dart`, сценарии «Неполный выпуск без arm64» и «Промежуточный артефакт arm64 в выпуске». На временном образце `checksums` без любого из имён `codelab-app-$VERSION-windows-arm64.msix`, `codelab-app-$VERSION-windows-arm64.zip`, `codelab-cli-$VERSION-windows-arm64.zip` в перечне полноты — нарушение, сообщение называет имя. Скачивание `build-cli-windows-arm64` или `build-desktop-windows-arm64` в `checksums` — нарушение «промежуточный артефакт». Тест «настоящий release.yml / свойства безопасности выпуска» красный. Правка — `expectedReleaseNameParts` и `intermediateArtifacts` (D11.1).
- [ ] 1.2 `[ci]` Тест — сценарий «msix:create без явной архитектуры» для `releaseMsixViolations` и `releaseMsixDryRunViolations`. Нарушения:
  - вызов без `--architecture`;
  - `--architecture` с литералом вместо переменной шага из `matrix.arch`.

  Допустимо `--output-name "codelab-app-$VERSION-$TARGET"` с `env: TARGET: ${{ matrix.target }}` и прежний литерал `…-windows-x64` (D6, D11.2). Существующие случаи группы «MSIX в build-desktop» дополняются флагом и остаются зелёными. Настоящий `release.yml` красный.
- [ ] 1.3 `[ci]` Тест — сценарии «Цель arm64 удалена из матрицы» и «Проверка архитектуры удалена», новое правило «Windows arm64 в сборке (D3, D4, D8)» для `build-desktop` и `build-cli`. Нарушения по очереди на временных образцах, сообщение называет джоб и недостающее:
  - нет `target: windows-arm64`;
  - `os` не `windows-11-arm`;
  - нет `processor-architecture: ARM64` (у `build-desktop` ещё `arch: arm64`);
  - у `windows-x64` не `AMD64`;
  - `PROCESSOR_ARCHITECTURE` джоба не из `matrix.processor-architecture`;
  - нет шага Windows с `AA64` и `8664`;
  - литерал `build/windows/x64` в шаге `build-desktop`.

  Если `workflow_lines.dart` не разбирает `strategy.matrix.include`, помощник расширяется здесь же, а существующие тесты, использующие помощник, остаются зелёными. Настоящий `release.yml` красный.

## 2. Реализация `release.yml`, фаза A (`[ci]`)

- [ ] 2.1 `[ci]` `build-cli` (D3, D8; сценарий «Нативная сборка CLI и агента arm64»):
  - цель `windows-arm64` на `windows-11-arm`;
  - `processor-architecture` у обеих целей Windows;
  - `env: PROCESSOR_ARCHITECTURE` на уровне джоба;
  - комментарий по §15: почему CLI тоже нужна переменная — `build_bin.dart` компилирует Dart из Flutter SDK, а не из `setup-dart` (D8).
- [ ] 2.2 `[ci]` Шаг `pwsh` «Архитектура codelab.exe и codelab-agent.exe» в `build-cli` до дымовой проверки (D4, D8; сценарий «Тихая x64-сборка на ARM-раннере»): `<файл>: Machine: 0x<hex>` в журнал, сверка с целью, `::error::` и выход `1`. Обязательная проверка предположения D8: если на `windows-11-arm` вышел не `0xAA64`, задача не закрывается. Причина и решение записываются в D8, способ выбора Dart правится, и 2.1–2.2 повторяются.
- [ ] 2.3 `[ci]` `build-desktop` (D2, D3; сценарий «Нативная сборка app arm64»):
  - цель `windows-arm64` на `windows-11-arm`;
  - поля `arch` и `processor-architecture` у обеих целей Windows;
  - `env: PROCESSOR_ARCHITECTURE` на уровне джоба;
  - пути `build/windows/$ARCH/runner/Release` через `env:` шагов;
  - `upload-artifact` — `build-desktop-${{ matrix.target }}`;
  - комментарии со ссылками на D2–D4 и прогоны пробы.
- [ ] 2.4 `[ci]` Шаг `pwsh` «Архитектура каталога Release» в `build-desktop` (D4): `Machine` у каждого `.exe` и `.dll`, в том числе `flutter_windows.dll` и библиотеки `pty2`; сверка с `ARCH`; `::error::` с файлом и значениями. Тест 1.3 зелёный.
- [ ] 2.5 `[ci]` Временная упаковка MSIX в `build-desktop` (D6; сценарий «Архитектура пакета MSIX»):
  - `--architecture "$ARCH"`;
  - `--output-name "codelab-app-$VERSION-$TARGET"`;
  - артефакт `build-desktop-${{ matrix.target }}-msix`;
  - шаг сверки `ProcessorArchitecture` в `AppxManifest.xml` с `ARCH`.

  Тест 1.2 зелёный.
- [ ] 2.6 `[ci]` `checksums`: три arm64-имени в перечне полноты; комментарий TODO(2.10) о скачивании итоговых файлов `sign-windows` дополнен arm64 (D5). Тест 1.1 зелёный.
- [ ] 2.7 `[ci]` Абзац «Форматы для Windows» в шаге `publish` «Описание выпуска» (D5; сценарий «Примечание называет архитектуры Windows»): `windows-x64` — Intel/AMD, `windows-arm64` — ПК на ARM, для app и CLI. Если сторож проверяет текст абзаца, тест идёт первым и красный. Иначе — проверка ревью с записью в отчёт.
- [ ] 2.8 `[ci]` Диагностика D9 в `build-cli` и `build-desktop` для целей Windows: `dart --version` и `fvm dart --version` до сборки. Подавлений предупреждений нет.
- [ ] 2.9 `[ci]` Удалить `.github/workflows/windows-arm64-probe.yml` (D13). `workflow_hygiene_test.dart`, `ci_scope_test.dart` и `release_workflow_test.dart` зелёные.
- [ ] 2.10 `[ci]` Локальные проверки §21:
  - `fvm dart format --set-exit-if-changed` изменённых файлов сторожа;
  - `fvm dart analyze` в `packages/dart/codelab_architecture_tests`;
  - `fvm dart test` этого пакета;
  - `fvm dart run melos run guard`;
  - `openspec validate add-windows-arm64-release --strict`.

  В описании pull request — перечень и пометка, что полный `check` не запускался.

## 3. Пробный прогон до merge (Владелец, отчёт — `[ci]`)

- [ ] 3.1 По просьбе пользователя: `gh workflow run release --ref feature/add-windows-arm64-release`. `release.yml` уже есть в `develop`, поэтому `workflow_dispatch` с ветки доступен. Отчёт:
  - ссылка на прогон, итоги всех джобов; `publish` — `skipped`;
  - `build-cli (windows-arm64)`: `Machine: 0xAA64` у `codelab.exe` и `codelab-agent.exe`, дымовые `--version` и `initialize` зелёные, артефакт `build-cli-windows-arm64`. Это проверка предположения D8;
  - `build-desktop (windows-arm64)`: `Machine: 0xAA64` у всех `.exe`/`.dll`, `ProcessorArchitecture="arm64"`, артефакты `build-desktop-windows-arm64` и `build-desktop-windows-arm64-msix`;
  - цели `windows-x64` обоих джобов: `Machine: 0x8664`, `ProcessorArchitecture="x64"`, тот же состав каталога `Release` и те же дымовые проверки, что в прогоне 47795145803 (D3: `AMD64` без эффекта);
  - `checksums`: `::warning::` о неполном перечне называет и arm64-имена — до 2.10 ожидаемо;
  - длительности `prepare` и всего джоба по каждой цели Windows; если запас до `timeout-minutes` меньше 15 минут — поднять лимит (D3) и повторить;
  - число строк `Can't load Kernel binary` по джобам и вывод `dart --version` / `fvm dart --version` (D9).

  Сценарий «Тихая x64-сборка на ARM-раннере» на хосте не воспроизводится: его закрывают тест 1.3 и ревью шагов 2.2 и 2.4.

## 4. Фаза B — подпись arm64 (`[ci]`, после 0.3; D7)

- [ ] 4.1 `[ci]` Тест — `release_workflow_test.dart`, правило `sign-windows`. Если джоб есть, он:
  - скачивает `build-cli-windows-arm64` и `build-desktop-windows-arm64` по явным именам;
  - вызывает `msix:create` с `--architecture arm64` и именем `codelab-app-$VERSION-windows-arm64`;
  - собирает `codelab-cli-$VERSION-windows-arm64.zip`.

  `checksums` скачивает итоговый артефакт `sign-windows` с arm64-файлами. Красный на образце без arm64.
- [ ] 4.2 `[ci]` Реализация в `sign-windows` по D7 и D20 `harden-…`: цикл или повтор шагов по двум архитектурам; подпись `codelab_desktop.exe`, DLL плагинов, `codelab.exe`, `codelab-agent.exe`; проверка; zip app и zip CLI; MSIX; подпись `.msix`; сверка `Publisher`. Сценарий «Подпись arm64 проверена». Тест 4.1 зелёный.
- [ ] 4.3 Владелец, отчёт — `[ci]`. Пробный прогон после 4.2 — упаковка arm64 `.msix` на `windows-2022` (D6). Отчёт:
  - `ProcessorArchitecture="arm64"`;
  - три arm64-файла и три x64-файла Windows среди артефактов;
  - нет `::warning::` о недостающих Windows-именах в `checksums`.

  Если упаковка на x64-хосте не проходит — запасной вариант D7 (матрица `sign-windows`). Решение записывается в D7, и 4.1–4.2 повторяются.

## 5. Документы (`[docs]`, D12)

- [ ] 5.1 `[docs]` (codelab-architect) `12-7-release-and-distribution.md`, после фазы A:
  - §12.7.2 — app, `codelab` и `codelab-agent` нативно под `windows-x64` и `windows-arm64` вместо «Windows на ARM64 получает `windows-x64` (эмуляция)»;
  - таблица целей CLI с `windows-arm64` (`windows-11-arm`, Authenticode) и причиной `PROCESSOR_ARCHITECTURE=ARM64`;
  - раскладка `releases/<version>/` — «6 целей», файлы app Windows обеих архитектур;
  - §12.7.5, шаг 1 — `install.ps1` определяет архитектуру ОС, а не своего процесса;
  - ссылка на change.
- [ ] 5.2 `[docs]` (codelab-architect) `12-6-cli-desktop-extras.md` §12.6.4, шаг 4: `windows-arm64` в списке `target`; примечание о x64-CLI на ARM-ПК (D8, Q10).
- [ ] 5.3 `[docs]` (codelab-architect) `docs/architecture/testing.md` §74.2: пять целей `build-cli`, цель `windows-arm64` в `build-desktop`, проверка архитектуры D4, правило сторожа D11.3.
- [ ] 5.4 `[docs]` (docs-writer) `docs/ops/ci-and-release.md`:
  - строки `build-cli` и `build-desktop`;
  - образы раннеров с `windows-11-arm` и оговоркой о метке без версии образа (D3, Risks);
  - имена промежуточных артефактов `build-cli-windows-arm64`, `build-desktop-windows-<arch>[-msix]`;
  - таблица файлов выпуска;
  - разбор сбоя «проверка `Machine`/`ProcessorArchitecture`».

  Проверка фактов — architecture-reviewer.
- [ ] 5.5 `[docs]` (docs-writer) `apps/codelab_desktop/windows/README.md`:
  - «Сборка в CI» и «Сборка MSIX в CI» для двух архитектур;
  - локальная упаковка на ARM-хосте: `msix:create --architecture arm64`, иначе пакет ищет каталог `x64` (факт 4);
  - какой файл выпуска выбрать по процессору;
  - переход x64 → arm64 — по итогам Q6 и 6.1.
- [ ] 5.6 `[docs]` (docs-writer) `packages/dart/codelab_architecture_tests/README.md` — правило D11.3 и `--architecture` у `msix:create`.
- Новость сайта и `CHANGELOG.md` в этом change не пишутся: раздел выпуска и новость готовятся в `release/*` (§22, D10 `add-astro-site`). `docs/user/`, `site/`, README и `doc/` `apps/codelab_cli` и `apps/codelab_agent` не меняются: архитектура Windows там не упоминается (D12).

## 6. Первый выпуск с arm64-файлами (Владелец)

- [ ] 6.1 До ручной публикации черновика выпуска (D14 `harden-…`) — чек-лист на ARM-ПК с Windows 11 (Q5). App:
  - установка подписанного `codelab-app-<v>-windows-arm64.msix` и запуск неупакованного `.zip`;
  - «О программе» показывает `Windows arm64`;
  - встроенный агент: промпт и ответ;
  - внешний `codelab-agent.exe` arm64 из `codelab-cli-<v>-windows-arm64.zip`;
  - терминал (`pty2`);
  - выбор файла, перетаскивание, открытие ссылки;
  - установка arm64-`.msix` поверх ранее установленного x64-`.msix` той же версии и сохранение данных (Q6);
  - удаление.

  CLI:
  - `codelab --version`;
  - REPL с TUI в Windows Terminal и в `cmd` (raw-режим `dart_tui`);
  - `codelab -p` со встроенным агентом;
  - `codelab-agent serve --stdio` с внешним клиентом.

  Отчёт — в описании выпуска или в задаче 2.14 `harden-…`. Найденные дефекты — отдельные changes, не обход в workflow.

## 7. Завершение

- [ ] 7.1 `[docs]` (codelab-architect) `openspec validate add-windows-arm64-release --strict` зелёный. Перед архивацией — 0.2 и ссылки на прогоны 3.1 и 4.3.
