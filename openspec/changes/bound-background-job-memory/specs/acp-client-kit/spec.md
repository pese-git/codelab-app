## MODIFIED Requirements

### Requirement: Вывод фоновых задач в клиенте
Клиентское ядро (`codelab_client_core`) SHALL вести вывод фоновых задач на машине агента (модель B) в `ClientWorkspace` и публиковать его UI только через `ToolCallView` вызова `exec`, запустившего задачу (design.md change `stream-background-job-output`, D17). UI НЕ SHALL разбирать кадры ACP и расширений; отдельного публичного поля вывода фоновых задач в `SessionView` НЕ SHALL быть.

`ToolCallView` SHALL нести рядом с `terminals` (требование «Вывод терминала в элементе вызова» change `show-terminal-output-in-tool-call`):
- `backgroundOutput` — представление вывода задачи, если кадры вызова несут `_meta.codelab.background` с `kind: "local"`, иначе `null`. Форма — `available` (очищенный текст, `truncated`, статус `running` или `exited` с `exitCode` и `signal` в форме `TerminalStatusView`) или `unavailable` (метка пришла из реплея со `state`, отличным от `running`, и по задаче не принято ни одного `output` и `exit`);
- `canStopBackground` — `true`, только если расширение `background` согласовано, кадры вызова несут `_meta.codelab.background` и задача не известна клиенту как завершённая. Завершённой задача считается: у `kind: "local"` — после принятого `exit`; у `kind: "terminal"` — если снимок терминала вызова имеет статус `exited`, а без снимка — если `state` метки реплея не `running`.

Для вызова только с блоком `terminal` (без `_meta.codelab.background`) `backgroundOutput` SHALL быть `null`, а `canStopBackground` — `false`: показ терминала клиента остаётся требованием change `show-terminal-output-in-tool-call`, а остановка своего терминала в обход агента НЕ SHALL предлагаться.

`ClientWorkspace.stopBackgroundJob(sessionId, toolCallId)` SHALL отправлять `_codelab/background/kill` с `jobId` метки вызова (capability `acp-protocol-client`, «Расширение background на стороне клиента») и возвращать итог или типизированную ошибку; при `canStopBackground == false` запрос НЕ SHALL отправляться.

**Идемпотентность потока агента** — на пару (`sessionId`, `jobId`):
- уведомление неверной формы (`offset` не целое ≥ 0, `text` больше 64 КиБ, нет `jobId`), незнакомой либо закрытой в клиенте сессии или задачи, которой нет в метках вызовов сессии, SHALL игнорироваться с диагностикой без текста;
- часть `text`, уже принятая по `offset`, SHALL отбрасываться, при перекрытии принимается только новый хвост;
- при `offset` больше принятого ранее принятый текст SHALL отбрасываться, представление SHALL получать `truncated: true`, а потоковое состояние очистки SHALL сбрасываться;
- `exit` SHALL применяться один раз; `output` после `exit` SHALL отбрасываться;
- догон после `session/load` SHALL сливаться с уже принятым без удвоения текста; состояние вывода SHALL переживать `session/load` сессии.

**Пределы** — константы change `show-terminal-output-in-tool-call`: текст представления не длиннее 65 536 символов UTF-16, при обрезке первая неполная строка SHALL отбрасываться и ставиться `truncated`; не больше 32 представлений завершённых задач на сессию, при превышении самое раннее удаляется, и его вызов получает `unavailable`. Завершённой для этого предела задача SHALL считаться с первого из событий: принят её `exit` или метка вызова в реплее `session/load` пришла со `state`, отличным от `running`; задача учитывается один раз, порядок — порядок этих событий в клиенте (design.md change `bound-background-job-memory`, D7). Состояние вывода сессии SHALL удаляться при закрытии сессии в клиенте и при `dispose`.

**Публикация.** Изменения вывода SHALL публиковаться не чаще одного раза за 100 мс на сессию (первое после паузы — сразу, остальные — одной публикацией в конце окна); применение `exit` — без ожидания окна. Публикация, в которой изменился только вывод фоновых задач, SHALL давать новый `SessionView` с новым `revision`, но SHALL NOT менять `status`, SHALL NOT делать сессию непрочитанной и SHALL NOT запускать запись снимка восстановления. Таймер окна SHALL отменяться при закрытии сессии и `dispose`.

**Текст.** Текст `backgroundOutput` SHALL строиться по требованию «Очистка текста терминала» change `show-terminal-output-in-tool-call` с сохранением состояния разбора между уведомлениями одной задачи (design.md change `stream-background-job-output`, D20): для уведомлений без пропуска текст SHALL совпадать с очисткой их конкатенации, а незавершённая на конце уведомления последовательность SHALL удерживаться до следующего уведомления и не показываться. Правила очистки SHALL иметь одну реализацию в `codelab_client_core`, общую с очисткой снимков терминалов. Текст НЕ SHALL маскироваться: `SecretRedactor` к выводу фоновой задачи не применяется (решение пользователя 2026-12-13, Q13); `offset` и принятый объём считаются по исходным байтам. Диагностика клиента по этим уведомлениям НЕ SHALL содержать текст вывода.

#### Scenario: Вывод локальной задачи
- **WHEN** кадр вызова `call_5` несёт `_meta.codelab.background: {"jobId": "job_1", "kind": "local"}`, затем приходят `output` с `offset` 0 `hello\n` и 6 `world\n` и `exit` с `state: "exited"`, `exitCode: 0`
- **THEN** `ToolCallView.backgroundOutput` вызова `call_5` — `available` с текстом `hello\nworld\n` и статусом `exited` с `exitCode: 0`, `terminals` пуст, `canStopBackground` — `false` после выхода (фикстура `acp/tool-exec-background-local-stream`, `conformance:client`)

#### Scenario: Дубль, перекрытие и пропуск
- **WHEN** после принятых 12 байт `hello\nworld\n` приходит `output` с `offset` 6 и текстом `world\nagain\n`, затем его повтор, затем `output` с `offset` 40 и текстом `tail\n`
- **THEN** после повтора текст — `hello\nworld\nagain\n` (`again\n` добавлен один раз); после пропуска текст — `tail\n` и `truncated: true`

#### Scenario: Догон после переподключения
- **WHEN** клиент принял 6 байт вывода `job_1`, соединение переподключилось, и после `session/load` агент присылает `output` с `offset` 0 и `hello\nworld\n`
- **THEN** текст представления — `hello\nworld\n` без повтора `hello\n`

#### Scenario: Поздний и чужой вывод
- **WHEN** после `exit` задачи приходит `output` с её `jobId`, а также `output` сессии, которая в клиенте закрыта, и `output` с `jobId`, которого нет в метках вызовов сессии
- **THEN** представления не меняются, диагностика не содержит текста

#### Scenario: Задача терминала клиента
- **WHEN** расширение `background` согласовано, кадр вызова несёт блок `terminal` с `terminalId: "t1"` и `_meta.codelab.background: {"jobId": "job_2", "kind": "terminal"}`, а процесс терминала работает
- **THEN** `ToolCallView.terminals` содержит снимок `t1` по правилам change `show-terminal-output-in-tool-call`, `backgroundOutput` — `null`, `canStopBackground` — `true`; `stopBackgroundJob` отправляет `_codelab/background/kill` с `jobId: "job_2"`; после выхода процесса `canStopBackground` — `false`

#### Scenario: Агент без background
- **WHEN** кадр вызова несёт только блок `terminal`, а `background` не согласован
- **THEN** `terminals` — снимок терминала, `backgroundOutput` — `null`, `canStopBackground` — `false`, и `stopBackgroundJob` запроса не отправляет

#### Scenario: Задача из журнала после session/load
- **WHEN** реплей `session/load` несёт `tool_call` с `_meta.codelab.background: {"jobId": "job_3", "kind": "local", "state": "interrupted"}`, и агент не присылает по ней ни `output`, ни `exit`
- **THEN** `backgroundOutput` вызова — `unavailable`, `canStopBackground` — `false`

#### Scenario: Возврат каретки и последовательность на границе уведомлений
- **WHEN** приходят `output` с текстом `10%\r` и затем с текстом `50%\r100%\n\x1b]0;ti`, затем `tle\x07done\n`
- **THEN** после второго уведомления текст — `100%\n`; после третьего — `100%\ndone\n`; результат совпадает с очисткой конкатенации всех трёх текстов

#### Scenario: Управляющие символы и секреты без маскирования
- **WHEN** процесс печатает строку `Authorization: Bearer abc123`, последовательность OSC 52 записи в буфер обмена и символ U+202E
- **THEN** текст содержит строку `Authorization: Bearer abc123` как есть и не содержит ни последовательности OSC 52, ни U+202E; диагностика не содержит текста строки; `offset` следующего уведомления принимается без пропуска

#### Scenario: Склейка публикаций и непрочитанность
- **WHEN** у неактивной сессии без идущего хода задача модели B за 100 мс получает три `output` после первой публикации
- **THEN** ядро публикует сессию один раз в конце окна со всеми тремя кусками; `revision` растёт, `status` и `isUnread` не меняются, снимок восстановления не пишется

#### Scenario: Предел завершённых задач
- **WHEN** в сессии завершилось 33 задачи модели B
- **THEN** у самой ранней `backgroundOutput` — `unavailable`, у остальных 32 вывод сохранён

#### Scenario: Предел завершённых задач по метке реплея
- **WHEN** клиент принял `output` 33 задач модели B, соединение переподключилось к перезапущенному агенту, и реплей `session/load` несёт метки этих задач со `state: "interrupted"`, а `exit` по ним не приходит
- **THEN** у самой ранней `backgroundOutput` — `unavailable`, у остальных 32 принятый вывод сохранён; последующий `exit` задачи, уже учтённой по метке, не учитывается второй раз (`background_outputs_test.dart`)
