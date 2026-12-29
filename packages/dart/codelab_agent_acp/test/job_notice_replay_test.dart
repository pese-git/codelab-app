import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// agent-acp-server «Реплей без уведомления» (change `add-background-jobs`,
/// задача 1.24/1.25; design.md D8, JOB-5).
///
/// Почему: уведомление о завершении фоновой задачи — служебное сообщение
/// `origin: job_notice` в журнале; оно адресовано модели и не является словами
/// пользователя, поэтому `session/load` не должен показывать его клиенту как
/// `user_message_chunk` (иначе в ленте появится текст `<job-notice …>`).
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  const at = '2026-10-21T08:00:00.000Z';
  const sessionId = '01JB8Q2W6R9T3M5K7N1P4X8Z0D';

  Map<String, Object?> assistant(
    String id,
    String parent,
    List<Map<String, Object?>> content,
  ) => {
    'type': 'message',
    'id': id,
    'parentId': parent,
    'timestamp': at,
    'message': {
      'role': 'assistant',
      'content': content,
      'model': {'provider': 'scripted', 'id': 'scripted-1'},
      'usage': {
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
      },
      'stopReason': 'stop',
      'timestamp': at,
    },
  };

  Map<String, Object?> user(
    String id,
    String? parent,
    String text, {
    Map<String, Object?> extra = const {},
  }) => {
    'type': 'message',
    'id': id,
    'parentId': parent,
    'timestamp': at,
    ...extra,
    'message': {
      'role': 'user',
      'content': [
        {'type': 'text', 'text': text},
      ],
      'timestamp': at,
    },
  };

  test('a delivered job notice is not replayed as user_message_chunk, the exec '
      'call is', () async {
    h = await ServerHarness.start();
    const notice = '<job-notice id="job_1" status="exited">done</job-notice>';
    final records = <Map<String, Object?>>[
      {
        'type': 'session',
        'version': 1,
        'id': sessionId,
        'cwd': '/work/demo',
        'created': at,
        'agent': {'name': 'codelab-agent', 'version': '0.1.0'},
      },
      user('r1', null, 'Start the server'),
      assistant('r2', 'r1', [
        {
          'type': 'toolCall',
          'id': 'call_1',
          'name': 'exec',
          'arguments': {'command': 'dev-server', 'run_in_background': true},
        },
      ]),
      {
        'type': 'message',
        'id': 'r3',
        'parentId': 'r2',
        'timestamp': at,
        'outcome': 'completed',
        'message': {
          'role': 'toolResult',
          'toolCallId': 'call_1',
          'toolName': 'exec',
          'content': [
            {'type': 'text', 'text': 'Started in background as job_1.'},
          ],
          'isError': false,
          'timestamp': at,
        },
      },
      assistant('r4', 'r3', [
        {'type': 'text', 'text': 'Started.'},
      ]),
      user(
        'r5',
        'r4',
        notice,
        extra: {'origin': 'job_notice', 'jobId': 'job_1'},
      ),
      assistant('r6', 'r5', [
        {'type': 'text', 'text': 'The server has exited.'},
      ]),
    ];
    await h.store.create(SessionHeader.fromJson(records.first));
    for (final record in records.skip(1)) {
      await h.store.append(
        SessionId(sessionId),
        SessionRecord.fromJson(record),
      );
    }
    await h.initialize();

    final response = await h.client.request('session/load', {
      'sessionId': sessionId,
      'cwd': '/work/demo',
      'mcpServers': <Object?>[],
    });

    expect(response.error, isNull);
    final updates = TestClient.updates(
      h.client.received.take(h.client.received.indexOf(response)),
    );
    final userChunks = [
      for (final u in updates)
        if (u['sessionUpdate'] == 'user_message_chunk') '${u['content']}',
    ];
    expect(userChunks, hasLength(1));
    expect(userChunks.single, contains('Start the server'));
    expect(userChunks.join(), isNot(contains('<job-notice')));
    expect(
      updates.where(
        (u) => u['sessionUpdate'] == 'tool_call' && u['toolCallId'] == 'call_1',
      ),
      isNotEmpty,
    );
    // Ответ модели на уведомление остаётся в ленте.
    expect(
      updates.map((u) => '${u['content']}').join(),
      contains('The server has exited.'),
    );
  });
}
