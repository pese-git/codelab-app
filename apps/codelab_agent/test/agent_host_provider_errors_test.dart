import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_transports/codelab_acp_transports.dart';
import 'package:codelab_agent/codelab_agent.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support/acp_peer.dart';
import 'support/build_host.dart';

/// Режим диагностики ошибок провайдера в хосте `codelab-agent` (agent-binary
/// «Режим диагностики ошибок провайдера в бинаре»; design.md change
/// `log-provider-error-body`, D3). Хост поднимается в процессе теста, HTTP —
/// `MockClient`, `CODELAB_HOME` — временный.
void main() {
  late Directory temp;
  late String home;

  const marker = 'PARAM-MARKER-5c1e';

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_agent_llm_errors_');
    home = '${temp.path}/home';
    Directory(home).createSync();
    Process.runSync('/bin/chmod', ['700', home]);
  });

  tearDown(() => temp.deleteSync(recursive: true));

  const providerConfig = '''
providers:
  p:
    kind: openai-compatible
    base_url: https://p.test/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''';

  final body = jsonEncode({
    'error': {
      'code': 400,
      'message': 'Provider returned error',
      'metadata': {
        'provider_name': 'Anthropic',
        'raw': jsonEncode({
          'error': {'message': 'bad tool input', 'param': marker},
        }),
      },
    },
  });

  Future<RecordingLogger> run(
    List<String> args, {
    Map<String, String> environment = const {},
  }) async {
    final path = (File(
      '${temp.path}/c.yaml',
    )..writeAsStringSync(providerConfig)).path;
    final logger = RecordingLogger();
    final client = MockClient.streaming((request, stream) async {
      await stream.drain<void>();
      return http.StreamedResponse(
        Stream.value(utf8.encode(body)),
        400,
        headers: const {'content-type': 'application/json'},
      );
    });
    final host = await buildHost(
      cwd: temp.path,
      parseServeArgs(
        ['serve', '--stdio', '--config', path, ...args],
        environment: {
          'CODELAB_HOME': home,
          'CODELAB_SECRET_CODELAB_P': 'sk-test-0123456789abcdef',
          ...environment,
        },
      ),
      logger: logger,
      httpClient: client,
    );
    final link = InProcessAcpLink();
    unawaited(host.createServer().serve(link.agent));
    await link.client.start();
    addTearDown(() => host.shutdown(grace: Duration.zero));
    final peer = AcpPeer(link.client);
    final session = await peer.openSession(temp.path);
    try {
      await peer.prompt(session, 'hi');
    } on AcpCallFailed {
      // Ход завершается ошибкой провайдера: так и задумано.
    }
    return logger;
  }

  String dump(RecordingLogger logger, {String? only}) => [
    for (final r in logger.records)
      if (only == null || r.event == only) '${r.event} ${r.fields} ${r.error}',
  ].join('\n');

  test(
    'режим выключен по умолчанию: запись есть, маркера и тела нет',
    () async {
      final logger = await run(const []);

      expect(logger.eventsOf('llm.provider_error'), hasLength(1));
      expect(logger.eventsOf('llm.provider_error.body'), isEmpty);
      expect(logger.eventsOf('llm.provider_error.body_enabled'), isEmpty);
      expect(dump(logger), isNot(contains(marker)));
    },
  );

  for (final (label, args, environment) in [
    ('--debug-llm-errors', ['--debug-llm-errors'], <String, String>{}),
    (
      'CODELAB_DEBUG_LLM_ERRORS=1',
      <String>[],
      {'CODELAB_DEBUG_LLM_ERRORS': '1'},
    ),
  ]) {
    test('$label: одна запись body_enabled и тело с маркером', () async {
      final logger = await run(args, environment: environment);

      final enabled = logger.eventsOf('llm.provider_error.body_enabled');
      expect(enabled, hasLength(1));
      expect(enabled.single.level, LogLevel.warning);
      expect(enabled.single.fields, isEmpty);
      final record = logger.eventsOf('llm.provider_error.body').single;
      expect(record.level, LogLevel.info);
      expect(record.fields['body'], contains(marker));
      expect(dump(logger, only: 'llm.provider_error'), isNot(contains(marker)));
    });
  }
}
