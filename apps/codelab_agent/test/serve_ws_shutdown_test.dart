import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent/src/serve/serve_ws.dart';
import 'package:codelab_agent/src/serve/signals.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/agent_process.dart';
import 'support/build_host.dart';

/// Остановка и приём соединений `serve --ws` при сбоях слушающего сокета.
void main() {
  late Directory temp;
  late RecordingLogger logger;
  late AgentHost host;
  late ServeOptions options;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('agent_ws_shutdown_');
    addTearDown(() => temp.delete(recursive: true));
    options = parseServeArgs(
      [
        'serve',
        '--ws',
        '--port',
        '0',
        '--llm-script',
        '$appDirectory/test/llm_scripts/hello.json',
      ],
      environment: {'CODELAB_HOME': temp.path},
    );
    logger = RecordingLogger();
    host = await buildHost(options, cwd: temp.path, logger: logger);
  });

  /// Сервер на [socket] и функция, которая останавливает его как сигнал.
  (Future<int>, void Function(int code)) start(ServerSocket socket) {
    late void Function(int code) stop;
    final code = serveWs(
      host,
      options,
      {'CODELAB_AGENT_TOKEN': 'secret-token'},
      logger,
      bind: (_, _) async => socket,
      watchSignals: (onStop) {
        stop = onStop;
        return StopSignals([]);
      },
    );
    return (code, (value) => stop(value));
  }

  test('the host stops even when the socket fails to close', () async {
    final (code, stop) = start(_FakeServerSocket());
    final failed = expectLater(
      code,
      throwsA(
        isA<HostShutdownException>().having((e) => e.step, 'step', 'socket'),
      ),
    );
    await pumpEventQueue();

    stop(143);
    await failed;

    await expectLater(
      host.core.runtime.createSession(SessionSpec(cwd: temp.path)),
      throwsA(isA<CancelledException>()),
      reason: 'the runtime is disposed',
    );
    final record = logger.eventsOf('serve.shutdown.failed').single;
    expect(record.fields, {
      'step': 'socket',
      'error_class': 'FileSystemException',
    });
    expect(record.error, isNull);
  });

  // `dart:io` после ошибки слушающего сокета закрывает его: порт потерян, и
  // живой процесс без порта хуже остановки, которую увидит супервизор.
  test('losing the port stops the agent with code 1', () async {
    final socket = _FakeServerSocket(failOnClose: false);
    final (code, _) = start(socket);
    await pumpEventQueue();

    socket.accepted.addError(const SocketException('accept: /secret/path'));
    unawaited(socket.accepted.close());

    expect(await code.timeout(const Duration(seconds: 5)), 1);
    final record = logger.eventsOf('serve.ws.listen_failed').single;
    expect(record.fields, {'error_class': 'SocketException'});
    expect(record.error, isNull);
    await expectLater(
      host.core.runtime.createSession(SessionSpec(cwd: temp.path)),
      throwsA(isA<CancelledException>()),
      reason: 'the runtime is disposed',
    );
  });

  test('a dead client socket is dropped and accepting goes on', () async {
    final socket = _FakeServerSocket(failOnClose: false);
    final (code, stop) = start(socket);
    await pumpEventQueue();

    final dead = [_DeadSocket(), _DeadSocket()];
    dead.forEach(socket.accepted.add);
    await pumpEventQueue();

    expect(dead.map((s) => s.destroyed), [true, true]);
    final records = logger.eventsOf('serve.ws.accept_failed');
    expect(records.map((r) => r.fields), [
      {'error_class': 'OSError'},
      {'error_class': 'OSError'},
    ]);
    stop(143);
    expect(await code, 143);
    expect(logger.eventsOf('serve.ws.listen_failed'), isEmpty);
  });
}

/// Слушающий сокет без сети: соединения и ошибки приёма подаёт тест.
final class _FakeServerSocket extends StreamView<Socket>
    implements ServerSocket {
  factory _FakeServerSocket({bool failOnClose = true}) =>
      _FakeServerSocket._(StreamController<Socket>(), failOnClose);

  _FakeServerSocket._(this.accepted, this._failOnClose)
    : super(accepted.stream);

  final StreamController<Socket> accepted;
  final bool _failOnClose;

  @override
  InternetAddress get address => InternetAddress.loopbackIPv4;

  @override
  int get port => 1;

  @override
  Future<ServerSocket> close() async {
    unawaited(accepted.close());
    if (_failOnClose) {
      throw const FileSystemException('close failed', '/secret/path');
    }
    return this;
  }
}

/// Принятый сокет, который клиент уже сбросил: настройка даёт ошибку ОС.
final class _DeadSocket extends StreamView<Uint8List> implements Socket {
  _DeadSocket() : super(const Stream.empty());

  var destroyed = false;

  @override
  InternetAddress get address => InternetAddress.loopbackIPv4;

  @override
  bool setOption(SocketOption option, bool enabled) =>
      throw const OSError('Invalid argument', 22);

  @override
  void destroy() => destroyed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('unexpected ${invocation.memberName}');
}
