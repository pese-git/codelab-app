## ADDED Requirements

### Requirement: Нормализация вывода terminal-процесса в UTF-8
Адаптер terminal-процесса (`IoTerminalProcessRunner` в `codelab_client_io`) SHALL записывать вывод в буфер уже нормализованным в корректный UTF-8 (design.md change `stream-background-job-output`, D4, «Позиции — байты нормализованного вывода»):
- stdout и stderr SHALL декодироваться каждый своим потоковым декодером UTF-8 с заменой неверных последовательностей на U+FFFD; нормализованный текст каждого пайпа SHALL совпадать с `utf8.decode(<все байты пайпа>, allowMalformed: true)` независимо от того, как пайп разрезан на чанки;
- незавершённая на конце чанка последовательность SHALL ждать следующего чанка того же пайпа и НЕ SHALL попадать в буфер раньше; чанк другого пайпа между ними её не портит;
- при закрытии пайпа и не позже перехода процесса в `exited` незавершённая последовательность SHALL сбрасываться в буфер как U+FFFD до последнего сигнала `changes`;
- все позиции вывода — `total`, вытеснение `outputByteLimit`, `from` и `to` чтения с позиции, `offset` и `outputBytes` потока `_codelab/terminal/*` — SHALL считаться в байтах UTF-8 нормализованного вывода.

`output`, `outputTail` (требование «Ограниченное чтение хвоста вывода terminal-процесса» change `show-terminal-output-in-tool-call`) и ответ `terminal/output` SHALL читать тот же нормализованный буфер. Для корректного UTF-8 вывод SHALL оставаться прежним. Фейк `FakeTerminalProcessHandle` (`codelab_acp_testing`) SHALL давать `appendBytes` с той же нормализацией.

#### Scenario: Неверный байт в середине
- **WHEN** процесс печатает байты `61 FF 62 0A` (`a`, неверный байт, `b`, перевод строки), затем `63 0A`
- **THEN** `output` — `a�b\nc\n`, `outputSince(0, 1024)` — `from: 0`, `to: 8`, `total: 8`; `outputSince(6, 1024)` — `from: 6`, `to: 8`, `text: "c\n"`

#### Scenario: Символ, разрезанный чанками пайпа
- **WHEN** процесс печатает `D1`, через 100 мс `91 0A` (`ё` и перевод строки разорваны между чанками stdout)
- **THEN** после первого чанка `total: 0` и `outputSince(0, 1024)` даёт пустой `text`; после второго — `text: "ё\n"`, `to: 3`, `total: 3`; U+FFFD в `output` не появляется ни в какой момент

#### Scenario: Чередование stdout и stderr внутри символа
- **WHEN** процесс печатает в stdout байт `D1`, затем в stderr `x`, затем в stdout `91`
- **THEN** `output` — `xё`, `total: 3`; U+FFFD нет

#### Scenario: Незавершённая последовательность при выходе
- **WHEN** процесс печатает байты `61 D1` и выходит с кодом 0
- **THEN** к моменту, когда `state` — `exited`, и до закрытия `changes` `output` — `a�` (U+FFFD на месте `D1`), `total: 4`; `_codelab/terminal/exit` потока (если он запрошен) несёт `outputBytes: 4`

#### Scenario: Неверные байты и вытеснение
- **WHEN** терминал создан с `outputByteLimit: 64`, процесс печатает 100 байт `FF` и выходит
- **THEN** `total: 300`; буфер не длиннее 64 байт и состоит из целых U+FFFD (21 символ, 63 байта); `outputSince(0, 1024)` — `from: 237`, `to: 300`

### Requirement: Чтение вывода terminal-процесса с позиции
Порт `TerminalProcessHandle` SHALL давать метод `outputSince(int offset, int maxBytes)`, возвращающий запись `({int from, int to, String text, int total})` (design.md change `stream-background-job-output`, D4). Позиции — байты UTF-8 нормализованного вывода (требование «Нормализация вывода terminal-процесса в UTF-8»):
- `total` — полный объём вывода процесса (stdout и stderr в порядке поступления) с начала, без учёта усечения `outputByteLimit`;
- `from` — байтовая позиция начала `text`: `offset`, если байт с этой позиции ещё в буфере адаптера, иначе позиция начала буфера (вывод до неё вытеснен `outputByteLimit`); `from` выровнена вперёд до границы символа UTF-8;
- `text` — целые символы буфера с позиции `from`, не больше `maxBytes` байт;
- `to` — позиция конца прочитанного; SHALL выполняться `to == from + utf8.encode(text).length`, и `to <= total`.

`outputSince` SHALL NOT менять буфер, `output`, `outputTail` и `truncated`; `offset < 0` или `maxBytes < 1` SHALL давать `ArgumentError`. Реализация в `codelab_client_io` SHALL читать за время, пропорциональное `maxBytes`, из того же хранения кусками, что `outputTail` (требование «Ограниченное чтение хвоста вывода terminal-процесса» change `show-terminal-output-in-tool-call`). Все реализации порта в репозитории (`codelab_client_io`, `codelab_acp_testing`, фейки тестов) SHALL реализовать метод.

#### Scenario: Чтение подряд
- **WHEN** процесс, запущенный через `IoTerminalProcessRunner`, напечатал `hello\nworld\n`, и вызывается `outputSince(6, 1024)`
- **THEN** результат — `from: 6`, `to: 12`, `text: "world\n"`, `total: 12`

#### Scenario: Вытеснение буфером outputByteLimit
- **WHEN** терминал создан с `outputByteLimit: 64`, процесс напечатал 200 байт ASCII, и вызывается `outputSince(0, 1024)`
- **THEN** `from` не меньше 136, `to: 200`, `text` — окончание `output`, `total: 200`

#### Scenario: Граница символа
- **WHEN** процесс напечатал `ёж` (4 байта UTF-8), и вызывается `outputSince(1, 1024)` и `outputSince(0, 3)`
- **THEN** первый результат — `from: 2`, `to: 4`, `text: "ж"`; второй — `from: 0`, `to: 2`, `text: "ё"`

### Requirement: Поток вывода и выхода терминала по запросу агента
Если расширение `terminalEvents` согласовано в `initialize` (capability `acp-protocol-client`, «Объявление terminalEvents»), а запрос `terminal/create` несёт `_meta.codelab.terminalEvents.stream` (строка), CodeLab SHALL для этого терминала (design.md change `stream-background-job-output`, D4):
- отвечать `CreateTerminalResponse` без изменений (только `terminalId`) и отправлять ответ раньше первого уведомления этого терминала;
- по сигналу `changes` handle терминала (требование «Сигнал изменений terminal-процесса» change `show-terminal-output-in-tool-call`) читать вывод `outputSince(sent, 65536)` с курсора `sent` и отправлять уведомления `_codelab/terminal/output` с `sessionId`, `terminalId`, `stream`, `offset` (= `from` чтения) и `text`; курсор после отправки SHALL быть `to` чтения. Отправитель НЕ SHALL держать собственную копию вывода сверх курсора;
- объединять вывод одного терминала: не чаще одного уведомления `output` в 50 мс и не больше 64 КиБ `text` в уведомлении. Смещения уведомлений одного терминала SHALL идти без повторов, и для каждого уведомления `offset + utf8.encode(text).length` SHALL быть его концом; пропуск (`offset` больше `sent`) SHALL возникать, только если буфер `outputByteLimit` вытеснил ещё не отправленный вывод;
- после выхода процесса и дочитывания вывода (закрытие `changes`) отправлять оставшийся вывод и затем одно уведомление `_codelab/terminal/exit` с `sessionId`, `terminalId`, `stream`, `outputBytes` (= `total`) и `exitStatus` в форме `TerminalExitStatus` ACP;
- не отправлять уведомлений по терминалу после `exit`, после ответа на `terminal/release`, после разрыва соединения и после смены поколения соединения; поздний сигнал процесса прежнего поколения SHALL отбрасываться.

Поток SHALL работать при любом раннере терминалов соединения (в том числе раннере моста встроенного агента, change `show-embedded-exec-output`). Буфер `outputByteLimit`, ответ `terminal/output` и снимок терминала для показа SHALL работать как прежде, независимо от потока. Без согласованного расширения или без `stream` в запросе CodeLab НЕ SHALL отправлять уведомления. Containment `cwd`, отсутствие client-side approval, завершение при disconnect и `dispose` SHALL оставаться прежними.

#### Scenario: Терминал с потоком
- **WHEN** расширение согласовано, и агент присылает `terminal/create` для `sh -c 'printf hello; sleep 0.1; printf world'` с `_meta.codelab.terminalEvents.stream: "s1"`
- **THEN** ответ содержит только `terminalId` и уходит до уведомлений; затем `_codelab/terminal/output` со `stream: "s1"` и смещениями, сумма текстов которых — `helloworld`, без пропусков и повторов смещений; затем один `_codelab/terminal/exit` с `outputBytes: 10` и `exitCode: 0` (`codelab_client_acp`, фейковый терминал; `codelab_client_io`, настоящий процесс)

#### Scenario: Многобайтный символ на границе чанков
- **WHEN** процесс печатает `ё` так, что её два байта приходят в разных чанках пайпа
- **THEN** ни одно уведомление `output` не содержит половину символа, `offset` следующего уведомления учитывает оба байта

#### Scenario: Неверные байты в потоке
- **WHEN** расширение согласовано, процесс терминала с потоком печатает байты `61 FF 62 0A`, затем через 100 мс `63 0A` и выходит с кодом 0
- **THEN** уведомления `output` идут без пропусков: первое — `offset: 0`, `text: "a�b\n"`, следующее — `offset: 6`, `text: "c\n"` (или одно с `offset: 0` и обоими текстами); `_codelab/terminal/exit` — `outputBytes: 8`; агент, сверяющий `offset` с длиной принятого `text`, не видит пропуска (`codelab_client_acp` с `FakeTerminalProcessHandle.appendBytes`; `codelab_client_io`, настоящий процесс)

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
