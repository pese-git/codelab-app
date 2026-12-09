// Архив активной сессии снимает активную (change
// `add-session-management-actions`; spec acp-client-kit «Архив активной
// сессии снимает активную»; AGENTS.md клиента §8).
//
// Почему: хост раньше сам показывал стартовый экран, а `activeSessionId` в
// состоянии kit оставался, и `WorkspaceRestorer.observe` писал архивную
// сессию активной в снимок — после перезапуска она возвращалась.

import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/kit_agent.dart';

const _caps = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
  meta: {
    'codelab': {
      'sessionActions': {'version': 1},
    },
  },
);

void main() {
  late InMemoryWorkspaceSnapshotStore store;
  late KitAgent agent;
  tearDown(() => agent.dispose());

  String? savedActive() {
    final window = (jsonDecode(store.value!) as Map)['windows']['main'] as Map;
    return window['activeSessionId'] as String?;
  }

  Future<void> archive(String id, bool archived) async {
    final done = agent.workspace.archiveSession(SessionId(id), archived);
    await pumpEventQueue();
    final request = agent.transport.sentMessages
        .whereType<JsonRpcRequest>()
        .lastWhere((r) => r.method == '_codelab/session/archive');
    agent.respond(request, const <String, Object?>{});
    await done;
    await agent.workspace.flushSnapshot();
  }

  Future<void> startWithTwo() async {
    store = InMemoryWorkspaceSnapshotStore(
      jsonEncode({
        'version': 1,
        'windows': {
          'main': {
            'projectDirectory': '/work',
            'activeSessionId': null,
            'openSessions': <Object?>[],
          },
        },
      }),
    );
    agent = KitAgent(capabilities: _caps, snapshots: store);
    await agent.workspace.restoreProject();
    await agent.start(sessions: const ListSessionsResponse(sessions: []));
    await agent.newSession('sess-1');
    await agent.newSession('sess-2');
    agent.workspace.activate(const SessionId('sess-1'));
    await agent.workspace.flushSnapshot();
    expect(savedActive(), 'sess-1');
  }

  test('archiving the active session clears activeSessionId and the '
      'snapshot', () async {
    await startWithTwo();

    await archive('sess-1', true);

    expect(agent.workspace.current.activeSessionId, isNull);
    expect(savedActive(), isNull);
  });

  test('archiving a non-active session keeps the active one', () async {
    await startWithTwo();

    await archive('sess-2', true);

    expect(agent.workspace.current.activeSessionId?.value, 'sess-1');
    expect(savedActive(), 'sess-1');
  });

  test('unarchive does not change the active session', () async {
    await startWithTwo();
    await archive('sess-2', true);

    await archive('sess-2', false);

    expect(agent.workspace.current.activeSessionId?.value, 'sess-1');
  });

  test('unarchive does not activate when nothing is active', () async {
    await startWithTwo();
    await archive('sess-1', true);
    expect(agent.workspace.current.activeSessionId, isNull);

    await archive('sess-1', false);

    expect(agent.workspace.current.activeSessionId, isNull);
  });
}
