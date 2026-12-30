import '../agents/agent_definition.dart';
import '../host/host_profile.dart';
import '../host/services.dart';
import '../mcp/mcp_connector.dart';
import '../mcp/mcp_tool_name.dart';
import '../permissions/modes.dart';
import '../project/project_context.dart';
import '../prompts/compose.dart';
import '../skills/skill_catalog.dart';
import '../skills/skills_config.dart' show defaultSkillsCatalogMaxChars;
import '../tools/registry.dart';
import '../tools/tasks/task_list.dart';
import 'session_mcp_servers.dart';

/// Системный промпт сессии (§11.5): собирается при создании и загрузке
/// сессии и при смене режима; дата — по часам хоста.
///
/// Почему отдельная функция: корневая и дочерняя сессии обязаны описывать
/// инструменты и MCP-серверы по одному правилу — только то, что модель видит.
///
/// Для чего: собирает [PromptInputs] из реестра, серверов и снимков сессии;
/// сам текст строит [composeSystemPrompt].
///
/// Как использовать: корень зовёт `RootSessionBuilder.build` ([agent] —
/// выбранный агент), потомка — `ChildSessionBuilder` ([subagent] — тип и пункт
/// задач).
String composeSessionPrompt({
  required AgentCoreServices services,
  required HostProfile profile,
  required String cwd,
  required ModeId mode,
  required ToolRegistry registry,
  required SessionMcpServers mcp,
  required ProjectContext? projectContext,
  AgentDefinition? agent,
  SkillCatalog? skills,
  int skillsCatalogMaxChars = defaultSkillsCatalogMaxChars,
  ({String name, String body, TaskItem? task})? subagent,
}) {
  // Инструменты вне набора агента не входят в промпт: секции инструментов
  // и строки MCP-серверов описывают то, что модель реально видит (PR-6,
  // D11).
  final visible = [
    for (final tool in registry.tools)
      if (agent?.allowsTool(tool.name) ?? true) tool.name,
  ];
  return composeSystemPrompt(
    PromptInputs(
      cwd: cwd,
      platform: services.platform,
      today: services.clock.now(),
      mode: mode,
      profile: profile,
      toolNames: visible.toSet(),
      mcpServers: agent?.tools == null && subagent == null
          ? mcp.summaries
          : [
              for (final server in mcp.summaries)
                McpServerSummary(
                  name: server.name,
                  toolCount: visible
                      .where((n) => n.startsWith(mcpServerPrefix(server.name)))
                      .length,
                ),
            ],
      projectContext: projectContext,
      agentProfile: agent == null
          ? null
          : (name: agent.name, body: agent.prompt),
      subagent: subagent,
      skills: skills?.modelVisible ?? const [],
      skillsCatalogMaxChars: skillsCatalogMaxChars,
    ),
  );
}
