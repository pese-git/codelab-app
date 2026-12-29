import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/tools/builtin/exec.dart';
import 'package:test/test.dart';

import 'executor_harness.dart';
import 'fake_shell.dart';

/// Честный текст таймаута `exec` без фонового режима (agent-tools,
/// «Таймаут exec без фонового режима»; design.md change
/// `add-background-jobs`, D10; `agent-core-architecture` §6.4).
///
/// Почему: прежний текст не говорил, что команда не завершилась, и модель
/// могла отчитаться об успехе или о «работающем» процессе. Сценарий с
/// фоновым режимом — в `exec_timeout_background_text_test.dart`: он требует
/// флага конструктора, которого пока нет, и ломал бы компиляцию этого файла.
void main() {
  test('unknown exit keeps output and never claims a failed spawn', () async {
    final shell = FakeShellEnv(
      MemoryExecutionEnv(cwd: '/proj'),
      (command, options) async => const Err(
        ExecError(
          ExecErrorCode.unknown,
          outputTail: 'START',
          message: 'terminal/wait_for_exit failed: client connection lost',
        ),
      ),
    );
    final h = await ExecutorHarness.create([ExecTool()], base: shell);
    final outcome = await h.run('exec', {'command': 'echo START'});
    expect(outcome.outcome, ToolOutcome.failed);
    expect(textOf(outcome), contains('START'));
    expect(textOf(outcome), contains('client connection lost'));
    expect(textOf(outcome), isNot(contains('failed to start')));
  });

  test('scenario "Таймаут exec без фонового режима": honest last line, '
      'no run_in_background hint', () async {
    final shell = FakeShellEnv(
      MemoryExecutionEnv(cwd: '/proj'),
      (command, options) async => const Err(
        ExecError(
          ExecErrorCode.timeout,
          outputTail: 'Debug service listening on ws://127.0.0.1:1/x\n',
          duration: Duration(milliseconds: 180100),
        ),
      ),
    );
    final h = await ExecutorHarness.create([ExecTool()], base: shell);

    final outcome = await h.run('exec', {'command': 'flutter run'});

    expect(outcome.outcome, ToolOutcome.failed);
    final text = textOf(outcome);
    expect(
      text,
      'Debug service listening on ws://127.0.0.1:1/x\n\n'
      '[Command timed out after 180.1 s and was terminated. It did not '
      'finish: do not report it as successful or as still running.]',
    );
    expect(text, isNot(contains('run_in_background')));
  });
}
