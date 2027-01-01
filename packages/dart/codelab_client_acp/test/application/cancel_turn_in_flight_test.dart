// Отмена хода, пока сообщения ещё отправляются (acp-protocol-client «Отмена
// хода, пока сообщения отправляются»; design.md change
// `serialize-client-sends-and-permission-answers`, D6–D8).

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'gated_transport.dart';
import 'permission_harness.dart';

void main() {
  late PermissionHarness h;

  setUp(() async {
    h = await PermissionHarness.create();
    await h.startTurn();
    h.gated.hold = true;
  });

  test('stale cancellation independent of new decision', () async {
    h.askPermission();

    var done = false;
    final old = expectLater(h.cancelTurn(), throwsStale).whenComplete(() {
      done = true;
    });
    await pumpEventQueue();
    final next = FakeAcpTransport();
    addTearDown(next.close);
    final gated = GatedTransport(next);
    await h.client.connect(gated);
    await h.openSession(next);
    await h.startTurn(next);
    h.askPermission(via: next);
    gated.hold = true;
    final answer = h.allow();
    await pumpEventQueue();
    h.gated.held.single.finish();
    await pumpEventQueue();
    final independent = done;
    gated.held.single.release();
    await answer;
    await old;
    expect(independent, isTrue);
  });

  /// Доставляет задержанные отправки по порядку, включая новые.
  Future<void> releaseAll() async {
    h.gated.hold = false;
    for (final send in h.gated.held) {
      send.release();
      await pumpEventQueue();
    }
  }

  test('решение во время отправки session/cancel отклоняется', () async {
    h.askPermission();
    final cancelled = h.cancelTurn();
    await expectLater(h.allow(), throwsNotPending);
    await releaseAll();

    expect((await cancelled).status, PromptTurnStatus.cancelling);
    expect(h.sent(), ['session/cancel', '7:cancelled']);
    expect(h.approval().status, ApprovalStatus.cancelled);
  });

  for (final order in [
    [0, 1],
    [1, 0],
  ]) {
    test('отправляемое решение остаётся в силе, отмена успешна '
        '(порядок завершения $order)', () async {
      h.askPermission();
      final decision = h.allow();
      final cancelled = h.cancelTurn();
      await pumpEventQueue();
      for (final index in order) {
        h.gated.held[index].release();
        await pumpEventQueue();
      }

      expect((await decision).status, ApprovalStatus.selected);
      expect((await cancelled).status, PromptTurnStatus.cancelling);
      expect(h.gated.held, hasLength(2));
      expect(h.sent(), unorderedEquals(['7:selected', 'session/cancel']));
      expect(h.approval().status, ApprovalStatus.selected);
    });
  }

  test('решение не ушло: агент получает cancelled', () async {
    h.askPermission();
    final decision = expectLater(
      h.allow(),
      throwsA(isA<AcpClientApplicationException>()),
    );
    final cancelled = h.cancelTurn();
    await pumpEventQueue();
    h.gated.hold = false;
    h.gated.held.last.release();
    await pumpEventQueue();
    h.gated.held.first.fail();

    await decision;
    await cancelled;
    expect(h.sent(), ['session/cancel', '7:cancelled']);
    expect(h.approval().status, ApprovalStatus.cancelled);
  });

  test('session/cancel не ушёл: запрос ждёт, отмену можно повторить', () async {
    h.askPermission();
    final failed = expectLater(
      h.cancelTurn(),
      throwsA(isA<AcpClientApplicationException>()),
    );
    await pumpEventQueue();
    h.gated.held.single.fail();
    await failed;
    expect(h.sent(), isEmpty);
    expect(h.turn.status, PromptTurnStatus.awaitingApproval);
    expect(h.approval().status, ApprovalStatus.pending);

    h.gated.hold = false;
    await h.cancelTurn();
    expect(h.sent(), ['session/cancel', '7:cancelled']);
  });

  test('после сбоя session/cancel решение снова принимается', () async {
    h.askPermission();
    final failed = expectLater(h.cancelTurn(), throwsA(anything));
    await pumpEventQueue();
    h.gated.held.single.fail();
    await failed;

    h.gated.hold = false;
    await h.allow();
    expect(h.sent(), ['7:selected']);
  });

  test('вторая отмена ничего не отправляет и возвращает тот же ход', () async {
    h.askPermission();
    final first = h.cancelTurn();
    final second = h.cancelTurn();
    await pumpEventQueue();
    expect(h.gated.held, hasLength(1));
    h.gated.held.single.release();
    await pumpEventQueue();
    // Ход уже `cancelling`, но `cancelled` ещё отправляется.
    final third = h.cancelTurn();
    await releaseAllHeldAfterFirst(h);

    final turn = await first;
    expect(await second, turn);
    expect((await third).id, turn.id);
    expect(h.sent(), ['session/cancel', '7:cancelled']);
  });

  test('ошибку отмены получают оба вызова', () async {
    final first = expectLater(h.cancelTurn(), throwsA(anything));
    final second = expectLater(h.cancelTurn(), throwsA(anything));
    await pumpEventQueue();
    h.gated.held.single.fail();
    await first;
    await second;
  });

  test('запрос, пришедший до перехода хода, получает cancelled', () async {
    h.askPermission();
    final cancelled = h.cancelTurn();
    await pumpEventQueue();
    h.askPermission(id: 8);
    await pumpEventQueue();
    await expectLater(h.allow(8), throwsNotPending);
    await releaseAll();
    await cancelled;

    expect(h.sent(), ['session/cancel', '7:cancelled', '8:cancelled']);
    expect(h.turn.approvals.values.where((a) => !a.isResolved), isEmpty);
  });

  test(
    'запрос, пришедший между ответами cancelled, отвечен один раз',
    () async {
      h.askPermission();
      final cancelled = h.cancelTurn();
      await pumpEventQueue();
      h.gated.held.single.release();
      await pumpEventQueue();
      expect(h.turn.status, PromptTurnStatus.cancelling);
      h.askPermission(id: 8);
      await releaseAllHeldAfterFirst(h);
      await cancelled;

      expect(h.sent(), ['session/cancel', '7:cancelled', '8:cancelled']);
    },
  );

  for (final next in [false, true]) {
    test('агент закончил ход, пока решение отправлялось: отмена успешна'
        '${next ? ', следующий ход идёт' : ''}', () async {
      h.askPermission();
      h.askPermission(id: 8);
      final decision = h.allow();
      final cancelled = h.cancelTurn();
      await pumpEventQueue();
      await h.finishTurn(StopReason.endTurn);
      h.gated.hold = false;
      if (next) await h.startTurn();
      for (final send in h.gated.held) {
        send.release();
      }

      expect((await decision).status, ApprovalStatus.selected);
      final ended = await cancelled;
      expect(ended.status, PromptTurnStatus.completed);
      expect(
        [for (final approval in ended.approvals.values) approval.status],
        [ApprovalStatus.selected, ApprovalStatus.cancelled],
      );
      expect(h.sent(), ['7:selected', 'session/cancel', '8:cancelled']);
      expect(
        h.turn.status,
        next ? PromptTurnStatus.running : PromptTurnStatus.completed,
      );
    });
  }

  test('следующий ход не отменяется, если прежний закончился раньше', () async {
    h.askPermission();
    final cancelled = h.cancelTurn();
    await pumpEventQueue();
    await h.finishTurn(StopReason.endTurn);
    final ended = h.turn.id;
    h.gated.hold = false;
    await h.startTurn();
    h.gated.held.single.release();

    final result = await cancelled;
    expect(result.id, ended);
    expect(result.status, PromptTurnStatus.completed);
    expect(h.turn.id, isNot(ended));
    expect(h.turn.status, PromptTurnStatus.running);
    expect(h.sent(), ['session/cancel', '7:cancelled']);
  });

  test('смена соединения во время отмены: новое не получает ничего', () async {
    h.askPermission();
    h.askPermission(id: 8);
    final cancelled = expectLater(h.cancelTurn(), throwsStale);
    await pumpEventQueue();
    h.gated.held.single.release();
    await pumpEventQueue();
    // Отправляется `cancelled` на первый запрос, второй ещё впереди.
    expect(h.gated.held, hasLength(2));

    final next = FakeAcpTransport();
    addTearDown(next.close);
    await h.client.connect(next);
    await h.openSession(next);
    await h.startTurn(next);
    h.askPermission(id: 8, via: next);
    h.gated.held.last.finish();
    await cancelled;

    expect(h.sent(next), isEmpty);
    expect(h.approval(8).status, ApprovalStatus.pending);
    await h.allow(8);
    expect(h.sent(next), ['8:selected']);
  });

  test('незаконченная отмена прежнего соединения не занимает ход', () async {
    final stale = expectLater(h.cancelTurn(), throwsStale);
    await pumpEventQueue();
    final next = FakeAcpTransport();
    addTearDown(next.close);
    await h.client.connect(next);

    // Ход остаётся в модели до `session/load`.
    await h.cancelTurn();
    expect(h.sent(next).last, 'session/cancel');
    h.gated.held.single.finish();
    await stale;
  });

  test(
    'соединение сменилось, session/cancel не ушёл: отмена устарела',
    () async {
      final cancelled = expectLater(h.cancelTurn(), throwsStale);
      await pumpEventQueue();
      final next = FakeAcpTransport();
      addTearDown(next.close);
      await h.client.connect(next);
      h.gated.held.single.fail();
      await cancelled;
      expect(h.sent(next), isNot(contains('session/cancel')));
    },
  );

  for (final (name, end)
      in <(String, Future<void> Function(PermissionHarness))>[
        (
          'обрыв',
          (h) async => h.transport.emitEvent(
            const AcpTransportEvent.failure(
              AcpTransportException(
                code: AcpTransportErrorCode.disconnected,
                message: 'lost',
              ),
            ),
          ),
        ),
        ('dispose', (h) => h.client.dispose()),
      ]) {
    test('$name: решение и отмена завершаются', () async {
      h.askPermission();
      final decision = expectLater(h.allow(), throwsA(isA<Exception>()));
      final cancelled = expectLater(h.cancelTurn(), throwsA(isA<Exception>()));
      await pumpEventQueue();
      await end(h);
      for (final send in h.gated.held) {
        send.fail();
      }
      await decision;
      await cancelled;
      expect(h.sent(), isEmpty);
    });
  }
}

/// Доставляет всё, что задержано после `session/cancel`.
Future<void> releaseAllHeldAfterFirst(PermissionHarness h) async {
  h.gated.hold = false;
  for (final send in h.gated.held.skip(1)) {
    send.release();
    await pumpEventQueue();
  }
}
