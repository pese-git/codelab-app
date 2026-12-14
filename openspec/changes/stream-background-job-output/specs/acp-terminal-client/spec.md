## ADDED Requirements

### Requirement: Чтение вывода terminal-процесса с позиции
Порт `TerminalProcessHandle` SHALL давать метод `outputSince(int offset, int maxBytes)`, возвращающий запись `({int from, String text, int total})` (design.md change `stream-background-job-output`, D4):
- `total` — полный объём вывода процесса в байтах UTF-8 (stdout и stderr в порядке поступления) с начала, без учёта усечения `outputByteLimit`;
- `from` — байтовая позиция начала `text` в этом полном выводе: `offset`, если байт с этой позиции ещё в буфере адаптера, иначе позиция начала буфера (вывод до неё вытеснен `outputByteLimit`); `from` выровнена вперёд до границы символа UTF-8;
- `text` — декодированные целые символы буфера с позиции `from`, не больше `maxBytes` байт; незавершённая на конце буфера последовательность UTF-8 в `text` не входит.

`outputSince` SHALL NOT менять буфер, `output`, `outputTail` и `truncated`; `offset < 0` или `maxBytes < 1` SHALL давать `ArgumentError`. Реализация в `codelab_client_io` SHALL читать за время, пропорциональное `maxBytes`, из того же хранения кусками, что `outputTail` (требование «Ограниченное чтение хвоста вывода terminal-процесса» change `show-terminal-output-in-tool-call`). Все реализации порта в репозитории (`codelab_client_io`, `codelab_acp_testing`, фейки тестов) SHALL реализовать метод.

#### Scenario: Чтение подряд
- **WHEN** процесс, запущенный через `IoTerminalProcessRunner`, напечатал `hello\nworld\n`, и вызывается `outputSince(6, 1024)`
- **THEN** результат — `from: 6`, `text: "world\n"`, `total: 12`

#### Scenario: Вытеснение буфером outputByteLimit
- **WHEN** терминал создан с `outputByteLimit: 64`, процесс напечатал 200 байт, и вызывается `outputSince(0, 1024)`
- **THEN** `from` не меньше 136, `text` — окончание `output`, `total: 200`

#### Scenario: Граница символа
- **WHEN** процесс напечатал `ёж` (4 байта UTF-8), и вызывается `outputSince(1, 1024)` и `outputSince(0, 3)`
- **THEN** первый результат — `from: 2`, `text: "ж"`; второй — `from: 0`, `text: "ё"`

### Requirement: Поток вывода и выхода терминала по запросу агента
Если расширение `terminalEvents` согласовано в `initialize` (capability `acp-protocol-client`, «Объявление terminalEvents»), а запрос `terminal/create` несёт `_meta.codelab.terminalEvents.stream` (строка), CodeLab SHALL для этого терминала (design.md change `stream-background-job-output`, D4):
- отвечать `CreateTerminalResponse` без изменений (только `terminalId`) и отправлять ответ раньше первого уведомления этого терминала;
- по сигналу `changes` handle терминала (требование «Сигнал изменений terminal-процесса» change `show-terminal-output-in-tool-call`) читать вывод `outputSince(sent, 65536)` с курсора `sent` и отправлять уведомления `_codelab/terminal/output` с `sessionId`, `terminalId`, `stream`, `offset` (= `from` чтения) и `text`; курсор после отправки — `from + bytes(text)`. Отправитель НЕ SHALL держать собственную копию вывода сверх курсора;
- объединять вывод одного терминала: не чаще одного уведомления `output` в 50 мс и не больше 64 КиБ `text` в уведомлении. Смещения уведомлений одного терминала SHALL идти без повторов; пропуск (`offset` больше `sent`) SHALL возникать, только если буфер `outputByteLimit` вытеснил ещё не отправленный вывод;
- после выхода процесса и дочитывания вывода (закрытие `changes`) отправлять оставшийся вывод и затем одно уведомление `_codelab/terminal/exit` с `sessionId`, `terminalId`, `stream`, `outputBytes` (= `total`) и `exitStatus` в форме `TerminalExitStatus` ACP;
- не отправлять уведомлений по терминалу после `exit`, после ответа на `terminal/release`, после разрыва соединения и после смены поколения соединения; поздний сигнал процесса прежнего поколения SHALL отбрасываться.

Поток SHALL работать при любом раннере терминалов соединения (в том числе раннере моста встроенного агента, change `show-embedded-exec-output`). Буфер `outputByteLimit`, ответ `terminal/output` и снимок терминала для показа SHALL работать как прежде, независимо от потока. Без согласованного расширения или без `stream` в запросе CodeLab НЕ SHALL отправлять уведомления. Containment `cwd`, отсутствие client-side approval, завершение при disconnect и `dispose` SHALL оставаться прежними.

#### Scenario: Терминал с потоком
- **WHEN** расширение согласовано, и агент присылает `terminal/create` для `sh -c 'printf hello; sleep 0.1; printf world'` с `_meta.codelab.terminalEvents.stream: "s1"`
- **THEN** ответ содержит только `terminalId` и уходит до уведомлений; затем `_codelab/terminal/output` со `stream: "s1"` и смещениями, сумма текстов которых — `helloworld`, без пропусков и повторов смещений; затем один `_codelab/terminal/exit` с `outputBytes: 10` и `exitCode: 0` (`codelab_client_acp`, фейковый терминал; `codelab_client_io`, настоящий процесс)

#### Scenario: Многобайтный символ на границе чанков
- **WHEN** процесс печатает `ё` так, что её два байта приходят в разных чанках пайпа
- **THEN** ни одно уведомление `output` не содержит половину символа, `offset` следующего уведомления учитывает оба байта

#### Scenario: Отставание больше буфера
- **WHEN** терминал с потоком создан с `outputByteLimit: 1024`, и процесс внутри одного окна объединения печатает 4096 байт и выходит
- **THEN** в потоке уведомлений есть пропуск: `offset` одного из `output` больше суммы ранее отправленного и не меньше 3072; последнее `output` кончается позицией 4096; `_codelab/terminal/exit` — `outputBytes: 4096`

#### Scenario: Терминал без запроса потока
- **WHEN** расширение согласовано, а `terminal/create` пришёл без `_meta.codelab.terminalEvents`
- **THEN** уведомлений `_codelab/terminal/*` по этому терминалу нет

#### Scenario: Поток не согласован
- **WHEN** агент не ответил ключом `terminalEvents` в `initialize`, но прислал `terminal/create` с `_meta.codelab.terminalEvents.stream`
- **THEN** CodeLab ведёт терминал без потока

#### Scenario: Release до выхода
- **WHEN** агент присылает `terminal/release` для работающего терминала с потоком
- **THEN** процесс завершается по требованию «Принудительное завершение terminal-процесса», после ответа на `terminal/release` уведомлений по терминалу нет
