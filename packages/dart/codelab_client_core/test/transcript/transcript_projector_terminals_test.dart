// Красный тест свойства (tasks 3.3 change `show-terminal-output-in-tool-call`):
// инкрементальная проекция равна проекции с нуля, когда между снимками
// сессии меняются только снимки терминалов. Spec acp-client-kit «Свойство на
// изменениях терминала», «Инкрементальная проекция транскрипта», design.md D2.
//
// Вынесено из `transcript_projector_test.dart` в отдельный файл, чтобы красный
// тест коммитился отдельно, не трогая существующий файл.
//
// Красный до 3.4: нет `ToolCallView.terminals`/`TerminalOutputView` (ошибка
// компиляции); после 3.2, но до 3.4 проектор не перепроецирует ход, чьи
// объекты не изменились, и не увидит нового текста терминала.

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
  late TranscriptProjector projector;

  setUp(() async {
    rig = await TerminalViewRig.start();
    projector = TranscriptProjector();
  });
  tearDown(() => rig.dispose());

  /// Применяет снимок с [terminals] и сверяет проектор с эталоном.
  void applyAndCompare(Iterable<TerminalOutput> terminals, String step) {
    final session = rig.withTerminals(terminals);
    projector.apply(session);
    expect(projector.items, projectTranscript(session), reason: step);
  }

  test('a sequence where only the terminal output changes keeps the '
      'incremental projection equal to the full rebuild', () {
    rig.toolCall('call_1', [_terminal('t1')]);
    const running = TerminalProcessState.running();
    final steps = <(String, List<TerminalOutput>)>[
      ('no snapshot yet', []),
      (
        'bound, empty',
        [
          snapshot('t1', shownIn: {'call_1'}),
        ],
      ),
      (
        'first text',
        [
          snapshot('t1', text: 'a\n', shownIn: {'call_1'}),
        ],
      ),
      (
        'more text',
        [
          snapshot('t1', text: 'a\nb\n', shownIn: {'call_1'}),
        ],
      ),
      (
        'truncated',
        [
          snapshot(
            't1',
            text: 'b\n',
            truncated: true,
            shownIn: {'call_1'},
            state: running,
          ),
        ],
      ),
      (
        'exited',
        [
          snapshot(
            't1',
            text: 'b\n',
            truncated: true,
            state: const TerminalProcessState.exited(exitCode: 2),
            shownIn: {'call_1'},
          ),
        ],
      ),
      (
        'released',
        [
          snapshot(
            't1',
            text: 'b\n',
            truncated: true,
            state: const TerminalProcessState.exited(exitCode: 2),
            released: true,
            shownIn: {'call_1'},
          ),
        ],
      ),
      ('snapshot evicted', []),
    ];

    for (final (step, terminals) in steps) {
      applyAndCompare(terminals, step);
    }
  });

  test('a changed snapshot is visible in the projected row at every step', () {
    rig.toolCall('call_1', [_terminal('t1')]);

    for (final text in ['a', 'ab', 'abc']) {
      projector.apply(
        rig.withTerminals([
          snapshot('t1', text: text, shownIn: {'call_1'}),
        ]),
      );
      expect(toolItem(projector.items, 'call_1').details!.terminals, [
        TerminalOutputView.available(
          terminalId: 't1',
          text: text,
          truncated: false,
          status: const TerminalStatusView.running(),
        ),
      ]);
    }
  });

  test('the property holds across turns and several terminals, including '
      'a content replaced by text', () async {
    rig.toolCall('call_1', [_terminal('t1')]);
    await rig.nextTurn();
    rig.toolCall('call_2', [_terminal('t2'), _terminal('t3')]);

    applyAndCompare([
      snapshot('t1', text: 'one', shownIn: {'call_1'}),
      snapshot('t2', text: 'two', shownIn: {'call_2'}, turnId: 'turn-2'),
    ], 'two turns');
    applyAndCompare([
      snapshot('t1', text: 'one', shownIn: {'call_1'}),
      snapshot('t2', text: 'two!', shownIn: {'call_2'}, turnId: 'turn-2'),
      snapshot('t3', text: 'three', shownIn: {'call_2'}, turnId: 'turn-2'),
    ], 'only the second turn terminals changed');

    rig.toolCallUpdate('call_2', content: [_text('done')]);
    applyAndCompare([
      snapshot('t1', text: 'one', shownIn: {'call_1'}),
      snapshot('t2', text: 'two!!', shownIn: {'call_2'}, turnId: 'turn-2'),
    ], 'terminal block removed by a content replacement');
  });

  test('a turn without terminals keeps its item objects while another '
      'turn terminal changes', () async {
    rig.toolCall('call_1', [_text('plain')]);
    await rig.nextTurn();
    rig.toolCall('call_2', [_terminal('t2')]);

    projector.apply(
      rig.withTerminals([
        snapshot('t2', text: 'a', shownIn: {'call_2'}, turnId: 'turn-2'),
      ]),
    );
    final plain = toolItem(projector.items, 'call_1');
    final before = toolItem(projector.items, 'call_2');

    final changed = projector.apply(
      rig.withTerminals([
        snapshot('t2', text: 'ab', shownIn: {'call_2'}, turnId: 'turn-2'),
      ]),
    );

    expect(changed, isTrue);
    expect(toolItem(projector.items, 'call_1'), same(plain));
    expect(toolItem(projector.items, 'call_2'), isNot(same(before)));
    expect(toolItem(projector.items, 'call_2').details!.terminals, [
      const TerminalOutputView.available(
        terminalId: 't2',
        text: 'ab',
        truncated: false,
        status: TerminalStatusView.running(),
      ),
    ]);
  });

  test('a terminal of an unrelated call does not re-project this call '
      'and an identical snapshot is a no-op', () {
    rig.toolCall('call_1', [_text('plain')]);
    final session = rig.withTerminals([
      snapshot('t9', text: 'x', shownIn: {'call_9'}),
    ]);
    projector.apply(session);
    final items = projector.items;

    final changed = projector.apply(
      rig.withTerminals([
        snapshot('t9', text: 'xy', shownIn: {'call_9'}),
      ]),
    );

    expect(changed, isFalse);
    expect(projector.items, same(items));
  });
}
