> **Статус решений.** Q1–Q7 — решение пользователя 2026-12-12; модель B и Q8–Q14 — решение пользователя 2026-12-13; Q15–Q18 — решение пользователя 2026-12-14 по сверке с changes `show-terminal-output-in-tool-call` (STO, PR #628) и `show-embedded-exec-output` (SEEO) (design.md, «Решения по открытым вопросам»). Q21 и Q23 (а) — решение пользователя 2026-12-16: поведение принимается как есть. Открыты Q19, Q20, Q22 с предложенными ответами; итерацию 1 они не блокируют (design.md, «Open Questions»).
>
> Две модели владения фоновым процессом: A — процесс у клиента (`terminal/*`; `serve` без `--local-exec` и встроенный агент по SEEO), показ вывода — STO, поток вывода агенту — расширение `terminalEvents` (итерация 2); B — процесс у агента (`LocalExecutionEnv`; `serve --local-exec` и встроенный агент с локальным исполнением), вывод и выход идут клиенту расширением `background` (итерация 1). Остановка из UI в обеих моделях — `_codelab/background/kill`. Решение Q8 (встроенный агент только локально) снято 2026-12-14 (Q15).

## Why

Change `add-background-jobs` дал агенту фоновые команды в двух режимах порта `BackgroundShell`:
- **локальный** (`LocalExecutionEnv`) — встроенный агент (`embedded-*`) и `serve --local-exec`;
- **терминал клиента** с опросом `terminal/output` раз в `jobs.poll_interval` — `serve` без `--local-exec`.

Пользователь не видит вывод фоновой команды в UI и не может её остановить. Две потребности (решение пользователя 2026-12-13):
1. видеть вывод фонового `exec` встроенного агента в UI клиента;
2. видеть вывод, когда агент удалённый (`serve --ws` или `--stdio`) с `--local-exec` и процесс идёт на машине агента — там клиент `terminal/*` создать не может.

Рядом идут два change (сверено 2026-12-14):
- **STO** показывает живой вывод терминала клиента в строке вызова (`ToolCallView.terminals`, `CodeLabToolCallTerminal`), в том числе у фонового `exec` после конца хода. Это закрывает показ для процесса у клиента.
- **SEEO** переводит `exec` встроенного агента на `terminal/*` клиента (`execThroughClient`, раннер хоста по правилам ENV-6, ENV-5). Вместе с STO это закрывает потребность (1) для встроенного агента в desktop и CLI.

Остаётся то, чего ни STO, ни SEEO не дают:
- **процесс у агента** — `serve --local-exec` (потребность (2)) и встроенный агент с локальным исполнением (сценарный открыватель, клиент без `terminal`, `permissions.exec_sandbox: required` по SEEO D12). ACP способа показать клиенту вывод процесса на машине агента не даёт; нужно расширение агент → клиент (модель B);
- **остановка из UI** в обеих моделях: убить терминал в обход агента нельзя — модель не узнает, что задачу остановил пользователь;
- **опрос `terminal/output`** у процесса на клиенте: задержка до 5 с и сериализация всего буфера (до 1 МиБ JSON) на каждом опросе — у встроенного агента по SEEO в UI-isolate (вопрос Q8 SEEO). Расширение потока клиент → агент его снимает (модель A, итерация 2).

## What Changes

**Две модели владения** (design.md, D13):

| | A — процесс у клиента | B — процесс у агента |
|---|---|---|
| когда | `serve` без `--local-exec`, клиент объявил `terminal`; встроенный агент по SEEO | `serve --local-exec`; встроенный агент с локальным исполнением |
| `kind` задачи | `terminal` | `local` |
| вывод агенту | `_codelab/terminal/*` (итерация 2) или опрос | пайпы процесса |
| вывод в UI | снимок терминала STO, `ToolCallView.terminals` | `_codelab/background/output` и `/exit` → `ToolCallView.backgroundOutput` |
| остановка из UI | `_codelab/background/kill` | `_codelab/background/kill` |

**Итерация 1 — модель B и остановка из UI, расширение `background`** (идёт первой — Q12; поверх STO — Q16).
- **Согласование** в `initialize`: `clientCapabilities._meta.codelab.background: {"version": 1}` — клиент объявляет, только если показывает вывод; агент отвечает тем же ключом (D14).
- **Привязка к вызову.** Кадры вызова `exec`, запустившего задачу, несут `_meta.codelab.background: {"jobId", "kind"}`; реплей `session/load` — ещё и `state` из журнала (D14, D17). У `kind: "terminal"` (`serve` без `--local-exec`, встроенный агент по SEEO) метка нужна только для остановки.
- **Поток агент → клиент** (только `kind: local`): `_codelab/background/output` (`sessionId`, `toolCallId`, `jobId`, `offset`, `text`) и `_codelab/background/exit` (`state`, `killedBy`, `exitCode`, `signal`, `outputBytes`). Не чаще 50 мс и не больше 64 КиБ на задачу и соединение; отправитель читает кольцо задачи по курсору и памяти не копит.
- **Догон.** После ответа на `session/load` агент шлёт вывод задач сессии с начала кольца и `exit` завершённых. Клиент сливает его с принятым по `offset` (§9).
- **Остановка из UI.** Запрос клиента `_codelab/background/kill` `{sessionId, jobId}` для задач обеих моделей: `JobManager.kill(user)`, запись `killedBy: "user"`, уведомление модели `The background command was stopped by the user.`
- **Ограничения** (D18): только просмотр и остановка — не PTY, без ввода и resize; процесс модели B на allowlist окружения ENV-6; логи без текста; вывод в UI без маскирования, как в обычном терминале (Q13); очистка текста — единое правило STO с потоковым состоянием (D20, Q18); пределы — константы версии, не конфигурация.
- **Ядро.** Доступ хоста к задачам сессии `AgentSession.backgroundJobs` (`list`, `slice`, `outputChanged`, `stopByUser`) — D15.
- **Клиент.** Состояние вывода модели B хранит `ClientWorkspace` (идемпотентность по `offset`, хвост и пределы STO, публикация не чаще 100 мс) и проецирует его в `ToolCallView.backgroundOutput` рядом с `terminals` STO; `ToolCallView.canStopBackground` — для обеих моделей (D17, Q17). Свой источник «терминал клиента» не вводится — показ модели A делает STO (Q16).
- **Desktop.** Строка вызова `exec` показывает вывод модели B тем же блоком `CodeLabToolCallTerminal`, что STO, и кнопку «Stop» (D21, Q9, Q17); цвета SGR не показываются (Q9a). CLI ключ `background` не объявляет и вывод не показывает (Q10).

**Итерация 2 — модель A: расширение потока терминала `terminalEvents`** (вторая по порядку, может быть отложена — Q12; приоритет после SEEO — Q20).
- **Согласование** в `initialize`: `clientCapabilities._meta.codelab.terminalEvents: {"version": 1}` (только вместе с `terminal`) и ответ агента тем же ключом.
- **Поток:**
  - агент просит поток для терминала фоновой задачи: `terminal/create` с `_meta.codelab.terminalEvents.stream`;
  - клиент шлёт `_codelab/terminal/output` (`offset` в байтах UTF-8 нормализованного вывода — неверные байты процесса заменяются U+FFFD до подсчёта позиций — и `text`, не чаще 50 мс, не больше 64 КиБ) и `_codelab/terminal/exit` (`exitStatus` ACP и `outputBytes`) — D4;
  - отправитель клиента читает вывод из буфера адаптера STO по сигналу `changes` новым членом порта `TerminalProcessHandle.outputSince(offset, maxBytes)`; вытесненный `outputByteLimit` вывод агент видит пропуском (D4);
  - `pid` в ответе `terminal/create` версия 1 не несёт (Q11).
- **Идемпотентность.** Дубли и перекрытия отбрасываются по `offset`, `exit` применяется один раз, поздние и чужие события игнорируются; разрыв — задача `lost` (D4, `AGENTS.md` §9).
- **Порт ядра.** `BackgroundProcess.outputSource` (`stream | poll`); терминальный процесс с потоком идёт путём локальной задачи без таймера опроса (D6).
- **Запасной путь.** Клиент без `terminalEvents` — опрос итерации 3 без изменений (D5).
- Применяется и к встроенному агенту по SEEO: опрос зеркала в UI-isolate заменяется потоком приращений.

**Фикстуры и драйвер.**
- Новые `acp/tool-exec-background-terminal-stream` (модель A) и `acp/tool-exec-background-local-stream` (модель B); `acp/initialize-codelab-extensions` получает `terminalEvents`; `acp/tool-exec-background-local` не меняется (D8).
- `codelab test-scenario` пропускает фоновые фикстуры с потоком `background` для `codelab-agent` и `embedded`: разбиение вывода зависит от часов (D8). Сценарный открыватель встроенного агента — без `execThroughClient` (SEEO D3), поэтому фикстуры `embedded-cli` остаются `kind: local`.

**Удалённый агент** (D12). Где идёт фон, решает флаг `--local-exec` при запуске агента (`add-agent-remote-exec`), а не сессия и не объявление клиента. С `--local-exec` вывод в UI — модель B, по `--ws` и `--stdio`; после переподключения `session/load` догоняет поток. Без `--local-exec` — модель A.

**ACP не меняется.** Используются методы `terminal/*`, `_meta` типов ACP и методы с `_` по `15-Extensibility.md`. `docs/protocols/acp/` не меняется.

**BREAKING**: нет для пользователей и протокола. Для кода: порт `TerminalProcessHandle` получает `outputSince` → `({from, to, text, total})` (итерация 2), реализации в репозитории обновляются той же задачей. Видимые изменения:
- desktop показывает живой вывод фоновой команды на машине агента (`serve --local-exec`, встроенный агент с локальным исполнением) в строке вызова и кнопку «Stop» у фоновых задач обеих моделей;
- остановка из UI даёт модели уведомление `stopped by the user`;
- у процесса на клиенте с клиентом CodeLab вывод и выход фоновой задачи приходят агенту без задержки опроса (итерация 2);
- терминал клиента хранит вывод нормализованным в UTF-8 (итерация 2, D4): для корректного UTF-8 ничего не меняется; у вывода с неверными байтами `terminal/output` и снимок STO больше не показывают U+FFFD на месте ещё не дописанного символа и не портят символ, разорванный чередованием stdout и stderr, а `outputByteLimit` считается по байтам нормализованного текста.

### Предусловия

| | Предусловие | Почему | Где |
|---|---|---|---|
| П1 | Итерация 3 `add-background-jobs` влита в `develop`, change архивирован | change использует `AcpClientBackgroundEnv`, `TerminalMirror`, `lost`, D15.5 и правит требования того change | выполнено (PR #627, архив 2026-12-13) |
| П4 | STO влит в `develop`; ветка этого change перебазирована на него (задача 0.5) | показ модели A, `ToolCallView.terminals`, `CodeLabToolCallTerminal`, правило очистки, порт `changes`/`outputTail` — основа итерации 1 (UI) и итерации 2 (порт) | PR #628, решение пользователя 2026-12-14 (Q16) |
| П5 | SEEO влит (только для задач 1.9a и 2.10c) | сценарии с `execThroughClient` проверяют встроенного агента через терминал клиента | change `show-embedded-exec-output` — **выполнено:** влит PR #635, архив `openspec/changes/archive/2026-12-16-show-embedded-exec-output/` |

П2 (окружение `terminal/create`, `add-os-sandbox-decision`) и П3 (дерево процессов терминала клиента, `add-client-process-tree-termination`, заведён, не влит, позже влит — [архив](../2026-12-16-add-client-process-tree-termination/design.md); состав — по его proposal) не ворота этого change; для модели A внешнего клиента они остаются рекомендованными отдельными changes, у встроенного агента их закрывает раннер хоста SEEO.

## Не входит

- Интерактивный терминал (PTY, ввод, resize) для фоновых команд.
- Перенос `exec` встроенного агента на терминал клиента, раннер хоста, раннер на соединение, правило песочницы — change SEEO (D16).
- Показ блока `terminal`, снимки терминалов, порт `changes`/`outputTail`, очистка текста — change STO; этот change их переиспользует.
- Файлы, листинг и поиск встроенного агента через клиента (D1, вариант Д).
- Удаление опроса: он нужен чужим клиентам.
- П2 и П3 (отдельные changes).
- Время старта процесса в расширении (Q7) и `pid` в `terminalEvents` версии 1 (Q11).
- Привязка снимка STO к строке после `session/load` у живого терминала (Q21, решено пользователем 2026-12-16: поведение STO принимается; изменение — отдельный change).
- Доска задач `_codelab/jobs/*`, `/tasks`, drain `codelab -p` (`add-subagent-board`); остановка задач доской — через `_codelab/background/kill`, `_codelab/jobs/kill` убирается из её резерва (D19, Q14); сам `add-subagent-board` этот change не правит.
- Показ вывода во вкладке панели Terminal и на доске (Q9: только строка вызова `exec`); показ в CLI (Q10); цвета SGR (Q9a).
- Маскирование вывода — на проводе, в модели и в UI (R8-1; Q13; будущий P-10).
- Переключатель стороны исполнения фона на сессию или профиль подключения (D12).

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-acp-server`: расширение `terminalEvents` на стороне агента (модель A, в том числе shell через клиента по SEEO); расширение `background` на стороне агента (модель B и остановка для обеих моделей): согласование, привязка `_meta.codelab.background`, поток и догон, `_codelab/background/kill`.
- `acp-terminal-client`: нормализация вывода terminal-процесса в UTF-8; чтение вывода с позиции (`outputSince`); поток вывода и выхода терминала по запросу агента на сигнале `changes`.
- `acp-protocol-client`: объявление `terminalEvents` и `background`, приём `_codelab/background/*`, запрос остановки.
- `acp-client-kit`: вывод модели B в `ToolCallView.backgroundOutput`, `ToolCallView.canStopBackground`, хранение в `ClientWorkspace`, потоковая очистка по правилу STO.
- `agent-workbench-ui`: вывод модели B и кнопка остановки в строке вызова.
- `agent-runtime`: доступ хоста к фоновым задачам сессии; остановка пользователем.
- `agent-sessions`: `killedBy: "user"` в записи `job`; метка `_meta.codelab.background` реплея из записей `job`.
- `embedded-agent`: вывод и остановка фоновых задач встроенного агента в обоих режимах исполнения SEEO.
- `cli-scenario-driver`: правило пропуска фоновых фикстур с потоком `background`.

## Impact

- `codelab_agent_core` `[agent]`: `env/background_shell.dart` (`BackgroundOutputSource`, экспорт текста заметки о потере); `jobs/job_manager.dart` (путь `stream`, `slice`, `outputChanged`, `JobKillReason.user`); `jobs/job_types.dart`, `jobs/job_notice_text.dart`, запись `job` (`killedBy: "user"`); `runtime/agent_session.dart` (`backgroundJobs`).
- `codelab_agent_acp` `[agent]`: согласование `terminalEvents` и `background`; `_meta` в `terminal/create`; реестр потоков в `ClientRequests`; `_codelab/terminal/*` в `_onNotification`; процесс с потоком в `acp_client_env.dart`; `_meta.codelab.background` в проекции и реплее; отправитель `_codelab/background/*` на сессию; обработчик `_codelab/background/kill`.
- `codelab_embedded` `[agent]`: только тесты (модель B; после SEEO — метка `kind: "terminal"` и остановка).
- `codelab_client_acp` `[client]`: `codelab_extensions.dart` (два ключа); приём `_codelab/background/*`, запрос остановки; итерация 2 — `TerminalProcessHandle.outputSince`, отправитель `_codelab/terminal/*` на `changes`.
- `codelab_client_core` `[client]`: состояние вывода модели B в `ClientWorkspace`, `ToolCallView.backgroundOutput`, `ToolCallView.canStopBackground`, потоковая форма очистки STO.
- `codelab_client_io` `[client]`: `IoTerminalProcessRunner.outputSince` на хранении кусками STO и нормализация вывода в UTF-8 при записи в буфер (итерация 2).
- `codelab_ui` `[desktop]`: действие остановки в `CodeLabToolCallRow`; блок вывода — `CodeLabToolCallTerminal` STO.
- `codelab_acp_testing` `[protocol]`: новые фикстуры; `FakeTerminalProcessHandle.outputSince` (итерация 2). `codelab_acp_protocol` не меняется.
- `apps/codelab_cli` `[client]`: правило пропуска в `lib/src/scenario/agent_connector.dart`.
- `apps/codelab_desktop` `[desktop]`: маппер `ToolCallView.backgroundOutput`, кнопка «Stop» (ARB), флаг хоста `background`.
- Сторож, `pubspec.yaml`, граф `README.md`, allowlist ядра (PKG-2) не меняются.
- Документы до кода:
  - `agent-core/13-acp-adapter.md` §13.12, §13.12.1 — оба расширения, модели A и B с учётом SEEO, согласование с доской (D19);
  - `agent-core/17-9-background-commands.md` — §17.9.2.1, §17.9.2.2, §17.9.8, §17.9.11, раздел «Реализация в change», шапка статуса;
  - `docs/architecture/acp-boundary.md` — разбор расширений на обеих сторонах;
  - `docs/architecture/streaming.md` — смещения потоков, догон, пределы (числа STO);
  - `docs/architecture/observability.md` — логи `acp.terminal.*`, `acp.background.*`.
