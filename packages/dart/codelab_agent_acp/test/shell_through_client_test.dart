import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest;
import 'package:codelab_agent_acp/codelab_agent_acp.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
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
/// Красные до реализации: полей `shellThroughClient` и `requireLocalShell` в
/// `AcpServerConfig` ещё нет (компиляция падает на недостающем символе).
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
  }) =>
      (base) => AcpServerConfig(
        agentInfo: base.agentInfo,
        detachGrace: base.detachGrace,
        localEnv: base.localEnv,
        hostPaths: base.hostPaths,
        shellThroughClient: true,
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

  Future<String> open({
    required List<Map<String, Object?>> steps,
    required _ExecEnv env,
    Object? clientCapabilities,
    bool Function(String cwd)? requireLocalShell,
    String cwd = '/work/demo',
  }) async {
    h = await ServerHarness.start(
      localEnv: (_) => env,
      provider: scripted(steps),
      configure: shellConfig(requireLocalShell: requireLocalShell),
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
      final logs = executionLogs();
      expect(logs, hasLength(1));
      expect(logs.single['exec'], 'client');
      expect(logs.single['session_id'], sessionId);
      expect(logs.single, isNot(contains('command')));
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
      final logs = executionLogs();
      expect(logs, hasLength(1));
      expect(logs.single['exec'], 'local');
      expect(logs.single['reason'], 'client_no_terminal');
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
      final logs = executionLogs();
      expect(logs, hasLength(1));
      expect(logs.single['exec'], 'local');
      expect(logs.single['reason'], 'sandbox_required');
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
