import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import '../support/fake_background_shell.dart';

/// `SessionBackgroundJobs.contains` и срезы по ступеням удержания (design.md
/// change `bound-background-job-memory`, D4, D5; agent-runtime «Доступ хоста к
/// фоновым задачам сессии»): хост спрашивает `contains`, прежде чем брать
/// `slice`, потому что `slice` забытой задачи — `StateError`.
void main() {
  late FakeClock clock;
  late JobManager manager;
  late SessionBackgroundJobs host;

  setUp(() {
    clock = FakeClock();
    manager = JobManager(
      clock: clock,
      ids: SequentialIdGenerator(),
      logger: RecordingLogger(clock: clock),
      maxRunning: 1,
      bufferBytes: 65536,
    );
    host = SessionBackgroundJobs(manager);
  });

  Future<JobSnapshot> start(FakeBackgroundProcess process) async {
    final result = await manager.start(
      JobSpec(
        toolCallId: 'call',
        command: 'cmd',
        cwd: '/proj',
        maxDuration: const Duration(minutes: 10),
      ),
      process,
    );
    return (result as Ok<JobSnapshot, String>).value;
  }

  Future<JobSnapshot> finished(String output) async {
    final process = FakeBackgroundProcess();
    final job = await start(process);
    if (output.isNotEmpty) process.emit(output);
    await pumpEventQueue();
    await process.exit(exitCode: 0);
    await pumpEventQueue();
    await clock.elapse(const Duration(seconds: 1));
    manager.acknowledgeNotice(job.id);
    return job;
  }

  test('contains checks running and retained jobs without snapshots', () async {
    final process = FakeBackgroundProcess();
    final job = await start(process);

    void checkRetained(JobState state) {
      final before = process.pidReads;
      expect(manager.contains(job.id), isTrue);
      expect(host.contains(job.id), isTrue);
      expect(process.pidReads, before);

      // Контроль счётчика по D1 — lookup должен собрать снимок.
      expect(host.lookup(job.id)?.state, state);
      expect(process.pidReads, greaterThan(before));
    }

    expect(manager.contains('job_unknown'), isFalse);
    expect(host.contains('job_unknown'), isFalse);
    checkRetained(JobState.running);
    await process.exit();
    await pumpEventQueue();
    checkRetained(JobState.exited);

    await manager.closeAll();
    expect(manager.contains(job.id), isFalse);
    expect(host.contains(job.id), isFalse);
  });

  test('lookup returns the snapshot of a job the manager holds', () async {
    final job = await finished('out\n');

    final snapshot = host.lookup(job.id);

    expect(snapshot?.id, job.id);
    expect(snapshot?.state, JobState.exited);
    expect(snapshot?.outputBytes, 4);
    expect(host.lookup('job_unknown'), isNull);
  });

  test('a forgotten job: lookup is null, list has no row, slice throws '
      '(«Забытая задача для хоста»)', () async {
    final first = await finished('out\n');
    for (var i = 0; i < 32; i++) {
      await finished('out\n');
    }

    expect(manager.contains(first.id), isFalse);
    expect(host.contains(first.id), isFalse);
    expect(host.lookup(first.id), isNull);
    expect(host.list(), hasLength(32));
    expect(host.list().map((j) => j.id), isNot(contains(first.id)));
    expect(
      () => host.slice(first.id, from: 0, maxBytes: 100),
      throwsA(isA<StateError>()),
    );
  });

  test('a slice of a compacted ring starts at its beginning, no note '
      '(«Срез сжатого кольца»)', () async {
    final line = '${'o' * 99}\n';
    final first = await finished(line * 600);
    await finished('');

    final slice = host.slice(first.id, from: 0, maxBytes: 1 << 20);

    expect(slice.total, 60000);
    expect(slice.from, greaterThanOrEqualTo(60000 - 16384));
    expect(slice.to, 60000);
    expect(slice.gaps, isEmpty);
    expect(utf8.encode(slice.text).length, 60000 - slice.from);
    expect(host.lookup(first.id)?.outputBytes, 60000);
  });
}
