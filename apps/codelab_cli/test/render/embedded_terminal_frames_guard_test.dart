// Страж REPL и TUI: терминал встроенного агента не добавляет вывода и строк
// (change `show-embedded-exec-output`, задача 3.5; spec codelab-cli «Вывод
// терминала вызова в CLI», design.md D8, D11 change
// `show-terminal-output-in-tool-call`).
//
// Почему отдельный файл: после включения `execThroughClient` команды
// встроенного агента идут через `terminal/*`, и в `ToolCallView.terminals`
// попадают терминалы со всеми состояниями жизненного цикла (работает, вышел
// с кодом, остановлен сигналом, снимок недоступен, вывод обрезан). CLI по-
// прежнему печатает вызов одной строкой и вывода не показывает.
//
// Тест — страж (зелёный сразу): печать терминалов в CLI не вводится, тест
// фиксирует, что её нет и после этого change.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_cli/codelab_cli.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:test/test.dart';

const _marker = 'SECRET-OUTPUT-MARKER';

SessionView _view(ToolCallItem call, int revision) => SessionView(
  revision: revision,
  status: SessionStatusView.running,
  transcript: [call],
);

ToolCallItem _exec(List<TerminalOutputView> terminals) => ToolCallItem(
  id: 'exec-1',
  toolCallId: const ToolCallId('exec-1'),
  title: 'Run',
  details: ToolCallView(
    kind: ToolKind.execute,
    status: ToolCallStatusView.running,
    command: 'npm test',
    terminals: terminals,
  ),
);

/// Жизненный цикл терминала встроенного агента: от запуска до остановки.
final _lifecycle = <List<TerminalOutputView>>[
  const [],
  [
    TerminalOutputView.available(
      terminalId: 't1',
      text: '$_marker\n',
      truncated: false,
      status: const TerminalStatusView.running(),
    ),
  ],
  [
    TerminalOutputView.available(
      terminalId: 't1',
      text: '…$_marker\n',
      truncated: true,
      status: const TerminalStatusView.running(),
    ),
  ],
  [
    TerminalOutputView.available(
      terminalId: 't1',
      text: '$_marker\n',
      truncated: false,
      status: const TerminalStatusView.exited(exitCode: 0),
    ),
  ],
  [
    TerminalOutputView.available(
      terminalId: 't1',
      text: '$_marker\n',
      truncated: false,
      status: const TerminalStatusView.exited(signal: 'SIGTERM'),
    ),
  ],
  const [TerminalOutputView.unavailable(terminalId: 't1')],
];

void main() {
  test('REPL: every state of the embedded agent terminal prints nothing '
      'beyond the call line', () {
    final out = StringBuffer();
    final err = StringBuffer();
    final r = TerminalRenderer(
      surface: OutputSurface.ansi,
      out: out,
      err: err,
      thoughts: ThoughtsMode.dim,
      clock: () => DateTime(2026, 12, 15),
    );
    r.render(_view(_exec(const []), 1));
    final callOnly = out.toString();

    var revision = 1;
    for (final terminals in _lifecycle) {
      r.render(_view(_exec(terminals), ++revision));
    }

    expect(out.toString(), callOnly);
    expect(out.toString(), isNot(contains(_marker)));
    expect(err.toString(), isEmpty);
  });

  test('TUI: the transcript lines do not depend on the embedded agent '
      'terminal and do not contain its output', () {
    final layout = TranscriptLayout();
    List<String> lines(List<TerminalOutputView> terminals, int revision) =>
        layout
            .lines(
              _view(_exec(terminals), revision),
              notes: const [],
              width: 60,
              thoughts: ThoughtsMode.dim,
            )
            .map((l) => l.replaceAll(RegExp('\x1b\\[[0-9;]*m'), ''))
            .toList();
    final callOnly = lines(const [], 1);

    var revision = 1;
    for (final terminals in _lifecycle) {
      final frame = lines(terminals, ++revision);

      expect(frame, callOnly);
      expect(frame.join('\n'), isNot(contains(_marker)));
    }
  });
}
