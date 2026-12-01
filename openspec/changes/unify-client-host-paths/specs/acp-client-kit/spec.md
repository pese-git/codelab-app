## ADDED Requirements

### Requirement: Стиль путей места вызова по cwd сессии
`relativeToRoot` и деталь строки инструмента (`ToolRowFormatter`) в `codelab_client_core` SHALL сравнивать абсолютные пути агента контекстом `p.windows` (`package:path`), если `cwd` сессии начинается с корня диска или с UNC, иначе — контекстом `p.posix` (design.md change `unify-client-host-paths`, D1; стиль путей хоста агента — D6, D7 change `unify-host-paths`). Kit SHALL использовать только явные контексты `p.posix` и `p.windows` и оставаться без `dart:io`.

#### Scenario: Место вызова Windows внутри проекта
- **WHEN** `relativeToRoot` получает `C:\proj\lib\a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат — `lib/a.dart`

#### Scenario: Регистр и разделители Windows
- **WHEN** `relativeToRoot` получает `c:/Proj/lib/a.dart` при `cwd` сессии `C:\proj` (корень диска со `\`) и `C:/proj` (корень диска с `/`)
- **THEN** в обоих случаях результат — `lib/a.dart`: сравнение без учёта регистра, `/` и `\` равнозначны

#### Scenario: cwd сессии UNC
- **WHEN** `relativeToRoot` получает `\\server\share\proj\lib\a.dart` при `cwd` сессии `\\server\share\proj`
- **THEN** результат — `lib/a.dart`

#### Scenario: Деталь строки инструмента на Windows
- **WHEN** `ToolRowFormatter.format` получает вызов `read` с `locations[0].path` `C:\proj\src\a.dart` при `cwd` `C:\proj`
- **THEN** деталь строки — `src\a.dart` (`p.windows.relative`, разделитель ОС пути), а не абсолютный путь

#### Scenario: POSIX без изменений
- **WHEN** `relativeToRoot` получает `/private/tmp/w/lib/a.dart` при `cwd` сессии `/tmp/w` и каноническом корне `/private/tmp/w`
- **THEN** результат — `lib/a.dart`

### Requirement: Результат relativeToRoot
`relativeToRoot` SHALL возвращать POSIX-путь от корня с разделителем `/`, прошедший `normalizeRelativePath`, а для пути вне `cwd` сессии и вне канонического корня — `null`, в любом стиле путей.

#### Scenario: Соседний каталог Windows
- **WHEN** `relativeToRoot` получает `C:\proj_evil\a.dart` при `cwd` сессии `C:\proj` и каноническом корне `C:\proj`
- **THEN** результат — `null`

#### Scenario: Разделитель результата на Windows
- **WHEN** `relativeToRoot` получает `C:\proj\lib\src\a.dart` при `cwd` сессии `C:\proj`
- **THEN** результат — `lib/src/a.dart` с `/`, а не `lib\src\a.dart`
