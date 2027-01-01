## Why

Когда запись в журнал сессии удаётся лишь частично (например, кончилось место на диске), в файле остаётся обрывок строки без `\n`. `JsonlSessionStore` возвращает ошибку и закрывает файл, но обрывок не убирает. Следующая удачная запись дописывается в ту же строку. При `open` склеенная строка не разбирается и уходит в карантин, и запись, об успехе которой хранилище уже сообщило, теряется.

Проверено: на macOS при исчерпанном лимите размера файла `writeString` оставляет в файле часть строки и бросает `FileSystemException`; потеря следующей записи воспроизведена тестом `jsonl_torn_write_test.dart`.

Так может потеряться любая запись: сообщение, модель, смена режима. Потеря строгого режима ослабляет разрешения после загрузки, поэтому без этого исправления change `persist-mode-after-journal-failure` выполняет своё обещание не полностью.

## What Changes

- После неудавшейся записи следующая запись в тот же файл сначала отбрасывает обрывок: усекает файл до последнего `\n`.
- Об отброшенном обрывке пишется warning `session.torn_line.dropped`.
- Если усечь файл не удалось, запись завершается ошибкой, а не склеивается с обрывком.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-sessions`: запись в журнал после частично удавшейся записи.

## Impact

- Код: `codelab_agent_io` (`session/jsonl_session_store.dart`). Формат журнала, порт `SessionStore` и ACP не меняются.
- Журналы субагентов пишет тот же код, исправление действует и на них.
- Документы: `doc/06-sessions-and-state.md`, `doc/13-troubleshooting.md` пакета `codelab_agent_io`, `doc/algorithms/sessions.md` пакета `codelab_agent_core`, `agent-core/08-sessions.md` и `agent-core/12-observability-and-errors.md`; риск об обрывке в `design.md` change `persist-mode-after-journal-failure`.
