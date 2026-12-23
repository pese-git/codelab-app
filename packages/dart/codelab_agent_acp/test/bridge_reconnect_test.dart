import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_acp/src/session_bridge.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';
import 'support/fake_bridge_session.dart';

/// `SessionBridge.waitForReconnect`: когда шлюз разрешений повторяет вопрос
/// после разрыва (change `handle-late-terminal-create`, D11; PERM-4).
///
/// Почему отдельно от `detach_test.dart`: там порядок «разрыв против
/// `session/load`» перебирается сдвигом микрозадач на настоящем сервере, а
/// здесь каждая ветвь задана явно.
void main() {
  late ClientChannel first;
  late ClientChannel second;
  late FakeBridgeSession session;
  late SessionBridge bridge;

  setUp(() async {
    first = await ClientChannel.open();
    second = await ClientChannel.open();
    session = FakeBridgeSession()..promptGate = Completer<void>();
    bridge = SessionBridge(
      owner: Object(),
      sink: (_) {},
      usageSink: (_) {},
      link: first.link,
      clock: first.clock,
      logger: first.logger,
    )..attach(session);
    bridge.prompt(const [TextContent('go')]).ignore();
    await pumpEventQueue();
  });

  tearDown(() async {
    session.promptGate!.complete();
    await pumpEventQueue();
    await session.dispose();
  });

  void reattach() => bridge.reattach(
    owner: Object(),
    requests: second.requests,
    capabilities: const acp.ClientCapabilities(terminal: true),
    sink: (_) {},
    usageSink: (_) {},
  );

  /// Исход ожидания, `null` — ещё ждёт.
  Future<bool?> outcome(Future<bool> waiting) async {
    bool? result;
    unawaited(waiting.then((value) => result = value));
    await pumpEventQueue();
    return result;
  }

  test('разрыв до загрузки: ждёт resume', () async {
    bridge.detach(const Duration(seconds: 30));
    final waiting = bridge.waitForReconnect(CancelTokenSource().token);
    reattach();
    expect(await outcome(waiting), isNull);

    bridge.resume();
    expect(await waiting, isTrue);
  });

  test('сессию уже подхватили, но ответ на загрузку не ушёл: ждёт resume, '
      'а не отказывает', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    final waiting = bridge.waitForReconnect(CancelTokenSource().token);
    expect(await outcome(waiting), isNull);

    bridge.resume();
    expect(await waiting, isTrue);
  });

  test('загрузка уже закончилась: повтор сразу', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    bridge.resume();

    expect(
      await outcome(bridge.waitForReconnect(CancelTokenSource().token)),
      isTrue,
    );
  });

  test('соединение владельца закрыто: повтора нет, иначе он зациклился '
      'бы', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    bridge.resume();
    await second.client.close();
    await pumpEventQueue();

    expect(
      await outcome(bridge.waitForReconnect(CancelTokenSource().token)),
      isFalse,
    );
  });

  test('отмена хода прекращает ожидание загрузки', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    final cancel = CancelTokenSource();
    final waiting = bridge.waitForReconnect(cancel.token);
    cancel.cancel();

    expect(await outcome(waiting), isFalse);
  });
}
