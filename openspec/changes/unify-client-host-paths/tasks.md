Зависимость: начинать после этапа 1 change `unify-host-paths` (его задачи 1–3). Задачи 1.x и 2.x от него в коде не зависят, но приёмка 3.x без этапа 1 смысла не имеет. Влить СЛЕДУЕТ до итерации 5 change `add-file-tree-ignore-watch-follow` (его задачи 5.3–5.6, proposal.md, «Зависимость и порядок»).

Порядок: 1 → 2 → 3 → 4; раздел 5 (передан из этапа 2 `unify-host-paths`) — независимо от 1–3, до архивации (4.3). TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2, применяется и к клиентским пакетам по `CLAUDE.md`): пары «красный тест → реализация». Красный тест коммитится отдельно до кода, но только по явной просьбе пользователя. Ручная приёмка на Windows (3.x) — приёмочные ворота, а не цикл разработки.

Исполнители по меткам (таблица зон `CLAUDE.md`):
- `[client]` — `client-engineer`: `packages/dart/codelab_client_core`, `apps/codelab_cli`; правило сторожа kit (`codelab_architecture_tests`) тоже его: он меняет границу kit;
- `[desktop]` — `desktop-engineer`: `apps/codelab_desktop`; в разделах 1–3 только тесты и ручная приёмка, в разделе 5 — передача стиля хоста в `SkillsSettingsCubit`;
- `[agent]` — `agent-core-engineer`: мост `codelab_setup` (раздел 5);
- документация пакета — `docs-writer` (шаг 2а `/implement`), `docs/architecture/` — `codelab-architect`; задачи помечены меткой зоны пакета.

Все команды — через `fvm`.

## 1. Kit (spec acp-client-kit «Чтение папки проекта в границах рабочей папки», «Путь в детали строки инструмента по стилю cwd сессии»; spec workspace-architecture; design.md, D1–D4)

- [x] 1.1 `[client]` Красные тесты `packages/dart/codelab_client_core/test/files/project_files_rules_test.dart`, сценарии требования «Чтение папки проекта в границах рабочей папки»:
  - «Место вызова Windows внутри проекта»;
  - «Регистр и разделители Windows»;
  - «cwd сессии UNC»;
  - «Соседний каталог Windows»;
  - «Путь не внутри cwd Windows».

  Существующая группа `relativeToRoot` (в том числе «Место вызова через другой путь к той же папке», `..`, сам корень, пустая база, относительный путь) не меняется и должна остаться зелёной.
- [x] 1.2 `[client]` Красные тесты `packages/dart/codelab_client_core/test/transcript/tool_row_test.dart`, сценарии требования «Путь в детали строки инструмента по стилю cwd сессии»:
  - «Место вызова Windows в детали строки»;
  - «Путь из rawInput на Windows»;
  - «Путь ядра из rawInput показывается как есть»;
  - «Сырой путь вне cwd без исключения»;
  - «Относительный сырой путь при cwd POSIX».

  Существующие сценарии требования «Строка инструмента без сырого JSON» (например «Чтение диапазона внутри проекта») не меняются.
- [x] 1.3 `[client]` Красный тест сторожа, `packages/dart/codelab_architecture_tests`. Сценарии «package:path в kit вне файлов путей» и «path в зависимостях kit»:
  - сканер на временном пакете с правилом D4 (`exclude` с `lib/`): импорт из третьего файла — нарушение, из `lib/src/files/project_files_rules.dart` и `lib/src/transcript/tool_row.dart` — нет;
  - `kitAllowlist` содержит `path`.
- [x] 1.4 `[client]` Реализация 1.1–1.3:
  - `path: ^1.9.0` в `dependencies` kit (комментарий — change `unify-client-host-paths`, D4);
  - `kitAllowlist` += `path`; в `rules.dart` — `PackageRule('packages/dart/codelab_client_core', forbidden: ['package:path/'], exclude: ['lib/src/files/project_files_rules.dart', 'lib/src/transcript/tool_row.dart'], sealExclude: false)` с комментарием-ссылкой на D4;
  - в обоих файлах — `import 'package:path/path.dart' as p show posix, windows, Context;`;
  - `relativeToRoot` и `ToolRowFormatter._relative` выбирают `p.windows`/`p.posix` по `cwd` сессии (D1) и вызывают `relative` только после `isWithin` (D2);
  - doc-комментарии `relativeToRoot` и `_relative` — без «Windows-пути kit не разбирает», «почему / для чего / как» по-русски со ссылками на D1–D3.
- [ ] 1.5 `[client]` Четвёртая ветвь D2, требование «Буква диска в результате relative». Красные тесты в `project_files_rules_test.dart` и `tool_row_test.dart` по сценариям «Другой диск внутри cwd Windows», «Двоеточие в имени файла POSIX», «Сегмент-буква диска POSIX», затем реализация в `relativeToRoot` и `ToolRowFormatter._relative`: правило отказа по стилю контекста (Windows — `rootPrefix` или `:` в сегменте; POSIX — только сегмент `^[A-Za-z]:$`), комментарий со ссылкой на D2. Существующие тесты 1.1–1.2 остаются зелёными.

## 2. Потребители kit (`AGENTS.md` §21, п. 3: тесты пакетов, которые используют изменённые элементы)

- [x] 2.1 `[desktop]` Красные до 1.4, зелёные после неё: `apps/codelab_desktop/test/features/workbench/application/ui_mappers_test.dart` — строка ленты вызова `read` с местом `C:\proj\src\a.dart` при `cwd` `C:\proj` показывает деталь `src\a.dart`; `test/features/usage/application/usage_step_label_test.dart` — подпись шага расхода для того же вызова строится из `src\a.dart` (сценарий «Место вызова Windows в детали строки»). Код desktop не меняется: если тест не зеленеет после 1.4, это дефект маппера — отдельная задача `[desktop]` с тестом.
- [ ] 2.2 `[client]` Проверки (`AGENTS.md` §21):
  - `fvm dart format --set-exit-if-changed` изменённых файлов;
  - `fvm dart analyze` и тесты в `codelab_client_core`, `codelab_client_io`, `apps/codelab_cli`;
  - `melos run` `guard`, `web-compile`, `conformance:client`.

  Статус: открыто частично. Выполнены format, analyze и тесты `codelab_client_core`, `web-compile`, `conformance:client` (48 тестов, запуск напрямую). Не подтверждены: analyze и тесты `codelab_client_io` и `apps/codelab_cli`, `guard`. Полный `melos run check` не запускался (`AGENTS.md` §21: только по просьбе пользователя).
- [ ] 2.3 `[desktop]` Проверки `apps/codelab_desktop`: `fvm flutter analyze` и `fvm flutter test` для файлов 2.1.

  Статус: открыто — прогон не подтверждён; закрыть по факту запуска.

## 3. Ручная приёмка на Windows (пользователь; не `test:e2e:app:*`, они только в `release/*`)

Статус: открыто — ручную приёмку на Windows проводит пользователь, она ещё не выполнялась.

- [ ] 3.1 `[desktop]` Desktop со встроенным агентом, после этапа 1 `unify-host-paths`: строка инструмента `read`/`edit` показывает путь относительно проекта (`src\a.dart`). Код desktop не меняется. Если найден дефект путей desktop, это отдельная задача `[desktop]` с тестом. «Open file» и Following на Windows здесь не принимаются: их приёмка — итерация 5 `add-file-tree-ignore-watch-follow`, после этого change.
- [ ] 3.2 `[client]` CLI (`codelab` в каталоге проекта, встроенный агент): строка инструмента в ходе с `read` и `edit` показывает относительный путь.

## 4. Документация и архивация

Статус: открыто — документация внесена и ждёт проверки фактов (`architecture-reviewer`): `codelab_client_core` `doc/01-overview.md`, `doc/07-transcript.md`, `doc/13-ports-and-stores.md`; `codelab_setup` `README.md` и `doc/05-agent-extensions.md` (раздел 5); строка `docs/architecture/platform-integration.md` §11. После 1.5 сверить `doc/07` и `doc/13` с четвёртой ветвью D2 (буква диска в результате `relative`). 4.1 закрывается после проверки фактов.

- [ ] 4.1 `[client]` Документация:
  - `packages/dart/codelab_setup` `README.md`/`doc/` — реэкспорт `HostPaths` и `localHostPaths` (раздел 5; исполнитель и проверка — как ниже);
  - `packages/dart/codelab_client_core` `README.md`/`doc/` — место вызова и строка инструмента на Windows, если там описаны `relativeToRoot` или `ToolRowFormatter` (исполнитель — `docs-writer` по `.claude/skills/codelab-docs/SKILL.md`, проверка фактов — `architecture-reviewer`);
  - `docs/architecture/platform-integration.md` §11 — одна строка о явных контекстах `package:path` в kit (`codelab-architect`).
- [ ] 4.2 `[client]` `openspec validate unify-client-host-paths --strict`. Ревью: `architecture-reviewer` и `acp-safety-reviewer`.
- [ ] 4.3 `[client]` При архивации (только по просьбе пользователя):
  - `specs/workspace-architecture/spec.md` — если `unify-host-paths` или `align-cross-cutting-specs` архивированы раньше, перенести дельту поверх их текста требования «Автоматический сторож границ пакетов». Сохранить только правки этого change: строку kit с `path` и правилом импорта и два сценария. Иначе архивация откатит строку PKG-2 ядра из `unify-host-paths`;
  - `specs/acp-client-kit/spec.md` — если `add-file-tree-ignore-watch-follow` архивирован раньше и изменил (MODIFIED) требование «Чтение папки проекта в границах рабочей папки» (его открытый вопрос о членах порта `list(…, IgnoreStack)` и `watch`), перенести дельту поверх его текста. Сохранить только правки этого change: оговорку о `path`, правила `relativeToRoot` и пять сценариев Windows. Иначе архивация откатит члены порта.

## 5. Стиль хоста в `skillsListEdit` из desktop (design.md, D5; передано из этапа 2 `unify-host-paths`, его D6 «`skillsListEdit`: необязательный стиль», сценарий spec agent-configuration «Стиль skillsListEdit по умолчанию»)

Порядок внутри раздела: 5.1 → 5.2 → 5.3 → 5.4; связи по коду с разделами 1–3 нет. Проверки, документация и ревью раздела 4 (4.1, 4.2) охватывают и его; архивация 4.3 — после него.

- [x] 5.1 `[agent]` Красный тест моста `packages/dart/codelab_setup/test/`: тип `HostPaths` доступен из `package:codelab_setup/codelab_setup.dart`, `localHostPaths` — из `package:codelab_setup/io.dart`; `skillsListEdit(…, hostPaths: HostPaths.windows)` выдаёт согласие на `C:\skills` у недоверенного проекта как на абсолютный корень (с `HostPaths.posix` — по-прежнему отказ `SkillsListUntrustedProject`).
- [x] 5.2 `[agent]` Реализация 5.1: реэкспорт `HostPaths` (`show`) в основном бареле `codelab_setup` и `localHostPaths` в `io.dart`, doc-комментарий у реэкспорта — почему мост отдаёт стиль (D5). Решить судьбу умолчания `HostPaths.posix` у `skillsListEdit` (обязательный параметр или умолчание с пометкой «только web»; D5) и записать решение в design.md D5. Затем `fvm dart run melos run web-compile` и `guard`.
- [x] 5.3 `[desktop]` Красный тест `apps/codelab_desktop/test/features/settings/application/skills_settings_cubit_test.dart`: кубит, созданный с `hostPaths: HostPaths.windows`, при выдаче согласия на `skills.extra_roots` `C:\skills` у недоверенного проекта не показывает баннер отказа «относительный корень» и пишет правку (через фейковый `AgentConfigStore`); стиль передаётся в `skillsListEdit`. Идёт на любой ОС.
- [x] 5.4 `[desktop]` Реализация 5.3: `SkillsSettingsCubit` получает `HostPaths` конструктором; значение берётся один раз в composition root (`apps/codelab_desktop/lib/app/`, `localHostPaths` из `package:codelab_setup/io.dart`) и доходит до места создания кубита (`app_scope.dart`, `skills_page.dart`) без чтения ОС в application и presentation. Затем `fvm flutter analyze` и `fvm flutter test` для затронутых файлов; ручная приёмка на Windows — пункт в 3.1: выдача согласия на `C:\skills` из страницы навыков проходит.
