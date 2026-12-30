import 'dart:async';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:test/test.dart';

import 'application/terminal_output_harness.dart';

void main() {
  late FakeAcpTransport transport;
  late _RecordingTextFileIo fileIo;
  late AcpClientApplication client;
  late RecordingLogger log;

  setUp(() async {
    transport = FakeAcpTransport();
    fileIo = _RecordingTextFileIo();
    log = RecordingLogger();
    client = AcpClientApplication(
      transport: FakeAcpTransport(),
      textFileReader: fileIo,
      textFileWriter: fileIo,
      logger: log,
    );
    // Без `connect` обрыв не меняет состояние соединения; `connect` на уже
    // привязанном транспорте закрыл бы его, поэтому в конструкторе заглушка.
    await client.connect(transport);
    transport.drainSentMessages();
    await _createSession(client, transport);
    transport.drainSentMessages();
  });

  tearDown(() async {
    await client.dispose();
    await transport.close();
  });

  test('reads a file within the session working directory', () async {
    fileIo.contentToReturn = 'print("hi")\n';

    transport.emitInbound(
      _readRequest(id: 1, path: '/workspace/src/main.py', line: 2, limit: 10),
    );
    await _pump();

    expect(fileIo.readCalls, [
      const (path: '/workspace/src/main.py', line: 2, limit: 10),
    ]);
    final response = transport.sentMessages.single as JsonRpcResponse;
    expect(response.id, const JsonRpcId.integer(1));
    expect(
      ReadTextFileResponse.fromJson(response.result),
      const ReadTextFileResponse(content: 'print("hi")\n'),
    );
  });

  test('rejects a read whose path escapes the working directory without '
      'touching the filesystem adapter', () async {
    transport.emitInbound(
      _readRequest(id: 2, path: '/workspace/../etc/passwd'),
    );
    await _pump();

    expect(fileIo.readCalls, isEmpty);
    final response = transport.sentMessages.single as JsonRpcResponse;
    expect(response.id, const JsonRpcId.integer(2));
    expect(response.error, isNotNull);
    expect(response.error!.code, jsonRpcInvalidParamsCode);
  });

  test('writes a file within the session working directory immediately, with '
      'no approval request and no pending state', () async {
    transport.emitInbound(
      _writeRequest(
        id: 3,
        path: '/workspace/config.json',
        content: '{"debug":true}',
      ),
    );
    await _pump();

    expect(fileIo.writeCalls, [
      const (path: '/workspace/config.json', content: '{"debug":true}'),
    ]);
    final response = transport.sentMessages.single as JsonRpcResponse;
    expect(response.id, const JsonRpcId.integer(3));
    expect(response.error, isNull);
    expect(
      WriteTextFileResponse.fromJson(response.result),
      const WriteTextFileResponse(),
    );
    expect(
      client.sessionById(const SessionId('session-1'))?.status,
      SessionLifecycleStatus.active,
    );
  });

  test('rejects a write whose path escapes the working directory without '
      'touching the filesystem adapter', () async {
    transport.emitInbound(
      _writeRequest(id: 4, path: '/etc/passwd', content: 'evil'),
    );
    await _pump();

    expect(fileIo.writeCalls, isEmpty);
    final response = transport.sentMessages.single as JsonRpcResponse;
    expect(response.id, const JsonRpcId.integer(4));
    expect(response.error, isNotNull);
    expect(response.error!.code, jsonRpcInvalidParamsCode);
  });

  // ACP ErrorCode resource_not_found (docs/protocols/acp/protocol/17-Schema.md):
  // агент отличает «файла нет» от прочих сбоев только по коду -32002
  // (design.md change `add-dart-agent-acp-server`, D15).
  test('a missing file is -32002 Resource not found', () async {
    fileIo.readFailure = const FsNotFoundFailure('/workspace/none.txt');

    transport.emitInbound(_readRequest(id: 6, path: '/workspace/none.txt'));
    await _pump();

    final response = transport.sentMessages.single as JsonRpcResponse;
    expect(response.error!.code, -32002);
    expect(response.error!.message, 'Resource not found');
  });

  test('maps an IO failure from the write adapter to a typed error response '
      'without crashing the application', () async {
    fileIo.writeFailure = const FsIoFailure('disk is full');

    transport.emitInbound(
      _writeRequest(id: 5, path: '/workspace/big.bin', content: 'data'),
    );
    await _pump();

    final response = transport.sentMessages.single as JsonRpcResponse;
    expect(response.id, const JsonRpcId.integer(5));
    expect(response.error, isNotNull);
    expect(response.error!.code, jsonRpcInternalErrorCode);
    expect(response.error!.message, isNotEmpty);

    // The application is still usable after the failure.
    expect(
      client.sessionById(const SessionId('session-1'))?.status,
      SessionLifecycleStatus.active,
    );
  });

  for (final (name, request) in [
    ('read', _readRequest(id: 7, path: '/workspace/a', session: 'other')),
    (
      'write',
      _writeRequest(
        id: 7,
        path: '/workspace/a',
        content: 'x',
        session: 'other',
      ),
    ),
  ]) {
    test('$name for an unknown session is -32602 and skips the port', () async {
      transport.emitInbound(request);
      await _pump();

      expect(fileIo.readCalls, isEmpty);
      expect(fileIo.writeCalls, isEmpty);
      final response = transport.sentMessages.single as JsonRpcResponse;
      expect(response.error!.code, jsonRpcInvalidParamsCode);
    });
  }

  /// Ответ на запрос 8 не отправлен, но виден в журнале: операция уже началась.
  void expectResponseIgnored(String name, String reason) {
    final context = log.records
        .where((r) => r.event == 'event_ignored')
        .single
        .context;
    expect(context['kind'], 'fs_response');
    expect(context['reason'], reason);
    expect(context['method'], 'fs/${name}_text_file');
    expect(context['request_id'], '8');
    expect(context['connection_generation'], 1);
    expect('$context', isNot(contains('/workspace')));
  }

  for (final (name, request) in [
    ('read', _readRequest(id: 8, path: '/workspace/a')),
    ('write', _writeRequest(id: 8, path: '/workspace/a', content: 'x')),
  ]) {
    test('an unexpected $name failure is -32603 with a diagnostic', () async {
      fileIo.gate = Completer<void>()..future.ignore();
      transport.emitInbound(request);
      await _pump();
      fileIo.gate!.completeError(StateError('boom'));
      await _pump();

      final response = transport.sentMessages.single as JsonRpcResponse;
      expect(response.error!.code, jsonRpcInternalErrorCode);
      expect(_errors(client, 'application.fs'), hasLength(1));
    });

    // Обрыв без переподключения не меняет поколение: без сверки эпохи потерь
    // ответ ушёл бы в мёртвый транспорт (`AGENTS.md` §9). Подавление видно по
    // отсутствию ошибки отправки в диагностике.
    for (final fails in [false, true]) {
      test('a $name that ${fails ? 'fails' : 'completes'} after the connection '
          'is lost is not answered', () async {
        fileIo.gate = Completer<void>()..future.ignore();
        transport.emitInbound(request);
        await _pump();
        transport.fail(
          AcpTransportException(
            code: AcpTransportErrorCode.disconnected,
            message: 'lost',
          ),
        );
        await _pump();
        expect(client.connectionState, isA<ClientConnectionFailed>());
        fails
            ? fileIo.gate!.completeError(const FsIoFailure('disk is full'))
            : fileIo.gate!.complete();
        await _pump();

        expect(transport.sentMessages, isEmpty);
        expect(_errors(client, 'application.fs'), isEmpty);
        expect(_errors(client, 'application.protocol'), isEmpty);
        expectResponseIgnored(name, 'connection_lost');
      });
    }

    // У нового агента id запросов начинаются заново: ответ старого запроса
    // подменил бы чужой результат.
    for (final lost in [false, true]) {
      test('a $name that completes after ${lost ? 'a loss and ' : ''}a new '
          'connection is not answered there', () async {
        fileIo.gate = Completer<void>();
        transport.emitInbound(request);
        await _pump();
        if (lost) {
          transport.fail(
            AcpTransportException(
              code: AcpTransportErrorCode.disconnected,
              message: 'lost',
            ),
          );
          await _pump();
        }
        final next = FakeAcpTransport();
        await client.connect(next);
        next.drainSentMessages();
        fileIo.gate!.complete();
        await _pump();

        expect(transport.sentMessages, isEmpty);
        expect(next.sentMessages, isEmpty);
        expectResponseIgnored(name, 'stale_generation');
      });
    }

    test('a $name that completes after dispose is not answered', () async {
      fileIo.gate = Completer<void>();
      transport.emitInbound(request);
      await _pump();
      await client.dispose();
      fileIo.gate!.complete();
      await _pump();

      expect(transport.sentMessages, isEmpty);
      expect(_errors(client, 'application.protocol'), isEmpty);
      expectResponseIgnored(name, 'stale_generation');
    });
  }
}

/// Ошибки диагностики клиента из источника [source].
Iterable<DiagnosticEntry> _errors(AcpClientApplication client, String source) =>
    client.diagnostics.where(
      (d) => d.severity == DiagnosticSeverity.error && d.source == source,
    );

final class _RecordingTextFileIo implements TextFileReader, TextFileWriter {
  final readCalls = <({String path, int? line, int? limit})>[];
  final writeCalls = <({String path, String content})>[];
  String contentToReturn = '';
  FsIoFailure? writeFailure;
  FsAccessFailure? readFailure;

  /// Если задан, операция ждёт его: тест рвёт соединение, пока она идёт.
  Completer<void>? gate;

  @override
  Future<String> readText({required String path, int? line, int? limit}) async {
    readCalls.add((path: path, line: line, limit: limit));
    await gate?.future;
    final failure = readFailure;
    if (failure != null) {
      throw failure;
    }
    return contentToReturn;
  }

  @override
  Future<void> writeText({
    required String path,
    required String content,
  }) async {
    writeCalls.add((path: path, content: content));
    await gate?.future;
    final failure = writeFailure;
    if (failure != null) {
      throw failure;
    }
  }
}

JsonRpcRequest _readRequest({
  required int id,
  required String path,
  int? line,
  int? limit,
  String session = 'session-1',
}) {
  return JsonRpcMessage.request(
        id: JsonRpcId.integer(id),
        method: fsReadTextFileMethod,
        params: ReadTextFileRequest(
          sessionId: SessionId(session),
          path: path,
          line: line,
          limit: limit,
        ).toJson(),
      )
      as JsonRpcRequest;
}

JsonRpcRequest _writeRequest({
  required int id,
  required String path,
  required String content,
  String session = 'session-1',
}) {
  return JsonRpcMessage.request(
        id: JsonRpcId.integer(id),
        method: fsWriteTextFileMethod,
        params: WriteTextFileRequest(
          sessionId: SessionId(session),
          path: path,
          content: content,
        ).toJson(),
      )
      as JsonRpcRequest;
}

Future<void> _createSession(
  AcpClientApplication client,
  FakeAcpTransport transport,
) async {
  final future = CreateSession(client)(
    const CreateSessionCommand(cwd: '/workspace'),
  ).run();
  await _pump();
  final request = transport.sentMessages.single as JsonRpcRequest;
  transport.emitInbound(
    JsonRpcMessage.response(
      id: request.id,
      result: const NewSessionResponse(
        sessionId: SessionId('session-1'),
      ).toJson(),
    ),
  );
  await future;
}

Future<void> _pump() => Future<void>.delayed(Duration.zero);
