import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../mcp/fake_mcp_connector.dart';
import '../permissions/fake_gate.dart';
import '../session/journal_lines.dart';
import '../tools/fake_tools.dart';

/// Инструмент, чей `present()` падает: заголовок не должен сорвать открытие.
final class _BrokenTitleTool extends AgentTool {
  _BrokenTitleTool(this._inner);

  final FakeTool _inner;

  @override
  String get name => _inner.name;
  @override
  String get description => _inner.description;
  @override
  Map<String, Object?> get parameters => _inner.parameters;
  @override
  ToolTier get tier => _inner.tier;
  @override
  ToolKind get kind => _inner.kind;
  @override
  ContentTrust outputTrust(Map<String, Object?> args) =>
      _inner.outputTrust(args);

  @override
  Future<ToolPresentation> present(
    Map<String, Object?> args,
    ToolContext ctx,
  ) => throw StateError('broken title');

  @override
  Future<ToolExecutionResult> execute(
    Map<String, Object?> args,
    ToolContext ctx,
  ) => _inner.execute(args, ctx);
}

/// Заголовки прерванных вызовов в записях, которые `loadSession` дописывает
/// после сбоя (agent-sessions, SES-10).
///
/// Почему отдельно: `heal_interrupted_test.dart` проверяет чистую функцию с
/// готовыми заголовками; откуда их берёт сессия, он не видит.
void main() {
  test('заголовок даёт инструмент; без него или при сбое — имя', () async {
    const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');
    final store = MemorySessionStore()
      ..putText(
        id,
        journal([
          header(cwd: '/proj'),
          user('u1', null),
          answer(
            'a1',
            'u1',
            calls: [
              ('c1', 'write', {'path': 'a.txt', 'content': 'x'}),
              ('c2', 'gone', <String, Object?>{}),
              ('c3', 'mcp__a__t', <String, Object?>{}),
            ],
          ),
        ]),
      );
    final tool = _BrokenTitleTool(FakeTool('mcp__a__t', kind: ToolKind.fetch));
    final h = CoreHarness.build(
      baseEnv: MemoryExecutionEnv(cwd: '/proj'),
      narrow: noExec,
      gate: FakeGate(),
      steps: const [],
      sessions: store,
      mcp: FakeMcpConnector(toolsOf: (_) => [tool]),
    );

    await h.core.runtime.loadSession(
      id,
      const SessionHostPorts(),
      mcpServers: const [
        McpStdioServerConfig(name: 'a', command: '/usr/bin/a'),
      ],
    );

    final healed = [
      for (final line in const LineSplitter().convert(store.textOf(id)!))
        if (jsonDecode(line) case {
          'outcome': 'interrupted',
          'toolMeta': final Map<String, Object?> meta,
        })
          (meta['title'], meta['kind']),
    ];
    expect(healed, [
      ('Write a.txt', 'edit'),
      ('gone', 'other'),
      ('mcp__a__t', 'fetch'),
    ]);
  });
}
