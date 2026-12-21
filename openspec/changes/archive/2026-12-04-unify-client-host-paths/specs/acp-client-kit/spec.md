## MODIFIED Requirements

### Requirement: Чтение папки проекта в границах рабочей папки
`codelab_client_core` SHALL объявлять порт `ProjectFiles` (`canonicalRoot`, `list`, `read`) с моделями `ProjectEntry`, `DirectoryListing`, `FilePreview` (`TextPreview`, `BinaryPreview`, `TooLargePreview`) и типизированной ошибкой `ProjectFilesFailure` вида `outsideRoot | notFound | unreadable | invalidPath` в `lib/src/files/`, без `dart:io` и без новых зависимостей, кроме `path`: `package:path` SHALL использоваться только в `project_files_rules.dart` и только через явные контексты `p.posix` и `p.windows` (design.md change `unify-client-host-paths`, D4). Правила SHALL быть чистыми функциями kit, общими для всех реализаций порта:
- `normalizeRelativePath` — POSIX-путь от корня, проверка лексическая, до обращения к диску и не зависящая от платформы; `\0`, абсолютный путь или `..`, поднимающийся выше корня, дают `invalidPath`, а `..` внутри пути вычисляется (`a/../b` → `b`);
- `classifyPreview` — байт NUL в первых 8 КиБ даёт `BinaryPreview`, размер больше `maxBytes` (по умолчанию 1 МиБ) — `TooLargePreview`, иначе `TextPreview` в UTF-8 с заменой неверных байт;
- `isMaybeSecretFileName` — имена `.env*`, `*.pem`, `*.key`, `id_*` без учёта регистра; одно правило для браузера файлов и вложений;
- `relativeToRoot` — абсолютный путь места вызова относительно `cwd` сессии или канонического корня; путь вне обоих — `null`. Стиль путей SHALL выбираться по `cwd` сессии, а при пустом `cwd` — по корню: корень диска (`X:\`, `X:/`) или UNC — контекст `p.windows` (без учёта регистра, `/` и `\` равнозначны), иначе — `p.posix`. Пустая база SHALL пропускаться. `relative` SHALL вызываться только для пути, который `isWithin` базы; относительный путь, путь с другого диска, путь вне базы и сама база SHALL давать переход к следующей базе, а в конце — `null`, без исключения. Результат SHALL быть POSIX-путём от корня с разделителем `/`, прошедшим `normalizeRelativePath`, в любом стиле путей (design.md change `unify-client-host-paths`, D1, D2).

Записи `DirectoryListing` SHALL идти папками, затем файлами, по имени без учёта регистра; `.git` в них НЕ SHALL попадать (design.md change `add-file-preview-and-tree`, D1–D5, D8).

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

## ADDED Requirements

### Requirement: Путь в детали строки инструмента по стилю cwd сессии
Деталь строки инструмента (`ToolRowFormatter.format`, `lib/src/transcript/tool_row.dart`) SHALL показывать путь относительно `cwd` сессии в стиле `cwd`: корень диска (`X:\`, `X:/`) или UNC — `p.windows.relative` с разделителем `\` и без учёта регистра, иначе — `p.posix.relative` (design.md change `unify-client-host-paths`, D1; стиль путей хоста агента — D6, D7 change `unify-host-paths`). Правило SHALL действовать для пути из мест вызова (`ToolCallView.paths`) и для путей из `rawInput` (`path`, `source`, `destination`). `relative` SHALL вызываться только для пути, который `isWithin` `cwd`; при пустом `cwd`, для пути, равного `cwd`, относительного, с другого диска или вне `cwd` деталь SHALL показывать путь как есть, без исключения (D2). Путь ядра из `rawInput` (`/c/proj/…` при `cwd` `C:\proj`) kit НЕ SHALL переводить в форму хоста (D3). `package:path` SHALL использоваться в `lib/src/transcript/` только в `tool_row.dart` и только через явные контексты `p.posix` и `p.windows`.

#### Scenario: Место вызова Windows в детали строки
- **WHEN** `ToolRowFormatter.format` получает вызов `read` с местом вызова `C:\proj\src\a.dart` (`ToolCallView.paths`) при `cwd` `C:\proj`
- **THEN** деталь строки — `src\a.dart`, а не абсолютный путь

#### Scenario: Путь из rawInput на Windows
- **WHEN** `ToolRowFormatter.format` получает вызов `read` без мест вызова с `rawInput` `{"path": "C:\\proj\\src\\a.dart", "offset": 10, "limit": 20}` при `cwd` `C:\proj`
- **THEN** деталь строки — `src\a.dart:10-29`

#### Scenario: Путь ядра из rawInput показывается как есть
- **WHEN** `ToolRowFormatter.format` получает вызов `read` без мест вызова с `rawInput.path` `/c/proj/src/a.dart` при `cwd` `C:\proj`
- **THEN** деталь строки — `/c/proj/src/a.dart`, а не `\c\proj\src\a.dart` и не `src\a.dart`

#### Scenario: Сырой путь вне cwd без исключения
- **WHEN** `ToolRowFormatter.format` получает вызов `search` с `rawInput` `{"pattern": "x", "path": "src"}` и вызов `move` с `rawInput` `{"source": "D:\\x", "destination": "C:\\proj\\b"}` при `cwd` `C:\proj`
- **THEN** детали строк — `"x" in src` и `D:\x → b`, исключение не бросается

#### Scenario: Относительный сырой путь при cwd POSIX
- **WHEN** `ToolRowFormatter.format` получает вызов `search` с `rawInput` `{"pattern": "x", "path": "lib"}` при `cwd` `/work/app`
- **THEN** деталь строки — `"x" in lib`, исключение не бросается

### Requirement: Буква диска в результате relative
Результат `relative` с буквой диска НЕ SHALL считаться относительным путём: `relativeToRoot` SHALL переходить к следующей базе (в конце — `null`), деталь строки инструмента — показывать исходный путь. Стиль `p.windows`: отказ при `rootPrefix` или `:` в сегменте. Стиль `p.posix`: отказ только при сегменте-букве диска (`C:`), прочие `:` и `\` — символы имени (design.md, D2).

#### Scenario: Другой диск внутри cwd Windows
- **WHEN** `relativeToRoot` и `ToolRowFormatter.format` (вызов `read` с местом вызова) получают `C:\proj\D:\evil\x`, `C:\proj\C:evil` или `C:\proj\D:` при `cwd` сессии и каноническом корне `C:\proj`
- **THEN** `relativeToRoot` для каждого даёт `null`, деталь строки — исходный путь, а не `D:\evil\x`, `C:evil` или `D:`

#### Scenario: Двоеточие в имени файла POSIX
- **WHEN** `relativeToRoot` и `ToolRowFormatter.format` (вызов `read` с местом вызова) получают `/work/app/lib/a:b.dart` при `cwd` сессии и каноническом корне `/work/app`
- **THEN** результат `relativeToRoot` и деталь строки — `lib/a:b.dart`

#### Scenario: Сегмент-буква диска POSIX
- **WHEN** `relativeToRoot` и `ToolRowFormatter.format` (вызов `read` с местом вызова) получают `/proj/C:/Windows` при `cwd` сессии и каноническом корне `/proj`
- **THEN** `relativeToRoot` даёт `null`, деталь строки — `/proj/C:/Windows`
