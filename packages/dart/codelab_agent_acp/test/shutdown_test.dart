import 'dart:async';

import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Остановка сервера при сбоях закрытия (`agent-core-architecture` §13.10).
///
/// Почему: ошибка закрытия одной сессии или одного соединения обрывала
/// `AcpAgentServer.shutdown`, и остальные сессии с их процессами и соединения
/// оставались открытыми.
void main() {
  test('a session that fails to close does not stop the shutdown', () async {
    final h = await ServerHarness.start();
    await h.initialize();
    final other = await h.connect();
    final broken = await h.newSession();
    final second = await other.request('session/new', {
      'cwd': '/work/demo',
      'mcpServers': <Object?>[],
    });
    final healthy = second.resultMap['sessionId']! as String;
    h.store.failCloseOf.add(SessionId(broken));

    await expectLater(
      h.server.shutdown(grace: Duration.zero),
      throwsA(isA<StateError>()),
    );

    expect(h.store.closed, [SessionId(healthy)]);
    await h.client.closed.timeout(const Duration(seconds: 5));
    await other.closed.timeout(const Duration(seconds: 5));
  });

  test('dispose after a failed shutdown reports the session once', () async {
    final mcp = SpyMcpConnector();
    final h = await ServerHarness.start(mcp: (_) => mcp);
    await h.initialize();
    final ids = <String>[];
    for (final name in ['a', 'b']) {
      final response = await h.client.request('session/new', {
        'cwd': '/work/demo',
        'mcpServers': [
          {
            'name': name,
            'command': 'mcp-$name',
            'args': <Object?>[],
            'env': <Object?>[],
          },
        ],
      });
      ids.add(response.resultMap['sessionId']! as String);
    }
    h.store.failCloseOf.add(SessionId(ids.first));

    await expectLater(
      h.server.shutdown(grace: Duration.zero),
      throwsA(isA<StateError>()),
    );
    await expectLater(h.core.runtime.dispose(), throwsA(isA<StateError>()));

    expect(mcp.sessions.map((s) => s.closed), [true, true]);
    expect(h.store.closed, [SessionId(ids.last)]);
    final event = h.logger.eventsOf('session.close.failed').single;
    expect(event.fields, {
      'session_id': ids.first,
      'error_class': 'StateError',
    });
  });

  test('a connection that fails to close does not keep the others', () async {
    final h = await ServerHarness.start();
    final broken = InProcessAcpLink();
    final served = expectLater(
      h.server.serve(_FailingCloseTransport(broken.agent)),
      throwsA(isA<StateError>()),
    );
    final brokenClient = TestClient(broken.client);
    await brokenClient.start();
    await brokenClient.request('initialize', ServerHarness.initializeParams());
    final last = await h.connect();

    await expectLater(
      h.server.shutdown(grace: Duration.zero),
      throwsA(isA<StateError>()),
    );

    await served;
    await last.closed.timeout(const Duration(seconds: 5));
    final event = h.logger.eventsOf('acp.connection.close_failed').single;
    expect(event.level, LogLevel.warning);
    expect(event.fields, {'error_class': 'StateError'});
    expect(event.error, isNull);
  });
}

/// Транспорт, который закрывается, но сообщает об ошибке: так ведёт себя
/// сокет, чьё закрытие оборвала другая сторона.
final class _FailingCloseTransport implements AcpTransport {
  _FailingCloseTransport(this._inner);

  final AcpTransport _inner;

  @override
  Stream<JsonRpcMessage> get inbound => _inner.inbound;

  @override
  Stream<AcpTransportEvent> get events => _inner.events;

  @override
  AcpTransportState get state => _inner.state;

  @override
  Future<void> start() => _inner.start();

  @override
  Future<void> send(JsonRpcMessage message) => _inner.send(message);

  @override
  Future<void> close({Duration? timeout}) async {
    await _inner.close(timeout: timeout);
    throw StateError('close failed: /secret/path');
  }
}
