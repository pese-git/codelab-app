import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'job_lines.dart';
import 'journal_lines.dart';

/// Поле `pidConfirmed` записи `job` (agent-sessions «Записи job фоновых
/// команд»; design.md change `add-background-jobs`, D13.4, решение Q17).
///
/// Почему отдельный файл: тесты читают типизированное поле `JobRecord`, а
/// `job_journal_test.dart` работает на уровне JSON. Неизвестные поля и так
/// уходят в `extra` и пишутся обратно, поэтому круговой тест на JSON прошёл
/// бы и без поля; здесь проверяется именно типизированный доступ.
///
/// Что проверяется: `pidConfirmed: true` читается у `interrupted` с `left` и
/// пишется обратно; без поля в журнале значение `null`, и ключ в запись не
/// попадает (пишется только `true`).
void main() {
  const sessionId = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');

  JobRecord parse(String line) {
    final text = journal([header(cwd: '/proj'), user('u1', null), line]);
    final records = parseSessionLines(text, id: sessionId).snapshot.records;
    return records.whereType<JobRecord>().single;
  }

  String interrupted({bool? pidConfirmed, String recovery = 'left'}) => jobLine(
    'j1',
    'u1',
    jobId: 'job_k3f9a1c2',
    status: 'interrupted',
    recovery: recovery,
    pidConfirmed: pidConfirmed,
    endedAt: '2026-10-21T08:05:00.000Z',
  );

  test('interrupted/left с pidConfirmed: true: поле читается и пишется '
      'обратно', () {
    final record = parse(interrupted(pidConfirmed: true));

    expect(record.pidConfirmed, isTrue);
    expect(record.toJson()['pidConfirmed'], isTrue);
  });

  test('запись без поля: pidConfirmed == null, ключа в записи нет', () {
    final record = parse(interrupted());

    expect(record.pidConfirmed, isNull);
    expect(record.toJson().containsKey('pidConfirmed'), isFalse);
  });

  test('прочие исходы и running: поле не пишется', () {
    for (final recovery in ['killed', 'gone', 'unknown']) {
      final record = parse(interrupted(recovery: recovery));
      expect(record.pidConfirmed, isNull, reason: recovery);
      expect(record.toJson().containsKey('pidConfirmed'), isFalse);
    }
    final running = parse(
      jobLine('j1', 'u1', jobId: 'job_k3f9a1c2', status: 'running'),
    );
    expect(running.pidConfirmed, isNull);
  });
}
