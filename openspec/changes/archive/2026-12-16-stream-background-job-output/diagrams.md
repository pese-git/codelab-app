# Схемы change `stream-background-job-output`

Иллюстрация к `design.md` (модели A и B; решения Q1–Q7 от 2026-12-12, модель B и Q8–Q14 — решение пользователя 2026-12-13: итерация 1 — модель B, итерация 2 — модель A; Q15–Q18 — 2026-12-14: встроенный агент через терминал клиента — change `show-embedded-exec-output` (SEEO), показ терминала клиента — change `show-terminal-output-in-tool-call` (STO), Q8 снят). Источник истины — `design.md`, `proposal.md` и дельты спецификаций; при расхождении прав `design.md`. Пометка «план» — то, чего в коде ещё нет: расширения `terminalEvents` и `background`, `AgentSession.backgroundJobs`, представление вывода в клиенте, пакет `codelab_process` (отдельный change П3 `add-client-process-tree-termination`, не влит; позже влит — [архив](../2026-12-16-add-client-process-tree-termination/design.md)). Итерации 1–3 `add-background-jobs` (локальный режим, журнал, терминал клиента с опросом) — в коде или в ветке итерации 3.

## 1. Где идёт процесс и откуда UI берёт вывод

Выбор делается при открытии сессии по тому, как запущен агент; источник вывода в UI — по согласованным расширениям (D12, D13, D17).

```mermaid
flowchart TD
    A[session/new или session/load] --> B{Как запущен агент?}
    B -->|embedded-*| X{SEEO: execThroughClient,<br/>terminal клиента и песочница не обязательна?}
    X -->|да| T
    X -->|нет| L[Модель B: процесс у агента<br/>LocalExecutionEnv, kind local<br/>ENV-6, дерево, ProcessProbe]
    B -->|serve --local-exec| L
    B -->|serve без --local-exec| D{Клиент объявил terminal?}
    D -->|нет| N[Фона нет<br/>acp.session.background_off]
    D -->|да| T[Модель A: терминал клиента<br/>kind terminal]
    T --> E{terminalEvents согласован?}
    E -->|да| S[Агенту: поток _codelab/terminal/*<br/>outputSource = stream]
    E -->|нет| P[Агенту: опрос terminal/output<br/>outputSource = poll]
    L --> LB{background согласован?}
    LB -->|да| UB[UI: поток _codelab/background/* → ToolCallView.backgroundOutput<br/>остановка _codelab/background/kill]
    LB -->|нет| UN[UI: живого вывода нет<br/>только job_output модели]
    T --> TU[UI: снимок терминала STO → ToolCallView.terminals<br/>остановка — _codelab/background/kill,<br/>если background согласован]
```

## 2. Модель A: поток терминала клиента (`terminalEvents`, итерация 2, план)

```mermaid
sequenceDiagram
    participant M as Модель
    participant J as JobManager (агент)
    participant L as ACP-связь (stdio или WebSocket)
    participant C as Клиент (терминал)
    M->>J: exec run_in_background
    J->>J: регистрирует stream до запроса
    J->>L: terminal/create (_meta.codelab.terminalEvents.stream)
    L->>C: terminal/create
    C-->>L: terminalId (pid в версии 1 нет — решение Q11)
    L-->>J: terminalId
    J-->>M: Started background job … (ход продолжается)
    loop пока процесс работает
        C->>L: _codelab/terminal/output (offset, text)
        L->>J: вывод; дубли и перекрытия отбрасываются
    end
    C->>L: _codelab/terminal/exit (exitStatus, outputBytes)
    L->>J: выход
    J->>L: terminal/release (один раз)
    J-->>M: job-notice на следующем ходе
```

## 3. Модель A, запасной путь: опрос (клиент без `terminalEvents`, итерация 3)

```mermaid
sequenceDiagram
    participant J as JobManager
    participant C as Клиент (терминал)
    J->>C: terminal/create
    C-->>J: terminalId
    loop каждые jobs.poll_interval (5 с)
        J->>C: terminal/output
        C-->>J: output, truncated, exitStatus?
        J->>J: TerminalMirror: приращение по длине или якорю<br/>(заметка и job.output_gap при потере)
    end
    Note over J,C: exitStatus в ответе → переход exited,<br/>затем terminal/release
```

## 4. Модель B: вывод процесса агента в UI (`background`, итерация 1, план)

```mermaid
sequenceDiagram
    participant M as Модель
    participant J as JobManager (агент)
    participant B as SessionBridge и отправитель<br/>(codelab_agent_acp)
    participant C as Клиент (client_acp → client_core)
    participant U as UI
    M->>J: exec run_in_background
    J->>J: LocalExecutionEnv.spawn, kind local
    J-->>B: JobStarted
    B->>C: tool_call_update completed<br/>_meta.codelab.background {jobId, kind: local}
    C->>U: ToolCallView вызова exec: backgroundOutput, canStopBackground
    loop пока процесс пишет
        J-->>B: outputChanged(jobId)
        B->>J: slice(jobId, from: sent, maxBytes: 64 КиБ)
        B->>C: _codelab/background/output (offset, text), не чаще 50 мс
        C->>C: идемпотентность по offset, очистка по правилу STO,<br/>публикация не чаще 100 мс
        C->>U: CodeLabToolCallTerminal (блок STO)
    end
    opt пользователь нажал «Stop»
        U->>C: остановить jobId
        C->>B: _codelab/background/kill {sessionId, jobId}
        B->>J: stopByUser(jobId) → дерево процессов
        B-->>C: {"state":"killed"}
    end
    J-->>B: JobSettled
    B->>C: _codelab/background/exit (state, killedBy, outputBytes)
    J-->>M: job-notice (stopped by the user / exited)
```

## 5. Модель B: переподключение и догон (`serve --ws --local-exec`)

```mermaid
sequenceDiagram
    participant A as Соединение A
    participant S as Сервер агента (сессия, JobManager)
    participant B as Соединение B
    A->>S: initialize (background), session/prompt → фоновая задача
    S->>A: output offset 0..n
    Note over A,S: A закрылось: ход отменён, сессия открыта,<br/>задача работает, курсоры A выброшены
    B->>S: initialize (background), session/load
    S->>B: реплей: tool_call с _meta.codelab.background<br/>{jobId, kind: local, state: running}
    S-->>B: ответ session/load
    S->>B: догон: output с начала кольца (offset ≥ 0)
    S->>B: живой output
    Note over B: клиент сливает догон с принятым по offset,<br/>пропуск — «Earlier output omitted» (truncated)
```

## 6. Остановка задачи (`job_kill`, UI, срок жизни, закрытие сессии)

```mermaid
sequenceDiagram
    participant U as Причина
    participant J as JobManager
    participant P as Процесс
    U->>J: job_kill (model) / _codelab/background/kill (user) / timeout / sessionClose
    Note over J: синхронный переход в killed или timedOut;<br/>первый переход выигрывает, повтор — итоговое состояние
    alt kind local (модель B)
        J->>P: дерево процессов (LocalExecutionEnv)
    else kind terminal (модель A)
        opt режим poll и job_kill модели
            J->>P: terminal/output (внеочередной)
        end
        J->>P: terminal/kill
        J->>P: ожидание exit (stream) или финальный terminal/output (poll)
        J->>P: terminal/release (ровно один раз)
    end
    Note over J: user → уведомление «stopped by the user»;<br/>model → notice: false
```

## 7. Разрыв и сбой

```mermaid
flowchart TD
    X[Событие] --> A{Что произошло?}
    A -->|Модель A: клиент отсоединился, в том числе встроенный агент по SEEO| B[Реестр потоков очищен<br/>задачи сразу lost<br/>клиент завершает терминалы]
    A -->|Модель B: клиент отсоединился, serve --ws --local-exec| BB[Задачи работают<br/>курсоры потока выброшены<br/>session/load → догон]
    A -->|Модель B: встроенный агент с локальным исполнением, закрыт клиентский конец| BE[Задачи остановлены как локальные<br/>поток не отправляется]
    A -->|Сбой процесса агента или app| D[Сироты kind local<br/>восстановление по pid, host, времени старта]
    A -->|Сбой клиента, модель A| E[pid клиента не пишется<br/>исход unknown, процесс не трогается]
    B --> F[Уведомление lost в следующем ходе]
    D --> G[Сирота завершён пробой, left или unknown]
```

## 8. Сводка путей вывода

```mermaid
flowchart LR
    subgraph Агент
        JM[JobManager]
        BP[порт BackgroundProcess]
        SBJ[SessionBackgroundJobs<br/>list, slice, outputChanged, stopByUser]
    end
    JM --> BP
    JM --> SBJ
    BP -->|local| LP[LocalExecutionEnv<br/>chunks, pid, дерево]
    BP -->|terminal, stream| TS[терминал клиента<br/>+ _codelab/terminal/*]
    BP -->|terminal, poll| TP[терминал клиента<br/>+ terminal/output по таймеру]
    SBJ -->|только kind local| BS[_codelab/background/output, /exit<br/>в UI клиента]
    LP --> H1[serve --local-exec<br/>embedded-* локально]
    TS --> H2[serve без --local-exec или embedded-* по SEEO<br/>клиент с terminalEvents]
    TP --> H3[то же, клиент без расширения]
```

## 9. Границы пакетов: кто за что отвечает

```mermaid
flowchart TB
    subgraph APPS[Приложения: composition root]
        DESK[apps/codelab_desktop<br/>маппер backgroundOutput → CodeLabToolCallTerminal, кнопка Stop<br/>флаг хоста background]
        CLI[apps/codelab_cli<br/>test-scenario: правила пропуска<br/>background не объявляет — Q10]
        AGENTBIN[apps/codelab_agent<br/>serve --stdio / --ws / --local-exec]
    end

    subgraph BRIDGE[Мосты]
        EMB[codelab_embedded<br/>сборка встроенного агента; execThroughClient — SEEO<br/>этот change кода не меняет]
    end

    subgraph AGENT[Сторона агента]
        CORE[codelab_agent_core<br/>JobManager, порт BackgroundProcess<br/>outputSource план; SessionBackgroundJobs план<br/>JobKillReason.user план]
        AIO[codelab_agent_io<br/>LocalExecutionEnv, ProcessProbe]
        AACP[codelab_agent_acp<br/>AcpClientBackgroundEnv: terminal/* агент → клиент<br/>приём _codelab/terminal/* план<br/>отправитель _codelab/background/* и kill план]
    end

    subgraph PROTO[Протокольный слой]
        PROTOCOL[codelab_acp_protocol<br/>модели ACP с _meta — без изменений]
        TRANS[codelab_acp_transports<br/>InProcessAcpLink, stdio, WebSocket]
    end

    subgraph CLIENT[Сторона клиента]
        CACP[codelab_client_acp<br/>объявление terminalEvents и background план<br/>отправка _codelab/terminal/* на changes и outputSince план<br/>маршрутизация _codelab/background/*, kill план]
        CCORE[codelab_client_core<br/>ClientWorkspace: вывод модели B план;<br/>ToolCallView.backgroundOutput, canStopBackground рядом с terminals STO]
        CIO[codelab_client_io<br/>IoTerminalProcessRunner.outputSince план]
        UIK[codelab_ui<br/>CodeLabToolCallTerminal STO, действие Stop план]
    end

    TEST[codelab_acp_testing<br/>фикстуры tool-exec-background-*]

    DESK --> EMB
    CLI --> EMB
    AGENTBIN --> AACP
    EMB --> AACP
    EMB --> AIO
    AACP --> CORE
    AIO --> CORE
    AACP --> PROTOCOL
    CACP --> PROTOCOL
    AACP -.JSON-RPC по.-> TRANS
    CACP -.JSON-RPC по.-> TRANS
    DESK --> CCORE
    CLI --> CCORE
    CCORE --> CACP
    DESK --> CIO
    CLI --> CIO
    DESK --> UIK
    TEST -.dev.-> AACP
    TEST -.dev.-> CACP
```

Новых пакетов и рёбер нет: правила сторожа и граф `README.md` не меняются (D11). Пакет `codelab_process` вводит отдельный change П3 `add-client-process-tree-termination` и для этого change не нужен.

## 10. Модель A: путь одной фоновой команды по пакетам

```mermaid
sequenceDiagram
    participant CORE as agent_core<br/>(JobManager, exec)
    participant AACP as agent_acp<br/>(AcpClientBackgroundEnv)
    participant PROTO as acp_protocol +<br/>acp_transports
    participant CACP as client_acp<br/>(AcpClientApplication)
    participant CIO as client_io<br/>(IoTerminalProcessRunner)
    CORE->>AACP: spawn(command, cwd, env, outputByteLimit)
    AACP->>PROTO: terminal/create (+ stream, план)
    PROTO->>CACP: terminal/create
    CACP->>CIO: запуск процесса (sh -c)
    CACP-->>PROTO: terminalId
    PROTO-->>AACP: terminalId
    AACP-->>CORE: BackgroundProcess (kind: terminal)
    Note over CORE,CIO: вывод агенту — опрос terminal/output (сейчас)<br/>или _codelab/terminal/* по changes и outputSince (план);<br/>вывод в UI — снимок терминала STO
    CORE->>AACP: kill / release
    AACP->>PROTO: terminal/kill, terminal/release
    PROTO->>CACP: terminal/kill, terminal/release
    CACP->>CIO: остановка процесса (корень; дерево — change П3)
```

## 11. Модель B: путь вывода по пакетам

```mermaid
sequenceDiagram
    participant AIO as agent_io<br/>(LocalExecutionEnv)
    participant CORE as agent_core<br/>(JobManager, SessionBackgroundJobs)
    participant AACP as agent_acp<br/>(отправитель на сессию)
    participant CACP as client_acp<br/>(AcpClientApplication)
    participant CCORE as client_core<br/>(представление вывода)
    participant UI as desktop
    AIO-->>CORE: chunks процесса
    CORE-->>AACP: outputChanged(jobId)
    AACP->>CORE: slice(jobId, from, maxBytes)
    AACP->>CACP: _codelab/background/output
    CACP->>CCORE: сырые params + поколение
    CCORE->>UI: ToolCallView.backgroundOutput, canStopBackground
    UI->>CCORE: «Stop»
    CCORE->>CACP: use case остановки
    CACP->>AACP: _codelab/background/kill
    AACP->>CORE: stopByUser(jobId)
    CORE->>AIO: kill() — дерево процессов
```

На шагах `CCORE->>UI` клиентское ядро публикует `ToolCallView.backgroundOutput` и `canStopBackground`, а desktop рисует их блоком `CodeLabToolCallTerminal` STO и кнопкой «Stop» строки вызова (D17, D21).

## 12. Удалённый агент: где исполняется фон и как вывод попадает в UI (D12)

Сторону исполнения задаёт флаг `--local-exec` при запуске агента, а не сессия и не объявление клиента. Флаг общий для файлов и команд.

```mermaid
flowchart TD
    A[codelab-agent serve --ws или --stdio на удалённой машине] --> B{Флаг --local-exec при запуске?}
    B -->|да, вместе с --workspace-root| L[Модель B: фон на машине агента<br/>LocalExecutionEnv, kind local<br/>ни одного terminal/* клиенту]
    B -->|нет| C{Клиент объявил terminal?}
    C -->|да| T[Модель A: фон на машине клиента<br/>kind terminal, pid null<br/>агенту — поток terminalEvents или опрос]
    C -->|нет| N[Фона нет<br/>acp.session.background_off]
    L --> LU[UI: _codelab/background/* при согласовании<br/>по --ws и по --stdio]
    L --> LOFF[--ws, отключение: ход отменён, сессия открыта,<br/>задачи работают; session/load — реплей и догон]
    T --> TU[UI: снимок терминала STO]
    T --> TOFF[Отключение: задачи lost; сбой клиента — unknown]
```

Доступ к `--ws --local-exec` — только loopback: удалённый клиент идёт через `ssh -L` или обратный прокси с TLS на машине агента, либо через `ssh host codelab-agent serve --stdio --local-exec` (D3 `add-agent-remote-exec`). Поток модели B — обычные кадры соединения и работает по любому из этих путей.
