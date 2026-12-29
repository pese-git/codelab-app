## ADDED Requirements

### Requirement: Промпты фоновых команд и таймаута
Тексты, которые видит модель, SHALL лежать в `prompts/` и генерироваться в `prompts.g.dart` (PR-1, PR-2; design.md change `add-background-jobs`, D10):
- `tools/exec.md` SHALL содержать правило: команда, которая не завершается сама, будет остановлена по таймауту, а таймаут — неудача, а не признак того, что команда работает;
- `tool_descriptions/exec.md` SHALL упоминать, что команда, не завершившаяся до таймаута, останавливается;
- `tools/exec_background.md` с `tools: [job_output, job_kill]` SHALL объяснять, когда запускать команду в фоне (dev-серверы, watcher'ы, запуск приложения), когда не нужно (сборки и тесты, которые завершаются сами), и что ненужные фоновые команды нужно останавливать. Секция SHALL входить в промпт сразу после `tools/exec`, только если у сессии есть оба инструмента (PR-6);
- `tool_descriptions/job_output.md` и `tool_descriptions/job_kill.md` — описания инструментов.

Тексты SHALL быть английскими, написанными для CodeLab; тексты и описания инструментов сторонних агентов, в том числе Claude Code, НЕ SHALL воспроизводиться (`AGENTS.md` §5). Без фонового режима промпт сессии SHALL отличаться от промпта до change только правкой `tools/exec`.

#### Scenario: Секция фона только с инструментами
- **WHEN** промпт собирается для `embedded-cli` в режиме `standard`, затем с `jobs.enabled: false`
- **THEN** первый промпт содержит секцию `tools/exec_background` сразу после `tools/exec`, второй её не содержит; оба совпадают со своими golden-файлами

#### Scenario: Синхронизация промптов
- **WHEN** выполняется `melos run prompts:check`
- **THEN** `prompts.g.dart` совпадает с исходниками, включая `tools/exec_background.md`, `tool_descriptions/job_output.md` и `tool_descriptions/job_kill.md`
