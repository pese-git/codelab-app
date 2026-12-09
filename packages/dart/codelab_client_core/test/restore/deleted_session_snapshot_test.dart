// Удалённая сессия не возвращается снимком восстановления (задача 7.7
// `[client]` change `add-session-management-actions`; D22; spec acp-client-kit
// «Удалённая сессия не возвращается снимком восстановления»).
//
// Инвариант: после успешного `deleteSession(id)` этот id отсутствует в любой
// последующей записи снимка — и в `openSessions`, и в `activeSessionId`
// (`observe` берёт `_restoring?.activeSessionId`).

import 'dart:async';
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

String _snapshot({required String active, required List<String> open}) =>
    jsonEncode({
      'version': 1,
      'windows': {
        'main': {
          'projectDirectory': '/work',
          'activeSessionId': active,
          'openSessions': [
            for (final id in open) {'id': id, 'cwd': '/work'},
          ],
        },
      },
    });

void main() {
  late InMemoryWorkspaceSnapshotStore store;
  late KitAgent agent;
  tearDown(() => agent.dispose());

  /// Последняя запись снимка: (id открытых, активная).
  ({List<String> open, String? active}) saved() {
    final window = (jsonDecode(store.value!) as Map)['windows']['main'] as Map;
    return (
      open: [
        for (final s in window['openSessions'] as List)
          (s as Map)['id'] as String,
      ],
      active: window['activeSessionId'] as String?,
    );
  }

  Future<void> deleteById(String id) async {
    final done = agent.workspace.deleteSession(SessionId(id));
    // Кадр уже отправлен: подписка `agent.next` на поток пропустила бы его.
    await pumpEventQueue();
    final request = agent.transport.sentMessages
        .whereType<JsonRpcRequest>()
        .lastWhere((r) => r.method == '_codelab/session/delete');
    agent.respond(request, const <String, Object?>{});
    await done;
    await agent.workspace.flushSnapshot();
  }

  void create(String active, List<String> open) {
    store = InMemoryWorkspaceSnapshotStore(
      _snapshot(active: active, open: open),
    );
    agent = KitAgent(capabilities: _caps, snapshots: store);
  }

  test('(a) a not-opened row of the previous run deleted in this run is '
      'not written back', () async {
    create('s-1', ['s-1', 's-2']);
    await agent.workspace.restoreProject();
    final load = agent.next(sessionLoadMethod);
    final connecting = agent.start(
      sessions: const ListSessionsResponse(sessions: []),
    );
    agent.respond(await load, const <String, Object?>{});
    await connecting;
    expect(saved().open, contains('s-2'));

    await deleteById('s-2');

    expect(saved().open, isNot(contains('s-2')));
    expect(saved().active, 's-1');
    // Последующая запись (смена проекта в рамках снимка не нужна) —
    // любое изменение состояния не возвращает призрака.
    await agent.workspace.setSessionPinned(const SessionId('s-1'), true);
    await agent.workspace.flushSnapshot();
    expect(saved().open, isNot(contains('s-2')));
  });

  test('(b) an opened and then deleted session leaves no trace', () async {
    create('s-1', ['s-1', 's-2']);
    await agent.workspace.restoreProject();
    final load = agent.next(sessionLoadMethod);
    final connecting = agent.start(
      sessions: const ListSessionsResponse(sessions: []),
    );
    agent.respond(await load, const <String, Object?>{});
    await connecting;
    // Открываем вторую сессию явным выбором пользователя.
    final second = agent.next(sessionLoadMethod);
    final opening = agent.workspace.loadSession(
      const SessionId('s-2'),
      cwd: '/work',
    );
    agent.respond(await second, const <String, Object?>{});
    await opening;
    agent.workspace.activate(const SessionId('s-2'));
    await agent.workspace.flushSnapshot();
    expect(saved().active, 's-2');

    await deleteById('s-2');

    expect(saved().open, isNot(contains('s-2')));
    expect(saved().active, isNot('s-2'));
  });

  test('(c) deletion while restoreAfterConnect waits for session/load: '
      'neither openSessions nor activeSessionId return the id', () async {
    create('s-1', ['s-1', 's-2']);
    await agent.workspace.restoreProject();
    final load = agent.next(sessionLoadMethod);
    final connecting = agent.start(
      sessions: const ListSessionsResponse(sessions: []),
    );
    final loadRequest = await load;
    // Выходим из доставки кадра `session/load`: поток транспорта синхронный.
    await pumpEventQueue();
    // session/load активной ещё в полёте: сессия известна строкой списка.
    await deleteById('s-1');
    agent.respond(loadRequest, const <String, Object?>{});
    await connecting;
    await agent.workspace.flushSnapshot();

    expect(saved().open, isNot(contains('s-1')));
    expect(saved().active, isNot('s-1'));
    expect(
      agent.workspace.current.activeSessionId,
      isNot(const SessionId('s-1')),
    );
    // Восстановление не подменяет удалённую активную сессию новой: `session/new`
    // не уходит (D22).
    expect(
      agent.transport.sentMessages.whereType<JsonRpcRequest>().map(
        (request) => request.method,
      ),
      isNot(contains(sessionNewMethod)),
    );
  });
}
