// Журнал завершения дерева stdio-агента (change
// `add-client-process-tree-termination`, D8; agent-transports «Stdio
// transport»): `ioTransportResolver(logger:)` и `stdioTreeLogger`.
@TestOn('!windows')
library;

import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:codelab_process/codelab_process.dart';
import 'package:test/test.dart';

import '../support/recording_logger.dart';

void main() {
  group('stdioTreeLogger', () {
    test('writes info with counts and snapshot, component transport', () {
      final logger = RecordingLogger();

      stdioTreeLogger(logger)(
        const ProcessTreeTermination(
          descendants: 2,
          killed: 1,
          snapshot: ProcessTreeStatus.ok,
        ),
      );

      final entry = logger.entries.single;
      expect(entry.event, 'stdio_agent_tree_terminated');
      expect(entry.level, 'info');
      expect(entry.context, {
        'component': 'transport',
        'descendants': 2,
        'killed': 1,
        'snapshot': 'ok',
      });
    });

    test('failed snapshot is a warning', () {
      final logger = RecordingLogger();

      stdioTreeLogger(logger)(
        const ProcessTreeTermination(
          descendants: 0,
          killed: 0,
          snapshot: ProcessTreeStatus.failed,
        ),
      );

      expect(logger.entries.single.level, 'warning');
      expect(logger.entries.single.context['snapshot'], 'failed');
    });

    test('a throwing logger does not propagate', () {
      expect(
        () => stdioTreeLogger(ThrowingLogger())(
          const ProcessTreeTermination(
            descendants: 1,
            killed: 0,
            snapshot: ProcessTreeStatus.ok,
          ),
        ),
        returnsNormally,
      );
    });
  });

  test('ioTransportResolver(logger:) logs the tree of an agent that ignores '
      'EOF, without pid, command or arguments', () async {
    final logger = RecordingLogger();
    final resolver = ioTransportResolver(logger: logger);
    final transport = await resolver.open(
      const StdioProfile(
        id: 'p',
        label: 'p',
        command: 'sh',
        args: ['-c', 'sleep 60 & wait'],
      ),
      projectDirectory: '.',
    );

    await transport.start();
    await transport.close();

    final entry = logger.entries.singleWhere(
      (e) => e.event == 'stdio_agent_tree_terminated',
    );
    expect(entry.context['component'], 'transport');
    expect(entry.context['snapshot'], 'ok');
    expect(entry.context['descendants'], greaterThanOrEqualTo(1));
    expect(entry.context.keys.toSet(), {
      'component',
      'descendants',
      'killed',
      'snapshot',
    });
  });

  test('without a logger the resolver stays silent', () async {
    final transport = await ioTransportResolver().open(
      const StdioProfile(
        id: 'p',
        label: 'p',
        command: 'sh',
        args: ['-c', 'sleep 60 & wait'],
      ),
      projectDirectory: '.',
    );

    await transport.start();
    await transport.close();
  });
}
