import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/tools/builtin/exec.dart';
import 'package:codelab_agent_core/src/tools/builtin/job_kill.dart';
import 'package:codelab_agent_core/src/tools/builtin/job_output.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart' show pumpEventQueue;

import '../support/fake_background_shell.dart';
import '../support/spawning_env.dart';
import 'executor_harness.dart';

/// Стенд инструментов фона: `exec` с фоновым режимом, `job_output`, `job_kill`
/// и `JobManager` на часах стенда (change `add-background-jobs`, задачи 1.11,
/// 1.13).
///
/// Фиксирует API инструментов, которого пока нет в `lib/`:
/// * `ExecTool(backgroundEnabled: true, backgroundMaxDuration: …)` —
///   `backgroundMaxDuration` (`jobs.max_duration`) нужен схеме (описание
///   `timeout`) и ветке запуска (`timeout` по умолчанию и верхняя граница);
/// * `JobOutputTool()` в `tools/builtin/job_output.dart`;
/// * `JobKillTool()` в `tools/builtin/job_kill.dart`.
Future<ExecutorHarness> jobsHarness(
  SpawningEnv env, {
  int maxRunning = 4,
  int bufferBytes = 1 << 20,
  Duration maxDuration = const Duration(minutes: 10),
  List<AgentTool> extra = const [],
}) => ExecutorHarness.create(
  [
    ExecTool(backgroundEnabled: true, backgroundMaxDuration: maxDuration),
    JobOutputTool(),
    JobKillTool(),
    ...extra,
  ],
  base: env,
  jobs: (clock, logger) => JobManager(
    clock: clock,
    ids: SequentialIdGenerator(),
    logger: logger,
    maxRunning: maxRunning,
    bufferBytes: bufferBytes,
  ),
);

/// Запускает задачу напрямую через менеджер, минуя `exec`: тесты `job_*` не
/// зависят от ветки запуска `exec`.
Future<(JobSnapshot, FakeBackgroundProcess)> startJob(
  ExecutorHarness h, {
  String command = 'flutter run',
  ContentTrust trust = ContentTrust.trusted,
  Duration maxDuration = const Duration(hours: 1),
  int pid = 4242,
}) async {
  final process = FakeBackgroundProcess(pid: pid);
  final result = await h.jobs!.start(
    JobSpec(
      toolCallId: 'launch',
      command: command,
      cwd: '/proj',
      maxDuration: maxDuration,
      trust: trust,
    ),
    process,
  );
  return switch (result) {
    Ok(:final value) => (value, process),
    Err(:final error) => throw StateError('start refused: $error'),
  };
}

/// `next_offset` из заголовка результата `job_output`.
int nextOffsetOf(String text) =>
    int.parse(RegExp(r'next_offset=(\d+)').firstMatch(text)!.group(1)!);

/// Завершает задачу выходом процесса и подтверждает её уведомление, чтобы её
/// можно было забыть (change `bound-background-job-memory`, D3).
Future<JobSnapshot> finishAcked(ExecutorHarness h, {String output = ''}) async {
  final (job, process) = await startJob(h);
  if (output.isNotEmpty) process.emit(output);
  await pumpEventQueue();
  await process.exit(exitCode: 0);
  await pumpEventQueue();
  await h.clock.elapse(const Duration(seconds: 1));
  h.jobs!.acknowledgeNotice(job.id);
  return job;
}
