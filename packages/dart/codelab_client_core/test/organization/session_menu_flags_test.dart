// Признаки меню `canRename`/`canArchive`/`canDelete` у строки списка (задача
// 7.5 `[client]` change `add-session-management-actions`; D21; spec
// acp-client-kit «Признаки меню доступны для не загруженной строки»,
// «Признаки провайдера ложны без Ready»).
//
// Красные: у `SessionSummaryView` нет `canRename`/`canArchive`/`canDelete`, а
// `SessionView.canArchive` — константа `true`. Порядок кадров задаёт тест
// (`FakeAcpTransport`), без таймеров.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/kit_agent.dart';

const _withActions = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
  meta: {
    'codelab': {
      'sessionActions': {'version': 1},
    },
  },
);

const _withoutActions = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
);

const _page = ListSessionsResponse(
  sessions: [
    SessionInfo(sessionId: SessionId('sess-1'), cwd: '/work', title: 'Plan'),
    SessionInfo(sessionId: SessionId('sess-2'), cwd: '/work', title: 'Fix'),
  ],
);

void main() {
  late KitAgent agent;
  tearDown(() => agent.dispose());

  SessionSummaryView row(String id) =>
      agent.workspace.current.sessions.firstWhere((s) => s.id.value == id);

  Future<void> start(AgentCapabilities capabilities) async {
    agent = KitAgent(capabilities: capabilities);
    await agent.start(sessions: _page);
  }

  Future<void> dropConnection() async {
    agent.transport.fail(
      const AcpTransportException(
        code: AcpTransportErrorCode.closed,
        message: 'agent process exited',
      ),
    );
    await pumpEventQueue();
    expect(agent.workspace.current.connection, isA<ConnectionLost>());
  }

  test('a not-loaded row carries all three flags with the agreement', () async {
    await start(_withActions);

    expect(row('sess-1').status, SessionStatusView.notLoaded);
    expect(row('sess-1').canRename, isTrue);
    expect(row('sess-1').canArchive, isTrue);
    expect(row('sess-1').canDelete, isTrue);
  });

  test('an agent without the agreement: only archive on Ready', () async {
    await start(_withoutActions);

    expect(row('sess-1').canRename, isFalse);
    expect(row('sess-1').canDelete, isFalse);
    expect(row('sess-1').canArchive, isTrue);
  });

  test('the row flags equal the SessionView flags of the loaded session, '
      'busy turn included', () async {
    await start(_withActions);
    final handle = await agent.newSession('sess-3');

    void expectEqual() {
      final summary = row('sess-3');
      expect(summary.canRename, handle.current.canRename);
      expect(summary.canArchive, handle.current.canArchive);
      expect(summary.canDelete, handle.current.canDelete);
    }

    expectEqual();
    expect(row('sess-3').canDelete, isTrue);

    final turn = await agent.prompt(handle, 'go');
    expect(handle.current.canDelete, isFalse);
    expectEqual();
    expect(row('sess-3').status, SessionStatusView.running);

    agent.respond(turn.request, const {'stopReason': 'end_turn'});
    await turn.done;
    expectEqual();
    expect(row('sess-3').canDelete, isTrue);
  });

  test('without Ready all three flags are false, archive included (the '
      'provider requires Ready for a client-local archive too)', () async {
    await start(_withActions);
    final handle = await agent.newSession('sess-3');
    expect(handle.current.canArchive, isTrue);

    await dropConnection();

    for (final id in ['sess-1', 'sess-3']) {
      expect(row(id).canRename, isFalse, reason: id);
      expect(row(id).canArchive, isFalse, reason: id);
      expect(row(id).canDelete, isFalse, reason: id);
    }
    expect(handle.current.canRename, isFalse);
    expect(handle.current.canArchive, isFalse);
    expect(handle.current.canDelete, isFalse);
  });

  test('the flags are recomputed on a new connection generation', () async {
    await start(_withActions);
    expect(row('sess-1').canRename, isTrue);

    agent.restartAgent(capabilities: _withoutActions);
    final list = agent.next(sessionListMethod);
    final reconnecting = agent.workspace.reconnect();
    agent.respond(await list, _page.toJson());
    await reconnecting;

    expect(row('sess-1').canRename, isFalse);
    expect(row('sess-1').canDelete, isFalse);
    expect(row('sess-1').canArchive, isTrue);
  });
}
