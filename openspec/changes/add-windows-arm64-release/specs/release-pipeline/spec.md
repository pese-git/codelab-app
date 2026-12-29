## ADDED Requirements

### Requirement: Цель выпуска windows-arm64
Выпуск SHALL собирать app, `codelab` и `codelab-agent` для цели `windows-arm64` на нативном раннере `windows-11-arm`, без кросс-компиляции (design.md change `add-windows-arm64-release`, D2, D3, D8). App собирает `build-desktop`, CLI и агента — `build-cli` с дымовыми проверками «Артефакты выпуска» на том же раннере. Для обеих целей применяются одинаковые правила подписи.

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
- `codelab-app-<версия>-windows-arm64.zip` — весь каталог `Release`;
- `codelab-cli-<версия>-windows-arm64.zip` — `codelab.exe` и `codelab-agent.exe`.

Оба имени SHALL входить в перечень полноты `checksums`, в `SHA256SUMS` и в аттестации. Промежуточные артефакты `build-cli-windows-arm64` и `build-desktop-windows-arm64` НЕ SHALL попадать в выпуск напрямую. Публикация MSIX отложена для обеих архитектур. Ни один MSIX НЕ SHALL попадать в перечень полноты, `SHA256SUMS`, аттестации или выпуск.

#### Scenario: Неполный выпуск без arm64
- **WHEN** `release.yml` запущен push тега, а среди файлов выпуска нет `codelab-cli-<версия>-windows-arm64.zip`
- **THEN** `checksums` красный с аннотацией `::error::`, которая называет `codelab-cli-<версия>-windows-arm64.zip`; `publish` не запускается

#### Scenario: Промежуточный артефакт arm64 в выпуске
- **WHEN** тест сторожа читает `release.yml`, где `checksums` скачивает `build-desktop-windows-arm64`
- **THEN** `fvm dart run melos run guard` падает и называет артефакт (`release_workflow_test.dart`)

#### Scenario: Выпуск только с архивами Windows
- **WHEN** присутствуют все четыре ZIP Windows и остальные обязательные файлы, а MSIX отсутствует
- **THEN** проверка полноты проходит, все четыре ZIP входят в суммы и аттестации

#### Scenario: Диагностический пакет попал в выпуск
- **WHEN** в перечне выпуска или файлах для публикации обнаружен MSIX любой архитектуры
- **THEN** проверка завершается ошибкой до публикации

### Requirement: Архитектура пакетов MSIX
Только при `workflow_dispatch` джоб `build-desktop` SHALL собирать два неподписанных диагностических пакета без окружения `release` и секретов. Они остаются отдельными артефактами прогона. На тегах упаковка MSIX запрещена.
Каждый вызов `msix:create` в `release.yml` SHALL передавать `--architecture` явно: `x64` для `windows-x64`, `arm64` для `windows-arm64` (design.md, D6). Пакет `windows-arm64` SHALL собираться с теми же параметрами пробной упаковки, что `windows-x64`. До загрузки `.msix` шаг SHALL сверять `ProcessorArchitecture` в `AppxManifest.xml` с целью; расхождение делает джоб красным. `Name`, `Publisher` и `Version` пакетов двух архитектур одной версии SHALL совпадать.

#### Scenario: Архитектура пакета MSIX
- **WHEN** `codelab-app-<версия>-windows-arm64.msix` и `codelab-app-<версия>-windows-x64.msix` одного пробного запуска распакованы
- **THEN** у первого в `AppxManifest.xml` `ProcessorArchitecture="arm64"`, у второго — `"x64"`, а `Name`, `Publisher` и `Version` у них совпадают

#### Scenario: msix:create без явной архитектуры
- **WHEN** тест сторожа читает `release.yml`, где шаг `msix:create` не передаёт `--architecture`
- **THEN** `fvm dart run melos run guard` падает и называет шаг (`release_workflow_test.dart`)

### Requirement: Подпись файлов Windows arm64
Для обеих архитектур SHALL применяться единый выход `windows_signing_mode` из `verify` по требованию «Режим подписи Windows» (D7). Только при проверенном теге версии 0.x и явном `vars.WINDOWS_SIGNING_MODE=unsigned` допускается выпуск без подписи Windows. Для `signed`, отсутствующего или пустого значения и любой версии с major ≥ 1 подпись обязательна. Неизвестное значение на теге SHALL останавливать выпуск до сборки. Ошибка подписи НЕ SHALL включать режим `unsigned`.

В режиме `signed` джоб `sign-windows` SHALL подписывать PE-файлы arm64 тем же сертификатом, что x64, и проверять их до сборки ZIP. В режиме `unsigned` и в пробном прогоне `pack-windows` SHALL собирать оба ZIP каждой архитектуры без окружения `release`, секретов подписи и OIDC. Для Windows `checksums` SHALL использовать только результат выбранного джоба при его успехе и пропуске второго.

#### Scenario: Предварительный выпуск без подписи
- **WHEN** тег `v0.1.1` прошёл проверку и задано `unsigned`
- **THEN** `pack-windows` собирает четыре ZIP, `sign-windows` пропущен и проверка архитектуры, полнота, суммы и аттестации обязательны

#### Scenario: Подпись обязательна с major 1
- **WHEN** для `v1.0.0-rc.1`, `v1.0.0` или более поздней версии задано `unsigned`
- **THEN** workflow предупреждает, выбирает `sign-windows` для обеих архитектур и пропускает `pack-windows`

#### Scenario: Подпись arm64 проверена
- **WHEN** выбран `sign-windows`, в том числе для тега 0.x без заданного режима
- **THEN** `signtool verify /pa` проходит для `codelab_desktop.exe`, DLL плагинов (кроме `flutter_windows.dll`), `codelab.exe` и `codelab-agent.exe` цели arm64. У каждой подписи есть отметка времени RFC 3161. При ошибке выпуск остановлен

#### Scenario: Подмена результата подписи исключена
- **WHEN** выпуск требует подписи, но `sign-windows` завершился ошибкой, отменён или пропущен, либо оба Windows-джоба выполнились
- **THEN** архивы из `pack-windows` не принимаются, выпуск не публикуется

### Requirement: Примечание выпуска об архитектурах Windows
Абзац о форматах Windows в теле GitHub Release SHALL (design.md, D5):
- называть, какие файлы (`windows-x64` или `windows-arm64`) для какого процессора ПК — для app и для CLI;
- называть для `windows-arm64` только Windows 11;
- явно предупреждать об отсутствии подписи Windows при `unsigned` и НЕ SHALL предлагать установку MSIX.

#### Scenario: Примечание называет архитектуры Windows
- **WHEN** `publish` формирует тело выпуска
- **THEN** оно называет ZIP `windows-x64` и `windows-arm64`, соответствующие процессоры и Windows 11 для arm64, без инструкций по установке MSIX

#### Scenario: Предупреждение о неподписанных файлах
- **WHEN** для выпуска выбран `unsigned`
- **THEN** примечание явно предупреждает об отсутствии цифровой подписи Windows для обеих архитектур и возможных предупреждениях ОС
