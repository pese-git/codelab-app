import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:test/test.dart';

import 'support/acp_peer.dart';
import 'support/client_acp_peer.dart';
import 'support/local_exec.dart';
import 'support/skills_rig.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await workspace();
  });

  test(
    'WS: advertised fs and terminal are unused, tools run in the session cwd',
    () async {
      final agent = await startLocal(root, [
        callJson('w', 'write', {'path': 'a.txt', 'content': 'local-marker'}),
        callJson('r', 'read', {'path': 'a.txt'}),
        callJson('e', 'exec', {'command': readMarkerCommand}),
      ]);
      final peer = ClientAcpPeer(await connectLocal(agent));
      addTearDown(peer.dispose);
      final id = await peer.openSession(root.path);
      expect(await peer.prompt(id, 'go'), 'end_turn');
      expect(peer.requestMethods, isEmpty);
      expect(File('${root.path}/a.txt').readAsStringSync(), 'local-marker');
      for (final call in ['w', 'r', 'e']) {
        final update = peer.updates.singleWhere(
          (u) =>
              u['sessionUpdate'] == 'tool_call_update' &&
              u['toolCallId'] == call &&
              u['status'] == 'completed',
        );
        if (call != 'w') {
          expect(jsonEncode(update['content']), contains('local-marker'));
        }
      }
    },
  );

  for (final decision in ['reject_once', 'allow_once']) {
    test('WS: standard exec waits for $decision from the client', () async {
      final output = File('${root.path}/ran');
      final agent = await startLocal(root, [
        callJson('exec1', 'exec', {'command': 'echo yes > ran'}),
      ], mode: 'standard');
      final peer = ClientAcpPeer(await connectLocal(agent));
      addTearDown(peer.dispose);
      var ranBeforeAnswer = false;
      peer.handlers[permission] = (request) {
        ranBeforeAnswer = output.existsSync();
        return choose(request, decision);
      };
      final id = await peer.openSession(root.path);
      await peer.prompt(id, 'go');
      expect(peer.requestMethods, [permission]);
      final question = peer.paramsOf(permission).single;
      expect(question['sessionId'], id);
      expect(question['toolCall'], containsPair('toolCallId', 'exec1'));
      expect(ranBeforeAnswer, isFalse);
      expect(output.existsSync(), decision == 'allow_once');
    });
  }

  test('WS: startup warning, listing, search, MCP and cwd boundary', () async {
    final agent = await startLocal(root, []);
    final peer = AcpPeer(await connectLocal(agent));
    addTearDown(peer.dispose);
    final init = await peer.call('initialize', {'protocolVersion': 1});
    final caps = init['agentCapabilities']! as Map;
    expect(caps['mcpCapabilities'], containsPair('http', true));
    final denied = await peer.send('session/new', {
      'cwd': root.parent.path,
      'mcpServers': <Object?>[],
    });
    expect(denied.error?.code, -32602);
    expect(
      denied.error?.data,
      containsPair(
        'codelab',
        containsPair('reason', 'cwdOutsideWorkspaceRoots'),
      ),
    );
    await peer.newSession(root.path);
    final lines = agent.stderrText.split('\n');
    final warning = lines.singleWhere((l) => l.contains('serve.local_exec'));
    expect(
      warning,
      allOf(
        contains('transport: ws'),
        contains('workspace_roots'),
        contains(root.path),
      ),
    );
    expect(agent.stderrText, isNot(contains(testToken)));
    expect(agent.stderrText, isNot(contains('project_files.skipped')));
    final plan = lines.singleWhere((l) => l.contains('host.plan'));
    expect(
      plan,
      allOf(
        contains('ls'),
        contains('search'),
        isNot(contains('fileListing:')),
        isNot(contains('mcp:')),
      ),
    );
  });

  test(
    'WS disconnect ends foreground exec and its child within five seconds',
    () async {
      final agent = await startLocal(root, [
        callJson('e', 'exec', {'command': longCommand}),
      ]);
      final transport = await connectLocal(agent);
      final peer = ClientAcpPeer(transport);
      addTearDown(peer.dispose);
      final id = await peer.openSession(root.path);
      // Ответ на этот запрос после разрыва не придёт.
      await transport.send(
        JsonRpcMessage.request(
          id: JsonRpcId.integer(100),
          method: 'session/prompt',
          params: {
            'sessionId': id,
            'prompt': [
              {'type': 'text', 'text': 'run'},
            ],
          },
        ),
      );
      final parent = await runningPid(File('${root.path}/parent.pid'));
      final child = await runningPid(File('${root.path}/child.pid'));
      final timer = Stopwatch()..start();
      await transport.close();
      await expectGone([parent, child], timer);
    },
    skip: Platform.isWindows ? 'POSIX shell and ps' : false,
  );
}
