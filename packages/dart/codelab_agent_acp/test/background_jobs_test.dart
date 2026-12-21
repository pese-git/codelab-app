import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Фоновые задачи на сервере ACP (change `add-background-jobs`, задача 1.24;
/// agent-acp-server «Отключение WebSocket не останавливает локальные задачи»,
/// agent-runtime «serve без локального исполнения до итерации 3»;
/// design.md D3, D5, D19, Q8).
///
/// Почему отдельный файл: проверяется жизнь процесса задачи относительно
/// соединений сервера, а не проекция одного вызова. Ожидается, что для
/// `localEnv` новой проводки не нужно (D5): задачи принадлежат сессии, а не
/// соединению.
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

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

  Future<JsonRpcResponse> load(TestClient client, String sessionId) =>
      client.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

  group(
    'server with localEnv and detachGrace zero keeps local jobs across reconnects',
    () {
      test('the job survives the disconnect, session/load of another connection '
          'sees it running, shutdown stops it', () async {
        final env = _BackgroundEnv();
        h = await ServerHarness.start(
          localEnv: (_) => env,
          detachGrace: Duration.zero,
          steps: [
            toolStep('call_1', 'exec', {
              'command': 'dev-server',
              'run_in_background': true,
            }),
            text('Started.'),
            toolStep('call_2', 'job_output', <String, Object?>{}),
            text('Listed.'),
          ],
        );
        await h.initialize();
        final sessionId = await h.newSession();
        await h.client.request('session/set_mode', {
          'sessionId': sessionId,
          'modeId': 'bypass',
        });

        final first = await h.prompt(sessionId, 'Start the server');
        expect(first.resultMap, {'stopReason': 'end_turn'});
        expect(env.spawnCalls, ['dev-server']);
        final process = env.processes.single;
        expect(process.isRunning, isTrue);

        // Соединение A закрывается: сессия остаётся в сервере (detachGrace = 0
        // отменяет только ход, D5), процесс жив и `kill()` не вызывался.
        await h.client.transport.close();
        await pumpEventQueue();
        expect(process.isRunning, isTrue);
        expect(process.killCalls, 0);

        final other = await h.connect();
        final loaded = await load(other, sessionId);
        expect(loaded.error, isNull);
        final second = await other.request('session/prompt', {
          'sessionId': sessionId,
          'prompt': [
            {'type': 'text', 'text': 'What is running?'},
          ],
        });
        expect(second.resultMap, {'stopReason': 'end_turn'});

        // Ответ `job_output` без `id` — список задач сессии, в нём `running`.
        final listing = TestClient.updates(other.received).lastWhere(
          (u) => u['toolCallId'] == 'call_2' && u['status'] == 'completed',
        );
        expect('${listing['content']}', contains('running'));
        // Кадр `tool_call` несёт заголовок `present()` инструмента, а не его
        // имя.
        final created = TestClient.updates(other.received).singleWhere(
          (u) =>
              u['toolCallId'] == 'call_2' && u['sessionUpdate'] == 'tool_call',
        );
        expect(created['title'], 'List background jobs');
        expect(process.killCalls, 0);

        await h.server.shutdown(grace: Duration.zero);
        expect(process.isRunning, isFalse);
        expect(process.killCalls, 1);
      });
    },
  );

  group('server with localEnv, clients that negotiated terminalEvents '
      'without shellThroughClient', () {
    // Характеризационный тест (change `stream-background-job-output`,
    // задача 2.10a; agent-acp-server «Удалённый агент с локальным
    // исполнением по WebSocket», design.md D12). До задачи 2.10 он зелёный:
    // ключ `terminalEvents` сервер ещё не знает. После 2.10 он ловит утечку
    // локальной фоновой задачи на машину клиента: согласование ключа не
    // зависит от env сессии, а `localEnv` без `shellThroughClient` не шлёт
    // клиенту ни одного `terminal/*`.
    const terminalEventsCaps = <String, Object?>{
      'fs': {'readTextFile': true, 'writeTextFile': true},
      'terminal': true,
      '_meta': {
        'codelab': {
          'terminalEvents': {'version': 1},
        },
      },
    };

    List<String> clientRequests(TestClient client) => [
      for (final frame in client.received)
        if (frame is JsonRpcRequest &&
            (frame.method.startsWith('terminal/') ||
                frame.method.startsWith('fs/')))
          frame.method,
    ];

    test('the job runs through localEnv as kind local; neither A nor B gets a '
        'terminal/* request; the process survives A and stops at shutdown; '
        'B sees it running', () async {
      final env = _BackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        detachGrace: Duration.zero,
        steps: [
          toolStep('call_1', 'exec', {
            'command': 'dev-server',
            'run_in_background': true,
          }),
          text('Started.'),
          toolStep('call_2', 'job_output', <String, Object?>{}),
          text('Listed.'),
        ],
      );
      await h.initialize(clientCapabilities: terminalEventsCaps);
      final sessionId = await h.newSession();
      await h.client.request('session/set_mode', {
        'sessionId': sessionId,
        'modeId': 'bypass',
      });

      final first = await h.prompt(sessionId, 'Start the server');

      expect(first.resultMap, {'stopReason': 'end_turn'});
      expect(env.spawnCalls, ['dev-server']);
      final process = env.processes.single;
      final journal = await h.store.open(SessionId(sessionId));
      final jobs = journal.records.whereType<JobRecord>().toList();
      expect(jobs, isNotEmpty);
      expect(jobs.first.kind, 'local');

      await h.client.transport.close();
      await pumpEventQueue();
      expect(process.isRunning, isTrue);
      expect(process.killCalls, 0);

      final other = await h.connect(clientCapabilities: terminalEventsCaps);
      expect((await load(other, sessionId)).error, isNull);
      final second = await other.request('session/prompt', {
        'sessionId': sessionId,
        'prompt': [
          {'type': 'text', 'text': 'What is running?'},
        ],
      });

      expect(second.resultMap, {'stopReason': 'end_turn'});
      final listing = TestClient.updates(other.received).lastWhere(
        (u) => u['toolCallId'] == 'call_2' && u['status'] == 'completed',
      );
      expect('${listing['content']}', contains('running'));
      expect(clientRequests(h.client), isEmpty);
      expect(clientRequests(other), isEmpty);
      expect(process.killCalls, 0);

      await h.server.shutdown(grace: Duration.zero);
      expect(process.isRunning, isFalse);
      expect(process.killCalls, 1);
    });
  });

  group('server with localListing, a client without terminal and without '
      'localEnv (serve --stdio)', () {
    test('the step schema has no run_in_background, no job tools, the log is '
        'job.session_off with env_unsupported', () async {
      final schemas = <List<ToolSchema>>[];
      h = await ServerHarness.start(
        // Локальный env умеет фон, но клиент не объявил terminal: сессия
        // берёт env клиента ACP без `BackgroundShell` (D3, D15, D15.1, D19).
        localListing: (_) => _BackgroundEnv(),
        provider: (clock, logger) {
          final scripted = ScriptedStreamFunction.fromJson({
            'steps': [text('Hello.')],
          }, clock: clock);
          return (model, context, {cancel}) {
            schemas.add(context.tools);
            return scripted.call(model, context, cancel: cancel);
          };
        },
      );
      await h.initialize(
        clientCapabilities: const {
          'fs': {'readTextFile': true, 'writeTextFile': true},
          'terminal': false,
        },
      );
      final sessionId = await h.newSession();

      final response = await h.prompt(sessionId, 'Hi');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      final tools = {for (final tool in schemas.first) tool.name: tool};
      expect(tools, contains('exec'));
      expect(
        (tools['exec']!.parameters['properties']! as Map).keys,
        isNot(contains('run_in_background')),
      );
      expect(tools, isNot(contains('job_output')));
      expect(tools, isNot(contains('job_kill')));
      final off = h.logger.eventsOf('job.session_off').single;
      expect(off.fields['reason'], 'env_unsupported');
      expect(off.fields['session_id'], sessionId);
      // Оба лога (D15): ядро пишет свой, сервер — причину на стороне ACP
      // (задача 3.3).
      final serverOff = h.logger.eventsOf('acp.session.background_off').single;
      expect(serverOff.fields['session_id'], sessionId);
      expect(serverOff.fields['reason'], 'client_terminal_not_declared');
    });
  });
}

/// Фоновый процесс-пустышка: работает, пока его не остановит `kill()`.
final class _FakeProcess implements BackgroundProcess {
  final _chunks = StreamController<String>();
  final _exited = Completer<ExecExit>();

  /// Сколько раз вызван `kill()`.
  int killCalls = 0;

  bool get isRunning => !_exited.isCompleted;

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.local;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.stream;

  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async =>
      const Err(ExecError(ExecErrorCode.unknown));

  @override
  int? get pid => 4242;

  @override
  String? get terminalId => null;

  @override
  Stream<String> get chunks => _chunks.stream;

  @override
  Future<ExecExit> get exited => _exited.future;

  @override
  Future<void> kill() async {
    killCalls++;
    if (!_exited.isCompleted) {
      _exited.complete(const ExecExit(signal: 'SIGTERM'));
      unawaited(_chunks.close());
    }
  }

  @override
  Future<void> release() async {}
}

/// Локальный env с листингом и портом [BackgroundShell]: запоминает команды
/// `spawn` и отдаёт процессы-пустышки.
final class _BackgroundEnv
    implements ExecutionEnv, DirectoryListing, BackgroundShell {
  _BackgroundEnv() : _inner = MemoryExecutionEnv(cwd: '/work/demo');

  final MemoryExecutionEnv _inner;

  final spawnCalls = <String>[];
  final processes = <_FakeProcess>[];

  @override
  String get cwd => _inner.cwd;

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    spawnCalls.add(command);
    final process = _FakeProcess();
    processes.add(process);
    return Ok(process);
  }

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
  ) => _inner.exec(command, options);
}
