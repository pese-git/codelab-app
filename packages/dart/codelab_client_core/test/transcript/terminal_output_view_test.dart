// Красный тест (tasks 3.1 change `show-terminal-output-in-tool-call`): вывод
// терминала в `ToolCallView.terminals`. Spec acp-client-kit «Вывод терминала
// в элементе вызова», design.md D2, D7.
//
// Красный до 3.2: нет `ToolCallView.terminals`, `TerminalOutputView`,
// `TerminalStatusView` (ошибка компиляции). Снимки подставляются в
// `AcpSession.terminals` напрямую (`support/terminal_view_rig.dart`), время не
// ждётся.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_client_core/src/transcript/transcript_projector.dart';
import 'package:test/test.dart';

import '../support/terminal_view_rig.dart';

ToolCallContent _terminal(String id) =>
    ToolCallContent.terminal(terminalId: id);

ToolCallContent _text(String text) =>
    ToolCallContent.content(content: ContentBlock.text(text: text));

void main() {
  late TerminalViewRig rig;

  setUp(() async => rig = await TerminalViewRig.start());
  tearDown(() => rig.dispose());

  ToolCallView view(Iterable<TerminalOutput> snapshots) => toolItem(
    projectTranscript(rig.withTerminals(snapshots)),
    'call_1',
  ).details!;

  test('a running terminal bound to the call is available with status '
      'running', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    expect(
      view([
        snapshot('t1', text: 'building…', shownIn: {'call_1'}),
      ]).terminals,
      [
        const TerminalOutputView.available(
          terminalId: 't1',
          text: 'building…',
          truncated: false,
          status: TerminalStatusView.running(),
        ),
      ],
    );
  });

  test('an exited and released terminal keeps its text and exit code', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    expect(
      view([
        snapshot(
          't1',
          text: 'FAIL\n',
          state: const TerminalProcessState.exited(exitCode: 1),
          released: true,
          shownIn: {'call_1'},
        ),
      ]).terminals,
      [
        const TerminalOutputView.available(
          terminalId: 't1',
          text: 'FAIL\n',
          truncated: false,
          status: TerminalStatusView.exited(exitCode: 1),
        ),
      ],
    );
  });

  test('a terminal killed by a signal reports the signal, not a code', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    expect(
      view([
        snapshot(
          't1',
          text: 'ready\n',
          state: const TerminalProcessState.exited(signal: 'SIGTERM'),
          released: true,
          shownIn: {'call_1'},
        ),
      ]).terminals,
      [
        const TerminalOutputView.available(
          terminalId: 't1',
          text: 'ready\n',
          truncated: false,
          status: TerminalStatusView.exited(signal: 'SIGTERM'),
        ),
      ],
    );
  });

  test('the truncated flag of the snapshot is carried to the view', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    final terminals = view([
      snapshot('t1', text: 'tail\n', truncated: true, shownIn: {'call_1'}),
    ]).terminals;

    expect((terminals.single as TerminalOutputViewAvailable).truncated, isTrue);
  });

  test('terminals follow the order of the content blocks; a repeated '
      'terminalId gives one element', () {
    rig.toolCall('call_1', [_terminal('t2'), _terminal('t1'), _terminal('t2')]);

    expect(
      view([
        snapshot('t1', text: 'one', shownIn: {'call_1'}),
        snapshot('t2', text: 'two', shownIn: {'call_1'}),
      ]).terminals,
      [
        const TerminalOutputView.available(
          terminalId: 't2',
          text: 'two',
          truncated: false,
          status: TerminalStatusView.running(),
        ),
        const TerminalOutputView.available(
          terminalId: 't1',
          text: 'one',
          truncated: false,
          status: TerminalStatusView.running(),
        ),
      ],
    );
  });

  test('a content replaced by text removes the terminal; textOutput is '
      'the text of the last frame', () {
    rig.toolCall('call_1', [_terminal('t1')]);
    rig.toolCallUpdate(
      'call_1',
      content: [_text('final answer')],
      status: ToolCallStatus.completed,
    );

    final details = view([
      snapshot('t1', text: 'old', shownIn: {'call_1'}),
    ]);

    expect(details.terminals, isEmpty);
    expect(details.textOutput, ['final answer']);
  });

  test('a call with a terminal block keeps textOutput unchanged', () {
    rig.toolCall('call_1', [_terminal('t1'), _text('started')]);

    final details = view([
      snapshot('t1', shownIn: {'call_1'}),
    ]);

    expect(details.textOutput, ['started']);
    expect(details.terminals, hasLength(1));
  });

  test('a snapshot bound to another call is unavailable here', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    expect(
      view([
        snapshot('t1', text: 'secret', shownIn: {'call_2'}),
      ]).terminals,
      [const TerminalOutputView.unavailable(terminalId: 't1')],
    );
  });

  test('a snapshot without any binding (session/load replay) is '
      'unavailable', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    expect(view([snapshot('t1', text: 'old')]).terminals, [
      const TerminalOutputView.unavailable(terminalId: 't1'),
    ]);
  });

  test('a missing snapshot is unavailable and does not fail the '
      'projection', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    expect(view(const []).terminals, [
      const TerminalOutputView.unavailable(terminalId: 't1'),
    ]);
  });

  test('a call without a terminal block has empty terminals', () {
    rig.toolCall('call_1', [_text('plain')]);

    expect(
      view([
        snapshot('t1', shownIn: {'call_1'}),
      ]).terminals,
      isEmpty,
    );
  });

  test('the incremental projector shows the same terminals as the full '
      'rebuild', () {
    rig.toolCall('call_1', [_terminal('t1')]);
    final session = rig.withTerminals([
      snapshot('t1', text: 'hi', shownIn: {'call_1'}),
    ]);
    final projector = TranscriptProjector()..apply(session);

    expect(projector.items, projectTranscript(session));
    expect(
      toolItem(projector.items, 'call_1').details!.terminals,
      hasLength(1),
    );
  });

  // Ревью (NIT): `_unannouncedItem` вызывал `_callView` без снимков, и блок
  // терминала у вызова без `tool_call` всегда был `unavailable`.
  test('a call without tool_call shows the bound snapshot, and the '
      'incremental projector agrees with the full rebuild', () async {
    await rig.permissionRequest('call_u', [_terminal('t1')]);
    final session = rig.withTerminals([
      snapshot('t1', text: 'hi', shownIn: {'call_u'}),
    ]);
    final projector = TranscriptProjector()..apply(session);

    final terminals = toolItem(
      projectTranscript(session),
      'call_u',
    ).details!.terminals;
    expect(terminals, [
      const TerminalOutputView.available(
        terminalId: 't1',
        text: 'hi',
        truncated: false,
        status: TerminalStatusView.running(),
      ),
    ]);
    expect(projector.items, projectTranscript(session));

    // Второй шаг при том же ходе: снимок `t1` заменён (новый текст и статус
    // вывода) — инкрементальный проектор обязан пересчитать вызов без
    // `tool_call`, а не отдать прежний вид.
    final replaced = rig.withTerminals([
      snapshot('t1', text: 'hi there', truncated: true, shownIn: {'call_u'}),
    ]);
    projector.apply(replaced);

    expect(projector.items, projectTranscript(replaced));
    expect(
      toolItem(projector.items, 'call_u').details!.terminals.single,
      const TerminalOutputView.available(
        terminalId: 't1',
        text: 'hi there',
        truncated: true,
        status: TerminalStatusView.running(),
      ),
    );
  });

  test('a snapshot bound to the same toolCallId in another turn is '
      'unavailable here (replay after reconnect, D4)', () async {
    rig.toolCall('call_0', [_terminal('t3')]);
    await rig.nextTurn();
    rig.toolCall('call_0', [_terminal('t3')]);

    // Живой кадр нового хода (`turn-2`) привязал снимок нового процесса.
    final items = projectTranscript(
      rig.withTerminals([
        snapshot('t3', text: 'new', shownIn: {'call_0'}, turnId: 'turn-2'),
      ]),
    );

    final first = items.whereType<ToolCallItem>().first.details!;
    final second = items.whereType<ToolCallItem>().last.details!;
    expect(first.terminals, [
      const TerminalOutputView.unavailable(terminalId: 't3'),
    ]);
    expect(second.terminals.single, isA<TerminalOutputViewAvailable>());
  });

  test('an unchanged snapshot gives the identical cleaned text on '
      'repeated projections (D8: no re-cleaning per chunk)', () {
    rig.toolCall('call_1', [_terminal('t1')]);
    // `\r` заставляет очистку строить новую строку: без кеша
    // `identical` не выполнится.
    final s = snapshot('t1', text: 'a\rb\n', shownIn: {'call_1'});

    TerminalOutputView project() => toolItem(
      projectTranscript(rig.withTerminals([s])),
      'call_1',
    ).details!.terminals.single;

    final first = project();
    final second = project();

    expect(first, isA<TerminalOutputViewAvailable>());
    expect(
      identical(
        (first as TerminalOutputViewAvailable).text,
        (second as TerminalOutputViewAvailable).text,
      ),
      isTrue,
    );
  });
}
