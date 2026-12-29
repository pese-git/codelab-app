@TestOn('vm && !windows')
library;

// Проводка журнала завершения дерева процессов в root scope desktop (задача
// 6.1 change `add-client-process-tree-termination`, D8): раннер `terminal/*`
// и фабрики stdio-транспорта получают логгер клиента, а приложение не зависит
// от `codelab_process` напрямую.
//
// Как устроено: логгер подставляется швом `processLogger`, процессы
// настоящие (`sh`, `sleep`; на Windows тест пропускается).

import 'package:cherrypick/cherrypick.dart' show Scope;
import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_acp_transports/io.dart' show StdioAcpTransport;
import 'package:codelab_client_acp/codelab_client_acp.dart'
    show TerminalProcessRunner;
import 'package:codelab_client_io/codelab_client_io.dart'
    show IoTerminalProcessRunner;
import 'package:codelab_desktop/app/app_scope.dart';
import 'package:codelab_desktop/features/workbench/application/connection_cubit.dart'
    show CodeLabStdioTransportFactory;
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/fake_recent_projects_store.dart';
import '../support/recording_logger.dart';
import '../support/test_app_scope.dart';

void main() {
  late RecordingLogger logger;
  late Scope scope;

  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    logger = RecordingLogger();
    scope = createCodeLabRootScope(
      processLogger: logger,
      recentProjectsStore: FakeRecentProjectsStore(),
      directoryExists: (_) async => true,
    );
    addTearDown(closeCodeLabRootScopeInTest);
  });

  Iterable<Map<String, Object?>> logged(String event) =>
      logger.entries.where((entry) => entry['event'] == event);

  test('terminal runner is IoTerminalProcessRunner that logs the tree '
      'termination with the client logger', () async {
    final runner = scope.resolve<TerminalProcessRunner>();
    expect(runner, isA<IoTerminalProcessRunner>());

    final handle = await runner.start(
      command: 'sh',
      args: const ['-c', 'sleep 60 & wait'],
      env: const {},
      cwd: '.',
    );
    await handle.kill().timeout(const Duration(seconds: 5));

    expect(logged('terminal_process_tree_terminated'), hasLength(1));
  });

  test('stdio factory passes onTreeTerminated: close of an agent that '
      'ignores EOF is logged', () async {
    final transport = scope.resolve<CodeLabStdioTransportFactory>()(
      const StdioAcpTransportConfig(
        command: 'sh',
        args: ['-c', 'sleep 60 & wait'],
      ),
    );
    await transport.start();
    await transport.close();

    final entry = logged('stdio_agent_tree_terminated').single;
    expect(entry['component'], 'transport');
    expect(entry['snapshot'], 'ok');
  });

  test('default transport factory passes onTreeTerminated', () async {
    final transport = scope.resolve<CodeLabTransportFactory>()();

    expect(transport, isA<StdioAcpTransport>());
    expect((transport as StdioAcpTransport).onTreeTerminated, isNotNull);
  });
}
