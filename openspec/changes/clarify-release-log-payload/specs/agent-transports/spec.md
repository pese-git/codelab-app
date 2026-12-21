## ADDED Requirements

### Requirement: Сообщение ошибки транспорта — текст CodeLab
Поле `message` у `AcpTransportException` SHALL содержать только текст CodeLab: постоянный шаблон и метаданные, которые транспорт знает сам (код выхода процесса, имя заголовка, сторона транспорта в памяти). Текст собеседника и среды SHALL NOT попадать в `message`: строки stdout и stderr агента, фрагменты кадров, текст `JsonRpcProtocolException` и исключений сокета, процесса и потока. Такой текст SHALL храниться только в `cause` (design.md change `clarify-release-log-payload`, D2).

#### Scenario: Невалидный кадр stdio
- **WHEN** stdio-агент пишет в stdout строку, которая не разбирается как JSON-RPC и содержит маркер `AGENT_FRAME_MARKER`
- **THEN** событие сбоя транспорта несёт `AcpTransportException` с кодом `protocolViolation` и `message` без маркера, а маркер доступен только через `cause`

#### Scenario: Строка stderr не попадает в ошибку
- **WHEN** stdio-агент пишет в stderr строку с маркером `AGENT_STDERR_MARKER` и завершается с ненулевым кодом
- **THEN** `message` транспортной ошибки о выходе процесса несёт код выхода и не содержит маркера

#### Scenario: Невалидный кадр WebSocket
- **WHEN** WebSocket-агент присылает текстовый кадр, который не разбирается как JSON-RPC и содержит маркер `AGENT_FRAME_MARKER`
- **THEN** `message` транспортной ошибки не содержит маркера
