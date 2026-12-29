# CodeLab в Codex и Claude Code

Открой корень репозитория на ветке с конфигурацией и начни новую сессию.
Для загрузки проектных настроек Codex нужен доверенный каталог. Запускать Claude Code
из Codex не требуется. [Инструкция для Claude Code](README-claude-team.md) остаётся актуальной.

## Как выбрать команду

| Задача | Codex | Claude Code |
|---|---|---|
| Спроектировать и реализовать изменение | `$codelab-change <задача>` | `/change` |
| Продолжить готовый change | `$codelab-implement <change-id> [номера задач]` | `/implement` |
| Проверить изменения и получить два ревью | `$codelab-review [change-id или фокус]` | `/codelab-review` |
| Запустить проверки | `$codelab-check guard conformance:agent` | `/check guard conformance:agent` |
| Подготовить документацию | `$codelab-write-docs apps/codelab_cli` | `/docs apps/codelab_cli` |

Явный вызов `$codelab-check` или `/check` без аргументов означает полный прогон.
Для обычной проверки ветки действуют правила [§21](AGENTS.md). При ревью учитываются и локальные правки.
Запрос ревью сам по себе не разрешает исправления, коммит или публикацию.

Для точечной правки руководств есть `$codelab-docs`, для сайта — `$codelab-site`.
Их общие стандарты и шаблоны лежат в [.claude/skills](.claude/skills/).

### OpenSpec

| Claude Code | Codex |
|---|---|
| `/opsx:explore` | `$openspec-explore` |
| `/opsx:new` | `$openspec-new-change` |
| `/opsx:continue` | `$openspec-continue-change` |
| `/opsx:ff` | `$openspec-ff-change` |
| `/opsx:apply` | `$openspec-apply-change` |
| `/opsx:verify` | `$openspec-verify-change` |
| `/opsx:sync` | `$openspec-sync-specs` |
| `/opsx:archive` | `$openspec-archive-change` |
| `/opsx:bulk-archive` | `$openspec-bulk-archive-change` |
| `/opsx:onboard` | `$openspec-onboard` |

Для процедур OpenSpec нужен CLI `openspec`. При обновлении сгенерированных навыков сверь эту таблицу
с каталогами обоих клиентов. В Codex при переходе к реализации используй процесс
`$codelab-implement`. Архивирование требует явной просьбы.

## Как устроены роли

[AGENTS.md](AGENTS.md) и ближайшие вложенные инструкции действуют для обоих клиентов.
[CLAUDE.md](CLAUDE.md) содержит таблицу ролей, назначения задач и состав ревью.
Пять процессов в [.agents/skills](.agents/skills/) читают тексты из [.claude/commands](.claude/commands/).
Остальные двенадцать навыков читают соответствующие стандарты и процедуры из `.claude/skills/`.
Эти каталоги нужны в одном checkout. Символьные ссылки и шаг генерации не требуются.

Каждой роли в [.claude/agents](.claude/agents/) соответствует одноимённый TOML в
[.codex/agents](.codex/agents/). Рабочую инструкцию и критерии отчёта правь в теле Markdown.
Модель и инструменты Claude из YAML относятся только к Claude Code. Роли Codex наследуют
настройки сеанса. Ограничения ролей на запись заданы инструкциями, границы доступа определяет среда.
Если роли недоступны, действуй по разделу «Работа в Codex» в AGENTS.md.

Параметр `project_doc_max_bytes` в [.codex/config.toml](.codex/config.toml) учитывает
длинные инструкции Desktop. Параметры доступа, провайдеры, ключи, плагины, хуки и MCP
остаются локальными. Проверь доступные серверы через `codex mcp list`.
Для навигации полезны CodeGraph и Dart MCP. При их отсутствии используй поиск по файлам,
FVM и тесты. Для проверки конкретного поведения интерфейса укажи, какие инструменты
были доступны и какие проверки удалось выполнить.

## Проверка установки

1. В новой сессии проверь наличие `$codelab-review` и `$openspec-explore`.
2. В Codex CLI с поддержкой `codex debug prompt-input` можно локально проверить загрузку
   ролей, навыков и конца раздела §22. Полный вывод может содержать личные настройки, не публикуй его.
3. В Claude Code проверь через `/agents` обе роли ревью и наличие проектных команд.
4. С настроенным FVM для короткой проверки запусти `$codelab-check guard` или `/check guard`.
