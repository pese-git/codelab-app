import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../permissions/fake_gate.dart';
import '../session/recording_store.dart';
import '../support/models.dart';

/// Отмена `prompt()`, который ждёт фоновое сжатие прошлого хода (§9.5, CAN-4,
/// ACP-5).
///
/// Почему: хода ещё нет, и отменять цикл нечего. Если отмена не прервёт само
/// сжатие, пользователь ждёт ответа суммаризатора, чтобы увидеть `cancelled`.
void main() {
  late RecordingStore store;
  late CoreHarness h;
  late AgentSession session;

  /// Два хода; после второго суммаризатор висит, пока его не отменят.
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
        {'waitForCancel': true},
        textStep('fourth answer'),
        // Повторное сжатие режет ход посередине: резюме истории и начала хода.
        textStep('## Open user requests\n- none'),
        textStep('## Open user requests\n- none'),
      ],
    );
    session = await h.core.runtime.createSession(SessionSpec(cwd: '/proj'));
    await session.prompt(const [TextContent('first task')]);
    await session.prompt(const [TextContent('second task')]);
    await pumpEventQueue();
    expect(h.model.requests, hasLength(3), reason: 'резюме запрошено');
  });

  tearDown(() => h.core.runtime.dispose());

  int compactions() =>
      store.appended.where((a) => a.record is CompactionRecord).length;

  test('отмена прерывает сжатие: ход cancelled без запроса к модели, '
      'сообщение в журнале', () async {
    final source = CancelTokenSource();
    TurnResult? result;
    unawaited(
      session
          .prompt(const [TextContent('third task')], cancel: source.token)
          .then((r) => result = r),
    );
    await pumpEventQueue();
    expect(result, isNull, reason: 'prompt ждёт сжатие');

    source.cancel();
    await pumpEventQueue();

    expect(result?.reason, TurnEndReason.cancelled);
    expect(h.model.requests, hasLength(3));
    expect(compactions(), 0);
    expect(h.logger.eventsOf('compaction.failed'), isEmpty);
    expect(
      h.logger.eventsOf('compaction.cancelled').single.fields['reason'],
      'UserCancel',
    );
    expect(
      store.appended
          .map((a) => a.record)
          .whereType<MessageRecord>()
          .map((r) => r.message)
          .whereType<UserMessage>()
          .last
          .content,
      [isA<TextContent>().having((c) => c.text, 'text', 'third task')],
    );
  });

  test('отменённый во время сжатия /status не публикует ответ', () async {
    final events = <AgentEvent>[];
    final subscription = session.events.listen(events.add);
    addTearDown(subscription.cancel);
    final source = CancelTokenSource();
    final pending = session.prompt(const [
      TextContent('/status'),
    ], cancel: source.token);
    await pumpEventQueue();
    events.clear();
    source.cancel();
    expect((await pending).reason, TurnEndReason.cancelled);
    await pumpEventQueue();
    expect(events.whereType<TurnStarted>(), hasLength(1));
    expect(events.whereType<MessageStarted>(), isEmpty);
    expect(
      events.whereType<TurnEnded>().single.reason,
      TurnEndReason.cancelled,
    );
    expect(h.model.requests, hasLength(3));
  });

  test('session.cancel() ожидающий prompt не отменяет: это делает только его '
      'токен', () async {
    final source = CancelTokenSource();
    var returned = false;
    final third = session
        .prompt(const [TextContent('third task')], cancel: source.token)
        .whenComplete(() => returned = true);
    await pumpEventQueue();

    await session.cancel();
    await pumpEventQueue();
    expect(returned, isFalse);
    expect(h.logger.eventsOf('compaction.cancelled'), isEmpty);

    source.cancel();
    expect((await third).reason, TurnEndReason.cancelled);
  }, timeout: const Timeout(Duration(seconds: 10)));

  test('после отмены следующий ход идёт, и сжатие запускается снова', () async {
    final source = CancelTokenSource();
    final third = session.prompt(const [
      TextContent('third task'),
    ], cancel: source.token);
    await pumpEventQueue();
    source.cancel();
    await third;

    final fourth = await session.prompt(const [TextContent('fourth task')]);
    await pumpEventQueue();

    expect(fourth.reason, TurnEndReason.completed);
    expect(compactions(), 1);
  }, timeout: const Timeout(Duration(seconds: 10)));

  test('отмена токена завершённого хода новое сжатие не прерывает', () async {
    final first = CancelTokenSource();
    final third = session.prompt(const [
      TextContent('third task'),
    ], cancel: first.token);
    await pumpEventQueue();
    first.cancel();
    await third;

    final second = CancelTokenSource();
    await session.prompt(const [
      TextContent('fourth task'),
    ], cancel: second.token);
    second.cancel();
    await pumpEventQueue();

    expect(compactions(), 1);
  }, timeout: const Timeout(Duration(seconds: 10)));
}
