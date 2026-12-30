## Why

Если ход оборвался из-за сбоя записи журнала, писатель журнала до следующего хода молчит. Смена режима в это время завершается успехом и действует, но в журнал не попадает, и лога об этом нет. После загрузки сессии возвращается прежний режим. Опыт подтвердил оба случая: `setMode(plan)` и выбор агента с `mode: plan` после загрузки дают `standard`, и агент снова может писать файлы.

## What Changes

- Смена режима пишется в журнал и после сбойного хода, как уже пишутся смены модели, усилия и агента.
- Если запись режима не удалась, вызывающий получает ошибку. Новый режим в сессии при этом действует, и вызов можно повторить.
- Следующий выбор агента дописывает режим, который не записался.
- При загрузке сессия с агентом, чья смена режима в журнал не попала, получает режим определения, если он строже восстановленного. Это закрывает и падение процесса между двумя записями.

## Capabilities

### New Capabilities

Нет.

### Modified Capabilities

- `agent-sessions` — запись смены режима не зависит от сбоя хода.
- `agent-definitions` — строгий режим агента при загрузке.

## Impact

- Код: `codelab_agent_core` (`runtime/session_options.dart`, `runtime/agent_runtime.dart`, `session/session_writer.dart`), `codelab_agent_acp` (`session_bridge.dart`). Схема ACP, формат журнала и сигнатуры публичного API не меняются.
- `session/set_mode` и `session/set_config_option` при сбое записи режима отвечают ошибкой, а не успехом; ход команды `/mode` заканчивается `failed`. Уведомление о новом режиме приходит до ответа.
- Строка `ModeChanged` убрана и из дельты активного change `add-interrupted-turn-resume`: он изменяет то же требование.
- Зависит от change `apply-agent-mode-atomically`: тот же код выбора агента.
- Документы: `doc/08-sessions-and-compaction.md`, `doc/10-observability-and-errors.md`, `doc/algorithms/{sessions,plan,settings}.md` пакета `codelab_agent_core`, `doc/02-session-bridge.md` пакета `codelab_agent_acp`, `agent-core/08-sessions.md`, `agent-core/12-observability-and-errors.md`.
