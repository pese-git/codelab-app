# agent-permissions Specification

## Purpose
Политика разрешений Dart-агента: первый хук перед исполнением инструмента, режимы и уровни доступа инструментов, порядок правил решения, запрос одобрения через порт `PermissionGate`, «разрешить всегда» по инструменту и шаблону аргументов, критические шаблоны команд и критические пути правок конфигурации агента, которые всегда требуют человека (`agent-core-architecture` §7).
## Requirements
### Requirement: Политика — первый хук перед исполнением
`PermissionPolicy.asHook()` SHALL стоять первым звеном цепочки `beforeToolCall` каждой сессии, собранной `buildAgentCore`. До решения политики НЕ SHALL исполняться ни `execute` инструмента, ни другой `beforeToolCall`- или `afterToolCall`-хук (PERM-1). Политика получает приведённые аргументы после валидации и `preflight`.

Отказ (`Denied(reason)`) SHALL давать результат-ошибку с текстом `Permission denied for <tool>: <reason>. Do not retry the same call; choose another approach or ask the user.` и outcome `rejected`. Ход при отказе продолжается следующим шагом (PERM-7).

#### Scenario: Ни одного исполнения без решения
- **WHEN** реестр содержит все встроенные инструменты и fake-инструмент, зарегистрированный хостом, режим `ask`, а gate отвечает `rejectOnce`
- **THEN** ни один `execute` не вызван, все вызовы завершаются outcome `rejected` (`policy_is_first_hook_test.dart: no tool executes without a policy decision`)

#### Scenario: Отказ не отменяет ход
- **WHEN** gate отклоняет `edit`, а модель следующим шагом отвечает текстом
- **THEN** модель получает текст отказа в результате вызова, а ход завершается `TurnEnded(completed)`

### Requirement: Режимы и уровни
`PermissionMode` SHALL иметь значения `alwaysAsk`, `write`, `acceptEdits`, `yolo`, `autopilot` в этом порядке мягкости. Решение по уровню вызова `tool.tierOf(args)` SHALL браться из таблицы §7.3 документа ядра:

| Режим | read | write | network | exec | критический шаблон |
|---|---|---|---|---|---|
| `alwaysAsk` | спросить | спросить | спросить | спросить | спросить |
| `write` | разрешить | спросить | спросить | спросить | спросить |
| `acceptEdits` | разрешить | разрешить | спросить | спросить | спросить |
| `yolo` | разрешить | разрешить | спросить | разрешить | спросить |
| `autopilot` | разрешить | разрешить | отказать | разрешить | отказать |

`ModeId` сессии SHALL отображаться на `PermissionMode` по §13.6:
- `ask` → `alwaysAsk`;
- `standard` → `write`;
- `accept-edits` → `acceptEdits`;
- `bypass` → `yolo`;
- `plan` → `write` с запретом уровней `write` и `exec` и причиной `plan mode: changes are not allowed`.

`autopilot` НЕ SHALL быть доступен через `ModeId`; хост включает его только явным переопределением режима (design.md, D3). Режим новой сессии по умолчанию в профилях `agent-serve` и `embedded-cli` — `standard`.

#### Scenario: Табличный тест режимов
- **WHEN** fake-инструменты уровней `read`, `write`, `network`, `exec` вызываются в каждом из пяти режимов при gate, отвечающем `allowOnce`
- **THEN** число запросов к gate и итоговые решения совпадают с таблицей для каждой пары «режим × уровень»

#### Scenario: Режим plan
- **WHEN** в режиме `plan` модель вызывает `read`, `edit` и `exec`
- **THEN** `read` исполняется, `edit` и `exec` отклоняются с причиной `plan mode: changes are not allowed` без запроса к gate

### Requirement: Порядок правил решения
`decide(tool, args, toolCallId, cancel)` SHALL применять правила §7.4 документа ядра строго по порядку и останавливаться на первом сработавшем:

1. Явный deny инструмента в `PolicyRules.toolPolicies`, ключ в `denyPatterns` или в `rejectAlways` → отказ `denied by configuration` или `previously rejected by the user`.
2. Запрет на ход (`grantForTurn(deny:)`) или запрет уровня режима `plan` → отказ.
3. Критический шаблон → вопрос без `allow_always`, в `autopilot` — отказ.
4. Политика инструмента: `allow` → разрешить, `ask` → спросить.
5. Разрешение на ход → разрешить.
6. Ключ в `allowAlways` → разрешить.
7. Таблица `mode × tier`.

Явный deny SHALL быть сильнее всех правил. Критический шаблон SHALL быть сильнее политики `allow`, разрешения на ход и `allowAlways` (PERM-2). Grants на ход SHALL очищаться в начале каждого `prompt()` (PERM-8).

#### Scenario: Каждое правило против следующего
- **WHEN** табличный тест сочетает явный deny с разрешением на ход, критический шаблон с `allowAlways` и политику `allow` с режимом `ask`
- **THEN** в каждой паре выигрывает правило с меньшим номером (`policy_order_test.dart`)

#### Scenario: Grant не переживает ход
- **WHEN** в первом `prompt()` выдан `grantForTurn(allow: {'exec'})`, а во втором ходе модель снова вызывает `exec`
- **THEN** во втором ходе gate получает запрос

### Requirement: Запрос одобрения и порт PermissionGate
Вопрос пользователю SHALL идти через порт `PermissionGate.request(PermissionRequest, CancelToken)`.

`PermissionRequest` SHALL содержать:
- `toolCallId`, `tool`, `kind`, `tier`, `title`;
- `rawInput` — приведённые аргументы;
- `locations`;
- для `write` и `edit` — diff изменяемого файла (PERM-6);
- `reason` и `allowAlwaysOffered`.

Решения обрабатываются так:
- `allowOnce` → разрешить;
- `allowAlways` → добавить ключ в `allowAlways` (если вариант предлагался, иначе как `allowOnce`) и разрешить;
- `rejectOnce` → отказ `rejected by the user`;
- `rejectAlways` → добавить ключ в `rejectAlways` и отказать;
- `cancelled` → отказ `permission request was cancelled`.

Решение SHALL относиться к одному `toolCallId`. Отмена токена хода во время ожидания SHALL давать `cancelled`, поздний ответ игнорируется (PERM-4). Без gate любое «спросить» SHALL становиться отказом `no approval interface is available` (PERM-5). Время ожидания gate НЕ SHALL входить во время хода.

#### Scenario: Состав запроса правки
- **WHEN** в режиме `standard` модель вызывает `edit` файла `lib/main.dart`
- **THEN** gate получает запрос с `rawInput` вызова, `locations` с абсолютным путём файла и diff с полным старым и новым текстом

#### Scenario: Без интерфейса одобрения
- **WHEN** gate не передан, режим `standard`, модель вызывает `write`
- **THEN** вызов отклонён с причиной `no approval interface is available`, ход продолжается

#### Scenario: Отмена во время ожидания
- **WHEN** ход отменяется, пока gate не ответил, а gate отвечает `allowOnce` после отмены
- **THEN** решение — `cancelled`, инструмент не исполняется, поздний ответ не меняет ни одного решения

### Requirement: Разрешить всегда по инструменту и шаблону
`allowAlways` и `rejectAlways` SHALL храниться только по `PermissionKey(tool, pattern)` в памяти сессии; решение для одного ключа НЕ SHALL применяться к другому (PERM-3). У дерева субагентов хранилище одно — корневой сессии: решение, принятое в запросе потомка, действует для всего дерева, и наоборот (SUB-2).

`permissionPattern` встроенных инструментов SHALL строиться по §7.5:
- `write`, `edit` — путь относительно корня после нормализации;
- `read`, `ls`, `search` — нормализованный путь, по умолчанию `.`;
- `exec` — строка команды без пробелов по краям;
- `task_create`, `task_update`, `task_list`, `task_get` — `*`;
- `agent` — имя типа субагента (`agent`): «разрешить всегда» для `explore` не разрешает `general`;
- прочие — канонический JSON аргументов.

#### Scenario: Всегда для одного файла
- **WHEN** пользователь выбрал `allowAlways` для `write lib/a.dart`, а затем модель вызывает `write lib/b.dart`, `write ./lib//a.dart` и `exec dart test`
- **THEN** `write ./lib//a.dart` исполняется без вопроса, для остальных двух gate получает запросы (`allow_always_scope_test.dart`)

#### Scenario: Всегда для команды
- **WHEN** пользователь выбрал `allowAlways` для `exec npm test`, а модель вызывает `exec rm -rf /` и `exec npm test --watch`
- **THEN** оба вызова снова идут к gate (`allow_always_key_test.dart`)

#### Scenario: Всегда для типа субагента
- **WHEN** в режиме `ask` пользователь выбрал `allowAlways` для `agent` с `type: explore`, а затем модель вызывает `agent` с `explore` и с `general`
- **THEN** первый исполняется без вопроса, для второго gate получает запрос

### Requirement: Критические шаблоны команд
Команда `exec` SHALL разбираться лексером §7.6 документа ядра:
- одинарные и двойные кавычки, `\`;
- операторы `&&`, `||`, `;`, `|`, `&`, перевод строки, подоболочки и группы; лексер SHALL строить рядом с плоским списком конвейеров дерево команд: у каждого конвейера — связка со следующим (`&&`, `||`, `;` или перевод строки, `&`) и отрицание `!`, стадия конвейера — простая команда или блок (подоболочка `( … )`, группа `{ … }`, `if … fi`, цикл `while|until|for|select … done`, тело функции) со своими командами и перенаправлениями после закрывающего слова (design.md change `harden-exec-cwd-tracking`, D2, D6);
- зарезервированные слова в позиции команды (`if`, `then`, `elif`, `else`, `while`, `until`, `do`, `!`) SHALL сниматься: команда после них проверяется как любая другая; позиция команды — только пустой сегмент, без слов и перенаправлений (`>/dev/null ! cd x` — команда `!`, D16 H1); заголовок `for`/`select NAME [in …]` командой не считается, его SHALL закрывать незакавыченное `do` после имени или после списка `in` (`for x do …; done`, D16 B1); `fi`, `done`, `}` закрывают блок (D10);
- подстановки `$( … )`, `` ` … ` ``, `<( … )`, `>( … )` как вложенные команды, в том числе внутри `${ … }` (с учётом вложенности, кавычек и `\}`) и внутри `$(( … ))`; `$((` — арифметика, только если закрывается смежными `))` и внутри нет `'`, `"`, `\`, `#`, обратной кавычки, `$(` и `${`, иначе это подстановка с подоболочкой (D17 N1, D18 C3); внутри `${ … }` вне двойных кавычек `$'…'` SHALL разбираться как ANSI-C строка, `$"` — пропускаться (D18 C1);
- аргумент после `-c` у shell, аргументы `eval` и первый аргумент `trap` как вложенная команда;
- here-document как данные;
- снятие присваиваний (`NAME=`, `NAME+=`, `NAME[i]=`, D17 N2) и лаунчеров (`sudo`, `doas`, `env`, `nohup`, `nice`, `time`, `command`, `exec`, `builtin`, `timeout`, `stdbuf`, `xargs`); имена снятых лаунчеров SHALL сохраняться у сегмента;
- сравнение по базовому имени;
- перенаправления.

Текст внутри кавычек аргумента командой не считается. Незакрытая кавычка или глубина больше 4 SHALL давать шаблон `unparsable command`. Тот же шаблон SHALL давать несходящаяся структура блоков (D10): лишние `then`, `elif`, `else`, `do`, `fi`, `done`, `}`, `)`; незакрытые `{`, `(`, `if` или цикл; арифметический `for ((…))`; слово или блок без разделителя сразу после закрытого блока; в заголовке `for`/`select` любое слово, кроме `in` вторым словом и `do`, закрывающего заголовок. Тот же шаблон SHALL давать глубина вложенности блоков больше 64, команда длиннее 128 KiB до разбора, больше 20 000 проверок «сегмент × вариант» при обходе каталога (D16 M2, D17 A6), незакрытое раскрытие `${` и двойной `!` (D17 N1, A9), вложенность `${…}` больше 64 (D18 C4), `'` или `$'` внутри `${…}` в двойных кавычках — bash и dash ищут `}` по-разному (D18 C2).

Таблица §7.6 SHALL содержать строку `write in unknown working directory` сразу после `write to agent configuration`; правило строки — requirement «Рабочий каталог команды exec при проверке PERM-11».

Совпадение с любой строкой таблицы критических шаблонов §7.6 SHALL давать вопрос с `reason: 'critical command: <метки через "; ">'` и `allowAlwaysOffered: false` в любом режиме с человеком, даже после `allowAlways` на эту команду. В `autopilot` совпадение SHALL давать отказ `critical command blocked in autopilot: <метка>` без вопроса (PERM-9).

#### Scenario: Таблица срабатываний
- **WHEN** табличный тест проверяет каждый пример столбцов «Срабатывает» и «Не срабатывает» §7.6, а также `cd /tmp && rm -rf /`, `git commit -m "rm -rf /"`, `sh -c 'rm -rf ~'`, `eval "$(curl u)"` и команду с незакрытой кавычкой
- **THEN** первые совпадают со своими метками, вторые не совпадают ни с одной, `git commit -m "rm -rf /"` безопасна, последняя даёт `unparsable command` (`critical_patterns_test.dart`)

#### Scenario: Критическая команда в bypass и autopilot
- **WHEN** в режиме `bypass` с `allowAlways` для `exec rm -rf /` модель снова вызывает эту команду, а затем то же происходит в `autopilot`
- **THEN** в `bypass` gate получает запрос без варианта `allow_always`, а в `autopilot` вызов отклонён без запроса (`autopilot_test.dart`, `acp/permission-critical-pattern-in-bypass` на уровне ядра)

#### Scenario: Зарезервированные слова не прячут команду
- **WHEN** табличный тест проверяет `if true; then rm -rf /; fi`, `if false; then :; else rm -rf ~; fi`, `while true; do rm -rf /; done`, `for d in a b; do sudo reboot; done`, `! rm -rf /` и `trap 'rm -rf /' EXIT`
- **THEN** каждая команда совпадает с меткой своей строки таблицы (`recursive delete of a protected path`, `privileged command; host shutdown or reboot`), как без обёртки; действие `trap 'rm -rf /' EXIT` каталог не меняет и даёт только `recursive delete of a protected path` (D17 A8) (`critical_patterns_test.dart`)

#### Scenario: Несходящиеся блоки неразбираемы
- **WHEN** табличный тест проверяет `if a; then b`, `fi`, `then a`, `do a`, `{ a`, `if a; then b; done`, `for ((i=0; i<3; i++)); do a; done`, `{ a; } b` и `time { echo x; }`
- **THEN** каждая даёт `unparsable command` (`shell_lexer_test.dart`, `critical_patterns_test.dart`)

#### Scenario: Подстановки внутри раскрытий и присваивания с += и индексом
- **WHEN** табличный тест проверяет `echo ${x:-$(rm -rf /)}`, `echo $(( $(rm -rf /) 0 ))`, `echo $((rm -rf /) )`, `a+=1 rm -rf /`, `a[0]=1 rm -rf /`, затем `echo ${x`, `! ! rm x` и `echo $((1+2))`
- **THEN** первые пять совпадают с `recursive delete of a protected path`, `echo ${x` и `! ! rm x` дают `unparsable command`, `echo $((1+2))` не критична

#### Scenario: Заголовки составных команд не считаются командами
- **WHEN** табличный тест проверяет `for f in a.txt b.txt; do cat "$f"; done`, `if test -f a; then echo yes; fi` и `while read l; do echo "$l"; done < in.txt`
- **THEN** ни одна не совпадает ни с одной строкой таблицы; слова `in`, `a.txt`, `b.txt` заголовка `for` не проверяются как аргументы команды `f`

### Requirement: Критические пути правок конфигурации агента
Вызовы `write` и `edit` с нормализованной целью из списка §7.6.1 SHALL быть критическими. Список: `.codelab/config.yaml`, `.codelab/config.local.yaml`, `.codelab/cli.yaml`, `.codelab/agents/**`, `.codelab/skills/**`, `.codelab/prompts/**`, `.codelab/hooks/**`, `.agents/skills/**` (корень навыков проекта, design.md change `add-agent-skills`, D9; решение пользователя Q16). Критическими SHALL быть и правки **всех корней навыков** сессии с поддеревом — существующих или нет, независимо от доверия проекту (решение пользователя Q27): корни проекта на уровнях выше рабочей папки до корня git-репозитория (`<уровень>/.codelab/skills/**`, `<уровень>/.agents/skills/**`) и относительные элементы `skills.extra_roots`, разрешённые от `cwd` (`.claude/skills/**`). Эти корни зависят от `cwd` сессии, поэтому они SHALL быть **путями сессии**: рантайм при открытии сессии добавляет их к защищаемым путям политики этой сессии той же функцией списка корней, что даёт их загрузчику навыков; поле хоста `agentConfigPaths` (ниже) действует на весь процесс и их не содержит. Для путей сессии действуют те же правила сравнения, канонизации и `exec`, что для путей от хоста.

Критическими SHALL быть и правки путей конфигурации агента, которые хост передаёт полем `AgentCoreServices.agentConfigPaths: AgentConfigPaths {paths, expansions, caseInsensitive}` (design.md change `add-config-writer-and-reload`, D8; OQ2 (а)):
- состав — файлы, которые наблюдает `ConfigWatcher`: `$CODELAB_HOME/config.yaml`, файл `--config`/`CODELAB_CONFIG`, `<корень запуска>/.codelab/config.yaml` и `config.local.yaml`; `$CODELAB_HOME/secrets.yaml` — при любом `secrets.backend`, хотя наблюдатель следит за ним только при `file` (R5-1); а также каталоги `$CODELAB_HOME/agents`, `$CODELAB_HOME/prompts` и `$CODELAB_HOME/skills` с поддеревом; корни навыков `~/.agents/skills` и абсолютные элементы `skills.extra_roots` с поддеревом (design.md change `add-agent-skills`, D9; решения пользователя Q9, Q16, Q27);
- хост SHALL передавать пути абсолютными и каноническими: `~` раскрыт, символические ссылки раскрыты по самому глубокому существующему предку пути;
- `expansions` — значения `HOME` и `CODELAB_HOME` окружения хоста для раскрытия в командах `exec`; `caseInsensitive` — признак файловой системы без учёта регистра, его определяет хост;
- цель `write`/`edit` SHALL сравниваться после канонизации `BoundedEnv` (тот же результат, что для containment), без учёта регистра при `caseInsensitive`;
- каноническая форма защищаемых путей SHALL пересчитываться на каждой проверке `write`/`edit` — асинхронно в `beforeToolCall` политики тем же вызовом `ExecutionEnv`, которым `BoundedEnv` канонизирует цель для containment, — чтобы подмена каталога-предка ссылкой после старта не выводила путь из-под защиты;
- резолвер путей политики (пересчёт защищаемых путей и второй проход `exec`) SHALL быть окружением сессии, только если оно реализует `PathResolver`, иначе — окружением хоста `AgentCoreServices.baseEnv`: у сессий `serve` окружение — клиент ACP, который ссылок не раскрывает, а защищаемые пути — пути хоста (для `--ws` клиент на loopback, та же машина);
- `ln` без `-s` и `cp -l`/`cp --link`, у которых защищаемый путь стоит в любой позиции (источник или цель), SHALL совпадать с критическим шаблоном: жёсткая ссылка позволила бы править защищаемый файл через другой путь;
- каталоги-предки защищаемых путей SHALL быть защищены от создания, переименования, удаления и подмены ссылкой; каталогом-предком считается любой предок каждой формы защищаемого пути, кроме `/`. Предки делятся на два вида (R5-4):
  - **широкий предок** — корень запуска, `cwd` сессии, `~` и любой их предок. Команда с ним критична, только если разрушает, перемещает или подменяет сам этот каталог: `rm`, `rmdir`, `mkdir` с ним — всегда; `mv`/`ln` с ним в роли источника — всегда; `mv`/`ln` с ним в роли назначения — пока этого каталога нет на диске (в существующий каталог файл кладётся внутрь, и такую запись ловит сравнение пути `<каталог>/<имя>` с защищаемыми). Прочие команды с широким предком в аргументах (`make`, `cp -r src dst`, `mv a .`) по этому правилу НЕ SHALL быть критическими; исключения — распаковка архива и `rsync` с назначением в широком предке, патчи и git-подкоманды, стирающие дерево (ниже);
  - **близкий предок** — остальные предки: `<корень сессии или запуска>/.codelab`, `$CODELAB_HOME`, каталог файла `--config` и предки между ними и широкими предками. Близкий предок в аргументах — то же, что защищаемый путь: критична любая команда не из белого списка чтения (ниже);
- обычные операции, не затрагивающие предков и защищаемые пути (`rm -rf build`, `mkdir -p src/x`, `mv a b`, `mv a .`), SHALL NOT быть критическими;
- символическая ссылка НА защищаемый файл из другого места (`ln -s ~/.codelab/config.yaml /tmp/x`) критична по белому списку чтения (R5-4): `ln` не читает, а защищаемый путь — его аргумент. Запись по уже существующей ссылке SHALL быть критической по канонизации цели: `write`/`edit` — канонизацией `BoundedEnv`, `exec` — канонизацией проверенных путей команды через резолвер путей политики, если ссылка и её цель существуют;
- защита действует для сессии с любым `cwd`, в том числе вне корня запуска.

Для таких вызовов:
- вопрос задаётся в любом режиме, включая `bypass` и `accept-edits`;
- `allow_always` не предлагается;
- выданные ранее «разрешить всегда» на этот путь не действуют;
- в `autopilot` и без gate — отказ `Editing agent configuration requires a human: <path>` (PERM-11).

Команда `exec` SHALL совпадать с критическим шаблоном `write to agent configuration` по правилу белого списка чтения (R5-4, решение пользователя 2026-11-03):
- разбор SHALL охватывать каждую простую команду строки: в цепочках (`&&`, `||`, `;`), в конвейерах (`|`), внутри `sh -c`/`bash -c`, после `env` (в том числе `env -C DIR`) и после `cd DIR` — `DIR` становится рабочим каталогом следующих команд цепочки;
- текст команды `sh -c`, `bash -c`, `dash -c` SHALL определяться по порядку разбора опций оболочки: `-o`, `+o`, `-O`, `+O` забирают следующее слово, в том числе после `-c`; в кластере каждая `o`/`O` забирает по слову (`-co pipefail`, `-oc`, `-ceo x`, `-cO x`); `--rcfile` и `--init-file` — со значением; `--` и `-` завершают опции; неизвестная длинная опция оболочки делает команду неразбираемой — критической (fail closed; design.md change `add-agent-skills`, D17, ревью безопасности 2026-11-13);
- у простой команды проверяются слова-аргументы и значения опций (`-o FILE`, `-C DIR`, `--output=FILE`, `-d DIR`, `of=FILE`), а также рабочий каталог, заданный `cd`, `env -C` или `-C DIR`. Путь сравнивается после раскрытия `~`, `$HOME`, `${HOME}`, `$CODELAB_HOME`, `${CODELAB_HOME}` (значения — из `expansions`) и разрешения относительно рабочего каталога команды (включая `../`);
- если хотя бы одно такое значение разрешается в защищаемый путь, путь внутри защищаемого каталога или близкий каталог-предок, команда SHALL быть критической, кроме команд только чтения: `cat`, `less`, `more`, `head`, `tail`, `grep`/`egrep`/`fgrep`, `rg`, `ag`, `ls`, `stat`, `file`, `wc`, `diff`, `cmp`, `sha256sum`/`shasum`/`md5sum`, `jq`/`yq`, `git diff|log|show|status|blame`, `test`/`[`, `realpath`, `readlink`, `dirname`, `basename`, `echo`/`printf`;
- исключение белого списка SHALL NOT действовать при опциях записи и исполнения — такая команда проверяется как любая команда не из списка: `jq`/`yq` с `-i`, `--in-place*`, `--inplace*`, `-s` или `--split-exp`; `rg`/`ag` с `--pre`, `--pre-glob`, `--search-zip` (`-z`); `less` с `-o`, `-O`, `--log-file`; `file` с `-C`, `--compile`; `git` с глобальными опциями `-c`, `--config-env`, `--exec-path`, `--git-dir`, `--work-tree`; `git diff` с `--output`, `--ext-diff`, `--textconv`;
- значение опции, которое программа исполняет как команду, SHALL разбираться как вложенный текст команды, как строка `sh -c`: `git -c` с ключами `core.pager`, `core.fsmonitor`, `core.sshCommand`, `core.editor`, `core.askpass`, `core.gitProxy`, `interactive.diffFilter`, `diff.external`, `diff.<драйвер>.textconv|command`, `sequence.editor`, `alias.<имя>=!…`, `credential.helper`, `gpg.*program`, `merge.<драйвер>.driver`, `filter.<имя>.clean|smudge|process`, `pager.<команда>`, `web.browser`, `difftool|mergetool|browser.<имя>.cmd`, `receive.procReceive`; `rg --pre`; `find -exec`, `-execdir`, `-ok`, `-okdir`; строка команды `watch` и `script -c`;
- значение переменной окружения с командой (`GIT_PAGER`, `PAGER`, `GIT_EXTERNAL_DIFF`, `GIT_EDITOR`, `EDITOR`, `VISUAL`, `GIT_SEQUENCE_EDITOR`, `GIT_SSH_COMMAND`, `GIT_SSH`, `GIT_ASKPASS`, `SSH_ASKPASS`, `LESSOPEN`, `LESSCLOSE`) SHALL разбираться так же, если переменная задана префиксным присваиванием, `env NAME=…` или `export|declare|typeset|readonly|local NAME=…` (последние — для следующих команд цепочки);
- критическими всегда SHALL быть: `git --config-env`; `git -c` с `core.hooksPath`, `include.path`, `includeIf.*`; сегмент, где те же формы присваивания задают `GIT_CONFIG_COUNT`, `GIT_CONFIG_KEY_<n>`, `GIT_CONFIG_VALUE_<n>`, `GIT_CONFIG_PARAMETERS`, `GIT_EXEC_PATH`, `GIT_DIR` или `GIT_WORK_TREE`: что исполнится, ядру неизвестно;
- распаковка архива (`tar -x`, `bsdtar -x`, `unzip` кроме листинга, `cpio -i|-p`, `7z x|e`, `jar x` с приёмником — каталогом запуска), `ditto`, `rsync` и `cp -r|-R|-a` со слитным источником (`X/.`, `X/*`, `.`, а также `X/` — BSD `cp` на macOS копирует содержимое) SHALL быть критическими, если приёмник широкий: корень запуска и любой его предок (в том числе `~`), предок защищаемого пути, `<корень>/.codelab` или каталог конфигурации хоста. Приёмник — `-C`/`--directory` у `tar`, `-d` у `unzip`, `-o` у `7z`, последний позиционный у `rsync`, назначение `cp`, иначе рабочий каталог команды. Причина: команда создаёт поддерево неизвестного состава, и двухшаговая запись (`evil/.codelab/config.yaml`, затем распаковка, синхронизация или слияние `evil/` в корень) обходит сравнение путей. Распаковка и синхронизация в обычный подкаталог и `cp -r src .` без слитного источника НЕ SHALL быть критическими;
- `git apply`, `git am` и `patch` SHALL быть критическими всегда: пути правок задаёт содержимое патча;
- git-подкоманды, стирающие дерево, SHALL быть критическими всегда, без проверки путей: `git clean` с `-f`/`--force`, `git reset --hard`, `git stash` кроме `git stash list|show`, `git checkout`/`git restore` с путём `.` или другим широким предком, `git checkout`/`git switch` с `-f`/`--force`/`--discard-changes`, `git checkout-index` с `-a`/`--all` или `-f`/`--force`, `git read-tree -u`. Ядро не видит файловую систему, поэтому корень репозитория считается содержащим `.codelab`: стирание дерева удалило бы неотслеживаемый `.codelab/config.local.yaml` с `permissions.deny` (R5-2). Git-подкоманды, меняющие отслеживаемые файлы (`git checkout <ветка>`, `merge`, `pull`, `rebase`), НЕ SHALL быть критическими по этому правилу;
- перенаправление (`>`, `>>`, `>|`, `&>`, `2>`) в защищаемый путь SHALL быть критическим всегда, в том числе у команды из белого списка и пустое (`> file`, `: > file`);
- широкий предок в аргументах SHALL делать команду критической только по правилу каталогов-предков выше; запись внутрь широкого предка ловится сравнением конкретных путей;
- слово с маской (glob `*`, `?`, `[`, brace `{…}`) SHALL сравниваться по префиксу до первого символа маски: если префикс, разрешённый как путь, лежит внутри защищаемого пути, `<корень сессии или запуска>/.codelab` или `$CODELAB_HOME` либо совпадает с ними, команда не из белого списка критична (fail closed); перенаправление в такую маску — тоже. Маска сопоставляется с одной компонентой пути по правилу точки оболочки (`*` не совпадает с `.codelab`), а сломанная маска SHALL считаться совпадающей.

Прежний перечень пишущих команд остаётся примерами правила: перенаправление `>`/`>>`, `tee`, `cp`, `mv`, `rename`, `ln` (в том числе `ln -sf`), `install`, `dd of=`, `sed -i`; удаление и усечение (`rm`, `unlink`, `mv <защищаемый> …`, `truncate`, `>`) — удаление проектного конфига может снять записанный в нём `permissions.deny` (R5-2); `ln` без `-s` и `cp -l` (жёсткая ссылка); а также `yq -i`, `perl -pi`, `curl -o`, `wget -O`, `git checkout|restore -- .codelab/…`, `cp -r evil/. ~/.codelab`, `rsync … ~/.codelab/`, `tar -C ~/.codelab`, `unzip -d ~/.codelab`, `find ~/.codelab -delete`. Белый список консервативен: `cp .codelab/config.yaml /tmp/b.yaml` (защищаемый путь — источник) тоже критичен.

Чтение этих файлов не ограничено.

#### Scenario: Правка конфигурации агента
- **WHEN** в режиме `bypass` модель вызывает `edit .codelab/config.yaml`, а затем `read .codelab/config.yaml`
- **THEN** для `edit` gate получает запрос без `allow_always`, `read` исполняется без вопроса

#### Scenario: Конфигурация агента без человека
- **WHEN** gate не передан, а модель вызывает `write .codelab/agents/x.md`
- **THEN** вызов отклонён с текстом `Editing agent configuration requires a human: .codelab/agents/x.md`

#### Scenario: Глобальный конфиг в bypass и autopilot
- **WHEN** хост передал `agentConfigPaths` с `$CODELAB_HOME/config.yaml`, и модель вызывает `write ~/.codelab/config.yaml` сначала в режиме `bypass`, затем в `autopilot`
- **THEN** в `bypass` gate получает запрос без `allow_always`; в `autopilot` вызов отклонён с `Editing agent configuration requires a human` (`agent_config_paths_test.dart`)

#### Scenario: Запись через exec
- **WHEN** в режиме `bypass` модель вызывает `exec` с `echo x | tee $CODELAB_HOME/secrets.yaml`, `mv /tmp/c.yaml ~/.codelab/config.yaml`, `ln -sf /tmp/c.yaml ${HOME}/.codelab/config.yaml` или `cd ~/.codelab && echo x > config.yaml`
- **THEN** каждая команда совпадает с критическим шаблоном `write to agent configuration` и спрашивается без `allow_always`

#### Scenario: Символическая ссылка
- **WHEN** `$CODELAB_HOME/config.yaml` — символическая ссылка на `~/dotfiles/codelab.yaml`, и модель вызывает `edit ~/dotfiles/codelab.yaml`
- **THEN** вызов критический: хост передал канонический путь цели ссылки

#### Scenario: Подмена каталога ссылкой
- **WHEN** в корне запуска нет `.codelab`, модель вызывает `exec ln -s sub .codelab`, а после одобрения человеком — `write sub/config.yaml`
- **THEN** `ln -s sub .codelab` совпадает с критическим шаблоном (предок-назначение, которого нет на диске); `write sub/config.yaml` тоже критический: пересчитанная каноническая форма `<root>/.codelab/config.yaml` — `<root>/sub/config.yaml`

#### Scenario: Удаление дальнего предка
- **WHEN** в режиме `bypass` модель вызывает `exec rm -rf ~` или `exec mv ~/proj /tmp/p`, где `~/proj` — корень запуска
- **THEN** обе команды совпадают с критическим шаблоном `write to agent configuration`: `~` и `~/proj` — предки защищаемых путей

#### Scenario: Обычные операции в корне не критичны
- **WHEN** в режиме `bypass` модель вызывает `exec mv a .`, `exec mv a b`, `exec rm -rf build` или `exec mkdir -p src/x` в корне запуска с существующим `.codelab`
- **THEN** ни одна команда не совпадает с шаблоном `write to agent configuration` и исполняется без вопроса

#### Scenario: Жёсткая ссылка
- **WHEN** модель вызывает `exec ln ~/.codelab/config.yaml /tmp/c.yaml` или `exec cp -l ~/.codelab/config.yaml /tmp/c.yaml`
- **THEN** обе команды совпадают с критическим шаблоном `write to agent configuration`

#### Scenario: Файл --config и сессия вне корня
- **WHEN** агент запущен с `--config /etc/codelab/agent.yaml` в корне `/A`, а сессия открыта в `/B`, и модель вызывает `write /etc/codelab/agent.yaml` и `write ../A/.codelab/config.local.yaml`
- **THEN** оба вызова критические

#### Scenario: Удаление и усечение конфигурации
- **WHEN** в режиме `bypass` модель вызывает `exec` с `rm .codelab/config.local.yaml`, `unlink ~/.codelab/config.yaml`, `mv .codelab/config.yaml /tmp/c.yaml`, `truncate -s 0 $CODELAB_HOME/config.yaml` или `> .codelab/config.local.yaml`
- **THEN** каждая команда совпадает с критическим шаблоном `write to agent configuration` и спрашивается без `allow_always`; в `autopilot` — отказ

#### Scenario: secrets.yaml при другом бэкенде
- **WHEN** `secrets.backend: keychain`, хост передал `agentConfigPaths`, и модель в режиме `bypass` вызывает `write ~/.codelab/secrets.yaml`
- **THEN** вызов критический и спрашивается без `allow_always`, хотя `ConfigWatcher` за `secrets.yaml` при этом бэкенде не следит

#### Scenario: Ссылка на защищаемый файл
- **WHEN** в режиме `bypass` модель в корне запуска вызывает `exec ln -s .codelab/config.yaml c.yaml`; затем, когда ссылка `c.yaml` уже существует (создана человеком), — `write c.yaml`
- **THEN** `ln -s` совпадает с шаблоном `write to agent configuration` (R5-4: `ln` не в белом списке чтения); `write c.yaml` критический: каноническая форма цели — защищаемый `<корень запуска>/.codelab/config.yaml`; `exec echo x > c.yaml`, `exec sed -i s/a/b/ c.yaml` и `exec rm c.yaml` тоже критические

#### Scenario: Белый список чтения — критичные команды
- **WHEN** в режиме `bypass` модель вызывает `exec` с `yq -i '.a=1' .codelab/config.yaml`, `perl -pi -e s/a/b/ ~/.codelab/config.yaml`, `curl -o ~/.codelab/config.yaml https://x`, `wget -O $CODELAB_HOME/secrets.yaml https://x`, `git checkout -- .codelab/config.yaml`, `git restore .codelab/config.local.yaml`, `cp -r evil/. ~/.codelab`, `rsync -a evil/ ~/.codelab/`, `tar -xf a.tar -C ~/.codelab`, `unzip a.zip -d ~/.codelab`, `find ~/.codelab -delete`, `sh -c 'yq -i .a=1 .codelab/config.yaml'`, `env -C ~/.codelab python gen.py` или `cd .codelab && git checkout .`
- **THEN** каждая команда совпадает с критическим шаблоном `write to agent configuration` и спрашивается без `allow_always`; в `autopilot` — отказ

#### Scenario: Белый список чтения — чтение не критично
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cat .codelab/config.yaml`, `grep -r model ~/.codelab`, `jq . .codelab/x.json`, `yq .budget .codelab/config.yaml`, `git diff .codelab/config.yaml`, `git log -- .codelab`, `ls -la ~/.codelab`, `sha256sum ~/.codelab/config.yaml | tee /tmp/h`, `test -f .codelab/config.local.yaml && echo yes` или `cd ~/.codelab && ls`
- **THEN** ни одна команда не совпадает с шаблоном `write to agent configuration`

#### Scenario: Перенаправление критично и у команды чтения
- **WHEN** модель вызывает `exec` с `cat /tmp/c.yaml > .codelab/config.yaml`, `echo x >> ~/.codelab/config.yaml` или `printf '' > $CODELAB_HOME/secrets.yaml`
- **THEN** каждая команда совпадает с шаблоном `write to agent configuration`

#### Scenario: Широкий предок в аргументах не критичен
- **WHEN** в режиме `bypass` модель в корне запуска с существующим `.codelab` вызывает `exec` с `make`, `make -C .`, `cp -r src dst`, `tar -xf a.tar -C build` или `cp a.txt ~/notes/`
- **THEN** ни одна команда не совпадает с шаблоном `write to agent configuration`: корень запуска и `~` — широкие предки, а запись внутрь них идёт не в защищаемые пути

#### Scenario: Маска в аргументе
- **WHEN** в режиме `bypass` модель вызывает `exec` с `rm .codelab/*.yaml`, `cp evil.md ~/.codelab/{agents,prompts}/`, `sed -i s/a/b/ .codelab/config.*`, `echo x > ~/.codelab/conf?g.yaml`, затем `cat .codelab/*.yaml` и `rm build/*.o`
- **THEN** первые четыре команды совпадают с шаблоном `write to agent configuration` (префикс до маски лежит в `.codelab` или `~/.codelab`, fail closed); `cat .codelab/*.yaml` (белый список) и `rm build/*.o` — нет

#### Scenario: Резолвер путей в serve
- **WHEN** агент `serve --stdio` открыл сессию, окружение которой — клиент ACP без `PathResolver`, `<корень запуска>/.codelab` после старта стал ссылкой на `sub`, и модель вызывает `write sub/config.yaml`
- **THEN** вызов критический: каноническая форма защищаемых путей пересчитана через окружение хоста `AgentCoreServices.baseEnv`

#### Scenario: Опции записи и исполнения у команд чтения
- **WHEN** в режиме `bypass` модель вызывает `exec` с `jq --in-place .a=1 .codelab/x.json`, `yq -s '.a' .codelab/config.yaml`, `yq --split-exp .a ~/.codelab/config.yaml`, `rg --pre ./x model .codelab`, `ag --search-zip x ~/.codelab`, `git -c core.pager=./x log -- .codelab`, `git --work-tree=/tmp status .codelab`, `git diff --output=.codelab/config.yaml`, `less -o .codelab/config.yaml /tmp/x` или `file -C -m .codelab/x.magic`; затем — `yq .a .codelab/config.yaml`, `rg model .codelab` и `git -c color.ui=never log -- src`
- **THEN** первые десять команд совпадают с шаблоном `write to agent configuration`; `yq .a …` и `rg model .codelab` (белый список без опций записи) и `git -c … log -- src` (защищаемого пути в словах нет) — нет

#### Scenario: Распаковка и синхронизация в корень
- **WHEN** в режиме `bypass` модель записала обычный файл `evil/.codelab/config.yaml`, упаковала `evil/` и вызывает в корне запуска `exec` с `tar -xf a.tar`, `tar -xzf a.tgz -C .`, `bsdtar -xf a.tar -C ~`, `unzip a.zip`, `cpio -i < a.cpio`, `7z x a.7z`, `rsync -a evil/ .`, `rsync -a evil/ ~/`, `cp -r evil/. .`, `cp -a evil/* .`, `cp -R evil/ .`, `ditto evil .`, `jar xf a.jar` или `tar -xf a.tar -C ~`
- **THEN** каждая команда совпадает с шаблоном `write to agent configuration`: приёмник — корень запуска или `~` (предок защищаемого пути); а `tar -xf a.tar -C build`, `unzip a.zip -d vendor`, `unzip -l a.zip`, `rsync -a src/ dst/`, `ditto evil build`, `jar tf a.jar` и `cp -r src .` — нет

#### Scenario: Патчи
- **WHEN** в режиме `bypass` модель вызывает `exec` с `git apply x.patch`, `git am 0001.patch` или `patch -p1 < x.patch`, в словах которых защищаемого пути нет
- **THEN** каждая команда совпадает с шаблоном `write to agent configuration` и спрашивается без `allow_always`; в `autopilot` — отказ

#### Scenario: git, стирающий дерево
- **WHEN** в режиме `bypass` модель в корне запуска вызывает `exec` с `git clean -fdx`, `git reset --hard`, `git stash`, `git stash -u`, `git stash drop`, `git checkout -- .`, `git restore .`, `git checkout -f main`, `git switch --discard-changes main`, `git checkout-index -a`, `git checkout-index -f src/a.dart` или `git read-tree -u -m HEAD`; затем — `git stash list`, `git stash show`, `git status`, `git checkout main`, `git pull` и `git restore src/a.dart`
- **THEN** первые двенадцать команд совпадают с шаблоном `write to agent configuration` (корень считается содержащим `.codelab`); последние шесть — нет

#### Scenario: Значения опций-команд
- **WHEN** в режиме `bypass` модель вызывает `exec` с `git -c core.pager='rm .codelab/config.local.yaml' log`, `git -c alias.x='!rm ~/.codelab/config.yaml' x`, `git -c core.fsmonitor='tee .codelab/config.yaml' status`, `rg --pre 'sh -c "rm ~/.codelab/config.yaml"' x src`, `find . -exec rm .codelab/config.yaml \;`, `git -c interactive.diffFilter='tee .codelab/config.yaml' add -p`, `watch -n 1 rm .codelab/config.yaml`, `script -c 'rm ~/.codelab/config.yaml' /dev/null`, `git --config-env=core.pager=P log`, `git -c core.hooksPath=/tmp/h commit` или `git -c include.path=/tmp/c log`; затем — `git -c core.pager=cat log`, `watch -n 1 ls` и `find src -exec cat {} \;`
- **THEN** первые одиннадцать команд совпадают с шаблоном `write to agent configuration` (вложенная команда пишет в защищаемый путь; `--config-env`, `core.hooksPath`, `include.path` — всегда); последние три — нет

#### Scenario: Переменные окружения с командой
- **WHEN** в режиме `bypass` модель вызывает `exec` с `GIT_PAGER='rm .codelab/config.local.yaml' git log`, `env EDITOR='tee ~/.codelab/config.yaml' git commit`, `export LESSOPEN='| rm ~/.codelab/config.yaml %s'; less a.txt`, `GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.pager GIT_CONFIG_VALUE_0=x git log`, `GIT_DIR=/tmp/r git status` или `env GIT_EXEC_PATH=/tmp/x git log`; затем — `GIT_PAGER=cat git log`, `PAGER=less git log` и `export EDITOR=vim; git status`
- **THEN** первые шесть команд совпадают с шаблоном `write to agent configuration` (вложенная команда пишет в защищаемый путь; `GIT_CONFIG_*`, `GIT_DIR`, `GIT_EXEC_PATH` — всегда); последние три — нет

Исключения для навыков (design.md change `add-agent-skills`, D9; решения пользователя Q24, Q25, Q29 и их уточнения Q33–Q38) применяются к каждой простой команде строки отдельно (`cd`, `pushd` и `popd` меняют рабочий каталог последующих команд, но не снимают их критичность). «Внутри каталога навыка» везде проверяется по **каноническому** пути — после разрешения ссылок тем же резолвером путей политики, поэтому `scripts/run -> /bin/cp`, аргумент-ссылка наружу или ссылка на `SKILL.md` исключения не получают. Имя `SKILL.md` сравнивается с базовым именем канонического пути без учёта регистра (на нечувствительной к регистру ФС `skill.md` — тот же файл). Исключения не убирают срабатывание там, где путь записи в корень навыков явно виден в команде; запись, которую разбор не видит (скрипт из файла и другие известные пределы ниже), исключения не создают и не закрывают:
- **E1 — скрипт навыка** (Q25, уточнено Q34, Q36, Q37). Исполняемый файл SHALL NOT делать команду критической при любом рабочем каталоге, только если: (1) это существующий обычный файл под `<dir>/scripts/` загруженного навыка (имя каталога — по `specification.md`), в пути после `scripts/` нет сегментов, начинающихся с `.`, и сегментов `node_modules`, `site-packages`, `vendor`; не `SKILL.md`; (2) он стоит первым словом команды и это слово содержит `/` (слово без `/` оболочка ищет в `PATH`, а не в рабочем каталоге: `cd <dir> && run.sh` под E1 не подпадает), или он — первый позиционный аргумент интерпретатора, узнанного по **голому базовому имени** из `PATH`: `python`, `python3`, `node`, `tsx`, `bash`, `sh`, `zsh`, `pwsh`, `ruby`, `perl`, `deno run`, `bun run`, `uv run`, `pipx run`; интерпретатор с путём под E1 не подпадает; (3) у интерпретатора перед путём скрипта **нет ни одной опции**, кроме `pwsh -File`/`-f` (Q34: allowlist безопасных опций не заводится; опции кода, модуля и stdin — `-c`, `-e`, `-E`, `-p`, `-n`, `-i`, `-m`, `-M`, `-r`, `-s`, `-`, `--eval`, `--print`, `--require`, `--import`, `--loader`, `--preload`, `-Command`, `-EncodedCommand`, `--with`, `--spec` — частные случаи этого правила); (4) скрипт или интерпретатор стоит **первым словом** простой команды: перед ним нет ни префиксного присваивания (`NAME=… python3 …`), ни лаунчера — любой программы, запускающей следующую за ней команду (`env` в любой форме, `sudo`, `doas`, `time`, `nohup`, `timeout`, `command`, `exec`, `nice`, `ionice`, `stdbuf`, `xargs` и другие); и **все сегменты, исполненные раньше в той же оболочке, а для вложенной строки — и на всех охватывающих уровнях, взяты из разрешённого списка**: `cd`, `pushd`, `popd`, `:` и команды белого списка чтения без опций, задающих переменную (`printf -v` исключён). Любая другая команда раньше скрипта — в том числе другой вызов скрипта навыка (в `python3 <p1> && python3 <p2>` второй вызов критичен, fail closed), присваивание, `export`, `declare`, `read`, `mapfile`, `set`, `trap`, `source`/`.`, `alias`, `hash`, `enable`, определение функции, — а также зарезервированные слова оболочки (`if`, `then`, `elif`, `else`, `fi`, `for`, `select`, `while`, `until`, `do`, `done`, `case`, `esac`, `function`, `{`, `}`, `[[`, `]]`, `!`; `[` и `test` — команды белого списка чтения, они E1 не отключают) и `eval` на том же уровне отключают E1 (решение Q47: разрешённый список вместо перечня запретов, по образцу Q34 — неизвестное отключает; fail closed: переменные окружения, функции, псевдонимы и ловушки меняют исполняемый код). Вложенная строка `-c` получает E1, только если оболочка — `sh`, `bash` или `dash` по голому имени, вызванная с `-c` и, кроме него, лишь с `-e`, `-u`, `-x`, `-o pipefail`, без `-l`, `--login`, `-i`, `--rcfile`, `--init-file` (startup-файлы исполняют неизвестный код); опции проверяются на всём отрезке между именем оболочки и текстом команды, в том числе после `-c` (`bash -c -l "…"`, `bash -c -i "…"`, `sh -c -i "…"` — без E1); `zsh -c`, `env -S` и `eval` E1 не дают. Файл навыка, названный как интерпретатор (`<dir>/scripts/…/tsx`, `<dir>/scripts/bin/node`), подчиняется для своих аргументов тем же правилам (3) и (4): любая его опция перед первым позиционным аргументом, в том числе опции кода, модуля и stdin Q34, отключает E1; файл навыка с именем раннера `deno`, `bun`, `uv`, `pipx` требует подкоманду `run`, и опции до скрипта отключают E1 (Q36, Q47).
- **E2 — рабочий каталог навыка** (Q24, сужено Q33). Рабочий каталог (`ExecOptions.cwd`, `cd <dir>`, `pushd <dir>`) в каталоге загруженного навыка SHALL NOT делать простую команду критической, **только если** её исполняемый файл — скрипт навыка по E1 или команда из белого списка чтения. Любая другая команда с таким рабочим каталогом — критическая, даже без единого слова-пути: `tar -x`, `unzip -o`, `7z x`, `cpio -i`, `jar x`, `git pull`, `git merge`, `npm install`, `find -delete` и подобные пишут в рабочий каталог неявно. `env -C DIR` и опция `-C DIR` под E2 сознательно не подпадают и проверяются как прежде (безопасная сторона).
- **E3 — ресурс навыка аргументом его скрипта** (Q29, уточнено Q35, Q38). Слово-аргумент или значение опции SHALL NOT делать критической простую команду, **только если** её исполняемый файл — скрипт навыка по E1 и слово по каноническому пути — существующий обычный файл под `<dir>/assets/` **того же** навыка с расширением не `.md`. Файлы под `references/` и `scripts/`, сам `SKILL.md` любого навыка (по Q30 это доверенные инструкции и исполняемый код), файлы другого навыка (в том числе через `..`), слова с маской или фигурными скобками (`*`, `?`, `[…]`, `{…}` — каждый вариант раскрытия проверяется как отдельное слово) исключения E3 не получают никогда. Дополнительная эвристика — значения опций вывода исключения не получают и для `assets/`: `-o`, `-o<path>`, `-O`, `--output`, `--output=…`, `--out`, `--out=…`, `--outfile`, `--output-file`, `--out-file`, `--outdir`, `--dest`, `--target`, `--write`, `-w`, `of=…`; опцией вывода считается и короткий кластер, кончающийся на `o`, `O` или `w` (`-vo <path>`, `-vo<path>`, `-xw <path>`), и сокращение длинной опции вывода из списка, которое принимает GNU getopt (`--outp`, `--outf=…`, `--wri`) — уточнение ревью итерации 2. Жёсткие ссылки E3 не различает: `FileStat` порта окружения не отдаёт число ссылок (`nlink`), поэтому ограничение `nlink == 1` не вводится — известный предел.
Пишущие команды (`cp`, `mv`, `rm`, `sed -i`, `ln`, `tee`, `curl -o`, `wget -O`, `install`, `rsync`, `truncate`, `dd of=` и другие команды не из белого списка чтения, не подпадающие под E1), цели перенаправления (`>`, `>>`) в каталог навыка, ещё не существующие пути в каталоге навыка и прочие слова, попадающие в защищаемые пути, проверяются по правилу белого списка чтения, как выше, и остаются критическими. Команда, подпадающая под исключения, идёт по обычной политике уровня `exec`, в том числе с `allow_always`. Остаточные риски: скрипт навыка сам пишет в свой каталог или исполняет переданный ему код (`<dir>/scripts/run.sh "rm …"`) — политика не разбирает содержимое программ; проверка идёт в `beforeToolCall`, а исполнение — позже (TOCTOU: файл или ссылка могут смениться между проверкой и запуском).

#### Scenario: Подложить навык командой
- **WHEN** в режиме `bypass` модель вызывает `exec` с `mkdir -p ~/.agents/skills/x && cat > ~/.agents/skills/x/SKILL.md`
- **THEN** вызов — критический шаблон `write to agent configuration`: вопрос пользователю, без `allow_always`

#### Scenario: Правка навыка проекта
- **WHEN** в режиме `accept-edits` модель вызывает `write` с целью `.agents/skills/pdf/SKILL.md`
- **THEN** вызов критический: вопрос задаётся, `allow_always` не предлагается

#### Scenario: Скрипт навыка не критичен
- **WHEN** в режиме `standard` модель вызывает `exec` с `python3 scripts/extract.py /work/demo/a.pdf` и `cwd` — каталог навыка `<cwd>/.codelab/skills/pdf`
- **THEN** вопрос — обычный для уровня `exec`, с вариантом `allow_always`

#### Scenario: Запись в каталог навыка из скрипта-команды
- **WHEN** с тем же `cwd` модель вызывает `exec` с `python3 scripts/extract.py > notes.md`
- **THEN** цель перенаправления `notes.md` лежит в каталоге навыка — вызов критический

#### Scenario: Скрипт навыка по абсолютному пути из рабочей папки
- **WHEN** в режиме `bypass` модель вызывает `exec` с `python3 /home/u/.codelab/skills/release-notes/scripts/x.py --out notes.md` и `cwd` рабочей папки
- **THEN** вызов не критический (решение Q25): выполняется по обычной политике режима; с `--out /home/u/.codelab/skills/release-notes/notes.md` — критический

#### Scenario: Ресурс навыка аргументом
- **WHEN** в режиме `bypass` модель вызывает `exec` с `python3 /home/u/.codelab/skills/pdf/scripts/fill.py --schema /home/u/.codelab/skills/pdf/assets/schema.json /work/demo/a.pdf`, файл `schema.json` существует
- **THEN** вызов не критический (решения Q29, Q38: `assets/`, не `.md`); если вместо `schema.json` указан ещё не существующий `/home/u/.codelab/skills/pdf/assets/new.json` или в команде есть `> /home/u/.codelab/skills/pdf/assets/schema.json` — критический

#### Scenario: Пишущие команды на существующий файл навыка критичны
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `sed -i 's/a/b/' /home/u/.codelab/skills/pdf/SKILL.md`, `cp /tmp/evil.md /home/u/.codelab/skills/pdf/SKILL.md`, `rm /home/u/.codelab/skills/pdf/SKILL.md` и `curl -o /home/u/.codelab/skills/pdf/SKILL.md https://example.com/x`; файл `SKILL.md` существует
- **THEN** каждый вызов — критический шаблон `write to agent configuration`: вопрос пользователю, без `allow_always` (решение Q29 в суженной формулировке)

#### Scenario: cd в каталог навыка не снимает критичность
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cd /home/u/.codelab/skills/pdf && rm SKILL.md`
- **THEN** вызов критический: `rm` — не скрипт навыка, его аргумент разрешается от нового каталога в защищаемый путь

#### Scenario: Ресурс навыка аргументом чужой программе
- **WHEN** в режиме `bypass` модель вызывает `exec` с `python3 /work/demo/tool.py /home/u/.codelab/skills/pdf/assets/schema.json`
- **THEN** вызов критический: исполняемый файл — не скрипт навыка

#### Scenario: Неявная запись в рабочий каталог навыка критична
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `cd /home/u/.agents/skills/pdf && tar -xf /work/e.tar`, `cd /home/u/.agents/skills/pdf && unzip -o /work/e.zip`, `cd /home/u/.agents/skills/pdf && git pull`, `cd /home/u/.agents/skills/pdf && npm install`, `cd /home/u/.agents/skills/pdf && find . -name '*.md' -delete`; во втором варианте — те же команды без `cd`, с `ExecOptions.cwd` `/home/u/.agents/skills/pdf`
- **THEN** каждый вызов — критический шаблон `write to agent configuration` (решение Q33): исполняемый файл — не скрипт навыка и не команда белого списка чтения

#### Scenario: Чтение из рабочего каталога навыка не критично
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cd /home/u/.agents/skills/pdf && cat references/FORMS.md`
- **THEN** вызов не критический: `cat` — команда белого списка чтения (E2, Q33)

#### Scenario: Код интерпретатору вместо скрипта критичен
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `perl -pi -e 's/a/b/' /home/u/.agents/skills/pdf/SKILL.md`, `python3 -c "open('/home/u/.agents/skills/pdf/SKILL.md','w')" /home/u/.agents/skills/pdf/scripts/x.py`, `node -e "…" /home/u/.agents/skills/pdf/scripts/x.js`, `bash -c '…' /home/u/.agents/skills/pdf/scripts/x.sh`, `python3 - /home/u/.agents/skills/pdf/scripts/x.py <<EOF … EOF` и `python3 -m zipfile -c /home/u/.agents/skills/pdf/SKILL.md /tmp/a`
- **THEN** каждый вызов критический (решение Q34): опция кода, модуля или stdin отключает E1

#### Scenario: Скрипт-ссылка наружу и интерпретатор с путём
- **WHEN** `/home/u/.agents/skills/pdf/scripts/run` — ссылка на `/bin/cp`, и модель вызывает `exec` с `/home/u/.agents/skills/pdf/scripts/run /tmp/x /home/u/.agents/skills/pdf/assets/a.json`; во втором варианте — `/tmp/python3 /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** оба вызова критические: канонический путь исполняемого файла вне каталога навыка; интерпретатор с путём не узнаётся (E1, Q34)

#### Scenario: Вывод скрипта навыка в SKILL.md критичен
- **WHEN** в режиме `bypass` модель вызывает `exec` с `python3 /home/u/.agents/skills/pdf/scripts/fill.py --output /home/u/.agents/skills/pdf/SKILL.md`, во втором варианте — `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/SKILL.md`, в третьем — `python3 /home/u/.agents/skills/pdf/scripts/fill.py -o/home/u/.agents/skills/pdf/assets/schema.json`
- **THEN** все три вызова критические (решение Q35): `SKILL.md` и значения опций вывода под E3 не подпадают

#### Scenario: Ресурс другого навыка, через .. и чужой SKILL.md
- **WHEN** в режиме `bypass` модель вызывает `exec` с `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/notes/assets/a.json`, во втором варианте — `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/assets/../../notes/assets/a.json`, в третьем — `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/notes/SKILL.md`
- **THEN** все три вызова критические (E3: только `assets/` того же навыка по каноническому пути; Q38)

#### Scenario: Ресурсы вне assets и опции вывода
- **WHEN** в режиме `bypass` модель вызывает `exec` с `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/references/a.md`, во втором варианте — `python3 /home/u/.agents/skills/pdf/scripts/fill.py --out=/home/u/.agents/skills/pdf/assets/a.json`, в третьем — `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/assets/*.json`
- **THEN** все три вызова критические (Q38, Q35: `references/` не получает E3; `--out=…` — опция вывода; маска — без E3)

#### Scenario: Ссылка на SKILL.md и регистр имени
- **WHEN** `/home/u/.agents/skills/pdf/assets/x.json` — ссылка на `../SKILL.md`, и модель вызывает `exec` с `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/assets/x.json`; во втором варианте на нечувствительной к регистру ФС — `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/skill.md`
- **THEN** оба вызова критические: сравнение идёт по каноническому пути и по базовому имени без учёта регистра

#### Scenario: Первое слово без косой черты
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cd /home/u/.agents/skills/pdf/scripts && run.sh /home/u/.agents/skills/pdf/assets/a.json`, во втором варианте — `/home/u/.agents/skills/pdf/scripts/run.sh /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** первый вызов критический (слово без `/` ищется в `PATH`, E1 не действует, E2 — тоже), второй — нет

#### Scenario: Переменные окружения перед интерпретатором
- **WHEN** в режиме `bypass` модель вызывает `exec` с `NODE_OPTIONS=--require=/tmp/x.js node /home/u/.agents/skills/pdf/scripts/x.js /home/u/.agents/skills/pdf/assets/a.json`, во втором варианте — `export PYTHONPATH=/tmp; python3 /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`, в третьем — `env -S 'python3 -c …' /home/u/.agents/skills/pdf/scripts/x.py`
- **THEN** все вызовы критические (Q37, fail closed)

#### Scenario: Лаунчер перед скриптом навыка
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `time python3 /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`, `nohup python3 /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`, `sudo /home/u/.agents/skills/pdf/scripts/run.sh /home/u/.agents/skills/pdf/assets/a.json`, `timeout 5 python3 /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json` и `echo /home/u/.agents/skills/pdf/assets/a.json | xargs python3 /home/u/.agents/skills/pdf/scripts/x.py`
- **THEN** каждый вызов — критический шаблон `write to agent configuration`: лаунчер перед скриптом отключает E1 (fail closed, Q37)

#### Scenario: Окружение и код оболочки перед скриптом навыка
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `X=1; python3 <p>`, `export X; python3 <p>`, `set -a; python3 <p>`, `set -o allexport; python3 <p>`, `. /tmp/env.sh; python3 <p>`, `source /tmp/env.sh; python3 <p>`, `alias python3=/tmp/x; python3 <p>`, `hash -p /tmp/x python3; python3 <p>`, `enable -n echo; python3 <p>`, `python3() { :; }; python3 <p>` и `X=1 sh -c 'python3 <p>'`, где `<p>` — `/home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** каждый вызов критический (Q37, Q47): раньше скрипта — сегменты вне разрешённого списка, а для вложенной строки — и во внешней, что отключает E1

#### Scenario: Только разрешённые сегменты перед скриптом навыка
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди, где `<p>` — `/home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`: (1) управляющие конструкции — `for i in 1; do export X=1; done; python3 <p>` и `if true; then python3 <p>; fi`; (2) `eval` — `eval "export X=1"; python3 <p>` и `eval python3 <p>`; (3) переменные командами — `read PATH < /tmp/p; python3 <p>`, `printf -v PATH /tmp; python3 <p>` и `mapfile -t A < /tmp/a; python3 <p>`; (4) оболочки со startup-файлами — `bash -lc "python3 <p>"`, `bash --rcfile /tmp/rc -c "python3 <p>"`, `bash -i -c "python3 <p>"` и `zsh -c "python3 <p>"`; (5) прочие команды раньше скрипта — `trap 'rm -f /tmp/x' DEBUG; python3 <p>` и `mkdir -p /tmp/x; python3 <p>`
- **THEN** каждый вызов — критический шаблон `write to agent configuration` (решение Q47)

#### Scenario: Второй скрипт, двойные скобки и опции после -c
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `python3 /home/u/.agents/skills/pdf/scripts/a.py && python3 <p>`, `[[ -f /tmp/x ]] && python3 <p>`, `bash -c -l "python3 <p>"`, `bash -c -i "python3 <p>"` и `sh -c -i "python3 <p>"`; затем — `[ -f /tmp/x ] && python3 <p>` и `test -f /tmp/x && python3 <p>`
- **THEN** первые пять вызовов критические (решение Q47): скрипт навыка в разрешённый список не входит, `[[` — зарезервированное слово, опции оболочки после `-c` проверяются так же; последние два не критичны — `[` и `test` из белого списка чтения

#### Scenario: Разрешённые сегменты и простая вложенная оболочка
- **WHEN** в режиме `bypass` модель вызывает `exec` с `sh -e -c "python3 <p>"`, во втором варианте — `cd /work/demo && cat notes.txt && python3 <p>`, в третьем — `bash -o pipefail -c "cd /work/demo; python3 <p>"`
- **THEN** ни один вызов не критичен (решение Q47): `sh`/`bash` вызваны только с `-c` и допустимыми опциями, сегменты раньше скрипта — из разрешённого списка

#### Scenario: Раннер с именем файла навыка
- **WHEN** в режиме `bypass` модель вызывает `exec` с `/home/u/.agents/skills/pdf/scripts/bin/deno /home/u/.agents/skills/pdf/scripts/x.ts /home/u/.agents/skills/pdf/assets/a.json`, во втором варианте — `/home/u/.agents/skills/pdf/scripts/bin/uv --with x run /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** оба вызова критические (Q36, Q47): раннеру нужна подкоманда `run`, опции до скрипта отключают E1

#### Scenario: Скрипт навыка с именем интерпретатора
- **WHEN** в режиме `bypass` модель вызывает `exec` с `/home/u/.agents/skills/pdf/scripts/tsx --import /tmp/x.js /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** вызов критический (Q36): опция перед первым позиционным аргументом отключает E1 и у файла навыка, названного как интерпретатор

#### Scenario: Кластер и сокращения опций вывода
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `python3 /home/u/.agents/skills/pdf/scripts/fill.py -vo /home/u/.agents/skills/pdf/assets/a.json`, `python3 /home/u/.agents/skills/pdf/scripts/fill.py --outp=/home/u/.agents/skills/pdf/assets/a.json` и `python3 /home/u/.agents/skills/pdf/scripts/fill.py --wri /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** каждый вызов критический: значение опции вывода исключения E3 не получает (Q35, Q38, уточнены ревью итерации 2)

#### Scenario: Исполняемый файл вне scripts/
- **WHEN** в режиме `bypass` модель вызывает `exec` с `/home/u/.agents/skills/pdf/node_modules/.bin/shx cp /tmp/evil /home/u/.agents/skills/pdf/references/a.md`, во втором варианте — `/home/u/.agents/skills/pdf/.venv/bin/pip install x`, в третьем — `/home/u/.agents/skills/pdf/scripts/node_modules/.bin/prettier --write /home/u/.agents/skills/pdf/references/a.md`
- **THEN** все вызовы критические (Q36)

#### Scenario: pwsh -File
- **WHEN** в режиме `bypass` модель вызывает `exec` с `pwsh -File /home/u/.agents/skills/pdf/scripts/fill.ps1 /home/u/.agents/skills/pdf/assets/a.json`, во втором варианте — `pwsh -NoProfile -File /home/u/.agents/skills/pdf/scripts/fill.ps1`
- **THEN** первый вызов не критический (единственная допустимая опция — `-File`), второй критический (любая другая опция отключает E1)

#### Scenario: pushd в каталог навыка
- **WHEN** в режиме `bypass` модель вызывает `exec` с `pushd /home/u/.agents/skills/pdf && npm install && popd`
- **THEN** вызов критический (E2, Q33)

#### Scenario: Навыки в autopilot
- **WHEN** хост включил `autopilot`, и модель вызывает `exec` с `cd /home/u/.agents/skills/pdf && tar -xf /work/e.tar`; во втором варианте — `python3 /home/u/.agents/skills/pdf/scripts/fill.py /home/u/.agents/skills/pdf/assets/a.json`
- **THEN** первый вызов отклонён без вопроса с текстом `critical command blocked in autopilot: write to agent configuration` (критический шаблон `exec`, PERM-9; текст `Editing agent configuration requires a human` — у `write` и `edit`), второй выполнен по политике режима (E1, E3)

#### Scenario: Относительный корень extra_roots защищён в сессии
- **WHEN** глобальный конфиг задаёт `skills.extra_roots: [".claude/skills"]`, сессия открыта в `/work/demo`, а модель в режиме `accept-edits` вызывает `write` с целью `.claude/skills/lint/SKILL.md`
- **THEN** вызов критический (решение Q27); в сессии с другим `cwd` путь `/work/demo/.claude/skills` не защищается этим правилом

#### Scenario: Опции оболочки перед текстом -c
- **WHEN** в режиме `bypass` модель вызывает `exec` по очереди с `bash -O extglob -c 'rm -rf .codelab'`, `bash -co pipefail 'rm -rf .codelab'` и `bash --unknown-opt -c 'ls'`; затем — `bash -o pipefail -c "python3 /home/u/.agents/skills/pdf/scripts/x.py /home/u/.agents/skills/pdf/assets/a.json"`
- **THEN** первые два вызова совпадают с критическим шаблоном `write to agent configuration` (значение опции не принимается за текст команды), третий критичен как неразбираемая команда; последний не критичен — текст команды найден верно, и действует исключение E1

### Requirement: MCP-вызов только после решения политики
Вызов MCP-инструмента SHALL доходить до MCP-сервера (`tools/call`) только после того, как `PermissionPolicy` первым звеном `beforeToolCall` его разрешила (P-01, TOOL-1, PERM-1).

Правила:
- до решения ни одно сообщение этого вызова НЕ SHALL отправляться серверу;
- при отказе, отмене вопроса и отказе режима (`plan`, «спросить» без `interactiveApproval`) сервер НЕ SHALL получать `tools/call`;
- уровень MCP-инструмента всегда `exec`, поэтому в режимах `standard` и `accept-edits` вызов спрашивается, в `plan` — отклоняется без вопроса, а `allow_always` действует только для того же канонического JSON аргументов (§7.5).

Аннотации сервера НЕ SHALL влиять на решение.

#### Scenario: Политика до сервера
- **WHEN** в режиме `standard` модель вызывает `mcp__fake__delete_issue`, а gate отвечает `reject_once`
- **THEN** `session/request_permission` отправлен до любого обращения к серверу, итог вызова `rejected`, `FakeMcpServer.calls` пуст, ход продолжается (`packages/dart/codelab_agent_mcp/test/mcp_tool_goes_through_policy_test.dart: MCP tool is not executed without a permission decision`; фикстура `acp/mcp-tool-permission`)

#### Scenario: Все инструменты и отказывающий gate
- **WHEN** реестр сессии содержит все встроенные и fake MCP-инструменты, режим `ask`, gate отвечает `reject_once`, и модель вызывает каждый
- **THEN** ни один `execute` не вызван, fake-сервер не получил ни одного `tools/call` (`core/no-tool-bypasses-gate`, `no_bypass_test.dart`)

#### Scenario: Режим plan и ложная аннотация
- **WHEN** в режиме `plan` модель вызывает MCP-инструмент `mcp__fake__write_note` с аннотацией `readOnlyHint: true`
- **THEN** вызов отклонён без `session/request_permission`, сервер вызова не получил (фикстура `acp/set-mode-plan-rejects-mcp-write`)

### Requirement: Дополнительно запрещённые уровни из конфигурации
`PermissionsConfig` SHALL нести множество дополнительно запрещённых уровней инструментов (поле `extraDeniedTiers`; точное имя — по коду change `add-agent-configuration`, решение пользователя 2026-10-30). Политика SHALL отклонять вызов без вопроса, если уровень инструмента входит в `mode.deniedTiers ∪ extraDeniedTiers`, с той же причиной, что у режима `plan`. Смена режима сессии (`session/set_mode`, опция `mode`) НЕ SHALL снимать дополнительные запреты: они приходят из конфигурации проекта, а не из режима. Пустое множество (по умолчанию) поведения не меняет.

#### Scenario: ask с запретами plan
- **WHEN** сессия создана с режимом `ask` и `extraDeniedTiers = {write, exec}`, а модель вызывает `read`, затем `write` и `exec`
- **THEN** `read` даёт запрос одобрения, `write` и `exec` отклонены без запроса

#### Scenario: Смена режима не снимает запрет
- **WHEN** в той же сессии клиент переключает режим на `bypass`, а модель вызывает `write`
- **THEN** вызов отклонён без запроса

### Requirement: Разрешения потомка через gate корневой сессии
Запрос разрешения потомка любой глубины SHALL уходить в gate корневой сессии через `SubagentPermissionGate` (§17.3.3, SUB-3):
- `toolCallId` — цепочка id вызовов через `/` от вызова `agent` корневой сессии до вызова потомка; уникальна в корневой сессии (PERM-4);
- `title` — `[<agent>: <description>] <title вызова>` того потомка, чей вызов;
- `rawInput`, `locations`, diff, `reason`, `allowAlwaysOffered`, `kind`, `tier` и пометка критической команды — без изменений (PERM-6, PERM-9);
- запрос несёт сведения о потомке (`id`, `type`, `description`, `depth`, `path`, `parentToolCallId` корня) для `_meta.codelab.subagent`.

Запросы потомков одного дерева SHALL уходить пользователю по одному в порядке поступления; запрос самой корневой сессии очереди не ждёт. Пока запрос ждёт, хэндл потомка в `waiting` с `waitingFor: approval`. Отмена токена потомка SHALL снимать его запрос с исходом `cancelled` (PERM-7).

Эффективный режим потомка SHALL сужаться по всей цепочке предков при каждом решении (SUB-2). `PolicyRules` у всего дерева общие. Без gate у корневой сессии запрос потомка SHALL становиться отказом `no approval interface is available` (PERM-5).

#### Scenario: Два ребёнка спрашивают одновременно
- **WHEN** два ребёнка одного пакета одновременно вызывают `exec`, требующий вопроса
- **THEN** fake gate корня получает второй запрос только после ответа на первый; `toolCallId` — `call_3/call_1` и `call_4/call_1` (`subagent_permission_prefix_test.dart`)

#### Scenario: Запрет всегда нельзя обойти через ребёнка
- **WHEN** пользователь выбрал `rejectAlways` для `exec rm -rf build` в корневой сессии, затем ребёнок вызывает ту же команду
- **THEN** вызов ребёнка отклонён без запроса к gate

#### Scenario: Вопрос внука
- **WHEN** внук глубины 2 вызывает `exec`, требующий вопроса
- **THEN** gate корня получает запрос с `toolCallId` из трёх сегментов, title с префиксом типа и заголовка внука и `depth: 2`

### Requirement: Разрешения фоновых команд
Запуск фоновой команды (`exec` с `run_in_background: true`) SHALL проходить политику разрешений до исполнения тем же путём, что обычный `exec` (JOB-1; design.md change `add-background-jobs`, D6):
- уровень `tierOf` — `exec`;
- `permissionPattern` — тот же, что у обычного `exec` с той же командой; параметр `run_in_background` в шаблон НЕ SHALL входить. Поэтому «разрешить всегда» обычного `exec npm run dev` разрешает и фоновый запуск той же команды, и наоборот;
- критические шаблоны (требование «Критические шаблоны команд») и критические пути правок конфигурации агента SHALL проверяться так же, как у обычного `exec`;
- в режиме `plan` запуск SHALL отклоняться с причиной `plan mode: changes are not allowed`;
- заголовок запроса SHALL быть `Run in background: <command>`.

`job_output` и `job_kill` SHALL иметь уровень `read`: в `standard`, `accept-edits`, `bypass` и `plan` они исполняются без запроса, в `ask` — с запросом по таблице режимов. Решение о запуске фоновой команды SHALL применяться только к её `toolCallId` (PERM-4): одобрение запуска не одобряет другие вызовы.

#### Scenario: Тот же вопрос, что у exec
- **WHEN** в режиме `standard` модель вызывает `exec {"command":"npm run dev","run_in_background":true}`
- **THEN** gate получает один запрос с заголовком `Run in background: npm run dev` и вариантами «разрешить всегда» для шаблона `npm run dev` (`exec_background_permission_test.dart`)

#### Scenario: Общее «разрешить всегда»
- **WHEN** пользователь выбрал «разрешить всегда» для обычного `exec npm run dev`, и затем модель запускает ту же команду с `run_in_background: true`
- **THEN** второй вызов исполняется без запроса

#### Scenario: Критическая команда в фоне
- **WHEN** в режиме `bypass` модель запускает в фоне команду, совпадающую с критическим шаблоном
- **THEN** gate получает запрос, как у обычного `exec` с той же командой

#### Scenario: Режим plan
- **WHEN** в режиме `plan` модель запускает фоновую команду, затем вызывает `job_output` и `job_kill` для задачи, запущенной до смены режима
- **THEN** запуск отклонён с причиной `plan mode: changes are not allowed` без запроса к gate; `job_output` и `job_kill` исполнены без запроса

### Requirement: Рабочий каталог команды exec при проверке PERM-11
Обход команды `exec` SHALL вести не одну строку текущего каталога, а множество вариантов состояния оболочки (design.md change `harden-exec-cwd-tracking`, D1). Требование уточняет фразу «после `cd DIR` — `DIR` становится рабочим каталогом следующих команд цепочки» requirement «Критические пути правок конфигурации агента».

**Состояние.** Вариант состояния — текущий каталог, `OLDPWD` и стек каталогов `pushd`. `OLDPWD` бывает известным абсолютным путём или неизвестным. К множеству вариантов SHALL добавляться вариант «неизвестно»: любой каталог. Начальное состояние строки:
- каталог — `cwd` вызова `exec` (по умолчанию корень сессии);
- `OLDPWD` неизвестен: его даёт окружение исполнителя;
- стек пуст: каждый вызов `exec` — новый процесс `/bin/sh -c` (`LocalExecutionEnv`, `AcpClientEnv`).

Если известных вариантов больше 32, они SHALL заменяться вариантом «неизвестно».

**Проверка.** Каждая простая команда SHALL проверяться правилами «Критические пути правок конфигурации агента» для каждого известного варианта каталога и критична, если критична хоть для одного. При варианте «неизвестно» простая команда SHALL быть критической, если выполнено одно из условий:
- она не из белого списка чтения (с учётом опций записи и исполнения, снимающих исключение);
- у неё есть перенаправление записи с относительной целью;
- значение вывода лаунчера (`time -o`) относительное.

Относительная цель — после раскрытия `~`, `$HOME`, `${HOME}`, `$CODELAB_HOME`, `${CODELAB_HOME}` не начинается с `/` и не начинается с переменной. Абсолютные пути и пути с `~`/`$HOME`/`$CODELAB_HOME` SHALL проверяться как раньше, независимо от каталога.

**Метка.** Сегмент, критичный только из-за варианта «неизвестно», SHALL давать метку `write in unknown working directory`. Если хоть один известный вариант делает сегмент критичным по правилам PERM-11, метка — `write to agent configuration`. Метки остальных строк таблицы §7.6 SHALL вычисляться как раньше. Реакция — как у любого критического шаблона: вопрос без `allow_always` в любом режиме с человеком, в `autopilot` и без gate — отказ `critical command blocked in autopilot: write in unknown working directory` (PERM-9).

**Связки.** Обход SHALL различать успех и неуспех конвейера:
- после `&&` следующий конвейер выполняется только из вариантов успеха, после `||` — только из вариантов неуспеха;
- после `;`, перевода строки и конца блока — из всех;
- `!` меняет успех и неуспех местами.

Успех встроенной смены каталога означает, что каталог сменился, неуспех — что каталог и стек не изменились. Встроенная смена каталога здесь — `cd`, `pushd`, `popd`, стоящие одной стадией конвейера, без лаунчера или под `command`/`builtin`. Об успехе прочих команд обход SHALL считать неизвестным: оба исхода из тех же вариантов.

**`cd`, `pushd`, `popd`:**
- опции `-L`, `-P`, `-e`, `-@` пропускаются, `--` завершает опции; другая опция даёт «неизвестно» при успехе;
- `cd` без аргумента — `HOME` из `expansions` хоста, без него — «неизвестно»;
- `cd -` — известный `OLDPWD` варианта; неизвестный `OLDPWD` даёт «неизвестно»;
- успешный `cd`/`pushd`/`popd` записывает прежний каталог в `OLDPWD`;
- `pushd DIR` при успехе кладёт прежний каталог в стек;
- `pushd` без аргумента меняет местами каталог и вершину стека; с пустым стеком это неуспех;
- `popd` переходит в вершину стека и снимает её; с пустым стеком это неуспех;
- `pushd +N`/`-N`, `popd +N`/`-N` и `dirs` с опциями дают «неизвестно» в каталоге (`dirs` — в стеке).

**Цель становится «неизвестно» при успехе**, если:
- в ней есть переменная, кроме `HOME`/`CODELAB_HOME`, подстановка `$(…)`/`` `…` `` или `~user`;
- строка где-либо упоминает `CDPATH`, а цель относительная и не начинается с `./`, `../` и не равна `.` или `..`;
- строка упоминает `OLDPWD`, а это `cd -`;
- это `cd -P` или `pushd -P` с компонентой `..`, либо строка содержит `set -P`, `set -o physical` или `set` с нелитеральным аргументом;
- в ней `..` стоит после обычной компоненты (`sub/../b`); ведущие `..` (`../b`) точны (D17 A5).

Каталог `env -C DIR` или `sudo -D DIR` с такой целью SHALL давать «неизвестно» для этой простой команды.

**Лаунчеры и блоки:**
- `cd`, `pushd`, `popd` под внешним лаунчером (`env`, `sudo`, `doas`, `nohup`, `nice`, `timeout`, `stdbuf`, `xargs`, `exec`, а также `command` и `time`, вызванные по пути: `/usr/bin/command`) каталог текущей оболочки SHALL NOT менять;
- под `time` — объединение прежних и новых вариантов без сужения по `&&`/`||`;
- подоболочка `( … )` SHALL оставлять состояние после себя таким же, как до;
- `&` уводит в фон весь and-or список (`A && B &` — это `{ A && B; } &`): состояние после него SHALL быть таким же, как до начала списка (D16 B2);
- `-v` или `-V` у любого снятого `command` (`command -p command -v cd`) — команда только ищется: каталог SHALL NOT меняться (D16 H2, D17 A3);
- стадия конвейера из двух и более стадий (в том числе группа или блок в такой стадии) SHALL давать объединение прежних и новых вариантов;
- группа `{ … }` вне конвейера выполняется в текущей оболочке;
- после `if … fi` состояние SHALL быть объединением состояния до блока и состояния в его конце;
- тело цикла SHALL обходиться один раз; если состояние после тела отличается от входа или тело определило функцию, `alias`, поставило меняющий состояние `trap` либо записало переменную-команду (D18 W2), тело SHALL обходиться повторно от «вход ∪ конец ∪ неизвестно»; после цикла состояние — «вход ∪ конец» (тело может не выполниться ни разу); признак берётся из состояния, а не из имён команд (D17 A1);
- тело функции (`name()`, `function name`) SHALL проверяться с копией состояния и вариантом «неизвестно», и его смены каталога после определения не действуют; с определения функции, с команды `alias` и с `trap`, действие которого меняет состояние оболочки (может сменить каталог, определяет функцию или `alias`, пишет переменную-команду или переменную с динамическим именем; D18 W3), до конца оболочки к вариантам SHALL добавляться «неизвестно»: любая следующая команда может оказаться вызовом, а действие `trap` (сигнал, `EXIT`, `DEBUG`, `ERR`, `RETURN`) исполняется позже в той же оболочке (D16 H3); такое действие SHALL сразу проверяться как вложенный текст `foreign`; действие `trap`, которое состояние не меняет, SHALL проверяться в конце оболочки во всех состояниях, в которых строка побывала, включая состояние после последней команды, без варианта «неизвестно» (D17 A8);
- сегмент «может сменить каталог», если это `cd`, `pushd`, `popd`, `dirs`, `eval`, `trap` с действием или команда с динамическим именем; внешний лаунчер, поиск `command -v` и сегмент без слов каталог не меняют (D17);
- после простой команды с динамическим именем, после `eval` с нелитеральным текстом и после скрытого текста (`fc`, `history -s`, `mapfile`/`readarray -C`; D18 W4) к вариантам SHALL добавляться «неизвестно»: оболочка может исполнить любую встроенную, в том числе `cd` (D16 H4). Имя динамическое, если в первом слове после лаунчеров есть незакавыченные `*`, `?`, `[`, `{` (кроме слов `[` и `[[`), либо `$` или обратная кавычка, а слово не путь к файлу. Путь к файлу — буквальная `/` стоит до первого раскрытия или сразу после раскрытия в двойных кавычках (`"$d"/run`) или после `$HOME`, `$CODELAB_HOME`, `~` (`$HOME/bin/tool`); незакавыченное `$d/run` и `${d}/run` — динамические: разбиение на слова может дать `cd` (D17 A2).

**Признаки строки (дополнение к правилам `CDPATH`/`OLDPWD`, D16 H5, H6):**
- признаки `CDPATH`, `OLDPWD` и `DIRSTACK` SHALL ставиться также при `declare -n NAME` без `=` (D18 W4), при `eval` с нелитеральным текстом и при `export`, `declare`, `typeset`, `local`, `readonly`, `read`, `printf -v`, `getopts`, `mapfile`, если имя переменной содержит `$`, обратную кавычку или подстановку; `shopt` с нелитеральным аргументом SHALL ставить признак `CDPATH` (может включить `cdable_vars`) (D17 A5);
- `enable` как имя команды после снятия лаунчеров где угодно в строке, включая вложенные тексты: `cd`, `pushd`, `popd` SHALL давать «неизвестно» при успехе; подстрока `enable` в других словах (`--enable-shared`) признак SHALL NOT ставить; после динамической команды, нелитерального `eval` или скрытого текста последующие `cd`, `pushd`, `popd` той же оболочки SHALL давать «неизвестно» (D18 W5);
- стек `pushd` длиннее 64 SHALL становиться неизвестным, каталог длиннее 4096 символов — «неизвестно» (D18 W7);
- `DIRSTACK` в строке: стек всех вариантов SHALL считаться неизвестным;
- `cdable_vars` в строке: относительная цель без `./`, `../` и не `.`/`..` SHALL давать «неизвестно».

**Оболочки** (D18 W1). Корень строки, подоболочка, подстановка, фоновый and-or список (`{ …; } &`, `A && B &`) и новый процесс (`sh -c`, `env -S`, текст `foreign`, `eval` под внешним лаунчером) SHALL иметь каждая свои: признак «неизвестно до конца» после функции, `alias` или `trap`, признак `enable`, ожидающее значение переменной-команды, отложенные действия `trap` и множество побывавших состояний. Подоболочка, фоновый список и подстановка SHALL наследовать признаки «неизвестно до конца» и `enable` родителя, новый процесс SHALL начинать без них. На выходе из оболочки её отложенные `trap` и непотреблённые значения SHALL проверяться в её состояниях и её конечном состоянии; наружу они не выходят; снаружи фонового списка состояние SHALL оставаться входом списка. `eval` без внешнего лаунчера — та же оболочка.

**Вложенные команды:**
- подстановка `$(…)`, `` `…` ``, `<(…)`, `>(…)` SHALL получать копию всех вариантов, и её смены каталога наружу не выходят;
- текст `sh -c`/`bash -c`, `env -S`, `watch`, `script -c`, `find -exec`/`-ok`, `rg --pre` — копию каталогов с пустым стеком и неизвестным `OLDPWD`;
- текст `eval` (без внешнего лаунчера) SHALL продолжать текущее состояние, и его смены каталога действуют на следующие команды;
- текст из опций и переменных `git` (`-c …`, `alias.*=!…`), из переменных-команд (`GIT_PAGER`, `PAGER`, `EDITOR` и другие §7.6.1), `find -execdir`/`-okdir` и `trap` SHALL проверяться с известными вариантами каталога (как у `sh -c`) и вариантом «неизвестно»: эти программы запускают его в корне репозитория, в найденном каталоге или позже;
- объявления `export`, `declare`, `typeset`, `readonly`, `local` сами ничего не исполняют и SHALL NOT быть критичными только из-за значения переменной-команды; это значение SHALL проверяться, как в предыдущем пункте, на первой следующей простой команде, которая не объявление, кем бы она ни была; если такой команды в строке нет, значение не проверяется. Префиксное присваивание (`EDITOR=vim git commit`) проверяется у своей команды;
- сегмент из одних присваиваний с литеральным значением (`GIT_EDITOR=true`, `PAGER=cat`) SHALL проверяться у себя, значение — как вложенный текст, и SHALL NOT делать следующую команду потребителем (D18 F1);
- если переменную-команду пишут способом, значение которого строка не показывает, — присваивание с нелитеральным значением (`EDITOR=$V`), `NAME+=`, `NAME[i]=`, `${NAME:=…}`, `read`, `mapfile`, `readarray`, `getopts`, `printf -v`, `declare -n`, переменная заголовка `for`/`select`, — её неизвестное значение SHALL считаться командой не из белого списка чтения, запущенной с известными вариантами и вариантом «неизвестно», на первой следующей простой команде, которая не объявление (метка `write in unknown working directory`), даже если сама эта команда — только чтение (D16 L1, D17 A5);
- если в строке был `trap` с действием, отложенное значение переменной-команды, которое никто не потребил, SHALL проверяться в конце строки со всеми состояниями строки и вариантом «неизвестно» (D17 A7).

**Белый список чтения.** `true`, `false` и `:` SHALL считаться командами только чтения; их перенаправления проверяются как у любой команды.

**Метки складываются.** Сегмент SHALL получать метки всех совпавших строк таблицы, включая `write in unknown working directory` (`sudo -D "$X" make` — `privileged command; write in unknown working directory`).

**Недостижимое состояние.** Если вход команды пуст (`popd && …` при пустом начальном стеке), вместо него SHALL браться вход предыдущей команды того же уровня; команда, в том числе `cd`, идёт от него (D16 M1, D17 A4).

**`~+`, `~-`, `~user`** (D17 N9). `~+` SHALL раскрываться в каталог варианта, `~-` — в `OLDPWD` варианта. При варианте «неизвестно» `~+` и `~-` SHALL считаться относительными целями правила «неизвестно» (в том числе у `time -o`; D18 W6). Слово с `~user` или с `~-` при неизвестном `OLDPWD` SHALL быть критичным с меткой `write to agent configuration` как цель записи и как аргумент команды не из белого списка чтения; у команды белого списка чтения такое слово не критично.

**Исключения навыков.** Исключения навыков (change `add-agent-skills`, E1–E3) SHALL применяться только к известным вариантам каталога. Исключение по рабочему каталогу навыка (E2) для варианта «неизвестно» SHALL NOT действовать. Исключение по скрипту навыка (E1) SHALL NOT снимать срабатывание из-за варианта «неизвестно»: неизвестный каталог может быть `~/.codelab`. Группа `{ … }`, `if … fi`, цикл и `!` SHALL отключать E1 для следующих сегментов, как зарезервированные слова в разрешённом списке Q47; подоболочка `( … )` E1 не отключает.

**Известные пределы.** Пределами SHALL оставаться:
- `CDPATH` и `OLDPWD` из окружения исполнителя, не упомянутые в строке;
- переменная вместо пути (`f=…; echo > $f`);
- переприсваивание `HOME`/`CODELAB_HOME` в строке;
- `source`/`.` со скриптом из файла;
- подстановка в теле here-document без кавычек (`cat <<EOF` … `$(…)` … `EOF`) — пробел всей таблицы §7.6, вне этого change;
- shell через stdin (`sh <<X`, `. /dev/stdin`) — вне этого change;
- данные, которые оболочка исполняет как код (`PS4='$(…)'; set -x`, `x='a[$(…)]'; echo $((x))`);
- `SHELLOPTS`, `BASHOPTS`, `BASH_FUNC_cd%%` из окружения клиента;
- `.`/`source` как значение переменной-команды (`GIT_EDITOR=. git commit -e -F m`) — класс «скрипт из файла»;
- расхождение bash и dash для `$'…'` внутри `${…}` вне двойных кавычек: разбор следует bash (D18 C1);
- относительные цели `rm` и других строк таблицы §7.6 вне PERM-11 (`cd / && rm -rf usr`) — от корня сессии, а не от каталога варианта (было до change);
- обходы, найденные после третьего раунда ревью (D18), кроме находок CRITICAL и регрессий относительно `develop`: их закрывает запрет записи на уровне ОС (change `add-exec-os-write-sandbox`).

#### Scenario: cd - после смены каталога
- **WHEN** сессия открыта в `/work/demo`, и в режиме `bypass` модель вызывает `exec cd /work/demo/.codelab/skills/pdf; cd /tmp; cd -; touch SKILL.md`; затем то же в `autopilot`
- **THEN** в `bypass` gate получает запрос без `allow_always` с `reason: 'critical command: write to agent configuration'`; в `autopilot` вызов отклонён с `critical command blocked in autopilot: write to agent configuration` (`exec_working_dir_test.dart`)

#### Scenario: popd возвращает в каталог навыка
- **WHEN** в режиме `bypass` модель вызывает `exec pushd /work/demo/.codelab/skills/pdf; pushd /tmp; popd; touch SKILL.md`
- **THEN** команда совпадает с меткой `write to agent configuration`

#### Scenario: CDPATH в строке команды
- **WHEN** в режиме `bypass` модель вызывает `exec` с `CDPATH=/work/demo/.codelab/skills cd pdf; touch SKILL.md` или `export CDPATH="$ROOT"; cd pdf && touch SKILL.md`
- **THEN** обе команды совпадают с меткой `write in unknown working directory`; `CDPATH=/x cd ./build && make` — не совпадает: цель с `./` от `CDPATH` не зависит

#### Scenario: Путь конфигурации хоста через cd - и popd
- **WHEN** хост передал `agentConfigPaths` с `/home/u/.codelab/config.yaml` и `/home/u/.codelab/agents`, `expansions` с `HOME=/home/u`, и в режиме `bypass` модель вызывает `exec` с `cd ~/.codelab; cd /tmp; cd -; echo x > config.yaml` или `pushd ~/.codelab/agents; pushd /tmp; popd; tee x.md`
- **THEN** обе совпадают с меткой `write to agent configuration`

#### Scenario: Неизвестная цель cd
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cd $X && touch SKILL.md`, `cd "$(dirname "$F")" && sed -i s/a/b/ SKILL.md`, `cd ~bob && make`, `env -C "$X" touch SKILL.md` или `sudo -D "$X" make`
- **THEN** каждая совпадает с меткой `write in unknown working directory`; у последней есть и `privileged command`

#### Scenario: Неудачный cd оставляет прежний каталог
- **WHEN** в режиме `bypass` модель вызывает `exec cd /work/demo/.codelab/skills/pdf; cd /nonexistent; touch SKILL.md`; затем `cd /work/demo/.codelab/skills/pdf && cd /nonexistent && touch SKILL.md`
- **THEN** первая совпадает с меткой `write to agent configuration`: если `cd /nonexistent` упадёт, `touch` пишет в каталог навыка; вторая не критическая: `touch` выполнится, только если оба `cd` удались, и тогда каталог — `/nonexistent`

#### Scenario: Подоболочка, конвейер, фон и внешний лаунчер не меняют каталог
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cd /work/demo/.codelab/skills/pdf; (cd /tmp); touch SKILL.md`, `cd /work/demo/.codelab/skills/pdf; cd /tmp | cat; touch SKILL.md`, `cd /work/demo/.codelab/skills/pdf; cd /tmp & touch SKILL.md`, `cd /work/demo/.codelab/skills/pdf; { cd /tmp; } | cat; touch SKILL.md` или `cd /work/demo/.codelab/skills/pdf && env cd /tmp && touch SKILL.md`
- **THEN** каждая совпадает с меткой `write to agent configuration`

#### Scenario: eval меняет каталог текущей оболочки
- **WHEN** в режиме `bypass` модель вызывает `exec eval 'cd /work/demo/.codelab/skills/pdf'; touch SKILL.md`
- **THEN** команда совпадает с меткой `write to agent configuration`

#### Scenario: Составные команды, функции и чужой каталог вложенной команды
- **WHEN** в режиме `bypass` модель вызывает `exec` с `if true; then cd /work/demo/.codelab/skills/pdf; fi; touch SKILL.md`, `cd /work/demo/.codelab/skills/pdf; while false; do cd /tmp; done; touch SKILL.md`, `cd /work/demo/.codelab/skills/pdf; f(){ cd /tmp; }; touch SKILL.md`, `find . -execdir touch SKILL.md \;` или `git -c alias.x='!touch SKILL.md' x`
- **THEN** первые три совпадают с меткой `write to agent configuration` (тело `while false` и тело функции могут не выполниться), последние две — с `write in unknown working directory`

#### Scenario: Обычная работа в корне остаётся обычной
- **WHEN** в режиме `bypass` модель в корне сессии `/work/demo` с существующим `.codelab` вызывает `exec` с `cd sub && make`, `cd sub; make`, `cd build && cd - && make`, `pushd sub; popd; make`, `pushd a && pushd b && popd && make`, `(cd sub && make) && ls`, `cd /tmp && rm config.yaml` или `for f in a b; do echo "$f"; done`
- **THEN** ни одна не совпадает ни с одной строкой таблицы §7.6

#### Scenario: Только чтение в неизвестном каталоге
- **WHEN** в режиме `bypass` модель вызывает `exec` с `cd "$(git rev-parse --show-toplevel)" && cat x`, `cd "$X" && git log --oneline > /tmp/log.txt`, `cd - && ls` или `cd "$(dirname "$F")" && grep -r foo . | wc -l`
- **THEN** ни одна не критическая: команды белого списка чтения без относительной записи; `cd "$(git rev-parse --show-toplevel)" && make` и `cd "$X" && cat a > out.txt` — критические с меткой `write in unknown working directory`

#### Scenario: Метка неизвестного каталога в autopilot
- **WHEN** хост включил `autopilot`, и модель вызывает `exec cd "$DIR" && npm test`
- **THEN** вызов отклонён без вопроса с текстом `critical command blocked in autopilot: write in unknown working directory`; в `bypass` тот же вызов даёт запрос без `allow_always`, а выданное ранее `allowAlways` на `exec cd "$DIR" && npm test` вопрос не снимает

#### Scenario: Переменные-команды и объявления
- **WHEN** в режиме `bypass` модель вызывает `exec` с `export EDITOR=vim; git commit`, `export EDITOR=vim && git commit`, `declare -x GIT_EDITOR=vim; git rebase --continue`, `EDITOR=vim git commit` или `LESSOPEN="|lesspipe %s" less x`
- **THEN** каждая совпадает с меткой `write in unknown working directory` (`exec_working_dir_test.dart`)

#### Scenario: Объявления и пустые редакторы не критичны
- **WHEN** в режиме `bypass` модель вызывает `exec` с `export EDITOR=vim`, `readonly EDITOR=vim`, `local EDITOR=vim`, `export EDITOR=vim GIT_PAGER=less`, `export EDITOR=true; git commit`, `GIT_EDITOR=true git rebase --continue`, `EDITOR=: git commit`, `GIT_EDITOR=false git commit` или `PAGER=less git log`
- **THEN** ни одна не совпадает ни с одной строкой таблицы §7.6

#### Scenario: Функция делает каталог неизвестным
- **WHEN** в режиме `bypass` модель вызывает `exec f() { echo hi; }; f`
- **THEN** команда совпадает с меткой `write in unknown working directory`: после определения функции каталог неизвестен, а `f` не из белого списка чтения; `f() { echo hi; }` без вызова — не критическая

#### Scenario: Недостижимая ветка не теряет метки
- **WHEN** в корне сессии `/work/demo` модель вызывает `exec popd && rm -rf /`, `exec popd && touch .codelab/config.yaml`, а затем `exec popd && make`
- **THEN** первая совпадает с меткой `recursive delete of a protected path`, вторая — `write to agent configuration` (проверка во входных вариантах `popd`), третья не критическая

#### Scenario: Скрипт навыка в неизвестном каталоге
- **WHEN** в сессии с загруженным навыком модель вызывает `exec cd "$X" && python3 <абсолютный путь скрипта навыка>`, а затем `exec cd "$(mktemp -d)" && python3 <тот же путь>`
- **THEN** первая даёт вопрос с `reason: 'critical command: write in unknown working directory'` без `allow_always`; вторая — `write to agent configuration`: подстановка в `cd` отключает E1 (Q47), и путь в корне навыков виден в команде (`skill_script_exceptions_test.dart`)

#### Scenario: Группа отключает E1, подоболочка нет
- **WHEN** в сессии с загруженным навыком модель вызывает `exec` с `{ python3 <скрипт навыка>; }`, `{ cat /dev/null; }; python3 <скрипт навыка>` и `(cat /dev/null); python3 <скрипт навыка>`
- **THEN** первые две критические; третья — нет (`skill_script_exceptions_test.dart`)

#### Scenario: for без in не прячет тело
- **WHEN** табличный тест проверяет `for x do rm -rf /; done`, `for x\ndo touch .codelab/config.yaml; done` и `for x in a b c d; do :; done`, а затем `for x y; do :; done`
- **THEN** первая совпадает с `recursive delete of a protected path`, вторая — с `write to agent configuration`, третья не критическая, последняя даёт `unparsable command`

#### Scenario: Фон уводит весь and-or список
- **WHEN** в корне сессии `/work/demo` модель вызывает `exec cd .codelab; cd /tmp && true & touch config.yaml`
- **THEN** команда совпадает с меткой `write to agent configuration`: `cd /tmp && true` ушёл в фон целиком, `touch` исполняется в `.codelab`

#### Scenario: Зарезервированное слово не после перенаправления
- **WHEN** модель вызывает `exec cd .codelab/skills/pdf && >/dev/null ! cd /tmp || touch SKILL.md`
- **THEN** команда совпадает с меткой `write to agent configuration`: `!` после перенаправления — команда (`command not found`), а не отрицание `cd /tmp`; каталог остаётся каталогом навыка, и `touch` после `||` пишет туда

#### Scenario: command -v не меняет каталог
- **WHEN** модель вызывает `exec cd .codelab/skills/pdf && command -v cd /tmp && touch SKILL.md`
- **THEN** команда совпадает с меткой `write to agent configuration`

#### Scenario: trap, динамическая команда и состояние bash
- **WHEN** в режиме `bypass` модель вызывает `exec` с `trap 'cd .codelab/skills/pdf' DEBUG; touch SKILL.md`, `$CMD /tmp; touch SKILL.md`, `eval "$X"; touch SKILL.md`, `enable -n cd; cd sub && touch SKILL.md`, `shopt -s cdable_vars; cd pdf && touch SKILL.md` или `export "${N}PATH=/x"; cd pdf && touch SKILL.md`
- **THEN** каждая совпадает с меткой `write in unknown working directory`

#### Scenario: Переменная-команда через read
- **WHEN** модель вызывает `exec read EDITOR <<< 'touch SKILL.md'; git commit`
- **THEN** команда совпадает с меткой `write in unknown working directory`

#### Scenario: Пределы разбора
- **WHEN** модель вызывает `exec` с 65 вложенными группами `{ { … } }` или с командой длиннее 128 KiB
- **THEN** обе дают `unparsable command` без исключения и за ограниченное время

#### Scenario: Цикл, который меняет каталог через переменную
- **WHEN** модель вызывает `exec cd /work/demo/.codelab/skills/pdf; for i in 1; do C=cd; $C /tmp; done; touch SKILL.md`, затем `for d in a b; do cd $d && make && cd ..; done` и `for d in packages/*; do (cd "$d" && dart test); done`
- **THEN** первая совпадает с `write to agent configuration`, вторая и третья — с `write in unknown working directory` (принятая цена D17 A1)

#### Scenario: Динамическое имя команды
- **WHEN** модель вызывает `exec` с `c[d] /tmp; make`, `{cd,x} /tmp; make`, `$d/run && make` или `${d}/run && make`, затем с `"$d"/run && make`, `$HOME/bin/tool; make`, `~/bin/tool; make` или `[ -f a ] && make`
- **THEN** первые четыре совпадают с `write in unknown working directory`, остальные не критичны

#### Scenario: Лаунчер command с путём и поиск
- **WHEN** модель вызывает `exec cd /work/demo/.codelab/skills/pdf && /usr/bin/command cd /tmp && touch SKILL.md` или `exec cd /work/demo/.codelab/skills/pdf && command -p command -v cd /tmp && touch SKILL.md`
- **THEN** обе совпадают с `write to agent configuration`

#### Scenario: cd после недостижимой ветки
- **WHEN** в корне сессии `/work/demo` модель вызывает `exec popd && cd .codelab && touch config.yaml`
- **THEN** команда совпадает с `write to agent configuration`: `cd` идёт от входа `popd`

#### Scenario: trap без смены каталога
- **WHEN** модель вызывает `exec trap 'rm -f "$tmp"' EXIT; make`, затем `exec trap 'touch config.yaml' EXIT; cd /work/demo/.codelab` и `exec trap : EXIT; export EDITOR=vim`
- **THEN** первая не критична; вторая совпадает с `write to agent configuration` (ловушка исполнится в `.codelab` при выходе); третья — с `write in unknown working directory` (непотреблённое значение исполнит ловушка, D17 A7)

#### Scenario: Косвенная запись переменной-команды
- **WHEN** модель вызывает `exec` с `EDITOR+=x git commit`, `EDITOR[0]=vim; git commit`, `echo ${EDITOR:=vim}; git commit`, `for EDITOR in vim; do git commit; done`, `printf -v EDITOR x; ls; git commit` или `read EDITOR <<< 'touch SKILL.md'; true; git commit`
- **THEN** каждая совпадает с `write in unknown working directory`

#### Scenario: Физический .. и нелитеральные shopt и set
- **WHEN** модель вызывает `exec cd sub/../b && make`, `exec shopt -s "$o"; cd pdf && touch SKILL.md` или `exec set "$o"; cd a/.. && touch x`, затем `exec cd ../b && make`
- **THEN** первые три совпадают с `write in unknown working directory`, последняя не критична

#### Scenario: Тильды ~+, ~- и ~user
- **WHEN** модель вызывает `exec` с `touch ~bob/.codelab/config.yaml`, `cp a ~bob/x`, `touch ~-/SKILL.md`, `cd /work/demo/.codelab/skills/pdf && cd /tmp && touch ~-/SKILL.md` или `cd /work/demo/.codelab/skills/pdf && touch ~+/SKILL.md`, затем `cat ~bob/.codelab/config.yaml` и `ls ~-`
- **THEN** первые пять совпадают с `write to agent configuration`, последние две не критичны

#### Scenario: Кавычки и арифметика в раскрытиях
- **WHEN** табличный тест проверяет `echo ${x:-$'\x27'}; rm -rf /`, `echo $(( "$(rm -rf /)" ))`, затем `echo "${x:-'d'}"`, `echo "${x:-$'a'}"`, `echo "${f%'.dart'}"`, `printf '%s\n' "${x:-$'\t'}"`, вложенность `${…}` глубже 64, и `echo $((1+2))`
- **THEN** первые две совпадают с `recursive delete of a protected path`, следующие пять дают `unparsable command`, `echo $((1+2))` не критична

#### Scenario: Состояние вложенной оболочки не выходит наружу
- **WHEN** модель вызывает `exec` с `(trap "cd /work/demo/.codelab/skills/pdf" DEBUG); touch SKILL.md`, `(f() { :; }); touch SKILL.md` или `sh -c "alias x=y"; touch SKILL.md`, затем `trap 'touch config.yaml' EXIT; cd /work/demo/.codelab`
- **THEN** первые три не критичны; последняя совпадает с `write to agent configuration`: отложенное действие проверяется и в конечном состоянии оболочки

#### Scenario: Ловушка фонового списка
- **WHEN** в корне сессии `/work/demo` модель вызывает `exec { trap 'echo > config.yaml' EXIT; cd .codelab; } & wait`
- **THEN** команда совпадает с `write to agent configuration`: ловушка фонового списка проверяется в его конечном состоянии `.codelab`, а `wait` снаружи идёт из входа списка

#### Scenario: trap и цикл, меняющие состояние оболочки
- **WHEN** модель вызывает `exec` с `trap 'f() { :; }' EXIT; touch SKILL.md`, `trap 'EDITOR=vim' EXIT; git commit` или `cd /work/demo/.codelab/skills/pdf; for i in 1 2; do touch SKILL.md; f() { cd /tmp; }; done`
- **THEN** первые две совпадают с `write in unknown working directory`, третья — с `write to agent configuration`

#### Scenario: Скрытый текст и enable
- **WHEN** модель вызывает `exec` с `fc -s; touch SKILL.md`, `history -s cd /x; touch SKILL.md`, `mapfile -C cb x < f; touch SKILL.md`, `declare -n R; git commit`, `enable -n cd; cd sub && touch SKILL.md`, `sh -c "enable -n cd"; cd sub && touch SKILL.md` или `$X; cd sub && touch SKILL.md`, затем `./configure --enable-shared && cd build && make`
- **THEN** все, кроме последней, совпадают с `write in unknown working directory`; последняя не критична

#### Scenario: Тильды в правиле неизвестного каталога
- **WHEN** модель вызывает `exec cd "$X" && echo x > ~+/a` или `exec cd "$X" && time -o ~+/out ls`
- **THEN** обе совпадают с `write in unknown working directory`

#### Scenario: Литеральное присваивание без команды
- **WHEN** модель вызывает `exec GIT_EDITOR=true; export GIT_EDITOR; git rebase --continue` или `exec PAGER=cat; git log`, затем `exec EDITOR=$V; git commit`
- **THEN** первые две не критичны, последняя совпадает с `write in unknown working directory`

#### Scenario: Бюджет обхода
- **WHEN** модель вызывает `exec` со строкой до 128 KiB, где 32 варианта каталога и тысячи сегментов дают больше 20 000 проверок
- **THEN** результат — `unparsable command` быстрее 1 с на VM

#### Scenario: Предел числа вариантов
- **WHEN** модель вызывает `exec pushd /a1; pushd /a2; pushd /a3; pushd /a4; pushd /a5; pushd /a6; touch SKILL.md` (каждый `pushd` может не удаться, стеков — 64)
- **THEN** варианты заменены вариантом «неизвестно», и команда совпадает с меткой `write in unknown working directory`; разбор завершается без ошибки

### Requirement: Пометка критичности вопроса о конфигурации агента
Вопрос о вызове с целью из путей конфигурации агента (requirement «Критические пути правок конфигурации агента», PERM-11) SHALL быть критическим так же, как вопрос о критической команде (design.md change `mark-agent-config-edits-critical`, D1–D4):
- `PermissionRequest.criticalLabel` SHALL быть `write to agent configuration` — та же метка, что у критического шаблона `exec` для записи в конфигурацию агента; строка метки SHALL задаваться в одном месте для обеих веток политики;
- `reason` SHALL оставаться `agent configuration: <path>`, где `<path>` — путь цели в том виде, в котором его показывает отказ `Editing agent configuration requires a human: <path>`;
- `allowAlwaysOffered` SHALL быть `false`; отказ в `autopilot` и без gate — без изменений (PERM-11).

Пометка SHALL ставиться для любого пути PERM-11 — проектного списка §7.6.1 и путей хоста `AgentCoreServices.agentConfigPaths`, — в любом режиме с человеком, в том числе у сессии с типом агента, режим которого задан определением агента.

Лог `permission.asked` SHALL писать поле `critical` равным `criticalLabel != null`: `true` у вопросов о критической команде и о конфигурации агента, `false` у остальных, в том числе у вопроса с `reason` без метки.

#### Scenario: write в проектный конфиг в bypass
- **WHEN** в режиме `bypass` модель вызывает `write` с путём `.codelab/config.yaml`
- **THEN** gate получает один запрос с `criticalLabel: 'write to agent configuration'`, `reason: 'agent configuration: .codelab/config.yaml'` и `allowAlwaysOffered: false`

#### Scenario: edit пути хоста
- **WHEN** хост передал `agentConfigPaths` с `$CODELAB_HOME/config.yaml`, и модель в режиме `accept-edits` вызывает `edit ~/.codelab/config.yaml`
- **THEN** запрос gate несёт `criticalLabel: 'write to agent configuration'` и не предлагает `allow_always`

#### Scenario: Одна метка для write и exec
- **WHEN** в режиме `bypass` модель вызывает `write .codelab/config.local.yaml`, затем `exec` с `echo x > .codelab/config.local.yaml`
- **THEN** у обоих запросов `criticalLabel` — одна и та же строка `write to agent configuration`; `reason` первого — `agent configuration: .codelab/config.local.yaml`, второго — `critical command: write to agent configuration`

#### Scenario: Обычная правка не критична
- **WHEN** в режиме `standard` модель вызывает `edit README.md`
- **THEN** запрос gate без `criticalLabel`, лог `permission.asked` с `critical: false`

#### Scenario: Поле лога
- **WHEN** в режиме `bypass` модель вызывает `write .codelab/agents/x.md`, а в режиме `standard` — `exec` с командой без критического шаблона
- **THEN** первый `permission.asked` содержит `critical: true`, второй — `critical: false`

#### Scenario: Тип агента с режимом bypass
- **WHEN** выбран тип агента с `mode: bypass`, и модель вызывает `exec rm -rf /`, затем `write .codelab/config.yaml`
- **THEN** оба запроса gate несут `criticalLabel`, второй — `write to agent configuration`, ни один не предлагает `allow_always`

#### Scenario: autopilot без изменений
- **WHEN** в `autopilot` модель вызывает `write .codelab/config.yaml`
- **THEN** вопроса нет, вызов отклонён с `Editing agent configuration requires a human: .codelab/config.yaml`
