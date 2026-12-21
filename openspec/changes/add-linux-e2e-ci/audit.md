# Аудит Linux-приёмки на 2026-12-21

При первоначальном аудите проверена ветка `develop` на `78155f8e`. Источники — история Git, описания pull request, список запусков GitHub Actions и журналы девяти завершившихся заданий. Все десять запусков вызваны вручную. Во время первоначального аудита новые workflow не запускались.

## Прогоны до первоначального аудита

Длительность относится к заданию GitHub Actions. В трёх числовых столбцах указано количество файлов в журнале после `== Summary`. Прочерки означают отсутствие сводки.

| Запуск | Коммит | Мин:с | PASSED | FAILED | SKIPPED | Итог |
|---|---|---:|---:|---:|---:|---|
| [47572197490](https://github.com/pese-git/codelab-app/actions/runs/47572197490) | `40294f38` | 0:32 | — | — | — | Отменён |
| [47575485634](https://github.com/pese-git/codelab-app/actions/runs/47575485634) | `40294f38` | 23:47 | 1 | 23 | 0 | Первая полная сводка на develop |
| [47622286652](https://github.com/pese-git/codelab-app/actions/runs/47622286652) | `38d22f2d` | 5:25 | — | — | — | Openbox не запустился |
| [47622904979](https://github.com/pese-git/codelab-app/actions/runs/47622904979) | `494a63ed` | 24:46 | 1 | 23 | 0 | Openbox не устранил сбой |
| [47665469209](https://github.com/pese-git/codelab-app/actions/runs/47665469209) | `0ebbe6ad` | 23:58 | 1 | 23 | 0 | Диагностика GTK |
| [47668159886](https://github.com/pese-git/codelab-app/actions/runs/47668159886) | `30f82296` | 21:09 | 24 | 0 | 0 | Исправление с диагностикой и Openbox |
| [47670528125](https://github.com/pese-git/codelab-app/actions/runs/47670528125) | `8af08fd9` | 23:13 | 24 | 0 | 0 | Окончательный вариант без Openbox |
| [47677238349](https://github.com/pese-git/codelab-app/actions/runs/47677238349) | `c3e6be56` | 17:52 | 24 | 0 | 0 | После слияния #585 в develop |
| [47690428587](https://github.com/pese-git/codelab-app/actions/runs/47690428587) | `2c8f7606` | 16:52 | 24 | 0 | 0 | Общий скрипт проверки сводки (#592) |
| [47707089429](https://github.com/pese-git/codelab-app/actions/runs/47707089429) | `43675528` | 21:42 | 24 | 0 | 0 | Общий шаг подготовки (#595) |

## Базовая линия и исправление (3.1, 4.2–4.3, 5.1–5.4)

В [первом завершённом задании](https://github.com/pese-git/codelab-app/actions/runs/47575485634/job/145847712225) debug-сборка прошла. Хост Ubuntu 26.04.1 LTS использовал Flutter 3.47.0, Dart 3.13.0 из Flutter, clang 21.1.8 и CMake 4.5.1. Экран Xvfb на `:99` имел размер 1920×1080 и глубину 24, рендерер — llvmpipe (LLVM 22.1.2). Перед тестами `xdpyinfo` ответил. Сохранённый `XVFB_PID=6104` совпал с выводом `pgrep` в завершающем шаге, процесс оставался жив. Отдельного вывода `pgrep` перед тестами в журнале нет.

В каждом из 23 упавших файлов найдена одна и та же ошибка размера. При первом запросе `setContentSize` окно ещё не показано. GTK принял 1440×900, а область Flutter осталась 1280×720. [Диагностика](https://github.com/pese-git/codelab-app/actions/runs/47665469209) показала `mapped=0`. [PR #585](https://github.com/pese-git/codelab-app/pull/585) добавил показ такого окна после `gtk_window_resize` в debug-канале `linux/runner/my_application.cc`. В release канал исключён через `#ifndef NDEBUG`. В PR зафиксирован анализ `integration_test/`. Файлы тестов, код `lib/` и постоянное окружение CI для исправления менять не потребовалось.

| Подзадача | Файл в `integration_test/` | Результат первой сводки |
|---|---|---|
| 5.1.1 | `agents_modes_settings_flow_test.dart` | Сбой размера окна GTK |
| — | `agents_pane_flow_test.dart` | Прошёл |
| 5.1.2 | `command_palette_flow_test.dart` | Сбой размера окна GTK |
| 5.1.3 | `connection_profiles_flow_test.dart` | Сбой размера окна GTK |
| 5.1.4 | `embedded_provider_settings_flow_test.dart` | Сбой размера окна GTK |
| 5.1.5 | `fs_flow_test.dart` | Сбой размера окна GTK |
| 5.1.6 | `mcp_settings_flow_test.dart` | Сбой размера окна GTK |
| 5.1.7 | `multi_session_concurrency_flow_test.dart` | Сбой размера окна GTK |
| 5.1.8 | `onboarding_flow_test.dart` | Сбой размера окна GTK |
| 5.1.9 | `open_project_flow_test.dart` | Сбой размера окна GTK |
| 5.1.10 | `permission_flow_test.dart` | Сбой размера окна GTK |
| 5.1.11 | `plan_progress_checklist_flow_test.dart` | Сбой размера окна GTK |
| 5.1.12 | `prompt_queue_flow_test.dart` | Сбой размера окна GTK |
| 5.1.13 | `session_list_load_flow_test.dart` | Сбой размера окна GTK |
| 5.1.14 | `settings_appearance_flow_test.dart` | Сбой размера окна GTK |
| 5.1.15 | `settings_language_flow_test.dart` | Сбой размера окна GTK |
| 5.1.16 | `settings_legal_flow_test.dart` | Сбой размера окна GTK |
| 5.1.17 | `settings_navigation_flow_test.dart` | Сбой размера окна GTK |
| 5.1.18 | `skills_settings_flow_test.dart` | Сбой размера окна GTK |
| 5.1.19 | `stdio_connect_flow_test.dart` | Сбой размера окна GTK |
| 5.1.20 | `terminal_flow_test.dart` | Сбой размера окна GTK |
| 5.1.21 | `transcript_rendering_flow_test.dart` | Сбой размера окна GTK |
| 5.1.22 | `usage_display_flow_test.dart` | Сбой размера окна GTK |
| 5.1.23 | `usage_pane_flow_test.dart` | Сбой размера окна GTK |

В трёх последовательных успешных прогонах перед [PR #586](https://github.com/pese-git/codelab-app/pull/586) прошли все 24 файла, включая первый. Для этого сбоя не потребовались исключения для Linux, установка оконного менеджера или исправление приложения. Пропуск отдельных тестов внутри успешно завершившегося файла не равнозначен статусу `SKIPPED` файла.

## Проверка сводки (4.2)

В журнале 47575485634 есть аннотация `##[error]есть упавшие файлы app e2e` от проверки сводки. Там же есть `ScriptException` от Melos. Этот запуск не подтверждает случай с нулевым кодом Melos при наличии `FAILED`. Среди доступных сводок нет ни пустой, ни содержащей `SKIPPED`. Сбой запуска Openbox произошёл до тестов.

После [PR #592](https://github.com/pese-git/codelab-app/pull/592) проверка общая для всех платформ. На версии `78155f8e` для `tool/e2e/ci_run_app_e2e.sh` локально подставлялся вывод `fvm` без запуска приложения. Все семь случаев дали ожидаемый результат.

| Вход | Код Melos | Код шага |
|---|---:|---:|
| Один PASSED | 0 | 0 |
| FAILED для fs_flow_test.dart | 0 | 1 |
| Один PASSED и 23 SKIPPED | 0 | 1 |
| PASSED без маркера сводки | 0 | 1 |
| Пустая сводка | 0 | 1 |
| PASSED только до маркера | 0 | 1 |
| Один PASSED | 7 | 7 |

В каждом отрицательном случае скрипт вывел `::error::`. На момент аудита для 4.2 ещё требовались подтверждения на GitHub при нулевом коде Melos. В пакете `codelab_architecture_tests` команда `fvm dart test test/app_e2e_plan_test.dart test/ci_scope_test.dart` прошла 63 теста.

## Ограничения первоначального аудита

- 0.1 и 0.3. [PR #584](https://github.com/pese-git/codelab-app/pull/584) и [PR #585](https://github.com/pese-git/codelab-app/pull/585) прямо отмечают отсутствие записей согласия. [PR #587](https://github.com/pese-git/codelab-app/pull/587) изменил §21 позже. Дату исходного согласия по Q9 и запись о допуске к этапу 2 восстановить не удалось.
- 5.5. На `78155f8e` лимит задания составлял 120 минут. Самое долгое из первых двух успешных заданий заняло 23 мин 13 с. Удвоенное время с округлением вверх даёт 47 минут. Это расчёт по Q4, изменение workflow в аудит не входит.
- 6.2. [Правило 30070716](https://github.com/pese-git/codelab-app/rules/30070716) требует статус `app-e2e-linux`. Последний PR выпуска [#549](https://github.com/pese-git/codelab-app/pull/549) предшествует включению события в #586. Доказательства запуска на PR выпуска пока нет.

## Закрытие пунктов 0.1 и 0.3

2026-12-21 (Asia/Singapore) после [аудита в PR #686](https://github.com/pese-git/codelab-app/pull/686) владелец попросил закрыть оба пункта. Эта дата относится к решению о закрытии. Первичные записи предварительного согласия не найдены.

- **0.1 (Q9).** Вопрос о закреплении внешних actions решён для всех workflow в [PR #595](https://github.com/pese-git/codelab-app/pull/595). На `c29e8bab` проверены полные SHA у `actions/checkout` в Linux workflow, `dart-lang/setup-dart` и `actions/cache` в общем `prepare`. Дата первоначального согласия по Q9 остаётся неизвестной.
- **0.3 (D7).** Отсутствие записи о допуске к этапу 2 сохранено как ограничение исторического отчёта. Предварительное согласие на текст 7.4 или на диагностические прогоны в `feature/*` документально не подтверждено. Закрытие пункта не разрешает новые запуски. Для них нужна явная просьба пользователя по §21.

## Диагностика проверки сводки (4.2)

2026-12-21 по просьбе пользователя выполнены три ручных запуска на временной ветке (`74c897fe`). В каждом случае диагностический скрипт проверил код раннера и состав сводки (`expected_summary=confirmed`). После этого Melos вернул 0 (`melos_exit=0`). Штатный `tool/e2e/ci_run_app_e2e.sh` во всех трёх случаях завершил шаг с кодом 1 и нужной аннотацией.

| Запуск | Мин:с | Код раннера | Файлы после `== Summary` | Аннотация `::error::` |
|---|---:|---:|---|---|
| [50751877273](https://github.com/pese-git/codelab-app/actions/runs/50751877273) | 4:11 | 1 | FAILED `diagnostic_failure_test.dart` | `есть упавшие файлы app e2e (см. сводку выше)` |
| [50751883888](https://github.com/pese-git/codelab-app/actions/runs/50751883888) | 5:40 | 0 | SKIPPED `diagnostic_empty_test.dart`, PASSED `settings_navigation_flow_test.dart` | `1 файл(ов) не запустили ни одного теста (код 79, SKIPPED)` |
| [50751890518](https://github.com/pese-git/codelab-app/actions/runs/50751890518) | 3:50 | 0 | Пустая сводка при запуске в пустом каталоге | `ни один файл не прошёл (нулевой прогон)` |

Для первого опыта временный скрипт преобразовал ожидаемый код раннера 1 в 0 перед возвратом из Melos. Для второго на GitHub использованы один пустой и один настоящий файл по плану 4.2. Точное соотношение из сценария спецификации (23 SKIPPED и 1 PASSED) проверено локально на подставном выводе. Диагностический коммит в `feature/linux-e2e-acceptance` не входит.

## Лимит задания (5.5)

Первые два успешных задания 47668159886 и 47670528125 заняли 21:09 и 23:13. По Q4 удвоили время второго задания (получилось 46:26) и округлили вверх до 47 минут. В `a5cded76` лимит Linux-задания снижен со 120 до 47 минут.

## Контрольный прогон (4.3)

2026-12-21 [задание 156610578616 запуска 50751922296](https://github.com/pese-git/codelab-app/actions/runs/50751922296/job/156610578616) на `a5cded76` завершилось успешно за 17 мин 01 с. В сводке все 24 файла получили PASSED, строк FAILED и SKIPPED нет. Ошибок размера окна в журнале нет.

На Ubuntu 26.04.1 LTS использованы Flutter 3.47.0 с Dart 3.13.0, clang 21.1.8, CMake 4.5.1, Ninja 1.13.2 и GTK 3.24.52. Рендерер OpenGL — llvmpipe (LLVM 22.1.2, 256 бит).

Перед тестами сохранённый `XVFB_PID=3529` совпал с первым полем вывода `pgrep -a -x Xvfb`. Дисплей `:99` с экраном 1920×1080 и глубиной 24 бита ответил на `xdpyinfo`. После тестов `pgrep` показал тот же процесс, а проверка `kill -0` подтвердила `Xvfb alive (pid 3529)`.

Выполнены 24 из 25 задач. Открыт пункт 6.2 — подтверждение автоматического запуска на первом pull request из `release/*` в `master` после #586.
