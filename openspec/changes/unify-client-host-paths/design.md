## Context

Решения о путях агента приняты в change `unify-host-paths`:
- D3 — таблица форм путей Windows;
- D6 — исходящие пути ACP переводятся в форму хоста агента;
- D7 — стиль задаёт хост агента, а не вид строки;
- Q3 — модель временно видит пути ядра (`/c/proj`), сервер `rawInput` не переводит.

При встроенном агенте и stdio хост агента — это машина клиента. Поэтому клиент получает пути в форме своей ОС. Kit (`codelab_client_core`) web-безопасен: ОС не знает и `dart:io` не импортирует.

В kit два места сравнивают абсолютный путь агента с `cwd` сессии:
- `ToolRowFormatter._relative` (`lib/src/transcript/tool_row.dart`) — деталь строки инструмента в desktop (`ui_mappers.dart`, `usage_step_label.dart`) и CLI. Путь берётся из `ToolCallView.paths` (места вызова, `ToolCallLocation.path`), а без мест — из `rawInput` (`path`; у `move` — `source` и `destination`; у `search` строка `in …` всегда из `rawInput['path']`);
- `relativeToRoot` (`lib/src/files/project_files_rules.dart`) — путь места вызова от корня панели Files. Вызовов в `apps/*` и `codelab_ui` пока нет: потребители — «Open file» и Following (итерация 5 change `add-file-tree-ignore-watch-follow`, D8 design.md change `add-file-preview-and-tree`). Этот change готовит функцию к ним.

## Goals / Non-Goals

**Goals:** строка инструмента на Windows показывает путь относительно проекта; `relativeToRoot` к итерации 5 `add-file-tree-ignore-watch-follow` понимает места вызова Windows. Ни одно сырое значение от модели не роняет отрисовку ленты. Kit остаётся web-безопасным, правила проверяются тестами на любой ОС.

**Non-Goals:** см. «Не входит» в `proposal.md`.

## Decisions

### D1. Стиль места вызова — по `cwd` сессии

Kit берёт стиль из `cwd` сессии, который сам отправил агенту:
- корень диска `X:\`/`X:/` или UNC → `p.windows`;
- иначе → `p.posix`.

У `relativeToRoot` две базы: `cwd` сессии и канонический корень. Контекст один на вызов: по `cwd` сессии, а при пустом `cwd` — по корню.

В отличие от агента (D7 `unify-host-paths`), здесь угадывание по форме допустимо:
- клиент сравнивает пути с путём, который прислал сам;
- результат идёт только в отображение и выбор файла в дереве проекта, а не в containment. Открытие файла по-прежнему проходит `normalizeRelativePath` и `IoProjectFiles` с каноническим корнем.

UNC здесь распознаётся, хотя агент UNC-`cwd` отклоняет (решение Q1 `unify-host-paths`). Причина: kit работает и с внешними агентами, которые UNC принимают. Отображение от этого безопаснее не становится и опаснее тоже.

Сравнение `p.windows.isWithin`/`relative` идёт без учёта регистра, `/` и `\` равнозначны. Для отображения это верно: файловая система Windows по умолчанию регистронезависима. На отказы `fs/*` это не влияет. По D14 `unify-host-paths` сервер запоминает букву диска `cwd` клиента и отдаёт путь под корнем сессии с этой буквой в регистре клиента, поэтому буква диска совпадает с `cwd` клиента, и проверка `fs_access.dart` (`codelab_client_acp`, с учётом регистра) не отказывает. Containment `fs/*` этот change не меняет.

Результат `relativeToRoot` остаётся POSIX-путём от корня с `/` (`ctx.split` и склейка через `/`, затем `normalizeRelativePath`): это контракт `normalizeRelativePath` и порта `ProjectFiles`. Деталь строки инструмента — `p.windows.relative` с разделителем ОС пути (`src\a.dart`): так пользователь видит путь в своей системе.

Альтернатива — своя функция в kit без `path`. Отклонено: это ещё одна реализация разбора корня Windows рядом с `HostPaths` агента, а `path` уже транзитивен в kit.

### D2. `relative` — только после `isWithin`

`Context.relative` бросает `PathException`, если путь относительный, а база абсолютная. Проверено на `path` 1.9.1: `p.windows.relative('src', from: r'C:\proj')` и `p.posix.relative('src', from: '/w')` бросают. Путь с другого диска не бросает, но и не относителен: `p.windows.relative(r'D:\x', from: r'C:\proj')` даёт `D:\x`. Путь ядра Windows искажается: `p.windows.relative('/c/proj/a', from: r'C:\proj')` даёт `\c\proj\a`. `isWithin` на тех же входах не бросает и даёт `false`.

`ToolRowFormatter` применяет `_relative` и к сырым полям `rawInput`, которые модель заполняет как угодно. Исключение там уронило бы отрисовку ленты. Поэтому правило одно для обоих мест:
- `cwd` (база) пуст → путь как есть (`relativeToRoot` базу пропускает);
- `ctx.isWithin(base, path)` → `ctx.relative(path, from: base)`;
- иначе путь как есть: строка инструмента показывает исходную строку, `relativeToRoot` пробует следующую базу и в конце даёт `null`.

Путь, равный базе, не внутри неё (`isWithin` — `false`): строка показывает его как есть, `relativeToRoot` даёт `null`, как и сейчас. `isWithin` нормализует путь лексически, поэтому `..`, поднимающийся выше базы, даёт `false` (`/tmp/w/../etc/passwd` → `null`). Мелкое отличие от нынешнего POSIX-кода: путь вида `/w/../w/x` теперь даёт `x`, а `/work/app/../x` в строке инструмента показывается целиком, а не `../x`. Оба результата честнее прежних. Существующие тесты `relativeToRoot` и строки инструмента эти пути не проверяют и остаются зелёными.

Альтернатива — `try`/`catch` вокруг `relative`. Отклонено: не ловит искажение `/c/proj/a` → `\c\proj\a` и путь с другого диска.

### D3. Путь ядра из `rawInput` — как есть

Сервер переводит в форму хоста только поля, которые он строит сам (`ToolCallLocation.path`, `Diff.path`, D6 `unify-host-paths`). `rawInput` — аргументы модели, а модель по решению Q3 видит пути ядра. Поэтому при `cwd` `C:\proj` в `rawInput` приходит `/c/proj/src/a.dart` или относительный `src/a.dart`.

Строка инструмента берёт путь из мест вызова, если они есть. Встроенные `read`, `write`, `edit`, `ls` и `search` их задают, и деталь получается из пути хоста (`src\a.dart`). Без мест (внешний агент, `edit` без разрешённого пути, `move`, часть `in …` у `search`) деталь берётся из `rawInput`. Путь ядра `/c/proj/…` и относительный путь не внутри `C:\proj` по `p.windows.isWithin`, поэтому показываются как есть, без попытки перевода. Сейчас kit ведёт себя так же: префикс `C:\proj/` не совпадает.

Почему не переводить `/c/…` → `C:\…` в kit: это угадывание формы ядра по виду строки, от которого D7 `unify-host-paths` отказывается на агенте, а kit о форме ядра не знает вовсе. Пути хоста для модели — отдельный будущий change (Q3). Когда модель начнёт видеть `C:\proj`, `rawInput` придёт в форме хоста, и правило D2 даст относительный путь без правок kit.

### D4. `package:path` в kit

По образцу D2 `unify-host-paths`:
- прямая зависимость `path: ^1.9.0`, `kitAllowlist` += `path`;
- только явные контексты: `import 'package:path/path.dart' as p show posix, windows, Context;`. Верхнеуровневые функции берут стиль из `Uri.base`, то есть из ОС процесса (а в web — из URL-стиля), поэтому `show` их не пропускает;
- правило `rules.dart`: `PackageRule('packages/dart/codelab_client_core', forbidden: ['package:path/'], exclude: ['lib/src/files/project_files_rules.dart', 'lib/src/transcript/tool_row.dart'], sealExclude: false)`. Пути `exclude` считаются от `dir` правила (`test/support/import_scanner.dart`, `scan`: `_rel(file.path, base)`), а `dir` здесь — корень пакета, поэтому с `lib/`, как у правил `exclude: ['lib/io.dart', 'lib/src/io/']`. `sealExclude: false`: остальные файлы kit по-прежнему импортируют оба файла.

Требование acp-client-kit «Чтение папки проекта в границах рабочей папки» говорило про `lib/src/files/` «без новых зависимостей». Дельта снимает это только для `path` (MODIFIED того же требования), а не добавляет рядом противоречащее ADDED. Требование «Строка инструмента без сырого JSON» про зависимости `lib/src/transcript/` ничего не говорит, поэтому правило детали идёт отдельным ADDED-требованием, а длинное требование строки инструмента не переписывается.

Схема пакетов ADR-0002, направление зависимостей и граф `README.md` не меняются. Новое правило сторожа нужно: без него `package:path/` верхнего уровня можно было бы импортировать из любого файла kit. После реализации запускается `melos run web-compile`.

### D5. Стиль хоста в `skillsListEdit` из desktop (передано из этапа 2 `unify-host-paths`)

Проблема. Этап 2 `unify-host-paths` определил вид элемента `skills.extra_roots` по `HostPaths` хоста (его D6 «Вид корня навыков»). У `skillsListEdit` моста `codelab_setup` параметр `hostPaths` остался необязательным с умолчанием `HostPaths.posix` — осознанное временное решение (его D6 «`skillsListEdit`: необязательный стиль»). Desktop (`apps/codelab_desktop/lib/features/settings/application/skills_settings_cubit.dart`) вызывает функцию без стиля: мост не экспортирует ни `HostPaths`, ни `localHostPaths`, а импорт `package:codelab_agent_*` в desktop запрещён (`AGENTS.md` §5). Итог на Windows: выдача согласия на `skills.extra_roots` вида `C:\skills` у недоверенного проекта отклоняется как для относительного корня. Это fail-closed, но функциональный пробел.

Предлагаемое решение (утверждается вместе с задачами раздела 5):
- основной барель `codelab_setup` реэкспортирует тип `HostPaths` ядра (`show HostPaths`): тип чистый и web-безопасный;
- `package:codelab_setup/io.dart` реэкспортирует `localHostPaths` из `codelab_agent_io`;
- composition root desktop (`apps/codelab_desktop/lib/app/`) берёт `localHostPaths` один раз и передаёт его в `SkillsSettingsCubit` конструктором; кубит передаёт его в `skillsListEdit(…, hostPaths:)`. Кубит (application) сам `io.dart` не импортирует, ОС не читает (`platform-integration.md`: платформа — шов, а не скрытое чтение);
- после этого умолчание `HostPaths.posix` у `skillsListEdit` СЛЕДУЕТ сделать обязательным параметром или оставить с doc-комментарием «только для web-части»; выбор — в задаче 5.2 по числу затронутых вызовов.

Принято в 5.2: параметр остаётся необязательным с умолчанием `HostPaths.posix`. Обоснование: умолчание fail-closed (чужой стиль даёт лишний отказ, а не выдачу согласия); вызовы без знания стиля — web-часть и существующие тесты — не ломаются, а обязательный параметр потребовал бы правок без выигрыша в безопасности. Контракт закреплён doc-комментарием `skillsListEdit`: умолчание только для web или вызова без знания стиля, клиент на Windows обязан передавать `localHostPaths`.

Альтернативы:
- **Обёртка в `io.dart`** (`skillsListEditOnHost` со стилем `localHostPaths`). Меньше правок кубита, но кубит тогда импортирует `io.dart` моста в слое application или получает функцию-замыкание; два входа в одно правило. Не предпочтительно;
- **Угадывать стиль по `cwd` страницы настроек** (как D1 для места вызова). D1 оправдан тем, что kit только отображает путь; здесь стиль решает выдачу согласия (безопасность), а угадывание по строке отвергнуто D7 `unify-host-paths`. Отклонено.

Пакеты: `codelab_setup` (мост, зона `agent-core-engineer`) и `apps/codelab_desktop`. Новых рёбер нет: desktop уже зависит от `codelab_setup`, а `codelab_setup` — от `codelab_agent_core` и `codelab_agent_io`. Правило сторожа не нужно: allowlist desktop не меняется. Web-безопасность основного бареля `codelab_setup` сохраняется (`HostPaths` без `dart:io`); после правки — `web-compile`.

## Risks / Trade-offs

- **[Регистр]** → Сравнение без учёта регистра может показать относительным путь в каталоге, который отличается только регистром, на регистрозависимом каталоге Windows. Это только отображение. Открытие файла проверяет `IoProjectFiles` по каноническому корню, `fs/*` — `fs_access.dart` с учётом регистра (D1).
- **[Сырое значение модели]** → Относительный путь, путь с другого диска и путь ядра в `rawInput` показываются как есть (D2, D3). Исключения нет, но и относительного пути нет до change о путях для модели (Q3 `unify-host-paths`).
- **[Согласие на корень навыков из desktop на Windows]** → До задач раздела 5 desktop отказывает в согласии на абсолютный `skills.extra_roots` (`C:\skills`) как на относительный (D5). Это fail-closed; обойти можно правкой файла конфигурации. После раздела 5 стиль приходит из composition root, лишнего согласия не возникает: правило остаётся в ядре (`isRelativeSkillRoot`).
- **[Без этапа 1 `unify-host-paths`]** → Агент шлёт `/c/proj/…`. Kit при `cwd` `C:\proj` показывает путь как есть и даёт `null` у `relativeToRoot`, как и сейчас, то есть регресса нет.
- **[Порядок с `add-file-tree-ignore-watch-follow`]** → Если его итерация 5 придёт раньше этого change, «Open file» и Following на Windows не дают действия. Это не регресс, но приёмку Windows того change надо делать после этого.
- **[Пересечение дельт]** → Требование сторожа меняют `unify-host-paths` и `align-cross-cutting-specs`. Требование «Чтение папки проекта в границах рабочей папки» может изменить `add-file-tree-ignore-watch-follow` (его открытый вопрос о членах порта). При архивации дельта переносится поверх текста уже архивированных (задача 4.3).

## Migration Plan

Один PR после этапа 1 `unify-host-paths`, СЛЕДУЕТ — до итерации 5 `add-file-tree-ignore-watch-follow`. Откат — revert PR. Данные не меняются.
