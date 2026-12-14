## ADDED Requirements

### Requirement: Поток вывода и выхода терминала по запросу агента
Если расширение `terminalEvents` согласовано в `initialize` (capability `acp-protocol-client`, «Объявление terminalEvents»), а запрос `terminal/create` несёт `_meta.codelab.terminalEvents.stream` (строка), CodeLab SHALL для этого терминала (design.md change `stream-background-job-output`, D4):
- отвечать `CreateTerminalResponse` без изменений (только `terminalId`) и отправлять ответ раньше первого уведомления этого терминала;
- отправлять уведомления `_codelab/terminal/output` с `sessionId`, `terminalId`, `stream`, `offset` и `text`. `offset` — смещение начала `text` в байтах UTF-8 всего вывода процесса (stdout и stderr в порядке поступления) с 0, до усечения `outputByteLimit`. `text` SHALL содержать только целые символы UTF-8: незавершённая последовательность переносится в следующее уведомление. Смещения уведомлений одного терминала SHALL идти подряд без пропусков и повторов;
- объединять вывод одного терминала: не чаще одного уведомления `output` в 50 мс и не больше 64 КиБ `text` в уведомлении. Вывод потока НЕ SHALL отбрасываться;
- после выхода процесса и дочитывания вывода (не дольше 2 с, как у `terminal/wait_for_exit`) отправлять одно уведомление `_codelab/terminal/exit` с `sessionId`, `terminalId`, `stream`, `outputBytes` (полный объём вывода в байтах) и `exitStatus` в форме `TerminalExitStatus` ACP, после последнего `output` этого терминала;
- не отправлять уведомлений по терминалу после `exit`, после ответа на `terminal/release` и после разрыва соединения.

Буфер `outputByteLimit` для `terminal/output` и показа терминала SHALL работать как прежде, независимо от потока. Без согласованного расширения или без `stream` в запросе CodeLab НЕ SHALL отправлять уведомления. Containment `cwd`, отсутствие client-side approval, завершение при disconnect и `dispose` SHALL оставаться прежними.

#### Scenario: Терминал с потоком
- **WHEN** расширение согласовано, и агент присылает `terminal/create` для `sh -c 'printf hello; sleep 0.1; printf world'` с `_meta.codelab.terminalEvents.stream: "s1"`
- **THEN** ответ содержит только `terminalId` и уходит до уведомлений; затем `_codelab/terminal/output` со `stream: "s1"` и смещениями, сумма текстов которых — `helloworld`, без пропусков и повторов смещений; затем один `_codelab/terminal/exit` с `outputBytes: 10` и `exitCode: 0` (`codelab_client_acp`, фейковый терминал; `codelab_client_io`, настоящий процесс)

#### Scenario: Многобайтный символ на границе чанков
- **WHEN** процесс печатает `ё` так, что её два байта приходят в разных чанках пайпа
- **THEN** ни одно уведомление `output` не содержит половину символа, `offset` следующего уведомления учитывает оба байта

#### Scenario: Терминал без запроса потока
- **WHEN** расширение согласовано, а `terminal/create` пришёл без `_meta.codelab.terminalEvents`
- **THEN** уведомлений `_codelab/terminal/*` по этому терминалу нет

#### Scenario: Поток не согласован
- **WHEN** агент не ответил ключом `terminalEvents` в `initialize`, но прислал `terminal/create` с `_meta.codelab.terminalEvents.stream`
- **THEN** CodeLab ведёт терминал без потока

#### Scenario: Release до выхода
- **WHEN** агент присылает `terminal/release` для работающего терминала с потоком
- **THEN** процесс завершается по требованию «Принудительное завершение terminal-процесса», после ответа на `terminal/release` уведомлений по терминалу нет
