// Расширения session actions в клиентском ACP (задача 6.6 `[client]` change
// `add-session-management-actions`; spec acp-protocol-client «Объявление и
// вызов session actions»; design.md D2, D3, D16).
//
// Формы, которые задаёт этот тест (spec имён не фиксирует):
//   * `CodelabExtensions.sessionActions` и ключ в `codelabClientExtensionsMeta`;
//   * `requestRenameSession` / `requestArchiveSession` /
//     `requestDeleteSession` возвращают `SessionActionReply(generation)`;
//     без согласования агента кадр НЕ уходит, бросается
//     `AcpClientApplicationException`;
//   * ошибка агента — `SessionActionException` (код JSON-RPC и
//     `data.codelab.reason`, в том числе `sessionBusy`);
//   * `archived` строго `bool`: у элемента `session/list` — геттер
//     `SessionInfo.archived` (нет поля или не bool → `false`), у открытой
//     сессии — `AcpSession.archived` из `session_info_update`
//     (`null` — «агент не присылал»; кадр без ключа значение НЕ меняет:
//     агент шлёт title-only апдейты без archived, их нельзя читать как
//     «разархивировано»).
//
// Порядок кадров задан прямыми `emitInbound`, без таймеров.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _id = SessionId('01JABCDEFGHJKMNPQRSTVWXYZ0');
const _cwd = '/work';

AgentCapabilities _caps(Object? sessionActions) => AgentCapabilities(
  loadSession: true,
  meta: {
    'codelab': {'sessionActions': ?sessionActions},
  },
);

void main() {
  late FakeAcpTransport transport;
  late AcpClientApplication client;

  Future<ClientConnectionReady> connect([
    AgentCapabilities capabilities = const AgentCapabilities(),
  ]) async {
    transport = FakeAcpTransport()..initializeAgentCapabilities = capabilities;
    client = AcpClientApplication(transport: FakeAcpTransport());
    addTearDown(client.dispose);
    await client.connect(transport);
    transport.drainSentMessages();
    return client.connectionState as ClientConnectionReady;
  }

  Future<JsonRpcRequest> sentRequest() async {
    await pumpEventQueue();
    return transport.sentMessages.whereType<JsonRpcRequest>().single;
  }

  group('negotiation (D3)', () {
    test('the client declares sessionActions version 1 in initialize', () {
      final codelab =
          codelabClientExtensionsMeta['codelab']! as Map<String, Object?>;

      expect(codelab['sessionActions'], {'version': 1});
    });

    test('the initialize frame carries it and no new root fields', () async {
      await connect();
      transport.drainSentMessages();
      final fresh = FakeAcpTransport();
      final other = AcpClientApplication(transport: FakeAcpTransport());
      addTearDown(other.dispose);
      await other.connect(fresh);
      final init = fresh.sentMessages.whereType<JsonRpcRequest>().firstWhere(
        (m) => m.method == initializeMethod,
      );
      final capabilities =
          (init.params! as Map)['clientCapabilities']! as Map<String, Object?>;

      expect(capabilities.keys.toSet(), {'fs', 'terminal', '_meta'});
      expect(
        ((capabilities['_meta']! as Map)['codelab']! as Map)['sessionActions'],
        {'version': 1},
      );
    });

    for (final (name, value, expected) in <(String, Object?, bool)>[
      ('an integer version 1', {'version': 1}, true),
      ('version 2', {'version': 2}, false),
      ('a string version', {'version': '1'}, false),
      ('no version', <String, Object?>{}, false),
      ('not an object', true, false),
    ]) {
      test('sessionActions with $name -> $expected', () async {
        final ready = await connect(_caps(value));

        expect(ready.codelabExtensions.sessionActions, expected);
      });
    }

    test('no sessionActions key: not negotiated', () async {
      final ready = await connect(_caps(null));

      expect(ready.codelabExtensions.sessionActions, isFalse);
    });
  });

  group('requests (D2, D16)', () {
    setUp(() => connect(_caps({'version': 1})));

    test('rename sends {sessionId, cwd, title} and returns the generation '
        'of the send', () async {
      final reply = client.requestRenameSession(
        sessionId: _id,
        cwd: _cwd,
        title: 'Spike',
      );
      final request = await sentRequest();
      final sentOn = client.generation;

      expect(request.method, '_codelab/session/rename');
      expect(request.params, {
        'sessionId': _id.value,
        'cwd': _cwd,
        'title': 'Spike',
      });
      transport.emitInbound(
        JsonRpcMessage.response(id: request.id, result: const {}),
      );

      expect((await reply).generation, sentOn);
    });

    test('archive sends {sessionId, cwd, archived}', () async {
      final reply = client.requestArchiveSession(
        sessionId: _id,
        cwd: _cwd,
        archived: true,
      );
      final request = await sentRequest();

      expect(request.method, '_codelab/session/archive');
      expect(request.params, {
        'sessionId': _id.value,
        'cwd': _cwd,
        'archived': true,
      });
      transport.emitInbound(
        JsonRpcMessage.response(id: request.id, result: const {}),
      );
      await reply;
    });

    test('delete sends {sessionId, cwd}', () async {
      final reply = client.requestDeleteSession(sessionId: _id, cwd: _cwd);
      final request = await sentRequest();

      expect(request.method, '_codelab/session/delete');
      expect(request.params, {'sessionId': _id.value, 'cwd': _cwd});
      transport.emitInbound(
        JsonRpcMessage.response(id: request.id, result: const {}),
      );
      await reply;
    });

    test('sessionBusy is a typed failure with the JSON-RPC code', () async {
      final reply = client.requestDeleteSession(sessionId: _id, cwd: _cwd);
      final request = await sentRequest();
      transport.emitInbound(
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
        reply,
        throwsA(
          isA<SessionActionException>()
              .having((e) => e.code, 'code', -32602)
              .having((e) => e.reason, 'reason', 'sessionBusy'),
        ),
      );
    });

    test(
      'an error without a reason keeps the code and a null reason',
      () async {
        final reply = client.requestRenameSession(
          sessionId: _id,
          cwd: _cwd,
          title: 'x',
        );
        final request = await sentRequest();
        transport.emitInbound(
          JsonRpcMessage.response(
            id: request.id,
            error: const JsonRpcError(code: -32002, message: 'not found'),
          ),
        );

        await expectLater(
          reply,
          throwsA(
            isA<SessionActionException>()
                .having((e) => e.code, 'code', -32002)
                .having((e) => e.reason, 'reason', isNull),
          ),
        );
      },
    );
  });

  group('without the agreement (D3)', () {
    for (final (name, call) in <(String, Future<Object?> Function())>[
      (
        'rename',
        () =>
            client.requestRenameSession(sessionId: _id, cwd: _cwd, title: 't'),
      ),
      (
        'archive',
        () => client.requestArchiveSession(
          sessionId: _id,
          cwd: _cwd,
          archived: true,
        ),
      ),
      ('delete', () => client.requestDeleteSession(sessionId: _id, cwd: _cwd)),
    ]) {
      test('$name sends no frame and throws', () async {
        await connect(_caps(null));

        await expectLater(
          call(),
          throwsA(isA<AcpClientApplicationException>()),
        );
        await pumpEventQueue();
        expect(transport.sentMessages.whereType<JsonRpcRequest>(), isEmpty);
      });
    }
  });

  group('archived is read from the wire (D4)', () {
    test('a session/list item: strict bool, otherwise false', () {
      SessionInfo info(Object? archived, {bool withMeta = true}) => SessionInfo(
        sessionId: _id,
        cwd: _cwd,
        meta: withMeta
            ? {
                'codelab': {'archived': ?archived},
              }
            : null,
      );

      expect(info(true).archived, isTrue);
      expect(info(false).archived, isFalse);
      expect(info(null).archived, isFalse);
      expect(info('true').archived, isFalse);
      expect(info(1).archived, isFalse);
      expect(info(null, withMeta: false).archived, isFalse);
    });

    test('session_info_update sets AcpSession.archived; a title-only '
        'update leaves it unchanged', () async {
      await connect(_caps({'version': 1}));
      final created = client.createSession(
        const CreateSessionCommand(cwd: _cwd),
      );
      final request = await sentRequest();
      transport.emitInbound(
        JsonRpcMessage.response(
          id: request.id,
          result: const NewSessionResponse(sessionId: _id).toJson(),
        ),
      );
      final session = await created;
      expect(session.archived, isNull);
      final seen = <AcpSession>[];
      final sub = client.sessionChanges.listen(seen.add);
      addTearDown(sub.cancel);

      void update(Map<String, Object?> body) => transport.emitInbound(
        JsonRpcMessage.notification(
          method: sessionUpdateMethod,
          params: {
            'sessionId': _id.value,
            'update': {'sessionUpdate': 'session_info_update', ...body},
          },
        ),
      );

      update({
        '_meta': {
          'codelab': {'archived': true},
        },
      });
      expect(seen.last.archived, isTrue);

      update({'title': 'Renamed'});
      expect(seen.last.title, 'Renamed');
      expect(seen.last.archived, isTrue);

      update({
        '_meta': {
          'codelab': {'archived': false},
        },
      });
      expect(seen.last.archived, isFalse);

      // Не bool — не распознан, значение не меняется.
      update({
        '_meta': {
          'codelab': {'archived': 'yes'},
        },
      });
      expect(seen.last.archived, isFalse);
    });
  });

  group('generation (§9)', () {
    test('a reply of a request sent on the old connection is an error, not '
        'a success of the new one', () async {
      await connect(_caps({'version': 1}));
      final reply = client.requestDeleteSession(sessionId: _id, cwd: _cwd);
      await sentRequest();
      final sentOn = client.generation;
      // Ожидание — до замены транспорта: запрос завершается ошибкой сразу.
      final failure = expectLater(
        reply,
        throwsA(isA<AcpClientApplicationException>()),
      );

      final next = FakeAcpTransport()
        ..initializeAgentCapabilities = _caps({'version': 1});
      await client.reconnect(
        ReconnectCommand(transportFactory: () async => next),
      );

      expect(client.generation, greaterThan(sentOn));
      await failure;
    });
  });
}
