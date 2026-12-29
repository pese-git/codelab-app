## Why

Этап 9 (веха M3, MVP) переключает CodeLab на Dart-агента по умолчанию и закрывает критерий вывода Python-агента ([матрица целей §6](../../../docs/architecture/proposals/agent-parity-goals.md#6-критерий-вывода-python-агента-и-переключения-по-умолчанию); [план этапа 9](../../../docs/architecture/proposals/dart-agent-and-clients/09-14-stage-9-switch-default.md); [дорожная карта §4.4](../../../docs/architecture/proposals/delivery-roadmap.md#44-m3--mvp)).

В начале этапа проверка 77 строк Must требовала ручной сверки. В матрице не хватало тестов и идентификаторов, профиль stdio указывал на Python-агента, а документация не объясняла перенос настроек и судьбу сессий. Итерации 1–3 добавили автоматическую проверку, обновили профиль и документацию. Для решения о M3 осталось подтвердить результаты на актуальной ночной серии и получить две подписи. См. [таблицу доказательств](#ворота-mvp-таблицы-доказательств).

## What Changes

- **9.1. Проверка доказательств** (`packages/dart/codelab_architecture_tests/test/parity_evidence_test.dart`, testing-quality «Проверка доказательств матрицы целей»):
  - разбирает таблицы §3 и §4.1 матрицы и извлекает доказательства строк Must: `acp/<id>`, `cli/<id>`, `core/<id>`, `app:<файл>` и пути файлов тестов;
  - **существование** проверяется в каждом прогоне сторожа: файл фикстуры, тест с именем `cli/<id>` или `core/<id>`, файл интеграционного теста app. После закрытия известных пробелов временный список `knownGaps` удалён (задача 4.0). Любое отсутствующее доказательство приводит к ошибке проверки;
  - **статус** проверяется только при заданном каталоге отчётов `CODELAB_PARITY_RESULTS`: `pass`, иначе `missing` / `not-run` / `failed` / `skipped` со строкой матрицы и источником.
- **Машинные отчёты** (testing-quality «Машинные отчёты прогонов»): при непустой `CODELAB_TEST_REPORT_DIR` Melos-скрипты тестов, e2e CLI, conformance и app-приёмки дополнительно пишут JSON-отчёт `--file-reporter json:<файл>`, а `conformance:embedded` — JUnit. Без переменной команды прежние.
- **`codelab test-scenario --junit <файл>`** (cli-scenario-driver «JUnit-отчёт test-scenario»): JUnit XML по фикстурам с `failure` и `skipped`. Аргументы агента в файл не попадают. Коды выхода и stdout прежние.
- **Ночная проверка в CI** (testing-quality «Ночная проверка доказательств в CI»): по `schedule` и `workflow_dispatch` каждый джоб матрицы публикует свой отчёт артефактом. Джоб `parity` собирает артефакты в `parity-results/`, пишет `meta.json` (коммит, запуск), прогоняет `parity_evidence_test` и публикует итог. На pull request и push джоб `parity` пропускается. Правка матрицы целей в pull request запускает `guard`, даже если больше ничего не изменено.
- **9.3. Встроенное описание stdio-агента** (agent-transports «Референсный профиль codelab-agent», MODIFIED): `codelabAgentStdioProfile` — `codelab-agent (stdio)`, `codelab-agent serve --stdio`. Оно же — единственный источник значений по умолчанию черновика «Add profile» (`ProfileDraft`). Отдельной встроенной строки stdio на странице «Connection» нет (design.md, D10; решение Q1). Профиль по умолчанию не меняется: в app и CLI это встроенный агент (change `add-app-settings-shell`, D5, D21).
- **9.2. Закрытие пробелов Must** — задачи итерации 2 в `tasks.md` по результатам первого отчёта 9.1 (задача 1.14). Каждая задача 9.2 — пара «тест → реализация» со ссылкой на строку Must. Строки K-02, R-08 и U-03 закрыл change `add-agent-builtin-slash-commands` (решение Q9).
- **9.5 и часть 9.7 — документация** (design.md, D12, D13):
  - пользовательская документация MVP в `docs/user/`: запуск из исходников, `config.yaml`, LiteLLM Proxy как `base_url`, ручной перенос настроек из `codelab.toml` по таблице §15.7, предупреждение о Python-сессиях;
  - архитектурные документы по чек-листу 9.7;
  - корневой `AGENTS.md` §5 приводится к итоговому составу пакетов.
- **9.8. Чек-лист Zed** — результаты ручной проверки и подпись ответственного за релиз приведены в [design.md](design.md#чек-лист-zed-98).
- **Ворота MVP** — отдельная последняя итерация (tasks.md, итерация 4). Она не блокирует итерации 1–3: три ночи CI подряд, три прогона Flutter-тестов на macOS в `release/<version>`, чек-лист Zed, подписи. Результаты приведены ниже.

**BREAKING:** нет для данных пользователя. `profiles.json` и `config.yaml` не меняются, профиль по умолчанию уже встроенный агент. Изменения, видимые пользователю:
- описание stdio-агента в коде и спецификации теперь называет `codelab-agent serve --stdio` вместо `codelab serve --stdio`;
- у `codelab test-scenario` новый флаг `--junit`.

## Не входит

- **9.4 — поставка** (`release.yml`, установщики, каналы U-29, подписанные `SHA256SUMS`). Это change `add-release-pipeline-and-installer`, веха M4. Вместе с ним в 9.7 входят инструкция установки и `docs/release/verify.md`.
- **Подписанные дистрибутивы app (D-16)** — change `add-signed-app-distributions`. **Политика конфиденциальности (D-18)** и **условия использования (D-29**, решение пользователя 2026-11-20), `PRIVACY.md`, `TERMS.md` и ссылки на них в README — change `add-app-legal-page` (архив `openspec/changes/archive/2026-11-20-add-app-legal-page/`; `dart-agent-and-clients` §12.7.7, §12.7.7а).
- **9.6 — онбординг** — сделан change `add-provider-setup-ui` (архив `2026-11-09`). Onboarding app (D-11) — отдельный change после `add-app-navigation-shell`.
- **9.9 — заморозка и удаление Python-агента, алиас `codelab serve`** — change `retire-python-agent`: по плану этапа 9 в его scope входят «заморозка, сроки удаления, алиасы команд». Заморозка входит в ворота MVP, поэтому итерация 4 этого change зависит от того, что `retire-python-agent` хотя бы опубликовал политику заморозки (design.md, D1; решение Q3). Политика — раздел [«Поддержка Python-агента»](../../../docs/user/migrating-from-python-agent.md#поддержка-python-агента); задача 4.4 закрывается итерацией 0 `retire-python-agent` и его внешним шагом E.1 (README Python-репозитория). Закрыто 2026-11-11: итерация 0 влита в `develop` коммитом `44e9b78e` (pese-git/codelab-app#274); баннер — [`f2e440cf`](https://github.com/pese-git/codelab-agent/commit/f2e440cf66a9a9cdc5027975156cde7a64abe232), ссылки на условия поддержки и `docs/user/` — [`d6bf0020`](https://github.com/pese-git/codelab-agent/commit/d6bf0020af2166a7b4abf6f44996b7068d930fef); описание репозитория на GitHub — «Заморожен: только исправления безопасности. CodeLab теперь — pese-git/codelab-app».
- **9.11 — решение о песочнице ОС (P-13)** — ADR вехи M4.
- **Смена `ui.mode` CLI по умолчанию** с `line` на `tui` — отдельный change (§12.2.1).
- **Новые строки матрицы и изменение приоритетов.** Матрица меняется только там, где это нужно для разбора: экранирование `|` в строке P-12, полные пути в строках R-23 и H-04 и правило доказательств в §1.4. По решению Q4 новых id не вводится. Исключение — решение Q10 (2026-11-10): `acp/mcp-prompt-command` убран из R-08, MCP prompts вынесены в строку Should E-24 (этап 9+).
- **Встроенные слэш-команды Dart-агента** (`/compact`, `/help`, `/mode`, `/model`, `/status`, ответ на неизвестную команду) — change `add-agent-builtin-slash-commands` (решение Q9, design.md). Строки K-02, R-08 и U-03 закрывает он; ворота MVP (итерация 4) ждут его merge.
- **Изменения ACP:** новых методов, полей, `_meta` и `_codelab/*` нет. Чек-лист Zed проверяет только стандартный ACP.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `testing-quality`:
  - ADDED — проверка доказательств матрицы целей (`parity_evidence_test`);
  - ADDED — машинные отчёты прогонов (`CODELAB_TEST_REPORT_DIR`);
  - ADDED — ночная проверка доказательств в CI (артефакты, джоб `parity`, `guard` на правку матрицы).
- `cli-scenario-driver` — ADDED: JUnit-отчёт `test-scenario --junit`.
- `agent-transports` — MODIFIED: «Референсный профиль codelab-agent» описывает `codelab-agent serve --stdio` и общий источник значений по умолчанию черновика профиля.

## Impact

- **Код:**
  - `packages/dart/codelab_architecture_tests/test/parity_evidence_test.dart` и `test/support/parity/` (разбор матрицы, чтение отчётов, свёртка статусов);
  - `tool/ci/ci_scope.dart` — правка матрицы запускает `guard`;
  - `.github/workflows/ci.yml` — артефакты отчётов и джоб `parity`;
  - корневой `pubspec.yaml` — `CODELAB_TEST_REPORT_DIR` в скриптах;
  - `apps/codelab_cli/lib/src/scenario/` и `cli_args.dart` — `--junit`;
  - `packages/dart/codelab_acp_transports/lib/src/transport_configs.dart` — `codelabAgentStdioProfile`;
  - `packages/dart/codelab_client_core/lib/src/connection/profile_draft.dart` — значения по умолчанию из описания;
  - тесты `apps/codelab_desktop`, которые сверяют описание.
- **Зависимости:** новых нет. `parity_evidence_test` читает JSON (`dart:convert`) и JUnit своего формата узким чтением без пакета `xml` (design.md, D6). Граф `README.md` не меняется. Нового правила сторожа в `rules.dart` нет (D15).
- **Данные пользователя:** не меняются. Сохранённые профили с `codelab serve` не переписываются (D11; решение Q2).
- **CI:** ночной прогон дольше на сбор артефактов и джоб `parity`. Ошибка `parity` прерывает зачётную серию по 4.1.
- **Документы:**
  - `09-14-stage-9-switch-default.md` (распределение 9.7 и 9.9 по changes, правило статусов 9.1);
  - `agent-parity-goals.md` (§1.4 — правило доказательств, P-12, R-23, ссылки на change в закрытых строках);
  - `delivery-roadmap.md` §4.4, §10.3;
  - `docs/architecture/testing.md`, `layers-and-dependencies.md`, `acp-boundary.md`, `permissions.md`, `platform-integration.md`, `technology-stack.md`;
  - корневой `AGENTS.md` §5, `README.md` («Начало работы» — ссылка на `docs/user/`);
  - новый каталог `docs/user/`.

## Ворота MVP: таблицы доказательств

**Решение о M3 открыто.** Для пункта 4.6 подтверждены условия 4–6. Условия 1–3 требуют итоговой сверки по 4.5. После неё владелец продукта и ответственный за релиз заполняют [таблицу подписей](#подписи).

### Критерий вывода Python-агента (матрица §6)

| № | Условие | Доказательство | Итог |
|---|---|---|---|
| 1 | Все 77 строк Must из §3 и §4.1 проходят | [Итоги сверки](#итоги-проверки-42-и-45) по 173 доказательствам, включая 19 для Desktop | Открыто. Локально 173/173 в каждой сверке. В итоговой сверке с третьей ночью все доказательства должны получить `pass` |
| 2 | Закрыты все 15 дефектов [§4.2](../../../docs/architecture/proposals/agent-parity-goals.md#42-исправить-а-не-перенести) | Соответствующие фикстуры и тесты матрицы. [Проверка Desktop](../clarify-desktop-parity-coverage/evidence/app/README.md) включает D-03 для DF-10 (переподключение) | Открыто. В итоговом отчёте 4.5 подтвердить `pass` по критериям DF-01–DF-15 |
| 3 | Desktop и CLI проходят проверки с Dart-агентом | [Три прогона Desktop](../clarify-desktop-parity-coverage/evidence/app/README.md) на `ecc714a2`. В [PR #667](https://github.com/pese-git/codelab-app/pull/667/checks) прошли `e2e-cli-dart` и `e2e-cli-embedded` | Открыто. Desktop прошёл 54/54 запуска. Подтвердить оба доказательства CLI U-06 по ночным отчётам |
| 4 | Совместимость с Zed | [Чек-лист](design.md#чек-лист-zed-98) и [журналы](evidence/zed/README.md) для Zed 1.27.0 stable и агента `003b4d4d` | Подтверждено. 11/11 шагов пройдены 10.11.2026, чек-лист подписан 11.11.2026 |
| 5 | Документация обновлена | [AGENTS.md](../../../AGENTS.md), [архитектура](../../../docs/architecture/), [запуск](../../../docs/user/run-from-source.md), [настройка и LiteLLM Proxy](../../../docs/user/configuration.md), [перенос настроек](../../../docs/user/migrating-from-python-agent.md) | Подтверждено. Задачи [итерации 3](tasks.md#3-документация-итерация-3-95-97) выполнены |
| 6 | Пользователи предупреждены о Python-сессиях | [Предупреждение в руководстве](../../../docs/user/README.md) и раздел [«Сессии Python-агента не переносятся»](../../../docs/user/migrating-from-python-agent.md#сессии-python-агента-не-переносятся) | Подтверждено по 3.4. Настройки переносятся вручную, история сессий не переносится |

### Три ночи подряд (`schedule`, ветка `develop`)

| № | Дата | Коммит | Запуск | Обязательные джобы, `parity` | Итог |
|---|---|---|---|---|---|
| 1 | 2026-11-22 | `cf7c2fad` | https://github.com/pese-git/codelab-app/actions/runs/45013491670 (попытка 1) | все 14 `success`, `parity` `success` | ✅ |
| 2 | 2026-11-23 | `c1161066` | https://github.com/pese-git/codelab-app/actions/runs/45167547895 (попытка 1) | все 14 `success`, `parity` `success` | ✅ |
| 3 | 2026-11-24 | `2eabe0ec` | https://github.com/pese-git/codelab-app/actions/runs/45401129101 (попытка 1) | все 14 `success`, `parity` `success` | ✅ |

Эта серия закрыла 4.1 в ноябре. В отчёте от 24 ноября нет девяти новых фикстур ACP для H-04. Для 4.5 нужна новая серия из трёх последовательных успешных запусков на `develop` по расписанию с `run_attempt=1`, включая `parity`. Красный, пропущенный или вручную перезапущенный запуск обнуляет счёт.

[Ночной запуск 19 декабря](https://github.com/pese-git/codelab-app/actions/runs/50467449070) завершился ошибкой до слияния [PR #667](https://github.com/pese-git/codelab-app/pull/667) в `734d3331`. Проверки PR и запуск по `push` в ночную серию не входят.

Счёт начат с первого зелёного `parity` после merge pull request #413 (задача 4.0). Ночь 2026-11-21 (https://github.com/pese-git/codelab-app/actions/runs/44895089449) красная и в счёт не входит. Отчёт третьей ночи — [`evidence/nightly/`](evidence/nightly/README.md): 173 доказательства 77 строк Must, `pass` 154, `deferred` 19 (только `app:`), прочих статусов нет.

### Исходная серия 4.2 на macOS (`release/0.1.1`)

| № | Коммит | macOS | `test:e2e:app:*` | `test:e2e:app:dart-agent` | `test:e2e:app:embedded` | Отчёты | Итог |
|---|---|---|---|---|---|---|---|
| 1 | `0cb0a630` | 27.0.1 arm64 | 16/16 | 38 прошли, 2 пропуска | 20 прошли, 20 пропусков | [run-1](evidence/app/run-1/app/) | ✅ |
| 2 | `0cb0a630` | 27.0.1 arm64 | 16/16 | 38 прошли, 2 пропуска | 20 прошли, 20 пропусков | [run-2](evidence/app/run-2/app/) | ✅ |
| 3 | `0cb0a630` | 27.0.1 arm64 | 16/16 | 38 прошли, 2 пропуска | 20 прошли, 20 пропусков | [run-3](evidence/app/run-3/app/) | ✅ |

Упавшие тесты не перезапускаются (`AGENTS.md` §21). Место хранения отчётов — по решению Q6 (design.md, D9).

### Итоги проверки 4.2 и 4.5

**Актуальная серия Desktop.** На `ecc714a2` в `release/0.1.1` прошли три последовательных прогона по 18 скриптов. В каждом прогоне у внешнего агента прошли 38 тестов, у встроенного — 27 с 11 предусмотренными пропусками. Все 19 доказательств Desktop прошли во всех девяти [сверках](../clarify-desktop-parity-coverage/evidence/app/README.md), включая D-03, D-04, P-05, R-12 и часть U-06 для приложения.

**Локальная сверка после исправлений H-04 и CLI U-06.** Один комплект локальных отчётов с исправлениями из [PR #667](https://github.com/pese-git/codelab-app/pull/667) проверен с каждым из трёх комплектов Desktop на `ecc714a2`. Каждый раз получено 173 `pass` из 173, без `deferred`. Для трёх фоновых фикстур H-04 допустимый пропуск определяется по источнику, имени и точной причине. В U-06 сценарий WebSocket с `--local-exec` выполнился в scripted, Dart и embedded.

**Итоговая сверка 4.5 ещё не проведена.** После третьей успешной ночи сохранить артефакт `parity-results` и метаданные серии отдельно от ноябрьских материалов. Из корня репозитория выполнить проверку для каждого комплекта Desktop, указав в `CODELAB_PARITY_RESULTS` каталог распакованного отчёта третьей ночи с `meta.json`.

```sh
(
  : "${CODELAB_PARITY_RESULTS:?Укажите каталог отчёта третьей ночи}"
  export CODELAB_PARITY_RESULTS
  for n in 1 2 3; do
    CODELAB_PARITY_APP_RESULTS="$PWD/openspec/changes/clarify-desktop-parity-coverage/evidence/app/run-$n/app" \
      fvm dart test packages/dart/codelab_architecture_tests/test/parity_evidence_test.dart -r expanded || exit 1
  done
)
```

Проверить, что все три запуска завершены, у каждого доказательства статус `pass`, а проверка утечек прошла. Сохранить вывод и ссылки на запуски для условий 1–3 и [пункта 3.3 связанного изменения](../clarify-desktop-parity-coverage/tasks.md).

### История предыдущих сверок

- 18 декабря 2026 года (UTC) на `c03a9f51` завершились два прогона, третий остановился на проверке палитры после Cmd+K. [Разбор и отчёты](evidence/app/README.md).
- 19 декабря на `0cb0a630` прошли [три прогона без повторов](evidence/app/progress.log). В каждом из них [сверка с 24 ноября](evidence/app/nightly-verdicts.txt) дала 167 `pass`, 5 `skipped` для Desktop и 1 `not-run` для H-04. [Сверка с 19 декабря](evidence/app/dec19-verdicts.txt) с локальной правкой H-04 дала 166 `pass` и 7 `skipped`, включая два пропуска CLI U-06.

### Подписи

Подпись под чек-листом Zed относится только к условию 4. Решение о M3 фиксируется отдельно после подтверждения всех шести условий.

| Роль | Решение | Имя | Дата |
|---|---|---|---|
| Владелец продукта | переключение по умолчанию | — | — |
| Ответственный за релиз | доказательства, сборка, чек-лист Zed | — | — |
