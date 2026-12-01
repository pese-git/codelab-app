Зависимость: начинать после этапа 1 change `unify-host-paths` (его задачи 1–3). Задачи 1.x от него в коде не зависят, но приёмка 2.x без этапа 1 смысла не имеет.

Порядок: 1 → 2 → 3. TDD (`packages/dart/codelab_agent_core/AGENTS.md` §2, применяется и к клиентским пакетам по `CLAUDE.md`): пары «красный тест → реализация». Красный тест коммитится отдельно до кода, но только по явной просьбе пользователя. Ручная приёмка на Windows (2.x) — приёмочные ворота, а не цикл разработки.

Исполнители:
- `[client]` — `client-engineer`;
- `[desktop]` — `desktop-engineer`, у него только ручная приёмка;
- правило сторожа kit правит `client-engineer`: он меняет границу kit (`CLAUDE.md`).

Все команды — через `fvm`.

## 1. Kit (spec acp-client-kit «Стиль путей места вызова по cwd сессии», «Результат relativeToRoot»; spec workspace-architecture; design.md, D1, D2)

- [ ] 1.1 `[client]` Красные тесты, `packages/dart/codelab_client_core/test/files/project_files_rules_test.dart` и `test/transcript/tool_row_test.dart`. Сценарии:
  - «Место вызова Windows внутри проекта»;
  - «Регистр и разделители Windows»;
  - «cwd сессии UNC»;
  - «Деталь строки инструмента на Windows»;
  - «POSIX без изменений»;
  - «Соседний каталог Windows»;
  - «Разделитель результата на Windows».
- [ ] 1.2 `[client]` Красный тест сторожа, `packages/dart/codelab_architecture_tests`. Сценарии «package:path в kit вне файлов путей» и «path в зависимостях kit»:
  - сканер на временном пакете с правилом D2: импорт из третьего файла — нарушение, из двух разрешённых — нет;
  - `kitAllowlist` содержит `path`.
- [ ] 1.3 `[client]` Реализация 1.1 и 1.2:
  - `path: ^1.9.0` в `dependencies` kit (комментарий — change `unify-client-host-paths`, D2);
  - `kitAllowlist` += `path`, правило в `rules.dart` с комментарием-ссылкой на D2;
  - `relativeToRoot` и `ToolRowFormatter._relative` выбирают `p.windows`/`p.posix` по `cwd` сессии;
  - doc-комментарий `relativeToRoot` — без «Windows-пути kit не разбирает», «почему / для чего / как» по-русски со ссылкой на D1.
- [ ] 1.4 `[client]` Проверки (`AGENTS.md` §21):
  - `fvm dart format --set-exit-if-changed` изменённых файлов;
  - `fvm dart analyze` и тесты в `codelab_client_core`, `codelab_client_io`, `apps/codelab_cli`;
  - `melos run` `guard`, `web-compile`, `conformance:client`.

## 2. Ручная приёмка на Windows (пользователь; не `test:e2e:app:*`, они только в `release/*`)

- [ ] 2.1 `[desktop]` Desktop со встроенным агентом, после этапа 1 `unify-host-paths`:
  - строка инструмента `read`/`edit` показывает путь относительно проекта (`src\a.dart`);
  - переход к месту вызова открывает файл в дереве проекта;
  - diff правки открывается с тем же путём.

  Код desktop не меняется. Если найден дефект путей desktop, это отдельная задача `[desktop]` с тестом Cubit.
- [ ] 2.2 `[client]` CLI (`codelab` в каталоге проекта, встроенный агент): строка инструмента в ходе с `read` и `edit` показывает относительный путь.

## 3. Документация и архивация

- [ ] 3.1 `[client]` `packages/dart/codelab_client_core` `README.md`/`doc/` — место вызова на Windows, если там описан `relativeToRoot` (исполнитель — `docs-writer` по `.claude/skills/codelab-docs/SKILL.md`, проверка фактов — `architecture-reviewer`). `docs/architecture/platform-integration.md` §11 — одна строка о явных контекстах `package:path` в kit (архитектор).
- [ ] 3.2 `[client]` `openspec validate unify-client-host-paths --strict`. Ревью: `architecture-reviewer` и `acp-safety-reviewer`.
- [ ] 3.3 `[client]` При архивации (только по просьбе пользователя): дельту `specs/workspace-architecture/spec.md` перенести поверх текста требования «Автоматический сторож границ пакетов», если `unify-host-paths` или `align-cross-cutting-specs` архивированы раньше. Сохранить только правки этого change: строку kit с `path` и правилом импорта и два сценария. Иначе архивация откатит строку PKG-2 ядра из `unify-host-paths`.
