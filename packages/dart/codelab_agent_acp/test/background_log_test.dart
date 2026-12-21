import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/background_support.dart';
import 'support/server_harness.dart';

/// Журнал расширения `background` на стороне агента (change
/// `stream-background-job-output`, итерация 1, задача 1.20;
/// `docs/architecture/observability.md` §35: `acp.background.kill`,
/// `acp.background.kill_rejected`, `acp.background.catch_up`).
///
/// Почему отдельный файл: проверяется только журнал (уровень, поля, чего в
/// записях быть не должно), а не контракт на проводе
/// (`background_extension_test.dart`, `background_extension_load_test.dart`).
///
/// Как устроены тесты: записи читает `RecordingLogger` харнесса
/// (`h.logger.eventsOf`), как в других тестах пакета. Это тест-страж:
/// код не менялся, записи уже соответствуют документу.
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  const killMethod = '_codelab/background/kill';
  const secretOutput = 'SECRET-OUTPUT-TEXT\n';

  /// Все поля всех записей `acp.background.*` одной строкой: в ней не должно
  /// быть текста вывода, команды и `cwd` (`AGENTS.md` §16, observability §35).
  String backgroundLogDump() => [
    for (final r in h.logger.records)
      if (r.event.startsWith('acp.background.')) '${r.event} ${r.fields}',
  ].join('\n');

  void expectNoSensitive() {
    final dump = backgroundLogDump();
    expect(dump, isNot(contains('SECRET-OUTPUT')));
    expect(dump, isNot(contains('/work/demo')));
    // Команда фоновой задачи сценария (`startStep`) не попадает в журнал.
    expect(dump, isNot(contains('sleep')));
    expect(dump, isNot(contains('command')));
    expect(dump, isNot(contains('cwd')));
  }

  group('acp.background.kill_rejected', () {
    test('not_negotiated: warning, -32601, без session_id и job_id', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h, capabilities: plainCaps);
      final sessionId = await newBypassSession(client);
      final jobId = await startJobOn(client, sessionId);

      final response = await client.request(killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });

      expect(response.errorCode, -32601);
      final logs = h.logger.eventsOf('acp.background.kill_rejected');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.warning);
      expect(logs.single.fields, {'reason': 'not_negotiated'});
      expectNoSensitive();
    });

    test('session_not_found: чужая и неизвестная сессии, -32002, с '
        'session_id и job_id', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (owner, _) = await connectStamped(h);
      final sessionId = await newBypassSession(owner);
      final jobId = await startJobOn(owner, sessionId);
      final (other, _) = await connectStamped(h);
      const unknownSession = '01JB8Q2W6R9T3M5K7N1P4X8Z0D';

      final foreign = await other.request(killMethod, {
        'sessionId': sessionId,
        'jobId': jobId,
      });
      final unknown = await other.request(killMethod, {
        'sessionId': unknownSession,
        'jobId': jobId,
      });

      expect(foreign.errorCode, -32002);
      expect(unknown.errorCode, -32002);
      final logs = h.logger.eventsOf('acp.background.kill_rejected');
      expect(logs, hasLength(2));
      for (final log in logs) {
        expect(log.level, LogLevel.warning);
        expect(log.fields['reason'], 'session_not_found');
        expect(log.fields['job_id'], jobId);
      }
      expect(
        [for (final l in logs) l.fields['session_id']],
        [sessionId, unknownSession],
      );
      expectNoSensitive();
    });

    test('unknown_job: -32602 unknownJob, с session_id и job_id', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      await startJobOn(client, sessionId);

      final response = await client.request(killMethod, {
        'sessionId': sessionId,
        'jobId': 'job_zzzzzzzz',
      });

      expect(response.errorCode, -32602);
      final logs = h.logger.eventsOf('acp.background.kill_rejected');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.warning);
      expect(logs.single.fields, {
        'reason': 'unknown_job',
        'session_id': sessionId,
        'job_id': 'job_zzzzzzzz',
      });
      expectNoSensitive();
    });

    test('отказы по форме параметров не журналируются', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      await startJobOn(client, sessionId);

      final badJob = await client.request(killMethod, {
        'sessionId': sessionId,
        'jobId': 42,
      });
      final badSession = await client.request(killMethod, {
        'sessionId': 42,
        'jobId': 'job_zzzzzzzz',
      });

      expect(badJob.errorCode, -32602);
      expect(badSession.errorCode, -32602);
      expect(h.logger.eventsOf('acp.background.kill_rejected'), isEmpty);
      expect(h.logger.eventsOf('acp.background.kill'), isEmpty);
    });
  });

  group('acp.background.kill', () {
    test('info: session_id, job_id, state после остановки; без текста '
        'вывода, команды и cwd', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        steps: [startStep(), textStep('Started.')],
      );
      final (client, _) = await connectStamped(h);
      final sessionId = await newBypassSession(client);
      final jobId = await startJobOn(client, sessionId);
      env.process.emit(secretOutput);
      await advanceUntil(h, () => false, maxSteps: 30);

      var done = false;
      final future = client
          .request(killMethod, {'sessionId': sessionId, 'jobId': jobId})
          .whenComplete(() => done = true);
      await advanceUntil(h, () => done);
      final response = await future;

      expect(response.resultMap, {'state': 'killed'});
      final logs = h.logger.eventsOf('acp.background.kill');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.info);
      expect(logs.single.fields, {
        'session_id': sessionId,
        'job_id': jobId,
        'state': 'killed',
      });
      expect(h.logger.eventsOf('acp.background.kill_rejected'), isEmpty);
      expectNoSensitive();
    });
  });

  group('acp.background.catch_up', () {
    test('после session/load с живой задачей: info, session_id и jobs: 1; '
        'без текста вывода', () async {
      final env = ControlledBackgroundEnv();
      h = await ServerHarness.start(
        localEnv: (_) => env,
        detachGrace: Duration.zero,
        steps: [startStep(), textStep('Started.')],
      );
      final (a, _) = await connectStamped(h);
      final sessionId = await newBypassSession(a);
      await startJobOn(a, sessionId);
      env.process.emit(secretOutput);
      await advanceUntil(h, () => false, maxSteps: 30);
      await a.transport.close();
      await pumpEventQueue();
      expect(h.logger.eventsOf('acp.background.catch_up'), isEmpty);

      final (b, _) = await connectStamped(h);
      final response = await b.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

      expect(response.error, isNull);
      final logs = h.logger.eventsOf('acp.background.catch_up');
      expect(logs, hasLength(1));
      expect(logs.single.level, LogLevel.info);
      expect(logs.single.fields, {'session_id': sessionId, 'jobs': 1});
      expectNoSensitive();
    });

    test('jobs = 0: записи нет', () async {
      h = await ServerHarness.start(
        localEnv: (_) => ControlledBackgroundEnv(),
        detachGrace: Duration.zero,
        steps: [textStep('Hi.')],
      );
      final (a, _) = await connectStamped(h);
      final sessionId = await newBypassSession(a);
      await a.transport.close();
      await pumpEventQueue();

      final (b, _) = await connectStamped(h);
      final response = await b.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });

      expect(response.error, isNull);
      expect(h.logger.eventsOf('acp.background.catch_up'), isEmpty);
      expect(h.logger.eventsOf('acp.background.catch_up_failed'), isEmpty);
    });
  });
}
