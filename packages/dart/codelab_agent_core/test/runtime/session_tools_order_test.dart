import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart' show inMemoryJournal, textStep;
import '../mcp/fake_mcp_connector.dart';
import '../permissions/fake_gate.dart';
import '../skills/skills_support.dart';
import '../support/models.dart';
import '../support/spawning_env.dart';
import '../tools/fake_tools.dart';

/// Порядок схем инструментов корневой сессии, когда включено всё сразу:
/// навыки, фоновые команды, субагенты и MCP.
///
/// Почему: схемы идут в начале запроса и входят в кэш промпта, поэтому
/// перестановка регистраций при сборке сессии (`RootSessionBuilder.build`)
/// видна провайдеру, хотя набор инструментов прежний. Соседние тесты
/// проверяют каждую часть отдельно и такую перестановку не заметят.
void main() {
  test('базовые, skill, фон, agent, затем MCP; read и exec остаются на своих '
      'местах', () async {
    final contexts = <LlmContext>[];
    final clock = FakeClock();
    final model = ScriptedStreamFunction.fromJson({
      'steps': [textStep('ok')],
    }, clock: clock);
    final core = buildAgentCore(
      profile: HostProfile.of('agent-serve').narrowed(inMemoryJournal),
      services: AgentCoreServices(
        baseEnv: SpawningEnv(),
        gate: FakeGate(),
        logger: RecordingLogger(clock: clock),
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: MemorySessionStore(),
        hostFiles: MemoryExecutionEnv(cwd: '/'),
        skillFiles: FakeSkillPort()
          ..files = SkillFiles(
            skills: [
              skillFile(
                'notes',
                frontmatter: {'name': 'notes', 'description': 'About notes.'},
                root: '/home/.codelab/skills',
              ),
            ],
          ),
        mcp: FakeMcpConnector(toolsOf: (_) => [FakeTool('mcp__fake__echo')]),
      ),
      config: CoreConfig(defaultModel: subagentTestModel),
      streamFunction: (ref, context, {cancel}) {
        contexts.add(context);
        return model.call(ref, context, cancel: cancel);
      },
    );
    addTearDown(core.runtime.dispose);
    final session = await core.runtime.createSession(
      SessionSpec(
        cwd: '/proj',
        mcpServers: [McpStdioServerConfig(name: 'fake', command: '/bin/fake')],
      ),
    );

    await session.prompt([const TextContent('hi')]);

    expect(
      [for (final tool in contexts.single.tools) tool.name],
      [
        ...core.plan.toolNames,
        'skill',
        'job_output',
        'job_kill',
        'agent',
        'mcp__fake__echo',
      ],
    );
    expect(core.plan.toolNames, containsAll(['read', 'exec']));
    final exec = contexts.single.tools.singleWhere((t) => t.name == 'exec');
    expect(
      exec.parameters['properties'],
      containsPair('run_in_background', anything),
      reason: 'exec заменён вариантом с фоном на прежнем месте',
    );
  });
}
