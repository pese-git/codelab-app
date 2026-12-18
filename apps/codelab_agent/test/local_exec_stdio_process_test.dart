import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/agent_process.dart';
import 'support/local_exec.dart';
import 'support/skills_rig.dart';

/// Клиент без fs и terminal. Неожиданный запрос агента сразу роняет тест.
Future<List<Map>> run(Directory root, AgentProcess agent) async {
  final updates = <Map>[];
  Future<Map> call(int id, String method, Map<String, Object?> params) async {
    agent.sendJson({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    while (true) {
      final line = await agent.nextStdoutLine();
      if (line == null) fail(agent.stderrText);
      final msg = jsonDecode(line) as Map;
      if (msg.containsKey('method')) {
        expect(
          msg.containsKey('id'),
          isFalse,
          reason: 'unexpected request: $msg',
        );
        if (msg['method'] == 'session/update') {
          updates.add((msg['params'] as Map)['update'] as Map);
        }
      } else {
        expect(msg['id'], id);
        expect(msg['error'], isNull);
        return msg['result'] as Map;
      }
    }
  }

  await call(1, 'initialize', {'protocolVersion': 1});
  final session = await call(2, 'session/new', {
    'cwd': root.path,
    'mcpServers': <Object?>[],
  });
  final turn = await call(3, 'session/prompt', {
    'sessionId': session['sessionId'],
    'prompt': [
      {'type': 'text', 'text': 'go'},
    ],
  });
  expect(turn['stopReason'], 'end_turn');
  return updates
      .where(
        (u) =>
            u['sessionUpdate'] == 'tool_call_update' &&
            u['status'] == 'completed',
      )
      .toList();
}

void main() {
  test('stdio: read and exec without client capabilities', () async {
    final root = await workspace();
    File('${root.path}/a.txt').writeAsStringSync('marker');
    final agent = await startLocal(root, [
      callJson('r', 'read', {'path': 'a.txt'}),
      callJson('e', 'exec', {'command': readMarkerCommand}),
    ], ws: false);
    final updates = await run(root, agent);
    expect(updates.map((u) => u['toolCallId']), ['r', 'e']);
    for (final update in updates) {
      expect(jsonEncode(update['content']), contains('marker'));
    }
    await agent.closeStdin();
    expect(await agent.exitCode, 0);
  });

  test(
    'stdio EOF ends the agent and its background job within five seconds',
    () async {
      final root = await workspace();
      final agent = await startLocal(root, [
        callJson('e', 'exec', {
          'command': longCommand,
          'run_in_background': true,
        }),
      ], ws: false);
      final updates = await run(root, agent);
      expect(updates.single['toolCallId'], 'e');
      final parent = await runningPid(File('${root.path}/parent.pid'));
      final child = await runningPid(File('${root.path}/child.pid'));
      final timer = Stopwatch()..start();
      await agent.closeStdin();
      expect(await agent.exitCode.timeout(const Duration(seconds: 5)), 0);
      await expectGone([parent, child], timer);
    },
    skip: Platform.isWindows ? 'POSIX shell and ps' : false,
  );
}
