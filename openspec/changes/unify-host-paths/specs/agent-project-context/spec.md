## MODIFIED Requirements

### Requirement: Граница чтения файлов проекта
`ProjectFilesLoader` SHALL читать файлы с локальной файловой системы процесса агента через `BoundedEnv`, корень которого — корень своей области (D2):
- корень git-репозитория или `cwd` — для контекста;
- `<cwd>/.codelab/prompts` и `<cwd>/.codelab/agents` — для файлов проекта;
- `$CODELAB_HOME` — для файлов пользователя;
- для каталогов навыков — каждый корень навыков: `<уровень>/.codelab/skills` и `<уровень>/.agents/skills` на уровнях от `cwd` до корня git-репозитория (поиск корня — тот же, что у инструкций проекта; решение Q22), `$CODELAB_HOME/skills`, `~/.agents/skills` и каждый элемент `skills.extra_roots`; файлы навыка (`SKILL.md` и перечисление сопутствующих) — через `BoundedEnv` с корнем в реальном пути каталога навыка (capability `agent-skills`, «Корни навыков и согласие»).

Env сессии ACP (`AcpClientExecutionEnv`) для этих файлов НЕ SHALL использоваться. Путь, чей `realpath` вне корня области, SHALL отклоняться до чтения с диагностикой `outside_root`. Единственная операция вне границы — проверка существования записи `.git` у предков `cwd`, без чтения содержимого.

Файл контекста SHALL читаться не больше `contextMaxBytes + 1` байт средствами `dart:io` по каноническому пути, который вернул `BoundedEnv.realpath` корня области (D2, D5). Поэтому загрузчик SHALL требовать окружение с `PathResolver` (`LocalExecutionEnv`): без него файлы НЕ SHALL читаться, диагностика `unreadable`. После открытия файла загрузчик SHALL повторно проверять, что канонический путь не изменился и остался внутри корня и что это обычный файл; иначе файл НЕ SHALL читаться, диагностика `unreadable` или `outside_root`.

#### Scenario: Окружение без PathResolver
- **WHEN** `ProjectFilesLoader` получает окружение без `PathResolver`, а в `cwd` есть `AGENTS.md`
- **THEN** файл не читается, `ProjectFiles.context` пуст, есть диагностика `unreadable`

#### Scenario: Путь подменён после проверки
- **WHEN** между проверкой `realpath` и открытием `<cwd>/AGENTS.md` файл заменён symlink на файл вне корня (тест подменяет путь через точку внедрения загрузчика)
- **THEN** содержимое внешнего файла в `ProjectFiles.context` не попадает, есть диагностика `outside_root` или `unreadable`

#### Scenario: Symlink наружу
- **WHEN** `<cwd>/AGENTS.md` — symlink на файл вне корня репозитория
- **THEN** файл не читается, в промпте его содержимого нет, есть диагностика `outside_root` с путём

#### Scenario: Висячая ссылка в корне
- **WHEN** `<cwd>/AGENTS.md` — symlink на несуществующий файл (`stat` видит ссылку, `realpath` даёт `notFound`)
- **THEN** файл не читается, `ProjectFiles.context` пуст, есть одна диагностика `outside_root` с путём `<cwd>/AGENTS.md`: `BoundedEnv` отклоняет цель с неразрешимым `realpath`, а не проверяет её лексически (design.md change `unify-host-paths`, D6 «Ошибка `realpath`»; `project_context_loader_test.dart`, «the boundary of reading (D2)»)

#### Scenario: Чтение не идёт через клиента ACP
- **WHEN** ACP-клиент создаёт сессию в каталоге с `AGENTS.md`
- **THEN** до ответа `session/new` агент не отправляет клиенту `fs/read_text_file`, а системный промпт первого хода содержит правила файла

#### Scenario: Сопутствующий файл-ссылка наружу
- **WHEN** в каталоге навыка `$CODELAB_HOME/skills/notes` файл `ref.md` — symlink на `$CODELAB_HOME/config.yaml`
- **THEN** навык загружен, `ref.md` нет в списке его сопутствующих файлов, содержимое `config.yaml` не читалось
