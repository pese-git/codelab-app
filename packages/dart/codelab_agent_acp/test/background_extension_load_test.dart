import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcMessage, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/background_support.dart';
import 'support/server_harness.dart';

/// Догон вывода и метка задачи при `session/load` (change
/// `stream-background-job-output`, итерация 1, задача 1.7; agent-acp-server
/// «Догон после session/load», agent-sessions «Метка задачи при реплее»;
/// design.md D14 «Переподключение и догон», AGENTS.md §9).
///
/// Почему отдельный файл: проверяется поведение при смене соединения сессии
/// (`SessionBridge.reattach`) и при реплее журнала, а не контракт потока на
/// одном соединении (`background_extension_test.dart`).
///
/// Допущения: журнал реплея собран вручную (форма записей `job` — §17.9.10,
/// как в `job_lines.dart` ядра); «A после закрытия не получает ничего»
/// проверяется неизменностью числа кадров A после закрытия его конца.
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  const outputMethod = '_codelab/background/output';
  const exitMethod = '_codelab/background/exit';

  Future<JsonRpcResponse> load(TestClient client, String sessionId) =>
      client.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

  group('догон после session/load', () {
    test('B получает вывод с начала кольца и живой вывод; реплей несёт метку '
        'со state running; A после закрытия не получает ничего', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        detachGrace: Duration.zero,
        steps: [startStep(), textStep('Started.')],
      );
      final (a, _) = await connectStamped(h);
      final sessionId = await newBypassSession(a);
      final jobId = await startJobOn(a, sessionId);
      env.process.emit('abc\n');
      await advanceUntil(
        h,
        () => notificationsOf(a.received, outputMethod).isNotEmpty,
      );
      // A закрывается: сессия остаётся (detachGrace = 0 отменяет только ход),
      // задача жива.
      await a.transport.close();
      await pumpEventQueue();
      expect(env.process.isRunning, isTrue);
      final framesOfA = a.received.length;

      final (b, _) = await connectStamped(h);
      final response = await load(b, sessionId);
      expect(response.error, isNull);
      await advanceUntil(
        h,
        () => notificationsOf(b.received, outputMethod).isNotEmpty,
      );

      // Реплей (кадры до ответа) несёт метку со state running.
      final replay = b.received.take(b.received.indexOf(response));
      final created = TestClient.updates(replay).singleWhere(
        (u) => u['sessionUpdate'] == 'tool_call' && u['toolCallId'] == 'call_1',
      );
      expect(backgroundMeta(created), {
        'jobId': jobId,
        'kind': 'local',
        'state': 'running',
      });
      // Догон — после ответа на session/load, с начала кольца.
      final catchUp = notificationsOf(b.received, outputMethod);
      expect(catchUp, hasLength(1));
      expect(catchUp.single['offset'], 0);
      expect(catchUp.single['text'], 'abc\n');
      expect(catchUp.single['jobId'], jobId);
      expect(
        indexOfNotification(b.received, outputMethod, catchUp.single),
        greaterThan(b.received.indexOf(response)),
      );
      expect(notificationsOf(b.received, exitMethod), isEmpty);

      // Дальше — живой вывод без дублей догона.
      env.process.emit('def\n');
      await advanceUntil(
        h,
        () => notificationsOf(b.received, outputMethod).length >= 2,
      );
      final live = notificationsOf(b.received, outputMethod);
      expect([for (final o in live) o['offset']], [0, 4]);
      expect([for (final o in live) o['text']], ['abc\n', 'def\n']);
      expect(a.received, hasLength(framesOfA), reason: 'A ничего не получил');
      expect(env.process.killCalls, 0);
    });

    test('завершённая в памяти задача: после ответа B получает вывод с начала '
        'кольца и затем exit ровно один раз', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        detachGrace: Duration.zero,
        steps: [startStep(), textStep('Started.')],
      );
      final (a, _) = await connectStamped(h);
      final sessionId = await newBypassSession(a);
      final jobId = await startJobOn(a, sessionId);
      env.process.emit('abc\n');
      env.process.exit(0);
      await advanceUntil(
        h,
        () => notificationsOf(a.received, exitMethod).isNotEmpty,
      );
      await a.transport.close();
      await pumpEventQueue();

      final (b, _) = await connectStamped(h);
      final response = await load(b, sessionId);
      await advanceUntil(
        h,
        () => notificationsOf(b.received, exitMethod).isNotEmpty,
      );

      final outputs = notificationsOf(b.received, outputMethod);
      expect([for (final o in outputs) o['offset']], [0]);
      expect(outputs.single['text'], 'abc\n');
      final exits = notificationsOf(b.received, exitMethod);
      expect(exits, hasLength(1));
      expect(exits.single['jobId'], jobId);
      expect(exits.single['state'], 'exited');
      expect(exits.single['outputBytes'], 4);
      expect(
        indexOfNotification(b.received, outputMethod, outputs.single),
        greaterThan(b.received.indexOf(response)),
      );
      expect(
        indexOfNotification(b.received, exitMethod, exits.single),
        greaterThan(
          indexOfNotification(b.received, outputMethod, outputs.single),
        ),
      );
    });
  });

  group('догон сжатого кольца', () {
    test('завершённая задача со сжатым кольцом: B получает хвост с offset '
        '≥ 60000 − 16384 и один exit с outputBytes 60000 '
        '(bound-background-job-memory, D3; «Догон сжатого кольца»)', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        detachGrace: Duration.zero,
        rootConfig: CoreConfig(
          defaultModel: scriptedModel,
          jobs: const JobsConfig(maxRunning: 1, bufferBytes: 65536),
        ),
        steps: [
          startStep(),
          textStep('Started.'),
          startStep('call_2'),
          textStep('Started again.'),
        ],
      );
      final (a, _) = await connectStamped(h);
      final sessionId = await newBypassSession(a);
      final jobX = await startJobOn(a, sessionId);
      final line = '${'o' * 99}\n';
      env.processes.first
        ..emit(line * 600)
        ..exit(0);
      await advanceUntil(
        h,
        () => notificationsOf(a.received, exitMethod).isNotEmpty,
      );
      // Задача Y при `max_running: 1` сжимает кольцо завершённой X.
      await startJobOn(a, sessionId, toolCallId: 'call_2');
      await a.transport.close();
      await pumpEventQueue();

      final (b, _) = await connectStamped(h);
      final response = await load(b, sessionId);
      expect(response.error, isNull);
      await advanceUntil(
        h,
        () => notificationsOf(b.received, exitMethod).isNotEmpty,
      );

      final outputs = [
        for (final o in notificationsOf(b.received, outputMethod))
          if (o['jobId'] == jobX) o,
      ];
      expect(outputs, isNotEmpty);
      expect(
        outputs.first['offset'] as int,
        allOf(greaterThanOrEqualTo(60000 - 16384), lessThan(60000)),
        reason: 'догон начинается с начала сжатого кольца, не с 0',
      );
      final exits = [
        for (final e in notificationsOf(b.received, exitMethod))
          if (e['jobId'] == jobX) e,
      ];
      expect(exits, hasLength(1));
      expect(exits.single['outputBytes'], 60000);
    });
  });

  group('догон после соединения без согласия', () {
    test('A без background запустил задачу, B с background загрузил сессию: '
        'реплей несёт метку, затем приходят output и exit', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        detachGrace: Duration.zero,
        steps: [startStep(), textStep('Started.')],
      );
      // Метка не ушла: соединение A не согласовало расширение.
      final (a, _) = await connectStamped(h, capabilities: plainCaps);
      final sessionId = await newBypassSession(a);
      final jobId = await startJobOn(a, sessionId);
      env.process.emit('abc\n');
      await pumpEventQueue();
      await a.transport.close();
      await pumpEventQueue();

      final (b, _) = await connectStamped(h);
      final response = await load(b, sessionId);
      expect(response.error, isNull);
      final replay = b.received.take(b.received.indexOf(response));
      final created = TestClient.updates(replay).singleWhere(
        (u) => u['sessionUpdate'] == 'tool_call' && u['toolCallId'] == 'call_1',
      );
      expect(backgroundMeta(created)?['jobId'], jobId);
      await advanceUntil(
        h,
        () => notificationsOf(b.received, outputMethod).isNotEmpty,
      );
      env.process.exit(0);
      await advanceUntil(
        h,
        () => notificationsOf(b.received, exitMethod).isNotEmpty,
      );
      expect(notificationsOf(b.received, outputMethod).first['text'], 'abc\n');
      expect(notificationsOf(b.received, exitMethod).single['jobId'], jobId);
    });
  });

  group('метка задачи при реплее', () {
    const at = '2026-10-21T08:00:00.000Z';
    const sessionId = '01JB8Q2W6R9T3M5K7N1P4X8Z0D';

    Map<String, Object?> message(
      String id,
      String? parent,
      Map<String, Object?> body,
    ) => {
      'type': 'message',
      'id': id,
      'parentId': parent,
      'timestamp': at,
      'message': body,
    };

    Map<String, Object?> job(String id, String parent, String status) => {
      'type': 'job',
      'id': id,
      'parentId': parent,
      'timestamp': at,
      'jobId': 'job_aaaaaaaa',
      'toolCallId': 'call_1',
      'command': 'dev-server',
      'cwd': '/work/demo',
      'kind': 'local',
      'status': status,
      if (status == 'exited') 'exitCode': 0,
      'startedAt': at,
      if (status == 'exited') 'endedAt': at,
      'maxDurationMs': 28800000,
    };

    Future<void> seedJournal() async {
      final usage = {
        'input': 0,
        'output': 0,
        'cacheRead': 0,
        'cacheWrite': 0,
        'cost': {
          'input': 0.0,
          'output': 0.0,
          'cacheRead': 0.0,
          'cacheWrite': 0.0,
        },
      };
      final records = <Map<String, Object?>>[
        {
          'type': 'session',
          'version': 1,
          'id': sessionId,
          'cwd': '/work/demo',
          'created': at,
          'agent': {'name': 'codelab-agent', 'version': '0.1.0'},
        },
        message('r1', null, {
          'role': 'user',
          'content': [
            {'type': 'text', 'text': 'Start the server'},
          ],
          'timestamp': at,
        }),
        message('r2', 'r1', {
          'role': 'assistant',
          'content': [
            {
              'type': 'toolCall',
              'id': 'call_1',
              'name': 'exec',
              'arguments': {'command': 'dev-server', 'run_in_background': true},
            },
          ],
          'model': {'provider': 'scripted', 'id': 'scripted-1'},
          'usage': usage,
          'stopReason': 'stop',
          'timestamp': at,
        }),
        job('j1', 'r2', 'running'),
        {
          'type': 'message',
          'id': 'r3',
          'parentId': 'j1',
          'timestamp': at,
          'outcome': 'completed',
          'message': {
            'role': 'toolResult',
            'toolCallId': 'call_1',
            'toolName': 'exec',
            'content': [
              {
                'type': 'text',
                'text': 'Started in background as job_aaaaaaaa.',
              },
            ],
            'isError': false,
            'timestamp': at,
          },
        },
        message('r4', 'r3', {
          'role': 'assistant',
          'content': [
            {'type': 'text', 'text': 'Started.'},
          ],
          'model': {'provider': 'scripted', 'id': 'scripted-1'},
          'usage': usage,
          'stopReason': 'stop',
          'timestamp': at,
        }),
        job('j2', 'r4', 'exited'),
      ];
      await h.store.create(SessionHeader.fromJson(records.first));
      for (final record in records.skip(1)) {
        await h.store.append(
          SessionId(sessionId),
          SessionRecord.fromJson(record),
        );
      }
    }

    /// Кадры реплея `session/load` (до ответа) на соединении [client].
    Future<List<JsonRpcMessage>> replayOf(TestClient client) async {
      final response = await load(client, sessionId);
      expect(response.error, isNull);
      return client.received.take(client.received.indexOf(response)).toList();
    }

    test('соединение с background получает метку со state exited, '
        'соединение без него — tool_call без метки; отдельных кадров из '
        'записей job нет', () async {
      h = await ServerHarness.start();
      await seedJournal();
      final withBackground = await h.connect(
        clientCapabilities: backgroundCaps,
      );
      final replayWith = await replayOf(withBackground);
      final without = await h.connect(clientCapabilities: plainCaps);
      final replayWithout = await replayOf(without);

      Map<String, Object?> toolCall(List<JsonRpcMessage> replay) =>
          TestClient.updates(replay).singleWhere(
            (u) =>
                u['sessionUpdate'] == 'tool_call' &&
                u['toolCallId'] == 'call_1',
          );
      expect(backgroundMeta(toolCall(replayWith)), {
        'jobId': 'job_aaaaaaaa',
        'kind': 'local',
        'state': 'exited',
      });
      expect(backgroundMeta(toolCall(replayWithout)), isNull);
      // Записи `job` не дают отдельных кадров реплея: набор видов кадров у
      // соединений одинаков, различается только метка на tool_call.
      expect(
        [for (final u in TestClient.updates(replayWith)) u['sessionUpdate']],
        [for (final u in TestClient.updates(replayWithout)) u['sessionUpdate']],
      );
      // Задача известна только по журналу: потока вывода нет.
      expect(notificationsOf(withBackground.received, outputMethod), isEmpty);
      expect(notificationsOf(withBackground.received, exitMethod), isEmpty);
    });
  });
}
