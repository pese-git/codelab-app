## ADDED Requirements

### Requirement: Папка удалённого профиля в CLI

REPL, TUI и headless SHALL выбирать профиль до проверки локальной папки. `--remote-cwd <path>` с явно выбранным внешним профилем без сохранённой удалённой папки SHALL создавать удалённый профиль только на этот запуск. `codelab profiles add <id> <адрес или команда> --remote-cwd <path>` SHALL сохранять удалённый профиль. Список и просмотр SHALL отличать его от локального, показывая путь с очисткой терминала и без вывода секретов. Справка SHALL объяснять выбор папки и требования к агенту.

Запрещены сочетания удалённого режима с `-C`/`--cwd`, флага с уже сохранённой удалённой папкой, встроенным агентом, отсутствующим `-a` при запуске сессии и неподдерживаемыми подкомандами. При неверных аргументах CLI SHALL завершиться с кодом 64 до запуска агента и записи профиля. Для `--resume` и `--continue` применяется та же папка. Путь к локальному входу `-f` и пользовательская история НЕ SHALL разрешаться относительно пути агента. Клиентские команды и подсказки НЕ SHALL обращаться по удалённому пути к локальному диску или оболочке.

#### Scenario: WebSocket с проектом только у агента

- **WHEN** клиент запускает `-a ws://127.0.0.1:18765 --remote-cwd /srv/project -p hi` и путь неизвестен клиентскому адаптеру папок
- **THEN** в `session/new` приходит `/srv/project`, одобрения подчиняются политике headless, в stdout только ответ агента, нет локального создания папки

#### Scenario: Сохранённый SSH

- **WHEN** пользователь добавляет профиль `build` с командой `stdio:ssh -T host codelab-agent serve --stdio --local-exec --workspace-root /srv` и `--remote-cwd /srv/project`, затем запускает `-a build --continue` в каждом интерактивном режиме
- **THEN** локальный процесс запускается без установки удалённого каталога, список и загрузка относятся к `/srv/project`, локальные недавние проекты не меняются

#### Scenario: Конфликт параметров

- **WHEN** клиенту передали `--remote-cwd` с `-C`, `-a embedded`, `config check`, `test-scenario` или неверным путём
- **THEN** код 64, stderr объясняет отказ, stdout пуст, нет процесса агента, записи профиля и локального чтения конфигурации проекта

#### Scenario: Агент отказал

- **WHEN** агент отклоняет папку с `cwdOutsideWorkspaceRoots`
- **THEN** CLI применяет существующий путь ошибки сессии, не переходит на локальную папку и не повторяет запуск со встроенным агентом

## MODIFIED Requirements

### Requirement: Сессии в REPL
REPL SHALL создавать новую сессию в папке удалённого профиля, а в локальном режиме в `--cwd` (по умолчанию — текущая папка) или загружать сессию по `--resume <id>` (`session/load`) или последнюю сессию папки по `--continue` (`session/list`). `/sessions` SHALL печатать сессии папки с номерами и заголовками из `SessionSummaryView`; `/resume <n или id>` — загружать сессию; `/new` — создавать новую в той же папке; `/reconnect` — переподключаться и перезагружать активную сессию; `/profile <id> [--confirm]` — подключаться к другому профилю. Без поддержки `session/load` у агента `--resume`, `--continue` и `/resume` SHALL давать сообщение без запроса.

При смене назначения в REPL и TUI, если есть неотправленный ввод или хотя бы в одной открытой сессии идёт работа, есть очередь промптов либо ожидается одобрение, клиент SHALL требовать явного подтверждения командой `/profile <id> --confirm`.

#### Scenario: Подтверждение смены назначения при активном ходе
- **GIVEN** идёт ход, следующий промпт стоит в очереди, профиль `build` ведёт к другому удалённому проекту
- **WHEN** пользователь вводит `/profile build`
- **THEN** клиент сохраняет подключение, ход и очередь, предупреждает о потере состояния и возможном продолжении работы на сервере и подсказывает синтаксис `/profile <id> --confirm`
- **WHEN** пользователь вводит `/profile build --confirm`
- **THEN** клиент переключается на `build` без переноса прежних сессий, очереди и ответов на запросы разрешений

#### Scenario: Продолжить последнюю сессию
- **WHEN** в папке есть две сессии, и запускается `codelab --continue`
- **THEN** загружается более поздняя сессия, её история печатается, и новый промпт уходит в неё

### Requirement: Недавние проекты CLI
Требование записи применяется только в локальном режиме. В удалённом режиме CLI НЕ SHALL записывать проект в список недавних, даже если такой же каталог есть на клиенте.

Интерактивные режимы `codelab` — построчный REPL и `--ui tui` — SHALL записывать папку сессии в общий список недавних проектов `$CODELAB_HOME/recent_projects.json` через `JsonFileRecentProjectsStore` (acp-client-kit «Хранилище недавних проектов в CODELAB_HOME»). Запись SHALL выполняться один раз за запуск, в том числе с `--resume` и `--continue`: после мастера первого запуска и успешного подключения к агенту (`ClientWorkspace.connect` завершился без ошибки), до открытия или загрузки сессии. Если мастер завершил процесс или старт агента не удался (ошибка конфигурации встроенного агента, сбой запуска или подключения), записи нет. С `--resume` и `--continue` папка записывается и тогда, когда сессия не найдена или не загрузилась. Папка — проверенная папка сессии: `-C`/`--cwd` или текущая, абсолютный нормализованный путь (design.md change `share-recent-projects-store`, D6).

Headless (`-p`, `-f`, промпт из stdin без TTY), `test-scenario`, `config`, `provider`, `mcp`, `secret`, `profiles`, алиас `serve`, `--version` и `--help` НЕ SHALL создавать или менять `recent_projects.json`. Сбой записи (нечитаемый файл, ошибка ФС) НЕ SHALL менять поведение и код выхода. С `--verbose` SHALL печататься одна строка в stderr: `codelab: cannot record a recent project: <тип ошибки>`, без текста ошибки. Без `--verbose` вывода нет. Нечитаемый файл НЕ SHALL перезаписываться. Список CLI не показывает.

#### Scenario: REPL записывает папку
- **WHEN** `codelab -C <tmp>/proj` запускается на терминале с `CODELAB_HOME=<home>` и выходит по `/exit`
- **THEN** `<home>/recent_projects.json` содержит `<tmp>/proj` первой записью

#### Scenario: Полноэкранный режим записывает папку
- **WHEN** `codelab --ui tui` запускается на терминале в папке `<tmp>/proj` с `CODELAB_HOME=<home>` и завершается
- **THEN** `<home>/recent_projects.json` содержит `<tmp>/proj`

#### Scenario: Продолжение сессии записывает папку
- **WHEN** `codelab --continue -C <tmp>/proj` запускается на терминале с `CODELAB_HOME=<home>` и выходит по `/exit`
- **THEN** `<home>/recent_projects.json` содержит `<tmp>/proj` первой записью

#### Scenario: Неудачный старт не записывает папку
- **WHEN** `codelab -C <tmp>/proj` запускается на терминале с `CODELAB_HOME=<home>`, где нет `recent_projects.json`, и старт агента не удаётся: у встроенного агента не настроена модель (`EmbeddedAgentConfigException`) или профиль `stdio:` указывает несуществующую команду
- **THEN** процесс завершается с ненулевым кодом (`64` для ошибки конфигурации, `1` для сбоя запуска агента), а файла `<home>/recent_projects.json` нет

#### Scenario: Headless не трогает список
- **WHEN** `codelab -p hi -C <tmp>/proj` выполняется с `CODELAB_HOME=<home>`, где `recent_projects.json` отсутствует
- **THEN** код выхода не зависит от списка, а файла `<home>/recent_projects.json` нет

#### Scenario: Подкоманды не трогают список
- **WHEN** `codelab config check`, `codelab test-scenario` и `codelab profiles list` выполняются с `CODELAB_HOME=<home>`, где лежит `recent_projects.json`
- **THEN** байты `<home>/recent_projects.json` не изменились

#### Scenario: Нечитаемый файл не мешает REPL
- **WHEN** `<home>/recent_projects.json` содержит `{not json`, и `codelab --verbose` запускается на терминале с `CODELAB_HOME=<home>`
- **THEN** REPL работает как обычно, в stderr одна строка `codelab: cannot record a recent project: FormatException`, код выхода прежний, байты файла не изменились

### Requirement: Профили подключения CLI
Значение `--agent` (`-a`) SHALL разбираться так:
- `embedded` или `default` — `EmbeddedProfile(hostProfile: 'embedded-cli')`: встроенный агент в процессе CLI (требование «Встроенный агент в CLI»); `default` — алиас `embedded` (design.md change `add-app-settings-shell`, D21). Для выбора агента запись из `profiles.json` НЕ SHALL использоваться. При `default` файл читается только ради предупреждения о старой записи `default`, и любая ошибка этого чтения SHALL игнорироваться. При `embedded` файл НЕ SHALL читаться;
- `stdio:<команда> [аргументы]` — `StdioProfile` с разбором аргументов как в shell (кавычки, экранирование);
- `ws://…` или `wss://…` — `WebSocketProfile` со ссылкой `tokenRef: env:CODELAB_AGENT_TOKEN`: токен читается из переменной `CODELAB_AGENT_TOKEN`;
- иначе — id профиля из `$CODELAB_HOME/profiles.json` (`CODELAB_HOME` по умолчанию — `~/.codelab`), хранимого `JsonFileProfileStore`.

Без `--agent` SHALL всегда использоваться встроенный агент, как с `-a embedded` (решение пользователя 2026-11-04; design.md change `add-app-settings-shell`, D21; заменяет D13, п. 1 change `add-embedded-agent-mode`). Правило одно для REPL, `--ui tui`, `-p` и `test-scenario` (D13, п. 7). Без `--agent` CLI НЕ SHALL читать `profiles.json`, поэтому битый файл не мешает запуску встроенного агента. О неявном выборе встроенного агента и о смене правила CLI НЕ SHALL печатать отдельной строки: выбранный профиль виден с `--verbose` и командой `/profile` (D13, п. 8; D21, п. 2). Битый `profiles.json` — не JSON или JSON неверной структуры — при `-a <id>` SHALL давать код `64` с причиной, а не тихий переход на встроенного агента и не необработанное исключение. Внешний агент выбирается явно: `-a stdio:…`, `-a ws://…` или `-a <id>`.

Id `embedded` и `default` зарезервированы (`reservedProfileIds` kit). Запись с id `default`, лежащая в `profiles.json` от прежней версии, SHALL игнорироваться: `profiles list` её не показывает, `profiles show default` печатает встроенный профиль. При `codelab profiles list`, `codelab profiles show default` и `-a default`, если такая запись есть, CLI SHALL печатать в stderr одно предупреждение `profile "default" in profiles.json is ignored: default is the built-in agent; remove it with codelab profiles remove default`. Команду, аргументы, URL и `env` записи предупреждение НЕ SHALL содержать. Файл автоматически НЕ SHALL перезаписываться, а `codelab profiles remove default` SHALL удалять запись. Подсказки о смене правила выбора CLI НЕ SHALL печатать (D21, п. 2).

Токен WebSocket-профиля SHALL разрешать общий источник kit `ProfileSecretSource` по правилу `ProfileTokenRef` (design.md change `add-app-settings-shell`, D15). Ссылка `env:<NAME>` читает переменную окружения процесса для любого допустимого имени, поэтому профиль, созданный в codelab-app со ссылкой `env:DEVBOX_TOKEN`, работает в CLI. Ссылка `secret:<имя>` читает секрет из того же хранилища секретов агента, что codelab-app (`ClientSecretAccess` через `codelab_setup/io.dart`, порт `ProfileSecrets`; design.md change `add-provider-setup-ui`, D4, D13): переменная `CODELAB_SECRET_<…>`, затем бэкенд `secrets.backend`. Пустая или отсутствующая переменная, отсутствующий секрет и ссылка другого вида дают подключение без токена, как раньше. Для отсутствующего секрета `secret:` CLI SHALL перед подключением писать в stderr `codelab: profile <id> has no stored secret value; connecting without a token.` (с `--verbose` — и событие `connection_profile.token_secret_missing` с единственным полем `profile_id`; design.md change `add-provider-setup-ui`, D13). Правило одно для REPL, `--ui tui`, `-p` и `codelab test-scenario`: драйвер фикстур читает `secret:` из того же хранилища (`ClientSecretAccess`). У `codelab test-scenario` нет флага `--verbose`, поэтому драйвер фикстур выводит только строку предупреждения в stderr, без события журнала. Значение токена в stdout, stderr и журнал НЕ SHALL попадать. `codelab profiles show` SHALL печатать `token: env <NAME>`, `token: secret <имя> (set)` или `token: secret <имя> (missing)` (наличие — без чтения значения). Значение ссылки другого вида НЕ SHALL выводиться: `codelab profiles show` печатает `token: unrecognized token reference (not supported in this version)`, а диагностика называет только id профиля.

Команда `codelab profiles list|show <id>|add <id> <значение --agent>|remove <id>` SHALL работать без запуска агента; значение токена в `profiles.json` НЕ SHALL записываться. Id нового профиля в `profiles add` SHALL проходить общее правило kit `isValidProfileId` (`^[a-z0-9][a-z0-9._-]{0,63}$`); нарушение — код `64` с текстом правила. Профили, сохранённые раньше с другими id (например, с заглавными буквами), SHALL читаться, показываться и выбираться `-a <id>` как прежде, а формат их локальных записей НЕ SHALL меняться. Новые удалённые записи SHALL добавляться по требованию «Хранилище удалённых профилей» спецификации acp-client-kit. `embedded` в `profiles add` — ни как id, ни как значение — SHALL давать код `64` и `embedded is built in; use --agent embedded`; `default` — так же, код `64` и `default is the built-in agent; use --agent embedded`. Ошибка подключения SHALL давать понятное сообщение в stderr и код `1` (U-06); stdio-профиль в нём описывается командой и числом аргументов, без их значений (требование «Аргументы stdio-профиля в выводе CLI»).

#### Scenario: Без профиля по умолчанию запускается встроенный агент
- **WHEN** CLI из тестовой точки входа со сценарием модели (design.md change `add-embedded-agent-mode`, D8) запускается как `codelab -p hi` с временным `CODELAB_HOME` без `profiles.json`
- **THEN** ход проводит встроенный агент, дочерний процесс агента не запускается, stdout содержит ответ сценария, код `0`

#### Scenario: Без профиля и без конфига
- **WHEN** рабочий `codelab -p hi` запускается с пустым временным `CODELAB_HOME` (нет `profiles.json` и `config.yaml`)
- **THEN** код `64`, stdout пуст, stderr содержит проблему конфигурации встроенного агента и подсказку `Configure the embedded agent in <home>/config.yaml; check it with: codelab config check`; ни один процесс агента не запущен

#### Scenario: profiles.json неверной структуры при -a <id>
- **WHEN** `profiles.json` — корректный JSON неверной структуры (например, массив вместо объекта или профиль без обязательного поля), и запускается `codelab -a dev -p hi`
- **THEN** код `64`, stderr содержит причину чтения профилей, stdout пуст, агент не запускается

#### Scenario: Без --agent битый profiles.json не мешает встроенному агенту
- **WHEN** CLI из тестовой точки входа со сценарием модели запускается как `codelab -p hi`, а `profiles.json` в `CODELAB_HOME` — не JSON
- **THEN** ход проводит встроенный агент, код `0`, файл `profiles.json` не прочитан и не изменён

#### Scenario: -a default — встроенный агент
- **WHEN** `profiles.json` содержит запись `default` со `stdio:<scripted-агент>`, и запускаются `codelab -p hi` и `codelab -a default -p hi`
- **THEN** обе команды проводит встроенный агент, процесс из записи не запускается; вторая пишет в stderr одно предупреждение `profile "default" in profiles.json is ignored: default is the built-in agent; remove it with codelab profiles remove default` без команды записи; первая предупреждения не пишет и `profiles.json` не читает

#### Scenario: default зарезервирован в profiles add
- **WHEN** выполняются `codelab profiles add default stdio:x` и `codelab profiles add x default`
- **THEN** обе дают код `64` и `default is the built-in agent; use --agent embedded`, `profiles.json` не изменён

#### Scenario: Старая запись default в списке
- **WHEN** `profiles.json` содержит записи `default` (stdio, команда `/opt/secret-agent`) и `dev`, и выполняются `codelab profiles list` и `codelab profiles show default`
- **THEN** список содержит `dev` и не содержит `default`; `show default` печатает встроенный профиль; каждая команда пишет одно предупреждение в stderr, ни одно не содержит `/opt/secret-agent`, файл не изменён

#### Scenario: Удаление старой записи default
- **WHEN** при той же старой записи выполняется `codelab profiles remove default`
- **THEN** код `0`, `profiles.json` больше не содержит `default`, а следующий `codelab profiles list` не пишет предупреждения

#### Scenario: Встроенный агент явно
- **WHEN** запускается `codelab -a embedded -p hi` при профиле `default` в `profiles.json`
- **THEN** ход проводит встроенный агент, процесс из `default` не запускается, `profiles.json` не читается (при `-a embedded`)

#### Scenario: embedded нельзя сохранить профилем
- **WHEN** выполняется `codelab profiles add x embedded` или `codelab profiles add embedded stdio:x`
- **THEN** код `64`, в stderr — `embedded is built in; use --agent embedded`, `profiles.json` не изменён

#### Scenario: Профиль stdio с кавычками
- **WHEN** выполняется `codelab profiles add py 'stdio:python -m "codelab agent" --stdio'`
- **THEN** код `0`; запись `py` в `$CODELAB_HOME/profiles.json` хранит `command` `python` и `args` `["-m", "codelab agent", "--stdio"]`; следующий `codelab profiles show py` печатает `command: python` и `args: 3 (values hidden)`

#### Scenario: Агент не запускается
- **WHEN** запускается `codelab -p hi --agent 'stdio:/nonexistent/agent --stdio'`
- **THEN** код выхода `1`, stdout пуст, stderr содержит `codelab: cannot start the agent "/nonexistent/agent" with 1 argument:` и не содержит `--stdio`

#### Scenario: Токен из произвольной переменной
- **WHEN** `profiles.json` содержит WebSocket-профиль `devbox` с `tokenRef: env:DEVBOX_TOKEN`, переменная `DEVBOX_TOKEN` задана, и запускается `codelab -a devbox -p hi` против scripted-агента, требующего этот токен
- **THEN** агент принимает Bearer-токен, ход проходит, stdout и stderr не содержат значения токена

#### Scenario: Старые профили читаются как раньше
- **WHEN** `profiles.json` от прежней версии содержит профиль `Old` (WebSocket, `tokenRef: env:CODELAB_AGENT_TOKEN`), и выполняются `codelab profiles add Dev stdio:x` и `codelab -a Old -p hi`
- **THEN** первая команда завершается кодом `64` с текстом правила id и не меняет файл, а вторая выбирает профиль `Old` с токеном из `CODELAB_AGENT_TOKEN`

#### Scenario: Токен из хранилища секретов
- **WHEN** `secrets.backend: file`, секрет `codelab/profiles/devbox/token` сохранён `codelab secret set`, `profiles.json` содержит WebSocket-профиль `devbox` с `tokenRef: secret:codelab/profiles/devbox/token`, и запускаются `codelab profiles show devbox` и `codelab -a devbox -p hi` против scripted-агента, требующего этот токен
- **THEN** `show` печатает `token: secret codelab/profiles/devbox/token (set)`, агент принимает Bearer-токен, ход проходит, ни stdout, ни stderr не содержат значения

#### Scenario: Незаданный секрет токена
- **WHEN** `profiles.json` содержит WebSocket-профиль `ci` с `tokenRef: secret:codelab/profiles/ci/token`, секрета нет, и запускается `codelab -a ci -p hi`
- **THEN** stderr содержит `profile ci has no stored secret value; connecting without a token.` без имени секрета, подключение идёт без токена

#### Scenario: test-scenario читает секрет профиля
- **WHEN** `secrets.backend: file`, секрет `codelab/profiles/devbox/token` сохранён, и запускается `codelab test-scenario --agent devbox` против scripted-агента, требующего этот токен
- **THEN** фикстуры проигрываются с Bearer-токеном, stdout и stderr не содержат значения

#### Scenario: Ссылка не вида env: не выводится
- **WHEN** `profiles.json` содержит WebSocket-профиль `devbox` с `tokenRef: sk-test-leak-0123456789` (не `env:` и не `secret:`), и выполняются `codelab profiles show devbox` и `codelab -a devbox -p hi --verbose`
- **THEN** `show` печатает `token: unrecognized token reference (not supported in this version)`; подключение идёт без токена; ни stdout, ни stderr не содержат `sk-test-leak-0123456789`

#### Scenario: -a default при битом profiles.json
- **WHEN** `profiles.json` — не JSON, и запускается `codelab -a default -p hi` из тестовой точки входа со сценарием модели
- **THEN** ход проводит встроенный агент, код `0`, ошибки чтения файла и кода `64` нет
