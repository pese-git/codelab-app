import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../mcp/fake_mcp_connector.dart';
import '../permissions/fake_gate.dart';
import '../tools/fake_tools.dart';

/// Ручное действие над MCP-сервером через порт состояния
/// (`McpStatusPort.reconnect`; design.md change
/// `add-config-writer-and-reload`, D11): общая очередь с заменой набора,
/// граница шага во время хода и сбой, который не выходит наружу.
///
/// Почему отдельно: `set_mcp_servers_test.dart` проверяет замену набора, а
/// `builtin_commands_test.dart` — тексты и отмену команд `/mcp`; что делает с
/// инструментами модели само действие, они не проверяют.
void main() {
  const base = [
    'read',
    'write',
    'edit',
    'task_create',
    'task_update',
    'task_list',
    'task_get',
    'ls',
    'search',
    'agent',
  ];
  const server = McpStdioServerConfig(name: 'a', command: '/usr/bin/a');

  FakeTool tool(String name, {Future<void> Function()? wait}) => FakeTool(
    name,
    tier: ToolTier.exec,
    onExecute: (_, _) async {
      await wait?.call();
      return const ToolExecutionResult([TextContent('done')]);
    },
  );

  CoreHarness harness(FakeMcpConnector mcp, List<Map<String, Object?>> steps) =>
      CoreHarness.build(
        baseEnv: MemoryExecutionEnv(cwd: '/proj'),
        narrow: noExec,
        gate: FakeGate(),
        steps: steps,
        mcp: mcp,
      );

  Future<AgentSession> open(CoreHarness h) => h.core.runtime.createSession(
    SessionSpec(cwd: '/proj', mcpServers: const [server]),
  );

  test('после действия между ходами следующий ход видит новый набор', () async {
    final mcp = FakeMcpConnector(toolsOf: (_) => [tool('mcp__a__old')]);
    final h = harness(mcp, [
      {
        ...textStep('ok'),
        'expect': {
          'tools': [...base, 'mcp__a__new'],
        },
      },
    ]);
    final session = await open(h);
    final tools = mcp.sessions.single;
    tools.onReconnect = (_) async => tools.tools = [tool('mcp__a__new')];

    await h.core.runtime.mcpStatus(session.id)!.reconnect('a');
    await session.prompt([const TextContent('hi')]);

    expect(tools.reconnected, ['a']);
    h.model.verify();
  });

  test('во время хода набор меняется на границе шага', () async {
    final release = Completer<void>();
    final mcp = FakeMcpConnector(
      toolsOf: (_) => [tool('mcp__a__old', wait: () => release.future)],
    );
    final h = harness(mcp, [
      {
        'reply': [
          {
            'toolCall': {
              'id': 'c1',
              'name': 'mcp__a__old',
              'arguments': <String, Object?>{},
            },
          },
        ],
        'expect': {
          'tools': [...base, 'mcp__a__old'],
        },
      },
      {
        ...textStep('ok'),
        'expect': {
          'tools': [...base, 'mcp__a__new'],
        },
      },
    ]);
    final session = await open(h);
    final tools = mcp.sessions.single;
    tools.onReconnect = (_) async => tools.tools = [tool('mcp__a__new')];
    final turn = session.prompt([const TextContent('go')]);
    await pumpEventQueue();

    await h.core.runtime.mcpStatus(session.id)!.reconnect('a');
    release.complete();
    await turn;

    h.model.verify();
  });

  test('действие ждёт идущую замену набора', () async {
    final mcp = FakeMcpConnector(toolsOf: (_) => [tool('mcp__a__t')]);
    final h = harness(mcp, const []);
    final session = await open(h);
    final tools = mcp.sessions.single;
    final gate = tools.replaceGate = Completer<void>();

    final replaced = session.setMcpServers(const [server]);
    final reconnected = h.core.runtime.mcpStatus(session.id)!.reconnect('a');
    await pumpEventQueue();
    expect(tools.replaced, hasLength(1));
    expect(tools.reconnected, isEmpty);

    gate.complete();
    await Future.wait([replaced, reconnected]);
    expect(tools.reconnected, ['a']);
  });

  test('сбой действия — запись в лог без текста ошибки', () async {
    final mcp = FakeMcpConnector(toolsOf: (_) => [tool('mcp__a__t')]);
    final h = harness(mcp, const []);
    final session = await open(h);
    mcp.sessions.single.onReconnect = (_) async =>
        throw StateError('token sk-secret');

    await h.core.runtime.mcpStatus(session.id)!.reconnect('a');

    final record = h.logger.eventsOf('mcp.server.failed').single;
    final fields = record.fields;
    expect(fields['session_id'], session.id.value);
    expect(fields['server'], 'a');
    expect(fields['action'], 'reconnect');
    expect(fields['reason'], 'MCP action failed: StateError');
    expect(record.error, 'StateError');
    expect('$record', isNot(contains('sk-secret')));
  });
}
