# CodeLab — инструкции для Claude Code

Обязательные правила репозитория — в `AGENTS.md` (подключён ниже). Вложенные `AGENTS.md` в пакетах и приложениях уточняют правила своих каталогов: перед изменением кода прочитай ближайший.

@AGENTS.md

## Команда субагентов (`.claude/agents/`)

| Агент | Зона | Пишет код |
|---|---|---|
| `codelab-architect` | OpenSpec changes, `docs/architecture/` | только `openspec/`, `docs/` |
| `acp-protocol-engineer` | `codelab_acp_protocol`, `codelab_acp_transports`, `codelab_acp_testing`, `codelab_agent_acp` | да |
| `agent-core-engineer` | `codelab_agent_core`, `codelab_agent_io`, `codelab_agent_mcp`, `codelab_setup`, `codelab_embedded`, `apps/codelab_agent` | да |
| `client-engineer` | `codelab_client_acp`, `codelab_client_core`, `codelab_client_io`, `apps/codelab_cli`, общий `codelab_process` (согласовать изменения с владельцами затронутых потребителей) | да |
| `desktop-engineer` | `apps/codelab_desktop`, `packages/flutter/codelab_ui` | да |
| `site-engineer` | `site/` (сайт на Astro), джоб `site` в CI, ветка сайта в `tool/ci/ci_scope.dart` | да |
| `ci-engineer` | `.github/workflows/`, `.github/actions/`, `.github/dependabot.yml`, `tool/ci/`, `tool/e2e/`, `tool/release/`, тесты сторожа про workflow и охват (джоб `site`, ветка сайта в `ci_scope.dart`/`affected.dart` и её тесты — `site-engineer`) | да |
| `docs-writer` | `README.md` и `doc/` пакетов и приложений, `docs/user/`, `docs/ops/`, новости сайта `site/src/content/news/` | только документацию |
| `check-runner` | проверки затронутого; полный `melos run check` — по просьбе | нет |
| `architecture-reviewer` | спецификации, границы, слои, паттерны, тесты, комментарии | нет |
| `acp-safety-reviewer` | безопасность, ACP, данные, состояние, наблюдаемость (§2, приоритеты 1–5) | нет |

Правила сторожа (`packages/dart/codelab_architecture_tests/test/support/rules.dart`, `pubspec_allowlist_test.dart`) правит тот инженер, чью границу меняет задача (корневой `AGENTS.md` §5: правило нового пакета добавляется вместе с пакетом).

## Команды
- `/change <задача>` — полный цикл: OpenSpec change → одобрение пользователя → реализация по `tasks.md` (TDD) → обновление затронутой документации (`docs-writer`) → проверка затронутого (§21) → двойное ревью → исправления.
- `/implement <change-id>` — реализовать или продолжить существующий change.
- `/codelab-review [change-id]` — check + двойное ревью текущей ветки (не путать со встроенной `/review` Claude Code).
- `/docs <путь | all>` — продуктовая документация пакета или приложения: `docs-writer` по стандарту skill `codelab-docs` → проверка фактов `architecture-reviewer` → исправления.
- `/check [скрипты]` — прогон проверок; без аргументов — полный `melos run check` (явная просьба пользователя).

## Процесс
- Задача, меняющая поведение, ACP-контракты, public API, persistence, security или архитектуру, начинается с `codelab-architect` (§17). Implementation-only правку можно сделать напрямую, но затем — `/codelab-review`.
- Метки задач в `tasks.md`: `[protocol]`, `[agent]`, `[client]`, `[desktop]`, `[site]`, `[ci]` — по ним выбирается исполнитель. Если меток нет (как в существующих changes), оркестратор определяет исполнителя по путям/пакетам задачи и таблице зон выше и показывает пользователю разбиение до старта.
- Красный тест коммитится отдельно до кода (TDD вложенных `AGENTS.md`), но коммит — только по явной просьбе: оркестратор на этой точке спрашивает пользователя, а не коммитит сам.
- Документация меняется вместе с кодом: изменение описанного в `README.md`/`doc/` пакета, `docs/user/` или `docs/ops/` обновляет документ в том же change (стандарт — `.claude/skills/codelab-docs/SKILL.md`). В `/change` и `/implement` это шаг 2а: оркестратор сверяет diff с документацией и передаёт затронутые документы `docs-writer`; при правке кода вне этих команд документацию обновляет тот, кто правит код.
- Все команды Dart/Flutter — через `fvm` (§20). `test:e2e:app:*` — только в `release/*` (§21).
- Не утверждать, что проверка прошла, если она не запускалась (§21).
- `git commit`, `push`, PR, merge и архивирование change — только по явной просьбе (§19, §22).

## Состав ревью

Для ревью ветки собери `git diff develop...HEAD`, `git diff --cached` и `git diff`.
Проверь `git status --short -uall` и отдельно изучи новые файлы задачи из
`git ls-files --others --exclude-standard`. Не включай посторонние изменения и содержимое секретов в отчёт.
Передавай один и тот же набор путей исполнителю проверок и обоим ревьюерам.
