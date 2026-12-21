// Тесты организации сессий в `ClientWorkspace` (задачи 1.1 и 1.3 `[client]`
// change `add-session-management-actions`; spec acp-client-kit «Организация
// сессий клиента»; design.md D4, D7, D9).
//
// Красные: нет `ClientWorkspace(organization:)`, `setSessionPinned`,
// `isPinned`/`isArchived`/`isUnread` в `SessionView` и `SessionSummaryView`.
// Порядок кадров агента задаётся тестом, без таймеров.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

import '../support/kit_agent.dart';

const _withList = AgentCapabilities(
  loadSession: true,
  sessionCapabilities: SessionCapabilities(list: SessionListCapabilities()),
);

const _page = ListSessionsResponse(
  sessions: [
    SessionInfo(
      sessionId: SessionId('sess-2'),
      cwd: '/work',
      title: 'Fix tests',
      updatedAt: '2026-10-26T10:00:00Z',
    ),
    SessionInfo(sessionId: SessionId('sess-1'), cwd: '/work', title: 'Plan'),
  ],
);

void main() {
  late KitAgent agent;
  late InMemorySessionOrganizationStore store;

  setUp(() => store = InMemorySessionOrganizationStore());
  tearDown(() => agent.dispose());

  SessionSummaryView row(String id) =>
      agent.workspace.current.sessions.firstWhere((s) => s.id.value == id);

  group('pin', () {
    test('setSessionPinned pins a listed session and stores a snapshot '
        'under the profile identity', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);

      await agent.workspace.setSessionPinned(const SessionId('sess-2'), true);

      expect(row('sess-2').isPinned, isTrue);
      expect(row('sess-1').isPinned, isFalse);
      final saved = await store.load('agent');
      expect(saved.single.sessionId.value, 'sess-2');
      expect(saved.single.pinned, isTrue);
      expect(saved.single.snapshot?.title, 'Fix tests');
      expect(saved.single.snapshot?.cwd, '/work');
      expect(saved.single.snapshot?.updatedAt, DateTime.utc(2026, 10, 26, 10));
    });

    test('unpin removes the record when nothing else is kept', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);
      await agent.workspace.setSessionPinned(const SessionId('sess-2'), true);

      await agent.workspace.setSessionPinned(const SessionId('sess-2'), false);

      expect(row('sess-2').isPinned, isFalse);
      expect(await store.load('agent'), isEmpty);
    });

    test('a pinned session missing from the first page is shown as '
        'notLoaded from the snapshot after a restart', () async {
      await store.put(
        SessionOrganizationEntry(
          identity: 'agent',
          sessionId: const SessionId('sess-9'),
          pinned: true,
          snapshot: SessionRowSnapshot(
            title: 'Old pinned',
            cwd: '/work',
            updatedAt: DateTime.utc(2026, 9),
          ),
        ),
      );
      // Закреплённая в другом проекте и у другого агента в список не попадает.
      await store.put(
        SessionOrganizationEntry(
          identity: 'agent',
          sessionId: const SessionId('sess-8'),
          pinned: true,
          snapshot: const SessionRowSnapshot(title: 'Other', cwd: '/other'),
        ),
      );
      await store.put(
        const SessionOrganizationEntry(
          identity: 'another-agent',
          sessionId: SessionId('sess-7'),
          pinned: true,
          snapshot: SessionRowSnapshot(title: 'Foreign', cwd: '/work'),
        ),
      );
      agent = KitAgent(capabilities: _withList, organization: store);

      await agent.start(sessions: _page);

      final ids = agent.workspace.current.sessions.map((s) => s.id.value);
      expect(ids, containsAll(['sess-9', 'sess-2', 'sess-1']));
      expect(ids, isNot(contains('sess-8')));
      expect(ids, isNot(contains('sess-7')));
      final pinned = row('sess-9');
      expect(pinned.status, SessionStatusView.notLoaded);
      expect(pinned.isPinned, isTrue);
      expect(pinned.title, 'Old pinned');
      expect(pinned.cwd, '/work');
      expect(pinned.updatedAt, DateTime.utc(2026, 9));
    });

    test('a pinned session present in the list is not duplicated by its '
        'snapshot', () async {
      await store.put(
        const SessionOrganizationEntry(
          identity: 'agent',
          sessionId: SessionId('sess-2'),
          pinned: true,
          snapshot: SessionRowSnapshot(title: 'Stale', cwd: '/work'),
        ),
      );
      agent = KitAgent(capabilities: _withList, organization: store);

      await agent.start(sessions: _page);

      final matches = agent.workspace.current.sessions.where(
        (s) => s.id.value == 'sess-2',
      );
      expect(matches, hasLength(1));
      expect(matches.single.title, 'Fix tests');
      expect(matches.single.isPinned, isTrue);
    });

    test('isPinned of an open session survives later session updates and '
        'the snapshot follows the title', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);
      final handle = await agent.newSession('sess-1');
      await agent.workspace.setSessionPinned(const SessionId('sess-1'), true);
      expect(handle.current.isPinned, isTrue);

      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        'title': 'Renamed',
      });
      await pumpEventQueue();

      expect(handle.current.isPinned, isTrue);
      expect(row('sess-1').isPinned, isTrue);
      expect(row('sess-1').title, 'Renamed');
      expect((await store.load('agent')).single.snapshot?.title, 'Renamed');
    });

    test('pinning an unknown session is rejected', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);

      expect(
        agent.workspace.setSessionPinned(const SessionId('nope'), true),
        throwsA(isA<ClientWorkspaceException>()),
      );
    });
  });

  group('archivedLocal (agent without sessionActions)', () {
    test('isArchived comes from archivedLocal in rows and views', () async {
      await store.put(
        const SessionOrganizationEntry(
          identity: 'agent',
          sessionId: SessionId('sess-1'),
          archivedLocal: true,
        ),
      );
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);

      expect(row('sess-1').isArchived, isTrue);
      expect(row('sess-2').isArchived, isFalse);
      final handle = await agent.newSession('sess-1');
      expect(handle.current.isArchived, isTrue);
    });
  });

  group('isUnread (derived, not persisted, D9)', () {
    Future<void> finishTurn(SessionHandle session) async {
      final turn = await agent.prompt(session, 'go');
      agent.respond(turn.request, const {'stopReason': 'end_turn'});
      await turn.done;
    }

    test('a background turn that finishes marks the session unread; '
        'activation clears it', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);
      final first = await agent.newSession('sess-1');
      await agent.newSession('sess-2'); // активной стала sess-2

      await finishTurn(first);
      await pumpEventQueue();

      expect(first.current.isUnread, isTrue);
      expect(row('sess-1').isUnread, isTrue);
      expect(row('sess-2').isUnread, isFalse);

      agent.workspace.activate(const SessionId('sess-1'));

      expect(first.current.isUnread, isFalse);
      expect(row('sess-1').isUnread, isFalse);
      // Не персистится: хранилище ничего не получило.
      expect(await store.load('agent'), isEmpty);
    });

    test('the active session never becomes unread', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);
      final only = await agent.newSession('sess-1');

      await finishTurn(only);
      await pumpEventQueue();

      expect(only.current.isUnread, isFalse);
      expect(row('sess-1').isUnread, isFalse);
    });

    test('a new pending approval of a background session marks it '
        'unread', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);
      final first = await agent.newSession('sess-1');
      await agent.newSession('sess-2');
      final turn = await agent.prompt(first, 'run');

      agent.requestPermission(id: 91, sessionId: 'sess-1', toolCallId: 'c-1');
      await pumpEventQueue();

      expect(first.current.pendingApprovals, isNotEmpty);
      expect(first.current.isUnread, isTrue);
      expect(row('sess-1').isUnread, isTrue);
      agent.respond(turn.request, const {'stopReason': 'cancelled'});
      await turn.done;
    });

    test('a fresh workspace starts with everything read', () async {
      agent = KitAgent(capabilities: _withList, organization: store);
      await agent.start(sessions: _page);

      expect(agent.workspace.current.sessions.any((s) => s.isUnread), isFalse);
    });
  });
}
