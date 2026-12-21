import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../support/spawning_env.dart';
import 'executor_harness.dart';
import 'job_tools_rig.dart';

/// `exec` с `run_in_background` (agent-tools «Фоновые команды: exec с
/// run_in_background»; design.md change `add-background-jobs`, D2, D4, D12;
/// `17-9-background-commands.md` §17.9.3; задача 1.11).
///
/// Ветка запуска: разрешение → `jobs.startRefusal()` → `BackgroundShell.spawn`
/// ограниченного env → `jobs.start`; `Err` из любой фазы — текст для модели с
/// outcome `failed`.
void main() {
  late SpawningEnv env;
  late ExecutorHarness h;

  setUp(() async {
    env = SpawningEnv();
    h = await jobsHarness(env, maxDuration: const Duration(minutes: 10));
  });

  group('запуск', () {
    test('scenario "Запуск возвращается до выхода процесса"', () async {
      final outcome = await h.run('exec', {
        'command': 'flutter run -d chrome',
        'run_in_background': true,
      });

      expect(outcome.outcome, ToolOutcome.completed);
      final job = h.jobs!.list().single;
      expect(job.id, matches(RegExp(r'^job_[0-9a-z]{8}$')));
      expect(job.state, JobState.running, reason: 'the process is alive');
      expect(
        textOf(outcome),
        startsWith(
          'Started background job ${job.id}: flutter run -d chrome. You will '
          'receive a notice when it exits. Use job_output to read its output '
          'and job_kill to stop it.',
        ),
      );
      expect(env.spawnCalls, ['flutter run -d chrome @ /proj']);
      expect(env.commands, isEmpty, reason: 'not the plain exec path');
      expect(h.events.whereType<ToolCallFinished>(), hasLength(1));
      expect(
        h.events.whereType<ToolCallFinished>().single.outcome,
        ToolOutcome.completed,
      );
    });

    test('the title of the call is "Run in background: <command>"', () async {
      await h.run('exec', {
        'command': 'npm run dev',
        'run_in_background': true,
      });

      expect(
        h.events.whereType<ToolCallStarted>().single.title,
        'Run in background: npm run dev',
      );
    });

    test('a plain exec keeps its title', () async {
      await h.run('exec', {'command': 'npm test'});

      expect(h.events.whereType<ToolCallStarted>().single.title, 'npm test');
    });

    test('run_in_background false is the plain exec', () async {
      final outcome = await h.run('exec', {
        'command': 'dart test',
        'run_in_background': false,
      });

      expect(outcome.outcome, ToolOutcome.completed);
      expect(env.commands, ['dart test']);
      expect(env.spawnCalls, isEmpty);
      expect(h.jobs!.list(), isEmpty);
    });

    test('cwd is passed to spawn after the containment check', () async {
      await h.run('exec', {
        'command': 'npm run dev',
        'cwd': 'web',
        'run_in_background': true,
      });

      expect(env.spawnCalls, ['npm run dev @ /proj/web']);
    });

    test('output trust is fixed for the life of the job (D7)', () async {
      await h.run('exec', {
        'command': 'dart run bin/server.dart',
        'run_in_background': true,
      }, id: 'c1');
      await h.run('exec', {
        'command': 'curl -N https://example.com/stream',
        'run_in_background': true,
      }, id: 'c2');

      final jobs = h.jobs!.list();
      expect(jobs[0].trust, ContentTrust.trusted);
      expect(jobs[1].trust, ContentTrust.untrusted);
    });
  });

  group('timeout фоновой команды (D12)', () {
    test('the default is jobs.max_duration, not 120 s', () async {
      await h.run('exec', {'command': 'a', 'run_in_background': true});

      await h.clock.elapse(
        const Duration(minutes: 10) - const Duration(seconds: 1),
      );
      expect(h.jobs!.list().single.state, JobState.running);
      await h.clock.elapse(const Duration(seconds: 1));
      await pumpEventQueue();

      expect(h.jobs!.list().single.state, JobState.timedOut);
    });

    test(
      'an explicit timeout above 3600 is allowed up to the maximum',
      () async {
        await h.run('exec', {
          'command': 'a',
          'timeout': 500,
          'run_in_background': true,
        });

        await h.clock.elapse(const Duration(seconds: 499));
        expect(h.jobs!.list().single.state, JobState.running);
        await h.clock.elapse(const Duration(seconds: 1));
        await pumpEventQueue();

        expect(h.jobs!.list().single.state, JobState.timedOut);
      },
    );

    test('the 3600 s limit of the plain exec does not apply (D12)', () async {
      env = SpawningEnv();
      h = await jobsHarness(env, maxDuration: const Duration(hours: 8));

      final outcome = await h.run('exec', {
        'command': 'a',
        'timeout': 7200,
        'run_in_background': true,
      });

      expect(textOf(outcome), isNot(contains('[Note: timeout')));
      await h.clock.elapse(const Duration(seconds: 7199));
      expect(h.jobs!.list().single.state, JobState.running);
      await h.clock.elapse(const Duration(seconds: 1));
      await pumpEventQueue();
      expect(h.jobs!.list().single.state, JobState.timedOut);
    });

    test('a value above the maximum is clamped with a note', () async {
      final outcome = await h.run('exec', {
        'command': 'a',
        'timeout': 99999,
        'run_in_background': true,
      });

      expect(outcome.outcome, ToolOutcome.completed);
      expect(
        textOf(outcome),
        contains('[Note: timeout must be within 1..600 seconds; using 600.]'),
      );
      await h.clock.elapse(const Duration(seconds: 600));
      await pumpEventQueue();
      expect(h.jobs!.list().single.state, JobState.timedOut);
    });

    test('a value below 1 is clamped to 1 with a note', () async {
      final outcome = await h.run('exec', {
        'command': 'a',
        'timeout': 0,
        'run_in_background': true,
      });

      expect(
        textOf(outcome),
        contains('[Note: timeout must be within 1..600 seconds; using 1.]'),
      );
    });
  });

  group('лимит одновременных задач', () {
    test(
      'scenario "Лимит одновременных задач": refused before spawn',
      () async {
        env = SpawningEnv();
        h = await jobsHarness(env, maxRunning: 2);
        await h.run('exec', {
          'command': 'a',
          'run_in_background': true,
        }, id: 'c1');
        await h.run('exec', {
          'command': 'b',
          'run_in_background': true,
        }, id: 'c2');

        final third = await h.run('exec', {
          'command': 'c',
          'run_in_background': true,
        }, id: 'c3');

        expect(third.outcome, ToolOutcome.failed);
        expect(
          textOf(third),
          'Background job limit reached: at most 2 run at once. Stop one with '
          'job_kill or wait for a notice.',
        );
        expect(env.spawnCalls, ['a @ /proj', 'b @ /proj'], reason: 'no spawn');
        expect(h.jobs!.list(), hasLength(2));
      },
    );

    test('the refusal keeps the timeout note', () async {
      env = SpawningEnv();
      h = await jobsHarness(env, maxRunning: 1);
      await h.run('exec', {
        'command': 'a',
        'run_in_background': true,
      }, id: 'c1');

      final refused = await h.run('exec', {
        'command': 'b',
        'run_in_background': true,
        'timeout': 0,
      }, id: 'c2');

      expect(refused.outcome, ToolOutcome.failed);
      expect(textOf(refused), contains('[Note: timeout must be within 1..'));
    });

    test('scenario "Гонка за последний слот": the second process is '
        'stopped and released', () async {
      env = SpawningEnv();
      h = await jobsHarness(env, maxRunning: 1);
      env.holdSpawns();

      // Оба вызова одного ответа проходят startRefusal до своих spawn.
      final first = h.run('exec', {
        'command': 'a',
        'run_in_background': true,
      }, id: 'c1');
      final second = h.run('exec', {
        'command': 'b',
        'run_in_background': true,
      }, id: 'c2');
      await env.untilSpawns(2);
      env.releaseSpawns();
      final outcomes = await Future.wait([first, second]);

      final started = outcomes.where((o) => o.outcome == ToolOutcome.completed);
      final refused = outcomes.where((o) => o.outcome == ToolOutcome.failed);
      expect(started, hasLength(1));
      expect(refused, hasLength(1));
      expect(
        textOf(refused.single),
        'Background job limit reached: at most 1 run at once. Stop one with '
        'job_kill or wait for a notice.',
      );
      expect(h.jobs!.list(), hasLength(1));
      final registered = h.jobs!.list().single;
      final winner = env.processes.firstWhere((p) => p.pid == registered.pid);
      final loser = env.processes.firstWhere((p) => p.pid != registered.pid);
      expect(winner.killCalls, 0);
      expect(loser.killCalls, 1);
      expect(loser.releaseCalls, 1);
    });
  });

  group('ошибки env отображаются в тексты §6.4', () {
    test('scenario "cwd вне рабочей папки": no process, no job', () async {
      final outcome = await h.run('exec', {
        'command': 'npm run dev',
        'cwd': '../outside',
        'run_in_background': true,
      });

      expect(outcome.outcome, ToolOutcome.failed);
      expect(textOf(outcome), 'Path is outside the workspace: ../outside');
      expect(env.spawnCalls, isEmpty);
      expect(h.jobs!.list(), isEmpty);
    });

    test('spawnFailed', () async {
      env.spawnError = const ExecError(
        ExecErrorCode.spawnFailed,
        message: 'no such shell',
      );

      final outcome = await h.run('exec', {
        'command': 'a',
        'run_in_background': true,
      });

      expect(outcome.outcome, ToolOutcome.failed);
      expect(textOf(outcome), 'Command failed to start: no such shell');
      expect(h.jobs!.list(), isEmpty);
    });

    test('shellUnavailable', () async {
      env.spawnError = const ExecError(ExecErrorCode.shellUnavailable);

      final outcome = await h.run('exec', {
        'command': 'a',
        'run_in_background': true,
      });

      expect(outcome.outcome, ToolOutcome.failed);
      expect(
        textOf(outcome),
        'Shell commands are not available in this environment.',
      );
    });
  });

  test('a closing session refuses the start with its own text', () async {
    final closing = h.jobs!.closeAll();

    final outcome = await h.run('exec', {
      'command': 'a',
      'run_in_background': true,
    });
    await closing;

    expect(outcome.outcome, ToolOutcome.failed);
    expect(
      textOf(outcome),
      'Background commands are not available: the session is closing.',
    );
    expect(env.spawnCalls, isEmpty);
  });
}
