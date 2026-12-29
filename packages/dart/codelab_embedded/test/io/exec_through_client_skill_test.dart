@TestOn('vm')
library;

import 'dart:io';

import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/io.dart';
import 'package:test/test.dart';

import '../support/acp_client.dart';
import '../support/openai_script.dart';

/// Скрипт навыка при исполнении через клиента (change
/// `show-embedded-exec-output`, задача 1.18; embedded-agent «Локальное
/// исполнение и containment», сценарий «Скрипт навыка при исполнении через
/// клиента»; design.md D2 «`execOnHost` при исполнении через клиента»;
/// capability `agent-skills`, Q23 (а)).
///
/// Почему: клиент ограничивает `cwd` `terminal/create` рабочей папкой
/// (`AGENTS.md` §10), поэтому при `execThroughClient` `exec` с `cwd` в каталоге
/// навыка вне рабочей папки отклоняется инструментом до запроса клиенту, а при
/// выключенном флаге идёт локально, как раньше. Тест в `test/io/`: навыки
/// пользователя читает только настольный открыватель (`scriptedEmbeddedAgentOpener`
/// их не читает, D19 `add-agent-skills`).
///
/// Стражи (зелёные с первого запуска): код уже ставит `execOnHost` по
/// выбранному env сервера (`agent_server.dart`, `_wire`).
void main() {
  late Directory temp;
  late String home;
  late String project;
  late RecordingLogger logger;
  EmbeddedAgent? agent;
  TestAcpClient? client;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_execclient_skill_');
    home = '${temp.path}/home';
    Directory(home).createSync();
    Process.runSync('/bin/chmod', ['700', home]);
    Directory('${temp.path}/userhome').createSync();
    project = (Directory(
      '${temp.path}/project',
    )..createSync()).resolveSymbolicLinksSync();
    logger = RecordingLogger();
    File('$home/config.yaml').writeAsStringSync('''
providers:
  p:
    kind: openai-compatible
    base_url: https://p.test/v1
    api_key_secret: codelab/p
    models:
      m: {}
agent:
  default_model: p/m
''');
  });

  tearDown(() async {
    await client?.close();
    await agent?.dispose();
    agent = client = null;
    temp.deleteSync(recursive: true);
  });

  /// Навык пользователя со скриптом; возвращает канонический каталог.
  String writeSkill() {
    final dir = Directory('$home/skills/release-notes/scripts')
      ..createSync(recursive: true);
    File('$home/skills/release-notes/SKILL.md').writeAsStringSync(
      '---\nname: release-notes\ndescription: Does the thing\n---\nSteps.\n',
    );
    File('${dir.path}/x.sh').writeAsStringSync('pwd\n');
    return Directory('$home/skills/release-notes').resolveSymbolicLinksSync();
  }

  /// Открывает агента, зовёт `exec` с `cwd` в каталоге навыка.
  Future<(String, OpenAiScript)> runSkillExec({
    required bool throughClient,
  }) async {
    final dir = writeSkill();
    final script = OpenAiScript([
      OpenAiStep.tool('c1', 'exec', {'command': 'sh scripts/x.sh', 'cwd': dir}),
    ]);
    final opened = await localEmbeddedAgentOpener(
      environment: {
        'CODELAB_HOME': home,
        'HOME': '${temp.path}/userhome',
        'CODELAB_SECRET_CODELAB_P': 'sk-test-0123456789',
      },
      logger: logger,
      httpClient: script.client,
      execThroughClient: throughClient,
    )(cwd: project, hostProfile: 'embedded-cli');
    agent = opened;
    client = TestAcpClient(opened.clientTransport);
    await client!.start();
    await client!.initialize();
    client!.handlers['session/request_permission'] = (_) => {
      'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
    };
    client!.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
    client!.handlers['terminal/wait_for_exit'] = (_) => {'exitCode': 0};
    client!.handlers['terminal/output'] = (_) => {
      'output': '',
      'truncated': false,
      'exitStatus': {'exitCode': 0},
    };
    client!.handlers['terminal/release'] = (_) => <String, Object?>{};
    final session = await client!.newSession(project);
    await client!.prompt(session, 'go');
    return (session, script);
  }

  List<String> terminalMethods() => [
    for (final m in client!.agentRequests)
      if (m.startsWith('terminal/')) m,
  ];

  test('STRAZH: execThroughClient — exec with cwd in the skill directory '
      'outside the project is a tool error with the hint, no '
      'terminal/create', () async {
    final (_, script) = await runSkillExec(throughClient: true);

    final result = lastToolResultOf(script.bodies.last)!;
    expect(result, contains('absolute path'));
    expect(terminalMethods(), isEmpty);
  });

  test('STRAZH: without the flag the same call runs locally in the skill '
      'directory', () async {
    final (_, script) = await runSkillExec(throughClient: false);

    final result = lastToolResultOf(script.bodies.last)!;
    expect(result, contains('/skills/release-notes'));
    expect(result, isNot(contains('outside the workspace')));
    expect(terminalMethods(), isEmpty);
  });
}
