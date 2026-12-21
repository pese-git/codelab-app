import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcMessageWire;
import 'package:codelab_agent_io/testing.dart' show rewriteUntil;
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/io.dart';
import 'package:http/http.dart' as web;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../support/acp_client.dart';
import '../support/signal_logger.dart';

/// Режим диагностики ошибок провайдера встроенного агента (embedded-agent
/// «Режим диагностики ошибок провайдера встроенного агента»; design.md change
/// `log-provider-error-body`, D3, D11). Всё во временном каталоге, сети нет —
/// `MockClient`; событиям ждём сигналом журнала, а не временем.
void main() {
  const marker = 'PARAM-MARKER-5c1e';

  late Directory temp;
  late String home;
  late Directory project;
  late SignalLogger logger;
  EmbeddedAgent? agent;
  TestAcpClient? client;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_embedded_llm_errors_');
    home = '${temp.path}/home';
    Directory(home).createSync();
    Process.runSync('/bin/chmod', ['700', home]);
    project = Directory('${temp.path}/project')..createSync();
    logger = SignalLogger();
  });

  tearDown(() async {
    await client?.close();
    await agent?.dispose();
    agent = client = null;
    temp.deleteSync(recursive: true);
  });

  String config({String tail = ''}) => '''
providers:
  p:
    kind: openai-compatible
    base_url: https://p.test/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
$tail''';

  void writeConfig(String yaml) =>
      File('$home/config.yaml').writeAsStringSync(yaml);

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

  /// Ответ `400` с маркером в `metadata.raw`: не повторяется и завершает ход.
  web.Client rejectingClient() => MockClient.streaming((request, stream) async {
    await stream.drain<void>();
    return web.StreamedResponse(
      Stream.value(utf8.encode(body)),
      400,
      headers: const {'content-type': 'application/json'},
    );
  });

  Future<String> open({
    Map<String, String> environment = const {},
    bool debugLlmErrors = false,
  }) async {
    final opened = await localEmbeddedAgentOpener(
      environment: {
        'CODELAB_HOME': home,
        'CODELAB_SECRET_CODELAB_P': 'sk-test-0123456789abcdef',
        ...environment,
      },
      logger: logger,
      httpClient: rejectingClient(),
      debugLlmErrors: debugLlmErrors,
    )(cwd: project.path, hostProfile: 'embedded-cli');
    agent = opened;
    client = TestAcpClient(opened.clientTransport);
    await client!.start();
    await client!.initialize();
    return client!.newSession(project.path);
  }

  Future<void> prompt(String session) async {
    try {
      await client!.prompt(session, 'hi');
    } on StateError {
      // Ход завершается ошибкой провайдера: так и задумано.
    }
  }

  String dump({String? only}) => [
    for (final r in logger.records)
      if (only == null || r.event == only) '${r.event} ${r.fields} ${r.error}',
  ].join('\n');

  String frames() =>
      [for (final m in client!.received) jsonEncode(m.toJson())].join('\n');

  test(
    'без переменной: запись есть, тела и body_enabled нет, маркера нет',
    () async {
      writeConfig(config());
      final session = await open();

      await prompt(session);

      expect(logger.eventsOf('llm.provider_error'), hasLength(1));
      expect(logger.eventsOf('llm.provider_error.body'), isEmpty);
      expect(logger.eventsOf('llm.provider_error.body_enabled'), isEmpty);
      expect(dump(), isNot(contains(marker)));
    },
  );

  for (final (label, environment, debugLlmErrors) in [
    ('CODELAB_DEBUG_LLM_ERRORS=1', {'CODELAB_DEBUG_LLM_ERRORS': '1'}, false),
    ('параметр debugLlmErrors: true', <String, String>{}, true),
  ]) {
    test(
      '$label: body_enabled один раз, тело с маркером только в логе',
      () async {
        writeConfig(config());
        final session = await open(
          environment: environment,
          debugLlmErrors: debugLlmErrors,
        );

        await prompt(session);

        final enabled = logger.eventsOf('llm.provider_error.body_enabled');
        expect(enabled, hasLength(1));
        expect(enabled.single.level, LogLevel.warning);
        expect(enabled.single.fields, isEmpty);
        final record = logger.eventsOf('llm.provider_error.body').single;
        expect(record.fields['body'], contains(marker));
        expect(dump(only: 'llm.provider_error'), isNot(contains(marker)));
        // События клиента и ответ `session/prompt` маркера не несут.
        expect(frames(), isNot(contains(marker)));
        expect(frames(), contains('bad tool input'));
      },
    );
  }

  test('режим переживает перезагрузку конфига', () async {
    writeConfig(config());
    final session = await open(environment: {'CODELAB_DEBUG_LLM_ERRORS': '1'});
    final reloaded = logger.next(
      (event) =>
          event == 'config.reload.applied' || event == 'config.reload.noop',
    );
    await rewriteUntil(
      reloaded,
      (n) => writeConfig(config(tail: '# edit $n\n')),
    );

    await prompt(session);

    expect(logger.eventsOf('llm.provider_error.body'), hasLength(1));
    expect(
      logger.eventsOf('llm.provider_error.body').single.fields['body'],
      contains(marker),
    );
  });
}
