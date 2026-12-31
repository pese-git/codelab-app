// Запрос `fs/*`, дошедший до обработчика после обрыва соединения без
// переподключения (§9 AGENTS.md; acp-fs-client «Запрос и ответ fs/* только в
// пределах соединения запроса»). Транспорт после сбоя продолжает читать поток,
// поэтому без проверки в обработчике клиент менял бы файлы по запросу
// соединения, которого уже нет. Операции, начатые до обрыва, проверяет
// `../fs_access_test.dart`.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_acp_transports/io.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _path = '/workspace/secret-name.txt';
const _content = 'secret-content';

void main() {
  late RecordingLogger log;
  late _RecordingFiles files;
  late AcpClientApplication client;

  setUp(() {
    log = RecordingLogger();
    files = _RecordingFiles();
    // Заглушка: `connect` на уже привязанном транспорте закрыл бы его.
    client = AcpClientApplication(
      transport: FakeAcpTransport(),
      textFileReader: files,
      textFileWriter: files,
      logger: log,
    );
  });

  tearDown(() => client.dispose());

  Iterable<LogRecord> ignored() =>
      log.records.where((r) => r.event == 'event_ignored');

  // Без записи о самом `initialize`: его ошибка в тесте неудачного подключения
  // ожидаема.
  Iterable<DiagnosticEntry> errors() => client.diagnostics.where(
    (d) =>
        d.severity == DiagnosticSeverity.error &&
        d.context['method'] != initializeMethod &&
        (d.source == 'application.fs' || d.source == 'application.protocol'),
  );

  void expectRequestIgnored(String method, {required int generation}) {
    expect(files.calls, isEmpty, reason: 'к файлам не обращались');
    expect(errors(), isEmpty);
    final context = ignored().single.context;
    expect(context['kind'], 'fs_request');
    expect(context['reason'], 'connection_lost');
    expect(context['method'], method);
    expect(context['request_id'], '7');
    expect(context['connection_generation'], generation);
    expect('$context', isNot(contains('secret')));
  }

  group('фейковый транспорт', () {
    late FakeAcpTransport transport;

    setUp(() async {
      transport = FakeAcpTransport();
      await client.connect(transport);
      await _createSession(client, transport);
    });

    tearDown(() => transport.close());

    // `emitEvent`, а не `fail`: после `fail` фейк не принимает входящие кадры,
    // а настоящие транспорты после `protocolViolation` продолжают их доставлять.
    Future<void> loseConnection() async {
      transport.emitEvent(
        AcpTransportEvent.failure(
          AcpTransportException(
            code: AcpTransportErrorCode.protocolViolation,
            message: 'нарушение',
          ),
        ),
      );
      await pumpEventQueue();
      expect(client.connectionState, isA<ClientConnectionFailed>());
    }

    for (final (method, params, call) in [
      (fsReadTextFileMethod, _readParams, 'read $_path'),
      (fsWriteTextFileMethod, _writeParams, 'write $_path'),
    ]) {
      test('$method после обрыва отбрасывается', () async {
        await loseConnection();
        transport.emitInbound(_request(method, params));
        await pumpEventQueue();

        expect(transport.sentMessages, isEmpty);
        expectRequestIgnored(method, generation: 1);
      });

      test('$method с неверными параметрами после обрыва отбрасывается до '
          'разбора', () async {
        await loseConnection();
        transport.emitInbound(_request(method, const {'path': 1}));
        await pumpEventQueue();

        expect(transport.sentMessages, isEmpty);
        expectRequestIgnored(method, generation: 1);
      });

      test('контроль: $method без обрыва выполняется', () async {
        transport.emitInbound(_request(method, params));
        await pumpEventQueue();

        expect(files.calls, [call]);
        expect(_answer(transport).error, isNull);
        expect(ignored(), isEmpty);
      });

      test(
        'контроль: $method нового соединения после обрыва выполняется',
        () async {
          await loseConnection();
          final next = FakeAcpTransport();
          addTearDown(next.close);
          await client.reconnect(
            ReconnectCommand(transportFactory: () => next),
          );
          await _createSession(client, next);
          next.emitInbound(_request(method, params));
          await pumpEventQueue();

          expect(files.calls, [call]);
          expect(_answer(next).error, isNull);
          expect(ignored(), isEmpty);
        },
      );
    }
  });

  // Согласования возможностей не было, но транспорт не закрыт и доставляет
  // кадры: для `fs/*` это такой же обрыв.
  test('запись после ошибки initialize отбрасывается', () async {
    final transport = FakeAcpTransport()..autoRespondToInitialize = false;
    addTearDown(transport.close);
    final connected = expectLater(client.connect(transport), throwsA(anything));
    await pumpEventQueue();
    transport.emitInbound(
      JsonRpcMessage.response(
        id: (transport.drainSentMessages().single as JsonRpcRequest).id,
        error: const JsonRpcError(code: -32603, message: 'Internal error'),
      ),
    );
    await connected;
    expect(client.connectionState, isA<ClientConnectionFailed>());
    transport.emitInbound(_request(fsWriteTextFileMethod, _writeParams));
    await pumpEventQueue();

    expect(transport.sentMessages, isEmpty);
    expectRequestIgnored(fsWriteTextFileMethod, generation: 1);
  });

  test('прямой транспорт после сбоя не пишет файл', () async {
    final direct = FakeAcpTransport();
    addTearDown(direct.close);
    await direct.start();
    final app = AcpClientApplication(
      transport: direct,
      textFileWriter: files,
      logger: log,
    );
    addTearDown(app.dispose);
    await _createSession(app, direct);
    direct.emitEvent(
      const AcpTransportEvent.failure(
        AcpTransportException(
          code: AcpTransportErrorCode.protocolViolation,
          message: 'lost',
        ),
      ),
    );
    direct.emitInbound(_request(fsWriteTextFileMethod, _writeParams));
    await pumpEventQueue();
    expect(files.calls, isEmpty);
    expect(direct.drainSentMessages(), isEmpty);
    expect(ignored().single.context['reason'], 'connection_lost');
  });

  // Ядро без `connect` остаётся в начальном Disconnected; потерь не было,
  // поэтому обрывом это не считается.
  test('контроль: без единой потери соединения запрос выполняется', () async {
    final transport = FakeAcpTransport();
    addTearDown(transport.close);
    await transport.start();
    final unconnected = AcpClientApplication(
      transport: transport,
      textFileReader: files,
      logger: log,
    );
    addTearDown(unconnected.dispose);
    await _createSession(unconnected, transport);
    expect(unconnected.connectionState, isA<ClientConnectionDisconnected>());
    transport.emitInbound(_request(fsReadTextFileMethod, _readParams));
    await pumpEventQueue();

    expect(files.calls, ['read $_path']);
    expect(_answer(transport).error, isNull);
    expect(ignored(), isEmpty);
  });

  // Фейк после обрыва принимает и отправку, поэтому ложную ошибку отправки и
  // сам факт доставки кадра после сбоя видно только на настоящем транспорте.
  test(
    'WebSocket: запись следом за кадром не в формате JSON не выполняется',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((request) async {
        final socket = await WebSocketTransformer.upgrade(request);
        socket.listen((frame) {
          final message = jsonDecode(frame as String) as Map<String, Object?>;
          void answer(Map<String, Object?> result) => socket.add(
            jsonEncode({
              'jsonrpc': '2.0',
              'id': message['id'],
              'result': result,
            }),
          );
          switch (message['method']) {
            case initializeMethod:
              answer(const {'protocolVersion': 1});
            case sessionNewMethod:
              answer(const {'sessionId': 'session-1'});
              socket
                ..add('not json')
                ..add(
                  jsonEncode(
                    _request(fsWriteTextFileMethod, _writeParams).toJson(),
                  ),
                );
          }
        });
      });
      final transport = WebSocketAcpTransport(
        WebSocketAcpTransportConfig(
          uri: Uri.parse('ws://127.0.0.1:${server.port}'),
        ),
      );
      // Кадр доставлен клиенту: без исправления тест падает на проверке, а не по
      // таймауту.
      final delivered = transport.inbound.firstWhere(
        (m) => m is JsonRpcRequest,
      );
      await client.connect(transport);
      await CreateSession(client)(
        const CreateSessionCommand(cwd: '/workspace'),
      ).run();
      await delivered;
      await pumpEventQueue();

      expect(client.connectionState, isA<ClientConnectionFailed>());
      expectRequestIgnored(fsWriteTextFileMethod, generation: 1);
    },
  );
}

final _readParams = const ReadTextFileRequest(
  sessionId: SessionId('session-1'),
  path: _path,
).toJson();

final _writeParams = const WriteTextFileRequest(
  sessionId: SessionId('session-1'),
  path: _path,
  content: _content,
).toJson();

JsonRpcMessage _request(String method, Map<String, Object?> params) =>
    JsonRpcMessage.request(
      id: const JsonRpcId.integer(7),
      method: method,
      params: params,
    );

JsonRpcResponse _answer(FakeAcpTransport transport) =>
    transport.sentMessages.single as JsonRpcResponse;

/// Создаёт `session-1` с папкой `/workspace` и очищает отправленное.
Future<void> _createSession(
  AcpClientApplication client,
  FakeAcpTransport transport,
) async {
  transport.drainSentMessages();
  final created = CreateSession(client)(
    const CreateSessionCommand(cwd: '/workspace'),
  ).run();
  await pumpEventQueue();
  transport.emitInbound(
    JsonRpcMessage.response(
      id: (transport.sentMessages.single as JsonRpcRequest).id,
      result: const NewSessionResponse(
        sessionId: SessionId('session-1'),
      ).toJson(),
    ),
  );
  await created;
  transport.drainSentMessages();
}

/// Порт файлов, который только записывает вызовы.
final class _RecordingFiles implements TextFileReader, TextFileWriter {
  final calls = <String>[];

  @override
  Future<String> readText({required String path, int? line, int? limit}) async {
    calls.add('read $path');
    return '';
  }

  @override
  Future<void> writeText({
    required String path,
    required String content,
  }) async {
    calls.add('write $path');
  }
}
