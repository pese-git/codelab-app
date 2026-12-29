## MODIFIED Requirements

### Requirement: Точки срабатывания сжатия
Сжатие SHALL запускаться (§9.5):
- `afterTurn` — после `TurnEnded(completed | maxTokens)` при `shouldCompact`, в фоне; следующий `prompt()` ждёт его завершения; после `cancelled` и `failed` и у закрывающейся сессии не запускается;
- `preflight` — оценка payload шага больше окна (не порога): один аварийный вызов; запрос всё ещё больше окна → шаг завершается ошибкой `overflow`, ход — `TurnEnded(failed)`;
- `overflow` — провайдер вернул `errorClass: overflow`: сжатие и один повтор того же шага; второй `overflow` → `TurnEnded(failed)`;
- `manual` — вызов компактора с `focus` вне хода.

В пределах одного хода `preflight` и `overflow` вместе SHALL вызывать сжатие не более одного раза (CMP-8). При выключенной capability `compaction` сжатие не запускается ни одним триггером.

Отмена токена `prompt()`, который ждёт фоновое сжатие, SHALL прерывать это сжатие (design.md change `cancel-prompt-waiting-for-compaction`, D1, D2). Прерванный проход НЕ SHALL писать запись `compaction` и менять транскрипт (CMP-3); записи завершённых проходов SHALL оставаться, а проход, чью запись журнал уже принял, SHALL завершиться. Прерванное фоновое сжатие НЕ SHALL эмитить `AgentError` и писать `compaction.failed`; оно SHALL писать лог `compaction.cancelled` уровня `info` с полями `session_id`, `trigger` и `reason` (тип причины отмены). Отмена токена завершённого `prompt()` НЕ SHALL прерывать сжатие, начатое позже.

#### Scenario: Переполнение, затем успех
- **WHEN** scripted модель на первом запросе отвечает ошибкой `overflow`, а после сжатия — текстом
- **THEN** ход завершается `TurnEnded(completed)`, в журнале есть запись `compaction`, эмитится `ContextCompacted` (`overflow_then_compact_test.dart`)

#### Scenario: Повторное переполнение
- **WHEN** модель отвечает `overflow` и после сжатия
- **THEN** второго сжатия нет, ход завершается `TurnEnded(failed)`

#### Scenario: Длинная сессия продолжается
- **WHEN** сессия с окном 8 192 на настройках по умолчанию (в том числе `subagents.enabled: true`) проходит 30 ходов с крупными результатами инструментов на scripted модели
- **THEN** инструмента `agent` в схемах нет (окно меньше порога субагентов, design.md change `add-subagents-and-tasks`, D40); сжатие срабатывает, каждый запрос к модели проходит проверку парности, оценка после каждого сжатия ниже порога (CMP-1, CMP-5)

#### Scenario: Отмена запроса, который ждёт сжатие
- **WHEN** после хода суммаризатор ещё отвечает, приходит новый `prompt()`, и его токен отменяют
- **THEN** запрос к суммаризатору прерывается, записи `compaction` нет, в логе есть `compaction.cancelled` и нет `compaction.failed` (`after_turn_cancel_wait_test.dart`)

#### Scenario: Отмена во втором проходе
- **WHEN** первый проход записан, оценка всё ещё выше порога, и отмена приходит во время второго
- **THEN** в журнале остаётся одна запись `compaction` — первого прохода (`compactor_test.dart`)

#### Scenario: Сжатие после отменённого ожидания
- **WHEN** следующий `prompt()` завершается `completed`, а контекст всё ещё больше порога
- **THEN** фоновое сжатие запускается снова, и запись `compaction` появляется (`after_turn_cancel_wait_test.dart`)

#### Scenario: Закрытие в конце хода
- **WHEN** `close()` вызван по событию `TurnEnded` хода, после которого `shouldCompact` истинно
- **THEN** сжатие не запускается, запроса к суммаризатору нет (`after_turn_close_race_test.dart`)
