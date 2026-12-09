## ADDED Requirements

### Requirement: Запрет сна во время активной сессии на странице General

Страница «Settings › General» SHALL иметь переключатель «Keep the computer awake while a session is working» (`settings-general-keep-awake`) — настройку app `codelab.keep_awake.during_turn` в `shared_preferences` (`bool`, по умолчанию включено; во включённом состоянии ключ удаляется, как у `codelab.workspace.reopen_last_project`). Подпись SHALL пояснять: `On: prevent system sleep while a session's turn is running. Off: let the system sleep as usual.`

Настройка влияет только на машину, где работает desktop: лок держит бодрым локальный компьютер. В режиме WebSocket к удалённому агенту настройка НЕ SHALL пытаться влиять на сон удалённого хоста — это вне объёма и вне контроля клиента (design.md D6). Лок берётся, когда в любой сессии этого окна (включая фоновые ws-сессии) идёт ход или ждёт approval, чтобы пользователь не терял локальный стриминг и UI.

Когда настройка включена, desktop SHALL удерживать системный wake lock через порт `SystemSleepBlocker` (platform-integration), пока хотя бы в одной сессии идёт ход или сессия ждёт approval (активная сессия для keep-awake — ход ИЛИ ожидание approval, design.md D6/Q2); лок SHALL освобождаться, когда таких сессий не осталось, а также при удалении сессии, разрыве соединения и выходе из app (`AppExitHandler`). Контроллер лока SHALL быть идемпотентным и ref-counted: один системный лок на любое число активных сессий. Выключение настройки SHALL немедленно освобождать лок. Сбой `SystemSleepBlocker` SHALL логироваться (`keepawake.acquire.failed`, без путей) и НЕ SHALL ронять ход и НЕ SHALL показывать ошибку пользователю. На платформе без поддержки (`isSupported == false`) переключатель SHALL быть недоступен с пояснением.

Переключение SHALL сразу записывать значение. Сбой записи SHALL оставлять переключатель в выбранном положении и показывать `Couldn't save this setting.` с кнопкой `Retry` (`settings-general-keep-awake-retry`).

#### Scenario: Лок берётся на время хода

- **WHEN** настройка включена, и в сессии начинается ход
- **THEN** `SystemSleepBlocker.acquire` вызван, и после завершения хода (когда активных сессий не осталось) вызван `release`

#### Scenario: Один лок на несколько сессий

- **WHEN** ход идёт в двух сессиях одновременно, затем один завершается
- **THEN** лок остаётся удержанным, пока не завершится и второй ход (ref-counted, один системный лок)

#### Scenario: Выключение освобождает лок

- **WHEN** лок удержан, и пользователь выключает «Keep the computer awake …»
- **THEN** лок немедленно освобождается, значение записано

#### Scenario: Сбой блокировщика не роняет ход

- **WHEN** `SystemSleepBlocker.acquire` бросает ошибку при старте хода
- **THEN** ход продолжается, записан лог `keepawake.acquire.failed`, пользователю ошибка не показана

## MODIFIED Requirements

### Requirement: Страница «General»: состав и порядок
Страница «General» группы «App» SHALL показывать блоки в таком порядке (артборд «26 Settings — General»; design.md change `add-app-general-page`, D17; design.md change `add-app-legal-page`, D9; design.md change `add-session-management-actions`, D6):
1. InfoBar `settings-general-shared-info` и блок «Agent defaults» (`settings-general-agent-defaults`) — требования «Умолчания агента на странице «General»: …»;
2. блок «Interface» со строкой «Language» (`settings-general-language`, spec app-settings «Язык интерфейса app»); строка и её поведение этим требованием не меняются;
3. блок «Startup and files» со строками «Reopen the last project and its tabs» (`settings-general-reopen-last-project`) и «Keep the computer awake while a session is working» (`settings-general-keep-awake`, требование «Запрет сна во время активной сессии на странице General»); на платформе без поддержки wake lock (`isSupported == false`) вторая строка недоступна с пояснением, но из состава не исчезает;
4. блок «Privacy» (`settings-general-privacy`) со строкой «No telemetry» (`settings-general-no-telemetry`): описание `The app, the CLI and the agent send no usage analytics or crash reports. Prompts and files go only to the provider and tools you set up.` и ссылка «Privacy policy» (`settings-general-privacy-policy`), которая открывает страницу «Legal» на вкладке «Privacy policy»;
5. раздел «About» (`settings-general-about`).

Строка без поведения в текущей сборке НЕ SHALL показываться (SETUP-17). Строки «When I press Enter during a turn», «Sidebar opens on» и «Send crash reports» НЕ SHALL показываться (design.md change `add-app-general-page`, D8, D17; E-21). У строки «No telemetry» нет переключателя: телеметрии нет, и выключать нечего. Блок, в котором не осталось видимых строк, SHALL быть скрыт вместе с заголовком.

Поиск «Find a setting» SHALL находить «General» по английским ключевым словам `language`, `budget`, `steps`, `compaction`, `subagent`, `log level`, `startup`, `reopen`, `ignored`, `about`, `version`, `license`, `diagnostics`, `telemetry`, `keep awake`, `sleep` при любом языке интерфейса, а при русском интерфейсе — ещё по русским `язык`, `бюджет`, `шаги`, `сжатие`, `субагент`, `уровень журнала`, `запуск`, `открывать`, `игнорируемые`, `о программе`, `версия`, `лицензия`, `диагностика`, `телеметрия`, `не спать`, `сон`. Слова обоих языков SHALL храниться в каталогах ARB `en` и `ru` (`settingsSearchKeywordsGeneral`, список через запятую; spec app-settings «Навигация настроек», change `add-desktop-localization`).

Все тексты страницы SHALL браться из каталогов ARB `en` и `ru` (spec app-settings «Локализация интерфейса app»). Ключи конфигурации, значения, источники `default`, `user`, `project`, `local`, `config`, `env`, пути и версии SHALL показываться как есть.

#### Scenario: Порядок блоков
- **WHEN** встроенный агент подключён, проект выбран, и пользователь открывает «General»
- **THEN** сверху вниз идут `settings-general-shared-info`, `settings-general-agent-defaults`, `settings-general-language`, `settings-general-reopen-last-project`, `settings-general-keep-awake`, `settings-general-no-telemetry`, `settings-general-about`; строк Enter во время хода, «Sidebar opens on» и «Send crash reports» нет

#### Scenario: Поиск по ключевому слову keep awake
- **WHEN** пользователь вводит `keep awake` в «Find a setting»
- **THEN** в навигации остаётся «General», а выбор результата открывает её
