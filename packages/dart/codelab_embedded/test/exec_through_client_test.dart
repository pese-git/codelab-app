@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:codelab_embedded/testing.dart';
import 'package:test/test.dart';

import 'support/acp_client.dart';

/// Команды встроенного агента через терминал клиента (change
/// `show-embedded-exec-output`, задачи 1.5 и 1.11; embedded-agent «Локальное
/// исполнение и containment»: «Команда через терминал клиента», «Фоновая
/// команда через терминал клиента», «Клиент без terminal», «Файлы без fs/*
/// клиента», «Песочница auto — через клиента»; design.md D3, D12).
///
/// Почему в `codelab_embedded`: проверяется проводка флага
/// `execThroughClient` от открывателя до `AcpServerConfig.shellThroughClient`
/// и сквозное поведение пары `InProcessAcpLink`: файлы остаются на хосте, а
/// `exec` уходит клиенту по `terminal/*`.
///
/// Как устроены тесты: сценарный открыватель (`embedded-cli`, режим `bypass`),
/// кадровый клиент `TestAcpClient`, который отвечает на `terminal/*`.
/// Ожидание — только событиями ответа на запрос, без пауз.
///
/// Красные до реализации 1.6: у `scriptedEmbeddedAgentOpener` нет параметра
/// `execThroughClient` (компиляция падает на недостающем символе). Тесты
/// «Файлы без fs/* клиента» (без флага) и «Песочница auto» — стражи: первый
/// закрепляет прежнее поведение при выключенном флаге, второй — что без ключа
/// `exec_sandbox` команда всё равно идёт через клиента (ключа в схеме ещё нет,
/// change `add-exec-os-write-sandbox` не влит; D12).
void main() {
  late Directory temp;
  late Directory project;
  late RecordingLogger logger;
  EmbeddedAgent? agent;
  TestAcpClient? client;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('codelab_execclient_');
    project = Directory('${temp.path}/project')..createSync();
    File('${project.path}/README.md').writeAsStringSync('# foo\n');
    logger = RecordingLogger();
  });

  tearDown(() async {
    await client?.close();
    await agent?.dispose();
    agent = client = null;
    temp.deleteSync(recursive: true);
  });

  Map<String, Object?> toolStep(String id, String name, Object arguments) => {
    'reply': [
      {
        'toolCall': {'id': id, 'name': name, 'arguments': arguments},
      },
    ],
  };

  Map<String, Object?> text(String text) => {
    'reply': [
      {'text': text},
    ],
  };

  /// Терминалы клиента: `term_1`, процесс уже вышел с выводом `hi`.
  void serveTerminals(TestAcpClient c, {String output = 'hi\n'}) {
    c.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
    c.handlers['terminal/wait_for_exit'] = (_) => {'exitCode': 0};
    c.handlers['terminal/output'] = (_) => {
      'output': output,
      'truncated': false,
      'exitStatus': {'exitCode': 0},
    };
    c.handlers['terminal/kill'] = (_) => <String, Object?>{};
    c.handlers['terminal/release'] = (_) => <String, Object?>{};
  }

  /// Открывает агента и сессию; [terminal] — объявляет ли клиент `terminal`.
  /// [throughClient] — `null`: параметр не передаётся (прежний код открывателя).
  Future<String> open(
    List<Map<String, Object?>> steps, {
    bool? throughClient,
    bool terminal = true,
    bool bypass = true,
    bool background = false,
  }) async {
    // Без `bypass` — рабочий режим по умолчанию: агент спрашивает разрешение
    // (PERM-1, permissions.md §2 «Встроенный агент и `terminal/*`»).
    final mode = bypass ? 'bypass' : null;
    final opener = throughClient == null
        ? scriptedEmbeddedAgentOpener(
            llm: {'steps': steps},
            codelabHome: '${temp.path}/home',
            permissionMode: mode,
            logger: logger,
          )
        : scriptedEmbeddedAgentOpener(
            llm: {'steps': steps},
            codelabHome: '${temp.path}/home',
            sessionsDir: '${temp.path}/home/sessions',
            permissionMode: mode,
            logger: logger,
            execThroughClient: throughClient,
          );
    agent = await opener(cwd: project.path, hostProfile: 'embedded-cli');
    client = TestAcpClient(agent!.clientTransport);
    await client!.start();
    await client!.call('initialize', {
      'protocolVersion': 1,
      'clientCapabilities': {
        'fs': {'readTextFile': true, 'writeTextFile': true},
        if (terminal) 'terminal': true,
        // Расширение `background` (change `stream-background-job-output`).
        if (background)
          '_meta': {
            'codelab': {
              'background': {'version': 1},
            },
          },
      },
    });
    serveTerminals(client!);
    return client!.newSession(project.path);
  }

  List<String> methodsWithPrefix(String prefix) => [
    for (final m in client!.agentRequests)
      if (m.startsWith(prefix)) m,
  ];

  List<Map<String, Object?>> executionLogs() => [
    for (final r in logger.eventsOf('acp.session.execution')) r.fields,
  ];

  /// Тест «Команда через терминал клиента»; общий для 1.5 и стража 1.11.
  Future<void> runThroughClient() async {
    final sessionId = await open([
      toolStep('call_1', 'read', {'path': 'README.md'}),
      toolStep('call_2', 'exec', {'command': 'echo hi'}),
      text('Done'),
    ], throughClient: true);

    expect(await client!.prompt(sessionId, 'Read and run'), 'end_turn');

    expect(methodsWithPrefix('fs/'), isEmpty);
    expect(
      methodsWithPrefix('terminal/'),
      containsAllInOrder([
        'terminal/create',
        'terminal/wait_for_exit',
        'terminal/output',
        'terminal/release',
      ]),
    );
    final create = client!.received.whereType<JsonRpcRequest>().firstWhere(
      (r) => r.method == 'terminal/create',
    );
    expect((create.params! as Map)['cwd'], project.path);
    expect(client!.lastUpdateOf('call_1')['status'], 'completed');
    final exec = client!.lastUpdateOf('call_2');
    expect(exec['status'], 'completed');
    expect('${exec['content']}', contains('hi'));
    expect(executionLogs().single['exec'], 'client');
  }

  test(
    'execThroughClient: read is local without fs/*, exec goes '
    'terminal/create → wait_for_exit → output → release with the session '
    'cwd, the result has the output',
    runThroughClient,
  );

  test('execThroughClient: a background exec gets terminal/create, the final '
      'frame is completed with the terminal block first, the turn ends '
      'while the process runs', () async {
    final sessionId = await open([
      toolStep('call_bg', 'exec', {
        'command': 'sleep 600',
        'run_in_background': true,
      }),
      text('Started'),
    ], throughClient: true);
    // Процесс клиента ещё работает: вывод без `exitStatus`.
    client!.handlers['terminal/output'] = (_) => {
      'output': 'ready\n',
      'truncated': false,
    };

    expect(await client!.prompt(sessionId, 'Start it'), 'end_turn');

    expect(methodsWithPrefix('terminal/'), contains('terminal/create'));
    expect(
      methodsWithPrefix('terminal/'),
      isNot(contains('terminal/wait_for_exit')),
    );
    final done = client!.lastUpdateOf('call_bg');
    expect(done['status'], 'completed');
    expect((done['content']! as List).first, {
      'type': 'terminal',
      'terminalId': 'term_1',
    });
  });

  test(
    'execThroughClient with a client without terminal: exec runs locally '
    'with no terminal/*, log exec: local, reason client_no_terminal',
    () async {
      final sessionId = await open(
        [
          toolStep('call_1', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
        throughClient: true,
        terminal: false,
      );

      expect(await client!.prompt(sessionId, 'Run it'), 'end_turn');

      expect(methodsWithPrefix('terminal/'), isEmpty);
      expect('${client!.lastUpdateOf('call_1')['content']}', contains('hi'));
      final logs = executionLogs();
      expect(logs.single['exec'], 'local');
      expect(logs.single['reason'], 'client_no_terminal');
    },
  );

  test('STRAZH: without the flag the files and the command stay on the host: '
      'no fs/* and no terminal/* although the client declared both '
      '(Файлы без fs/* клиента)', () async {
    final sessionId = await open([
      toolStep('call_1', 'read', {'path': 'README.md'}),
      toolStep('call_2', 'exec', {'command': 'echo hi'}),
      text('Done'),
    ]);

    expect(await client!.prompt(sessionId, 'Read and run'), 'end_turn');

    expect(methodsWithPrefix('fs/'), isEmpty);
    expect(methodsWithPrefix('terminal/'), isEmpty);
    expect('${client!.lastUpdateOf('call_1')['content']}', contains('foo'));
    expect('${client!.lastUpdateOf('call_2')['content']}', contains('hi'));
  });

  // СТРАЖИ PERM-1/PERM-4 (design D2): без `bypass` решение принимает политика
  // агента, а не клиент. Поведение уже верное — тесты зелёные сразу. Свой
  // ответ на `session/request_permission` — `client.handlers[...]` (шов
  // `TestAcpClient` уже есть, правок не требуется).
  List<Map<String, Object?>> permissionRequests() => [
    for (final m in client!.received.whereType<JsonRpcRequest>())
      if (m.method == 'session/request_permission')
        m.params! as Map<String, Object?>,
  ];

  test('STRAZH (PERM-1): without bypass exactly one request_permission with '
      'the exec toolCallId goes BEFORE terminal/create, then the command '
      'runs through the client', () async {
    final sessionId = await open(
      [
        toolStep('call_x', 'exec', {'command': 'echo hi'}),
        text('Done'),
      ],
      throughClient: true,
      bypass: false,
    );
    client!.handlers['session/request_permission'] = (_) => {
      'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
    };

    expect(await client!.prompt(sessionId, 'Run it'), 'end_turn');

    final asked = permissionRequests();
    expect(asked, hasLength(1));
    expect((asked.single['toolCall']! as Map)['toolCallId'], 'call_x');
    final requests = client!.agentRequests;
    expect(
      requests.indexOf('session/request_permission'),
      lessThan(requests.indexOf('terminal/create')),
    );
    expect(methodsWithPrefix('terminal/create'), hasLength(1));
    expect(client!.lastUpdateOf('call_x')['status'], 'completed');
    expect('${client!.lastUpdateOf('call_x')['content']}', contains('hi'));
  });

  test('STRAZH (PERM-4): without bypass a rejection sends no terminal/* at '
      'all and the call fails with the refusal', () async {
    final sessionId = await open(
      [
        toolStep('call_x', 'exec', {'command': 'echo hi'}),
        text('Understood'),
      ],
      throughClient: true,
      bypass: false,
    );
    client!.handlers['session/request_permission'] = (_) => {
      'outcome': {'outcome': 'selected', 'optionId': 'reject_once'},
    };

    expect(await client!.prompt(sessionId, 'Run it'), 'end_turn');

    expect(permissionRequests(), hasLength(1));
    expect(methodsWithPrefix('terminal/'), isEmpty);
    expect(client!.lastUpdateOf('call_x')['status'], 'failed');
  });

  test(
    'STRAZH (1.11): no exec_sandbox key in the config (sandbox auto) — '
    'exec still goes through terminal/create and no sandbox is applied '
    '(Песочница auto — через клиента, D12)',
    runThroughClient,
  );

  // СТРАЖ 1.9a (change `stream-background-job-output`, embedded-agent «Фоновая
  // задача через терминал клиента»): модель A встроенного агента (kind: terminal) — вывод и
  // остановку ведёт клиент через `terminal/*`, агент не шлёт свой поток.
  test('STRAZH (1.9a): a background job through the client has kind terminal, '
      'no _codelab/background/output|exit, kill gives terminal/kill and one '
      'terminal/release, killedBy user', () async {
    final sessionId = await open(
      [
        toolStep('call_bg', 'exec', {
          'command': 'sleep 600',
          'run_in_background': true,
        }),
        text('Started'),
      ],
      throughClient: true,
      background: true,
    );
    client!.handlers['terminal/output'] = (_) => {
      'output': 'ready\n',
      'truncated': false,
    };

    expect(await client!.prompt(sessionId, 'Start it'), 'end_turn');

    final done = client!.lastUpdateOf('call_bg');
    expect((done['content']! as List).first, {
      'type': 'terminal',
      'terminalId': 'term_1',
    });
    final meta = ((done['_meta']! as Map)['codelab']! as Map)['background'];
    expect(meta, containsPair('kind', 'terminal'));
    final jobId = (meta! as Map)['jobId']! as String;

    final answer = await client!.call('_codelab/background/kill', {
      'sessionId': sessionId,
      'jobId': jobId,
    });

    expect(answer, {'state': 'killed'});
    expect(methodsWithPrefix('terminal/kill'), hasLength(1));
    expect(methodsWithPrefix('terminal/release'), hasLength(1));
    // Итоговая запись `job` пишется при остановке (agent-sessions «Записи job»).
    final jobLines = [
      for (final file
          in Directory('${temp.path}/home/sessions')
              .listSync(recursive: true)
              .whereType<File>()
              .where((f) => f.path.endsWith('.jsonl')))
        for (final line in file.readAsLinesSync())
          if (line.contains('"type":"job"'))
            jsonDecode(line) as Map<String, Object?>,
    ];
    expect(jobLines.last['killedBy'], 'user');
    // Проверка после прокачки очереди событий: уведомление, посланное позже
    // ответа на kill, не должно проскочить мимо проверки.
    await pumpEventQueue();
    expect(
      client!.received.whereType<JsonRpcNotification>().where(
        (n) =>
            n.method == '_codelab/background/output' ||
            n.method == '_codelab/background/exit',
      ),
      isEmpty,
    );
  });
}
