import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../permissions/fake_gate.dart';

void main() {
  test(
    'поздняя отмена завершённого запроса не прерывает следующий ход',
    () async {
      final h = CoreHarness.build(
        baseEnv: MemoryExecutionEnv(cwd: '/proj'),
        narrow: noExec,
        gate: FakeGate(),
        steps: [
          textStep('one'),
          {'waitForCancel': true},
        ],
      );
      addTearDown(h.core.runtime.dispose);
      final session = await h.core.runtime.createSession(
        SessionSpec(cwd: '/proj'),
      );
      final old = CancelTokenSource();
      final first = await session.prompt(const [
        TextContent('first'),
      ], cancel: old.token);
      expect(first.reason, TurnEndReason.completed);

      final current = CancelTokenSource();
      var finished = false;
      final second = session
          .prompt(const [TextContent('second')], cancel: current.token)
          .whenComplete(() => finished = true);
      await pumpEventQueue();
      expect(h.model.requests, hasLength(2));
      old.cancel();
      await pumpEventQueue();
      expect(finished, isFalse);
      current.cancel();
      expect((await second).reason, TurnEndReason.cancelled);
    },
  );
}
