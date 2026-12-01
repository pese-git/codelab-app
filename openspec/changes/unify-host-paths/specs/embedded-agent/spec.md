## ADDED Requirements

### Requirement: Папка запуска встроенного агента вне модели путей
`localEmbeddedAgentOpener` SHALL проверять `cwd` открывателя `HostPaths.toCore` варианта ОС до загрузки конфига, чтения секретов и создания окружения (design.md change `unify-host-paths`, D6 «Рабочий каталог хоста»). Отказ SHALL давать `EmbeddedAgentConfigException` с проблемой источника `cwd` и текстом `the working directory is not supported: <причина>` (причины — как у бинаря: `UNC and device paths`, `invalid Windows path segment`, `not an absolute path`), без пути, а НЕ SHALL давать `ArgumentError` конструктора `LocalExecutionEnv`. Открыватели SHALL передавать один экземпляр стиля путей в `EmbeddedAgentConfig.hostPaths`, базовое окружение, фабрику окружения сессии и адаптеры конфигурации (design.md, D7 «Один стиль на хост»).

#### Scenario: Папка запуска на UNC
- **WHEN** desktop или CLI на Windows открывает встроенного агента с `cwd` `\\server\share\proj`
- **THEN** открытие завершается `EmbeddedAgentConfigException`, в тексте `the working directory is not supported: UNC and device paths`, конфиг не читается, агент не создаётся (проверка — чистая функция с `HostPaths.windows`, тест идёт на Linux)

#### Scenario: Один стиль путей у сервера и окружения
- **WHEN** тест открывателя собирает встроенного агента
- **THEN** `hostPaths` сервера, базового окружения и окружения сессии из фабрики — один и тот же вариант (`identical`)
