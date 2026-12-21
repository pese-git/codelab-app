## MODIFIED Requirements

### Requirement: Чтение папки проекта в границах рабочей папки
`codelab_client_core` SHALL объявлять порт `ProjectFiles` (`canonicalRoot`, `list`, `read`, `watch`) с моделями `ProjectEntry`, `DirectoryListing`, `FilePreview` (`TextPreview`, `BinaryPreview`, `TooLargePreview`) и типизированной ошибкой `ProjectFilesFailure` вида `outsideRoot | notFound | unreadable | invalidPath` в `lib/src/files/`, без `dart:io` и без новых зависимостей, кроме `path`: `package:path` SHALL использоваться только в `project_files_rules.dart` и только через явные контексты `p.posix` и `p.windows` (design.md change `unify-client-host-paths`, D4). Правила SHALL быть чистыми функциями kit, общими для всех реализаций порта:
- `normalizeRelativePath` — POSIX-путь от корня, проверка лексическая, до обращения к диску и не зависящая от платформы; `\0`, абсолютный путь или `..`, поднимающийся выше корня, дают `invalidPath`, а `..` внутри пути вычисляется (`a/../b` → `b`);
- `classifyPreview` — байт NUL в первых 8 КиБ даёт `BinaryPreview`, размер больше `maxBytes` (по умолчанию 1 МиБ) — `TooLargePreview`, иначе `TextPreview` в UTF-8 с заменой неверных байт;
- `isMaybeSecretFileName` — имена `.env*`, `*.pem`, `*.key`, `id_*` без учёта регистра; одно правило для браузера файлов и вложений;
- `relativeToRoot` — абсолютный путь места вызова относительно `cwd` сессии или канонического корня; путь вне обоих — `null`. Стиль путей SHALL выбираться по `cwd` сессии, а при пустом `cwd` — по корню: корень диска (`X:\`, `X:/`) или UNC — контекст `p.windows` (без учёта регистра, `/` и `\` равнозначны), иначе — `p.posix`. Пустая база SHALL пропускаться. `relative` SHALL вызываться только для пути, который `isWithin` базы; относительный путь, путь с другого диска, путь вне базы и сама база SHALL давать переход к следующей базе, а в конце — `null`, без исключения. Результат SHALL быть POSIX-путём от корня с разделителем `/`, прошедшим `normalizeRelativePath`, в любом стиле путей (design.md change `unify-client-host-paths`, D1, D2).

Записи `DirectoryListing` SHALL идти папками, затем файлами, по имени без учёта регистра; `.git` в них НЕ SHALL попадать (design.md change `add-file-preview-and-tree`, D1–D5, D8).

Член `watch(root, relativeDir)` SHALL возвращать `Stream<String>`, где каждое событие — относительный путь изменившейся папки (той же `relativeDir`): web-безопасный сигнал «перечитай эту папку», без утечки `dart:io` или `FileSystemEvent` в kit (design.md change `add-file-tree-ignore-watch-follow`, D3; `dart-agent-and-clients` §12.6.8, шаг 6). Наблюдение нерекурсивно: изменение содержимого файла прямо в наблюдаемой папке приходит как сигнал этой папки, а не отдельным событием файла. Когда сама наблюдаемая папка исчезает (удалена или заменена), поток SHALL выдать свой `relativeDir` один раз и затем завершиться (`done`) без события ошибки: так хост перечитает папку и увидит её исчезновение обычным путём, без строки «Changes are not tracked». Путь, который после разрешения ссылок лежит вне корня, SHALL завершаться ошибкой `ProjectFilesFailure` вида `outsideRoot`, не создавая наблюдателя файловой системы (AGENTS.md §10, containment).

#### Scenario: Выход из корня через `..`
- **WHEN** `normalizeRelativePath` получает `lib/../../etc/passwd`
- **THEN** результат — ошибка `invalidPath`

#### Scenario: `..` внутри пути вычисляется
- **WHEN** `normalizeRelativePath` получает `lib/../README.md`
- **THEN** результат — `README.md`

#### Scenario: Двоичный файл по содержимому, а не по расширению
- **WHEN** `classifyPreview` получает файл `notes.txt`, в первых 8 КиБ которого есть байт NUL
- **THEN** результат — `BinaryPreview` с размером файла

#### Scenario: Имя файла с секретами
- **WHEN** `isMaybeSecretFileName` проверяет `.env.local`, `server.pem`, `id_ed25519` и `env.dart`
- **THEN** первые три — `true`, `env.dart` — `false`

#### Scenario: Имя секрета без учёта регистра
- **WHEN** `isMaybeSecretFileName` проверяет `.ENV`, `Server.PEM` и `ID_RSA`
- **THEN** все три — `true`

#### Scenario: Место вызова через другой путь к той же папке
- **WHEN** `relativeToRoot` получает `/private/tmp/w/lib/a.dart` при `cwd` сессии `/tmp/w` и каноническом корне `/private/tmp/w`
- **THEN** результат — `lib/a.dart`

#### Scenario: Место вызова Windows внутри проекта
- **WHEN** `relativeToRoot` получает `C:\proj\lib\src\a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат — `lib/src/a.dart` с разделителем `/`, а не `lib\src\a.dart`

#### Scenario: Регистр и разделители Windows
- **WHEN** `relativeToRoot` получает `c:/Proj/lib/a.dart` при `cwd` сессии `C:\proj` (корень диска со `\`) и `C:/proj` (корень диска с `/`)
- **THEN** в обоих случаях результат — `lib/a.dart`: сравнение без учёта регистра, `/` и `\` равнозначны

#### Scenario: cwd сессии UNC
- **WHEN** `relativeToRoot` получает `\\server\share\proj\lib\a.dart` при `cwd` сессии `\\server\share\proj`
- **THEN** результат — `lib/a.dart`

#### Scenario: Соседний каталог Windows
- **WHEN** `relativeToRoot` получает `C:\proj_evil\a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат — `null`

#### Scenario: Путь не внутри cwd Windows
- **WHEN** `relativeToRoot` получает `src\a.dart`, `D:\x\a.dart` или путь ядра `/c/proj/a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат каждого — `null`, исключение не бросается

#### Scenario: Правка файла даёт сигнал папки
- **WHEN** папка `lib` наблюдается через `watch(root, "lib")`, и файл `lib/a.dart` в ней меняется на диске
- **THEN** поток `watch` выдаёт относительный путь `lib` — сигнал перечитать эту папку, без `FileSystemEvent` и без пути файла

#### Scenario: Исчезновение наблюдаемой папки
- **WHEN** папка `lib` наблюдается через `watch(root, "lib")`, и `lib` удаляется с диска
- **THEN** поток выдаёт `lib` один раз и завершается (`done`) без события ошибки

#### Scenario: Наблюдение за папкой вне корня
- **WHEN** `watch` запрашивают для пути, который после разрешения ссылок лежит вне корня
- **THEN** наблюдение завершается ошибкой `ProjectFilesFailure` вида `outsideRoot`, наблюдатель файловой системы не создаётся

## ADDED Requirements

### Requirement: Места вызова с номером строки
`ToolCallView` SHALL нести `locations` — места вызова (`path` и необязательный `line` из ACP `ToolCallLocation`) в порядке прихода; поле `paths` SHALL сохраняться без изменений. Обновление вызова с новыми `locations` SHALL заменять места, как это делает доменная модель. Инкрементальная проекция SHALL совпадать с проекцией с нуля (требование «Инкрементальная проекция транскрипта»). Диапазон строк kit НЕ SHALL выводить: ACP его не определяет (design.md change `add-file-preview-and-tree`, D8).

#### Scenario: Место со строкой
- **WHEN** агент присылает `tool_call` с `locations: [{"path": "/w/lib/a.dart", "line": 42}]`
- **THEN** `ToolCallView.locations` содержит одно место с путём `/w/lib/a.dart` и строкой 42, а `paths` — `["/w/lib/a.dart"]`

#### Scenario: Место без строки
- **WHEN** агент присылает место без `line`
- **THEN** у места в `ToolCallView.locations` строка не задана
