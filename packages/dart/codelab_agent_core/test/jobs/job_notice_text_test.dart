import 'package:codelab_agent_core/codelab_agent_core.dart';
// Внутренний тип: в барель не экспортируется (D15.2), тест видит его по пути.
import 'package:codelab_agent_core/src/jobs/job_notice_text.dart';
import 'package:test/test.dart';

/// Текст уведомления о завершении задачи, фразы по состояниям (design.md
/// change `add-background-jobs`, D8, D15.4; `17-9` §17.9.6).
void main() {
  test('уведомление lost: фраза строго по §17.9.6', () {
    final now = DateTime.utc(2026, 12, 11, 10);
    final job = JobSnapshot(
      id: 'job_00000001',
      toolCallId: 'call-1',
      command: 'flutter run',
      cwd: '/proj',
      pid: null,
      trust: ContentTrust.untrusted,
      state: JobState.lost,
      startedAt: now,
      endedAt: now.add(const Duration(minutes: 2)),
      outputBytes: 0,
      kind: BackgroundEnvKind.terminal,
    );

    final text = formatJobNotice(
      JobNotice(id: job.id, job: job, tail: '', settledAt: job.endedAt!),
    );

    expect(text, contains('status="lost"'));
    expect(
      text,
      contains(
        'The background command was lost: the client terminal that ran it is '
        'no longer available.',
      ),
    );
  });
}
