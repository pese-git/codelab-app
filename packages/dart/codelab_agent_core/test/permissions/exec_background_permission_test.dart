import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../support/spawning_env.dart';
import '../tools/executor_harness.dart';
import '../tools/job_tools_rig.dart';
import 'fake_gate.dart';
import 'policy_harness.dart';

/// Разрешения фоновых команд (agent-permissions «Разрешения фоновых команд»;
/// design.md change `add-background-jobs`, D6; JOB-1, PERM-4; задача 1.13).
///
/// Каждый сценарий проверяет побочный эффект фона, а не только запрос к gate:
/// `spawnCalls` env содержит команду, а обычный `exec` не вызывался. Без этого
/// сценарии «общее allow always» и «критическая команда» прошли бы и на
/// прежнем коде, где шаблон не зависит от `run_in_background`.
void main() {
  late SpawningEnv env;
  late ExecutorHarness h;

  Future<PolicyHarness> policy({
    ModeId mode = ModeId.standard,
    PermissionGate? gate,
  }) async {
    env = SpawningEnv();
    h = await jobsHarness(env);
    return PolicyHarness.wrap(h, mode: mode, gate: gate);
  }

  test('scenario "Тот же вопрос, что у exec": one request, the title of the '
      'background start, the pattern without the flag', () async {
    final gate = FakeGate();
    final p = await policy(gate: gate);

    final outcome = await p.run('exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    });

    expect(outcome.outcome, ToolOutcome.completed);
    final request = gate.requests.single;
    expect(request.title, 'Run in background: npm run dev');
    expect(request.tier, ToolTier.exec);
    expect(request.kind, ToolKind.execute);
    expect(request.pattern, 'npm run dev');
    expect(request.allowAlwaysOffered, isTrue);
    expect(request.criticalLabel, isNull);
    expect(env.spawnCalls, ['npm run dev @ /proj']);
    expect(env.commands, isEmpty);
  });

  test('scenario "Общее разрешить всегда": always for the plain exec allows '
      'the background start of the same command', () async {
    final gate = FakeGate(
      (req) => req.tool == 'exec' && req.title == 'npm run dev'
          ? PermissionDecision.allowAlways
          : PermissionDecision.rejectOnce,
    );
    final p = await policy(gate: gate);

    await p.run('exec', {'command': 'npm run dev'}, id: 'c1');
    final background = await p.run('exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    }, id: 'c2');

    expect(gate.requests.map((r) => r.toolCallId), ['c1']);
    expect(background.outcome, ToolOutcome.completed);
    expect(env.commands, ['npm run dev']);
    expect(env.spawnCalls, ['npm run dev @ /proj']);
  });

  test('and the other way round: always for the background start allows '
      'the plain exec', () async {
    final gate = FakeGate(
      (req) => req.title.startsWith('Run in background')
          ? PermissionDecision.allowAlways
          : PermissionDecision.rejectOnce,
    );
    final p = await policy(gate: gate);

    await p.run('exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    }, id: 'c1');
    final plain = await p.run('exec', {'command': 'npm run dev'}, id: 'c2');

    expect(gate.requests.map((r) => r.toolCallId), ['c1']);
    expect(plain.outcome, ToolOutcome.completed);
    expect(env.spawnCalls, ['npm run dev @ /proj']);
    expect(env.commands, ['npm run dev']);
  });

  test('a decision for one background start does not apply to another '
      'call (PERM-4)', () async {
    final gate = FakeGate((_) => PermissionDecision.allowOnce);
    final p = await policy(gate: gate);

    await p.run('exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    }, id: 'c1');
    await p.run('exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    }, id: 'c2');

    expect(gate.requests.map((r) => r.toolCallId), ['c1', 'c2']);
    expect(env.spawnCalls, hasLength(2));
  });

  test('scenario "Критическая команда в фоне": bypass still asks, as for the '
      'plain exec, and a refusal starts nothing', () async {
    final gate = FakeGate((_) => PermissionDecision.rejectOnce);
    final p = await policy(mode: ModeId.bypass, gate: gate);

    final outcome = await p.run('exec', {
      'command': 'rm -rf /',
      'run_in_background': true,
    });

    final request = gate.requests.single;
    expect(request.criticalLabel, 'recursive delete of a protected path');
    expect(request.reason, 'critical command: ${request.criticalLabel}');
    expect(request.allowAlwaysOffered, isFalse);
    expect(request.title, 'Run in background: rm -rf /');
    expect(outcome.outcome, ToolOutcome.rejected);
    expect(env.spawnCalls, isEmpty);
    expect(h.jobs!.list(), isEmpty);
  });

  test(
    'bypass runs an ordinary background command without a request',
    () async {
      final gate = FakeGate();
      final p = await policy(mode: ModeId.bypass, gate: gate);

      final outcome = await p.run('exec', {
        'command': 'npm run dev',
        'run_in_background': true,
      });

      expect(outcome.outcome, ToolOutcome.completed);
      expect(gate.requests, isEmpty);
      expect(env.spawnCalls, ['npm run dev @ /proj']);
    },
  );

  test('scenario "Режим plan": the start is refused without a request, '
      'job_output and job_kill run without one', () async {
    final gate = FakeGate();
    final p = await policy(mode: ModeId.plan, gate: gate);
    // Задача, запущенная до смены режима.
    final (job, process) = await startJob(h);
    process.emit('ready\n');

    final start = await p.run('exec', {
      'command': 'npm run dev',
      'run_in_background': true,
    }, id: 'c1');
    final list = await p.run('job_output', {}, id: 'c2');
    final read = await p.run('job_output', {'id': job.id}, id: 'c3');
    final kill = await p.run('job_kill', {'id': job.id}, id: 'c4');

    expect(start.outcome, ToolOutcome.rejected);
    expect(
      textOf(start),
      deniedText('exec', 'plan mode: changes are not allowed'),
    );
    expect(list.outcome, ToolOutcome.completed);
    expect(read.outcome, ToolOutcome.completed);
    expect(kill.outcome, ToolOutcome.completed);
    expect(gate.requests, isEmpty);
    expect(env.spawnCalls, isEmpty);
    expect(process.killCalls, 1);
  });

  test('job_output and job_kill need no question in standard, '
      'accept-edits and bypass', () async {
    for (final mode in [ModeId.standard, ModeId.acceptEdits, ModeId.bypass]) {
      final gate = FakeGate();
      final p = await policy(mode: mode, gate: gate);
      final (job, process) = await startJob(h);

      final read = await p.run('job_output', {'id': job.id}, id: 'r');
      final kill = await p.run('job_kill', {'id': job.id}, id: 'k');

      expect(read.outcome, ToolOutcome.completed, reason: mode.value);
      expect(kill.outcome, ToolOutcome.completed, reason: mode.value);
      expect(gate.requests, isEmpty, reason: mode.value);
      expect(process.killCalls, 1, reason: mode.value);
    }
  });

  test('in ask mode job_output and job_kill are asked by the common table '
      '(tier read)', () async {
    final gate = FakeGate();
    final p = await policy(mode: ModeId.ask, gate: gate);
    final (job, _) = await startJob(h);

    await p.run('job_output', {'id': job.id}, id: 'r');
    await p.run('job_kill', {'id': job.id}, id: 'k');

    expect(gate.requests.map((r) => r.tool), ['job_output', 'job_kill']);
    expect(gate.requests.map((r) => r.tier), [ToolTier.read, ToolTier.read]);
  });
}
