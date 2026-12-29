// D3. Локальный процесс ssh и адаптеры хоста не должны получить путь агента.
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart'
    show StdioAcpTransportConfig;
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

void main() {
  for (final supported in [true, false]) {
    test(
      'сбой закрытия не блокирует повтор (есть резолвер: $supported)',
      () async {
        final app = AcpClientApplication(transport: FakeAcpTransport());
        addTearDown(app.dispose);
        var opens = 0;
        final kit = ClientWorkspace(
          backend: AcpClientBackend(app),
          resolvers: [
            ConfigTransportResolver(
              stdio: (_) =>
                  ++opens == 1 ? _FailFirstClose() : FakeAcpTransport(),
            ),
          ],
        );
        addTearDown(kit.dispose);
        const local = StdioProfile(
          id: 'local',
          label: 'Local',
          command: 'agent',
        );
        final cwd = RemoteCwd.parse('/work');
        final remote = local.copyWith(remoteCwd: cwd);
        final target = supported
            ? remote
            : WebSocketProfile(
                id: 'ws',
                label: 'WS',
                uri: Uri.parse('wss://example.test'),
                remoteCwd: cwd,
              );
        await kit.connect(local, projectDirectory: '/work');
        final failure = kit.diagnostics.firstWhere(
          (d) => d.source == 'disconnect',
        );
        await expectLater(
          kit.connect(target, projectDirectory: '/work'),
          supported
              ? throwsStateError
              : throwsA(isA<UnsupportedConnectionProfileException>()),
        );
        expect(opens, 1);
        await failure.timeout(const Duration(seconds: 3));
        await kit.connect(remote, projectDirectory: '/work');
        expect(kit.current.connection, isA<Connected>());
        expect(opens, 2);
      },
    );
  }

  test(
    'SSH, reconnect и возврат к локальному профилю выбирают адаптеры заново',
    () async {
      final files = _Files();
      final app = AcpClientApplication(
        transport: FakeAcpTransport(),
        terminalProcessRunner: FakeTerminalProcessRunner(),
        textFileReader: files,
        textFileWriter: files,
      );
      addTearDown(app.dispose);
      late FakeAcpTransport transport;
      late StdioAcpTransportConfig config;
      final kit = ClientWorkspace(
        backend: AcpClientBackend(app),
        resolvers: [
          ConfigTransportResolver(
            stdio: (value) {
              config = value;
              return transport = FakeAcpTransport();
            },
          ),
        ],
      );
      addTearDown(kit.dispose);
      void check({required bool local}) {
        final init = transport.sentMessages
            .whereType<JsonRpcRequest>()
            .singleWhere((r) => r.method == initializeMethod);
        final caps = InitializeRequest.fromJson(init.params).clientCapabilities;
        expect(caps.fs.readTextFile, local);
        expect(caps.fs.writeTextFile, local);
        expect(caps.terminal, local);
        expect(config.cwd, local ? '/work' : null);
        expect(config.args, ['-T', 'host', 'agent']);
      }

      const local = StdioProfile(
        id: 'agent',
        label: 'Agent',
        command: 'ssh',
        args: ['-T', 'host', 'agent'],
        runInProjectDirectory: true,
      );
      final remote = local.copyWith(
        runInProjectDirectory: false,
        remoteCwd: RemoteCwd.parse('/work'),
      );
      await kit.connect(local, projectDirectory: '/work');
      check(local: true);
      await kit.connect(remote, projectDirectory: '/work');
      check(local: false);
      await kit.reconnect();
      check(local: false);
      await kit.reconnect(profile: local, projectDirectory: '/work');
      check(local: true);
    },
  );
}

final class _Files implements TextFileReader, TextFileWriter {
  @override
  Future<String> readText({required String path, int? line, int? limit}) =>
      throw StateError('unexpected read');
  @override
  Future<void> writeText({required String path, required String content}) =>
      throw StateError('unexpected write');
}

/// Транспорт закрыт, но первая попытка сообщает об ошибке завершения.
final class _FailFirstClose implements AcpTransport {
  final _inner = FakeAcpTransport();
  var _failed = false;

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
    if (!_failed) {
      _failed = true;
      throw StateError('close failed');
    }
  }
}
