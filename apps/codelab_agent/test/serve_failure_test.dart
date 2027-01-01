import 'dart:io';

import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent/src/serve/serve_failure.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

/// Сбой соединения в логе `serve` не несёт текста чужих ошибок (§16).
void main() {
  test('a foreign error is logged by its class only', () {
    final logger = RecordingLogger();

    logServeFailure(
      logger,
      'serve.stdio.failed',
      const FileSystemException('write failed', '/secret/path'),
      StackTrace.current,
    );

    final record = logger.records.single;
    expect(record.event, 'serve.stdio.failed');
    expect(record.level, LogLevel.error);
    expect(record.fields, {'error_class': 'FileSystemException'});
    expect(record.error, isNull);
    expect(record.stack, isNotNull);
  });

  test('a transport error keeps its fixed text without the cause', () {
    final logger = RecordingLogger();

    logServeFailure(
      logger,
      'serve.ws.connection_failed',
      const AcpTransportException(
        code: AcpTransportErrorCode.sendFailed,
        message: 'Failed to send an ACP message over WebSocket.',
        cause: FileSystemException('write failed', '/secret/path'),
      ),
      StackTrace.current,
      fields: {'remote': '127.0.0.1'},
    );

    final record = logger.records.single;
    expect(record.fields, {
      'remote': '127.0.0.1',
      'error_class': 'AcpTransportException',
    });
    expect(record.error, contains('Failed to send an ACP message'));
    expect(record.error, isNot(contains('/secret/path')));
  });
}
