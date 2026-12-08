## ADDED Requirements

### Requirement: Цель выпуска windows-arm64
Выпуск SHALL собирать app, `codelab` и `codelab-agent` для цели `windows-arm64` на нативном раннере `windows-11-arm`, без кросс-компиляции (design.md change `add-windows-arm64-release`, D2, D3, D8). App собирает `build-desktop`, CLI и агента — `build-cli` с дымовыми проверками «Артефакты выпуска» на том же раннере. Файлы `windows-x64` не меняются.

#### Scenario: Нативная сборка CLI и агента arm64
- **WHEN** `release.yml` запущен через `workflow_dispatch`, и джоб `build-cli (windows-arm64)` завершён
- **THEN** `codelab --version` печатает `codelab <версия>`, `initialize` возвращает версию агента `<версия>`, и артефакт `build-cli-windows-arm64` загружен

#### Scenario: Нативная сборка app arm64
- **WHEN** джоб `build-desktop (windows-arm64)` того же запуска завершён
- **THEN** каталог `apps/codelab_desktop/build/windows/arm64/runner/Release` содержит `codelab_desktop.exe`, и артефакт `build-desktop-windows-arm64` загружен

#### Scenario: Цель arm64 удалена из матрицы
- **WHEN** тест сторожа читает `release.yml`, где в матрице `build-desktop` или `build-cli` нет цели `windows-arm64` на `windows-11-arm` с `PROCESSOR_ARCHITECTURE` `ARM64`
- **THEN** `fvm dart run melos run guard` падает и называет джоб и недостающее (`release_workflow_test.dart`)

### Requirement: Проверка архитектуры Windows-бинарей
До загрузки артефакта каждой цели Windows шаг SHALL читать поле `Machine` PE-заголовка и печатать его в журнал (design.md, D4):
- в `build-cli` — у `codelab.exe` и `codelab-agent.exe`;
- в `build-desktop` — у каждого `.exe` и `.dll` каталога `Release`.

Ожидается `0xAA64` для `windows-arm64` и `0x8664` для `windows-x64`. Несовпадение или отсутствие файла SHALL делать джоб красным с `::error::`, где файл, ожидаемое и найденное значение. Артефакт НЕ SHALL загружаться.

#### Scenario: Архитектура в журнале
- **WHEN** джобы `build-cli` и `build-desktop` целей `windows-arm64` и `windows-x64` одного запуска завершены
- **THEN** журналы arm64-целей содержат `Machine: 0xAA64` для каждого проверенного файла, а журналы x64-целей — `Machine: 0x8664`

#### Scenario: Тихая x64-сборка на ARM-раннере
- **WHEN** на раннере `windows-11-arm` собран `codelab_desktop.exe` или `codelab.exe` с `Machine: 0x8664`
- **THEN** джоб этой цели красный с аннотацией `::error::`, которая называет файл, `0xAA64` и `0x8664`, и артефакт цели не загружается

#### Scenario: Проверка архитектуры удалена
- **WHEN** тест сторожа читает `release.yml`, где у `build-desktop` или `build-cli` нет шага Windows с проверкой поля `Machine` (`AA64` и `8664`)
- **THEN** `fvm dart run melos run guard` падает и называет джоб (`release_workflow_test.dart`)

### Requirement: Файлы выпуска Windows arm64
Выпуск SHALL содержать для цели `windows-arm64` (design.md, D5):
- `codelab-app-<версия>-windows-arm64.zip` — весь подписанный каталог `Release`;
- `codelab-app-<версия>-windows-arm64.msix`;
- `codelab-cli-<версия>-windows-arm64.zip` — подписанные `codelab.exe` и `codelab-agent.exe`.

Все три имени SHALL входить в перечень полноты `checksums`, в `SHA256SUMS` и в аттестации. Промежуточные артефакты `build-cli-windows-arm64` и `build-desktop-windows-arm64` НЕ SHALL попадать в выпуск напрямую.

#### Scenario: Неполный выпуск без arm64
- **WHEN** `release.yml` запущен push тега, а среди файлов выпуска нет `codelab-cli-<версия>-windows-arm64.zip`
- **THEN** `checksums` красный с аннотацией `::error::`, которая называет `codelab-cli-<версия>-windows-arm64.zip`; `publish` не запускается

#### Scenario: Промежуточный артефакт arm64 в выпуске
- **WHEN** тест сторожа читает `release.yml`, где `checksums` скачивает `build-desktop-windows-arm64`
- **THEN** `fvm dart run melos run guard` падает и называет артефакт (`release_workflow_test.dart`)

### Requirement: Архитектура пакетов MSIX
Каждый вызов `msix:create` в `release.yml` SHALL передавать `--architecture` явно: `x64` для `windows-x64`, `arm64` для `windows-arm64` (design.md, D6). Пакет `windows-arm64` SHALL собираться с теми же параметрами релиза, что `windows-x64`. До загрузки `.msix` шаг SHALL сверять `ProcessorArchitecture` в `AppxManifest.xml` с целью; расхождение делает джоб красным. `Name`, `Publisher` и `Version` пакетов двух архитектур одной версии SHALL совпадать.

#### Scenario: Архитектура пакета MSIX
- **WHEN** `codelab-app-<версия>-windows-arm64.msix` и `codelab-app-<версия>-windows-x64.msix` одного запуска распакованы
- **THEN** у первого в `AppxManifest.xml` `ProcessorArchitecture="arm64"`, у второго — `"x64"`, а `Name`, `Publisher` и `Version` у них совпадают

#### Scenario: msix:create без явной архитектуры
- **WHEN** тест сторожа читает `release.yml`, где шаг `msix:create` не передаёт `--architecture`
- **THEN** `fvm dart run melos run guard` падает и называет шаг (`release_workflow_test.dart`)

### Requirement: Подпись файлов Windows arm64
`sign-windows` SHALL подписывать и проверять файлы цели `windows-arm64` по правилам «Подпись и нотаризация артефактов» и тем же сертификатом, что `windows-x64` (design.md, D7). Подписываются `codelab_desktop.exe`, DLL плагинов (кроме `flutter_windows.dll`), `codelab.exe`, `codelab-agent.exe` и `.msix`. Архивы и `.msix` SHALL собираться из подписанного содержимого. Для `workflow_dispatch` действует режим без секретов, как для `windows-x64`.

#### Scenario: Подпись arm64 проверена
- **WHEN** `sign-windows` выполнен для события `push` с секретами
- **THEN** `signtool verify /pa` проходит для `codelab_desktop.exe` и DLL плагинов каталога `Release` цели `windows-arm64`, для `codelab.exe` и `codelab-agent.exe` этой цели и для `codelab-app-<версия>-windows-arm64.msix`. У каждой подписи есть отметка времени RFC 3161, а `Publisher` манифеста совпадает с Subject подписи. Иначе джоб красный

### Requirement: Примечание выпуска об архитектурах Windows
Абзац о форматах Windows в теле GitHub Release SHALL (design.md, D5):
- называть, какие файлы (`windows-x64` или `windows-arm64`) для какого процессора ПК — для app и для CLI;
- называть для `windows-arm64` только Windows 11;
- требовать при переходе с x64-`.msix` на arm64-`.msix` сначала удалить x64-пакет, а не ставить arm64 поверх.

#### Scenario: Примечание называет архитектуры Windows
- **WHEN** `publish` формирует тело выпуска, среди файлов которого есть файлы Windows обеих архитектур
- **THEN** абзац о форматах Windows называет файлы `windows-x64` и `windows-arm64`, процессоры, для которых они предназначены, и Windows 11 для `windows-arm64`

#### Scenario: Переход с x64-пакета
- **WHEN** пользователь ARM-ПК с установленным x64-`.msix` читает тело выпуска
- **THEN** абзац о форматах Windows велит удалить x64-пакет до установки `codelab-app-<версия>-windows-arm64.msix` и не ставить его поверх
