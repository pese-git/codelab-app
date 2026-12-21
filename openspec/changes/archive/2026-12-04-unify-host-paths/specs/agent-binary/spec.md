## ADDED Requirements

### Requirement: Рабочий каталог бинаря вне модели путей
`codelab-agent serve` SHALL проверять текущий каталог процесса `HostPaths.toCore` варианта ОС (`localHostPaths`) до загрузки конфига, создания логгера и сборки ядра (design.md change `unify-host-paths`, D6 «Рабочий каталог хоста»). Отказ SHALL завершать процесс кодом `64` со строкой stderr `codelab-agent: the working directory is not supported: <причина>`, где причина — `UNC and device paths` для `unc` и `device`, `invalid Windows path segment` для `invalidSegment`, иначе `not an absolute path`. Путь в сообщение НЕ SHALL попадать. Процесс НЕ SHALL завершаться необработанным `ArgumentError` конструктора `LocalExecutionEnv`.

#### Scenario: Запуск из UNC-каталога
- **WHEN** на Windows `codelab-agent serve --stdio` запускается с текущим каталогом `\\server\share\proj`
- **THEN** код выхода `64`, stderr содержит `codelab-agent: the working directory is not supported: UNC and device paths`, конфиг не читается, транспорт не открывается (проверка — чистая функция над строкой каталога с `HostPaths.windows`, тест идёт на Linux; настоящий UNC-каталог — ручная приёмка, задача 4.12)

#### Scenario: Обычный каталог
- **WHEN** `codelab-agent serve --stdio` запускается из `C:\work\proj` на Windows или из `/work/proj` на POSIX
- **THEN** проверка проходит, и запуск идёт как раньше
