import 'dart:io';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest;
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:codelab_agent_io/codelab_agent_io.dart'
    show LocalExecutionEnv, ProjectFilesLoader;
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Shell через клиента при локальных файлах (change
/// `show-embedded-exec-output`, задачи 1.3 и 1.9; agent-acp-server «Shell
/// через клиента при локальных файлах»; design.md D2, D10, D12).
///
/// Почему отдельный файл: проверяется выбор env сессии сервером при
/// `localEnv` и `AcpServerConfig.shellThroughClient`: файлы остаются на
/// хосте, а `exec` и фон идут `terminal/*` клиента. Это не `local_env_test`
/// (весь env локальный) и не `background_terminal_test` (весь env клиента).
///
/// Как устроены тесты: сервер собирается харнессом с `configure`, который
/// задаёт новые поля конфигурации. Наблюдаемое берётся с провода (кадры
/// клиента), из логгера сервера и по командам фейкового локального env.
/// Полный состав полей события проверяем по требованию «Сторона исполнения
/// сессии в журнале» (change `add-agent-remote-exec`, D10).
void main() {
  late ServerHarness h;
  late MemoryExecutionEnv files;

  setUp(() async {
    files = MemoryExecutionEnv(cwd: '/work/demo');
    await files.writeText('/work/demo/README.md', '# foo\n');
  });

  /// Харнесс открыт тестом: в тесте `HostWiringException` его нет.
  var opened = false;
  setUp(() => opened = false);
  tearDown(() async {
    if (opened) await h.dispose();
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

  /// Контексты запросов к модели: схемы инструментов сессии.
  final contexts = <LlmContext>[];
  setUp(contexts.clear);

  StreamFunction Function(Clock, Logger) scripted(
    List<Map<String, Object?>> steps,
  ) {
    return (clock, logger) {
      final script = ScriptedStreamFunction.fromJson({
        'steps': steps,
      }, clock: clock);
      return (model, context, {cancel}) {
        contexts.add(context);
        return script.call(model, context, cancel: cancel);
      };
    };
  }

  /// Конфигурация сервера с `shellThroughClient: true` (D2) и необязательной
  /// функцией D12.
  AcpServerConfig Function(AcpServerConfig) shellConfig({
    bool Function(String cwd)? requireLocalShell,
    bool shellThroughClient = true,
  }) =>
      (base) => AcpServerConfig(
        agentInfo: base.agentInfo,
        detachGrace: base.detachGrace,
        localEnv: base.localEnv,
        hostPaths: base.hostPaths,
        shellThroughClient: shellThroughClient,
        requireLocalShell: requireLocalShell,
      );

  /// Терминалы клиента: `term_1`, процесс уже вышел, вывод `hi`.
  void serveTerminals(TestClient client) {
    client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
    client.handlers['terminal/wait_for_exit'] = (_) => {'exitCode': 0};
    client.handlers['terminal/output'] = (_) => {
      'output': 'hi\n',
      'truncated': false,
      'exitStatus': {'exitCode': 0},
    };
    client.handlers['terminal/kill'] = (_) => <String, Object?>{};
    client.handlers['terminal/release'] = (_) => <String, Object?>{};
  }

  /// Методы запросов агента клиенту по порядку.
  List<String> agentRequests(TestClient client) => [
    for (final m in client.received)
      if (m is JsonRpcRequest) m.method,
  ];

  List<String> terminalRequests(TestClient client) => [
    for (final m in agentRequests(client))
      if (m.startsWith('terminal/')) m,
  ];

  Map<String, Object?> lastUpdate(TestClient client, String callId) =>
      TestClient.updates(client.received).lastWhere(
        (u) =>
            u['toolCallId'] == callId &&
            u['sessionUpdate'] == 'tool_call_update' &&
            u['status'] != 'in_progress',
      );

  /// Записи `acp.session.execution` (D10).
  List<Map<String, Object?>> executionLogs() => [
    for (final r in h.logger.eventsOf('acp.session.execution')) r.fields,
  ];

  void expectExecution(
    ServerHarness server,
    String sessionId, {
    required String exec,
    required String listing,
    String? reason,
  }) {
    final records = server.logger.eventsOf('acp.session.execution');
    expect(records, hasLength(1));
    expect(records.single.level, LogLevel.info);
    expect(records.single.fields, {
      'session_id': sessionId,
      'exec': exec,
      'listing': listing,
      if (reason != null) 'reason': reason,
    });
  }

  Future<String> open({
    required List<Map<String, Object?>> steps,
    required _ExecEnv env,
    Object? clientCapabilities,
    bool Function(String cwd)? requireLocalShell,
    bool shellThroughClient = true,
    HostPaths hostPaths = HostPaths.posix,
    String cwd = '/work/demo',
    AgentRuntime Function(AgentRuntime inner)? wrapRuntime,
  }) async {
    h = await ServerHarness.start(
      localEnv: (_) => env,
      wrapRuntime: wrapRuntime,
      hostPaths: hostPaths,
      provider: scripted(steps),
      configure: shellConfig(
        requireLocalShell: requireLocalShell,
        shellThroughClient: shellThroughClient,
      ),
    );
    await h.initialize(clientCapabilities: clientCapabilities);
    final sessionId = await h.newSession(cwd: cwd);
    await h.client.request('session/set_mode', {
      'sessionId': sessionId,
      'modeId': 'bypass',
    });
    opened = true;
    serveTerminals(h.client);
    return sessionId;
  }

  group('shellThroughClient при клиенте с terminal', () {
    test('read is local without fs/*, exec goes terminal/create → '
        'wait_for_exit → output → release, log exec: client', () async {
      final env = _ExecEnv(files);
      final sessionId = await open(
        env: env,
        steps: [
          toolStep('call_1', 'read', {'path': 'README.md'}),
          toolStep('call_2', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
      );

      final response = await h.prompt(sessionId, 'Read and run');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(
        agentRequests(h.client).where((m) => m.startsWith('fs/')),
        isEmpty,
      );
      expect(
        terminalRequests(h.client),
        containsAllInOrder([
          'terminal/create',
          'terminal/wait_for_exit',
          'terminal/output',
          'terminal/release',
        ]),
      );
      expect(env.commands, isEmpty, reason: 'команда не идёт локально');
      expect(lastUpdate(h.client, 'call_1')['status'], 'completed');
      expect(lastUpdate(h.client, 'call_2')['status'], 'completed');
      expectExecution(h, sessionId, exec: 'client', listing: 'local');
    });

    test(
      'the schema of exec has run_in_background, the background job is '
      'kind terminal: the final frame has the terminal block first',
      () async {
        final env = _ExecEnv(files);
        final sessionId = await open(
          env: env,
          steps: [
            toolStep('call_1', 'exec', {
              'command': 'sleep 600',
              'run_in_background': true,
            }),
            text('Started.'),
          ],
        );

        await h.prompt(sessionId, 'Start it');

        final tools = {for (final t in contexts.first.tools) t.name: t};
        expect(
          (tools['exec']!.parameters['properties']! as Map).keys,
          contains('run_in_background'),
        );
        expect(tools, contains('job_output'));
        expect(tools, contains('job_kill'));
        expect(env.spawned, isEmpty, reason: 'локальный spawn не вызывается');
        final content = lastUpdate(h.client, 'call_1')['content']! as List;
        expect(content.first, {'type': 'terminal', 'terminalId': 'term_1'});
        expect(terminalRequests(h.client), contains('terminal/create'));
      },
    );

    test('клиент с terminalEvents: terminal/create фона несёт stream, ни '
        'одного terminal/output, задача завершается по exit потока '
        '(2.10c, agent-acp-server «Shell через клиента с потоком»)', () async {
      final env = _ExecEnv(files);
      final sessionId = await open(
        env: env,
        clientCapabilities: const {
          'fs': {'readTextFile': true, 'writeTextFile': true},
          'terminal': true,
          '_meta': {
            'codelab': {
              'terminalEvents': {'version': 1},
            },
          },
        },
        steps: [
          toolStep('call_1', 'exec', {
            'command': 'sleep 600',
            'run_in_background': true,
          }),
          text('Started.'),
        ],
      );

      await h.prompt(sessionId, 'Start it');

      final create = h.client.received.whereType<JsonRpcRequest>().lastWhere(
        (r) => r.method == 'terminal/create',
      );
      final subscription =
          (((create.params! as Map)['_meta'] as Map?)?['codelab']
                  as Map?)?['terminalEvents']
              as Map?;
      final stream = subscription?['stream'];
      expect(
        stream,
        isA<String>(),
        reason:
            'terminal/create должен нести _meta.codelab.terminalEvents.stream',
      );
      expect(env.spawned, isEmpty, reason: 'локальный spawn не вызывается');

      // Часы харнесса — FakeClock: без сдвига таймер опроса (`pollInterval`
      // 5 с) не сработал бы и на пути poll, и проверка «нет terminal/output»
      // была бы пустой. Сдвигаем с запасом ДО exit: на пути poll опрос
      // обязан был бы уйти клиенту.
      await h.clock.elapse(const Duration(seconds: 6));
      await pumpEventQueue();
      expect(
        terminalRequests(h.client),
        isNot(contains('terminal/output')),
        reason: 'задача с outputSource: stream не опрашивает вывод',
      );

      // Завершаем задачу событием потока и ждём доставки уведомления.
      await h.client.notify('_codelab/terminal/exit', {
        'sessionId': sessionId,
        'terminalId': 'term_1',
        'stream': stream,
        'outputBytes': 0,
        'exitStatus': {'exitCode': 0},
      });
      await pumpEventQueue();

      final ends = h.logger.eventsOf('job.end').map((r) => r.fields).toList();
      expect(ends, hasLength(1), reason: 'задача завершена по exit потока');
      expect(ends.single['state'], 'exited');
      expect(ends.single['exit_code'], 0);

      await h.dispose();
      opened = false;

      final methods = agentRequests(h.client);
      expect(
        methods,
        isNot(contains('terminal/output')),
        reason: 'ни до, ни после exit опроса вывода нет',
      );
      expect(
        methods,
        isNot(contains('terminal/kill')),
        reason: 'завершённая задача не убивается при закрытии',
      );
      expect(
        methods.where((m) => m.startsWith('fs/')),
        isEmpty,
        reason: 'файлы локальны, fs/* не нужен',
      );
    });

    test('cwd of the command outside the root is outsideWorkspace before '
        'any terminal/create', () async {
      final env = _ExecEnv(files);
      final sessionId = await open(
        env: env,
        steps: [
          toolStep('call_1', 'exec', {'command': 'ls', 'cwd': '../other'}),
          text('Understood'),
        ],
      );

      final response = await h.prompt(sessionId, 'Run it');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(lastUpdate(h.client, 'call_1')['status'], 'failed');
      expect(
        '${lastUpdate(h.client, 'call_1')['content']}',
        contains('outside the workspace'),
      );
      expect(terminalRequests(h.client), isEmpty);
      expect(env.commands, isEmpty);
    });
  });

  group('клиент без terminal', () {
    test('exec runs locally with no terminal/*, log exec: local, reason '
        'client_no_terminal', () async {
      final env = _ExecEnv(files);
      final sessionId = await open(
        env: env,
        clientCapabilities: const {
          'fs': {'readTextFile': true, 'writeTextFile': true},
        },
        steps: [
          toolStep('call_1', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
      );

      final response = await h.prompt(sessionId, 'Run it');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(terminalRequests(h.client), isEmpty);
      expect(env.commands, ['echo hi']);
      expectExecution(
        h,
        sessionId,
        exec: 'local',
        listing: 'local',
        reason: 'client_no_terminal',
      );
    });
  });

  group('набор возможностей составного env', () {
    // Фабрика выбирает вариант по тому, что реализует локальный env: env
    // хоста с одним листингом (без `BinaryFiles` и `PathResolver`) даёт
    // обёртку с листингом и фоном, но без двух других возможностей (ENV-4).
    test(
      'local env with only DirectoryListing: the session env is '
      'DirectoryListing and BackgroundShell, not BinaryFiles/PathResolver',
      () async {
        late _SpyRuntime spy;
        await open(
          env: _ExecEnv(files),
          steps: [text('Done')],
          wrapRuntime: (inner) => spy = _SpyRuntime(inner),
        );

        final env = spy.specs.single.ports.env!;

        expect(env, isA<DirectoryListing>());
        expect(env, isA<BackgroundShell>());
        expect(env, isNot(isA<BinaryFiles>()));
        expect(env, isNot(isA<PathResolver>()));
      },
    );
  });

  group('хост Windows (D13, задача 1.12)', () {
    // Сервер получает `hostPaths: HostPaths.windows` шовом, а файлы лежат в
    // путях ядра (`/c/work/demo`): ОС процесса теста ничего не решает.
    Future<(_ExecEnv, String)> openWindows({
      bool Function(String cwd)? requireLocalShell,
    }) async {
      final winFiles = MemoryExecutionEnv(cwd: '/c/work/demo');
      await winFiles.writeText('/c/work/demo/README.md', '# foo\n');
      final env = _ExecEnv(winFiles);
      final sessionId = await open(
        env: env,
        hostPaths: HostPaths.windows,
        cwd: r'C:\work\demo',
        requireLocalShell: requireLocalShell,
        steps: [
          toolStep('call_1', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
      );
      return (env, sessionId);
    }

    test('exec runs locally with no terminal/* although the client declared '
        'terminal, log reason host_shell_unsupported', () async {
      final (env, sessionId) = await openWindows();

      final response = await h.prompt(sessionId, 'Run it');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(terminalRequests(h.client), isEmpty);
      expect(env.commands, ['echo hi']);
      expectExecution(
        h,
        sessionId,
        exec: 'local',
        listing: 'local',
        reason: 'host_shell_unsupported',
      );
    });

    test('requireLocalShell true on the same server wins: reason '
        'sandbox_required (the order of the rules)', () async {
      final (env, sessionId) = await openWindows(
        requireLocalShell: (_) => true,
      );

      await h.prompt(sessionId, 'Run it');

      expect(terminalRequests(h.client), isEmpty);
      expect(env.commands, ['echo hi']);
      expect(executionLogs().single['reason'], 'sandbox_required');
    });

    // Стражи приоритета правил (D13): зелёные сразу, код уже даёт нужный
    // порядок — тесты закрепляют его от регрессии, красными не были.
    test(
      'client WITHOUT terminal on the Windows host: reason '
      'host_shell_unsupported wins over client_no_terminal (guard)',
      () async {
        final winFiles = MemoryExecutionEnv(cwd: '/c/work/demo');
        final env = _ExecEnv(winFiles);
        final sessionId = await open(
          env: env,
          hostPaths: HostPaths.windows,
          cwd: r'C:\work\demo',
          clientCapabilities: const {
            'fs': {'readTextFile': true, 'writeTextFile': true},
          },
          steps: [
            toolStep('call_1', 'exec', {'command': 'echo hi'}),
            text('Done'),
          ],
        );

        await h.prompt(sessionId, 'Run it');

        expect(terminalRequests(h.client), isEmpty);
        expect(env.commands, ['echo hi']);
        expect(executionLogs().single['reason'], 'host_shell_unsupported');
      },
    );

    test(
      'rule 2 (host_shell_unsupported) keeps execOnHost true (guard)',
      () async {
        late _SpyRuntime spy;
        final winFiles = MemoryExecutionEnv(cwd: '/c/work/demo');
        final env = _ExecEnv(winFiles);
        final sessionId = await open(
          env: env,
          hostPaths: HostPaths.windows,
          cwd: r'C:\work\demo',
          wrapRuntime: (inner) => spy = _SpyRuntime(inner),
          steps: [text('Done')],
        );

        await h.prompt(sessionId, 'Hi');

        expect(executionLogs().single['reason'], 'host_shell_unsupported');
        expect(spy.specs.single.ports.execOnHost, isTrue);
      },
    );
  });

  group('каталог навыка (страж, задача 1.18)', () {
    // Страж: код уже ставит `execOnHost: clientEnv == null` (D2), красным
    // тест был бы ошибкой — значит, `exec` в каталоге навыка вне `cwd` через
    // клиента дошёл бы до `terminal/create`, который клиент отклонит.
    test('exec with cwd in the user skill dir through the client is a tool '
        'error with the hint, no terminal/create', () async {
      final root = Directory.systemTemp.createTempSync('shell_skill_');
      addTearDown(() => root.deleteSync(recursive: true));
      final base = root.resolveSymbolicLinksSync();
      final work = Directory('$base/work')..createSync();
      final skillDir = Directory('$base/home/skills/pdf')
        ..createSync(recursive: true);
      // Каталог пользователя читается только при закрытых правах (PERM-11).
      Process.runSync('/bin/chmod', ['700', '$base/home']);
      File('${skillDir.path}/SKILL.md').writeAsStringSync(
        '---\nname: pdf\ndescription: Extract text from PDF files\n---\n'
        'Run scripts/extract.py on the PDF.\n',
      );
      final local = LocalExecutionEnv(cwd: work.path);
      final loader = ProjectFilesLoader(home: '$base/home', local: local);
      h = await ServerHarness.start(
        // Как у бинаря: база — машинный env, иначе корни навыков не строятся.
        baseEnv: local,
        hostFiles: local,
        localEnv: (cwd) => LocalExecutionEnv(cwd: cwd),
        projectFiles: loader,
        skillFiles: loader,
        hostPaths: local.hostPaths,
        provider: scripted([
          toolStep('call_1', 'exec', {
            'command': 'python3 scripts/extract.py',
            'cwd': skillDir.path,
          }),
          text('Understood'),
        ]),
        configure: shellConfig(),
      );
      opened = true;
      await h.initialize();
      final sessionId = await h.newSession(cwd: work.path);
      await h.client.request('session/set_mode', {
        'sessionId': sessionId,
        'modeId': 'bypass',
      });
      serveTerminals(h.client);

      final response = await h.prompt(sessionId, 'Run the skill');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(lastUpdate(h.client, 'call_1')['status'], 'failed');
      expect(
        '${lastUpdate(h.client, 'call_1')['content']}',
        contains('absolute path'),
      );
      expect(terminalRequests(h.client), isEmpty);
      expect(executionLogs().single['exec'], 'client');
    });
  });

  group('без поля shellThroughClient (страж, задача 1.19)', () {
    test('logs local execution and listing without a reason', () async {
      final env = _ExecEnv(files);
      final sessionId = await open(
        env: env,
        shellThroughClient: false,
        steps: [
          toolStep('call_1', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
      );

      await h.prompt(sessionId, 'Run it');

      expectExecution(h, sessionId, exec: 'local', listing: 'local');
      expect(terminalRequests(h.client), isEmpty);
      expect(env.commands, ['echo hi']);
    });
  });

  group('сторона исполнения без localEnv', () {
    for (final listing in ['none', 'local']) {
      test('session/new logs client execution with listing $listing', () async {
        h = await ServerHarness.start(
          localListing: listing == 'local' ? (_) => files : null,
        );
        opened = true;
        await h.initialize();

        final sessionId = await h.newSession();

        expectExecution(h, sessionId, exec: 'client', listing: listing);
      });
    }
  });

  group('событие один раз на открытие', () {
    test('session/load on a new server logs its own execution side', () async {
      final sessionId = await open(env: _ExecEnv(files), steps: [text('Done')]);
      expect((await h.prompt(sessionId, 'Hello')).error, isNull);
      await h.client.drain();

      final second = await ServerHarness.start(
        sessions: h.store,
        localEnv: (_) => files,
      );
      addTearDown(second.dispose);
      await second.initialize();
      final response = await second.client.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

      expect(response.error, isNull);
      expectExecution(second, sessionId, exec: 'local', listing: 'local');
    });

    test('session/load of a live session by another connection is a '
        'reattach: no second acp.session.execution', () async {
      final env = _ExecEnv(files);
      final sessionId = await open(env: env, steps: [text('Done')]);
      expect(executionLogs(), hasLength(1));
      await h.client.transport.close();
      await pumpEventQueue();

      final other = await h.connect();
      final response = await other.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

      expect(response.error, isNull);
      expect(executionLogs(), hasLength(1));
    });
  });

  group('shellThroughClient без localEnv', () {
    test('creating the server is HostWiringException', () {
      expect(
        () => ServerHarness.start(configure: shellConfig()),
        throwsA(isA<HostWiringException>()),
      );
    });
  });

  group('requireLocalShell (D12, задача 1.9)', () {
    test('true for the session cwd wins over terminal of the client: exec is '
        'local, no terminal/*, log reason sandbox_required', () async {
      final env = _ExecEnv(files);
      final asked = <String>[];
      final sessionId = await open(
        env: env,
        requireLocalShell: (cwd) {
          asked.add(cwd);
          return true;
        },
        steps: [
          toolStep('call_1', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
      );

      final response = await h.prompt(sessionId, 'Run it');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(asked, ['/work/demo'], reason: 'решение — при открытии сессии');
      expect(terminalRequests(h.client), isEmpty);
      expect(env.commands, ['echo hi']);
      expectExecution(
        h,
        sessionId,
        exec: 'local',
        listing: 'local',
        reason: 'sandbox_required',
      );
    });

    test('the decision is taken once on open: a later change of the function '
        'result does not move an open session', () async {
      final env = _ExecEnv(files);
      var required = false;
      final sessionId = await open(
        env: env,
        requireLocalShell: (_) => required,
        steps: [
          toolStep('call_1', 'exec', {'command': 'echo hi'}),
          text('Done'),
        ],
      );
      required = true;

      await h.prompt(sessionId, 'Run it');

      expect(terminalRequests(h.client), contains('terminal/create'));
      expect(env.commands, isEmpty);
      expect(executionLogs().single['exec'], 'client');
    });

    for (final variant in {
      'returns false': false,
      'is not set': null,
    }.entries) {
      test('${variant.key}: exec goes terminal/create, log exec: client, '
          'no reason', () async {
        final env = _ExecEnv(files);
        final sessionId = await open(
          env: env,
          requireLocalShell: variant.value == null ? null : (_) => false,
          steps: [
            toolStep('call_1', 'exec', {'command': 'echo hi'}),
            text('Done'),
          ],
        );

        await h.prompt(sessionId, 'Run it');

        expect(
          terminalRequests(h.client),
          containsAllInOrder(['terminal/create', 'terminal/wait_for_exit']),
        );
        expect(env.commands, isEmpty);
        final logs = executionLogs();
        expect(logs, hasLength(1));
        expect(logs.single['exec'], 'client');
        expect(logs.single, isNot(contains('reason')));
      });
    }
  });
}

/// Локальный env хоста: файлы в памяти, `exec` и `spawn` считаются.
///
/// Почему: тест различает «команда исполнена локально» и «через клиента» по
/// тому, дошла ли она сюда.
final class _ExecEnv implements ExecutionEnv, DirectoryListing {
  _ExecEnv(this._inner);

  final MemoryExecutionEnv _inner;

  /// Команды, исполненные локально обычным `exec`.
  final commands = <String>[];

  /// Фоновые запуски локального env (его `BackgroundShell` не реализован).
  final spawned = <String>[];

  @override
  String get cwd => _inner.cwd;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => _inner.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      _inner.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => _inner.stat(path);

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) =>
      _inner.listDir(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) async {
    commands.add(command);
    return const Ok(
      ExecResult(
        exitCode: 0,
        output: 'hi\n',
        truncated: false,
        duration: Duration.zero,
      ),
    );
  }
}

/// Рантайм-прокси: запоминает `SessionSpec`, остальное отдаёт настоящему.
final class _SpyRuntime implements AgentRuntime {
  _SpyRuntime(this.inner);

  final AgentRuntime inner;
  final specs = <SessionSpec>[];

  @override
  Future<AgentSession> createSession(SessionSpec spec) {
    specs.add(spec);
    return inner.createSession(spec);
  }

  @override
  SubagentsInfo? get subagents => inner.subagents;

  @override
  Future<void> dispose() => inner.dispose();

  // Остальные методы тесту не нужны: вызов упадёт явно.
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
