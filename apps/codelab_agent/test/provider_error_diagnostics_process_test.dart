import 'dart:io';

import 'package:test/test.dart';

import 'support/agent_process.dart';

/// Режим диагностики ошибок провайдера в процессе `codelab-agent serve
/// --stdio` (agent-binary «Режим диагностики ошибок провайдера в бинаре»,
/// сценарии «Режим выключен по умолчанию», «Флаг включает тело», «Тело в
/// файле лога»; design.md change `log-provider-error-body`, D3). Интеграционный
/// тест на Dart VM (`AGENTS.md` §21): процесс бинаря и локальный HTTP-сервер
/// провайдера. `CODELAB_HOME` — временный каталог.
void main() {
  late Directory temp;
  late String home;
  late HttpServer provider;

  const marker = 'PARAM-MARKER-5c1e';

  setUp(() async {
    temp = Directory.systemTemp.createTempSync('codelab_agent_llm_err_proc_');
    home = '${temp.path}/home';
    Directory(home).createSync();
    Process.runSync('/bin/chmod', ['700', home]);
    provider = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    provider.listen((request) async {
      await request.drain<void>();
      request.response
        ..statusCode = 400
        ..headers.contentType = ContentType.json
        ..write(
          '{"error":{"code":400,"message":"Provider returned error",'
          '"metadata":{"provider_name":"Anthropic","raw":'
          '"{\\"error\\":{\\"message\\":\\"bad tool input\\",'
          '\\"param\\":\\"$marker\\"}}"}}}',
        );
      await request.response.close();
    });
  });

  tearDown(() async {
    await provider.close(force: true);
    temp.deleteSync(recursive: true);
  });

  Future<AgentProcess> start(
    List<String> extra, {
    Map<String, String> environment = const {},
  }) async {
    File('$home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: http://127.0.0.1:${provider.port}/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
    final agent = await AgentProcess.start(
      ['serve', '--stdio', ...extra],
      environment: {
        'CODELAB_HOME': home,
        'CODELAB_SECRET_CODELAB_P': 'sk-test-0123456789abcdef',
        ...environment,
      },
      workingDirectory: temp.path,
    );
    addTearDown(() async {
      agent.kill(ProcessSignal.sigkill);
      await agent.exitCode;
    });
    return agent;
  }

  Map<String, Object?> request(int id, String method, Object? params) => {
    'jsonrpc': '2.0',
    'id': id,
    'method': method,
    'params': params,
  };

  Future<Map<String, Object?>> turn(AgentProcess agent) async {
    agent.sendJson(request(1, 'initialize', {'protocolVersion': 1}));
    await agent.responseTo(1);
    agent.sendJson(
      request(2, 'session/new', {'cwd': temp.path, 'mcpServers': <Object?>[]}),
    );
    final sessionId =
        ((await agent.responseTo(2))['result']! as Map)['sessionId'];
    agent.sendJson(
      request(3, 'session/prompt', {
        'sessionId': sessionId,
        'prompt': [
          {'type': 'text', 'text': 'Hi'},
        ],
      }),
    );
    return agent.responseTo(3);
  }

  Future<void> finish(AgentProcess agent) async {
    await agent.closeStdin();
    expect(await agent.exitCode, 0);
  }

  test('режим выключен по умолчанию: запись есть, маркера нет', () async {
    final agent = await start(
      const [],
      environment: {'CODELAB_LOG_LEVEL': 'debug'},
    );

    final answer = await turn(agent);
    await finish(agent);

    expect(answer['error'], isNotNull);
    expect(agent.stderrText, contains('llm.provider_error'));
    expect(agent.stderrText, isNot(contains('llm.provider_error.body')));
    expect(agent.stderrText, isNot(contains(marker)));
    expect(agent.stdoutText, isNot(contains(marker)));
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('флаг включает тело при уровне лога по умолчанию', () async {
    final agent = await start(['--debug-llm-errors']);

    final answer = await turn(agent);
    await finish(agent);

    expect(
      'llm.provider_error.body_enabled'.allMatches(agent.stderrText),
      hasLength(1),
    );
    // stderr — читаемые строки `<время> <уровень> <событие> {поля}`; файл
    // лога — JSON Lines.
    expect(agent.stderrText, contains(' info llm.provider_error.body {'));
    expect(agent.stderrText, contains(marker));
    // Тело — только в логе: ответ ACP его не несёт.
    expect('${answer['error']}', isNot(contains(marker)));
    expect(agent.stdoutText, isNot(contains(marker)));
  }, timeout: const Timeout(Duration(seconds: 120)));

  test('тело в файле лога 0600, других файлов в logs нет', () async {
    final log = '${temp.path}/agent.log';
    final agent = await start(['--debug-llm-errors', '--log-file', log]);

    await turn(agent);
    await finish(agent);

    final file = File(log);
    expect(
      file.readAsStringSync(),
      contains('"event":"llm.provider_error.body"'),
    );
    expect(file.statSync().mode & 0x1FF, 0x180);
    final logs = Directory('$home/logs');
    expect(
      logs.existsSync() ? logs.listSync() : const <FileSystemEntity>[],
      isEmpty,
    );
  }, timeout: const Timeout(Duration(seconds: 120)));
}
