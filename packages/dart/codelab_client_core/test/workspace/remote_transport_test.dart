// D3. Локальный процесс ssh и адаптеры хоста не должны получить путь агента.
import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_acp_transports/codelab_acp_transports.dart'
    show StdioAcpTransportConfig;
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

void main() {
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
