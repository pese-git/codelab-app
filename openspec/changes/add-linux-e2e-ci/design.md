## Context

Состояние ветки `feature/add-linux-e2e-ci` на 2026-12-06 (от `develop`, `5fcc84ba`).

Что есть сейчас:
- `.github/workflows/ci.yml` — джобы `scope`, `checks`, `site`, `parity`, итоговый `ci`; все на `ubuntu-latest`. `test:e2e:app:*` упоминается в нём только в комментарии.
- `.github/workflows/app-e2e-windows.yml` и `app-e2e-macos.yml` — по одному джобу, только `workflow_dispatch` (первый из двух шагов D6 обоих changes; соответствие этапам этого change — D7); шаги `checkout` → `prepare` → ссылка `.fvm/flutter_sdk` (`fvm use --skip-pub-get --force`, затем `git checkout -- .fvmrc .gitignore`) → экран (Windows — смена режима дисплея не меньше 1600×1000; macOS — диагностика) → `fvm flutter doctor -v` → `fvm dart run melos run test:e2e:app:<ос> 2>&1 | tee "$RUNNER_TEMP/app-e2e.log"` и вторая проверка `grep -q '^FAILED integration_test/'` → `::error::`, `exit 1`. Экран Windows-хоста подтверждён журналом: окно ужималось до 1028×749, 22 из 25 файлов падали на «the screen may be too small» (комментарий шага `Set display resolution` в `app-e2e-windows.yml`). Экран `macos-*` в репозитории не подтверждён: его сверяют открытые задачи 3.2 и 3.3 `add-macos-e2e-ci`.
- `workflow_dispatch` GitHub предлагает только для workflow, файл которого есть в ветке по умолчанию (`develop`); `--ref` выбирает ветку с кодом прогона, но не делает доступным workflow, которого в `develop` нет. Событие `push` в `app-e2e-linux.yml` запрещено тестом 1.3, поэтому первый прогон возможен только после merge этапа 1 (D7).
- `ci_scope_test.dart`: «macOS-джобы только в app-e2e-macos.yml» (все `runs-on` `ci.yml` — `ubuntu-latest`, `macos` в `runs-on` — только в `app-e2e-macos.yml`); «Windows-приёмка не идёт на pull request в develop» и «macOS-приёмка не идёт на pull request в develop» на общем разборе `_readWorkflow(file)` → `_WorkflowFacts` (строки, события `on:`, ветки, `runs-on`); «Полный прогон CI совпадает с check» отсекает скрипты с префиксом `test:e2e:app:`. Признак приёмки в стороже — ОС в `runs-on`; для Linux он не работает: приёмка и `ci.yml` на одном `ubuntu-latest`.
- Раннер `tool/e2e/run_app_e2e.dart --device <устройство> [файлы]` и чистые функции `tool/e2e/app_e2e_plan.dart`: по файлу, `79` — пропуск, итог `1` при падении, сводка в `GITHUB_STEP_SUMMARY`; `isValidE2eDevice` уже принимает `linux` (тест `app_e2e_plan_test.dart` перечисляет `linux` среди допустимых имён); `e2eDartExecutable(windows: false)` — `.fvm/flutter_sdk/bin/dart`.
- `integration_test/flutter_test_config.dart`: перед каждым тестом `setContentSize` 1440×900 через `MethodChannel('codelab/e2e_window')` и ожидание метрик вида до 5 с, иначе `StateError(… the screen may be too small)`. Обработчик канала есть в `macos/Runner/MainFlutterWindow.swift` и `windows/runner/flutter_window.cpp` (`#ifdef _DEBUG`), в `linux/runner/my_application.cc` — нет. Окно Linux по умолчанию — `gtk_window_set_default_size(window, 1280, 720)`; заголовок — `GtkHeaderBar` только под GNOME Shell, иначе обычный заголовок окна от оконного менеджера.
- `linux/CMakeLists.txt`: `-Wall -Werror`, `NDEBUG` определён во всех конфигурациях, кроме `Debug`; `flutter test -d linux` собирает `Debug`.
- Плагины Linux (`linux/flutter/generated_plugins.cmake`): `desktop_drop`, `file_selector_linux`, `system_theme`, `url_launcher_linux` (все на GTK 3) и FFI-плагин `jni` (ищет JNI необязательно: без JDK сборка плагина не падает). Системные зависимости сборки — список `apps/codelab_desktop/linux/README.md` «Требования к окружению».
- `.github/actions/prepare/action.yml` на Linux работает каждый день: им пользуются все джобы `ci.yml`.
- Репозиторий публичный: минуты стандартных хостов, включая `ubuntu-*`, не тарифицируются.

Активные changes на тех же требованиях:

| Change | Пересечение |
|---|---|
| `add-windows-e2e-ci` | ADDED «Приёмка приложения на Windows в CI», «Раннер интеграционных тестов app по файлам»; MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio» |
| `add-macos-e2e-ci` | ADDED «Приёмка приложения на macOS в CI»; MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio» (в редакции `add-windows-e2e-ci`) |
| `align-cross-cutting-specs` | MODIFIED «Непрерывная интеграция», «Интеграционные тесты stdio», «Проверки workspace», «Встроенный режим в e2e и conformance» |

Тексты MODIFIED этого change — дельта `add-macos-e2e-ci` с двумя видами правок. Содержательная: в «Непрерывной интеграции» к норме о тестах app добавлены Linux и норма «прогон `test:e2e:app:*` и виртуальный дисплей — только в workflow приёмки app», добавлен сценарий «Приёмка app только в своих workflow» (с composite actions `.github/actions/**/action.yml`, D8); в «Интеграционных тестах stdio» — «в CI на macOS и Windows» → «в CI на macOS, Windows и Linux». Редакционная: текст обоих требований сокращён до 500 знаков (предел `openspec validate --strict`) — в нём остались ключевые нормы, а перечни и уточнения перенесены в новые сценарии без потери нормы: в «Непрерывной интеграции» — «Обязательные джобы на Melos-скриптах», «Ночной запуск», «Python-агента в CI нет», «Сайт на Node из site/.nvmrc» (там же «итоговый `ci` ждёт `site`»), шаблон pull request — существующий сценарий «Шаблон pull request»; в «Интеграционных тестах stdio» — «Агент e2e по умолчанию — scripted», «Режим Dart-агента в e2e» (`CODELAB_E2E_AGENT_BIN`, `llm_scripts/<режим>.json`, исключение `scripted-only`), «Где идёт приёмка выпуска». Сценарии основной спеки и дельты `add-macos-e2e-ci` сохранены дословно, кроме «Приёмка app только в своих workflow» (дополнен этим change). ADDED-требование построено так же: в тексте — где и когда идёт приёмка и критерий полной приёмки, остальное (раннер, экран Xvfb, канал окна, код `melos`, пропуск отдельного теста, секреты) — в сценариях. Каждое MODIFIED заменяет блок целиком, а дельта ссылается на ADDED-требования обоих предшественников, поэтому этот change ОБЯЗАН архивироваться после `add-windows-e2e-ci` и `add-macos-e2e-ci`; если между ними заархивирован `align-cross-cutting-specs`, перед архивацией его тексты этих требований берутся за основу и в них вносятся те же правки (задача 0.2).

## Goals / Non-Goals

**Goals:**
- приложение Linux проходит все интеграционные тесты против scripted-агента в GitHub CI как приёмка выпуска, тем же раннером, что Windows и macOS;
- размер экрана и окна задан явно и виден в журнале — без надежды на умолчания хоста;
- защита `develop`, состав `check`, `fullJobs`, итоговый статус `ci`, Windows- и macOS-приёмка не меняются;
- норма «где допустима приёмка app» названа в спеке вместе с тестом сторожа, не зависящим от ОС в `runs-on`.

**Non-Goals:**
- Linux-джоб на pull request в `develop`, на push или по расписанию;
- режимы `dart` и `embedded` в CI, отчёты для `parity`;
- локальная приёмка на Linux в `release/*`;
- проверка выпускных пакетов `.deb`, `.AppImage` в CI;
- изменение `apps/codelab_desktop/lib/`.

## Decisions

### D1. Отдельный workflow `app-e2e-linux.yml`

Файл `.github/workflows/app-e2e-linux.yml` с одним джобом `app-e2e-linux`.

Почему:
- шаги свои: системные пакеты `apt-get` и виртуальный дисплей `Xvfb` есть только у Linux, смена режима дисплея — только у Windows, подпись `FLUTTER_XCODE_*` — только у macOS;
- базовая линия и включение на pull request в `master` (этап 3 D7) у каждой ОС свои — одна строка в своём файле, а не условие в матрице;
- статус в защите `master` раздельный по ОС: красный Linux не маскирует зелёные Windows и macOS;
- тест сторожа разбирает файл целиком, тем же `_readWorkflow`, что два других.

*Альтернатива A:* один `app-e2e.yml` с матрицей по ОС. Отклонено по D1 `add-macos-e2e-ci`: ветвление шагов `if: runner.os == …`, общий набор событий, переименование действующих workflow и тестов.
*Альтернатива B:* джоб в `ci.yml` — соблазнительно, потому что хост тот же `ubuntu-latest` и `prepare` уже работает. Отклонено: `ci.yml` устроен вокруг `scope` → `checks` → `ci` и идёт на pull request в `develop` и на push; приёмка там нарушила бы §21 («device-джобы не на pull request в `develop`») или держалась бы на условиях `if:` по событию и ветке, которые легко сломать правкой соседних джобов; в матрице `checks` она попала бы в `fullJobs` и `check`. Тот же `runs-on` не повод смешивать уровни (`testing.md` §74).

Повторение структуры двух других workflow (около 15 строк общих шагов) принимается по той же причине, что в D1 `add-macos-e2e-ci`: composite action ради трёх файлов с разными шагами экрана дал бы абстракцию с ветвлением по ОС внутри (§13).

### D2. События, раннер, лимиты

Этапы 1–2 D7:

```yaml
on:
  workflow_dispatch:
```

Этап 3 D7 (задача 6.1) — добавляется `pull_request: branches: [master]`. `push`, `schedule` и pull request в `develop` workflow не запускают — как у Windows и macOS.

- `runs-on: ubuntu-latest` (Q1, решение) — тот же образ, что у `ci.yml`; версия образа и инструментов печатается диагностикой (D5). Сторож проверяет только, что все `runs-on` файла начинаются с `ubuntu-`.
- `permissions: contents: read`; секретов джоб не получает.
- `concurrency`: группа `app-e2e-linux-${{ github.ref }}`, `cancel-in-progress` только для `pull_request` — как у Windows и macOS.
- `timeout-minutes: 120` — как у двух других (Q4, решение); после двух зелёных прогонов — «длительность × 2» (задача 5.5). Это настройка workflow, не норма.
- `actions/checkout` — с `persist-credentials: false`: джобу не нужен токен в `.git/config` (шаг `git checkout -- .fvmrc .gitignore` работает локально), а сборка и тесты не должны его видеть. Actions — по тегу, как у Windows и macOS; закрепление по SHA — отдельная задача для всех workflow (Q9, решение), не к этому файлу.
- Итоговая проверка журнала — расширение проверки Windows и macOS (`tee "$RUNNER_TEMP/app-e2e.log"` и `grep -q '^FAILED integration_test/'` → `::error::`, `exit 1`; причина та же: код выхода раннера через `melos run` до шага не доходил, коммит `fb89217b`). Для Linux шаг зелёный **только при полной приёмке**: в журнале есть маркер `== Summary`, а в сводке после него — хотя бы одна строка `PASSED integration_test/`, ни одной `FAILED integration_test/` и ни одной `SKIPPED integration_test/`. Иначе — `::error::` и `exit 1`:

```yaml
- name: Run app e2e (Linux)
  shell: bash   # GitHub: bash --noprofile --norc -eo pipefail
  run: |
    log="$RUNNER_TEMP/app-e2e.log"
    # pipefail отдал бы код melos и set -e оборвал бы шаг до проверок
    # сводки и аннотации; код сохраняется и проверяется последним.
    rc=0
    fvm dart run melos run test:e2e:app:linux 2>&1 | tee "$log" || rc=$?
    # Только хвост после маркера: строки вида PASSED/FAILED/SKIPPED в
    # выводе самих тестов до сводки не должны влиять на итог.
    summary=$(sed -n '/^== Summary$/,$p' "$log")
    if [ -z "$summary" ]; then
      echo '::error::нет сводки раннера (== Summary): прогон не дошёл до конца'; exit 1
    fi
    if grep -q '^FAILED integration_test/' <<<"$summary"; then
      echo '::error::есть упавшие файлы app e2e (см. сводку выше)'; exit 1
    fi
    skipped=$(grep -c '^SKIPPED integration_test/' <<<"$summary" || true)
    if [ "$skipped" -gt 0 ]; then
      echo "::error::$skipped файл(ов) не запустили ни одного теста (код 79, SKIPPED)"; exit 1
    fi
    if ! grep -q '^PASSED integration_test/' <<<"$summary"; then
      echo '::error::ни один файл не прошёл (нулевой прогон)'; exit 1
    fi
    if [ "$rc" -ne 0 ]; then
      echo "::error::melos вернул $rc при чистой сводке"; exit "$rc"
    fi
```

  Почему:
  - одна отрицательная проверка зелёная и тогда, когда раннер не дошёл до сводки (упал на старте, не нашёл `dart`, сборка оборвала `melos`), и когда файлы вернули `79` (`SKIPPED`): строки `FAILED` нет, а приёмки не было. Частичный случай опаснее полного: 23 файла `SKIPPED` и 1 `PASSED` прошли бы проверку «хотя бы один `PASSED`». Поэтому любой `SKIPPED` в сводке — красный шаг;
  - согласованный пропуск при этом возможен и не требует списка исключений: по задаче 5.4 пропуск — это `skip:` с причиной и issue у **отдельного теста** по решению пользователя; файл, в котором остался хотя бы один исполняемый тест, даёт `PASSED`. `SKIPPED` в сводке значит «в файле не исполнился ни один тест» — это пропуск всего файла, его шаг не принимает. Если пользователь решит снять с Linux файл целиком, механизм (например, исключение файла в плане раннера) — отдельное решение с правкой раннера и тестом, а не список известных пропусков в workflow (D7 отклоняет такие списки);
  - проверки идут только по хвосту журнала после `^== Summary$`: до маркера идёт вывод `flutter test` и самих тестов, и строка, случайно начинающаяся с `PASSED integration_test/`, не должна сделать шаг зелёным;
  - код выхода `melos`: ненулевой код тоже делает шаг красным, но нулевой не делает шаг зелёным — решает сводка. Без `|| rc=$?` `-eo pipefail` по умолчанию оборвал бы шаг на строке прогона до проверок, и в журнале не было бы `::error::` с причиной;
  - строки сводки печатает раннер: `== Summary`, затем `<PASSED|FAILED|SKIPPED> <файл>` (`tool/e2e/run_app_e2e.dart`). Перенос критерия в Windows- и macOS-workflow — вне объёма (их файлы этот change не меняет), кандидат отдельной правки.

*Альтернатива:* сразу `pull_request` в `master`. Отклонено: базовая линия неизвестна (экран, GL, канал окна, шрифты), красный статус выпуска без разбора приучает его игнорировать (D6 `add-windows-e2e-ci`).

### D3. Виртуальный дисплей: явный `Xvfb` отдельным шагом, экран 1920×1080×24

У хоста `ubuntu-*` нет X-сервера, а приложению GTK он нужен. Решение пользователя (Q2):

```yaml
- name: Start virtual display
  shell: bash
  run: |
    # Отдельная сессия и nohup: сервер не должен умереть вместе с оболочкой шага.
    setsid nohup Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp >"$RUNNER_TEMP/xvfb.log" 2>&1 &
    echo "XVFB_PID=$!" >> "$GITHUB_ENV"
    echo "DISPLAY=:99" >> "$GITHUB_ENV"
    # ждать готовности сервера, не дольше 30 с
    for i in $(seq 1 30); do DISPLAY=:99 xdpyinfo >/dev/null 2>&1 && break; sleep 1; done
    # Явная проверка до dims=$(…): под -eo pipefail упавший xdpyinfo в
    # подстановке оборвал бы шаг без ::error:: и журнала сервера.
    DISPLAY=:99 xdpyinfo >/dev/null 2>&1 || { echo '::error::Xvfb не поднялся за 30 с'; cat "$RUNNER_TEMP/xvfb.log"; exit 1; }
    dims=$(DISPLAY=:99 xdpyinfo | awk '/dimensions:/ {print $2}')
    echo "screen: $dims"
    if [ "$dims" != "1920x1080" ]; then
      echo "::error::экран Xvfb $dims, ожидался 1920x1080"; cat "$RUNNER_TEMP/xvfb.log"; exit 1
    fi
# … диагностика (D5), flutter doctor …
- name: Check virtual display before tests
  shell: bash
  run: xdpyinfo >/dev/null || { echo '::error::Xvfb не отвечает'; cat "$RUNNER_TEMP/xvfb.log"; exit 1; }
# … прогон (D2) …
- name: Virtual display log
  if: always()
  shell: bash
  run: |
    [ -n "${XVFB_PID:-}" ] || { echo 'Xvfb не запускался'; exit 0; }
    cat "$RUNNER_TEMP/xvfb.log" || true
    pgrep -a Xvfb || echo 'pgrep: процессов Xvfb нет'
    if kill -0 "$XVFB_PID" 2>/dev/null; then echo "Xvfb alive (pid $XVFB_PID)"; else echo "::warning::Xvfb (pid $XVFB_PID) не жив к концу джоба"; fi
```

Проверить на первом прогоне (задача 4.3): жив ли Xvfb между шагами — шаг перед тестами и шаг `if: always()` это показывают. Хост GitHub завершает фоновые процессы джоба в его конце; `setsid nohup` отвязывает сервер от оболочки шага, но то, что он переживает границу шагов, подтверждает только журнал. Там же проверить, что `$!` — PID самого Xvfb: это верно только в неинтерактивном bash шага, где нет управления заданиями — фоновая команда не становится лидером группы процессов, и `setsid` не делает `fork`, а сразу запускает `nohup`, тот — Xvfb. С управлением заданиями `setsid` породил бы дочерний процесс, и `$!` указывал бы на уже завершившегося родителя; `pgrep -a Xvfb` в шаге `if: always()` показывает настоящий PID для сравнения. Шаг `if: always()` при пустом `XVFB_PID` (джоб упал до запуска сервера) завершается без ошибки, чтобы не подменять исходную причину.

Почему так:
- **размер экрана — явно и сверяется.** Тесты задают области вида 1440×900 логических пикселей; умолчание Xvfb по его справке — 1280×1024 (ширина меньше 1440), а подтверждённый опыт Windows (окно 1028×749, 22 из 25 файлов «too small») показал, что на умолчание хоста полагаться нельзя; экран macOS-хоста — ещё ожидание (задачи 3.2, 3.3 `add-macos-e2e-ci`). Размер из `xdpyinfo` (`dimensions:`) сравнивается с 1920x1080 в том же шаге: расхождение — красный шаг сразу, а не 24 падения «too small» через полчаса. 1920×1080 даёт запас на рамку и заголовок, если по Q3 появится оконный менеджер; глубина 24 нужна GL-визуалу GTK (при 8 бит визуала с альфой и GL может не быть);
- **диагностика видит тот же дисплей, что тесты.** `DISPLAY` в `$GITHUB_ENV` — общий для шагов диагностики (D5), `fvm flutter doctor -v` (устройство `linux` в списке) и прогона. С `xvfb-run` каждая команда получала бы свой сервер, и печать `xdpyinfo` в отдельном шаге описывала бы не тот экран;
- **сервер один на весь прогон**: 24 файла по очереди открывают и закрывают окно на одном X-сервере, как приложение на рабочем столе. Процесс `Xvfb` завершает хост вместе с джобом;
- **сервер виден в журнале**: вывод Xvfb идёт в `$RUNNER_TEMP/xvfb.log`, а не в журнал шага вперемешку; PID сохраняется в `$GITHUB_ENV`; шаг `if: always()` печатает журнал сервера и сообщает, жив ли процесс, — падение сервера посреди прогона отличимо от падения теста;
- `-nolisten tcp` — сервер доступен только локальным сокетом.

Оконный менеджер в workflow этапа 1 не запускается (Q3, решение): без него `gtk_window_resize` применяется как есть, рамки нет, и канал D4 получает ровно запрошенную геометрию; ввод в интеграционных тестах синтетический (`WidgetTester`), фокус окна для него не нужен. Риск — состояние жизненного цикла: Linux-эмбеддер Flutter выводит `AppLifecycleState` из состояния окна GDK, а без менеджера окно может не получить фокус («Risks»). Если первый прогон покажет зависание кадров или поведение, зависящее от фокуса, следующая правка этапа 2 (задача 5.3) — лёгкий менеджер (`openbox`) на том же `DISPLAY` до прогона.

*Альтернатива A:* `xvfb-run -a -s "-screen 0 1920x1080x24" fvm dart run melos run test:e2e:app:linux`. Короче на шаг, сервер живёт ровно столько, сколько команда. Отклонено как основной вариант: диагностика экрана и `flutter doctor` идут вне этого сервера (или переезжают внутрь `bash -c` одного шага), а без `-s` экран — умолчание, то есть ровно ошибка Windows-хоста. По Q2 (решение) не используется; остаётся запасным вариантом только по разбору первого прогона (Q8).
*Альтернатива B:* headless Wayland (`weston --backend=headless`). Отклонено: Linux-раннер выбирает заголовок по X11 (`GDK_IS_X11_SCREEN`), Wayland-композитор — ещё одна зависимость, а размер окна под Wayland задаёт композитор.
*Альтернатива C:* хост с GPU. Отклонено: стандартные бесплатные хосты без GPU; тесты не проверяют производительность отрисовки, программного GL Mesa (llvmpipe) достаточно — проверяется первым прогоном (`glxinfo -B`).

### D4. Канал `codelab/e2e_window` в Linux-раннере

Без канала каждый тест падает в `setUp` (`MissingPluginException`). Решение — Linux-пара реализации macOS и Windows в `linux/runner/my_application.cc`:

- только debug-сборка: `#ifndef NDEBUG` (в `linux/CMakeLists.txt` `NDEBUG` задан для всех конфигураций, кроме `Debug`); в release канала нет — как `#if DEBUG` у macOS и `#ifdef _DEBUG` у Windows. `static`-функция обработчика и регистрация канала — под одним условием: если условие разойдётся, в release останется неиспользуемая `static`-функция, `-Wunused-function` из `-Wall` под `-Werror` сломает сборку. Поле канала в `_MyApplication` и `g_clear_object` в `dispose` — под тем же условием, чтобы release не нёс мёртвого поля (предупреждения неиспользуемое поле структуры не даёт — это вопрос чистоты, а не сборки);
- канал `FlMethodChannel` на `fl_engine_get_binary_messenger(fl_view_get_engine(view))` со `fl_standard_method_codec_new()`; метод `setContentSize`, аргументы `{"width": double, "height": double}` в логических пикселях; другой метод — `FL_METHOD_NOT_IMPLEMENTED_RESPONSE`, как у двух других раннеров;
- **неверные аргументы** — `fl_method_error_response_new("bad-args", "<что не так>", nullptr)`: аргументы не карта, нет ключа `width` или `height`, значение не `FL_VALUE_TYPE_FLOAT`, не конечное (`NaN`, бесконечность), не больше нуля или больше 16384 (запас над размером любого экрана, ниже предела X11 в 32767). Окно при этом не меняется. Только после проверки диапазона `double` переводится в `gint` для `gtk_window_resize` через `lround` (`<cmath>`): приведение без проверки диапазона и округления — неопределённое поведение для NaN и переполнения, а усечение `1439.999` дало бы 1439 и падение «too small». Отличие от macOS и Windows (там неверные аргументы дают «not implemented») сознательное: «not implemented» в журнале читается как «нет канала», а ошибка `bad-args` называет обвязку теста; перевод двух других раннеров — вне объёма;
- размер задаётся **области вида**, а не окна: обработчик берёт поправку `dw`, `dh` и вызывает `gtk_window_resize(window, width + dw, height + dh)`. Окно показано (`gtk_widget_get_mapped(window)`) — поправка равна разнице выделений окна и `FlView` (заголовок `GtkHeaderBar` под GNOME входит в окно). Окно ещё не показано (раннер показывает его по первому кадру, `first_frame_cb`, а `setUp` первого теста может прийти раньше) — выделения ещё нет: `dw = 0`, `dh` — естественная высота виджета `gtk_window_get_titlebar(window)` (`gtk_widget_get_preferred_height`), а без заголовка-виджета `dw = dh = 0`. Под Xvfb без оконного менеджера `GtkHeaderBar` не создаётся (менеджер не «GNOME Shell»), так что в CI поправка всегда нулевая; правило для заголовка нужно локальному запуску под GNOME. Проверить на первом прогоне (4.3 (б)): размер вида совпадает и в первом тесте файла. Единицы GTK — логические пиксели с масштабом `gdk_window_get_scale_factor`, тем же, что Flutter берёт в `devicePixelRatio`, поэтому пересчёта DPI, как у Windows, нет;
- ответ — `success` сразу после запроса; ожидание метрик остаётся в `flutter_test_config.dart` (5 с, понятная ошибка «screen may be too small»), как у двух других ОС.

Проверка — сами интеграционные тесты: `_resizeWindow` падает, если канала нет или размер не совпал. Это исключения (б) и (г) TDD `testing.md` («интеграционные тесты app — приёмочные ворота», «процессы ОС — реальными интеграционными тестами»): у C++-раннера нет модульных тестов в репозитории, а собрать его можно только на Linux. Видимый красный прогон без канала не делается (Q6, решение).

Устаревшие комментарии `flutter_test_config.dart` обновляются вместе с каналом (задача 3.1); код теста не меняется:
- doc-комментарий `testExecutable` (строки ~25–31): «окно app по умолчанию — 800×600 (`MainMenu.xib`)» верно только для macOS — размер по умолчанию свой у каждого раннера (Linux — 1280×720, `gtk_window_set_default_size`); канал — в `MainFlutterWindow`, `flutter_window.cpp` и `my_application.cc`, везде только в debug;
- doc-комментарий `_resizeWindow` (строки ~59–60): «macOS ужмёт окно» — окно ужимает платформа (экран меньше запрошенного), на любой из трёх ОС.

**Release-сборка без канала — решение, а не норма спеки.** В ADDED-требовании норма только о debug-сборке — сценарий «Окно e2e на Linux получает размер теста», он же её проверка. Утверждение «release канала не содержит» в спеку не вносится, как у macOS и Windows: их дельты канал не нормируют вовсе, и проверяемого способа нет без нового механизма — строковый сторож «код канала внутри `#ifndef NDEBUG`» разбирал бы вложенность препроцессора C++ строками и ломался бы от безобидной перестановки, а сборка release с поиском строки канала в бинаре — новый шаг CI ради кода, который в release не исполняется. Канал только меняет размер своего окна, данных и действий агента не касается, поэтому цена его случайного попадания в release ниже цены такого сторожа. Условие `#ifndef NDEBUG` фиксирует D4 и doc-комментарий кода; его проверяет ревью задачи 3.1.

*Альтернатива A:* на Linux пропускать изменение размера в `flutter_test_config.dart`. Отклонено: окно 1280×720 — граница класса `wide` по ширине, но высота 720 меньше 900, и тесты зависели бы от раскладки, которой нет на других ОС.
*Альтернатива B:* размер окна по умолчанию 1440×900 в раннере. Отклонено: меняет продукт (release-окно), а размер без заголовка и без ожидания метрик не гарантирован.
*Альтернатива C:* подмена `physicalSize` вида в Dart. Отклонено прежде (комментарий `flutter_test_config.dart`): расходится с поверхностью окна, на macOS окно было чёрным весь тест.

### D5. Системные пакеты и диагностика

Шаг после `prepare`, до виртуального дисплея (D3):

```bash
sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  clang cmake ninja-build pkg-config libgtk-3-dev liblzma-dev libstdc++-12-dev \
  xvfb x11-utils mesa-utils
```

- первая строка пакетов — список `apps/codelab_desktop/linux/README.md` «Требования к окружению» (без `git`, он на образе): workflow собирает приложение так же, как документ велит человеку. Если первый прогон покажет нехватку, правятся оба места в одной задаче (5.3);
- `xvfb` — сервер D3, `x11-utils` — `xdpyinfo` (готовность и размер экрана), `mesa-utils` — `glxinfo` (рендерер GL);
- пакеты ставятся всегда, даже если часть уже есть на образе: `apt-get install` уже установленного — без изменений, а workflow не зависит от состава образа (урок Windows про умолчания хоста). Кэш пакетов и сторонние actions не вводятся (Q5, решение): установка порядка минуты, сторонний action кэша — новая внешняя зависимость CI.

Шаг диагностики (после D3) печатает: `lsb_release -a` или `/etc/os-release`, `clang --version`, `cmake --version`, `ninja --version`, `pkg-config --modversion gtk+-3.0`, `echo "$DISPLAY"`, `xdpyinfo | grep dimensions` и `glxinfo -B`. Затем `fvm flutter doctor -v` — пункт «Linux toolchain» и устройство `linux`. Подпись не нужна.

### D6. Melos-скрипт `test:e2e:app:linux` на существующем раннере

```yaml
test:e2e:app:linux:
  description: Run every codelab_desktop Linux integration test against the scripted agent, one file per flutter test run (release acceptance in CI; not part of check; change add-linux-e2e-ci, D6).
  run: fvm dart run tool/e2e/run_app_e2e.dart --device linux
```

- Раннер и `app_e2e_plan.dart` не меняются: `--device linux` допустим, путь `dart` — `.fvm/flutter_sdk/bin/dart`; ссылку создаёт шаг workflow (`fvm use --skip-pub-get --force`, `git checkout -- .fvmrc .gitignore`).
- Один файл — `fvm dart run tool/e2e/run_app_e2e.dart --device linux integration_test/<файл>`; именованные `test:e2e:app:<имя>:linux` не вводятся.
- Префикс `test:e2e:app:` держит скрипт вне `check` и `fullJobs` без правок теста «Полный прогон CI совпадает с check».

*Альтернатива:* bash-цикл в `run:`. Отклонено, как D3 `add-macos-e2e-ci`: копия правила «по файлу, 79 — пропуск» рядом с раннером, у которого правило покрыто тестом.

### D7. Базовая линия до включения на pull request в `master`

D6 двух предшественников включает приёмку в два шага: «шаг 1» — workflow только с `workflow_dispatch`, «шаг 2» — ещё `pull_request: branches: [master]`. Но `workflow_dispatch` доступен только для файла из ветки по умолчанию (`develop`), а `push` запрещён тестом 1.3 (Context), поэтому здесь те же шаги идут **этапами через merge**: «шаг 1» предшественников — этапы 1–2 этого change, «шаг 2» — этап 3. Дальше в этом change используется только «этап N».

Отступление от СЛЕДУЕТ `AGENTS.md` §22 «одна ветка `feature/*` — одна задача или один OpenSpec change»: этот change идёт несколькими ветками `feature/*` (этап 1, ветки разбора этапа 2, этап 3), потому что `workflow_dispatch` работает только для workflow из ветки по умолчанию и прогон на Linux-хосте возможен лишь после merge этапа 1.

1. **Этап 1 — pull request в `develop`** (задачи 1.x, 2.1, 3.1, 4.1, 7.1–7.3). Workflow только с `workflow_dispatch`, канал окна 3.1, тесты сторожа, Melos-скрипт, документы — в редакции текущего состояния (задачи 7.1–7.3: только `workflow_dispatch`, без ссылки на §21 для Linux). Проверки этапа — локальные (§21: format, analyze, `guard`) и `ci.yml` pull request; прогона на Linux-хосте до merge нет. Это **переходное состояние**: норма «Workflow SHALL запускаться на pull request в `master`» ещё не выполнена, как у Windows и macOS до их «шага 2» (тест 1.3 до этапа 3 допускает форму без `pull_request`).
2. **Этап 2 — прогоны и разбор после merge** (задачи 4.2, 4.3, 5.x). Условие — задача 0.3: в ней записаны дата и формулировка согласия пользователя — одобрения текста 7.4 или отдельного согласия на прогоны в `feature/*`; без записи этап не начинается, в том числе прогон `--ref develop`. Базовая линия — `gh workflow run app-e2e-linux --ref develop` (код этапа 1 уже там); правки разбора идут следующими ветками `feature/<имя>` от `develop`, каждая проверяется `gh workflow run app-e2e-linux --ref feature/<имя>` до своего pull request в `develop`. Каждый красный файл разбирается: окружение CI (пакеты, экран, GL, оконный менеджер, D-Bus) — правка workflow; обвязка или ожидание теста — правка `integration_test/`; дефект приложения — отдельная задача или change с воспроизведением в модульном или виджет-тесте.
3. **Этап 3 — включение на выпуске** (задачи 6.1, 6.2, 7.4, 7.6, 7.7, 7.5). После двух прогонов `workflow_dispatch` подряд без `FAILED` и `SKIPPED` и с критерием полной приёмки D2 отдельный pull request в `develop` добавляет `pull_request: branches: [master]` (задача 6.1) и делает это событие обязательным в тесте 1.3: переходное состояние закончено, норма спеки выполняется и стережётся. Тот же pull request переводит документы этапа 1 в конечную редакцию (задачи 7.6, 7.7): pull request в `master` включён, ссылка на §21 — когда применена задача 7.4. Задача 7.5 перед архивацией проверяет, что в `app-e2e-linux.yml` в `develop` событие есть.

Задачи, которые закрываются только после merge этапа 1: 3.1 (код — в этапе 1, отметка — после 4.3 (а): сборка канала под `-Werror` подтверждена прогоном), 4.2, 4.3, 5.1–5.5, 6.1, 6.2, 7.4–7.7. Change остаётся активным до этапа 3 и архивируется после него (и после 0.2).

Скрытие падений (`continue-on-error`, список известных падений, автоповтор файла) не вводится. Пропуск теста только на Linux — решение о поведении с причиной в самом тесте (`skip:` с issue) и только по решению пользователя.

Канал D4 входит в этап 1: без него базовая линия была бы 24 одинаковыми падениями в `setUp` и не дала бы сведений о самих тестах (Q6, решение).

### D8. Сторож

- Новый тест **«Linux-приёмка не идёт на pull request в develop»** на `_readWorkflow`: `app-e2e-linux.yml` существует; в `on:` есть `workflow_dispatch`, нет `push` и `schedule`, других событий, кроме `pull_request`, нет; `pull_request`, если есть, — только `branches: [master]`; все `runs-on` начинаются с `ubuntu-`; в кодовых строках (не комментариях) есть `test:e2e:app:linux`, `^FAILED integration_test/`, `^SKIPPED integration_test/`, `^PASSED integration_test/` и `== Summary` (критерий полной приёмки D2 стережётся целиком, не только отрицательная часть); есть `permissions:` с `contents: read`; нет `${{ secrets.` (норма «секретов джоб не получает»); есть `xdpyinfo` (норма «диагностика печатает размер экрана» — сторож проверяет наличие команды, а что она печатается до прогона и сверяется с заданным размером, проверяет ревью workflow) и явный экран `-screen 0 ` (урок Windows: размер экрана — часть контракта workflow, а не умолчание хоста; строка есть и в D3, и в альтернативе A). До этапа 3 D7 `pull_request` необязателен; задача 6.1 делает `pull_request: branches: [master]` обязательным — отступление от тестов Windows и macOS (они и после своего «шага 2» допускают форму без события), чтобы норма спеки после выхода из переходного состояния не держалась на памяти.
- Новый тест **«Приёмка app только в своих workflow»**: в кодовых строках всех `.github/workflows/*.yml`, кроме `app-e2e-windows.yml`, `app-e2e-macos.yml` и `app-e2e-linux.yml`, и всех composite actions `.github/actions/**/action.yml` (исключений среди actions нет) нет `test:e2e:app:`, `run_app_e2e.dart`, `Xvfb`, `xvfb-run` и прямого прогона интеграционных тестов на устройстве — строки, где `integration_test/` стоит вместе с `-d (linux|macos|windows)`, и строки по шаблону `flutter test .* -d ` (регулярные выражения без учёта регистра). Шаблон устройства нужен, потому что прямой шаг `fvm flutter test integration_test/… -d linux` в `ci.yml` обходит и Melos-скрипт, и раннер, и без него нарушение §21 прошло бы мимо сторожа. Почему отдельный тест: для Linux признак по `runs-on` не работает — приёмка и `ci.yml` на одном `ubuntu-latest`, — а «Полный прогон CI совпадает с check» видит только скрипты `fullJobs`, а не прямой шаг в `ci.yml`. Composite actions входят в набор, потому что шаг `uses: ./.github/actions/<имя>` в `ci.yml` исполняет их строки как свои: без них прогон, вынесенный в action, обошёл бы тест. Следствие: логика приёмки не выносится в общий action и для `app-e2e-*.yml` — она остаётся в файлах workflow (D1 и так отклоняет общий action ради трёх файлов); сейчас единственный action, `prepare`, ни одной запрещённой строки не содержит. Тест закрывает норму §21 «device-джобов на pull request в `develop` нет» для Linux по содержимому, а заодно и для любой ОС. Это тест-ограничитель: зелёный сразу; красный путь показывается временными строками в `ci.yml` и в `.github/actions/prepare/action.yml`.
- Существующие тесты («macOS-джобы только в app-e2e-macos.yml», Windows- и macOS-приёмка) не меняются: Linux-workflow на `ubuntu-latest` им не противоречит.
- `app_e2e_plan_test.dart`: случай `flutterTestArgs(…, 'linux', e2eDartExecutable('/repo', windows: false))` — `-d linux` и путь на `.fvm/flutter_sdk/bin/dart`. Характеризационный, зелёный сразу: код раннера не меняется (`testing.md`, TDD, исключение (а)).
- Новое правило в `rules.dart` не нужно: новых пакетов и импортов между пакетами нет. Allowlist-ы не меняются.

### D9. Шаг `prepare` не меняется

Ветка не-Windows `prepare` (кэш `~/fvm` и `~/.pub-cache` по `runner.os`, `PATH` от `setup-dart`, `build_runner`) каждый день работает на `ubuntu-latest` в `ci.yml`. Кэш с ключом `fvm-Linux-…` общий с `ci.yml` — это тот же SDK и тот же `pubspec.lock`, поэтому общий кэш — выигрыш, а не риск. Системные пакеты (D5) в `prepare` не переносятся: они нужны только сборке приложения, а `ci.yml` их не требует.

### D10. Документы и процесс

Нормы процесса — в `AGENTS.md` §21; предлагаемый текст (задача 7.4, только после явного одобрения пользователя):
- «Ветка `release/<version>` — исключение»: «…полный `melos run check` и приёмку на macOS `test:e2e:app:*` (см. ниже), без отдельной просьбы; Windows-, macOS- и Linux-приёмку против scripted-агента выполняет CI»;
- «Прогон на реальном устройстве или симуляторе добавляется только в ветке `release/<version>` как приёмка выпуска: локально на macOS (`test:e2e:app:*`) и в CI на Windows, macOS и Linux (`app-e2e-windows.yml`, `app-e2e-macos.yml`, `app-e2e-linux.yml` на pull request в `master`)»;
- «GitHub CI НЕ ДОЛЖЕН содержать device-, simulator- или macOS-джобов тестов для pull request в `develop`. Приёмка приложения на Windows, macOS и Linux идёт отдельными workflow `app-e2e-windows.yml` (`windows-latest`), `app-e2e-macos.yml` (`macos-*`) и `app-e2e-linux.yml` (`ubuntu-*`, виртуальный дисплей Xvfb) — на pull request в `master` и по `workflow_dispatch`; в итоговый статус `ci` они не входят»;
- «В `feature/*` и `hotfix/*` Windows-, macOS- и Linux-прогон по `workflow_dispatch` МОЖЕТ запускаться по явной просьбе пользователя для разбора; условием merge в `develop` он НЕ ДОЛЖЕН быть».

Если к моменту задачи 7.4 текст §21 уже изменён правкой `add-macos-e2e-ci` (задача 6.4), правка Linux вносится поверх него теми же словами.

`docs/architecture/testing.md`: «Где в коде» (стр. 33: `test:e2e:app:linux`, `app-e2e-linux.yml`), §5 (стр. 159), §32 (стр. 673), §74 (стр. 1241–1246: новое требование и два новых теста сторожа; абзац после стр. 1302 — Linux-приёмка тем же раннером, почему отдельный файл при том же `ubuntu-latest` (D1, альтернатива B) и почему сторож отделяет приёмку по содержимому, а не по `runs-on` (D8)), «TDD и итерации» (стр. 1621–1625). Норму не пересказывать — ссылка на «Приёмка приложения на Linux в CI».

Продуктовая документация (`docs-writer`, шаг 2а): `apps/codelab_desktop/doc/08-testing.md` (таблица уровней стр. 17, раздел «Интеграционные тесты: как устроены» — канал окна на Linux, новый раздел «Linux-приёмка в CI» рядом с macOS и Windows: скрипт, один файл раннером, Xvfb и размер экрана, пакеты; таблица проверок стр. 464), `apps/codelab_desktop/doc/development.md` (стр. 25), `apps/codelab_desktop/linux/README.md` (ссылка на тот же список пакетов из workflow, если он поменяется по задаче 5.3), `packages/dart/codelab_architecture_tests/README.md` (стр. 17–18), `packages/dart/codelab_architecture_tests/doc/01-rules-and-extending.md` (стр. 239–243: перечень проверок `ci_scope_test.dart` — «Четыре проверки» становятся шестью, добавляются «Linux-приёмка не идёт на pull request в develop» и «Приёмка app только в своих workflow»). Правила зон — `apps/codelab_desktop/AGENTS.md` (стр. 85, 132, 266: Linux-приёмка в CI рядом с Windows и macOS — в этапе 1 без ссылки на §21, см. ниже; канал `codelab/e2e_window` есть во всех трёх раннерах только в debug) и `.claude/agents/check-runner.md` (стр. 37: `test:e2e:app:linux` локально не запускается — нужен Linux с X-сервером; только по указанию оркестратора).

Редакция документов по этапам D7. В этапе 1 (задачи 7.1–7.3) документы описывают **текущее состояние**: `app-e2e-linux.yml` запускается только по `workflow_dispatch`, pull request в `master` включается этапом 3 (ссылка — этот change, D7), прогон в `feature/*` — только по условию задачи 0.3. Ссылки на `AGENTS.md` §21 для Linux в этапе 1 нет: §21 о Linux пока молчит и меняется только задачей 7.4. Конечную редакцию вносят задачи 7.6 и 7.7 этапа 3: pull request в `master` включён (после 6.1), ссылка на §21 — если применена 7.4, иначе вместе с 7.4. Предшественники писали «по `workflow_dispatch`, затем pull request в `master` (§21)» уже на своём «шаге 1»; здесь от этого отказ, чтобы документ не ссылался на норму, которой ещё нет.

### D11. Что не меняется

- Граф пакетов в `README.md`, ADR-0002: новых пакетов нет; `tool/e2e/` не меняется.
- Web-безопасность пакетов, allowlist зависимостей ядра (PKG-2): не затронуты.
- ACP, permissions, containment: код продукта не меняется; e2e по-прежнему проверяют containment `fs/*` настоящим приложением — теперь и с путями Linux.
- `ci.yml`, `app-e2e-windows.yml`, `app-e2e-macos.yml`, `prepare` (D9), защита `develop`.

## Risks / Trade-offs

- **Канал окна** (D4) — новый нативный код, который нельзя собрать на машине разработчика с macOS. Ошибка компиляции под `-Werror` или неверная геометрия видны только в прогоне `workflow_dispatch`; первая итерация может уйти на это.
- **Код канала попадает в `develop` до первой сборки на Linux** (D7, этап 1): `workflow_dispatch` невозможен до merge. Release-сборку это не задевает — код под `#ifndef NDEBUG`, а `build:linux` собирает `Release`. Но debug-сборка Linux под `-Werror` может оказаться сломанной в `develop`: у разработчика на Linux `flutter run -d linux` не соберётся до исправления. Смягчение: если у исполнителя задачи 3.1 есть Linux, до pull request — `fvm flutter build linux --debug` в `apps/codelab_desktop` (сборка, не прогон на устройстве, §21 её не ограничивает), результат — в отчёте; первый прогон этапа 2 — сразу после merge; поломка сборки — исправление в первой ветке этапа 2, без отката workflow.
- **Xvfb между шагами** (D3): сервер запускается в одном шаге, а используется в следующих. Если хост завершает фоновые процессы шага, прогон упадёт на шаге проверки перед тестами с журналом `xvfb.log`, а не на тестах; ответ — запуск сервера в шаге прогона или `xvfb-run` (альтернатива A, Q8). Проверить на первом прогоне.
- **Экран и оконный менеджер** (D3). Размер экрана задан явно, но без менеджера окно может не получить фокус; Linux-эмбеддер Flutter выводит `AppLifecycleState` из состояния окна. Если состояние станет «скрыто», кадры перестанут планироваться и тесты зависнут до таймаута — симптом «прогон висит на первом файле». Ответ — `openbox` по журналу первого прогона (Q3, Q8, решение), без автоповтора.
- **Программный GL.** Xvfb без GPU — Mesa llvmpipe: отрисовка медленнее, ожидания в тестах с жёсткими таймаутами могут сработать. Сигнал — `glxinfo -B` и длительность файлов в Step Summary. Если GLX недоступен вовсе, приложение не создаст контекст — прогон красный до первого файла, разбор задачей 4.3.
- **Нехватка пакетов** (D5). Список взят из документации сборки, но на CI его ещё никто не проверял (`libstdc++-12-dev` и выбор `clang` нужной версии `libstdc++` на новом образе — известное место ошибки «cannot find -lstdc++»). Красный шаг сборки — правка списка в workflow и в `linux/README.md` одной задачей.
- **Платформенные тесты.** Пути и оболочка POSIX, как на macOS (`/bin/bash` в ожиданиях `e2e_agent.dart` есть на образе), поэтому Linux ближе к macOS, чем Windows. Отличия: терминал (`terminal_flow_test`) — `/bin/bash` и окружение хоста; открытие папок и ссылок (`xdg-open`) — тесты используют фейковые открыватели, но настоящий вызов на Linux без рабочего стола не сработает; файловый диалог GTK (`file_selector_linux`) — тесты на фейковых выборщиках; перетаскивание `desktop_drop` — синтетическое. Шрифты: на образе нет SF/Segoe, текст метрикой шире — возможны «overflowed», которых нет на других ОС; это дефект раскладки app (отдельная задача), а не повод менять экран.
- **D-Bus и a11y-шина.** Под Xvfb нет сессии D-Bus: GTK печатает предупреждения шины доступности, `GApplication` с `G_APPLICATION_NON_UNIQUE` шину не требует. Если журнал покажет падения из-за D-Bus — обёртка прогона `dbus-run-session` (задача 5.3), не заранее.
- **Сдвиг `ubuntu-latest`** меняет версии пакетов и имена (`libstdc++-12-dev`) без коммита в репозитории; диагностика печатает версии, закрепление отклонено (Q1, решение).
- **Журналы публичны.** Временный `CODELAB_HOME`, тестовые токены, артефакты не загружаются, секретов нет. Pull request в `master` из форка идёт событием `pull_request` с токеном только на чтение; `pull_request_target` не используется. `sudo apt-get` — штатная возможность хоста, пакеты только из зеркал Ubuntu.
- **Полный прогон `ci.yml`** при правке workflow — ожидаемо (`ci_scope.dart`); правка `linux/runner/` — затронутый `codelab_desktop` (analyze, test).
- **Порядок архивации** с `add-windows-e2e-ci`, `add-macos-e2e-ci` и `align-cross-cutting-specs` (Context, задача 0.2).

## Open Questions

- **Q1. Образ хоста.** `ubuntu-latest` (рекомендация: как `ci.yml` и `*-latest` у двух других приёмок; версии видны в диагностике, сторож допускает любой `ubuntu-*`) или закреплённый `ubuntu-24.04` (предсказуемые имена пакетов вроде `libstdc++-12-dev`, ручное обновление)?
- **Q1, решение (2026-12-06): `ubuntu-latest`.** Образ не закрепляется — как у `ci.yml` и двух других приёмок; версии ОС и инструментов печатает шаг диагностики (D5), сдвиг образа и имён пакетов — принятый риск («Risks»). Сторож допускает любой `ubuntu-*` (D8).
- **Q2. Обвязка Xvfb.** Явный `Xvfb :99 -screen 0 1920x1080x24` отдельным шагом с `DISPLAY` в `$GITHUB_ENV` (рекомендация, D3: диагностика и `flutter doctor` видят тот же экран, что тесты) или `xvfb-run -a -s "-screen 0 1920x1080x24"` вокруг шага прогона (короче, но диагностика — внутри того же вызова)? Размер 1920×1080×24 (рекомендация: запас на рамку, если появится менеджер) или ровно 1440×900×24?
- **Q2, решение (2026-12-06): по рекомендации.** Явный `Xvfb :99 -screen 0 1920x1080x24 -nolisten tcp` отдельным шагом с `DISPLAY=:99` в `$GITHUB_ENV` (D3); диагностика, `fvm flutter doctor -v` и прогон видят один и тот же экран. `xvfb-run` (альтернатива A) не используется.
- **Q3. Оконный менеджер.** Без менеджера в workflow этапа 1 (рекомендация, D3: точная геометрия, меньше движущихся частей; менеджер — по журналу первого прогона) или сразу лёгкий `openbox` на том же `DISPLAY` (фокус и жизненный цикл окна как на рабочем столе ценой ещё одного пакета и рамки)?
- **Q3, решение (2026-12-06): по рекомендации.** В workflow этапа 1 оконного менеджера нет (D3). `openbox` на том же `DISPLAY` добавляется только по журналу первого прогона (зависание кадров, поведение, зависящее от фокуса) — задачи 4.3 и 5.3 по решению Q8.
- **Q4. Таймаут.** Стартовые 120 минут, как у Windows и macOS, и сужение до «длительность × 2» после двух зелёных прогонов (рекомендация) — или сразу меньше (например, 60), раз хост Linux быстрее?
- **Q4, решение (2026-12-06): по рекомендации.** Стартовый `timeout-minutes: 120`, как у Windows и macOS; после двух зелёных прогонов (базовая линия) сужается до «длительность × 2» задачей 5.5. Норма спеки от этого не меняется.
- **Q5. Кэш системных пакетов.** Без кэша, `apt-get install` каждый прогон (рекомендация, D5: около минуты, никаких новых внешних action) или сторонний action кэша apt?
- **Q5, решение (2026-12-06): по рекомендации.** Без кэша apt и без сторонних actions: `apt-get install` каждый прогон (D5).
- **Q6. Красный путь канала окна.** Канал D4 реализуется до первого прогона, а его проверкой служит `_resizeWindow` в каждом тесте (рекомендация: прогон без канала дал бы 24 одинаковых падения и стоил бы ~30 минут ради факта, уже известного из кода) — или сначала прогон без канала как видимый красный тест в истории?
- **Q6, решение (2026-12-06): по рекомендации.** Канал `codelab/e2e_window` (D4, задача 3.1) реализуется до первого прогона; его проверка — `_resizeWindow` в каждом интеграционном тесте (исключения (б), (г) TDD `testing.md`). Отдельный прогон без канала не делается.
- **Q7. Обязательный статус `master`.** Делать ли `app-e2e-linux` обязательным в защите `master` после этапа 3 D7? Рекомендация: да, как Windows и macOS; настройку выставляет пользователь.
- **Q7, решение (2026-12-06): по рекомендации.** Статус `app-e2e-linux` становится обязательным в защите `master` после этапа 3 D7; настройку выставляет пользователь, исполнитель защиту веток не меняет (задача 6.2). Код и дельта от решения не зависят.
- **Q8. Если окно ужато или кадры висят.** Решение — после первого прогона по журналу: (а) менеджер окон (Q3); (б) другой размер экрана; (в) `dbus-run-session`; (г) другой образ (Q1). Рекомендация: заранее не вводить ничего, кроме D3–D5.
- **Q8, решение (2026-12-06): после первого прогона.** Вариант (а)–(г) выбирается по журналу прогона 4.2 (экран, `glxinfo -B`, падения «too small»/«overflowed», зависания, D-Bus); задача 4.3 предлагает его пользователю, правка окружения — задача 5.3. Заранее ничего, кроме D3–D5, не вводится.
- **Q9. Закрепление actions по SHA.** `app-e2e-linux.yml`, как остальные workflow и `prepare`, ссылается на actions по тегу (`actions/checkout@v4`, внутри `prepare` — `dart-lang/setup-dart@v1`, `actions/cache@v4`). Закреплять ли по SHA? Рекомендация: да, но отдельной задачей для всех файлов `.github/` сразу (с правилом обновления), а не только в новом workflow — иначе файлы разойдутся. В этом change — тег, как у Windows и macOS.
- **Q9, решение: по рекомендации.** В `app-e2e-linux.yml` actions — по тегу, как у остальных workflow и `prepare` (D2, задача 4.1). Закрепление по SHA — отдельная задача сразу для всех файлов `.github/` с правилом обновления, вне этого change; от решения код и дельта этого change не зависят. Дату согласия пользователя вносит задача 0.1.
