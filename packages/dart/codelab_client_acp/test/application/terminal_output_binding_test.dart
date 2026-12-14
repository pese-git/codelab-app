// Привязка снимка терминала к вызову и поздние события (change
// `show-terminal-output-in-tool-call`, задача 2.3; acp-terminal-client
// «Привязка снимка терминала к вызову», «Снимок вывода…» — «Release процесса,
// игнорирующего SIGTERM»; design.md D4, D5).
//
// Красный тест: `AcpSession.terminals` и `terminalOutputInterval` появятся в
// задаче 2.2, проверки владельца и поколения — в 2.4. Порядок событий задан
// вручную (`ManualTerminalHandle`), без ожидания времени.

import 'dart:convert';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _term1 = TerminalId('term-1');

void main() {
  late TerminalHarness h;

  tearDown(() => h.dispose());

  test('a terminal block in the session/load replay is not bound; a terminal '
      'created later with the same id is bound only to the new call', () async {
    final runner = FakeTerminalProcessRunner();
    h = await TerminalHarness.start(runner: runner);

    // Реплей истории несёт блок с id `term-3` от прежнего соединения.
    await h.loadSession([
      const SessionUpdate.toolCall(
        toolCall: ToolCall(
          toolCallId: ToolCallId('call_old'),
          title: 'exec',
          status: ToolCallStatus.completed,
          content: [ToolCallContent.terminal(terminalId: 'term-3')],
        ),
      ),
    ]);
    await h.startTurn();
    await h.createTerminal(3);
    await h.embed('call_9', 'term-3');

    expect(h.session.terminals[const TerminalId('term-3')]!.shownIn, {
      const ToolCallId('call_9'): h.session.activeTurn!.id,
    });
  });

  test('a repeated toolCallId and terminalId after reconnect and replay is '
      'bound to the live turn, not to the replayed one (D4)', () async {
    final runner = FakeTerminalProcessRunner();
    h = await TerminalHarness.start(runner: runner);
    await h.loadSession([
      const SessionUpdate.toolCall(
        toolCall: ToolCall(
          toolCallId: ToolCallId('call_0'),
          title: 'exec',
          status: ToolCallStatus.completed,
          content: [ToolCallContent.terminal(terminalId: 'term-3')],
        ),
      ),
    ]);
    // Реплей идёт в ход, созданный загрузкой: его id нужен для сверки.
    final replayTurnIds = {for (final t in h.session.turns) t.id};
    await h.startTurn();
    await h.createTerminal(3);
    // Живой кадр нового хода: тот же `call_0` и тот же `term-3`.
    await h.embed('call_0', 'term-3');

    final bound = h.session.terminals[const TerminalId('term-3')]!.shownIn;
    final liveTurn = h.session.activeTurn!.id;
    expect(bound, {const ToolCallId('call_0'): liveTurn});
    expect(replayTurnIds, isNot(contains(liveTurn)));
  });

  test('a terminal block in a frame of session B does not bind the process '
      'of session A', () async {
    h = await TerminalHarness.start();
    await h.startTurn();
    await h.createTerminal(1);

    // Кадр другой сессии с блоком `terminal` id процесса сессии `session-1`.
    h.fake.emitInbound(
      JsonRpcMessage.notification(
        method: sessionUpdateMethod,
        params: SessionNotification(
          sessionId: const SessionId('session-B'),
          update: const SessionUpdate.toolCall(
            toolCall: ToolCall(
              toolCallId: ToolCallId('call_b'),
              title: 'exec',
              content: [ToolCallContent.terminal(terminalId: 'term-1')],
            ),
          ),
        ).toJson(),
      ),
    );
    await pump();

    expect(h.session.terminals[_term1]!.shownIn, isEmpty);
  });

  test('a block with an unknown terminalId creates no snapshot and logs '
      'terminal.output.unbound without the terminalId', () async {
    h = await TerminalHarness.start();
    await h.startTurn();

    await h.embed('call_1', 'term-99');

    expect(h.session.terminals, isEmpty);
    final entries = h.logs('terminal.output.unbound').toList();
    expect(entries, hasLength(1));
    expect(entries.single.level, 'debug');
    expect(entries.single.context['session_id'], 'session-1');
    expect(entries.single.context['tool_call_id'], 'call_1');
    expect(jsonEncode(entries.single.context), isNot(contains('term-99')));
  });

  test('a late exit of the previous connection process does not change the '
      'snapshot of a new terminal with the same id', () async {
    final oldProcess = ManualTerminalHandle();
    final newProcess = FakeTerminalProcessHandle();
    h = await TerminalHarness.start(
      runner: QueueTerminalRunner([oldProcess, newProcess]),
    );
    await h.createTerminal(1);
    oldProcess.append('old\n');
    await pump();

    // Reconnect: `kill()` старого процесса вернулся, а выхода ещё нет.
    final replacement = FakeAcpTransport();
    addTearDown(replacement.close);
    await h.app.reconnect(
      ReconnectCommand(transportFactory: () => replacement),
    );
    // Агент нового соединения нумерует запросы заново: снова `term-1`.
    replacement.emitInbound(
      JsonRpcMessage.request(
        id: const JsonRpcId.integer(1),
        method: terminalCreateMethod,
        params: const CreateTerminalRequest(
          sessionId: harnessSession,
          command: 'cmd',
        ).toJson(),
      ),
    );
    await pump();
    newProcess.appendOutput('new\n');
    await pump();
    final before = h.session.terminals[_term1]!;
    expect(before.text, 'new\n');

    // Поздние события старого процесса.
    oldProcess
      ..append('late\n')
      ..exit(exitCode: 0);
    await pump();

    final after = h.session.terminals[_term1]!;
    expect(after.text, 'new\n');
    expect(after.state, const TerminalProcessState.running());
    expect(identical(after, before), isTrue);
  });

  test('release of a process that has not exited by the answer: the snapshot '
      'gets signal SIGKILL after the exit', () async {
    final process = ManualTerminalHandle();
    h = await TerminalHarness.start(runner: QueueTerminalRunner([process]));
    await h.createTerminal(1);
    process.append('bye\n');

    // `kill()` вернулся (послан SIGKILL), а `state` ещё `running`.
    await h.terminalRequest(2, terminalReleaseMethod, 'term-1');
    expect(h.responseTo(2)!.error, isNull);
    expect(process.state, const TerminalProcessState.running());
    final released = h.session.terminals[_term1]!;
    expect(released.released, isTrue);
    expect(released.state, const TerminalProcessState.running());

    process.exit(signal: 'SIGKILL');
    await pump();

    final snapshot = h.session.terminals[_term1]!;
    expect(
      snapshot.state,
      const TerminalProcessState.exited(signal: 'SIGKILL'),
    );
    expect(snapshot.released, isTrue);
    expect(snapshot.text, 'bye\n');
  });
}
