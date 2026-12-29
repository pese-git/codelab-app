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
/// ответа на него. Второе окно — `prompt()`, который ждёт уже идущее сжатие:
/// сессия в это время свободна, и закрытие или удаление не должны оставить
/// ход, начатый после них (DEL-2).
void main() {
  late RecordingStore store;
  late CoreHarness h;
  late AgentSession session;
  Completer<void>? summaryGate;

  setUp(() async {
    store = RecordingStore();
    summaryGate = null;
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
        textStep('third answer'),
      ],
      hold: (context) => (context.cacheKey ?? '').endsWith(':summary')
          ? summaryGate?.future
          : null,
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

  test('контроль: без close() те же два хода запускают сжатие', () async {
    await session.prompt(const [TextContent('first task')]);
    await session.prompt(const [TextContent('second task')]);
    await pumpEventQueue();

    expect(h.model.requests, hasLength(3));
    expect(
      store.appended.where((a) => a.record is CompactionRecord),
      hasLength(1),
    );
  });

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

  for (final (name, end) in <(String, Future<void> Function())>[
    ('close()', () => session.close()),
    (
      'deleteSession()',
      () => h.core.runtime.deleteSession('/proj', session.id),
    ),
  ]) {
    test('$name, пока prompt() ждёт фоновое сжатие: ход не начинается, '
        'записей в журнал нет', () async {
      await session.prompt(const [TextContent('first task')]);
      final gate = summaryGate = Completer<void>();
      await session.prompt(const [TextContent('second task')]);
      await pumpEventQueue();
      expect(h.model.requests, hasLength(3), reason: 'резюме запрошено');
      final records = store.appended.length;
      final started = <TurnStarted>[];
      session.events.listen((event) {
        if (event is TurnStarted) {
          started.add(event);
        }
      });
      await pumpEventQueue();
      // Новому подписчику приходит буфер прошлого хода.
      started.clear();

      final rejected = expectLater(
        session.prompt(const [TextContent('third task')]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'the session is closed',
          ),
        ),
      );
      await pumpEventQueue();
      final ending = end();
      gate.complete();
      await ending;
      await rejected;
      await pumpEventQueue();

      expect(h.model.requests, hasLength(3));
      expect(store.appended, hasLength(records));
      expect(started, isEmpty);
    });
  }
}
