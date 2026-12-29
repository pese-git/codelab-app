// Запрет сна в настоящем графе app (задача 3.2 change
// `add-session-management-actions`; spec app-settings «Лок берётся на время
// хода», «Один лок на несколько сессий», «Сбой блокировщика не роняет ход»;
// design.md D6, Q2).
//
// Порт — `FakeSystemSleepBlocker`; ход идёт через настоящий `ClientWorkspace`
// и `FakeAcpTransport`, поэтому проверяется и подписка контроллера на
// `WorkspaceState`, и привязка в composition root.

import 'package:codelab_desktop/features/workbench/application/keep_awake_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../support/fake_system_sleep_blocker.dart';
import '../../../support/transcript_rows.dart';
import 'shell_cubit_characterization/harness.dart';

void main() {
  setUp(setUpCharacterization);

  KeepAwakeController controllerOf(ShellHarness h) =>
      h.binding.scope.resolve<KeepAwakeController>();

  test('the lock is taken for a turn and released when it ends', () async {
    final blocker = FakeSystemSleepBlocker();
    final h = ShellHarness(systemSleepBlocker: blocker);
    await controllerOf(h).ready;
    await h.connect();
    await h.createSession('s-1');
    expect(blocker.calls, isEmpty);

    final turn = await h.startTurn('work');
    await h.settle();
    expect(blocker.calls, ['acquire']);

    h.endTurn(turn.request);
    await turn.done;
    await h.settle();
    expect(blocker.calls, ['acquire', 'release']);
  });

  test('two background turns: one lock until the last one ends', () async {
    final blocker = FakeSystemSleepBlocker();
    final h = ShellHarness(systemSleepBlocker: blocker);
    await controllerOf(h).ready;
    await h.connect();
    await h.createSession('s-1');
    final first = await h.startTurn('one');
    await h.createSession('s-2');
    final second = await h.startTurn('two');
    await h.settle();

    expect(blocker.calls, ['acquire']);

    h.endTurn(first.request);
    await first.done;
    await h.settle();
    expect(blocker.calls, ['acquire']);

    h.endTurn(second.request);
    await second.done;
    await h.settle();
    expect(blocker.calls, ['acquire', 'release']);
  });

  test('a blocker failure does not break the turn', () async {
    final blocker = FakeSystemSleepBlocker()..failAcquire = true;
    final h = ShellHarness(systemSleepBlocker: blocker);
    await controllerOf(h).ready;
    await h.connect();
    await h.createSession('s-1');

    final turn = await h.startTurn('work');
    h.agentText('s-1', 'still streaming');
    h.endTurn(turn.request);
    await turn.done;
    await h.settle();

    expect(
      h.cubit.state.transcriptRows.map((r) => r.text),
      contains('still streaming'),
    );
    expect(
      h.logEvents.where((e) => e == 'keepawake.acquire.failed'),
      hasLength(1),
    );
  });

  test(
    'an unsupported platform (the default port) never takes a lock',
    () async {
      final h = ShellHarness();
      final controller = controllerOf(h);
      await controller.ready;
      await h.connect();
      await h.createSession('s-1');

      final turn = await h.startTurn('work');
      await h.settle();

      expect(controller.isSupported, isFalse);
      expect(controller.isHeld, isFalse);
      h.endTurn(turn.request);
      await turn.done;
    },
  );
}
