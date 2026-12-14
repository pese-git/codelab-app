> **Статус: все решения приняты.** Q1–Q7 — решение пользователя 2026-12-12; модель B и Q8–Q14 — решение пользователя 2026-12-13 (design.md, «Решения по открытым вопросам»). Открытых вопросов нет. Две модели владения фоновым процессом: B — процесс у агента (`LocalExecutionEnv`), вывод и выход идут клиенту расширением агент → клиент, остановка — запросом клиента (итерация 1); A — терминал клиента (`terminal/*`, поток клиент → агент, опрос в запасе; итерация 2, может быть отложена). Прежняя итерация 2 варианта Г (встроенный агент на терминал клиента) снята. Варианты Б, В и Д рассмотрены и отвергнуты (design.md, D1).

## Why

Change `add-background-jobs` дал агенту фоновые команды в двух режимах порта `BackgroundShell`:
- **локальный** (`LocalExecutionEnv`) — встроенный агент (`embedded-*`) и `serve --local-exec`;
- **терминал клиента** с опросом `terminal/output` раз в `jobs.poll_interval` (итерация 3, ветка `feature/add-background-jobs-terminal`) — `serve` без `--local-exec`.

Пользователь не видит вывод фоновой команды в UI ни в одном режиме: клиент CodeLab не показывает блок `terminal` живым, а локальный процесс агента клиенту не виден вовсе. Есть две потребности (решение пользователя 2026-12-13):
1. видеть вывод фонового `exec` встроенного агента в UI клиента;
2. видеть вывод, когда агент удалённый (`serve --ws` или `--stdio`) с `--local-exec` и процесс идёт на машине агента — там клиент `terminal/*` создать не может.

Первая редакция (2026-12-12, вариант Г) переносила фон встроенного агента на `terminal/*` клиента. Потребность (2) так не решается: процесс на машине агента. Значит, нужна вторая модель — процесс у агента, вывод стримится клиенту. С ней перенос встроенного агента на терминал клиента теряет смысл, а его ворота (окружение с секретами П2, дерево процессов П3, песочница Q6) — предмет.

Модель A остаётся: внешний агент без `--local-exec` по-прежнему запускает фон в терминале клиента, а расширение потока снимает задержку опроса до 5 с и передачу всего буфера на каждом опросе.

## What Changes

**Две модели владения** (design.md, D13):

| | A — терминал клиента | B — процесс у агента |
|---|---|---|
| когда | `serve` без `--local-exec`, клиент объявил `terminal` | встроенный агент; `serve --local-exec` |
| вывод агенту | `_codelab/terminal/*` или опрос | пайпы процесса |
| вывод в UI | свой терминал клиента | `_codelab/background/output` и `/exit` |
| остановка из UI | `_codelab/background/kill` | `_codelab/background/kill` |

**Итерация 1 — модель B: вывод процесса агента в UI, расширение `background`** (заменяет прежнюю итерацию 2 варианта Г — решение пользователя 2026-12-13, Q8; идёт первой — Q12).
- **Согласование** в `initialize`: `clientCapabilities._meta.codelab.background: {"version": 1}` — клиент объявляет, только если показывает вывод; агент отвечает тем же ключом (D14).
- **Привязка к карточке.** Кадры вызова `exec`, запустившего задачу, несут `_meta.codelab.background: {"jobId", "kind"}`; реплей `session/load` — ещё и `state` из журнала (D14, D17).
- **Поток агент → клиент** (только `kind: local`): `_codelab/background/output` (`sessionId`, `toolCallId`, `jobId`, `offset`, `text`) и `_codelab/background/exit` (`state`, `killedBy`, `exitCode`, `signal`, `outputBytes`). Не чаще 50 мс и не больше 64 КиБ на задачу и соединение; отправитель читает кольцо задачи по курсору и памяти не копит.
- **Догон.** После ответа на `session/load` агент шлёт вывод задач сессии с начала кольца и `exit` завершённых. Клиент сливает его с принятым по `offset` (§9).
- **Остановка из UI.** Запрос клиента `_codelab/background/kill` `{sessionId, jobId}` для задач обеих моделей: `JobManager.kill(user)`, запись `killedBy: "user"`, уведомление модели `The background command was stopped by the user.`
- **Ограничения** (D18): только просмотр и остановка — не PTY, без ввода и resize; процесс на allowlist окружения ENV-6; логи без текста; вывод в UI без маскирования, как в обычном терминале (решение пользователя 2026-12-13, Q13), простым текстом без исполнения escape-последовательностей; пределы — константы версии, не конфигурация.
- **Ядро.** Доступ хоста к задачам сессии `AgentSession.backgroundJobs` (`list`, `slice`, `outputChanged`, `stopByUser`) — D15.
- **Клиент.** Представление вывода в `codelab_client_core`: выбор источника (поток агента или свой терминал), идемпотентный буфер, простой текст, действие остановки (D17). В desktop вывод показывается в карточке вызова `exec`, связь по `_meta.codelab.background.jobId` (решение пользователя 2026-12-13, Q9); цвета SGR не показываются — простой текст (решение пользователя 2026-12-13, Q9a). CLI ключ `background` не объявляет и вывод не показывает (Q10).

**Итерация 2 — модель A: расширение потока терминала `terminalEvents`** (вторая по порядку, может быть отложена — решение пользователя 2026-12-13, Q12).
- **Согласование** в `initialize`: `clientCapabilities._meta.codelab.terminalEvents: {"version": 1}` и ответ агента тем же ключом, по образцу `sessionActions`.
- **Поток:**
  - агент просит поток для терминала фоновой задачи: `terminal/create` с `_meta.codelab.terminalEvents.stream`;
  - клиент шлёт `_codelab/terminal/output` (`offset` в байтах UTF-8 и `text`, не чаще 50 мс, не больше 64 КиБ) и `_codelab/terminal/exit` (`exitStatus` ACP и `outputBytes`) — design.md, D4.
  - `pid` в ответе `terminal/create` версия 1 не несёт (решение пользователя 2026-12-13, Q11; можно добавить позже необязательным полем без смены `version`).
- **Идемпотентность.** Дубли и перекрытия отбрасываются по `offset`, `exit` применяется один раз, поздние и чужие события игнорируются; разрыв — задача `lost` (D4, `AGENTS.md` §9).
- **Порт ядра.** `BackgroundProcess.outputSource` (`stream | poll`); терминальный процесс с потоком идёт путём локальной задачи без таймера опроса (D6).
- **Запасной путь.** Клиент без `terminalEvents` — внешний режим итерации 3 без изменений (D5).

**Снято вместе с прежней итерацией 2 варианта Г** (D16; решение пользователя 2026-12-13, Q8): поле `AcpServerConfig.backgroundViaClientTerminal`, обёртка env встроенного агента, `pid` клиента в записи `kind: terminal` и её восстановление, `backgroundJobs` встроенных профилей `{acp-terminal, local}`, фикстура `acp/tool-exec-background-embedded`, ворота П2/П3/Q6. Встроенный агент исполняет фон локально, как сейчас.

**Фикстуры и драйвер.**
- Новые `acp/tool-exec-background-terminal-stream` (модель A) и `acp/tool-exec-background-local-stream` (модель B); `acp/initialize-codelab-extensions` получает `terminalEvents`; `acp/tool-exec-background-local` не меняется (D8).
- `codelab test-scenario` пропускает фоновые фикстуры с потоком `background` для `codelab-agent` и `embedded`: разбиение вывода зависит от часов (D8).

**Удалённый агент** (D12). Где идёт фон, решает флаг `--local-exec` при запуске агента (`add-agent-remote-exec`), а не сессия и не объявление клиента. С `--local-exec` вывод в UI — модель B, по `--ws` и `--stdio`; после переподключения `session/load` догоняет поток. Без `--local-exec` — модель A.

**ACP не меняется.** Используются методы `terminal/*`, `_meta` типов ACP и методы с `_` по `15-Extensibility.md`. `docs/protocols/acp/` не меняется.

**BREAKING**: нет. Видимые изменения:
- клиент CodeLab с UI вывода (desktop после задачи 1.17) показывает живой вывод фоновой команды и кнопку остановки;
- остановка из UI даёт модели уведомление `stopped by the user`;
- у `serve` без `--local-exec` с клиентом CodeLab вывод и выход фоновой задачи приходят агенту без задержки опроса.

### Предусловия

| | Предусловие | Почему | Где |
|---|---|---|---|
| П1 | Итерация 3 `add-background-jobs` влита в `develop`, change архивирован раньше этого | change использует `AcpClientBackgroundEnv`, `TerminalMirror`, `lost`, D15.5 и правит требования того change | ветка `feature/add-background-jobs-terminal` |

П2 (окружение `terminal/create`, `add-os-sandbox-decision`) и П3 (дерево процессов терминала клиента, `add-client-terminal-process-tree`) не ворота этого change (решение пользователя 2026-12-13, Q8, D16); для модели A они остаются рекомендованными отдельными changes.

## Не входит

- Интерактивный терминал (PTY, ввод, resize) для фоновых команд.
- Фон встроенного агента через терминал клиента (прежняя итерация 2 варианта Г, D16, Q8).
- Обычный `exec`, файлы, листинг и поиск встроенного агента через клиента (D1, вариант Д).
- Удаление опроса: он нужен чужим клиентам.
- П2 и П3 (отдельные changes).
- Время старта процесса в расширении (решение Q7) и `pid` в `terminalEvents` версии 1 (решение пользователя 2026-12-13, Q11).
- Доска задач `_codelab/jobs/*`, `/tasks`, drain `codelab -p` (`add-subagent-board`); остановка задач доской — через `_codelab/background/kill`, `_codelab/jobs/kill` убирается из её резерва (D19, решение пользователя 2026-12-13, Q14); сам `add-subagent-board` этот change не правит.
- Показ вывода во вкладке панели Terminal и на доске (Q9: только карточка `exec`); показ в CLI (решение пользователя 2026-12-13, Q10); цвета SGR (Q9a).
- Маскирование вывода — на проводе, в модели и в UI (R8-1; решение пользователя 2026-12-13, Q13; будущий P-10).
- Переключатель стороны исполнения фона на сессию или профиль подключения (D12).

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-acp-server`: расширение `terminalEvents` на стороне агента (модель A); расширение `background` на стороне агента (модель B): согласование, привязка `_meta.codelab.background`, поток и догон, `_codelab/background/kill`.
- `acp-terminal-client`: поток вывода и выхода терминала по запросу агента.
- `acp-protocol-client`: объявление `terminalEvents` и `background`, приём `_codelab/background/*`, запрос остановки.
- `acp-client-kit`: представление вывода фоновой задачи в клиентском ядре (источник, идемпотентность, простой текст, остановка).
- `agent-runtime`: доступ хоста к фоновым задачам сессии; остановка пользователем.
- `agent-sessions`: `killedBy: "user"` в записи `job`; метка `_meta.codelab.background` реплея из записей `job` (применимо после архивации `add-background-jobs`, П1).
- `embedded-agent`: вывод фоновых задач встроенного агента клиенту.
- `cli-scenario-driver`: правило пропуска фоновых фикстур с потоком `background`.

## Impact

- `codelab_agent_core` `[agent]`: `env/background_shell.dart` (`BackgroundOutputSource`, экспорт текста заметки о потере); `jobs/job_manager.dart` (путь `stream`, `slice`, `outputChanged`, `JobKillReason.user`); `jobs/job_types.dart`, `jobs/job_notice_text.dart`, запись `job` (`killedBy: "user"`); `runtime/agent_session.dart` (`backgroundJobs`).
- `codelab_agent_acp` `[agent]`: согласование `terminalEvents` и `background`; `_meta` в `terminal/create`; реестр потоков в `ClientRequests`; `_codelab/terminal/*` в `_onNotification`; процесс с потоком в `acp_client_env.dart`; `_meta.codelab.background` в проекции и реплее; отправитель `_codelab/background/*` на сессию; обработчик `_codelab/background/kill`.
- `codelab_embedded` `[agent]`: только тесты модели B.
- `codelab_client_acp` `[client]`: `codelab_extensions.dart` (два ключа), `domain/terminal_access.dart` (поток байт), отправка `_codelab/terminal/*`, приём `_codelab/background/*`, запрос остановки.
- `codelab_client_core` `[client]`: представление вывода фоновой задачи.
- `codelab_client_io` `[client]`: `IoTerminalProcessRunner` отдаёт поток байт.
- `codelab_acp_testing` `[protocol]`: новые фикстуры. `codelab_acp_protocol` не меняется.
- `apps/codelab_cli` `[client]`: правило пропуска в `lib/src/scenario/agent_connector.dart`.
- `apps/codelab_desktop` `[desktop]`: живой вывод и кнопка «Остановить» в карточке вызова `exec` (Q9).
- Сторож, `pubspec.yaml`, граф `README.md`, allowlist ядра (PKG-2) не меняются.
- Документы до кода:
  - `agent-core/13-acp-adapter.md` §13.12 — резерв `_codelab/terminal/*` и `_codelab/background/*` (записан 2026-12-13), затем полное описание; согласование с доской (D19);
  - `agent-core/17-9-background-commands.md` — §17.9.2.1, §17.9.2.2 (`SessionBackgroundJobs`, `user`), §17.9.8, §17.9.11, шапка статуса;
  - `docs/architecture/acp-boundary.md` — разбор расширений на обеих сторонах;
  - `docs/architecture/streaming.md` — смещения потоков, догон, пределы;
  - `docs/architecture/observability.md` — логи `acp.terminal.*`, `acp.background.*`.
