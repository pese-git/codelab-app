import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/tools/builtin/exec.dart';
import 'package:test/test.dart';

import 'executor_harness.dart';
import 'fake_shell.dart';

/// Таймаут `exec` с фоновым режимом (agent-tools, «Таймаут exec с фоновым
/// режимом»; design.md change `add-background-jobs`, D10).
///
/// Фиксируемый API: `ExecTool(backgroundEnabled: true)` — флаг (по умолчанию
/// `false`), который рантайм выставит, когда в схеме `exec` есть
/// `run_in_background`. Пока флага нет, файл не компилируется — это «красный»
/// задачи 1.1; зелёным его делает задача 1.2.
void main() {
  test(
    'scenario "Таймаут exec с фоновым режимом": the hint is the last line',
    () async {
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
      final h = await ExecutorHarness.create([
        ExecTool(backgroundEnabled: true),
      ], base: shell);

      final outcome = await h.run('exec', {'command': 'flutter run'});

      expect(outcome.outcome, ToolOutcome.failed);
      expect(
        textOf(outcome),
        'Debug service listening on ws://127.0.0.1:1/x\n\n'
        '[Command timed out after 180.1 s and was terminated. It did not '
        'finish: do not report it as successful or as still running.]\n'
        '[Note: for a command that keeps running until stopped, such as a dev '
        'server, a file watcher or an app run command, call exec again with '
        'run_in_background: true.]',
      );
    },
  );
}
