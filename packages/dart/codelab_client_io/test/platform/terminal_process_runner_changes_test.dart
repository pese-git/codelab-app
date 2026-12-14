// Сигнал изменений terminal-процесса `TerminalProcessHandle.changes` на
// настоящем процессе (change `show-terminal-output-in-tool-call`, D3;
// acp-terminal-client «Сигнал изменений terminal-процесса»).
//
// Красный тест задачи 1.1: до реализации 1.2 члена `changes` в порту нет.
// Синхронизация — через закрытие потока и `waitForExit`, без `Future.delayed`.
@TestOn('!windows')
library;

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

Future<TerminalProcessHandle> _start(String script) =>
    const IoTerminalProcessRunner().start(
      command: 'sh',
      args: ['-c', script],
      env: const {},
      cwd: '.',
    );

void main() {
  test('stdout, stderr and exit produce signals; state is exited(0) after '
      'the last one and the stream is closed', () async {
    final handle = await _start('echo out; echo err >&2');
    // Подписка сразу после start: процесс ещё не успел отдать события.
    var signals = 0;
    TerminalProcessState? stateAtSignal;
    final done = handle.changes.map((_) {
      signals++;
      stateAtSignal = handle.state;
    }).drain<void>();

    // Поток обязан закрыться сам после выхода и дочитывания вывода.
    await done.timeout(const Duration(seconds: 10));

    expect(signals, greaterThanOrEqualTo(3));
    expect(handle.output, contains('out'));
    expect(handle.output, contains('err'));
    final state = handle.state;
    expect(state, isA<TerminalProcessExited>());
    expect((state as TerminalProcessExited).exitCode, 0);
    // На последнем сигнале (выход) статус уже `exited`.
    expect(stateAtSignal, isA<TerminalProcessExited>());
  });

  test(
    'subscribing after exit completes immediately without signals',
    () async {
      final handle = await _start('echo hi');
      await handle.waitForExit().timeout(const Duration(seconds: 10));

      var signals = 0;
      await handle.changes
          .listen((_) => signals++)
          .asFuture<void>()
          .timeout(const Duration(seconds: 5));

      expect(signals, 0);
    },
  );
}
