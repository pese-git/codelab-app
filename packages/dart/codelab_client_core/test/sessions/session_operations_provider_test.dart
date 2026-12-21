// `SessionOperationsProvider` (задача 7.1 `[client]` change
// `add-session-management-actions`; spec acp-client-kit «Провайдер
// session-операций»; design.md D4, D12, D13, D14).
//
// Красные: нет `SessionOperationsProvider`, `SessionOperationsResolver`,
// `AcpSessionOperationsResolver`, `SessionOperationCapabilities`.
//
// Формы, которых spec не фиксирует:
//   * `resolve(profile, backend)` — провайдер по профилю; все три режима
//     (embedded/stdio/ws) получают ТОТ ЖЕ ACP-путь (`AcpSessionOperationsProvider`);
//   * `capabilities` читается из текущего соединения бэкенда при каждом
//     обращении (пересчёт на смене поколения без кэша);
//   * `archive` без согласования ничего не шлёт и возвращает
//     `SessionArchiveTarget.clientLocal`: запись `archivedLocal` делает
//     рабочее пространство (оно владеет кэшем организации).

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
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

const _id = SessionId('sess-1');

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
  const resolver = AcpSessionOperationsResolver();

  tearDown(() => agent.dispose());

  AgentBackend backend() => AcpClientBackend(agent.application);

  Iterable<String> sentMethods() => agent.transport.sentMessages
      .whereType<JsonRpcRequest>()
      .map((request) => request.method);

  final profiles = <String, ConnectionProfile>{
    'embedded': const ConnectionProfile.embedded(
      id: 'embedded',
      label: 'Embedded',
      hostProfile: 'embedded-cli',
    ),
    'stdio': const ConnectionProfile.stdio(
      id: 'stdio',
      label: 'Stdio',
      command: 'agent',
    ),
    'websocket': ConnectionProfile.webSocket(
      id: 'ws',
      label: 'Remote',
      uri: Uri.parse('ws://agent.example:8765'),
    ),
  };

  group('one path in every mode (D12, D13)', () {
    for (final entry in profiles.entries) {
      test('${entry.key}: ACP only, id/cwd/title on the wire, no local '
          'path', () async {
        agent = KitAgent(capabilities: _withActions);
        await agent.start(sessions: const ListSessionsResponse(sessions: []));
        final provider = resolver.resolve(entry.value, backend());
        expect(provider, isA<AcpSessionOperationsProvider>());
        expect(provider.profile, entry.value);

        final done = provider.rename(_id, cwd: '/remote/work', title: 'T');
        final request = await _sent(agent, '_codelab/session/rename');
        agent.respond(request, const <String, Object?>{});
        await done;

        // По проводу — только id, cwd и заголовок (D13): ключей пути к
        // журналу нет.
        expect(request.params, {
          'sessionId': 'sess-1',
          'cwd': '/remote/work',
          'title': 'T',
        });
      });
    }
  });

  group('capability set (D12)', () {
    test(
      'rename/delete/archive come from the agent agreement; list/load '
      'from the standard capabilities; organization is always there',
      () async {
        agent = KitAgent(capabilities: _withActions);
        await agent.start(sessions: const ListSessionsResponse(sessions: []));

        final caps = resolver.resolve(null, backend()).capabilities;

        expect(caps.rename, isTrue);
        expect(caps.delete, isTrue);
        expect(caps.archiveOnAgent, isTrue);
        expect(caps.archive, isTrue);
        expect(caps.list, isTrue);
        expect(caps.load, isTrue);
        expect(caps.organization, isTrue);
      },
    );

    test('an agent without sessionActions: no rename/delete, archive '
        'degrades to client-local', () async {
      agent = KitAgent(capabilities: _withoutActions);
      await agent.start(sessions: const ListSessionsResponse(sessions: []));

      final caps = resolver.resolve(null, backend()).capabilities;

      expect(caps.rename, isFalse);
      expect(caps.delete, isFalse);
      expect(caps.archiveOnAgent, isFalse);
      expect(caps.archive, isTrue);
      expect(caps.organization, isTrue);
    });

    test('recomputed on a new generation without caching', () async {
      agent = KitAgent(capabilities: _withActions);
      await agent.start(sessions: const ListSessionsResponse(sessions: []));
      final provider = resolver.resolve(null, backend());
      final before = provider.capabilities;

      // Без `list`: переподключение не ждёт ответа на `session/list`.
      agent.restartAgent(
        capabilities: const AgentCapabilities(loadSession: true),
      );
      await agent.workspace.reconnect();

      final after = provider.capabilities;
      expect(before.rename, isTrue);
      expect(after.rename, isFalse);
      expect(after.generation, greaterThan(before.generation));
    });

    test('no connection: nothing is available', () {
      agent = KitAgent();

      final caps = resolver.resolve(null, backend()).capabilities;

      expect(caps.rename, isFalse);
      expect(caps.delete, isFalse);
      expect(caps.list, isFalse);
      expect(caps.load, isFalse);
    });
  });

  group('operations', () {
    test('rename/delete without the agreement: a typed error and no '
        'frame', () async {
      agent = KitAgent(capabilities: _withoutActions);
      await agent.start(sessions: const ListSessionsResponse(sessions: []));
      final provider = resolver.resolve(null, backend());

      await expectLater(
        provider.rename(_id, cwd: '/work', title: 'x'),
        throwsA(isA<SessionOperationUnsupportedException>()),
      );
      await expectLater(
        provider.delete(_id, cwd: '/work'),
        throwsA(isA<SessionOperationUnsupportedException>()),
      );
      expect(sentMethods(), isNot(contains('_codelab/session/rename')));
      expect(sentMethods(), isNot(contains('_codelab/session/delete')));
    });

    test('archive with the agreement goes to the agent', () async {
      agent = KitAgent(capabilities: _withActions);
      await agent.start(sessions: const ListSessionsResponse(sessions: []));
      final provider = resolver.resolve(null, backend());

      final done = provider.archive(_id, cwd: '/work', archived: true);
      final request = await _sent(agent, '_codelab/session/archive');
      agent.respond(request, const <String, Object?>{});

      final result = await done;
      expect(result.target, SessionArchiveTarget.agent);
      expect(request.params, {
        'sessionId': 'sess-1',
        'cwd': '/work',
        'archived': true,
      });
    });

    test('archive without the agreement sends nothing and asks the caller '
        'to archive locally', () async {
      agent = KitAgent(capabilities: _withoutActions);
      await agent.start(sessions: const ListSessionsResponse(sessions: []));
      final provider = resolver.resolve(null, backend());

      final result = await provider.archive(_id, cwd: '/work', archived: true);

      expect(result.target, SessionArchiveTarget.clientLocal);
      expect(sentMethods(), isNot(contains('_codelab/session/archive')));
    });

    test('list and load delegate to the connection without a second '
        'source of truth', () async {
      agent = KitAgent(capabilities: _withActions);
      await agent.start(sessions: const ListSessionsResponse(sessions: []));
      final provider = resolver.resolve(null, backend());

      final page = provider.list(cwd: '/work');
      final request = await _sent(agent, sessionListMethod);
      agent.respond(request, {
        'sessions': [
          {'sessionId': 'sess-1', 'cwd': '/work'},
        ],
      });

      expect((await page).sessions.single.sessionId, _id);
    });
  });
}
