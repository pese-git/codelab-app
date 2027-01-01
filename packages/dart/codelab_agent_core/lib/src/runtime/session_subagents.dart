import '../agents/agent_definition.dart';
import '../compaction/estimate.dart';
import '../compaction/settings.dart';
import '../config/core_config.dart';
import '../host/services.dart';
import '../llm/model_ref.dart';
import '../loop/agent_events.dart';
import '../loop/turn_budget.dart';
import '../subagents/subagent_manager.dart';
import '../subagents/subagent_tool.dart';
import '../subagents/subagent_types.dart';
import '../tools/registry.dart';
import '../util/logger.dart';

/// Субагенты корневой сессии во время её сборки.
///
/// Почему: менеджер и инструмент `agent` нужны до агента и сессии, а родитель
/// и фабрика детей — только после них. Объект держит эту позднюю связь явно.
///
/// Как использовать: создаёт [registerSessionSubagents]; [parent] и
/// [createChild] один раз ставит `RootSessionBuilder.build` до выдачи сессии.
/// Менеджер читает их при запуске ребёнка, то есть позже.
final class SessionSubagents {
  SessionSubagents(this.manager, {required this.maxDepth});

  final SubagentManager manager;

  /// `subagents.max_depth` — снимок корня на всё его дерево (D46, п. 2).
  final int maxDepth;

  late final SubagentParent parent;
  late final ChildSessionFactory createChild;
}

/// Включает субагентов корневой сессии и регистрирует `agent` (change
/// `add-subagents-and-tasks`, D37, D36 Т5); `null` — они выключены.
///
/// Почему: решение принимается один раз при открытии корневой сессии, по
/// `subagents.enabled` её конфигурации; дальше схема `agent` не меняется (кэш
/// промпта).
///
/// Для чего: создаёт менеджер дерева и ставит `agent` в [registry] — копию
/// реестра сессии. [windowOk] на регистрацию не влияет, только на лог
/// `subagent.unavailable`.
///
/// Как использовать: зовёт `RootSessionBuilder.build` после `skill` и до MCP.
/// Родитель и фабрика дочерней сессии зависят от сессии, которой ещё нет: их
/// сборщик ставит в результат позже. [emit] и [ownBudget] зовутся только во
/// время хода, когда сессия уже есть.
SessionSubagents? registerSessionSubagents(
  ToolRegistry registry, {
  required AgentCoreServices services,
  required SessionId sessionId,
  required List<AgentDefinition> definitions,
  required ModelRef model,
  required bool windowOk,
  required int? contextWindowCap,
  required CoreConfig Function() settingsOf,
  required Logger logger,
  required Future<void> Function(AgentEvent event) emit,
  required TurnBudget Function() ownBudget,
}) {
  final subagentTypes = buildSubagentTypes(definitions, logger: logger);
  final subagentsOn = settingsOf().subagents.enabled;
  // `max_depth` — снимок корневой сессии на всё её дерево (D46, п. 2):
  // описание `agent` корня и наборы потомков не расходятся после
  // перезагрузки конфига.
  final rootMaxDepth = settingsOf().subagents.maxDepth;
  if (subagentsOn && !windowOk) {
    logger.log(
      LogLevel.info,
      'subagent.unavailable',
      fields: {
        'session_id': sessionId.value,
        'reason': 'context_window',
        'window': effectiveContextWindow(model, cap: contextWindowCap),
        'min_window': CompactionSettings.minSubagentContextWindow,
      },
    );
  }
  if (!subagentsOn) return null;
  final limits = settingsOf().subagents;
  late final SessionSubagents subagents;
  final manager = SubagentManager(
    tree: SubagentTree(limits: () => settingsOf().subagents),
    limits: () => settingsOf().subagents,
    emit: emit,
    create: (spec) => subagents.createChild(spec),
    clock: services.clock,
    logger: logger,
    sessionId: sessionId,
    ownBudget: ownBudget,
    parent: () => subagents.parent,
  );
  subagents = SessionSubagents(manager, maxDepth: rootMaxDepth);
  registry.register(
    SubagentTool(
      manager: manager,
      types: subagentTypes,
      ids: services.ids,
      limits: () => settingsOf().subagents,
      clock: services.clock,
      logger: logger,
      parentSessionId: sessionId,
      maxDepth: rootMaxDepth,
      maxConcurrent: limits.maxConcurrent,
    ),
  );
  return subagents;
}
