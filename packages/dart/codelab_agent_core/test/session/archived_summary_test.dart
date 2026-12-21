import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'journal_lines.dart';

/// Признак архива сессии: запись `custom codelab.archived`, latest-wins,
/// проекция `summarize` (agent-sessions «Признак архива сессии»; design.md
/// change `add-session-management-actions`, D4).
void main() {
  const id = SessionId('01JB8Q2W6R9T3M5K7N1P4X8Z0C');

  SessionSummary summaryOf(List<String> lines) => summarize(
    parseSessionLines(journal([header(), ...lines]), id: id).snapshot,
  );

  test('without the record the session is not archived', () {
    expect(summaryOf([user('a', null)]).archived, isFalse);
  });

  test('the last record wins: true then false gives false', () {
    final lines = [
      user('a', null),
      customRecord('b', 'a', archivedCustomType, {'archived': true}),
    ];
    expect(summaryOf(lines).archived, isTrue);

    expect(
      summaryOf([
        ...lines,
        customRecord('c', 'b', archivedCustomType, {'archived': false}),
      ]).archived,
      isFalse,
    );
  });

  test('a record with a broken payload is ignored, the earlier one stays', () {
    expect(
      summaryOf([
        user('a', null),
        customRecord('b', 'a', archivedCustomType, {'archived': true}),
        customRecord('c', 'b', archivedCustomType, {'archived': 'yes'}),
        customRecord('d', 'c', archivedCustomType),
      ]).archived,
      isTrue,
    );
  });

  test('other custom records do not change the flag; the record does not '
      'change the title', () {
    final summary = summaryOf([
      user('a', null, text: 'Fix the parser'),
      customRecord('b', 'a', 'codelab.cwd_changed', {'archived': true}),
      customRecord('c', 'b', archivedCustomType, {'archived': true}),
    ]);
    expect(summary.archived, isTrue);
    expect(summary.title, 'Fix the parser');
    expect(summary.messageCount, 1);
  });

  test('a user title (source user) is the summary title', () {
    final summary = summaryOf([
      user('a', null, text: 'first words'),
      sessionInfo('b', 'a', 'Release prep', source: 'user'),
    ]);
    expect(summary.title, 'Release prep');
  });
}
