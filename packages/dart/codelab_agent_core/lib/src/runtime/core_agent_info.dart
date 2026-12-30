import '../session/records.dart';

/// Кто пишет журналы этого ядра (поле `agent` заголовка, §8.2.1).
const coreAgentVersion = '0.1.1';

/// То же вместе с именем: значение поля `agent` заголовка корневых и дочерних
/// сессий.
const coreAgentInfo = AgentInfo(
  name: 'codelab-agent',
  version: coreAgentVersion,
);
