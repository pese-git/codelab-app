import 'dart:io';

import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent/src/serve/serve_ws.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/agent_process.dart';
import 'support/build_host.dart';

/// Ограничения WebSocket (add-agent-remote-exec, D3). Проверка результата
/// bind не должна зависеть от hosts и открывать внешний порт даже в тесте.
void main() {
  late Directory temp;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('agent_local_ws_');
    addTearDown(() => temp.delete(recursive: true));
  });

  List<String> flags() => [
    'serve',
    '--ws',
    '--host',
    'localhost',
    '--port',
    '0',
    '--local-exec',
    '--workspace-root',
    temp.path,
    '--llm-script',
    '$appDirectory/test/llm_scripts/hello.json',
  ];

  test('короткий токен не попадает в stderr и файл лога', () async {
    const token = 'short-test-token';
    final log = File('${temp.path}/agent.log');
    final agent = await AgentProcess.start(
      [...flags(), '--log-file', log.path],
      environment: {'CODELAB_HOME': temp.path, 'CODELAB_AGENT_TOKEN': token},
    );
    addTearDown(() async {
      agent.kill(ProcessSignal.sigkill);
      await agent.exitCode;
    });
    expect(await agent.exitCode.timeout(const Duration(seconds: 10)), 64);
    await agent.stderrContains('32 bytes');
    for (final text in [agent.stderrText, await log.readAsString()]) {
      expect(
        text,
        contains(
          '--local-exec over --ws needs a token of at least 32 bytes in CODELAB_AGENT_TOKEN',
        ),
      );
      expect(text, isNot(contains(token)));
      expect(text, isNot(contains('serve.ws.listening')));
    }
  });

  test(
    '32 байта UTF-8 достаточны для bind, внешний адрес сразу закрывается',
    () async {
      final options = parseServeArgs(
        flags(),
        environment: {'CODELAB_HOME': temp.path},
      );
      final logger = RecordingLogger();
      final host = await buildHost(options, cwd: temp.path, logger: logger);
      final socket = _ExternalServer();
      final code = await serveWs(
        host,
        options,
        {'CODELAB_AGENT_TOKEN': 'я' * 16},
        logger,
        bind: (address, port) async {
          expect(address, 'localhost');
          expect(port, 0);
          return socket;
        },
      );
      expect(code, 64);
      expect(socket.closed, isTrue);
      expect(logger.eventsOf('serve.ws.listening'), isEmpty);
      expect(
        logger.eventsOf('serve.usage').single.fields['message'],
        '--local-exec over --ws listens only on a loopback address; '
        'reach it through an SSH tunnel or a TLS reverse proxy',
      );
    },
  );
}

final class _ExternalServer implements HttpServer {
  bool closed = false;

  @override
  InternetAddress get address => InternetAddress('192.168.1.5');

  @override
  Future<HttpServer> close({bool force = false}) async {
    closed = true;
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      fail('До закрытия недопустимо обращаться к ${invocation.memberName}');
}
