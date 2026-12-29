// `ToolCallRecord.backgroundMeta` из `_meta.codelab.background` кадров вызова
// (задача 1.10 change `stream-background-job-output`; spec
// acp-protocol-client «Расширение background на стороне клиента»: «сохранять
// `_meta.codelab.background` кадров вызова в записи вызова»; design.md D14).
//
// Красный тест: поля `backgroundMeta` ещё нет (задача 1.11), файл не
// компилируется. Допущение по API: поле — `Map<String, Object?>?` как у
// `subagentMeta`: значения не проверяются, терпимый разбор (форма, kind,
// state) — у kit. Метка приходит в финальном `tool_call_update` вызова
// `exec`, а в реплее `session/load` — в самом `tool_call`; поздний кадр без
// метки её не стирает (как `outcome`, `parentToolCallId`).

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

const _session = SessionId('session-1');
const _call = ToolCallId('call_5');
const _turn = PromptTurn(
  id: PromptTurnId('turn-1'),
  sessionId: _session,
  prompt: [ContentBlock.text(text: 'go')],
);

Map<String, Object?> _meta(Object? background) => {
  'codelab': {'background': background},
};

SessionUpdate _start({Map<String, Object?>? meta}) => SessionUpdate.toolCall(
  toolCall: ToolCall(
    toolCallId: _call,
    title: 'Run npm start',
    status: ToolCallStatus.inProgress,
    meta: meta,
  ),
);

SessionUpdate _update({Map<String, Object?>? meta}) =>
    SessionUpdate.toolCallUpdate(
      toolCallUpdate: ToolCallUpdate(
        toolCallId: _call,
        status: ToolCallStatus.completed,
        meta: meta,
      ),
    );

ToolCallRecord? _apply(List<SessionUpdate> updates) {
  var session = SessionStateMachine.startTurn(
    const AcpSession(id: _session, cwd: '/workspace'),
    _turn,
  ).stateOrThrow;
  for (final update in updates) {
    session = SessionStateMachine.applyUpdate(session, update).stateOrThrow;
  }
  return session.turns.last.toolCalls[_call];
}

void main() {
  const label = {'jobId': 'job_1', 'kind': 'local'};

  test('финальный tool_call_update несёт метку: запись вызова хранит её '
      'как есть', () {
    final record = _apply([_start(), _update(meta: _meta(label))]);

    expect(record?.backgroundMeta, label);
  });

  test('tool_call реплея несёт метку со state', () {
    const replay = {'jobId': 'job_1', 'kind': 'local', 'state': 'exited'};

    final record = _apply([_start(meta: _meta(replay))]);

    expect(record?.backgroundMeta, replay);
  });

  test('вызов без метки: backgroundMeta пуст', () {
    final record = _apply([_start(), _update()]);

    expect(record, isNotNull);
    expect(record?.backgroundMeta, isNull);
  });

  test('неверная форма даёт null без отказа обработки обновления', () {
    for (final bad in <Object?>[
      'job_1',
      5,
      true,
      ['job_1'],
    ]) {
      final record = _apply([_start(), _update(meta: _meta(bad))]);

      expect(record, isNotNull, reason: '$bad');
      expect(record?.backgroundMeta, isNull, reason: '$bad');
    }
  });

  test('поздний кадр без метки не стирает известную', () {
    final record = _apply([
      _start(),
      _update(meta: _meta(label)),
      SessionUpdate.toolCallUpdate(
        toolCallUpdate: ToolCallUpdate(toolCallId: _call, title: 'Run'),
      ),
    ]);

    expect(record?.backgroundMeta, label);
  });
}
