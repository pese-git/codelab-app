import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../permissions/fake_gate.dart';
import '../session/recording_store.dart';
import '../support/models.dart';

/// Гонка `close()` с концом хода: сессия закрывается, когда причина хода уже
/// `completed`, а `prompt()` ещё не вернулся (§9.5, CMP-3).
///
/// Почему: закрытие отменяет только идущее сжатие. Если `afterTurn` стартует
/// позже, его некому отменить: уходит лишний запрос к модели, и `close()` ждёт
/// ответа на него.
void main() {
  late RecordingStore store;
  late CoreHarness h;
  late AgentSession session;

  setUp(() async {
    store = RecordingStore();
    h = CoreHarness.build(
      baseEnv: MemoryExecutionEnv(cwd: '/proj'),
      narrow: {...noExec, ...inMemoryJournal},
      gate: FakeGate(),
      defaultModel: modelWithWindow(16384),
      sessions: store,
      steps: [
        textStep('a' * 8000),
        textStep('b' * 36000),
        textStep('## Open user requests\n- none'),
      ],
    );
    session = await h.core.runtime.createSession(SessionSpec(cwd: '/proj'));
  });

  tearDown(() => h.core.runtime.dispose());

  /// Ход завершён как обычно, а сжатия нет: два запроса — два хода.
  void expectNoCompaction(TurnResult turn) {
    expect(turn.reason, TurnEndReason.completed);
    expect(h.model.requests, hasLength(2));
    expect([
      for (final a in store.appended)
        if (a.record is CompactionRecord) a.record,
    ], isEmpty);
  }

  test('close() по событию TurnEnded: сжатие не запускается', () async {
    var ended = 0;
    Future<void>? closing;
    session.events.listen((event) {
      if (event is TurnEnded && ++ended == 2) {
        closing = session.close();
      }
    });
    await session.prompt(const [TextContent('first task')]);

    final turn = await session.prompt(const [TextContent('second task')]);
    await closing!;

    expectNoCompaction(turn);
  });

  test('close(), пока журнал сбрасывается на диск в конце хода: сжатие не '
      'запускается', () async {
    await session.prompt(const [TextContent('first task')]);
    final gate = Completer<void>();
    final before = store.flushes;
    store.flushGate = gate.future;
    final turn = session.prompt(const [TextContent('second task')]);
    await pumpEventQueue();
    expect(store.flushes, greaterThan(before), reason: 'ход дошёл до flush');

    final closing = session.close();
    await pumpEventQueue();
    gate.complete();
    final result = await turn;
    await closing;

    expectNoCompaction(result);
  });
}
