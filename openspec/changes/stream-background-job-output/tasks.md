Задачи ниже — модели B и A (design.md, D1–D21). Решения Q1–Q7 — решение пользователя 2026-12-12, модель B и Q8–Q14 — 2026-12-13, Q15–Q18 — 2026-12-14 (сверка с STO и SEEO). Открыты Q19–Q23 с предложенными ответами (Q23 — расхождения, найденные ревью итерации 1: (а) к подтверждению пользователем, (б) снят исправлениями ревью); задачи ниже написаны по предложенным ответам и помечены, где ответ на вопрос их меняет.

Порядок (решения пользователя Q12, Q16): 0 → STO вливается в `develop` → 0.5 (перебазирование) → 1 (итерация 1, модель B и остановка, отдельный PR) → 2 (итерация 2, модель A, отдельный PR; может быть отложена, приоритет — Q20) → 3. Задачи, где встречается `execThroughClient` (1.9a, 2.10c), ждут merge SEEO (П5). Внутри групп — пары «красный тест → реализация» со ссылкой на сценарий спецификации. TDD — `codelab_agent_core/AGENTS.md` §2: красный тест каждой пары коммитится отдельно до кода, и только по явной просьбе пользователя. Все команды — через `fvm`. Интеграционные тесты — только на Dart VM (`AGENTS.md` §21).

Метки:
- `[agent]` — `codelab_agent_core`, `codelab_agent_acp`, `codelab_embedded`;
- `[protocol]` — фикстуры и фейки `codelab_acp_testing`;
- `[client]` — `codelab_client_acp`, `codelab_client_core`, `codelab_client_io`, `apps/codelab_cli`;
- `[desktop]` — `apps/codelab_desktop`, `packages/flutter/codelab_ui`.

Задач `[site]` нет.

**Что изменилось 2026-12-14** (сводка для исполнителей):
- переписаны: 1.9 (локальное исполнение явно без `execThroughClient`), 1.12 и 1.13 (дополнены переделкой 1.12a/1.13a), 1.17 (одна карточка STO), 2.3–2.6 (поток на порте STO вместо потока байт), 2.10a (без `shellThroughClient`), 3.1 (документация);
- добавлены: 0.5 (перебазирование на STO), 0.6 (документы границы по решениям 2026-12-14), 1.9a (встроенный агент через терминал клиента, после SEEO), 1.12a/1.13a (переделка клиентского ядра), 1.16a (`codelab_ui`), 2.2a (порт `outputSince`), 2.10c (shell через клиента с потоком, после SEEO);
- отменено: источник «терминал клиента» в представлении `codelab_client_core` (часть 1.13), собственная карточка фоновой задачи в desktop (прежняя 1.17), поток байт порта (прежние 2.4, 2.6).

**Состояние 2026-12-15** (сверено с `git log develop..HEAD` и рабочим деревом ветки): итерация 1 реализована коммитами до `11ecbdc2`. Двойное ревью итерации 1 проведено, его исправления внесены в код (задача 1.19) и пока не закоммичены. Проверки итерации 1 до исправлений прогнаны `check-runner` — зелёные, кроме предсуществующего падения `host_paths_session_test` на macOS (не из этого change). После исправлений ревью проверки (1.18, 3.3) ещё не перепрогнаны. Открыты: 1.9a (ждёт SEEO), 1.18, 3.2–3.4b, вся итерация 2.

## 0. Решения, предусловия, документы до кода

- [x] 0.1 Ответы пользователя на Q1–Q7 записаны в design.md, раздел «Решения по открытым вопросам» (2026-12-12); пересмотр 2026-12-13 (модель B) записан там же с пометками.
- [x] 0.1a Решения пользователя 2026-12-13 по Q8–Q14 записаны в design.md.
- [x] 0.1b Решения пользователя 2026-12-14 по Q15–Q18 (SEEO остаётся и Q8 снят, STO первым, UI модели B через `ToolCallView` и одну карточку, единое правило очистки STO) записаны в design.md; открытые Q19–Q22 — в «Open Questions».
- [x] 0.2 Предусловие П1: итерация 3 `add-background-jobs` влита в `develop`, change `add-background-jobs` архивирован. Ветка — `feature/<change-id>` от актуального `develop`.
- [x] 0.3 `[agent]` Документы ядра (`codelab_agent_core/AGENTS.md`, «сначала документ»):
  - [x] резерв пространств `_codelab/terminal/*` (клиент → агент) и `_codelab/background/*`, ключей `terminalEvents`, `background` и поля `_meta.codelab.background` в §13.12 `agent-core/13-acp-adapter.md`;
  - [x] `agent-core/13-acp-adapter.md` §13.12.1 — полное описание обоих расширений; согласование с доской (D19, Q14);
  - [x] `agent-core/17-9-background-commands.md` — §17.9.2.1, §17.9.2.2, §17.9.8, §17.9.11, раздел «Реализация в change», шапка статуса.
- [x] 0.4 `[agent]` `[client]` Документы границы: `acp-boundary.md`, `streaming.md` §8, §10, §12–§14, `observability.md` (редакция 2026-12-13).
- [x] 0.5 Предусловие П4: после merge STO (PR #628) в `develop` ветка этого change перебазируется на `develop`. **Выполнено** merge-коммитом `76b58f83` (`develop` с `9376e089`, PR #628, влит в ветку; перебазирования не было — история сохранена merge). Конфликты ожидаются в `codelab_client_acp` (`acp_client_application.dart`, `domain_models.dart` и `.freezed.dart`, `codelab_client_acp.dart`) и `codelab_client_core` (`client_workspace.dart`, `workspace_state.dart`, барель): при разрешении сохраняется код STO, а реализация 1.11/1.13 приводится к нему задачами 1.12a/1.13a. Коммит и push — только по просьбе пользователя.
- [x] 0.6 `codelab-architect` Документы границы по решениям 2026-12-14: `streaming.md` (наши абзацы §8, §12–§14: пропуск → «Earlier output omitted», пределы STO, поток `terminalEvents` на `changes`/`outputSince`), `acp-boundary.md` («Расширения фоновых задач: где разбираются»), §13.12.1 и раздел «Реализация в change» §17.9 (модели с учётом SEEO, показ модели A — STO).

## 1. Итерация 1 — модель B и остановка из UI (`background`)

### Ядро агента

- [x] 1.1 `[agent]` Красные тесты `codelab_agent_core` — сценарии `agent-runtime` «Без фонового режима», «Срез и сигнал вывода», «Срез вытесненной позиции», «Остановка пользователем».
- [x] 1.2 `[agent]` Реализация 1.1: `JobKillReason.user`, `JobManager.slice`, `outputChanged`, `SessionBackgroundJobs`, `AgentSession.backgroundJobs`. Решения 2026-12-14 её не меняют.
- [x] 1.3 `[agent]` Красные тесты `codelab_agent_core` (`test/session/job_journal_test.dart`) — сценарий `agent-sessions` «Остановка пользователем в журнале».
- [x] 1.4 `[agent]` Реализация 1.3: `killedBy: "user"`, `ownerPid` итоговой записи. Без изменений.

### ACP-сервер агента

- [x] 1.5 `[agent]` Красные тесты `codelab_agent_acp` — сценарии `agent-acp-server` «Согласование background», «Вывод локальной задачи клиенту», «Объединение и предел», «Медленное соединение и вытеснение кольца», «Без согласования», «Остановка пользователем», «Остановка задачи терминала клиента», «Повторная остановка и гонка с job_kill», «Чужая сессия и неизвестная задача».
- [x] 1.6 `[agent]` Реализация 1.5. Решения 2026-12-14 её не меняют: отправитель уже ведёт только `kind: local`, метка `kind` берётся из задачи, поэтому `kind: terminal` встроенного агента по SEEO получает метку и остановку без новой проводки (D14, D16).
- [x] 1.7 `[agent]` Красные тесты `codelab_agent_acp` — сценарии «Догон после session/load» и `agent-sessions` «Метка задачи при реплее».
- [x] 1.8 `[agent]` Реализация 1.7. Без изменений.
- [x] 1.9 `[agent]` Тесты `codelab_embedded` (Dart VM, настоящий `LocalExecutionEnv`) — сценарии `embedded-agent` «Вывод фоновой задачи встроенного агента», «Остановка из клиента встроенного агента», «Закрытие клиентского конца». **Переписано 2026-12-14:** открыватель явно без `execThroughClient` (после SEEO — параметр `execThroughClient: false`); до SEEO параметра нет, и тесты не меняются. Код `codelab_embedded` не меняется. **Выполнено:** `packages/dart/codelab_embedded/test/background_stream_test.dart` (`ba488cad`, зелёный после 1.6/1.8); после SEEO — сверить параметр `execThroughClient: false`.
- [ ] 1.9a `[agent]` **Открыта: ждёт merge SEEO (П5).** **Новая, после SEEO (П5).** Красный (вероятно, сразу зелёный — тогда тест-страж) тест `codelab_embedded/test/exec_through_client_test.dart` рядом с тестами SEEO 1.5 — сценарий `embedded-agent` «Фоновая задача через терминал клиента»: `execThroughClient: true`, тестовый ACP-клиент с `terminal` и `background`; метка `kind: "terminal"`, ни одного `_codelab/background/output|exit`, `_codelab/background/kill` → `terminal/kill` и один `terminal/release`, `killedBy: "user"`. Если красный — исправление в `codelab_agent_acp` без изменения требований, иначе вопрос архитектору.

### Клиент

- [x] 1.10 `[client]` Красные тесты `codelab_client_acp` — сценарии `acp-protocol-client` «Объявление по флагу хоста», «Уведомления без согласования», «Остановка задачи».
- [x] 1.11 `[client]` Реализация 1.10: ключ `background`, маршрутизация `_codelab/background/output|exit`, `_meta.codelab.background` в записи вызова, use case остановки. Решения 2026-12-14 её не меняют. **Выполнено:** `a57f0050`, конфликты со STO разрешены в `76b58f83`, доводка под STO — `f48f5a10`.
- [x] 1.12 `[client]` Красные тесты `codelab_client_core` (редакция 2026-12-13). Закоммичены в `e0dce585` (`test/background/background_output_test.dart`); заменены тестами 1.12a (`ca944130` удалил `background_output_test.dart` и `background_output_buffer_test.dart`) — отметка означает «выполнена и заменена», а не «действует».
- [x] 1.13 `[client]` Реализация 1.12 (редакция 2026-12-13). **Закоммичена как WIP в `a57f0050`** (`lib/src/background/`, `ClientWorkspace`, `SessionView.backgroundOutputs`) и заменена 1.13a (`f48f5a10`: удалены `background_output_models.dart`, `terminal_text_sanitizer.dart`, поле в `WorkspaceState`). Отметка означает «выполнена и заменена». Тесты 1.12, противоречащие новой редакции (источник «терминал клиента», элемент «вывод пропущен», буфер 1 МиБ, `SessionView.backgroundOutputs`), переписываются в 1.12a, а не чинятся.
- [x] 1.12a `[client]` **Новая.** Выполнено: `ca944130` (с заглушками сигнатур `ToolCallView.backgroundOutput`/`canStopBackground`). Красные тесты `codelab_client_core` после 0.5 — все сценарии `acp-client-kit` «Вывод фоновых задач в клиенте» (редакция 2026-12-14): «Вывод локальной задачи», «Дубль, перекрытие и пропуск», «Догон после переподключения», «Поздний и чужой вывод», «Задача терминала клиента» (снимок STO через `terminal_view_rig.dart` STO), «Агент без background», «Задача из журнала после session/load», «Возврат каретки и последовательность на границе уведомлений» (свойство: результат равен `terminalDisplayText` конкатенации), «Управляющие символы и секреты без маскирования», «Склейка публикаций и непрочитанность», «Предел завершённых задач». Синхронизация — без `Future.delayed` (`testing.md` §20).
- [x] 1.13a `[client]` **Новая.** Реализация 1.12a — переделка 1.13. Выполнено: `f48f5a10`; исправления ревью итерации 1 внесены (задача 1.19, в том числе снятие `truncated` по `outputBytes` из `exit`, design.md Q23 (б)):
  - `ToolCallView.backgroundOutput` (`available`/`unavailable`, статус — `TerminalStatusView` STO) и `ToolCallView.canStopBackground`; проектор строит их из состояния `ClientWorkspace` рядом с `terminals`; равенство инкрементальной проекции и проекции с нуля сохраняется;
  - `SessionView.backgroundOutputs` убирается из публичного API, `BackgroundOutputView` с сегментами и `BackgroundGapSegment` — тоже;
  - `ClientTerminalSource` и выбор источника убираются: у `kind: terminal` остаётся только `jobId` для остановки, доступность — по статусу снимка STO вызова (или `state` метки без снимка);
  - буфер: хвост 65 536 символов с отбрасыванием первой неполной строки, пропуск → сброс текста и `truncated` (Q19), не больше 32 завершённых задач на сессию (Q22);
  - очистка: `TerminalTextSanitizer` сводится к потоковой форме правил `terminal_text.dart` STO (`\r` с перезаписью последней строки хвоста, `\b`, bidi), одна реализация правил (D20);
  - публикация: окно 100 мс на сессию, `exit` сразу, без `isUnread` и снимка восстановления (правило STO D5, D7);
  - `ClientWorkspace.stopBackgroundJob(sessionId, toolCallId)` для обеих моделей.
  Doc-комментарии по-русски (почему / для чего / как).

### Фикстуры и драйвер

- [x] 1.14 `[protocol]` Красная фикстура `acp/tool-exec-background-local-stream` (D8). `acp/tool-exec-background-local` не меняется.
- [x] 1.15 `[agent]` `[client]` Реализация 1.14 для `conformance:agent` и `conformance:client`. **Переписано 2026-12-14:** `_stateChecks` клиента проверяют `ToolCallView.backgroundOutput` (текст, статус), а не `SessionView.backgroundOutputs`; агентская часть — без изменений. **Выполнено:** агентская часть и протокольная часть клиента (`codelab_agent_acp/test/conformance_test.dart`, `client_conformance.dart`, `client_fixture_user.dart`) — `a57f0050`; проверка представления — `codelab_client_core/test/background/background_fixture_test.dart` (`f48f5a10`), потому что `conformance:client` живёт в `codelab_client_acp` без зависимости от `codelab_client_core`.
- [x] 1.16 `[client]` Красный тест `apps/codelab_cli/test/scenario/agent_connector_skip_test.dart` — сценарий `cli-scenario-driver` «Фоновая фикстура с потоком background»; затем правило пропуска в `lib/src/scenario/agent_connector.dart`. Без изменений. **Выполнено:** `a57f0050` (тест и правило одним коммитом).

### Desktop

- [x] 1.16a `[desktop]` **Новая.** Выполнено: `80e2a905` (`codelab_ui/test/codelab_tool_call_stop_test.dart`, `CodeLabToolCallTile`, `CodeLabTranscriptRow`, превью). Красные виджет-тесты `packages/flutter/codelab_ui/test/` рядом с `codelab_tool_call_terminal_test.dart` STO: `CodeLabToolCallRow` с действием остановки показывает кнопку с подписью, вызывает колбэк, неактивна при `stopping`, без действия кнопки нет; затем реализация в `CodeLabToolCallRow`/`CodeLabToolCallTile` и превью организма. Новый атом не вводится. Ссылка: spec `agent-workbench-ui` «Вывод фоновой задачи агента и остановка в строке вызова», design.md D21.
- [x] 1.17 `[desktop]` **Переписано 2026-12-14.** Выполнено: `80e2a905` (`test/features/workbench/application/background_job_in_tool_call_test.dart`, `ui_mappers.dart`, `active_session_cubit.dart`, ARB, `app_scope.dart`). Красные тесты `apps/codelab_desktop/test/features/workbench/application/` рядом с `terminal_in_tool_call_test.dart` STO — сценарии `agent-workbench-ui` «Живой вывод задачи на машине агента», «Остановка пользователем», «Остановка задачи терминала клиента», «Терминал без метки фоновой задачи», «Задача из журнала»; затем: маппер `ToolCallView.backgroundOutput` → `CodeLabToolCallTerminal` после терминалов STO, `canStopBackground` → действие строки, вызов `ClientWorkspace.stopBackgroundJob` через Cubit, ошибка остановки — существующим каналом ошибок действий; ключ ARB «Stop» в `app_en.arb`/`app_ru.arb` (`l10n-glossary.md`); флаг хоста, включающий объявление `background`, — в composition root app. Своей карточки фоновой задачи нет; цвета SGR не показываются (Q9a).
### Исправления ревью итерации 1

- [x] 1.19 Исправления двойного ревью итерации 1 (design.md, раздел «Исправления ревью итерации 1»). Внесены в рабочее дерево, коммита ещё нет: коммит — только по просьбе пользователя. Тест и исправление у каждой пары:
  - [x] `[agent]` дочитывание `chunks` до закрытия потока, не дольше `killTimeout` по `Clock` (D6): `codelab_agent_core/test/jobs/job_manager_test.dart`, группа «дочитывание chunks (D6)» → `job_manager.dart` (`_drainChunks`, `chunksDone`, `killTimedOut`);
  - [x] `[agent]` срез за O(`maxBytes`) (D15): `job_output_sink_test.dart`, «срез в середине кольца» → `job_output_sink.dart`;
  - [x] `[agent]` догон задачи, запущенной при соединении без согласия (D14; agent-acp-server «Догон задачи, запущенной без согласия»): `codelab_agent_acp/test/background_extension_load_test.dart`, группа «догон после соединения без согласия» → `session_bridge.dart` (`_replayedLabelCalls`), `background_extension.dart` (`catchUp(replayedCalls:)`);
  - [x] `[agent]` `exit` после ответа на `kill` через `Reply.after` (agent-acp-server «Остановка пользователем»; порядок «ответ → `exit`» проверяют существующие тесты 1.5) и отказ `unknownJob` при `jobId` другой сессии того же соединения (новый тест в `background_extension_test.dart`, «Чужая сессия и неизвестная задача») → `agent_server.dart`; в `codelab_embedded/test/background_stream_test.dart` обновлён только doc-комментарий;
  - [x] `[agent]` логи `acp.background.kill_rejected` и `acp.background.catch_up` (`observability.md` §35) → `agent_server.dart`. Тесты записей — 1.20 (`test/background_log_test.dart`);
  - [x] `[client]` `outputBytes` не ставит `truncated` (Q23 (б); acp-client-kit «Дубль, перекрытие и пропуск»), кэш меток по ходам, перепроецирование только затронутых ходов, очистка вытесненных задач без вызова, очередь на время `session/load` по объёму (D17): `codelab_client_core/test/background/background_review_fixes_test.dart` → `background_output_buffer.dart`, `background_outputs.dart`, `transcript_projector.dart`, `client_workspace.dart`;
  - [x] `[client]` константы STO без копий (`maxReleasedTerminalOutputs`, `defaultTerminalOutputInterval`, D17) → `background_outputs.dart`, `client_workspace.dart`, `test/support/terminal_view_rig.dart`;
  - [x] `[desktop]` `stopping` до `exit` и сравнение только живых задач (D21, D17): `apps/codelab_desktop/test/features/workbench/application/background_job_in_tool_call_test.dart` → `active_session_cubit.dart`; кнопка — `CodeLabButton` → `codelab_ui/lib/src/organisms/codelab_tool_call_tile.dart`.
- [x] 1.20 `[agent]` Тест журнала `codelab_agent_acp` (логгер теста рядом с `background_extension_test.dart`): `acp.background.kill_rejected` с `reason` `not_negotiated` (без `session_id` и `job_id`), `session_not_found`, `unknown_job`; отказа по форме параметров нет; `acp.background.catch_up` с `jobs` после `session/load` и его отсутствие при `jobs = 0`; ни в одной записи нет текста вывода (`observability.md` §35). Если тест сразу зелёный — он тест-страж, код не меняется.
- [ ] 1.18 **Открыта:** итерация 1 прогнана `check-runner` — зелёная, кроме предсуществующего `host_paths_session_test` на macOS; после исправлений ревью (1.19) — перепрогон. Прогон `protocol-conformance`, `conformance:agent`, `conformance:client`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `l10n:check`, `web-compile` — зелёный.

## 2. Итерация 2 — модель A: расширение потока терминала (может быть отложена, Q12, Q20)

Вся итерация открыта: по порядку (Q12, Q16) она идёт отдельным PR после итерации 1; 2.10c и 2.15 ещё и ждут SEEO (П5), приоритет — Q20.

### Клиент

- [ ] 2.1 `[client]` Красные тесты `codelab_client_acp`: `CodelabExtensions.parse` и `codelabClientExtensionsMeta` — сценарии `acp-protocol-client` «Объявление клиента с терминалом», «Клиент без терминала», «Ответ агента не той версии».
- [ ] 2.2 `[client]` Реализация 2.1: ключ `terminalEvents` в `codelab_extensions.dart`, только когда соединение объявляет `terminal` (после SEEO — по раннеру соединения).
- [ ] 2.2a `[client]` `[protocol]` **Новая.** Красные тесты порта: `codelab_client_io` (`test/platform/terminal_process_runner_output_since_test.dart`, настоящий процесс) и `codelab_acp_testing` (`fake_terminal_process_runner_test.dart`) — сценарии `acp-terminal-client` «Чтение подряд», «Вытеснение буфером outputByteLimit», «Граница символа»; затем `TerminalProcessHandle.outputSince` в порте (`domain/terminal_access.dart`), в `IoTerminalProcessRunner` на хранении кусками STO (O(`maxBytes`), абсолютная позиция начала буфера), в `FakeTerminalProcessHandle` и фейках тестов `codelab_client_acp`. Прогон тестов — после обновления всех реализаций порта (как раздел 9 STO).
- [ ] 2.3 `[client]` Красные тесты `codelab_client_acp` на фейковом терминале (`terminal_output_harness.dart` STO) — сценарии `acp-terminal-client` «Терминал с потоком», «Многобайтный символ на границе чанков», «Отставание больше буфера», «Терминал без запроса потока», «Поток не согласован», «Release до выхода»; объединение 50 мс и 64 КиБ — с часами теста; поздний сигнал прежнего поколения не отправляется. **Переписано 2026-12-14:** источник — `changes` и `outputSince`, а не поток байт.
- [ ] 2.4 `[client]` Реализация 2.3: отправитель `_codelab/terminal/*` в `AcpClientApplication` — подписка на `changes` handle своего поколения, курсор `sent`, чтение `outputSince`, объединение, порядок «ответ → `output` → `exit`», отмена при release, разрыве, смене поколения и `dispose`. Doc-комментарии по-русски.
- [ ] 2.5 `[client]` Красный интеграционный тест `codelab_client_io` (настоящий процесс, `IoTerminalProcessRunner` через `AcpClientApplication`): поток уведомлений без повторов, `exit` после дочитывания, `outputBytes` равен объёму вывода.
- [ ] 2.6 `[client]` Реализация 2.5: исправления по результату 2.5 (ожидается, что код 2.2a и 2.4 его закрывает; тогда задача — тест-страж).

### Агент

- [ ] 2.7 `[agent]` Красные тесты `codelab_agent_core` (`test/jobs/job_manager_stream_terminal_test.dart`): терминальный процесс с `outputSource: stream` идёт путём локальной задачи — без таймера и внеочередного опроса; выход до `job_kill` даёт `exited`; остановка — `kill`, ожидание `exited` в `killTimeout`, один `release`, финального `snapshot()` нет; `lost` при разрыве (D6).
- [ ] 2.8 `[agent]` Реализация 2.7: `BackgroundOutputSource` в `env/background_shell.dart` (у `LocalExecutionEnv` и тестовых фейков — `stream`), выбор пути в `JobManager`, экспорт константы текста заметки о потере.
- [ ] 2.9 `[agent]` Красные тесты `codelab_agent_acp` (`server_harness`, `ClientChannel`) — сценарии `agent-acp-server` «Согласование», «Фоновая задача с потоком», «Дубль и перекрытие», «Пропуск смещения», «Поздние и чужие уведомления», «Уведомление раньше продолжения ответа», «Остановка с потоком», «Разрыв соединения», «pid клиента не используется», «Клиент без расширения».
- [ ] 2.10 `[agent]` Реализация 2.9: согласование ключа в `initialize`; `_meta.codelab.terminalEvents.stream` в `terminal/create` фона; реестр потоков в `ClientRequests` (очистка при `disconnected`); `_codelab/terminal/*` в `_onNotification`; `_AcpTerminalProcess` с `outputSource`, проверкой `offset` и логами `acp.terminal.*`.
- [ ] 2.10a `[agent]` Характеризационный тест `codelab_agent_acp` рядом с `test/background_jobs_test.dart` — сценарий `agent-acp-server` «Удалённый агент с локальным исполнением по WebSocket» (D12). **Переписано 2026-12-14:** сервер с `localEnv` **без `shellThroughClient`** и `detachGrace` = 0. До 2.10 тест ожидаемо зелёный; после 2.10 он ловит утечку фона `serve --local-exec` на машину клиента.
- [ ] 2.10b `[agent]` Реализация 2.10a: код не меняется, если тест зелёный после 2.10. Если красный — исправление в ветке `localEnv` `_Connection._wire` (`agent_server.dart`) без изменения требований; иначе остановиться и вернуть вопрос архитектору.
- [ ] 2.10c `[agent]` **Новая, после SEEO (П5).** Красный тест `codelab_agent_acp` (`shell_through_client_test.dart` SEEO) — сценарий `agent-acp-server` «Shell через клиента с потоком»: `localEnv` + `shellThroughClient`, клиент с `terminal` и `terminalEvents`; `terminal/create` с `stream`, `outputSource: stream`, ни одного `terminal/output`. Реализация: ожидается, что `ClientShellOverlayEnv` SEEO передаёт `spawn` в `AcpClientBackgroundEnv` с потоком без правок; если нет — правка в обёртке SEEO.

### Фикстуры

- [ ] 2.11 `[protocol]` Красные фикстуры: `acp/tool-exec-background-terminal-stream` (D8) и ключ `terminalEvents` в `acp/initialize-codelab-extensions` (роль `client`).
- [ ] 2.12 `[agent]` Реализация 2.11 для `conformance:agent` (`codelab_agent_acp/test/conformance_test.dart`).
- [ ] 2.13 `[client]` Реализация 2.11 для `conformance:client`: фейковый терминал с `outputSince`, `_stateChecks` новой фикстуры.
- [ ] 2.14 Прогон `protocol-conformance`, `conformance:agent`, `conformance:client`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile` — зелёный; `acp/tool-exec-background-terminal` (запасной путь) не изменилась.
- [ ] 2.15 `[agent]` (после SEEO) Повторить замер SEEO 5.5 с согласованным `terminalEvents` и записать числа в design.md SEEO рядом с Q8 SEEO (`codelab-architect`).

## 3. Документация и закрытие

- [x] 3.1 `[agent]` `[client]` `[desktop]` (`docs-writer`) **Итерация 1 — выполнено** (`11ecbdc2`, плюс `doc/07-transcript.md` в `f48f5a10` и `codelab_ui/doc/03-key-widgets.md` в `80e2a905`). **Документация итерации 2 (`terminalEvents`, `outputSince`, поток терминала, модель A) не написана** — она входит в PR итерации 2. Документация пакетов по `.claude/skills/codelab-docs/SKILL.md`, в PR итерации, которая меняет описанное:
  - `codelab_agent_acp` (`terminalEvents`, `background`);
  - `codelab_agent_core` (`AgentSession.backgroundJobs`, остановка пользователем);
  - `codelab_client_acp` (`outputSince`, поток терминала), `codelab_client_core` (`ToolCallView.backgroundOutput`, `canStopBackground`, `stopBackgroundJob`; рядом с разделом STO в `doc/07-transcript.md`), `codelab_client_io` (`outputSince`);
  - `codelab_ui` (`doc/03-key-widgets.md`: действие остановки строки вызова);
  - `codelab_embedded` (README, `doc/`: вывод и остановка фоновых задач в обоих режимах исполнения SEEO);
  - `apps/codelab_desktop/doc/user/03-conversation.md` (рядом с разделом STO: кнопка «Stop», вывод задачи на машине агента);
  - `docs/user/` — где описаны фоновые команды (вывод в app, остановка; вывод не маскируется — как в обычном терминале);
  - режимы фона и удалённый агент (D12): `apps/codelab_agent/doc/operations.md` («Фоновые команды»), `apps/codelab_agent/doc/troubleshooting.md` (`lost`, `acp.background.kill`), `apps/codelab_agent/doc/user/00-overview.md`, `packages/dart/codelab_agent_acp/README.md`, `doc/02-session-bridge.md`, `doc/03-projection-and-client-requests.md`, `packages/dart/codelab_agent_core/doc/algorithms/execution-sides.md`, `docs/user/configuration.md` (раздел `jobs`).

  Строки про сам `--local-exec` пишет change `add-agent-remote-exec` (его задачи 9.1–9.2), про встроенного агента через терминал клиента — SEEO (его задача 5.2); этот change дополняет их моделями A и B. Кто вливается вторым, сверяет описания.
- [ ] 3.2 `[agent]` Сверка шапки статуса `agent-core/17-9-background-commands.md` с кодом после каждой итерации (ядро `AGENTS.md` §3 (е)).
- [ ] 3.3 **Открыта:** итерация 1 прогнана `check-runner` — зелёная, кроме предсуществующего `host_paths_session_test` на macOS; после исправлений ревью (1.19) — перепрогон. Проверки затронутого (`AGENTS.md` §21):
  - `format`, `analyze` и тесты изменённых пакетов и их потребителей (изменён публичный API `codelab_agent_core`, `codelab_agent_acp`, `codelab_client_acp`, `codelab_client_core`, `codelab_ui`);
  - `guard`, `protocol-conformance`, `conformance:agent`, `conformance:client`, `conformance:embedded`, `test:e2e:cli:embedded`, `test:e2e:cli:dart-agent`, `web-compile`, `l10n:check` (задача 1.17).
- [x] 3.4a `[agent]` Перед архивацией: `add-background-jobs` уже архивирован (П1), требования `agent-sessions` «Записи job фоновых команд» и `cli-scenario-driver` «Команда test-scenario» есть в `openspec/specs/`. Текст MODIFIED этой дельты сверен с ними.
- [ ] 3.4b **Открыта до архивации:** STO на момент 2026-12-14 влит в `develop`, но не архивирован. Перед архивацией: STO архивирован раньше этого change (дельты `acp-client-kit`, `acp-terminal-client`, `agent-workbench-ui` ссылаются на его требования «Вывод терминала в элементе вызова», «Очистка текста терминала», «Сигнал изменений terminal-процесса», «Ограниченное чтение хвоста вывода terminal-процесса», «Вывод терминала в строке вызова»); если SEEO архивирован раньше — сверить ссылки `embedded-agent` и `agent-acp-server` на «Локальное исполнение и containment» и «Shell через клиента при локальных файлах».
- [ ] 3.4 **Открыта до архивации** (проверяется после каждой правки, последняя — 2026-12-14). `openspec validate stream-background-job-output --strict` зелёный после любых правок спецификаций. Архивирование — только после STO и только по явной просьбе пользователя.
