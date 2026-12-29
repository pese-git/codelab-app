import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_acp/src/connection/acp_error.dart';
import 'package:codelab_agent_acp/src/session_bridge.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';
import 'support/fake_bridge_session.dart';

/// Сбой `AgentSession.prompt` в `SessionBridge`: что уходит клиенту и что
/// остаётся в логе (ACP-5, `AGENTS.md` §12, §16).
///
/// Почему: отмена и закрытие меняют ответ клиенту, но не должны прятать
/// настоящий сбой хода. Настоящее ядро таких сбоев не даёт, поэтому сессия
/// поддельная; гонку с закрытием до начала хода на настоящем сервере
/// проверяет `session_load_delete_race_test.dart`.
void main() {
  late ClientChannel channel;
  late FakeBridgeSession session;
  late SessionBridge bridge;

  setUp(() async {
    channel = await ClientChannel.open();
    session = FakeBridgeSession()..promptGate = Completer<void>();
    bridge = SessionBridge(
      owner: Object(),
      sink: (_) {},
      usageSink: (_) {},
      link: channel.link,
      clock: channel.clock,
      logger: channel.logger,
    )..attach(session);
  });

  tearDown(() => session.dispose());

  /// Запускает ход; `TurnStarted` приходит, если [started].
  Future<Future<acp.PromptResponse>> begin({bool started = true}) async {
    final turn = bridge.prompt(const [TextContent('go')]);
    turn.ignore();
    await pumpEventQueue();
    if (started) {
      session.emit(
        TurnStarted(session.id, turnId: const TurnId('t1'), input: const []),
      );
    }
    return turn;
  }

  int failures() => channel.logger.eventsOf('acp.turn.failed').length;
  int rejections() => channel.logger.eventsOf('acp.prompt.rejected').length;

  test('сбой идущего хода у закрытой сессии: ошибка и лог сбоя', () async {
    final turn = await begin();
    session
      ..isClosed = true
      ..promptError = StateError('boom')
      ..promptGate!.complete();

    await expectLater(turn, throwsStateError);
    expect(failures(), 1);
    expect(rejections(), 0);
  });

  test('сбой хода после отмены: cancelled, сбой остаётся в логе', () async {
    final turn = await begin();
    bridge.cancel();
    session
      ..promptError = StateError('boom')
      ..promptGate!.complete();

    expect((await turn).stopReason, acp.StopReason.cancelled);
    expect(failures(), 1);
  });

  test('ход без TurnEnded после отмены: cancelled, сбой в логе', () async {
    final turn = await begin();
    bridge.cancel();
    session
      ..skipTurnEnded = true
      ..promptGate!.complete();

    expect((await turn).stopReason, acp.StopReason.cancelled);
    expect(failures(), 1);
  });

  test('закрытие до начала хода: -32002, лог без сбоя', () async {
    final turn = await begin(started: false);
    session
      ..isClosed = true
      ..promptError = StateError('the session is closed')
      ..promptGate!.complete();

    await expectLater(
      turn,
      throwsA(isA<AcpRequestError>().having((e) => e.code, 'code', -32002)),
    );
    expect(failures(), 0);
    expect(rejections(), 1);
  });
}
