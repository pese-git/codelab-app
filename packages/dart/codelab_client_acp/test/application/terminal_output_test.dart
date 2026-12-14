// Снимок вывода встроенного терминала `AcpSession.terminals` (change
// `show-terminal-output-in-tool-call`, задача 2.1; acp-terminal-client
// «Снимок вывода встроенного терминала», design.md D1, D4, D6).
//
// Красный тест: `TerminalOutput`, `AcpSession.terminals` и параметр
// `terminalOutputInterval` появятся в задаче 2.2.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _term1 = TerminalId('term-1');

void main() {
  late FakeTerminalProcessRunner runner;
  late TerminalHarness h;

  setUp(() async {
    runner = FakeTerminalProcessRunner();
    h = await TerminalHarness.start(runner: runner);
  });
  tearDown(() => h.dispose());

  test('terminal/create creates a running snapshot with empty text and '
      'publishes the session at once', () async {
    final before = h.published.length;

    await h.createTerminal(1);

    final snapshot = h.session.terminals[_term1]!;
    expect(snapshot.terminalId, _term1);
    expect(snapshot.text, isEmpty);
    expect(snapshot.state, const TerminalProcessState.running());
    expect(snapshot.released, isFalse);
    expect(snapshot.truncated, isFalse);
    expect(snapshot.shownIn, isEmpty);
    expect(h.published.length, greaterThan(before));
    expect(h.published.last.terminals.keys, [_term1]);
  });

  test('a live tool_call_update with a terminal block adds the toolCallId '
      'to shownIn', () async {
    await h.startTurn();
    await h.createTerminal(1);
    await h.embed('call_1', 'term-1');

    final turnId = h.session.activeTurn!.id;
    expect(h.session.terminals[_term1]!.shownIn, {
      const ToolCallId('call_1'): turnId,
    });

    // Второй вызов с тем же терминалом — привязка добавляется, а не заменяется.
    await h.embed('call_2', 'term-1', asUpdate: true);
    expect(h.session.terminals[_term1]!.shownIn, {
      const ToolCallId('call_1'): turnId,
      const ToolCallId('call_2'): turnId,
    });
  });

  test('output updates the text; exit publishes exited with code and '
      'with signal', () async {
    await h.createTerminal(1);
    await h.createTerminal(2);
    final byCode = runner.handles[0];
    final bySignal = runner.handles[1];

    byCode.appendOutput('hello\n');
    await pump();
    expect(h.session.terminals[_term1]!.text, 'hello\n');
    expect(
      h.session.terminals[_term1]!.state.runtimeType,
      TerminalProcessRunning,
    );

    byCode.exit(exitCode: 3);
    bySignal.exit(signal: 'SIGKILL');
    await pump();

    expect(
      h.session.terminals[_term1]!.state,
      const TerminalProcessState.exited(exitCode: 3),
    );
    expect(
      h.session.terminals[const TerminalId('term-2')]!.state,
      const TerminalProcessState.exited(signal: 'SIGKILL'),
    );
  });

  test(
    'terminal/release keeps the snapshot with output and released: true, '
    'terminal/output after release still answers "unknown terminal"',
    () async {
      await h.startTurn();
      await h.createTerminal(1);
      await h.embed('call_1', 'term-1');
      final handle = runner.handles.single;
      handle
        ..appendOutput('hi\n')
        ..exit(exitCode: 0);
      await pump();

      await h.terminalRequest(2, terminalOutputMethod, 'term-1');
      expect(h.responseTo(2)!.error, isNull);

      await h.terminalRequest(3, terminalReleaseMethod, 'term-1');
      expect(h.responseTo(3)!.error, isNull);

      await h.terminalRequest(4, terminalOutputMethod, 'term-1');
      expect(h.responseTo(4)!.error, isNotNull);

      final snapshot = h.session.terminals[_term1]!;
      expect(snapshot.text, 'hi\n');
      expect(snapshot.state, const TerminalProcessState.exited(exitCode: 0));
      expect(snapshot.released, isTrue);
      expect(snapshot.shownIn.keys, {const ToolCallId('call_1')});
    },
  );

  group('tail of a large output', () {
    String line(int i) => 'L${i.toString().padLeft(5, '0')}'.padRight(79, '.');

    test('200 000 characters in lines of 80 keep at most 65 536 characters '
        'starting at a line start, truncated: true', () async {
      await h.createTerminal(1);
      final handle = runner.handles.single;
      const lines = 2500; // 2500 * 80 = 200 000 символов.
      for (var i = 0; i < lines; i++) {
        handle.appendOutput('${line(i)}\n');
      }
      await pump();

      final snapshot = h.session.terminals[_term1]!;
      expect(snapshot.text.length, lessThanOrEqualTo(65536));
      expect(snapshot.text.length, greaterThan(0));
      expect(snapshot.truncated, isTrue);
      expect(snapshot.text, endsWith('${line(lines - 1)}\n'));
      // Каждая строка целая, в том числе первая: неполная отброшена (D6).
      final kept = snapshot.text.split('\n')..removeLast();
      expect(kept.every((l) => l.length == 79 && l.startsWith('L')), isTrue);
    });

    test('truncated of the adapter (outputByteLimit) is carried into the '
        'snapshot', () async {
      await h.createTerminal(1, outputByteLimit: 10);
      runner.handles.single.appendOutput('0123456789abcdef');
      await pump();

      expect(runner.handles.single.truncated, isTrue);
      expect(h.session.terminals[_term1]!.truncated, isTrue);
    });
  });

  test(
    'a snapshot change does not change turns or the session status',
    () async {
      await h.startTurn();
      await h.createTerminal(1);
      await h.embed('call_1', 'term-1');
      final turnsBefore = h.session.turns;
      final statusBefore = h.session.status;

      runner.handles.single.appendOutput('more\n');
      runner.handles.single.exit(exitCode: 0);
      await pump();

      expect(h.session.terminals[_term1]!.text, 'more\n');
      expect(h.session.status, statusBefore);
      expect(h.session.turns, hasLength(turnsBefore.length));
      expect(identical(h.session.turns.last, turnsBefore.last), isTrue);
    },
  );
}
