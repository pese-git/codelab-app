import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Фоновые команды через терминал клиента на сервере ACP (change
/// `add-background-jobs`, задача 3.3; agent-acp-server «Фоновые команды через
/// терминал клиента»: «Клиент без terminal», «Разрыв соединения с терминальной
/// задачей»; design.md D3, D12, D15, D19; JOB-8).
///
/// Почему отдельный файл: проверяется решение сервера о фоновом режиме
/// сессии по `clientCapabilities.terminal` соединения и судьба задачи при
/// разрыве этого соединения. Это не проекция одного вызова и не жизнь
/// локального процесса (`background_jobs_test.dart`).
///
/// Как устроены тесты: сервер без `localEnv`, модель — сценарий. Всё
/// наблюдаемое берётся с провода (кадры клиента), из логгера и из контекстов
/// запросов к модели (схемы инструментов, сообщения). Имён классов env и
/// `JobState.lost` тест не использует: состояние `lost` видно по уведомлению
/// в контексте модели (D15.4), блок терминала — по кадрам `tool_call_update`
/// (D15.5).
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  /// Умолчание `jobs.poll_interval` (D12).
  const poll = Duration(seconds: 5);

  /// `clientCapabilities` без `terminal` (поле отсутствует) и с
  /// `terminal: false` (`10-Terminal.md`, «Checking Support»).
  const fsOnly = {
    'fs': {'readTextFile': true, 'writeTextFile': true},
  };
  const terminalFalse = {
    'fs': {'readTextFile': true, 'writeTextFile': true},
    'terminal': false,
  };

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

  /// Контексты запросов к модели по порядку: схемы инструментов и сообщения.
  final contexts = <LlmContext>[];

  /// Провайдер-обёртка над сценарием: запоминает контекст каждого шага.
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

  setUp(contexts.clear);

  Map<String, ToolSchema> toolsOf(LlmContext context) => {
    for (final tool in context.tools) tool.name: tool,
  };

  bool hasBackgroundParameter(LlmContext context) =>
      ((toolsOf(context)['exec']!.parameters['properties']! as Map).keys)
          .contains('run_in_background');

  String messagesText(LlmContext context) => [
    for (final message in context.messages)
      message.content.whereType<TextContent>().map((b) => b.text).join('\n'),
  ].join('\n---\n');

  /// Терминалы клиента: `term_1`, вывод без выхода. `terminal/wait_for_exit`
  /// отвечает сразу, чтобы нарушение D15 (его вызов) не подвешивало тест.
  void serveTerminals(TestClient client) {
    client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
    client.handlers['terminal/output'] = (_) => {
      'output': 'ready\n',
      'truncated': false,
    };
    client.handlers['terminal/wait_for_exit'] = (_) => {'exitCode': 0};
    client.handlers['terminal/kill'] = (_) => <String, Object?>{};
    client.handlers['terminal/release'] = (_) => <String, Object?>{};
  }

  /// Методы `terminal/*` в запросах агента клиенту, по порядку.
  List<String> terminalRequests(TestClient client) => [
    for (final frame in client.received)
      if (frame is JsonRpcRequest && frame.method.startsWith('terminal/'))
        frame.method,
  ];

  Future<void> setMode(TestClient client, String sessionId, String mode) async {
    await client.request('session/set_mode', {
      'sessionId': sessionId,
      'modeId': mode,
    });
  }

  Future<JsonRpcResponse> load(TestClient client, String sessionId) =>
      client.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

  Future<JsonRpcResponse> promptOn(TestClient client, String sessionId) =>
      client.request('session/prompt', {
        'sessionId': sessionId,
        'prompt': [
          {'type': 'text', 'text': 'Go on'},
        ],
      });

  group('клиент объявил terminal (контраст для клиента без terminal)', () {
    for (final withListing in [false, true]) {
      test('the step schema has run_in_background, job_output and job_kill, '
          'no acp.session.background_off '
          '(${withListing ? 'with' : 'without'} localListing)', () async {
        final listing = _LocalListing();
        h = await ServerHarness.start(
          localListing: withListing ? (_) => listing : null,
          provider: scripted([text('Hello.')]),
        );
        await h.initialize();
        final sessionId = await h.newSession();

        final response = await h.prompt(sessionId, 'Hi');

        expect(response.resultMap, {'stopReason': 'end_turn'});
        final tools = toolsOf(contexts.first);
        expect(hasBackgroundParameter(contexts.first), isTrue);
        expect(tools, contains('job_output'));
        expect(tools, contains('job_kill'));
        expect(h.logger.eventsOf('acp.session.background_off'), isEmpty);
        expect(listing.spawnCalls, isEmpty);
      });
    }
  });

  group('клиент без terminal', () {
    final variants = {
      'the terminal field is absent': fsOnly,
      'terminal is false': terminalFalse,
    };
    for (final MapEntry(key: name, value: capabilities) in variants.entries) {
      for (final withListing in [false, true]) {
        test('$name (${withListing ? 'with' : 'without'} localListing): no '
            'run_in_background, no job_* tools, no terminal/* requests, the '
            'log is acp.session.background_off', () async {
          final listing = _LocalListing();
          h = await ServerHarness.start(
            // Локальный листинг умеет `BackgroundShell`, но решает env
            // клиента ACP под `ListingOverlayEnv` (D3, правило обёрток).
            localListing: withListing ? (_) => listing : null,
            provider: scripted([
              toolStep('call_1', 'exec', {'command': 'echo hi'}),
              text('Done.'),
            ]),
          );
          await h.initialize(clientCapabilities: capabilities);
          final sessionId = await h.newSession();
          await setMode(h.client, sessionId, 'bypass');
          serveTerminals(h.client);

          final response = await h.prompt(sessionId, 'Run it');

          expect(response.resultMap, {'stopReason': 'end_turn'});
          final first = contexts.first;
          final tools = toolsOf(first);
          expect(tools, contains('exec'));
          expect(hasBackgroundParameter(first), isFalse);
          expect(tools, isNot(contains('job_output')));
          expect(tools, isNot(contains('job_kill')));
          // Обычный `exec` без terminal — `shellUnavailable` без запроса.
          expect(terminalRequests(h.client), isEmpty);
          expect(listing.spawnCalls, isEmpty);
          final offs = h.logger.eventsOf('acp.session.background_off');
          expect(
            offs,
            hasLength(1),
            reason:
                'the server logs acp.session.background_off once when it '
                'picks the session env (D12, D15)',
          );
          expect(offs.single.fields['session_id'], sessionId);
          expect(offs.single.fields['reason'], 'client_terminal_not_declared');
        });
      }
    }

    test('a connection without terminal that picks up a background session '
        'gets shellUnavailable on a new background start, with no terminal/* '
        'request', () async {
      h = await ServerHarness.start(
        detachGrace: Duration.zero,
        provider: scripted([
          text('Hi.'),
          toolStep('call_1', 'exec', {
            'command': 'sleep 600',
            'run_in_background': true,
          }),
          text('Done.'),
        ]),
      );
      await h.initialize();
      final sessionId = await h.newSession();
      await setMode(h.client, sessionId, 'bypass');
      await h.prompt(sessionId, 'Hello');
      // Исходное соединение объявило terminal: у сессии фоновый режим.
      expect(hasBackgroundParameter(contexts.first), isTrue);
      await h.client.transport.close();
      await pumpEventQueue();

      final other = await h.connect(clientCapabilities: fsOnly);
      serveTerminals(other);
      final loaded = await load(other, sessionId);
      expect(loaded.error, isNull);
      final response = await promptOn(other, sessionId);

      expect(response.resultMap, {'stopReason': 'end_turn'});
      // Схема сессии не меняется (решение принимается при открытии, D15), а
      // запуск отказывает без запросов клиенту.
      expect(hasBackgroundParameter(contexts[1]), isTrue);
      final result = TestClient.updates(other.received).lastWhere(
        (u) =>
            u['toolCallId'] == 'call_1' &&
            u['sessionUpdate'] == 'tool_call_update' &&
            u['status'] != 'in_progress',
      );
      expect(result['status'], 'failed');
      expect('${result['content']}', contains('not available'));
      expect(terminalRequests(other), isEmpty);
    });
  });

  group('выбор env при session/load сессии, не открытой в сервере', () {
    // Спецификация выбирает env при `session/new` и при `session/load`
    // (`_sessionLoad` собирает env отдельным вызовом): второй сервер над тем
    // же журналом открывает сессию заново, с `clientCapabilities` своего
    // соединения.
    for (final MapEntry(key: name, value: capabilities) in {
      'terminal is false': terminalFalse,
      'the terminal field is absent': fsOnly,
    }.entries) {
      test('$name: the loaded session has no background mode and logs '
          'acp.session.background_off', () async {
        final first = await ServerHarness.start();
        await first.initialize();
        final sessionId = await first.newSession();
        await first.dispose();
        h = await ServerHarness.start(
          sessions: first.store,
          provider: scripted([text('Hello.')]),
        );
        await h.initialize(clientCapabilities: capabilities);

        expect((await load(h.client, sessionId)).error, isNull);
        final response = await promptOn(h.client, sessionId);

        expect(response.resultMap, {'stopReason': 'end_turn'});
        expect(hasBackgroundParameter(contexts.first), isFalse);
        expect(toolsOf(contexts.first), isNot(contains('job_output')));
        final offs = h.logger.eventsOf('acp.session.background_off');
        expect(
          offs,
          hasLength(1),
          reason:
              'session/load of a session not open in the server picks '
              'the env too (D15)',
        );
        expect(offs.single.fields['session_id'], sessionId);
        expect(offs.single.fields['reason'], 'client_terminal_not_declared');
        expect(terminalRequests(h.client), isEmpty);
      });
    }

    test('terminal is true: the loaded session has background mode', () async {
      final first = await ServerHarness.start();
      await first.initialize();
      final sessionId = await first.newSession();
      await first.dispose();
      h = await ServerHarness.start(
        sessions: first.store,
        provider: scripted([text('Hello.')]),
      );
      await h.initialize();

      expect((await load(h.client, sessionId)).error, isNull);
      await promptOn(h.client, sessionId);

      expect(hasBackgroundParameter(contexts.first), isTrue);
      expect(toolsOf(contexts.first), contains('job_output'));
      expect(toolsOf(contexts.first), contains('job_kill'));
      expect(h.logger.eventsOf('acp.session.background_off'), isEmpty);
    });
  });

  group('вызовы фонового запуска и остановки (D15.3, D15.5)', () {
    Map<String, Object?> lastUpdate(TestClient client, String callId) =>
        TestClient.updates(client.received).lastWhere(
          (u) =>
              u['toolCallId'] == callId &&
              u['sessionUpdate'] == 'tool_call_update' &&
              u['status'] != 'in_progress',
        );

    test('the final update of the background exec carries the terminal block '
        'first, then the text of the launch result (D15.5)', () async {
      h = await ServerHarness.start(
        provider: scripted([
          toolStep('call_1', 'exec', {
            'command': 'sleep 600',
            'run_in_background': true,
          }),
          text('Started.'),
        ]),
      );
      await h.initialize();
      final sessionId = await h.newSession();
      await setMode(h.client, sessionId, 'bypass');
      serveTerminals(h.client);

      await h.prompt(sessionId, 'Start it');

      final content = lastUpdate(h.client, 'call_1')['content']! as List;
      expect(content, hasLength(2));
      expect(content[0], {'type': 'terminal', 'terminalId': 'term_1'});
      expect((content[1]! as Map)['type'], 'content');
      expect('${content[1]}', contains('You will receive a notice'));
    });

    test('a session without background mode: exec with run_in_background runs '
        'as a plain exec, the final update has [text] and no terminal block '
        '(D15.5, "Какой вызов фоновый")', () async {
      h = await ServerHarness.start(
        // `jobs.enabled: false`: фонового режима нет, а валидатор `exec`
        // игнорирует лишний ключ `run_in_background` (D15.5).
        rootConfig: CoreConfig(
          defaultModel: scriptedModel,
          jobs: const JobsConfig(enabled: false),
        ),
        provider: scripted([
          toolStep('call_1', 'exec', {
            'command': 'echo hi',
            'run_in_background': true,
          }),
          text('Done.'),
        ]),
      );
      await h.initialize();
      final sessionId = await h.newSession();
      await setMode(h.client, sessionId, 'bypass');
      serveTerminals(h.client);

      final response = await h.prompt(sessionId, 'Run it');

      expect(response.resultMap, {'stopReason': 'end_turn'});
      expect(hasBackgroundParameter(contexts.first), isFalse);
      expect(
        terminalRequests(h.client),
        containsAllInOrder(['terminal/create', 'terminal/wait_for_exit']),
      );
      final content = lastUpdate(h.client, 'call_1')['content']! as List;
      expect(content, hasLength(1));
      expect((content.single! as Map)['type'], 'content');
      expect(
        content.where((b) => (b! as Map)['type'] == 'terminal'),
        isEmpty,
        reason: 'a plain exec has no terminal block in the final update',
      );
    });

    test('job_kill of a process that already exited: the out-of-turn poll '
        'shows exited, the answer says "is not running (state: exited 3)", '
        'no terminal/kill (D15.3)', () async {
      h = await ServerHarness.start(
        provider: scripted([
          toolStep('call_1', 'exec', {
            'command': 'sleep 600',
            'run_in_background': true,
          }),
          // Id первой задачи при `SequentialIdGenerator` харнесса. В фикстуре
          // `acp/tool-exec-background-terminal` он `job_00000005` (D15.6):
          // харнесс до задачи тратит `nextChars` на один раз больше (в нём
          // свой набор вызовов, в том числе `newSession`), поэтому здесь `6`.
          // Литерал привязан к сборке `ServerHarness`: риск «Id задачи в
          // фикстуре и тестах» (design.md, раздел «Риски»); при изменении
          // сборки правится вместе с ней.
          toolStep('call_2', 'job_kill', {'id': 'job_00000006'}),
          text('Done.'),
        ]),
      );
      await h.initialize();
      final sessionId = await h.newSession();
      await setMode(h.client, sessionId, 'bypass');
      serveTerminals(h.client);
      // Процесс вышел после запуска: любой опрос видит выход.
      h.client.handlers['terminal/output'] = (_) => {
        'output': 'ready\nbye\n',
        'truncated': false,
        'exitStatus': {'exitCode': 3},
      };

      await h.prompt(sessionId, 'Start and stop it');

      expect(
        '${lastUpdate(h.client, 'call_2')['content']}',
        contains('is not running (state: exited 3)'),
      );
      expect(terminalRequests(h.client), isNot(contains('terminal/kill')));
      expect(
        terminalRequests(h.client).where((m) => m == 'terminal/release'),
        hasLength(1),
      );
    });
  });

  group('разрыв соединения с терминальной задачей', () {
    test('after the disconnect the job is lost: no terminal/* with its '
        'terminalId to anyone, the next turn of the new connection gets the '
        'lost notice', () async {
      h = await ServerHarness.start(
        detachGrace: Duration.zero,
        provider: scripted([
          toolStep('call_1', 'exec', {
            'command': 'sleep 600',
            'run_in_background': true,
          }),
          text('Started.'),
          text('Noted.'),
        ]),
      );
      await h.initialize();
      final sessionId = await h.newSession();
      await setMode(h.client, sessionId, 'bypass');
      serveTerminals(h.client);

      final first = await h.prompt(sessionId, 'Start the server');

      expect(first.resultMap, {'stopReason': 'end_turn'});
      // Исходные условия: фоновый запуск через терминал клиента.
      final create = h.client.received
          .whereType<JsonRpcRequest>()
          .where((r) => r.method == 'terminal/create')
          .single;
      expect((create.params! as Map)['outputByteLimit'], isA<int>());
      expect(
        terminalRequests(h.client),
        isNot(contains('terminal/wait_for_exit')),
      );
      final launched = terminalRequests(h.client).length;

      await h.client.transport.close();
      await pumpEventQueue();
      // Время идёт: ни опрос по таймеру, ни остановка ничего не шлют.
      await h.clock.elapse(poll * 3);
      await pumpEventQueue();

      final other = await h.connect();
      serveTerminals(other);
      expect((await load(other, sessionId)).error, isNull);
      await h.clock.elapse(poll * 3);
      final second = await promptOn(other, sessionId);

      expect(second.resultMap, {'stopReason': 'end_turn'});
      // Ни одного `terminal/*` ни новому клиенту, ни (после разрыва) старому.
      expect(terminalRequests(other), isEmpty);
      expect(terminalRequests(h.client).length, launched);
      // Закрытие сессий при остановке агента тоже ничего не шлёт: `reattach`
      // подменил запросы связи сессии запросами нового соединения, но
      // терминал принадлежит старому, и `kill`/`release` через новое
      // соединение были бы запросом по чужому `terminalId` (D15).
      await h.server.shutdown(grace: Duration.zero);
      expect(terminalRequests(other), isEmpty);
      expect(terminalRequests(h.client).length, launched);
      // Уведомление `lost` — в первом шаге хода нового соединения.
      final step = messagesText(contexts[2]);
      expect(step, contains('<job-notice'));
      expect(step, contains('status="lost"'));
      expect(
        step,
        contains(
          'The background command was lost: the client terminal that ran it '
          'is no longer available.',
        ),
      );
    });
  });
  group('закрытая сессия и соединение (bound-background-job-memory, D6)', () {
    test('Закрытая сессия не удерживается соединением: delete сессии с '
        'терминальной задачей с опросом шлёт terminal/kill и terminal/release, '
        'а после разрыва соединения запросов, уведомлений и записей job '
        'больше нет', () async {
      h = await ServerHarness.start(
        provider: scripted([
          toolStep('call_1', 'exec', {
            'command': 'sleep 600',
            'run_in_background': true,
          }),
          text('Started.'),
        ]),
      );
      await h.initialize(
        clientCapabilities: {
          'fs': {'readTextFile': true, 'writeTextFile': true},
          'terminal': true,
          '_meta': {
            'codelab': {
              'sessionActions': {'version': 1},
            },
          },
        },
      );
      final sessionId = await h.newSession();
      await setMode(h.client, sessionId, 'bypass');
      serveTerminals(h.client);
      await h.prompt(sessionId, 'Start the server');

      final deleted = await h.client.request('_codelab/session/delete', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
      });

      expect(deleted.error, isNull);
      // Закрытие сессии останавливает задачу и отпускает терминал.
      final closing = terminalRequests(h.client);
      expect(closing, contains('terminal/kill'));
      expect(closing.where((m) => m == 'terminal/release'), hasLength(1));
      final framesBefore = h.client.received.length;

      // Соединение остаётся открытым, затем рвётся: процесс задачи не шлёт
      // запросов и не пишет в журнал (сессии уже нет).
      await h.clock.elapse(poll * 3);
      await pumpEventQueue();
      await h.client.transport.close();
      await pumpEventQueue();
      await h.clock.elapse(poll * 3);
      await pumpEventQueue();

      expect(h.client.received.length, framesBefore);
      expect(h.logger.eventsOf('acp.terminal.release_failed'), isEmpty);
    });
  });
}

/// Локальный листинг с портом [BackgroundShell]: так же, как
/// `LocalExecutionEnv` у `serve --stdio`. Если сервер запустит фон в нём, а не
/// в терминале клиента, `spawn` будет виден в [spawnCalls] (D3: листинг на
/// возможность сессии не влияет).
final class _LocalListing
    implements ExecutionEnv, DirectoryListing, BackgroundShell {
  _LocalListing() : _inner = MemoryExecutionEnv(cwd: '/work/demo');

  final MemoryExecutionEnv _inner;

  /// Команды, которые запросили у листинга как у фонового env.
  final spawnCalls = <String>[];

  @override
  String get cwd => _inner.cwd;

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    spawnCalls.add(command);
    return const Err(ExecError(ExecErrorCode.spawnFailed));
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
