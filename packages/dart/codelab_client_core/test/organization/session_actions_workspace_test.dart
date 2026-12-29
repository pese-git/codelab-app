// Переименование, архивирование и удаление сессии через kit (задача 7.3
// `[client]` change `add-session-management-actions`; spec acp-client-kit
// «Переименование, архивирование и удаление сессии через kit», «Организация
// сессий клиента»; design.md D2, D4, D12, D14, D16, D17).
//
// Красные: нет `ClientWorkspace.renameSession`/`archiveSession`/
// `deleteSession`, `SessionView.canRename`/`canArchive`/`canDelete`.
// Порядок кадров агента задаёт тест (`FakeAcpTransport`), без таймеров.
//
// Допущения, которых spec не фиксирует:
//   * `session_info_update` БЕЗ ключа `archived` признак не меняет (агент шлёт
//     title-only апдейты без него), а у элемента `session/list` нет ключа —
//     значит `false`;
//   * ошибка агента `-32602`/`sessionBusy` приходит вызывающему как
//     `SessionActionException` (`isBusy`), а недоступность по согласованию —
//     как `ClientWorkspaceException` без кадра.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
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
    SessionInfo(sessionId: SessionId('sess-2'), cwd: '/work', title: 'Fix'),
    SessionInfo(sessionId: SessionId('sess-1'), cwd: '/work', title: 'Plan'),
  ],
);

/// Последний отправленный запрос метода [method]: действие уже начато, и
/// подписка `agent.next` на поток пропустила бы кадр. Ждёт, пока кадр уйдёт.
Future<JsonRpcRequest> _sent(KitAgent agent, String method) async {
  await pumpEventQueue();
  return agent.transport.sentMessages.whereType<JsonRpcRequest>().lastWhere(
    (request) => request.method == method,
  );
}

void main() {
  late KitAgent agent;
  late InMemorySessionOrganizationStore store;

  setUp(() => store = InMemorySessionOrganizationStore());
  tearDown(() => agent.dispose());

  SessionSummaryView row(String id) =>
      agent.workspace.current.sessions.firstWhere((s) => s.id.value == id);
  bool hasRow(String id) =>
      agent.workspace.current.sessions.any((s) => s.id.value == id);
  Iterable<String> sentMethods() => agent.transport.sentMessages
      .whereType<JsonRpcRequest>()
      .map((request) => request.method);

  Future<void> start(
    AgentCapabilities capabilities, {
    ListSessionsResponse sessions = _page,
  }) async {
    agent = KitAgent(capabilities: capabilities, organization: store);
    await agent.start(sessions: sessions);
  }

  group('rename', () {
    test('a not-loaded session is renamed by id: no session/load, not '
        'active, the title comes from the list row', () async {
      await start(_withActions);

      final done = agent.workspace.renameSession(
        const SessionId('sess-1'),
        'Spike',
      );
      final request = await _sent(agent, '_codelab/session/rename');
      expect(request.params, {
        'sessionId': 'sess-1',
        'cwd': '/work',
        'title': 'Spike',
      });
      agent.respond(request, const <String, Object?>{});
      await done;

      expect(row('sess-1').title, 'Spike');
      expect(row('sess-1').status, SessionStatusView.notLoaded);
      expect(agent.workspace.current.activeSessionId, isNull);
      expect(sentMethods(), isNot(contains(sessionLoadMethod)));
    });

    test('an open session takes the title from session_info_update, not '
        'from a second source', () async {
      await start(_withActions);
      await agent.newSession('sess-1');

      final done = agent.workspace.renameSession(
        const SessionId('sess-1'),
        'Fix reconnect race',
      );
      final request = await _sent(agent, '_codelab/session/rename');
      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        'title': 'Fix reconnect race',
      });
      agent.respond(request, const <String, Object?>{});
      await done;

      expect(row('sess-1').title, 'Fix reconnect race');
    });

    test('an empty title is not sent', () async {
      await start(_withActions);

      await expectLater(
        agent.workspace.renameSession(const SessionId('sess-1'), '   '),
        throwsA(isA<ClientWorkspaceException>()),
      );
      expect(sentMethods(), isNot(contains('_codelab/session/rename')));
    });

    test('without the agreement: a typed error and no frame', () async {
      await start(_withoutActions);

      await expectLater(
        agent.workspace.renameSession(const SessionId('sess-1'), 'x'),
        throwsA(isA<ClientWorkspaceException>()),
      );
      expect(sentMethods(), isNot(contains('_codelab/session/rename')));
      expect(row('sess-1').title, 'Plan');
    });

    test('an unknown session is rejected before the agent', () async {
      await start(_withActions);

      await expectLater(
        agent.workspace.renameSession(const SessionId('nope'), 'x'),
        throwsA(isA<ClientWorkspaceException>()),
      );
      expect(sentMethods(), isNot(contains('_codelab/session/rename')));
    });
  });

  group('archive', () {
    test('with the agreement it goes to the agent by id and isArchived '
        'comes from the agent flag, not from the client store', () async {
      await start(_withActions);

      final done = agent.workspace.archiveSession(
        const SessionId('sess-1'),
        true,
      );
      final request = await _sent(agent, '_codelab/session/archive');
      expect(request.params, {
        'sessionId': 'sess-1',
        'cwd': '/work',
        'archived': true,
      });
      agent.respond(request, const <String, Object?>{});
      await done;

      expect(row('sess-1').isArchived, isTrue);
      expect(row('sess-2').isArchived, isFalse);
      expect(sentMethods(), isNot(contains(sessionLoadMethod)));
      expect(await store.load('agent'), isEmpty);
    });

    test('session_info_update with archived updates an open session; a '
        'title-only update keeps it', () async {
      await start(_withActions);
      final handle = await agent.newSession('sess-1');

      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        '_meta': {
          'codelab': {'archived': true},
        },
      });
      expect(handle.current.isArchived, isTrue);
      expect(row('sess-1').isArchived, isTrue);

      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        'title': 'Renamed',
      });
      expect(handle.current.isArchived, isTrue);

      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        '_meta': {
          'codelab': {'archived': false},
        },
      });
      expect(handle.current.isArchived, isFalse);
    });

    test('session/list: archived from _meta.codelab, a missing key is '
        'false', () async {
      await start(
        _withActions,
        sessions: const ListSessionsResponse(
          sessions: [
            SessionInfo(
              sessionId: SessionId('sess-2'),
              cwd: '/work',
              meta: {
                'codelab': {'archived': true},
              },
            ),
            SessionInfo(sessionId: SessionId('sess-1'), cwd: '/work'),
          ],
        ),
      );

      expect(row('sess-2').isArchived, isTrue);
      expect(row('sess-1').isArchived, isFalse);
    });

    test('a late page does not roll back an archive set by an update '
        '(§9)', () async {
      await start(
        _withActions,
        sessions: const ListSessionsResponse(
          sessions: [SessionInfo(sessionId: SessionId('sess-1'), cwd: '/work')],
          nextCursor: 'c1',
        ),
      );
      final handle = await agent.newSession('sess-1');
      final pageRequest = agent.next(sessionListMethod);
      final more = agent.workspace.loadMoreSessions();
      final request = await pageRequest;

      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        '_meta': {
          'codelab': {'archived': true},
        },
      });
      // Страница отправлена до апдейта и несёт прежнее состояние.
      agent.respond(request, {
        'sessions': [
          {
            'sessionId': 'sess-1',
            'cwd': '/work',
            '_meta': {
              'codelab': {'archived': false},
            },
          },
        ],
      });
      await more;

      expect(handle.current.isArchived, isTrue);
      expect(row('sess-1').isArchived, isTrue);
    });

    test('without the agreement it degrades to archivedLocal: no frame, '
        'persisted per profile; unarchive clears it', () async {
      await start(_withoutActions);

      await agent.workspace.archiveSession(const SessionId('sess-1'), true);

      expect(sentMethods(), isNot(contains('_codelab/session/archive')));
      expect(row('sess-1').isArchived, isTrue);
      final saved = await store.load('agent');
      expect(saved.single.sessionId.value, 'sess-1');
      expect(saved.single.archivedLocal, isTrue);

      await agent.workspace.archiveSession(const SessionId('sess-1'), false);

      expect(row('sess-1').isArchived, isFalse);
      expect(await store.load('agent'), isEmpty);
    });

    test('with the agreement a stale archivedLocal is ignored', () async {
      await store.put(
        const SessionOrganizationEntry(
          identity: 'agent',
          sessionId: SessionId('sess-1'),
          archivedLocal: true,
        ),
      );
      await start(_withActions);

      expect(row('sess-1').isArchived, isFalse);
    });
  });

  group('connection without Ready (§9, D3)', () {
    // Обрыв соединения: возможности агента неизвестны «сейчас», но не
    // изменились — признак архива агента сохраняется, а действие
    // пользователя не уходит в client-local `archivedLocal`, которое после
    // возврата к агенту с расширением молча пропало бы.
    Future<void> archiveThenDrop() async {
      await start(_withActions);
      final done = agent.workspace.archiveSession(
        const SessionId('sess-1'),
        true,
      );
      agent.respond(
        await _sent(agent, '_codelab/session/archive'),
        const <String, Object?>{},
      );
      await done;
      agent.transport.fail(
        const AcpTransportException(
          code: AcpTransportErrorCode.closed,
          message: 'agent process exited',
        ),
      );
      await pumpEventQueue();
      expect(agent.workspace.current.connection, isA<ConnectionLost>());
    }

    test('an agent archive survives the lost connection', () async {
      await archiveThenDrop();

      // Любая публикация пересчитывает строки.
      await agent.workspace.setSessionPinned(const SessionId('sess-2'), true);

      expect(row('sess-1').isArchived, isTrue);
    });

    test('archive without a connection is refused and does not write '
        'archivedLocal', () async {
      await archiveThenDrop();

      await expectLater(
        agent.workspace.archiveSession(const SessionId('sess-2'), true),
        throwsA(isA<ClientWorkspaceException>()),
      );
      expect(await store.load('agent'), isEmpty);
    });

    test('canRename is false while the connection is lost', () async {
      await start(_withActions);
      final handle = await agent.newSession('sess-1');
      expect(handle.current.canRename, isTrue);
      agent.transport.fail(
        const AcpTransportException(
          code: AcpTransportErrorCode.closed,
          message: 'agent process exited',
        ),
      );
      await pumpEventQueue();

      expect(handle.current.canRename, isFalse);
      expect(handle.current.canDelete, isFalse);
    });
  });

  group('log events (§16)', () {
    test('successful rename, archive and delete leave debug events with '
        'session_id and connection_generation, without the title', () async {
      await start(_withActions);
      const id = SessionId('sess-1');

      final rename = agent.workspace.renameSession(id, 'Secret title');
      agent.respond(
        await _sent(agent, '_codelab/session/rename'),
        const <String, Object?>{},
      );
      await rename;
      final archive = agent.workspace.archiveSession(id, true);
      agent.respond(
        await _sent(agent, '_codelab/session/archive'),
        const <String, Object?>{},
      );
      await archive;
      final delete = agent.workspace.deleteSession(id);
      agent.respond(
        await _sent(agent, '_codelab/session/delete'),
        const <String, Object?>{},
      );
      await delete;

      final done = agent.logger.where('session.action.done').toList();
      expect(
        [for (final e in done) e.context['operation']],
        ['rename', 'archive', 'delete'],
      );
      for (final entry in done) {
        expect(entry.level, 'debug');
        expect(entry.context['session_id'], 'sess-1');
        expect(entry.context['connection_generation'], isA<int>());
        expect(entry.context.toString(), isNot(contains('Secret title')));
      }
    });

    test(
      'a reply for a session deleted meanwhile is logged as stale',
      () async {
        await start(_withActions);
        const id = SessionId('sess-1');

        final rename = agent.workspace.renameSession(id, 'x');
        final renameRequest = await _sent(agent, '_codelab/session/rename');
        final delete = agent.workspace.deleteSession(id);
        agent.respond(
          await _sent(agent, '_codelab/session/delete'),
          const <String, Object?>{},
        );
        await delete;
        agent.respond(renameRequest, const <String, Object?>{});
        await rename;

        final stale = agent.logger.where('session.action.stale').single;
        expect(stale.context['operation'], 'rename');
        expect(stale.context['session_id'], 'sess-1');
        expect(stale.context['connection_generation'], isA<int>());
      },
    );
  });

  group('delete', () {
    test('a not-loaded session is deleted by id, removed from the list and '
        'from the organization store', () async {
      await start(_withActions);
      await agent.workspace.setSessionPinned(const SessionId('sess-1'), true);
      expect(await store.load('agent'), isNotEmpty);

      final done = agent.workspace.deleteSession(const SessionId('sess-1'));
      final request = await _sent(agent, '_codelab/session/delete');
      expect(request.params, {'sessionId': 'sess-1', 'cwd': '/work'});
      agent.respond(request, const <String, Object?>{});
      await done;

      expect(hasRow('sess-1'), isFalse);
      expect(hasRow('sess-2'), isTrue);
      expect(await store.load('agent'), isEmpty);
      expect(sentMethods(), isNot(contains(sessionLoadMethod)));
    });

    test('deleting the active session leaves no active session', () async {
      await start(_withActions);
      await agent.newSession('sess-1');
      expect(agent.workspace.current.activeSessionId?.value, 'sess-1');

      final done = agent.workspace.deleteSession(const SessionId('sess-1'));
      agent.respond(
        await _sent(agent, '_codelab/session/delete'),
        const <String, Object?>{},
      );
      await done;

      expect(agent.workspace.current.activeSessionId, isNull);
      expect(agent.workspace.session(const SessionId('sess-1')), isNull);
      expect(hasRow('sess-1'), isFalse);
    });

    test('sessionBusy is returned to the caller and the list is '
        'unchanged', () async {
      await start(_withActions);
      final before = agent.workspace.current.sessions;

      final done = agent.workspace.deleteSession(const SessionId('sess-1'));
      final request = await _sent(agent, '_codelab/session/delete');
      agent.transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          error: const JsonRpcError(
            code: -32602,
            message: 'session is busy',
            data: {
              'codelab': {'reason': 'sessionBusy'},
            },
          ),
        ),
      );

      await expectLater(
        done,
        throwsA(
          isA<SessionActionException>().having((e) => e.isBusy, 'busy', true),
        ),
      );
      expect(agent.workspace.current.sessions, before);
    });

    test('without the agreement: a typed error and no frame', () async {
      await start(_withoutActions);

      await expectLater(
        agent.workspace.deleteSession(const SessionId('sess-1')),
        throwsA(isA<ClientWorkspaceException>()),
      );
      expect(sentMethods(), isNot(contains('_codelab/session/delete')));
      expect(hasRow('sess-1'), isTrue);
    });
  });

  group('tombstone of the generation (§9)', () {
    Future<void> deleteOpen() async {
      final done = agent.workspace.deleteSession(const SessionId('sess-1'));
      agent.respond(
        await _sent(agent, '_codelab/session/delete'),
        const <String, Object?>{},
      );
      await done;
    }

    test('a late session_info_update does not resurrect a deleted '
        'session', () async {
      await start(_withActions);
      await agent.newSession('sess-1');
      await deleteOpen();

      agent.update('sess-1', {
        'sessionUpdate': 'session_info_update',
        'title': 'Zombie',
      });
      await pumpEventQueue();

      expect(hasRow('sess-1'), isFalse);
      expect(agent.workspace.session(const SessionId('sess-1')), isNull);
    });

    test('a late session/list page containing the id does not bring it '
        'back', () async {
      await start(
        _withActions,
        sessions: const ListSessionsResponse(
          sessions: [SessionInfo(sessionId: SessionId('sess-1'), cwd: '/work')],
          nextCursor: 'c1',
        ),
      );
      final pageRequest = agent.next(sessionListMethod);
      final more = agent.workspace.loadMoreSessions();
      final page = await pageRequest;
      await deleteOpen();

      agent.respond(page, {
        'sessions': [
          {'sessionId': 'sess-1', 'cwd': '/work', 'title': 'Zombie'},
          {'sessionId': 'sess-3', 'cwd': '/work'},
        ],
      });
      await more;

      expect(hasRow('sess-1'), isFalse);
      expect(hasRow('sess-3'), isTrue);
    });

    test('after the generation changes the list is rebuilt from the '
        'agent', () async {
      await start(_withActions);
      await deleteOpen();
      expect(hasRow('sess-1'), isFalse);

      // Новое поколение: агент (например, перезапущенный) снова отдаёт id.
      agent.restartAgent(capabilities: _withActions);
      final listRequest = agent.next(sessionListMethod);
      final reconnecting = agent.workspace.reconnect();
      agent.respond(await listRequest, _page.toJson());
      await reconnecting;

      expect(hasRow('sess-1'), isTrue);
    });
  });

  group('delete during load and stale delete reply (§9)', () {
    test('delete while session/load is in flight: the late load reply does '
        'not register the deleted session', () async {
      await start(_withActions);
      final loadRequest = agent.next(sessionLoadMethod);
      final loading = agent.workspace.loadSession(
        const SessionId('sess-1'),
        cwd: '/work',
      );
      final load = await loadRequest;
      // Выходим из доставки кадра: поток транспорта синхронный.
      await pumpEventQueue();
      final loadOutcome = expectLater(
        loading,
        throwsA(isA<ClientWorkspaceException>()),
      );

      final done = agent.workspace.deleteSession(const SessionId('sess-1'));
      agent.respond(
        await _sent(agent, '_codelab/session/delete'),
        const <String, Object?>{},
      );
      await done;
      expect(hasRow('sess-1'), isFalse);

      agent.respond(load, const <String, Object?>{});
      await loadOutcome;

      expect(hasRow('sess-1'), isFalse);
      expect(agent.workspace.session(const SessionId('sess-1')), isNull);
    });

    test('a load that lost the race to delete is not an error diagnostic '
        '(expected race, AGENTS.md §16)', () async {
      await start(_withActions);
      final loadRequest = agent.next(sessionLoadMethod);
      final loading = agent.workspace.loadSession(
        const SessionId('sess-1'),
        cwd: '/work',
      );
      final load = await loadRequest;
      await pumpEventQueue();
      final loadOutcome = expectLater(
        loading,
        throwsA(isA<ClientWorkspaceException>()),
      );
      final done = agent.workspace.deleteSession(const SessionId('sess-1'));
      agent.respond(
        await _sent(agent, '_codelab/session/delete'),
        const <String, Object?>{},
      );
      await done;
      agent.respond(load, const <String, Object?>{});
      await loadOutcome;

      expect(
        agent.diagnostics.where((d) => d.severity == DiagnosticSeverity.error),
        isEmpty,
      );
    });

    test('a stale delete reply still cleans the persisted organization '
        'entry', () async {
      await start(_withActions);
      await agent.workspace.setSessionPinned(const SessionId('sess-1'), true);
      expect(await store.load('agent'), isNotEmpty);

      // Две параллельные записи: ответ второй приходит после tombstone
      // первой, то есть устарел, но очистка хранилища всё равно идёт.
      final first = agent.workspace.deleteSession(const SessionId('sess-1'));
      final second = agent.workspace.deleteSession(const SessionId('sess-1'));
      await pumpEventQueue();
      final sent = agent.transport.sentMessages
          .whereType<JsonRpcRequest>()
          .where((r) => r.method == '_codelab/session/delete')
          .toList();
      expect(sent, hasLength(2));
      agent.respond(sent[0], const <String, Object?>{});
      await first;
      // Запись возвращается в хранилище «позже» первой очистки.
      await store.put(
        SessionOrganizationEntry(
          identity: 'agent',
          sessionId: const SessionId('sess-1'),
          pinned: true,
        ),
      );
      agent.respond(sent[1], const <String, Object?>{});
      await second;

      expect(await store.load('agent'), isEmpty);
    });
  });

  group('can* flags and the capability set (D12)', () {
    test('canRename/canArchive/canDelete follow the agreement; delete is '
        'unavailable while a turn runs', () async {
      await start(_withActions);
      final handle = await agent.newSession('sess-1');

      expect(handle.current.canRename, isTrue);
      expect(handle.current.canArchive, isTrue);
      expect(handle.current.canDelete, isTrue);

      final turn = await agent.prompt(handle, 'go');
      expect(handle.current.canDelete, isFalse);
      expect(handle.current.canRename, isTrue);
      agent.respond(turn.request, const {'stopReason': 'end_turn'});
      await turn.done;
      expect(handle.current.canDelete, isTrue);
    });

    test('an agent without the agreement: only archive stays', () async {
      await start(_withoutActions);
      final handle = await agent.newSession('sess-1');

      expect(handle.current.canRename, isFalse);
      expect(handle.current.canDelete, isFalse);
      expect(handle.current.canArchive, isTrue);
    });

    test('the flags and capabilities are recomputed on a new generation '
        'for already open sessions', () async {
      await start(_withActions);
      final handle = await agent.newSession('sess-1');
      final before = agent.workspace.sessionOperations.capabilities;
      expect(before.rename, isTrue);

      agent.restartAgent(capabilities: const AgentCapabilities());
      await agent.workspace.reconnect();

      final after = agent.workspace.sessionOperations.capabilities;
      expect(after.rename, isFalse);
      expect(after.generation, greaterThan(before.generation));
      expect(handle.current.canRename, isFalse);
      expect(handle.current.canDelete, isFalse);
    });
  });
}
