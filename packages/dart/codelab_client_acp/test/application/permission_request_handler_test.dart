// Связи запроса разрешения с отправкой, отключением и сменой соединения:
// ровно один ответ на запрос, решение только в своё соединение и корреляция
// записей (§10, §16 AGENTS.md; approval-safety «Один ответ на запрос
// разрешения»).

import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';

import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'gated_transport.dart';
import 'permission_harness.dart';
import 'terminal_output_harness.dart';

void main() {
  late PermissionHarness h;

  setUp(() async => h = await PermissionHarness.create());

  test('прямой транспорт после сбоя не принимает разрешения', () async {
    await h.startTurn();
    h.transport.emitEvent(
      const AcpTransportEvent.failure(
        AcpTransportException(
          code: AcpTransportErrorCode.protocolViolation,
          message: 'lost',
        ),
      ),
    );
    h.askPermission();
    await pumpEventQueue();
    expect(h.turn.approvals, isEmpty);
    expect(h.sent(), isEmpty);
  });

  test('число и строка с тем же текстом относятся к разным запросам', () async {
    await h.startTurn();
    h.askPermission();
    final request = permissionRequest(tool: 'other') as JsonRpcRequest;
    h.transport.emitInbound(
      JsonRpcMessage.request(
        id: const JsonRpcId.string('7'),
        method: request.method,
        params: request.params,
      ),
    );
    expect(h.turn.approvals, hasLength(2));
    await h.allow();
    final remaining = h.turn.approvals.values.singleWhere((a) => !a.isResolved);
    expect(remaining.toolCall.id, ToolCallId('other'));
    expect(h.sent(), ['7:selected']);
  });

  test('старое решение не разрешает новый вызов с тем же RPC id', () async {
    await h.startTurn();
    h.askPermission();
    final old = RespondToPermissionCommand.selected(
      sessionId: h.session.id,
      approvalId: h.approval().id,
      optionId: const PermissionOptionId('allow-once'),
    );
    final next = FakeAcpTransport();
    addTearDown(next.close);
    await h.client.connect(next);
    await h.openSession(next);
    await h.startTurn(next);
    next.emitInbound(permissionRequest(tool: 'other'));
    expect(h.turn.approvals.values.single.toolCall.id, ToolCallId('other'));
    await expectLater(h.client.respondToPermission(old), throwsNotPending);
    expect(h.sent(next), isEmpty);
    expect(h.turn.approvals.values.single.status, ApprovalStatus.pending);
  });

  test(
    'запрос без хода получает один cancelled, повтор id — ни одного',
    () async {
      h.askPermission();
      h.askPermission();
      await pumpEventQueue();

      expect(h.sent(), ['7:cancelled']);
      expect(h.session.turns, isEmpty);
    },
  );

  test('сбой отправки cancelled попадает в диагностику', () async {
    h.transport.failNextSend(_sendFailure);
    h.askPermission();
    await pumpEventQueue();

    final entry = h.permissionDiagnostics.single;
    expect(
      entry.message,
      'Failed to send cancelled ACP response session/request_permission.',
    );
    expect(entry.severity, DiagnosticSeverity.error);
    expect(entry.context['requestId'], 7);
    final record = h.log.records.singleWhere((r) => r.event == entry.message);
    expect(record.context['request_id'], '7');
  });

  test('после сбоя отправки решение можно повторить', () async {
    await h.startTurn();
    h.askPermission();
    h.gated.hold = true;
    final failed = expectLater(
      h.allow(),
      throwsA(isA<AcpClientApplicationException>()),
    );
    await pumpEventQueue();
    h.gated.held.single.fail();
    await failed;

    expect(h.approval().status, ApprovalStatus.pending);
    final entry = h.permissionDiagnostics.single;
    expect(entry.context['approvalId'], 'permission-0-n-7');
    final record = h.log.records.singleWhere((r) => r.event == entry.message);
    expect(record.context['request_id'], '7');

    h.gated.hold = false;
    final resolved = await h.allow();
    expect(resolved.status, ApprovalStatus.selected);
    expect(h.sent(), ['7:selected']);
  });

  test('решённый запрос не отвечается второй раз', () async {
    await h.startTurn();
    h.askPermission();
    await h.allow();

    await expectLater(h.allow(), throwsNotPending);
    h.askPermission();
    await pumpEventQueue();
    expect(h.sent(), ['7:selected']);
    expect(h.approval().status, ApprovalStatus.selected);
  });

  for (final (name, second) in [
    ('такое же решение', (PermissionHarness h) => h.allow()),
    ('отказ', (PermissionHarness h) => h.dismiss()),
  ]) {
    test('пока решение отправляется, $name отклоняется', () async {
      await h.startTurn();
      h.askPermission();
      h.gated.hold = true;
      final first = h.allow();
      // В том же такте: резерв ставится до первого `await`.
      final rejected = expectLater(second(h), throwsNotPending);
      await pumpEventQueue();
      expect(h.gated.held, hasLength(1));
      h.gated.held.single.release();

      await rejected;
      expect((await first).status, ApprovalStatus.selected);
      expect(h.sent(), ['7:selected']);
      expect(h.approval().status, ApprovalStatus.selected);
    });
  }

  test('решения по разным запросам не мешают друг другу', () async {
    await h.startTurn();
    h.askPermission();
    h.askPermission(id: 8);
    h.gated.hold = true;
    final decisions = [h.allow(), h.allow(8)];
    await pumpEventQueue();
    for (final send in h.gated.held) {
      send.release();
    }
    await Future.wait(decisions);

    expect(h.sent(), ['7:selected', '8:selected']);
    expect(h.approval(8).status, ApprovalStatus.selected);
  });

  test('отключение снимает одобрение, решение никуда не уходит', () async {
    await h.startTurn();
    h.askPermission();
    // Сессии при отключении удаляются: снятие видят подписчики.
    final published = <AcpSession>[];
    final subscription = h.client.sessionChanges.listen(published.add);
    addTearDown(subscription.cancel);
    final disconnected = h.client.disconnectWorkspace();

    // В том же такте, до первого `await` отключения.
    await expectLater(h.allow(), throwsA(isA<MissingAcpSessionException>()));
    await disconnected;
    await pumpEventQueue();
    expect(
      published
          .first
          .turns
          .last
          .approvals[const ApprovalRequestId('permission-0-n-7')]!
          .status,
      ApprovalStatus.cancelled,
    );
    expect(h.sent(), isEmpty);

    final entry = h.permissionDiagnostics.single;
    expect(
      entry.message,
      'Pending permission request dropped: ACP workspace was disconnected.',
    );
    expect(entry.context, {
      'sessionId': harnessSession.value,
      'approvalId': 'permission-0-n-7',
      'toolCallId': 'call_7',
    });
    final record = h.log.records.singleWhere((r) => r.event == entry.message);
    expect(record.context['session_id'], harnessSession.value);
    expect(record.context['tool_call_id'], 'call_7');
  });

  // Очередь прежнего транспорта отклоняет отправку, а у быстрого транспорта
  // она может и закончиться: исход для хоста один.
  for (final (name, end) in [
    ('удалась', (HeldSend send) => send.finish()),
    ('сорвалась', (HeldSend send) => send.fail()),
  ]) {
    test('соединение сменилось, прежняя отправка $name: решение устаревает, '
        'запрос нового соединения с тем же id ждёт своего', () async {
      await h.startTurn();
      h.askPermission();
      h.gated.hold = true;
      final decision = expectLater(h.allow(), throwsStale);
      await pumpEventQueue();

      final next = FakeAcpTransport();
      addTearDown(next.close);
      await h.client.connect(next);
      expect(h.turn.approvals.values.single.status, ApprovalStatus.cancelled);
      await h.openSession(next);
      await h.startTurn(next);
      h.askPermission(via: next);
      end(h.gated.held.single);
      await decision;

      expect(h.approval().status, ApprovalStatus.pending);
      expect(h.sent(next), isEmpty);
      await h.allow();
      expect(h.sent(next), ['7:selected']);
      await expectLater(h.allow(), throwsNotPending);
    });
  }

  test('прежняя отправка не мешает решению нового соединения и не снимает '
      'его резерв', () async {
    await h.startTurn();
    h.askPermission();
    h.gated.hold = true;
    final stale = expectLater(h.allow(), throwsStale);
    await pumpEventQueue();

    final next = FakeAcpTransport();
    addTearDown(next.close);
    final gatedNext = GatedTransport(next);
    await h.client.connect(gatedNext);
    await h.openSession(next);
    await h.startTurn(next);
    h.askPermission(via: next);
    gatedNext.hold = true;
    final decision = h.allow();
    await pumpEventQueue();
    expect(gatedNext.held, hasLength(1));
    h.gated.held.single.finish();
    await stale;

    await expectLater(h.allow(), throwsNotPending);
    gatedNext.held.single.release();
    expect((await decision).status, ApprovalStatus.selected);
    expect(h.sent(next), ['7:selected']);
  });
}

const _sendFailure = AcpTransportException(
  code: AcpTransportErrorCode.sendFailed,
  message: 'send failed',
);
