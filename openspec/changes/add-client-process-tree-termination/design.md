## Context

**Что есть после `add-client-process-shutdown-on-exit` (архив 2026-11-13) и `add-background-jobs` (архив 2026-12-13).** Change готовился от `develop` 99f1e195 и сверен с `develop` после влития `add-background-jobs` и `stream-background-job-output`.

| Владелец | Код | Завершение сейчас | Кто получает сигнал |
|---|---|---|---|
| ACP `terminal/*` внешнего агента | `_IoTerminalProcessHandle.kill()` / `_terminate()`, `codelab_client_io/lib/src/platform/terminal_process_runner.dart` | вышедший процесс — no-op; иначе `SIGTERM`, ≤ 2 с ожидания кода выхода, `SIGKILL`; параллельные вызовы делят один `Future` (`_killing`) | только корень |
| Внешний stdio-агент | `StdioAcpTransport.close` / `_waitForProcessExit`, `codelab_acp_transports/lib/src/io/stdio_acp_transport.dart` | мемоизированный `close`: дождаться `start` в полёте, закрыть stdin, ждать до абсолютного дедлайна EOF (сокращается повторным `close`), `SIGTERM`, ≤ 2 с, `SIGKILL` | только корень |
| Встроенный агент: `exec` | `LocalExecutionEnv.exec` → `terminateTree(process, ps:)` (`codelab_agent_io/lib/src/env/process_tree.dart`) | снимок `ps -A -o pid=,ppid=`, `SIGTERM` дереву одним проходом, ожидание **выхода корня** ≤ 2 с, затем сразу `SIGKILL` выжившим потомкам; без снимка — `SIGTERM` → 2 с → `SIGKILL` корню по handle и `exec.tree_walk_failed`; на Windows `taskkill /T /F` без предела | дерево; срок потомков кончается с выходом корня |
| Встроенный агент: `kill()` фоновой задачи | `_LocalBackgroundProcess.kill()` → `_killing ??= _terminate()` → `terminateTree(_process, ps:)` (`local_execution_env.dart`) | как у `exec`; без снимка корень остановлен, `exec.tree_walk_failed`, `kill()` завершается ошибкой (менеджер пишет `job.kill_failed`) | дерево; срок потомков кончается с выходом корня |
| Встроенный агент: MCP stdio | `StdioProcessTransport.close` → `descendantsOf` до EOF, EOF 2 с, `terminateTree(grace: 5 с)`, ожидание кода 2 с, `terminatePids(family, grace: 5 с)` | то же, плюс потомки, пережившие корень: `SIGTERM`, опрос `ps` каждые 100 мс до 5 с, `SIGKILL`; ошибки снимка ловятся, один лог `mcp.server.tree_walk_failed` | дерево |
| Восстановление сирот | `LocalProcessProbe.terminateTree(pid)` (`codelab_agent_io/lib/src/env/process_probe.dart`) → `processParents`, `childrenOf`, `terminatePids(deadline: 6,5 с)` из `process_tree.dart` | процесс не дочерний (pid из журнала): свой процесс и предки защищены, без снимка — ошибка без сигналов | дерево по pid; в этот change не входит |

Change `add-background-jobs` (D13.9) уже закрыл часть недостатков агентской реализации, известных при подготовке этого change:
- `ps` и `kill` ищутся по абсолютным путям (первый существующий из `/bin/ps`, `/usr/bin/ps`; `psSearchPaths`), а не по `PATH` (мера 3); систем, где `ps` лежит вне списка (NixOS, Guix), обход дерева не касается (решение Q12 того change);
- каждый запуск `ps` и `kill` идёт через `runTool` со сроком 2 с (`toolRunTimeout`, мера 9, решение Q15);
- отказ снимка не оставляет корень живым: `terminateTree(Process)` останавливает корень по handle и затем пробрасывает ошибку; `exec` и MCP её ловят и пишут `exec.tree_walk_failed` / `mcp.server.tree_walk_failed`, `kill()` фоновой задачи пробрасывает её менеджеру (`job.kill_failed`).

Остался недостаток срока: потомкам при раннем выходе корня сразу уходит `SIGKILL` (D2).

Бюджеты выхода app (`concurrency.md` §46): общий предел 5 с от запроса ОС. `AcpClientApplication.dispose(closeTimeout: 2 с)` параллельно завершает terminal-процессы (≤ 2 с) и закрывает транспорт (EOF 2 с + `SIGTERM` 2 с ≤ 4 с).

**Почему потомки клиентских процессов остаются.** Dart не умеет запускать процесс в новой группе процессов с сохранением `exitCode` и stdio: `ProcessStartMode.detachedWithStdio` не даёт `exitCode`. Поэтому сигнал группе (`kill(-pgid)`) недоступен. Сигнал корню не доходит до внуков. Умерший корень отдаёт их init (на macOS — `launchd`, на Linux — init или ближайшему subreaper), и они продолжают работать. Тот же вывод сделан для агента (`agent-core/04-execution-env.md` §4.6, «Дерево процессов через снимок таблицы»).

**Зависимости пакетов (сейчас).**

```text
codelab_acp_protocol ◄── codelab_acp_transports ◄── codelab_client_io ──► codelab_client_acp
                                    ▲
                                    └── codelab_agent_acp
codelab_agent_io ──► codelab_agent_core           (codelab_agent_io НЕ зависит от transports)
```

Ограничения сторожа:
- `codelab_agent_io` запрещён импорт `package:codelab_acp_` и `package:codelab_client_` (`rules.dart`), его зависимости — allowlist §1.2 (`agent-core/01-layers-and-packages.md`);
- клиентам запрещены `package:codelab_agent_`;
- у `codelab_acp_transports` web-безопасность проверяется с исключением `lib/io.dart` и `lib/src/io/` (seal).

Общий код для клиента и агента может жить только в пакете без стороны, от которого зависят обе стороны.

ACP о дереве процессов ничего не говорит:
- `terminal/kill` «terminates a command» (`10-Terminal.md`, «Killing Commands»);
- `terminal/release` «kills the command if still running»;
- stdio-агент: «Close stdin, terminate subprocess» (`16-Transports.md`).

Что такое «команда» и «subprocess» на уровне ОС, решает клиент. Завершение дерева — решение CodeLab, а не новая semantics ACP.

## Goals / Non-Goals

**Goals:**
- `terminal/kill`, `terminal/release`, disconnect, `dispose` и выход app завершают terminal-процесс вместе с его потомками.
- `StdioAcpTransport.close` завершает агента вместе с потомками, в том числе с теми, кто пережил выход агента по EOF.
- Одна реализация завершения дерева своих дочерних процессов для клиента и агента (решение пользователя 2026-11-13, Q3): агент (`exec`, фоновые задачи, MCP stdio) переходит на неё, его `terminateTree(Process)` удаляется. Проба процессов по pid — вне change (D9, Q4).
- Эскалация клиента прежняя: `SIGTERM` → 2 с → `SIGKILL`. Внешние пределы не растут: 5 с выхода app, `timeout` у `close`, ENV-5 и 10 с закрытия MCP у агента.
- Отказ инструмента снимка не хуже текущего поведения клиента: сигнал корню, без исключения.
- Число потомков видно в журнале клиента, pid и команд в нём нет.

**Non-Goals:**
- Потомки корня, вышедшего до начала завершения (Risks).
- Процессы, намеренно ушедшие из дерева: `setsid`, двойной `fork`.
- Терминал пользователя (PTY): потомков там завершает ядро через сеанс.
- Новые события журнала агента: итог завершения агент пока не пишет (D9).
- Смена сроков агента: 2 с у `exec` и фоновой задачи, 2 + 5 с у MCP stdio.
- Проба процессов `LocalProcessProbe` (восстановление сирот по pid, `add-background-jobs`): её контракт не меняется (D9).

## Decisions

### D1. Место кода — новый пакет без стороны `packages/dart/codelab_process`

Завершение дерева нужно трём потребителям:
- `StdioAcpTransport` (`codelab_acp_transports`);
- `IoTerminalProcessRunner` (`codelab_client_io`);
- `LocalExecutionEnv` (`exec` и `kill()` фоновой задачи) и `StdioProcessTransport` (`codelab_agent_io`).

`codelab_agent_io` не может зависеть от ACP- и клиентских пакетов, а `codelab_acp_transports` — от `codelab_client_io`. Единственное место, доступное всем трём, — лист графа без стороны.

**Пакет `codelab_process`** (ADR-0002: пакет без стороны — `codelab_<назначение>`):
- имя совпадает с каталогом `packages/dart/codelab_process` и начинается с `codelab_` — проходит `package_naming_test.dart`;
- имя без префикса `codelab_agent_`, поэтому не попадает под запрет клиентам `package:codelab_agent_` (ADR-0002, мосты);
- чистый Dart с `dart:io`, без Flutter; `dependencies` — только `meta`;
- не зависит ни от одного пакета `codelab_*`;
- барель `lib/codelab_process.dart` web-небезопасен по назначению (процессы ОС).

Варианты:

| Вариант | Плюсы | Минусы | Итог |
|---|---|---|---|
| **(а)** Копии в `codelab_client_io` и в transports, агент со своей | нет нового пакета | три реализации одного алгоритма с гонками и пределами; исправление в одной копии забудут перенести в другие | отклонён |
| **(б)** В `codelab_acp_transports/io.dart` | нет нового пакета; клиентские потребители уже зависят от transports | агенту недоступно: `codelab_agent_io` запрещён `package:codelab_acp_`, а ослабить запрет ради утилиты процессов значит пустить протокольный пакет в IO-слой агента; у транспортов появляется чужое назначение | отклонён после решения пользователя включить агента (Q3) |
| **(в)** Новый пакет `codelab_process` | одна реализация для клиента и агента; пакет-лист без сторон; границы проверяемы сторожем | новый пакет: `AGENTS.md`, правило сторожа, allowlist-записи, граф и списки пакетов | **принят** |
| **(г)** Реализация в `codelab_client_io`, транспорт получает её внедрением | transports не знает о дереве | агенту недоступно; без внедрения транспорт по умолчанию шлёт сигнал только корню | отклонён |
| **(д)** Группа процессов: запуск через `setsid` или `detachedWithStdio`, сигнал `-pgid` | один сигнал, без `ps` | `detachedWithStdio` не даёт `exitCode` (статус `terminal/*`, D14 прежнего change; код `exec`); бинаря `setsid` нет на macOS; процесс, сменивший группу (shell с job control), выпадает | отклонён |

**Кто импортирует.**
- `codelab_acp_transports` — только из `lib/src/io/` (реализация `StdioAcpTransport`). `io.dart` API пакета не реэкспортирует.
- `codelab_client_io`.
- `codelab_agent_io`.

Приложения и остальные пакеты напрямую не зависят: клиенты получают поведение через `codelab_client_io` и транспорт, агент — через `codelab_agent_io` (в том числе внутри `codelab_embedded`). Правила сторожа — D10.

**Форма API** — минимальная, без `Manager`/`Service` (§13):
- `final class ProcessTree` — `const ProcessTree()` для системной таблицы процессов. Конструктор с `@visibleForTesting` внедряет чтение таблицы, запуск `taskkill` и признак платформы: проверить отказ `ps` и ветку Windows на настоящей таблице нельзя.
- `Future<ProcessTreeSnapshot> snapshot(int rootPid)` — потомки корня на сейчас, со статусом `ok` | `failed` | `unsupported`.
- `Future<ProcessTreeTermination> terminate(Process root, {ProcessTreeSnapshot? snapshot, Duration grace = const Duration(seconds: 2)})` — завершение по D2. Без `snapshot` снимок берётся в начале вызова.
- `ProcessTreeTermination` — `descendants` (число потомков в снимке), `killed` (сколько pid получили `SIGKILL`), `snapshot` (статус).

Это имена для реализации. Точные сигнатуры уточняет исполнитель; поведение задают D2–D8 и спецификация `process-tree-termination`.

Код пишется по алгоритму `agent-core/04-execution-env.md` §4.6 (документ проекта); агентский `process_tree.dart` — отправная точка: поиск `ps` по абсолютным путям (`psSearchPaths`), запуск со сроком и `SIGKILL` по превышению (`runTool`), fail-closed разбор таблицы (`processParents`) переносятся с пределом 500 мс (D4). Что остаётся в `codelab_agent_io` для пробы процессов — Q4 (D9). Сторонний код не используется. `ps -A -o pid=,ppid=` и `taskkill /T /F /PID` — стандартный вызов системных утилит, запись в `THIRD_PARTY_NOTICES.md` не нужна.

### D2. Алгоритм завершения на POSIX: один проход `SIGTERM`, общий срок дерева, повторный снимок перед `SIGKILL`

1. **Состав.** Корень, если он ещё не вышел, и потомки из снимка (обход «родитель → дети» в ширину).
2. **`SIGTERM`** всем членам одним проходом: сначала собираем, потом шлём. Иначе убитый родитель передаст детей init, и они выпадут из обхода.
3. **Общий срок** — `grace` от отправки `SIGTERM`, по монотонным часам. По умолчанию 2 с; MCP агента передаёт 5 с (D9). Сначала ждём `exitCode` корня до срока. Затем опрашиваем `ps -A -o pid=` каждые 100 мс, пока в таблице есть потомки из снимка, но не дольше срока. Если всё дерево вышло раньше, завершаемся сразу.
4. **По сроку** — повторный снимок потомков оставшихся членов: новые дети, порождённые обработчиком `SIGTERM`. `SIGKILL` получают выжившие члены и новые потомки. Кода выхода после `SIGKILL` не ждём (D3 прежнего change: сигнал неперехватываем).
5. **Результат** — `ProcessTreeTermination`.

Почему срок общий для дерева. В `terminateTree` агента срок кончается с выходом корня: корень, вышедший по `SIGTERM` за 50 мс, оставляет потомкам 50 мс до `SIGKILL`. Это неверно:
- для `terminal/*` и `exec`: корень `sh -c` выходит по `SIGTERM` сразу, а сервер, которого он запустил, пишет состояние на диск по своему `SIGTERM`;
- MCP агента уже даёт потомкам, пережившим корень, полный срок (`terminatePids`), так что ветка `terminateTree` с ранним `SIGKILL` расходилась с соседней веткой того же закрытия.

Срок `grace` для каждого процесса дерева повторяет контракт корня. Цена — опрос `ps` (до 20 раз за 2 с, до 50 за 5 с), и только пока потомки есть и живы.

Отклонено:
- **`SIGKILL` потомкам сразу после выхода корня** (как `terminateTree`): лишает потомков обработчика `SIGTERM`.
- **Параметр «ранний `SIGKILL` при выходе корня»** ради точного сохранения поведения агента: режим существует только чтобы повторить менее корректное поведение. Спецификация агента его не требует (`agent-execution-env`: «до 2 с ожидания, `SIGKILL` оставшимся»). D9.
- **Ожидать только корень, потомкам `SIGKILL` по сроку без опроса:** `kill()` хорошо ведущего себя дерева ждал бы весь срок.
- **Проверка жизни через `kill(pid, 0)`:** в `dart:io` нет сигнала 0, `Process.killPid` принимает только `ProcessSignal`.

### D3. Снимок — пока корень жив: в начале `kill()` и до закрытия stdin

Связь «родитель → потомок» есть в таблице, только пока родитель жив. Поэтому снимок берётся до того, как корень может выйти.

- **`terminal/*`.** `_IoTerminalProcessHandle.kill()` для вышедшего корня — no-op (D4 прежнего change, без изменений). Для живого — `_terminate()` вызывает `ProcessTree.terminate(process)`, снимок берётся первым шагом. Корень, вышедший между проверкой и снимком, — гонка в пределах `fork` и `exec` `ps`. Снимок тогда не находит детей, а `SIGTERM` корню — no-op ядра. Так и сейчас.
- **`StdioAcpTransport`.** `_close` после ожидания `start` в полёте (D13 прежнего change) снимает дерево до `stdin.close()`. Время снимка входит в абсолютный дедлайн EOF и пределов не увеличивает. Потом:
  - корень не вышел к дедлайну — `terminate(process, snapshot: s)`: перед `SIGTERM` снимок берётся заново (агент мог запустить новых детей за время EOF), члены первого снимка добавляются к нему;
  - корень вышел по EOF — `terminate` с вышедшим корнем: сигналы только потомкам из снимка, которые ещё есть в таблице. Нет живых — сигналов нет, одно чтение `ps`.
- **MCP stdio агента** — тот же порядок, что у транспорта (сейчас `descendantsOf` до EOF), D9.
- **`exec` агента** — снимок в начале `terminate` при таймауте или отмене, как сейчас.

Почему потомков stdio-агента, переживших его штатный выход по EOF, тоже завершаем (решение пользователя 2026-11-13, Q1). Транспорт владеет подпроцессом агента («terminate subprocess»), а `platform-integration.md` §23 запрещает сирот, если это не намеренное поведение. Так же поступает MCP stdio-транспорт агента. `codelab-agent` закрывает свои MCP-серверы и `exec` до выхода, поэтому для него ничего не меняется.

Отклонено:
- **Снимок после выхода корня:** потомки уже у init, связи нет.
- **Периодический снимок, пока процесс работает:** постоянная нагрузка `ps` на каждый процесс ради редкого случая и всё равно окно между снимками.

### D4. Пределы: `ps` ≤ 500 мс; внешние бюджеты не растут

Каждый вызов `ps` и `taskkill` запускается через `Process.start`, как `runTool` агента (change `add-background-jobs`, D13.9, мера 9). Если он не уложился в 500 мс (`taskkill` — 2 с, D6), он получает `SIGKILL`, а снимок считается `failed` (D5). `Process.run` не годится: его нельзя прервать. `ps` берётся по абсолютному пути — первый существующий из `/bin/ps`, `/usr/bin/ps` (мера 3 того change); у агента 500 мс заменяет срок 2 с `toolRunTimeout` только для остановки своих процессов (Q5). **После первого превышения предела `ps` в этой операции больше не вызывается:**
- опрос потомков прекращается;
- повторного снимка нет;
- `SIGKILL` по сроку получают члены последнего удачного снимка и корень.

Так зависание `ps` добавляет к операции не больше одного предела 500 мс.

| Операция | Обычно | Худший случай (`ps` зависает) | Предел, который должен выдержать |
|---|---|---|---|
| `kill()` terminal-процесса | 2 с + десятки мс, или раньше при выходе дерева | 2 + 0,5 = 2,5 с | 5 с выхода app |
| `close(timeout: 2 с)` stdio-агента при выходе app | 4 с + десятки мс | 2 (EOF, первый снимок внутри) + 0,5 + 2 = 4,5 с | 5 с выхода app |
| `close()` по умолчанию (Reconnect, CLI) | `timeout` + 2 с | `timeout` + 2,5 с | неограниченного ожидания нет (`concurrency.md` §46) |
| `close` агента, вышедшего по EOF, с потомками, игнорирующими `SIGTERM` | момент выхода + 2 с ≤ `timeout` + 2 с | + 0,5 с | то же |
| `exec` агента: таймаут или отмена | 2 с + пайпы ≤ 1 с | 2,5 + 1 = 3,5 с | ENV-5: 5 с после сигнала |
| `kill()` фоновой задачи агента | 2 с | 2,5 с | ENV-5: 5 с (`agent-execution-env` «Порт BackgroundShell») |
| `close()` MCP stdio агента | 2 (EOF) + 5 + 2 (код после `SIGKILL`) | 2 + 0,5 + 5 + 2 ≈ 9,5 с; обычно код после `SIGKILL` приходит сразу | 10 с (`agent-mcp-client`, «Сервер не выходит по EOF») |

Отказ `ps` обычно мгновенный (ENOENT), поэтому худший случай требует именно зависания. Спецификации клиента формулируют пределы так: `close` — «примерно `timeout` + 2 s», `kill()` — «не позже примерно 3 s». Срок между `SIGTERM` и `SIGKILL` повторный снимок не сокращает: агент и команда сохраняют обработчик `SIGTERM` (D3 прежнего change).

Отклонено: **повторный снимок до срока, с запасом 500 мс.** Срок `SIGTERM` для дерева стал бы меньше обещанного.

### D5. Отказ снимка — сигнал только корню, без исключения

Снимок `failed`, если:
- `ps` нет ни по одному пути из списка (`/bin/ps`, `/usr/bin/ps`) или он не запустился (`ProcessException`, песочница);
- `ps` вышел с ненулевым кодом;
- `ps` не уложился в 500 мс;
- вывод не разобрался: ни одной строки `pid ppid`, хотя корень жив.

Тогда `terminate` работает как без дерева: `SIGTERM` корню, ожидание до срока, `SIGKILL` корню. Возвращается `snapshot: failed`, `descendants: 0`.

Исключение наружу не выходит: `kill()` порта, `close()` транспорта, `exec` и `close()` MCP не должны падать из-за диагностической утилиты. Иначе процесс корня остался бы живым — приоритеты 1–4 `AGENTS.md` §2 выше полноты завершения. У агента остановка корня без снимка уже есть (`add-background-jobs`, D13.9, мера 3: `terminateTree` останавливает корень по handle и пробрасывает ошибку); `ProcessTree` вместо проброса возвращает `snapshot: failed`, а вызывающие агента сохраняют прежнюю реакцию (D9).

Если упал только повторный снимок, `SIGKILL` получают члены первого снимка.

### D6. Windows: `taskkill /T /F` при живом корне, иначе `Process.kill` корню

- Корень жив — `taskkill /T /F /PID <pid>` с пределом 2 с. `/T` обходит дерево по родителю, пока корень жив.
- Ненулевой код, отказ запуска или превышение предела — `process.kill()` корню, как сейчас у клиента, и `snapshot: failed`.
- Успех — `snapshot: unsupported`, `descendants` и `killed` равны 0: `taskkill` не сообщает состав дерева в разбираемом виде, а разбирать локализованный вывод ненадёжно.
- `snapshot()` на Windows возвращает `unsupported` без потомков. Поэтому потомки stdio-агента или MCP-сервера, вышедшего по EOF, на Windows не завершаются — остаточный риск; у агента так и сейчас (`descendantsOf` на Windows пуст).

Срока между мягким и принудительным завершением на Windows нет: сигналов нет, и `Process.kill` в `dart:io` уже сейчас завершает процесс сразу (`TerminateProcess`). Для корня поведение не меняется, у клиента добавляются потомки, у агента — предел и запасной путь. Выбор платформы изолирован в `ProcessTree` (`AGENTS.md` §11). В CI Windows-джобов нет, поэтому ветку проверяет модульный тест через шов конструктора (D1).

### D7. Гонки, идемпотентность, повторное использование pid

- **`kill` против естественного выхода.** Вышедший корень — no-op, сигналов нет, статус не меняется (D4 прежнего change). Если корень выходит во время срока, ожидание переходит к опросу потомков, а `SIGKILL` корню не шлётся: `_exitCodeReceived`, как сейчас.
- **Повторный и параллельный `kill`.** `_killing ??= _terminate()`: второй вызов ждёт то же завершение, второго снимка и второго прохода сигналов нет. `terminal/release` во время `terminal/kill` — тот же `Future`.
- **`close` транспорта.** Мемоизация и сокращение дедлайна EOF (D13 прежнего change) не меняются. Снимок — внутри фазы EOF. Сокращение дедлайна во время снимка применится сразу после него. После `SIGTERM` (`_termSent`) срок не сокращается.
- **`close` MCP агента** уже мемоизирован (`_closing ??= _shutdown()`), порядок не меняется.
- **`kill()` фоновой задачи агента** уже мемоизирован (`_killing ??= _terminate()`): повторный вызов ждёт ту же остановку и сигналов не шлёт (`agent-execution-env` «Фоновый запуск в LocalExecutionEnv»).
- **Kill и close параллельно** (`AcpClientApplication.dispose`). Деревья не пересекаются: terminal-процессы — дети клиента, а не агента. Общего состояния у `ProcessTree` нет, вызовы независимы. Встроенный агент в процессе клиента тоже вызывает `ProcessTree` для своих деревьев — независимо.
- **Повторное использование pid.** Сигнал уходит только pid из снимка, которые есть в свежем чтении таблицы, — тем же чтением, что и опрос. Исключение — `SIGKILL` после зависания `ps` (D4): свежего чтения нет, сигнал уходит членам последнего удачного снимка, которому не больше ~2,5 с (у MCP — ~5,5 с). Окно между чтением и `kill` — микросекунды. Остаточный риск того же класса, что находка G прежнего change.
- **Владение таймерами.** Таймеры срока и опроса принадлежат `Future` `terminate` и не переживают его (`concurrency.md` §12). Процесс `ps`, не уложившийся в предел, получает `SIGKILL` и не остаётся сиротой.

### D8. Наблюдаемость клиента: итог завершения в журнал, без pid и команд

`ProcessTree.terminate` журнал не пишет: у `codelab_process` нет и не должно быть порта логгера, у клиента и агента разные логгеры. Итог возвращается значением.

События `AcpTransportEvent.diagnostic` из `close` не годятся: `AcpClientApplication.dispose` и замена транспорта снимают подписку на события до `close` (D4 прежнего change). Поэтому (решение пользователя 2026-11-13, Q2):

- **`IoTerminalProcessRunner({Logger? logger})`** (`Logger` — порт `codelab_client_acp`, уже в зависимостях пакета). После каждого `kill()`, отправившего сигналы, пишется `terminal_process_tree_terminated` (компонент `client`):
  - поля `descendants`, `killed`, `snapshot`;
  - уровень `info`, при `snapshot: failed` — `warning`.

  Без логгера адаптер работает молча, `const` сохраняется.
- **`StdioAcpTransport(config, {void Function(ProcessTreeTermination)? onTreeTerminated})`.** Вызывается из `close`, если были сигналы корню или потомкам. Сбой обратного вызова ловится и не мешает закрытию. `ioTransportResolver({secrets, Logger? logger})` и фабрики `_createStdioTransport` / `_createDefaultTransport` в `apps/codelab_desktop/lib/app/app_scope.dart` передают обратный вызов, который пишет `stdio_agent_tree_terminated` (компонент `transport`) с теми же полями.

Тип `ProcessTreeTermination` в публичной сигнатуре `StdioAcpTransport` — тип `codelab_process`. Поэтому composition root, который передаёт `onTreeTerminated` сам, должен его видеть. `codelab_client_io` зависит от `codelab_process` напрямую. Приложениям прямая зависимость не нужна: обратный вызов строит `codelab_client_io`. В app есть свои фабрики, для них `codelab_client_io` даёт функцию `stdioTreeLogger(Logger)`, а прямой зависимости app от `codelab_process` не появляется (D10).

В событиях нет pid, команд, аргументов, `cwd`, окружения и текста ошибок (`observability.md` §43–§45). Причина `failed` не пишется: текст `ProcessException` может содержать пути. Событие `terminal_processes_killed {count, reason}` ядра клиента остаётся как есть.

Отклонено:
- **Порт логгера в `codelab_process` или `codelab_acp_transports`:** второй логгер-порт в monorepo ради одного события.
- **Перенести отписку от событий транспорта после `close` в `dispose`:** меняет порядок D4 прежнего change. Обработчик события после закрытия контроллеров ядра — новая гонка.
- **Возвращать результат из `kill()` порта:** меняет контракт `TerminalProcessHandle` в web-безопасном `codelab_client_acp` ради диагностики.

### D9. Агент переходит на `codelab_process`; сроки агента сохраняются, семантика срока потомков унифицируется по D2

Решение пользователя 2026-11-13 (Q3): перевод агента входит в этот change. Цель — общая реализация при минимальном изменении наблюдаемого поведения агента.

**Что переводится.**
- `LocalExecutionEnv.exec` (`lib/src/env/local_execution_env.dart`): `terminateTree(process, ps: _ps)` → `ProcessTree.terminate(process)` с `grace` 2 с. При `snapshot: failed` — лог `exec.tree_walk_failed` без полей, как сейчас; результат — обычный таймаут или отмена.
- `kill()` фоновой задачи (`_LocalBackgroundProcess._terminate`, тот же файл): `terminateTree(_process, ps: _ps)` → `ProcessTree.terminate(_process)` с `grace` 2 с. Мемоизация `_killing` прежняя. При `snapshot: failed` — `exec.tree_walk_failed` и ошибка из `kill()`, как сейчас: менеджер задач пишет `job.kill_failed` и держит слот до выхода процесса (`agent-execution-env` «Остановка своего процесса без обхода дерева», `agent-tools` «Сбой остановки — слот занят до выхода»). Без этого перевода удаление `terminateTree(Process)` оставило бы пропуск.
- `StdioProcessTransport._shutdown` (`lib/src/mcp/stdio_process_transport.dart`):
  - `descendantsOf` до закрытия stdin → `snapshot(pid)`;
  - после ожидания EOF (2 с) одна ветка `terminate(process, snapshot: family, grace: 5 с)` заменяет обе прежние (`terminateTree` при живом корне и `terminatePids` для переживших корень);
  - ожидание кода выхода после `SIGKILL` (`_exitAfterKill`, 2 с) и запасной `_complete(null)` — как сейчас;
  - снимок `failed` до EOF или в итоге `terminate` — один лог `mcp.server.tree_walk_failed {server}` на закрытие, как сейчас.
- Шов `@visibleForTesting String? ps` у `LocalExecutionEnv` и `StdioProcessTransport` заменяется необязательным `@visibleForTesting` параметром `ProcessTree`; тесты `local_background_shell_no_ps_test.dart`, `local_execution_env_tree_walk_log_test.dart`, `stdio_process_transport_no_ps_test.dart` переходят на него.
- Из `codelab_agent_io/lib/src/env/process_tree.dart` уходят `terminateTree(Process)` и `descendantsOf` вместе с их тестами; сценарии переходят в тесты `codelab_process` и остаются в тестах `LocalExecutionEnv` и MCP.

**Что не переводится — проба процессов.** `LocalProcessProbe.terminateTree(pid)` (`lib/src/env/process_probe.dart`, change `add-background-jobs`, D13.1, D13.9) завершает дерево процесса, который агенту не ребёнок: pid из журнала, защита своего процесса и предков, крайний срок 6,5 с, fail-closed без сигналов при отказе снимка. Это другой контракт, чем `ProcessTree.terminate(Process)` (D5: при отказе снимка — сигналы корню по handle). Проба использует из `process_tree.dart` `firstExistingTool`, `psSearchPaths`, `killSearchPaths`, `psExecutable`, `killExecutable`, `runTool` (срок 2 с), `processParents`, `childrenOf` и `terminatePids(deadline:)`. Поэтому `process_tree.dart` целиком удалить нельзя, пока не решён Q4: оставить эти помощники в `codelab_agent_io` или перенести pid-API в `codelab_process`.

**Что сохраняется параметрами.** Сроки агента: `grace` 2 с у `exec` и фоновой задачи, 5 с у MCP; EOF 2 с и ожидание кода после `SIGKILL` у MCP — константы транспорта, как сейчас. ENV-5 (возврат `exec` и `kill()` ≤ 5 с после сигнала) и предел закрытия MCP 10 с выдерживаются (D4).

**Что меняется в наблюдаемом поведении агента** — дельты `agent-execution-env` и `agent-mcp-client`:
1. **Срок потомков общий для дерева.** Если корень вышел по `SIGTERM` раньше срока, потомок получает остаток `grace`, а не немедленный `SIGKILL`. Видно только на дереве, где корень выходит сразу, а потомок обрабатывает `SIGTERM` дольше. Возврат `exec` и `kill()` в этом случае может прийти позже, но в пределах ENV-5.
2. **Вызов `ps` при остановке своих процессов ограничен 500 мс** вместо 2 с (D4; Q5). Проба процессов сохраняет 2 с.

Отказ `ps` уже не оставляет корень живым (`add-background-jobs`, D13.9, мера 3) — это поведение сохраняется, а не вводится этим change.

Почему унификация, а не параметр «как раньше» (D2). Параметр раннего `SIGKILL` сохранил бы режим, который расходится с текстом спецификации `agent-execution-env` («до 2 с ожидания, `SIGKILL` оставшимся») и с соседней веткой MCP (`terminatePids` уже даёт потомкам полный срок). Две семантики в одном API — источник ошибок выбора. Изменение 1 касается редкого случая и укладывается в существующие пределы.

Отклонено:
- **Оставить агента на своей реализации** (прежний D9): отклонено решением пользователя; две реализации расходились бы дальше.
- **Сохранить `terminateTree(Process)` как обёртку в `codelab_agent_io`:** лишний слой (§13). Вызовов четыре (`exec`, `kill()` фоновой задачи, два места MCP), они переписываются прямо.
- **Журнал итога у агента** (`exec`, фоновая задача, MCP): не в этом change, у агента своя модель событий (`mcp.server.closed`, `exec.tree_walk_failed`, `mcp.server.tree_walk_failed`, `job.kill_failed`). Итог доступен значением, событие можно добавить отдельно.

### D10. Пакеты, зависимости, сторож, граф

**Новый пакет `packages/dart/codelab_process`:**
- `pubspec.yaml`: `resolution: workspace`, `dependencies: meta`, `dev_dependencies: lints, test`;
- `analysis_options.yaml` по образцу соседних чистых Dart-пакетов;
- `AGENTS.md` пакета: назначение, границы, кто импортирует, тесты на реальных процессах;
- барель `lib/codelab_process.dart`, код в `lib/src/`;
- член `workspace:` корневого `pubspec.yaml`; после добавления — `melos bootstrap`.

**Зависимости:**
- `codelab_acp_transports` → `codelab_process` (импорт только в `lib/src/io/`);
- `codelab_client_io` → `codelab_process`;
- `codelab_agent_io` → `codelab_process`.

Направление: `codelab_process` — лист, сам ни от чего в monorepo не зависит. Циклов нет.

**Сторож (`packages/dart/codelab_architecture_tests/test/support/rules.dart`):**
1. **`'package:codelab_process/'` добавляется в `webUnsafe`.** Пакет — `dart:io` по назначению. Тогда он автоматически запрещён:
   - всем web-безопасным пакетам: `codelab_agent_core`, `codelab_agent_acp`, `codelab_agent_mcp`, `codelab_client_acp`, `codelab_client_core`;
   - основным барелям `codelab_embedded` и `codelab_setup`;
   - основному барелю `codelab_acp_transports`.

   У транспорта разрешён только в `lib/io.dart` и `lib/src/io/`, а seal запрещает основному барелю ссылаться на эти файлы. Web-безопасность бареля transports сохраняется.
2. **Правило самого пакета:** `PackageRule('packages/dart/codelab_process', forbidden: ['package:flutter/', 'package:codelab_'])` — лист не знает ни одной стороны и ни одного пакета monorepo.
3. **Правило `codelab_agent_io`** не меняется: префикс `package:codelab_acp_` не задевает `codelab_process`.

**Allowlist (`pubspec_allowlist_test.dart`):**
- `processAllowlist = {'meta'}` и тест «`codelab_process` depends only on its allowlist»;
- `clientIoAllowlist` += `codelab_process`;
- `ioAllowlist` (`codelab_agent_io`) += `codelab_process`. Расширение allowlist агентского пакета — через этот OpenSpec change (`agent-core/01-layers-and-packages.md` §1.2, workspace-architecture «Автоматический сторож границ пакетов»);
- **обратный allowlist** `processDependents = {codelab_acp_transports, codelab_client_io, codelab_agent_io}`. Новый тест проходит по всем членам workspace и падает, если `codelab_process` в `dependencies` ещё у кого-то: у приложений, мостов, ядра. Для приложений это дублирует их allowlist, а для пакетов без allowlist (`codelab_acp_transports`, `codelab_acp_protocol`, `codelab_acp_testing`, `codelab_ui`) — единственная проверка.

Allowlist `codelab_acp_transports` в сторже нет (как и сейчас). Обратный allowlist закрывает вопрос «кто может» без нового allowlist транспорта.

**Документы со списками пакетов и графом:**
- корневой `AGENTS.md` §5 — дерево и «Назначение пакетов»;
- `README.md` — таблица пакетов, mermaid-граф и рёбра;
- `docs/architecture/layers-and-dependencies.md` §53;
- `docs/architecture/technology-stack.md` (дерево §14);
- `docs/architecture/proposals/agent-core/01-layers-and-packages.md` (allowlist `codelab_agent_io`) и `04-execution-env.md` §4.6 (алгоритм, шаг 4);
- `packages/dart/codelab_agent_io/AGENTS.md` и `packages/dart/codelab_client_io/AGENTS.md` (§2, allowlist).

Документы в `docs/architecture/` обновлены при подготовке change. `AGENTS.md` и `README.md` — задачи (tasks.md, раздел 1).

**Публичный API** меняется совместимо: новый пакет, необязательные именованные параметры (`StdioAcpTransport(onTreeTerminated:)`, `IoTerminalProcessRunner(logger:)`, `ioTransportResolver(logger:)`). Из `codelab_agent_io` уходит только код `src/`: `process_tree.dart` барелем не экспортирован (барель экспортирует из `env/` только `LocalProcessProbe` из `process_probe.dart`), его помощники импортируют `process_probe.dart`, `local_execution_env.dart` и `mcp/stdio_process_transport.dart`.

### D11. Тесты

Все тесты процессов — на Dart VM, с реальными процессами `/bin/sh`, `testOn: '!windows'` (`AGENTS.md` §21: в `feature/*` разрешено). Pid внука записывается в файл во временной папке. «Процесс мёртв» проверяется чтением `ps -A -o pid=`: внук нам не ребёнок, `exitCode` его не дождаться.

- **`codelab_process/test/process_tree_test.dart`:**
  - модульные тесты через шов: разбор таблицы, обход в ширину, отказ `ps` (исключение, ненулевой код, превышение предела, мусор в выводе) → сигнал корню и `snapshot: failed`; после зависания `ps` больше не вызывается; ветка Windows (`taskkill` успешен или упал);
  - на реальных процессах:
    - внук с `trap '' TERM` получает `SIGKILL` через ~`grace`;
    - корень и внук выходят по `SIGTERM` — `terminate` завершается раньше срока, `killed: 0`;
    - потомок обрабатывает `SIGTERM` 1 с при мгновенно вышедшем корне — `SIGKILL` не получает;
    - корень вышел до `terminate`, снимок взят раньше — сигналы только живому потомку;
    - потомок, рождённый обработчиком `SIGTERM`, попадает в повторный снимок;
    - `grace: 5 с` соблюдается.
- **`codelab_architecture_tests`:**
  - правило `codelab_process` (импорт `package:codelab_client_acp/` из `lib/` — нарушение);
  - `package:codelab_process/` в основном бареле transports или в `codelab_client_core` — нарушение, а в `lib/src/io/` transports — нет;
  - allowlist `codelab_process`;
  - обратный allowlist (`codelab_process` в `apps/codelab_desktop/pubspec.yaml` — нарушение);
  - имя пакета по ADR-0002.
- **`codelab_acp_transports/test/io/stdio_acp_transport_close_test.dart`:**
  - агент, игнорирующий EOF и `SIGTERM`, с внуком `trap '' TERM` — оба мертвы, `close(timeout: 200 мс)` ≤ ~3 с;
  - агент выходит по EOF, внук игнорирует EOF и `SIGTERM` — внук мёртв, корень сигналов не получал;
  - агент выходит по EOF без потомков — `onTreeTerminated` не вызывается;
  - сбой `onTreeTerminated` не мешает `close`;
  - прежние сценарии D3/D13 зелёные;
  - `web_safe_barrel_test.dart` зелёный.
- **`codelab_client_io/test/platform/terminal_process_runner_kill_test.dart`:**
  - команда `sh -c '…trap "" TERM… & echo $! > pid; wait'` — после `kill()` корень и внук мертвы, `kill()` ≤ ~3 с;
  - статус выхода выводится из кода корня;
  - повторный `kill()` — no-op, снимка нет;
  - логгер получает `terminal_process_tree_terminated` с `descendants ≥ 1` и без pid и команды.
- **`codelab_client_io/test/transport/`** — `ioTransportResolver(logger:)` передаёт обратный вызов; событие `stdio_agent_tree_terminated` без pid и аргументов.
- **`codelab_agent_io`:**
  - `test/env/` (`LocalExecutionEnv`): прежние сценарии «Процесс игнорирует SIGTERM», «Отмена убивает внуков» зелёные; новый — потомок, обрабатывающий `SIGTERM` 1 с при мгновенно вышедшем корне, завершается сам, `exec` укладывается в ENV-5;
  - `test/env/local_background_shell_test.dart`: «kill завершает внука» зелёный; новый — потомок с тем же обработчиком `SIGTERM` при `kill()` фоновой задачи не получает `SIGKILL`, `kill()` ≤ 5 с;
  - тесты без `ps` (`local_execution_env_tree_walk_log_test.dart`, `local_background_shell_no_ps_test.dart`, `stdio_process_transport_no_ps_test.dart`, группа «exec по таймауту без ps» `process_tree_test.dart`) — на шве `ProcessTree` вместо `ps:`, ожидания прежние (логи, ошибка `kill()` фоновой задачи);
  - `test/mcp/stdio_process_transport_test.dart`: прежние сценарии закрытия зелёные; потомок сервера, переживший выход по EOF, мёртв; «Сервер не выходит по EOF» ≤ 10 с;
  - тесты удалённого `terminateTree(Process)` (группа «terminateTree(Process) без снимка таблицы» `test/env/process_tree_test.dart`) переносятся в `codelab_process`; группа «terminatePids: крайний срок» и `process_probe*_test.dart` остаются с помощниками пробы (Q4).
- **`apps/codelab_desktop`, `apps/codelab_cli`** — проводка: адаптер и фабрики транспорта получают логгер (существующие тесты composition root).
- **Ручная проверка на macOS** (сборка `--profile`), не `test:e2e:app:*`:
  - внешний stdio-агент выполняет `terminal/create` с `sh -c "sleep 600 & wait"`;
  - Cmd+Q;
  - `ps -o pid,ppid,command -A` — `sleep 600` нет.

## Risks / Trade-offs

- **Потомки уже вышедшего корня** (`sh -c "server &"` вышел сам; агент или MCP-сервер упал до `close`) не завершаются: связь потеряна в момент выхода корня. Подписки на выход потомков в `dart:io` нет. Linux `PR_SET_CHILD_SUBREAPER` из Dart недоступен без FFI. Остаточный риск. Для `terminal/*` сироту видно: такой потомок держит каналы вывода, и `terminal/wait_for_exit` дочитывает вывод с пределом `_outputDrainTimeout`.
- **Изменение поведения агента** (D9). Потомок получает остаток срока вместо немедленного `SIGKILL`, `exec`, `kill()` фоновой задачи и закрытие MCP могут вернуться позже — в пределах ENV-5 и 10 с. Срок `ps` при остановке своих процессов — 500 мс вместо 2 с (Q5). Отражено в дельтах `agent-execution-env` и `agent-mcp-client`.
- **`ps` по абсолютным путям и у клиента** (D4, D5). Общая реализация переносит на клиента правило агента: `ps` — первый существующий из `/bin/ps`, `/usr/bin/ps`. На системах, где `ps` лежит только вне списка (NixOS, Guix), клиент, как и агент (решение Q12 `add-background-jobs`), теряет обход потомков: сигналы получает только корень, итог `snapshot: failed` с уровнем `warning`. Подтверждение — Q6.
- **Новый пакет** (§13). Оправдан тремя потребителями по обе стороны и изоляцией платформенного API (`ps`, `taskkill`, `Platform.isWindows`). Цена — пакет, `AGENTS.md`, правило сторожа, allowlist-записи, правки графа и списков пакетов.
- **`ProcessTreeTermination` в сигнатуре `StdioAcpTransport`** делает `codelab_process` частью публичного API `io.dart` транспорта. Потребители, передающие `onTreeTerminated` напрямую, должны зависеть от `codelab_process`; для app это решено функцией `codelab_client_io` (D8), без прямой зависимости.
- **Нагрузка `ps`.** 1–2 снимка на завершение и опрос каждые 100 мс только при живых потомках. На машине с тысячами процессов один снимок — десятки миллисекунд. Пределы — D4.
- **Повторное использование pid** — D7. Остаточный риск микросекунд, как находка G прежнего change.
- **Завершение потомков stdio-агента после штатного EOF** может завершить процесс, который сторонний агент оставил намеренно и не отвязал. Для намеренного ухода есть `setsid` или двойной `fork` — такие процессы не в дереве. Принято пользователем (Q1).
- **Windows** без мягкой фазы и без потомков вышедшего корня (D6). Для корня поведение не меняется. Проверяется только модульным тестом.
- **Гонки (`AGENTS.md` §9, §12)** — D7: no-op для вышедшего, общий `Future` для параллельных вызовов, неизменный порядок `close`, таймеры принадлежат операции.
- **Permissions и containment (§10).** Не меняются. Новых путей запуска процессов от агента или модели нет. `ps` и `taskkill` запускаются с фиксированными аргументами, без данных агента и модели; `ps` — по абсолютному пути, поэтому подложенный в рабочую папку проекта `ps` (`./bin`, `node_modules/.bin` в `PATH`) не запускается (`add-background-jobs`, D13.9, мера 3). Сигналы уходят только процессам из дерева, которое клиент или агент сам запустил. Containment `cwd` у `terminal/create` и `BoundedEnv` у `exec` прежние.
- **Forward compatibility ACP.** Новых сообщений, полей и состояний нет. Сторонний агент видит два отличия:
  - после `terminal/kill` и `terminal/release` потомки команды тоже завершены, ответ на `terminal/kill` может прийти позже: до ~2 с, пока выходят потомки, при зависшем `ps` — до ~2,5 с;
  - при закрытии stdio-транспорта завершаются потомки агента, пережившие его выход.
- **Web-безопасность.**
  - `package:codelab_process/` входит в `webUnsafe`; основной барель transports, `codelab_client_acp`, `codelab_client_core`, ядро и основные барели мостов его не видят — проверка `guard` и `web_safe_barrel_test.dart`;
  - `web-compile` собирает ядро и основные барели `codelab_embedded` и `codelab_setup`; `codelab_embedded` зависит от `codelab_agent_io` и через него от `codelab_process`, поэтому `web-compile` нужен как проверка, что `io.dart` моста по-прежнему не достижим из web-точки входа.
- **Allowlist ядра агента (PKG-2).** `codelab_agent_core` не меняется. Расширяется allowlist `codelab_agent_io` (§1.2) — через этот change.

## Migration Plan

Миграции данных нет: состояние в памяти, форматы файлов и ACP не меняются. После слияния — `melos bootstrap` (новый член workspace).

Откат — вернуть `_terminate()`, `_waitForProcessExit` и агентский `process_tree.dart` из истории, удалить пакет из `workspace:` и записи сторожа.

## Open Questions

Решено пользователем 2026-11-13:

- **Q1.** Потомков stdio-агента, переживших его штатный выход по EOF, завершать: `SIGTERM` → 2 с → `SIGKILL` (D3).
- **Q2.** Журнал завершения stdio-агента — через обратный вызов `StdioAcpTransport(onTreeTerminated:)` и проводку в composition root (D8).
- **Q3.** Перевод агента на общую реализацию — в этом change. Код — в новом пакете `codelab_process` (D1, D9, D10).

Открыты после сверки с `develop` (влит `add-background-jobs`, 2026-12-13):

- **Q4. Помощники пробы процессов.** `LocalProcessProbe` использует из `process_tree.dart` `runTool`, `processParents`, `childrenOf`, `terminatePids(deadline:)`, `firstExistingTool`, `psSearchPaths`, `killSearchPaths` (D9, «Что не переводится»). Варианты: (а) оставить их в `codelab_agent_io` (файл сужается до помощников пробы, требование «Проба процессов ОС» продолжает на него ссылаться) — тогда в агенте остаются две реализации снимка `ps` и запуска со сроком, а цель «одна реализация» выполняется только для завершения своих процессов; (б) перенести pid-API (`snapshot`, завершение по списку pid с крайним сроком, поиск утилит) в `codelab_process` — одна реализация, но публичный API пакета растёт и включает fail-closed контракт пробы. Задача 5.3 до ответа удаляет только `terminateTree(Process)` и `descendantsOf`.
- **Q5. Срок `ps` у агента.** Решение Q15 `add-background-jobs` задало 2 с на каждый запуск `ps` и `kill`; этот change задаёт 500 мс в `ProcessTree` (D4), иначе `kill()` клиента выходит за 2,5 с. Подтвердить, что для `exec`, `kill()` фоновой задачи и MCP stdio агент переходит на 500 мс, а проба процессов сохраняет 2 с.
- **Q6. `ps` по абсолютным путям у клиента.** Общая реализация делает правило D13.9 (мера 3) обязательным и для `terminal/*` и stdio-агента клиента (Risks). Подтвердить, что потеря обхода потомков у клиента на NixOS и Guix допустима, как у агента (Q12 `add-background-jobs`).
