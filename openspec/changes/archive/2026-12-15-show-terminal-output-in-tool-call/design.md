# Design — show-terminal-output-in-tool-call

## Контекст

Проверено по коду ветки `feature/add-background-jobs-terminal` (15d2327e, итерация 3 `add-background-jobs` поверх `develop` b54de09e); этот change строится поверх неё (раздел «Зависимость от итерации 3»):

- **Модель блока.** `ToolCallContent.terminal({terminalId, meta})` = `ToolCallTerminal` (`packages/dart/codelab_acp_protocol/lib/src/acp/tool_call.dart`). Других полей у блока в ACP нет (`17-Schema.md`, `Terminal`).
- **Состояние вызова.** `SessionStateMachine` хранит `ToolCallRecord.content` и заменяет его, если кадр несёт `content` (`codelab_client_acp/lib/src/domain/state_machines.dart`: `content: update.content ?? current?.content ?? const []`) — это ACP «Replace the content collection».
- **Проекция.** `_callView` (`codelab_client_core/lib/src/transcript/transcript_projector.dart`) берёт из `content` только `ToolCallContentBlock(TextContent)` → `ToolCallView.textOutput`; блок терминала виден только в инспекторе (`inspector_projection.dart`, `InspectorDetail` с `terminalId`). Проектор инкрементален: ход, объект которого не изменился, не перепроецируется; инвариант «инкрементально = с нуля» проверяется на корпусе фикстур (acp-client-kit «Инкрементальная проекция транскрипта»).
- **Процессы.** `AcpClientApplication._terminals: Map<SessionId, Map<TerminalId, TerminalProcessHandle>>`. `terminal/create` регистрирует handle до ответа агенту; `terminal/release` ждёт `kill()` и удаляет запись, только если в ней тот же handle (защита от Reconnect с тем же id); `_killAllTerminalProcesses` очищает реестр при разрыве, новом соединении и `dispose`. `TerminalId` = `term-<id запроса terminal/create>`: id запросов агента нумеруются заново в каждом соединении, поэтому id терминалов разных соединений совпадают.
- **Порт.** `TerminalProcessHandle` даёт `output` (весь накопленный вывод, обрезанный адаптером по `outputByteLimit`), `truncated`, `state`, `waitForExit()`, `kill()` — сигнала об изменении вывода нет. `IoTerminalProcessHandle.output` каждый раз декодирует весь буфер (`utf8.decode`). Без `outputByteLimit` буфер адаптера не ограничен. Реализации порта: `codelab_client_io` (`_IoTerminalProcessHandle`), `codelab_acp_testing` (`FakeTerminalProcessHandle`; конформанс-раннер `fixtures/client_conformance.dart` создаёт тот же `FakeTerminalProcessHandle`, своего класса у него нет; `kill()` фейка переводит процесс в `exited(signal: SIGTERM)`), фейки тестов `codelab_client_acp` (`dispose_shutdown_test.dart`, `terminal_stale_response_test.dart`). Итерация 3 порт и реестр терминалов клиента не меняла.
- **Кто шлёт блок.** Dart-агент встраивает терминал через `onTerminal` (`codelab_agent_core/lib/src/tools/executor.dart` → `ToolCallProgress` → `codelab_agent_acp`, `session_bridge.dart`) только в env клиента ACP (`AcpClientExecutionEnv`): `codelab-agent serve` без `--local-exec`. Встроенный агент (`codelab_embedded`, профили `embedded-*`) исполняет команды сам и `terminal/*` клиенту не шлёт (`codelab_embedded/lib/src/assemble.dart`). Обычный `exec` Dart-агента завершает вызов кадром с одним текстом (фикстура `acp/tool-exec-terminal-env-array`), т.е. по ACP блок терминала уходит из `content` при завершении. Фоновый `exec` итерации 3 `add-background-jobs` повторяет блок первым в финальном кадре (D15.5; вызов помечается фоновым по `JobStarted`), а агент опрашивает вывод `terminal/output` раз в `jobs.poll_interval` и перед `job_output`/`job_kill` (D15.3), останавливает задачу `terminal/kill` → `terminal/output` → `terminal/release`.
- **Фикстура итерации 3** `acp/tool-exec-background-terminal` (`codelab_acp_testing/fixtures/acp/`): `call_1` запускает `sh -c 'sleep 600'` (сценарий терминала — вывод `ready\n`, без выхода), встраивает терминал кадром `in_progress`, завершается `completed` с `content` `[terminal, text]`; затем `job_output` (опрос `terminal/output`) и `job_kill` (`terminal/kill` → `terminal/output` → `terminal/release`) в том же ходе; финальный кадр вызова `job_kill` — только текст. Проверка состояния клиента в `client_fixture_conformance_test.dart` — `call_1` `completed`, один запущенный терминал. Драйвер `codelab test-scenario` фикстуру для `codelab-agent` и `embedded` пропускает (D15.6), поэтому `conformance:embedded` её не играет.
- **Публикация.** `AcpClientApplication._storeSession` публикует `AcpSession` в `sessionChanges`; `ClientWorkspace` строит `SessionView` (новый `revision` на каждое изменение) и транскрипт. Прецедент данных, не выводимых из ходов: `SessionView.usage` (отдельный поток `usageNotifications`). Прецедент склейки по времени: `ProtocolPaneCubit.publishInterval` = 100 мс (`streaming.md` §15).
- **CLI.** REPL (`apps/codelab_cli/lib/src/render/terminal_renderer.dart`, `tool_row.dart`) и TUI (`tui/core/transcript_lines.dart`) печатают вызов одной строкой и `textOutput` не печатают.
- **Desktop.** Маппер `apps/codelab_desktop/lib/features/workbench/application/ui_mappers.dart` переносит `textOutput` в `CodeLabToolCallRow.output`; строка раскрывается, если есть `secondary`, `output`, одобрение или потомки (`codelab_ui`, `codelab_transcript_row.dart`, `CodeLabToolCallTile`). У вызова `agent` есть прецедент «хвоста работающего» под свёрнутой строкой (три последних вызова, change `add-subagents-and-tasks`, D25).

ACP (`10-Terminal.md`, «Embedding in Tool Calls», «Releasing Terminals»; `08-Tool Calls.md`, «Terminals»): клиент показывает живой вывод встроенного терминала и SHOULD показывать его после `terminal/release`. Чем показывать, сколько хранить и что показывать для неизвестного `terminalId`, ACP не определяет — это решения клиента, без новых методов и полей.

## Решения

### D1. Снимок вывода — состояние ядра клиента (`codelab_client_acp`), в `AcpSession`

Ядро клиента ведёт для каждого терминала, созданного `terminal/create`, снимок для отображения — `TerminalOutput` (домен `codelab_client_acp`, freezed): `terminalId`, хвост текста `text`, `truncated`, `state` (`TerminalProcessState`: `running` | `exited(exitCode, signal)` — тот же автомат, что у реестра, без новых флагов, `AGENTS.md` §8), `released`, `shownIn: Map<ToolCallId, PromptTurnId>` (вызов → ход живого кадра, привязавшего снимок, D4). Снимки сессии — поле `AcpSession.terminals: Map<TerminalId, TerminalOutput>`; публикуются тем же `_storeSession`.

Снимки хранятся отдельно от реестра процессов `_terminals`: реестр — протокольное состояние (`terminal/*` после release отвечает "unknown terminal", требование «Жизненный цикл terminal-процесса» не меняется), снимок — отображение, которое переживает release.

Почему здесь: процесс и его вывод уже принадлежат ядру клиента; только оно видит одновременно реестр терминалов, живые кадры `session/update` и поколение соединения, а значит, только оно может привязать снимок к вызову (D4) и отбросить поздние события (D5). Виджет ничего не хранит и ACP не разбирает (`AGENTS.md` §7, §8; `state-management.md` §2 «Один владелец», §19 «Источник истины»; `acp-boundary.md` §5, §14).

Альтернативы. (а) Отдельный поток `terminalOutputs`, как `usageNotifications`, и свёртка в `ClientWorkspace` в `SessionView.terminals`. Отвергнуто: привязка к вызову (D4) требует знать, какой кадр живой, а какой — реплей, и какой процесс сейчас под этим id; это знает только ядро клиента. Пришлось бы протаскивать в поток те же сведения, а проектору — соединять два источника с разными ревизиями. (б) Опрашивать `handle.output` из `ClientWorkspace`. Отвергнуто: kit не видит процессов (порт `AgentBackend`), а опрос протащил бы handle через границу пакета. (в) Хранить вывод в `ToolCallRecord`. Отвергнуто: терминал не принадлежит вызову — его может встроить несколько вызовов, а замена `content` не должна стирать вывод другого вызова.

### D2. Как снимок попадает в `ToolCallView`

`ToolCallView.terminals: List<TerminalOutputView>` строит проектор по текущему `content` вызова и `AcpSession.terminals`:

```dart
sealed class TerminalOutputView {
  // Снимок есть и привязан к этому вызову в ходе этой строки (D4).
  const factory TerminalOutputView.available({
    required String terminalId,
    required String text,          // очищенный (D8)
    required bool truncated,
    required TerminalStatusView status, // running | exited(exitCode, signal)
  });
  // Снимка нет, вытеснен или не привязан к этому вызову в этом ходе.
  const factory TerminalOutputView.unavailable({required String terminalId});
}
```

Условие `available`: `shownIn[toolCallId] == id хода`, в котором проектор строит строку вызова; снимок, привязанный тем же `toolCallId` в другом ходе (повтор id после reconnect и реплея, D4), даёт `unavailable`.

Порядок — порядок блоков `content`; повтор одного `terminalId` в `content` даёт один элемент. Список строится только по текущему `content`: замена `content` без блока убирает терминал из строки (ACP, `17-Schema.md` `ToolCallUpdate`). `released` в представление не выносится: для показа важен только статус процесса, а освобождение не меняет того, что видно.

Инкрементальность: проектор помнит отображение `TerminalId → TerminalOutput` прошлого снимка и, кроме изменившихся ходов, перепроецирует ходы, в чьих вызовах есть блоки терминалов, снимки которых изменились (сравнение по идентичности объекта снимка). Инвариант «инкрементально = с нуля» сохраняется, свойство проверяется и на последовательностях, где меняются только терминалы.

Почему не `ToolCallView.terminalIds` и поиск в `SessionView` виджетом: тогда join двух представлений делали бы два клиента (app и CLI) отдельно, а состояние «вывод недоступен» решал бы виджет (`codelab_ui` AGENTS.md §2: «нет логики»).

### D3. Порт: сигнал изменений `changes` и ограниченное чтение `outputTail`

Порт `TerminalProcessHandle` получает два члена:

```dart
/// Сигнал «вывод дописан или процесс вышел» без данных; закрывается после
/// выхода и дочитывания вывода.
Stream<void> get changes;

/// Декодированный хвост буфера: не больше [maxBytes] последних байт UTF-8,
/// начало выровнено по границе символа; `cut` — начало буфера не вошло.
({String text, bool cut}) outputTail(int maxBytes);
```

**`changes`.** Сигнал без данных: снимок берётся из `outputTail`/`truncated`/`state` того же handle, так что адаптер не дублирует логику обрезки, а у ядра клиента один источник правды. Поток broadcast; поздний подписчик закрытого потока получает `done`.

**`outputTail(maxBytes)`.** Контракт:
- берутся не больше `maxBytes` последних байт текущего буфера адаптера (уже обрезанного по `outputByteLimit`); если начало попало на байт продолжения UTF-8 (`10xxxxxx`), оно сдвигается вперёд до границы символа — то же правило, что у обрезки по `outputByteLimit` (`_trimOutput` адаптера), поэтому в результате может быть чуть меньше `maxBytes` байт; декодирование — `utf8.decode(allowMalformed: true)`, как у `output`;
- `cut` = `true`, если начало текущего буфера в результат не вошло; буфер не длиннее `maxBytes` даёт `(text: output, cut: false)`;
- `cut` не заменяет `truncated`: `truncated` — «адаптер отбросил начало по `outputByteLimit`» (ACP `terminal/output`), `cut` — «это чтение не взяло начало буфера». Ядро клиента комбинирует их само (D6), семантика `truncated` для `terminal/output` не меняется;
- `maxBytes < 1` — `ArgumentError` (ошибка вызывающего, не состояние процесса); чтение не меняет буфер и кеш `output`;
- стоимость — O(`maxBytes`), независимо от размера буфера: адаптер ДОЛЖЕН хранить вывод так, чтобы хвост читался без копирования и декодирования всего буфера (например, список кусков с общим размером; хвост собирается с конца). Это же хранение СЛЕДУЕТ использовать в обрезке по `outputByteLimit`, чтобы она не копировала весь буфер на каждый кусок (сейчас `_trimOutput` делает `toBytes()` и `sublist` на каждый кусок сверх предела — O(`outputByteLimit`) на кусок).

Возврат — запись `({String text, bool cut})`, та же форма, что у `terminalOutputTail` (`domain/terminal_output.dart`): нового типа ради двух полей не вводится (§13).

`output` остаётся и по-прежнему возвращает весь буфер: он нужен `terminal/output` (ACP требует отдать накопленный вывод целиком в пределах `outputByteLimit`). Кеш декодированной строки `_IoTerminalProcessHandle._decodedOutput` остаётся для повторных `terminal/output` без нового вывода.

Почему метод в порте, а не только кеш (пересмотр Q4, ревью безопасности, MEDIUM): ACP разрешает `terminal/create` без `outputByteLimit` (`10-Terminal.md`), и тогда буфер адаптера не ограничен. При непрерывном выводе каждое окно склейки D5 читало `output` — копию и `utf8.decode` всего буфера, O(N) в изоляте UI на каждые 100 мс; кеш снимает только повторные чтения без нового вывода, а при непрерывном выводе каждое окно приходит с новым выводом. С `outputTail` стоимость окна — O(`terminalOutputReadLimit`) = O(256 KiB) на грязный терминал, сколько бы ни накопилось.

Альтернативы. (а) Опрос `handle.output` по таймеру без изменения порта. Отвергнуто: декодирование всего буфера каждые 100 мс у каждого терминала даже без нового вывода и задержка выхода до тика. (б) Поток порций текста `Stream<String>`. Отвергнуто: ядру пришлось бы повторять обрезку адаптера по `outputByteLimit` и границам символов и держать собственный кольцевой буфер — второй источник правды о выводе. (в) Только кеш `_decodedOutput` без нового метода (прежнее решение Q4). Отвергнуто ревью: не ограничивает стоимость окна при непрерывном выводе без `outputByteLimit`. (г) Хвост в символах (`outputTail(maxChars)`). Отвергнуто: буфер адаптера байтовый, и предел в символах потребовал бы декодировать с конца с неизвестной длиной; предел в байтах переводится в символы ядром (D6). (д) Отдельный тип результата `TerminalOutputTail`. Отвергнуто: два поля, одно употребление, совпадает с формой `terminalOutputTail`.

### D4. Привязка снимка к вызову — только по живому кадру

Снимок создаётся при регистрации процесса в `terminal/create` (до ответа агенту; `running`, пустой текст). Когда ядро клиента применяет **живой** кадр `tool_call`/`tool_call_update` (не буфер реплея `_sessionReplays`) и в его `content` есть блок `terminal`, ядро записывает в `shownIn` снимка с этим `terminalId` в этой сессии пару `toolCallId → id активного хода` (кадр без активного хода состояние сессии не меняет и не привязывает). Повторный кадр того же вызова в том же ходе привязку не меняет; кадр с тем же `toolCallId` в другом ходе её перезаписывает. Нет снимка — снимок не создаётся, лог `terminal.output.unbound` (D12).

Порядок надёжен: ядро клиента обрабатывает входящие сообщения по порядку, процесс регистрируется до ответа на `terminal/create`, а агент встраивает `terminalId` только после ответа.

Почему привязка, а не поиск по `terminalId`: `terminalId` клиента не уникален во времени (`term-<id запроса>`, id нумеруются заново в каждом соединении и процессе). Реплей `session/load` стороннего агента может нести блоки с id прошлых соединений, и без привязки строка из истории показала бы вывод нового процесса с тем же id — чужие данные в чужой строке. С привязкой строка показывает только тот снимок, который был под этим id, когда её кадр пришёл.

Почему пара «вызов + ход», а не один `toolCallId`: на уникальность `toolCallId` во времени опереться нельзя. Dart-агент нумерует вызовы `call_$index` заново в каждом процессе агента, поэтому после reconnect и `session/load` реплей хода 1 несёт `call_0` с блоком `term-3` из прошлого соединения, а новый ход нового соединения — снова `call_0` с новым процессом `term-3`. Привязка по одному `toolCallId` показала бы вывод нового процесса в строке реплея: снятие `shownIn` при `session/load` (D6) от этого не защищает, потому что новый живой кадр привязывает тот же `call_0` заново. Id хода (`PromptTurnId`, счётчик `turn-N` ядра клиента) уникален в экземпляре приложения: реплей и новый ход — разные ходы, и проектор показывает снимок только в строке хода, чей живой кадр его привязал. Строка вызова живёт в ходе, где вызов появился, поэтому завершение хода привязку не снимает (D10).

Альтернативы. (а) Опереться на уникальность `toolCallId` в сессии. Отвергнуто: см. выше, после reconnect агент повторяет id. (б) Сделать `terminalId` уникальным (счётчик или случайная часть). Отвергнуто как единственная мера: не защищает от реплея после перезапуска приложения (счётчик начинается заново) и меняет формат id, на который опираются тесты. Привязка закрывает все случаи одной мерой.

### D5. Живое обновление, склейка и поздние события

Ядро клиента подписывается на `handle.changes` при регистрации процесса. Обновление снимка (по сигналу, в конце окна, при выходе и release) читает `handle.outputTail(terminalOutputReadLimit)`, `truncated` и `state` — не `output` (D3, D6), так что стоимость одного обновления ограничена O(256 KiB) на терминал, сколько бы ни накопил процесс. Владелец подписки — ядро клиента; подписка живёт до закрытия потока (процесс вышел, вывод дочитан), удаления снимка (D6) или `dispose` (`concurrency.md` §6 «Владение подпиской»; `AGENTS.md` §9).

Склейка (`streaming.md` §14–§15): изменения вывода отмечают снимок «грязным»; первое изменение сессии после паузы публикуется сразу, следующие в пределах окна `terminalOutputInterval` (по умолчанию 100 мс, параметр конструктора `AcpClientApplication` — как `ProtocolPaneCubit.publishInterval`) — одной публикацией в конце окна со свежими снимками всех грязных терминалов сессии. Создание снимка, выход процесса и release публикуются сразу (редкие события, статус важен). Авторитетные события не теряются: в публикацию всегда попадает последнее состояние handle.

Почему склейка в ядре клиента, а не во Flutter: каждая публикация `AcpSession` проходит `ClientWorkspace` (проекция, `SessionView`, подписчики CLI); при выводе в тысячи строк в секунду без склейки ядро и CLI делали бы работу на каждую порцию. 100 мс — существующий прецедент и не заметная глазу задержка.

Поздние события (`streaming.md` §6–§7; `concurrency.md` §10, §12; `session-lifecycle.md` §15–§16):
- обработчик сигнала держит ссылку на свой снимок и обновляет `AcpSession.terminals[id]` только если там тот же объект-владелец и то же поколение соединения; иначе событие отбрасывается без записи;
- таймер окна отменяется при новом `connect`/`reconnect` и в `dispose`; после `dispose` публикаций нет;
- release: после `await handle.kill()` снимок получает `released: true` и публикуется; если процесс ещё не вышел (послан `SIGKILL`, `kill()` не ждёт выхода), подписка остаётся до закрытия `changes`, и статус выхода приходит следующей публикацией (гонка «release ↔ выход» решается явно: снимок не застревает в `running`).

Тесты — детерминированные: `Completer`, управляемый `FakeTerminalProcessHandle`, `terminalOutputInterval: Duration.zero` или короткое окно и явная прокачка очереди событий (`testing.md` §20; `fake_async` в репозитории не используется).

### D6. Пределы и очистка

Пределы (`streaming.md` §12–§13: у буфера есть владелец, время жизни, политика размера и правило очистки):
- **хвост**: не больше 65 536 символов UTF-16 на снимок (`terminalOutputTailLimit`); при обрезке первая неполная строка отбрасывается (заодно не остаётся обрывка escape-последовательности для D8). Ядро клиента читает `handle.outputTail(terminalOutputReadLimit)`, где `terminalOutputReadLimit` = 4 × `terminalOutputTailLimit` = 262 144 байт (константа рядом с `terminalOutputTailLimit`), затем режет результат `terminalOutputTail` до 65 536 символов; `truncated` = `handle.truncated || outputTail.cut || обрезан хвост`;
- **почему 4×, а не 3×**: символ UTF-16 занимает в UTF-8 не больше 3 байт, поэтому 3 × 65 536 байт гарантированно вмещают последние 65 536 символов — но только «не меньше». Если буфер — сплошь трёхбайтовые символы (CJK), 3 × 65 536 байт декодируются ровно в 65 536 символов или чуть меньше, `terminalOutputTail` ничего не режет, и снимок начинается посреди строки, хотя начало буфера отброшено (`cut`). С 4× любой отрезанный по байтам хвост длиннее 65 536 символов (не меньше ≈ 87 381 при трёхбайтовых и ≈ 131 071 при четырёхбайтовых символах), поэтому `terminalOutputTail` всегда режет его сам и выравнивает по строке; для корректного UTF-8 текст снимка совпадает с `terminalOutputTail(output)` по полному буферу. Цена — 256 KiB на чтение вместо 192 KiB;
- **освобождённые снимки**: не больше 32 на сессию; при превышении удаляется самый ранний освобождённый; строки его вызовов показывают «Output unavailable». Неосвобождённые снимки ограничены числом живых процессов реестра. Оценка сверху: 32 × 64 Ki символов ≈ 4 MiB на сессию.

Очистка:
- `session/load` сессии: освобождённые снимки удаляются, у остальных снимается `shownIn` (транскрипт заменён реплеем, а реплей не привязывается, D4); живой процесс сохраняет снимок и может быть привязан следующим живым кадром;
- новый `connect`/`reconnect` (смена поколения): все снимки прежнего соединения удаляются, подписки отменяются. Процессы и так завершены (`_killAllTerminalProcesses`), а `terminalId` нового соединения совпадут со старыми;
- обрыв соединения без нового подключения: снимки остаются, подписки доживают до выхода убитых процессов — строка показывает итог «Terminated by SIGTERM», лента у сессии с баннером соединения не теряет вывод;
- удаление сессии (`_codelab/session/delete`) и `dispose`: снимки сессии (всех сессий) удаляются, подписки и таймеры отменяются.

Снимки не попадают в снимок восстановления рабочего пространства и на диск (`codelab_client_core` AGENTS.md §4).

### D7. Представление в `codelab_client_core`

`TerminalOutputView` и `TerminalStatusView` — freezed-модели в `lib/src/transcript/transcript_item.dart`, экспорт через барель. `TerminalStatusView`: `running` | `exited({int? exitCode, String? signal})` — без «освобождён» и «убит клиентом»: статус выхода сообщает ОС (acp-terminal-client «Принудительное завершение terminal-процесса», D14 change `add-client-process-shutdown-on-exit`).

`ClientWorkspace`: публикация, в которой изменились только `AcpSession.terminals`, даёт новый `SessionView` (`revision + 1`), но не трогает `status`, `isUnread` и запись снимка восстановления. Проверяется тестом: правило «непрочитанная» выводится из перехода хода и одобрений, а не из любого изменения сессии.

### D8. Очистка текста — чистая функция kit, не эмулятор

`terminalDisplayText(String raw)` в `codelab_client_core/lib/src/transcript/terminal_text.dart` — чистая функция, правила — в spec acp-client-kit «Очистка текста терминала»: удаление CSI/OSC/ESC-последовательностей, `\r\n` → `\n`, одиночный `\r` — возврат курсора в начало строки с посимвольной перезаписью и сохранением остатка строки, как в терминале (индикаторы прогресса `npm`, `cargo`, `curl` пишут `\r` в конце порции: `abc\r` остаётся `abc`, а не пустой строкой), `\b` — курсор на символ назад в пределах строки без перехода через `\n`, удаление C0 кроме `\t`/`\n`, DEL, C1 и символов bidi. Цвета не сохраняются.

Почему здесь: и app, и CLI получают один и тот же безопасный текст; виджет не разбирает сырой вывод (`codelab_ui` AGENTS.md §2). Удаление bidi-символов — по той же причине, что `escapeForDisplay` UI-кита `codelab_ui` (`packages/flutter/codelab_ui/lib/src/rendering/escape_for_display.dart`): вывод команды недоверенный, а U+202E в строке мог бы выдать один текст за другой. Применять `escapeForDisplay` к выводу команд не нужно (и `codelab_client_core` не может: он pure Dart и от `codelab_ui` не зависит): он показывал бы `\uXXXX` вместо обычных символов.

Почему не эмулятор (`xterm2`, как в панели Terminal): строка ленты — не интерактивный терминал; эмулятор в каждой строке — тяжёлый виджет и отдельная модель экрана (§13). Цветной вывод — возможное расширение (Q3).

Функция вызывается проектором при построении `TerminalOutputView.available`, и результат кешируется по идентичности объекта снимка (`Expando<TerminalOutputViewAvailable>` в `transcript_projector.dart`). Почему кеш: проектор перепроецирует вызовы хода на каждый фрагмент `agent_message_chunk`, а очистка обходит хвост до 64 Ki символов; снимок же меняется (новый объект) не чаще публикаций D5. С кешем очистка идёт один раз на объект снимка, т.е. не чаще публикаций D5, а не на каждый фрагмент потокового текста (`streaming.md` §15). `Expando` не удерживает снимок от сборки мусора. Привязка (`shownIn`, D4) в ключ кеша не входит: она проверяется до обращения к кешу, а кешируемое представление от вызова и хода не зависит.

### D9. Desktop: блок терминала в строке вызова

`codelab_ui`: `CodeLabToolCallRow.terminals: List<CodeLabToolCallTerminal>`; `CodeLabToolCallTerminal` — готовые данные: `title` (переведённый заголовок состояния), `note` (пометка обрезки или `null`), `lines` (строки текста), `running`. `isExpandable` учитывает `terminals.isNotEmpty`. `CodeLabToolCallTile` рисует:
- свёрнута, есть работающий терминал — заголовок и три последние строки (как «хвост» работающего `agent`, D25 change `add-subagents-and-tasks`);
- раскрыта — заголовок, пометка и весь текст моноширинно (`CodeLabTextRole.mono`, как `CodeLabMonospaceBlock`) в блоке не выше 16 строк с вертикальной прокруткой, прижатой к концу, пока пользователь не прокрутил вверх (временное состояние просмотра в `State` — допустимая вёрстка, `codelab_ui` AGENTS.md §2);
- свёрнута, процесс вышел — ничего (итог виден по тегу статуса вызова и при раскрытии).

Новый атом не вводится, пока у блока одно употребление (§13; `codelab_ui` AGENTS.md §3).

`apps/codelab_desktop`, `ui_mappers.dart`: `TerminalOutputView` → `CodeLabToolCallTerminal`; тексты «Running», «Exited with code {code}», «Terminated by {signal}», «Output unavailable», «Earlier output omitted» — ARB `app_en.arb`/`app_ru.arb` (`l10n-glossary.md`). Деление текста на строки — в маппере (`split('\n')`, без хвостовой пустой строки). Режимы ленты (`summary`/`normal`/`verbose`) и правило «с ожидающим одобрением строка раскрыта» не меняются: `verbose` раскрывает строку, как и раньше.

Перерисовка: `SessionView` с новым `revision` приходит не чаще раза в 100 мс на сессию (D5); строки ленты сравниваются по ключу, и блок терминала перестраивается только у изменившейся строки — как у потокового текста агента.

### D10. Фоновый `exec`

Отдельной логики нет. Финальный кадр фонового вызова несёт `[terminal, text]` (D15.5 `add-background-jobs`): `ToolCallView.status` = `succeeded`, а `terminals` — снимок, привязанный ещё кадром `in_progress` и продолжающий обновляться, пока процесс жив (D5). Строка ленты та же (проектор обновляет элемент по `toolCallId`, acp-client-kit «Повторная доставка tool_call»), дублей нет. Остановка задачи (`job_kill` → `terminal/kill` → `terminal/output` → `terminal/release`) даёт статус выхода и `released`, вывод остаётся. Ход давно завершён — это не мешает: привязка `(call_1, ход)` записана кадром `in_progress` этого хода, строка вызова остаётся в нём, а снимок продолжает обновляться (D4).

Опросы агента `terminal/output` (зеркало D15.3) снимок не меняют и не публикуют: снимок берётся из `outputTail` handle по `changes`, а ответ на `terminal/output` — по-прежнему из полного `output` handle; два читателя одного handle друг другу не мешают.

Проверка на фикстуре `acp/tool-exec-background-terminal` (tasks.md 3.9): после игры фикстуры у `call_1` — `completed`, `content` `[terminal, text]`, снимок терминала привязан к `call_1`, текст `ready\n`, `released: true`, статус `exited(signal: SIGTERM)` (фейк завершает процесс по `terminal/kill`), а `ToolCallView.terminals` вызова `call_1` — один `available` с этим статусом. Состояние «вызов `Done`, процесс жив» фикстура в конце хода не оставляет (задача остановлена `job_kill`), поэтому оно проверяется тестом ядра клиента и ленты (tasks.md 2.1, 5.5) и вручную (5.7).

### D11. CLI — вне объёма отображения

REPL и TUI не печатают даже `textOutput` вызовов; печать вывода терминала была бы новой функцией CLI с собственными вопросами (чередование с потоковым ответом, перерисовка строк в REPL без TUI, headless). Данные уже в `ToolCallView` — отдельный change может их использовать. В этом change для CLI только страж: изменения, затрагивающие лишь терминалы, не печатают лишних строк (spec codelab-cli «Вывод терминала вызова в CLI»).

Встроенный агент CLI (профиль по умолчанию) блоков терминала не шлёт, так что затронут только CLI с внешним агентом.

### D12. Наблюдаемость

Через существующий журнал ядра клиента (`structured_log`, `observability.md` §3, §7, §8, §12):
- `terminal.output.unbound` (debug) — живой кадр встроил `terminalId`, которого нет среди снимков сессии: `session_id`, `tool_call_id`. Это диагностика стороннего агента или гонки; без `terminalId`, как и `terminal_processes_killed` (D6 change `add-client-process-shutdown-on-exit`);
- `terminal.output.dropped` (debug) — удаление снимков: `session_id` (кроме `connection_changed` и `dispose`), `count`, `reason` (`limit`, `session_load`, `connection_changed`).

Текст вывода, команды и пути в эти записи не попадают ни в debug, ни в release: вывод команды может содержать секреты (переменные окружения, токены в логах сборки) и маскированию по схеме не поддаётся. Существующая запись о старте процесса (`Started terminal process via terminal/create` с командой и `cwd`) не меняется. Публикации склейки не журналируются — их десятки в секунду.

## Затронутые пакеты

| Пакет (ADR-0002) | Слой | Изменение | Исполнитель |
|---|---|---|---|
| `codelab_client_acp` | client/acp | порт `TerminalProcessHandle.changes` и `outputTail`; `TerminalOutput`, `terminalOutputReadLimit`; `AcpSession.terminals`; снимки, привязка, склейка, очистка в `AcpClientApplication`; параметр `terminalOutputInterval` | `[client]` |
| `codelab_client_io` | client/io | `IoTerminalProcessHandle.changes`, `outputTail` (хранение вывода кусками, чтение хвоста за O(`maxBytes`)) | `[client]` |
| `codelab_acp_testing` | acp/testing | `FakeTerminalProcessHandle.changes` и `outputTail` (им пользуется и конформанс-раннер `fixtures/client_conformance.dart`) | `[protocol]` |
| `codelab_client_core` | client/core | `ToolCallView.terminals`, `TerminalOutputView`, `TerminalStatusView`, `terminalDisplayText`, проектор, правило `isUnread`/снимка восстановления | `[client]` |
| `codelab_ui` | flutter UI kit | `CodeLabToolCallTerminal`, `CodeLabToolCallRow.terminals`, отрисовка в `CodeLabToolCallTile` | `[desktop]` |
| `apps/codelab_desktop` | app | маппер, ARB | `[desktop]` |
| `apps/codelab_cli` | app | только тест-страж (D11) | `[client]` |

Не меняются: `codelab_acp_protocol`, `codelab_acp_transports`, все `codelab_agent_*`, `codelab_setup`, `codelab_embedded`, сайт.

**Направление зависимостей** прежнее: `codelab_client_io → codelab_client_acp`, `codelab_client_core → codelab_client_acp`, `apps → codelab_client_core`, `codelab_ui` без внутренних зависимостей (типы кита заполняет маппер app). Новых зависимостей в `pubspec.yaml` нет; allowlist `codelab_client_core` (`pubspec_allowlist_test.dart`) не меняется. `codelab_client_acp` и `codelab_client_core` остаются web-безопасными: используются только `dart:async` (`Timer`, `StreamSubscription`).

**Сторож.** Новое правило в `codelab_architecture_tests/test/support/rules.dart` не нужно: новых пакетов и межпакетных импортов нет, существующие правила (`webUnsafe` для `codelab_client_acp`/`codelab_client_core`, запрет внутренних импортов в `codelab_ui`) покрывают изменение.

**Граф в `README.md`** не меняется: пакетов и рёбер не добавляется.

**Public API.** Новые члены порта `TerminalProcessHandle` (`changes`, затем `outputTail` — раздел 9 tasks.md) — ломающее изменение для внешних реализаций порта; в репозитории их пять: адаптер IO (`_IoTerminalProcessHandle`), `FakeTerminalProcessHandle` и три фейка тестов `codelab_client_acp` (`_ManualKillHandle` в `dispose_shutdown_test.dart`, `_GatedHandle` в `terminal_stale_response_test.dart`, `ManualTerminalHandle` в `test/application/terminal_output_harness.dart`), все обновляются в этом change. `AcpSession` и `ToolCallView` получают поля со значением по умолчанию.

## Зависимость от итерации 3

Ветка `feature/show-terminal-output-in-tool-call` начинается от `feature/add-background-jobs-terminal` (15d2327e). Pull request в `develop` — только после merge итерации 3 `add-background-jobs`; до этого change не вливается. Если итерацию 3 переделают до merge, ветка обновляется от неё и сверяются: формат финального кадра фонового вызова (D15.5), фикстура `acp/tool-exec-background-terminal` и её проверка состояния (tasks.md 3.9). Решения D1–D12 от кода итерации 3 не зависят: клиентские пакеты она не меняла, кроме проверки состояния фикстуры и правила пропуска `test-scenario`.

## Документация

- `docs/architecture/streaming.md` §12 (новый буфер — снимки терминалов, владелец, время жизни), §13 (лимиты: 64 Ki символов, 32 снимка, чтение хвоста 256 KiB, неограниченный буфер адаптера без `outputByteLimit`), §15 (склейка в ядре клиента, 100 мс, стоимость окна O(256 KiB)); `docs/architecture/observability.md` — новые события D12. Правит `codelab-architect` вместе с кодом (документы описывают код, tasks.md 6.1).
- Продуктовая документация — `docs-writer` (tasks.md 6.2).

## Риски

- **Гонки и поздние события (§9, §12).** Release ↔ выход процесса, Reconnect ↔ сигнал старого процесса, `dispose` ↔ таймер окна, повторное использование `terminalId` — закрыты D4–D6 и тестами с принудительным порядком. Остаточный риск: сторонний агент встраивает терминал раньше, чем получил ответ на `terminal/create` (нарушение порядка) — привязки не будет, строка покажет «Output unavailable», лог `terminal.output.unbound`.
- **Память и CPU.** Хвост и предел снимков ограничивают хранение (≈4 MiB на сессию в худшем случае). Стоимость окна склейки — чтение `outputTail` не больше 256 KiB и `terminalOutputTail` на грязный терминал, до 10 раз в секунду на сессию, независимо от размера буфера (D3, D5, D6).
- **Агент без `outputByteLimit`.** ACP разрешает `terminal/create` без лимита, и буфер адаптера тогда не ограничен по памяти — это существующее поведение `acp-terminal-client`, не меняется: полный вывод нужен `terminal/output`. Этот change не делает его хуже: до пересмотра Q4 каждое окно копировало и декодировало весь буфер (O(N) в изоляте UI каждые 100 мс при непрерывном выводе), теперь снимок читает только хвост. O(N) остаётся только у `terminal/output`, который агент вызывает сам и по своей частоте (у Dart-агента — `jobs.poll_interval`, D15.3 `add-background-jobs`); кеш `_decodedOutput` снимает повторные чтения без нового вывода. Ограничение памяти буфера без `outputByteLimit` — отдельный вопрос протокольного поведения, не в этом change.
- **Ломающее изменение порта (повторно).** `TerminalProcessHandle` меняется в этом change второй раз (`outputTail` после `changes`): внешние реализации порта перестанут компилироваться. Все пять реализаций — в репозитории и обновляются в задачах 9.2 и 9.4; после 9.2 `codelab_acp_testing` не компилируется до 9.4, поэтому прогон тестов 9.2 — после 9.4 (tasks.md, раздел 9).
- **Permissions и containment (§10).** Не меняются: change только читает вывод процессов, которые уже запущены по правилам `terminal/create` (без client-side approval, `cwd` в рабочей папке). Новых действий над процессами нет.
- **Безопасность текста.** Вывод недоверенный: ESC-последовательности, bidi-символы и управляющие символы удаляются до виджета (D8); в журнал вывод не пишется (D12).
- **Forward compatibility ACP.** Поля блока `terminal` сверх `terminalId` (будущие версии, `_meta`) игнорируются моделью протокола, как и сейчас; незнакомые виды `content` не затронуты.
- **Web-безопасность.** `codelab_client_acp`/`codelab_client_core` не получают IO-импортов; `web-compile` входит в проверки.
- **Allowlist PKG-2 ядра агента.** Не затронут: агентские пакеты не меняются.
- **Ожидание пользователя.** У обычного `exec` Dart-агента блок исчезает при завершении вызова (финальный кадр — только текст, Q1): живой вывод виден, пока команда работает, затем — текст результата агента. Это поведение ACP, а не дефект клиента; объясняется в пользовательской документации.

## Открытые вопросы — решения

Ответы пользователя на Q1–Q5 (задача 0.1).

- **Q1. Блок терминала в финальном кадре обычного `exec` Dart-агента** (`add-background-jobs`, Q19). По ACP замена `content` убирает терминал из строки, и после завершения обычного `exec` строка показывает только текст результата (код выхода в нём есть). **Решение:** не в этом change. Повтор блока терминала в финальном кадре обычного `exec` — отдельный change агентской стороны (`codelab_agent_acp`, фикстура `acp/tool-exec-terminal-env-array`) после этого. В этом change у обычного `exec` блок терминала виден, пока вызов работает.
- **Q2. Числа по умолчанию.** **Решение:** принять рекомендованные значения — окно склейки 100 мс, хвост 64 Ki символов, 32 освобождённых снимка на сессию, три строки под свёрнутой строкой, 16 строк в раскрытой; все — константы в одном месте.
- **Q3. Цвета ANSI.** **Решение:** цвета вырезаются (D8). Сохранение базовых SGR-цветов (модель спанов в `TerminalOutputView`) — возможное отдельное расширение, не в этом change.
- **Q4. Хвост в порте.** `output` декодирует весь буфер адаптера на каждую публикацию. ~~Решение: метод «дать хвост» в порт не добавляется.~~ **Решение пересмотрено** после ревью безопасности (MEDIUM): при агенте без `outputByteLimit` (ACP это допускает) и непрерывном выводе каждое окно 100 мс копировало и декодировало весь буфер в изоляте UI — O(N) на окно; кеш `_decodedOutput` помогает только при чтениях без нового вывода. **Новое решение:** в порт добавляется `outputTail(int maxBytes)` (D3), ядро клиента строит снимок из `outputTail(terminalOutputReadLimit)` (D5, D6), полный `output` остаётся для `terminal/output`. Задачи — раздел 9 tasks.md.
- **Q5. CLI.** **Решение:** печать вывода терминала в REPL/TUI вне объёма этого change (D11).
