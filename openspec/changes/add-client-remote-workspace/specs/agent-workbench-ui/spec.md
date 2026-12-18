## ADDED Requirements

### Requirement: Проект на машине агента

Для явного удалённого профиля desktop SHALL использовать выбранный путь агента как проект, включая первое подключение, создание сессии, фокус и восстановление соединения. Проект SHALL быть заметно отмечен как удалённый, включая заголовок и контекст разрешения. Клиент НЕ SHALL обращаться по этому пути к локальному диску или передавать его в системные обработчики. Локальные команды выбора папки, открытия файлов, автодополнения путей и перетаскивания НЕ SHALL менять удалённую цель. UI SHALL предоставлять явный путь возврата к локальному профилю. Входящие ссылки на файлы SHALL оставаться текстом без запуска, включая абсолютные, относительные и `file:` ссылки. Обычные веб-ссылки сохраняют ограничения действующей политики.

#### Scenario: Работа без локального проекта

- **WHEN** выбран удалённый профиль и пользователь создаёт первую сессию в пустом окне
- **THEN** системный выбор папки не вызывается, клиент отправляет `session/new` с удалённым путём и пустым массивом `mcpServers`, метка удалённой цели видна

#### Scenario: Совпадающие пути

- **WHEN** агент прислал расположение изменения и ссылку на файл, существующий также на диске клиента
- **THEN** можно скопировать путь, но нет чтения, открытия редактора, навигации в локальное дерево, вызова shell или системного обработчика

#### Scenario: Путь отвергнут агентом

- **WHEN** создание или загрузка завершается отказом по папке
- **THEN** desktop показывает ошибку и действие для выбора другого профиля, не создаёт папку на клиенте и не запускает другого агента

#### Scenario: Переключение при ожидании ответа

- **WHEN** в локальной сессии ожидается разрешение, а в настройках выбран удалённый профиль
- **THEN** решение до смены соединения относится только к локальному запросу, отмена смены сохраняет состояние, после подтверждённой смены прежнее решение не отправляется новому агенту

## MODIFIED Requirements

### Requirement: Project selection is independent of the connection type
The rules below apply to profiles without `remoteCwd`. A remote profile SHALL instead supply the selected project according to «Проект на машине агента».

CodeLab SHALL let the user select the working directory ("project") for sessions as an action independent of the connection profile, and SHALL apply the currently selected project to the next session created regardless of whether the window's profile is the embedded agent, stdio or WebSocket. A project is selected only explicitly: via "Open folder…" (including Cmd/Ctrl+O), a recent project, a folder dropped onto the no-project screen (requirement «Открытие папки перетаскиванием»; design.md change `add-empty-project-screen`, D4), or the project restored from the previous run's workspace snapshot. CodeLab SHALL NOT substitute the CodeLab process's own current directory (or any other implicit directory) for a project that has not been selected; without a selected project there is no directory for an agent or a session (requirement «Без выбранного проекта нет папки агента и сессий»; design.md change `require-project-folder`, D1, replacing Decision 1 of change `add-open-project-picker`). Whether a stdio agent process starts in its process root (the directory of the trigger that started it) SHALL be the `Run in the project folder` field of that stdio profile (`runInProjectDirectory`, default on in the "Add connection profile" dialog), not a separate workbench toggle (design.md change `add-app-settings-shell`, D6). The application has no separate profile check that would start an agent process outside these triggers, so the rule "no project — no directory" has no exception for it (design.md change `remove-test-connection`, D7, removing D7 of change `require-project-folder`).

#### Scenario: Project applies to a WebSocket session
- **WHEN** the window's profile is a WebSocket profile and the user creates a new session
- **THEN** CodeLab sends the currently selected project's path as `cwd` in `session/new`, the same as it would for stdio

#### Scenario: No project selected — no implicit directory
- **WHEN** CodeLab was launched with the process working directory `/`, there is no workspace snapshot, and the user has not selected a project
- **THEN** no `session/new` is sent, no agent process, embedded agent or WebSocket connection is started, and `WorkspaceState.projectDirectory` stays unset, so the next workspace snapshot does not record `/` as the project

#### Scenario: Switching project keeps the agent and other sessions running
- **WHEN** the agent runs with a session in `/work/a` that is in a turn, and the user selects the project `/work/b`
- **THEN** the agent is not restarted, the turn in `/work/a` continues, the sidebar lists `/work/b`'s sessions from `session/list`, and the next session created gets `cwd` `/work/b`

#### Scenario: stdio process runs from the project directory by default
- **WHEN** the window's profile is a stdio profile with `Run in the project folder` on, and the agent is started by selecting the project `/work/app`
- **THEN** CodeLab spawns the agent process with `/work/app` as its OS-level working directory

#### Scenario: stdio process spawn directory can be decoupled from the project
- **WHEN** the window's profile is a stdio profile with `Run in the project folder` off
- **THEN** CodeLab spawns the agent process without an explicit working directory override, while each session's directory is still sent as `cwd` in `session/new`

#### Scenario: No profile check starts an agent without a project
- **WHEN** no project is selected, `profiles.json` contains a stdio profile `dev` with `Run in the project folder` on, and the user opens the "Connection" page and the "Add connection profile" dialog
- **THEN** neither offers a "Test connection" action, and no agent process is started until a project is selected

#### Scenario: A dropped folder is an explicit selection
- **WHEN** no project is selected, the window's profile is a WebSocket profile, and the user drops the folder `/work/app` onto the no-project screen and then creates a new session
- **THEN** the selected project is `/work/app`, and `session/new` carries `cwd` `/work/app`, the same as after choosing `/work/app` in "Open folder…"

### Requirement: Без выбранного проекта нет папки агента и сессий
Выбор удалённого профиля для подключения SHALL означать выбор его проекта без проверки клиентского диска. Правила отсутствующего проекта и локального выбора ниже относятся к профилям без `remoteCwd`.

Агент (процесс stdio, встроенный агент, соединение WebSocket) и сессия в desktop SHALL получать папку только из выбранного проекта или из `cwd` существующей сессии (требование «Project selection is independent of the connection type»; design.md change `require-project-folder`, D1, D2, D3, D5, D9).

- **«New session» без проекта** НЕ SHALL создавать сессию, НЕ SHALL запускать агента и НЕ SHALL отправлять агенту сообщений. Вместо этого она SHALL открывать системный выбор папки, как «Open folder…». Выбранная папка становится проектом (это триггер старта агента), а сессия автоматически не создаётся.
- **Папки нет на диске.** Если папка триггера локального профиля (встроенный агент, stdio) исчезла, агент для неё НЕ SHALL запускаться, а сессия НЕ SHALL создаваться или загружаться. Причина `Project folder not found: <path>. Choose an existing folder with Open folder….` SHALL попадать в диагностику уровня `error` с источником `project`.
- **Ожидание восстановления.** Пока проект прошлого запуска восстанавливается, «New session», «Restart agent» и старт при запуске SHALL ждать его не дольше 2 с. Если после ожидания проекта нет, агент НЕ SHALL стартовать: «New session» SHALL открывать выбор папки, «Restart agent» без прежнего корня SHALL отклоняться до обращения к workspace с событием `connection.connect_rejected {reason: no_project, profile_id}` без пути, а старт при запуске SHALL не выполняться (design.md change `require-project-folder`, D3, D19). Итерация A применяла это правило к кнопкам «Connect» и «Reconnect», которых после итерации B нет.
- **Одна папка на намерение.** Намерение (выбор проекта, новая сессия, фокус, перезапуск) SHALL читать папку один раз. Проверка существования, старт агента и `session/new` / `session/load` SHALL получать одно и то же значение.
- **Встроенный агент** без папки SHALL не открываться: резолвер отказывает `ClientWorkspaceException`, не вызывая открыватель.

#### Scenario: New session без проекта открывает выбор папки
- **WHEN** проект не выбран, и пользователь нажимает «New session» в сайдбаре
- **THEN** открывается системный выбор папки, агенту ничего не отправлено, сессия не создана; после выбора папки `/work/app` она становится выбранным проектом, агент стартует в `/work/app`, а сессий не прибавилось

#### Scenario: Исчезнувшая папка сессии
- **WHEN** агент работает, и пользователь выбирает сессию `notLoaded` с `cwd` `/work/gone`, которой нет на диске, а профиль окна — встроенный агент
- **THEN** `session/load` не отправлен, агент не перезапущен, активная сессия не меняется, диагностика содержит `Project folder not found: /work/gone.`

#### Scenario: Проект сменили во время проверки папки
- **WHEN** выбран проект `/work/a`, пользователь нажимает «New session», и пока идёт проверка существования `/work/a`, выбирает проект `/work/b`
- **THEN** сессия этого намерения получает `cwd` `/work/a` — ту же папку, что проверялась; `/work/b` применяется к следующему «New session»

#### Scenario: Действие во время восстановления проекта
- **WHEN** проект `/work/app` из снимка ещё восстанавливается, и пользователь нажимает «New session»
- **THEN** действие ждёт восстановления, агент стартует с папкой `/work/app`, сессия создаётся с `cwd` `/work/app`; выбора папки и отказа «нет проекта» нет

#### Scenario: Восстановление не завершилось за таймаут
- **WHEN** чтение снимка зависло дольше 2 с, проект не выбран, и пользователь нажал «New session»
- **THEN** агент не стартует, обращения к workspace нет, открывается выбор папки

#### Scenario: Встроенный резолвер без папки
- **WHEN** `EmbeddedTransportResolver.open` вызван с пустой папкой
- **THEN** он завершается `ClientWorkspaceException`, а открыватель встроенного агента не вызывается

### Requirement: Агент стартует сам
Для удалённого профиля триггеры SHALL использовать только его папку по требованию «Проект на машине агента». Запуск процесса в папке проекта, произвольная смена папки и проверка существования на клиенте относятся только к профилям без `remoteCwd`.

Отдельного шага подключения в рабочем месте НЕ SHALL быть. Агент профиля окна SHALL стартовать, если он не работает (в том числе после сбоя старта), на одном из триггеров (design.md change `require-project-folder`, D11–D17):
1. выбор проекта — «Open folder…» (и Cmd/Ctrl+O), недавний проект, папка, перетащенная на экран без проекта (требование «Открытие папки перетаскиванием»; design.md change `add-empty-project-screen`, D4), проект, восстановленный при запуске, папка, выбранная на шаге onboarding «Open a project» (spec app-onboarding «Шаг «Open a project»»). Если при запуске показан onboarding (spec app-onboarding «Показ onboarding при первом запуске»), выбор проекта и восстановленный проект становятся триггером только после завершения onboarding (spec app-onboarding «Завершение onboarding и старт рабочего места»), а до этого агент окна НЕ SHALL стартовать: выбор на шаге делает папку выбранным проектом сразу, а старт агента откладывается до перехода на рабочее место, где триггер старта при запуске стартует агента в выбранном проекте ровно один раз (design.md change `add-app-onboarding`, D5; design.md change `add-onboarding-project-step`, D5);
2. «New session» в выбранном проекте;
3. фокус на сессии `notLoaded` или `detached`;
4. «Retry» экрана или баннера сбоя.

Агент стартует в папке триггера — она становится корнем процесса. Исключение — триггер 3 для сессии, чей `cwd` — корень диска: корнем процесса SHALL быть выбранный проект, а корень диска — только если проект не выбран, и только после подтверждения (требование «Подтверждение открытия сессии в корне диска»; design.md change `require-project-folder`, Q27 (a)). Сама сессия в любом случае загружается со своим `cwd`. Выбор проекта НЕ SHALL создавать сессию. Если агент уже работает, выбор проекта SHALL сразу запрашивать `session/list` нового проекта, без перезапуска.

- **Один агент на окно, любые папки.** Агент SHALL обслуживать сессии любых папок, передавая каждой её `cwd`. Смена проекта, фокус и создание сессии другой папки НЕ SHALL перезапускать агента и НЕ SHALL прерывать ходы других сессий.
- **Единственный перезапуск** — «Restart agent» / «Reconnect» (страница «Connection», диалог переноса секретов, пункт палитры `/reconnect`) с подтверждением при работе в сессиях; во время старта он вытесняет идущую попытку (spec app-settings «Блок «Behavior» страницы «Connection»»; Q24 (a), Q25 (a)).
- **После сбоя** любой триггер SHALL снова пытаться стартовать агента. Без действия пользователя (или восстановления проекта при запуске) попытки НЕ SHALL начинаться: таймеров и автоповторов нет. Сбой с тем же профилем, корнем процесса и текстом, что предыдущий, НЕ SHALL добавлять новую запись в диагностику; экран сбоя SHALL показывать `Failed again (<n>)`, журнал — `connection.start_failed {profile_id, repeat}` уровня `debug`. Счётчик SHALL сбрасываться успешным стартом (design.md change `require-project-folder`, D13).
- **Повторы.** Параллельные триггеры, пока агент стартует, НЕ SHALL открывать второй транспорт.
- **Последнее намерение фокуса побеждает.** Устаревшее намерение НЕ SHALL менять фокус и показывать ошибку. Сессия, созданная устаревшим намерением после `session/new`, SHALL оставаться в списке без фокуса.
- **Сочетания.** Cmd/Ctrl+N и пункт палитры `new` SHALL быть доступны на рабочем месте всегда, с проектом и без него, независимо от состояния соединения, и SHALL делать то же, что кнопка «New session» сайдбара. С выбранным проектом они создают сессию в нём. Без проекта они открывают системный выбор папки по правилу «New session» без проекта: агент не стартует до выбора, сессия после выбора автоматически не создаётся. Пока выбор папки, запрошенный app, открыт, повторный Cmd/Ctrl+N второй диалог НЕ SHALL открывать (требование «Cmd/Ctrl+O открывает выбор папки»). Подсказка `<shortcut> without a project opens the same folder picker.` в InfoBar экрана без проекта опирается на это правило (design.md change `add-empty-project-screen`, D7а).
- **WebSocket** SHALL подключаться при первом триггере; одно соединение обслуживает все папки.

#### Scenario: ⌘N без проекта открывает выбор папки
- **WHEN** проект не выбран, платформа — macOS, и пользователь нажимает ⌘N на рабочем месте
- **THEN** открывается системный выбор папки, агенту ничего не отправлено, агент не запущен, сессия не создана; после выбора `/work/app` она становится выбранным проектом, агент стартует в `/work/app`, `session/new` не отправлен

#### Scenario: Отмена выбора папки после Ctrl+N
- **WHEN** проект не выбран, платформа — Linux, пользователь нажимает Ctrl+N и закрывает системный диалог без выбора
- **THEN** проект не выбран, агент не запущен, сессия не создана, экран `open-project-screen` по-прежнему показан

#### Scenario: Повторный Ctrl+N при открытом диалоге
- **WHEN** проект не выбран, выбор папки открыт по Ctrl+N, и пользователь снова нажимает Ctrl+N
- **THEN** второй диалог не открывается, порт выбора папки вызван один раз

#### Scenario: Пункт палитры «New session» без проекта
- **WHEN** проект не выбран, и пользователь выбирает в палитре команд пункт `new`
- **THEN** открывается системный выбор папки, как по Ctrl+N; агенту ничего не отправлено, сессия не создана

#### Scenario: Выбор проекта запускает агента без сессии
- **WHEN** агент не запущен, профиль окна — встроенный агент, и пользователь выбирает проект `/work/app` через «Open folder…»
- **THEN** встроенный агент открывается с папкой `/work/app`, сайдбар показывает сессии проекта из `session/list`, `session/new` не отправлен; кнопку Connect пользователь не нажимал

#### Scenario: Сессия другой папки не перезапускает агента
- **WHEN** агент работает с корнем процесса `/work/a`, в сессии `/work/a` идёт ход, и пользователь выбирает проект `/work/b` и нажимает «New session»
- **THEN** открыватель и фабрика транспорта повторно не вызываются, `session/new` отправлен с `cwd` `/work/b`, ход в `/work/a` продолжается и завершается своим ответом

#### Scenario: WebSocket подключается первым триггером
- **WHEN** профиль окна — WebSocket, и пользователь выбирает проект `/work/a`, затем создаёт сессии в `/work/a` и `/work/b`
- **THEN** соединение открыто один раз при выборе проекта, `session/new` отправлены с `cwd` `/work/a` и `/work/b`

#### Scenario: Параллельные триггеры — один агент
- **WHEN** агент не запущен, пользователь выбирает проект `/work/app` и, пока агент открывается, дважды нажимает «New session»
- **THEN** открыватель встроенного агента вызван один раз; фокус у сессии последнего намерения, сессия первого, если агент её создал, есть в списке без фокуса

#### Scenario: Быстрое переключение сессий
- **WHEN** пользователь выбирает сессию `notLoaded` `s1`, и пока идёт её `session/load`, выбирает сессию `s2`
- **THEN** в фокусе `s2`; `s1` после загрузки остаётся в списке открытой, но фокус не получает; ошибок уровня `error` нет

#### Scenario: После сбоя любой триггер повторяет старт
- **WHEN** старт встроенного агента завершился сбоем конфигурации, и пользователь выбирает сессию `notLoaded`, затем нажимает «New session»
- **THEN** каждое действие начинает ровно одну новую попытку; между действиями попыток нет, сколько бы времени ни прошло

#### Scenario: Сессия в корне диска не делает корень диска корнем процесса
- **WHEN** агент не запущен, выбран проект `/work/app`, и пользователь выбирает сессию `notLoaded` с `cwd` `/` и подтверждает `Open`
- **THEN** агент стартует с корнем процесса `/work/app`, а `session/load` отправлен с `cwd` `/`

#### Scenario: Одинаковый сбой не плодит записи
- **WHEN** старт три раза подряд падает с одной и той же ошибкой при том же профиле и корне
- **THEN** в диагностике одна запись уровня `error`, экран сбоя показывает `Failed again (2)`; после исправления и успешного старта следующий сбой — снова новая запись

#### Scenario: Восстановленный проект при первом показе onboarding
- **WHEN** снимок прошлого запуска содержит проект `/work/app`, флага `codelab.app.onboarding_done` нет, и app запускается
- **THEN** пока показан onboarding, открыватель встроенного агента не вызывается; после `Continue in app` на шаге «Open a project» он вызван ровно один раз с папкой `/work/app`

#### Scenario: Папка, выбранная на шаге onboarding
- **WHEN** флага `codelab.app.onboarding_done` нет, агент не запущен, профиль окна — встроенный агент, и пользователь выбирает на шаге «Open a project» папку `/work/app`
- **THEN** до перехода на рабочее место открыватель встроенного агента не вызывается, журнал app содержит `project.start_held`; после перехода он вызван ровно один раз с папкой `/work/app`, отправлен `session/list`, `session/new` не отправлен, `/work/app` первый в недавних проектах

#### Scenario: Выбор после onboarding — обычный триггер
- **WHEN** onboarding завершён через `Skip for now`, проекта нет, и пользователь выбирает на экране без проекта папку `/work/app`
- **THEN** встроенный агент открыт ровно один раз с папкой `/work/app` сразу после выбора, события `project.start_held` нет

#### Scenario: Перетащенная папка запускает агента без сессии
- **WHEN** агент не запущен, проект не выбран, профиль окна — встроенный агент, и пользователь перетаскивает папку `/work/app` на экран без проекта
- **THEN** встроенный агент открывается с папкой `/work/app` ровно один раз, сайдбар показывает сессии проекта из `session/list`, `session/new` не отправлен, `/work/app` добавлен в недавние проекты

### Requirement: Cmd/Ctrl+O открывает выбор папки
В удалённом проекте сочетание НЕ SHALL открывать локальный выбор папки. Следующие правила относятся к обычным профилям.

На рабочем месте сочетание Cmd/Ctrl+O (запись каталога `CodeLabShortcut.openFolder`; основной модификатор привязан и к Ctrl, и к ⌘ на всех платформах) SHALL открывать системный выбор папки, как «Open folder…» сайдбара (design.md change `add-empty-project-screen`, D7). Сочетание работает при любом состоянии соединения, с проектом и без него. Выбранная папка — выбор проекта (триггер 1 требования «Агент стартует сам»), закрытый без выбора диалог ничего не меняет. На шаге onboarding «Open a project» сочетание SHALL открывать тот же системный выбор папки по правилам spec app-onboarding «Шаг «Open a project»»; на остальных шагах onboarding и в настройках сочетание ничего не делает (design.md change `add-onboarding-project-step`, D7).

Пока открыт выбор папки, запрошенный app, повторный запрос («Open folder…», Cmd/Ctrl+O, «New session» без проекта) НЕ SHALL открывать второй диалог. Подсказки сочетания у «Open folder…» на экране без проекта и в сайдбаре SHALL браться из той же записи каталога для платформы.

#### Scenario: Ctrl+O без проекта
- **WHEN** проект не выбран, платформа — Linux, и пользователь нажимает Ctrl+O
- **THEN** открывается системный выбор папки; после выбора `/work/app` агент профиля окна стартует в `/work/app`, `session/new` не отправлен

#### Scenario: ⌘O во время хода в другом проекте
- **WHEN** платформа — macOS, в сессии проекта `/work/a` идёт ход, и пользователь нажимает ⌘O и выбирает `/work/b`
- **THEN** выбран проект `/work/b`, агент не перезапущен, ход в `/work/a` продолжается

#### Scenario: Второй запрос при открытом диалоге
- **WHEN** выбор папки открыт по Ctrl+O, и, пока он открыт, срабатывают «Open folder…» и «New session» без проекта
- **THEN** порт выбора папки вызван один раз

#### Scenario: Сочетание в настройках
- **WHEN** открыты настройки, и пользователь нажимает Ctrl+O
- **THEN** выбор папки не открывается, проект не меняется

#### Scenario: Ctrl+O на шаге onboarding «Open a project»
- **WHEN** показан шаг onboarding «Open a project», платформа — Linux, и пользователь нажимает Ctrl+O и выбирает `/work/app`
- **THEN** открылся системный выбор папки; `/work/app` — выбранный проект, onboarding завершён, агент стартовал в `/work/app` только после перехода на рабочее место

#### Scenario: Ctrl+O на другом шаге onboarding
- **WHEN** показан шаг onboarding «Privacy», и пользователь нажимает Ctrl+O
- **THEN** выбор папки не открывается, проект не меняется
