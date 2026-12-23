import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_acp/src/acp_permission_gate.dart';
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

  // Вопрос, возникший, пока сессия без клиента или ещё загружается, не
  // уходит тому, кто загрузку не закончил: он мог бы решить за следующего.
  test('новый вопрос во время загрузки уходит только после resume', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    final gate = AcpPermissionGate(
      first.link,
      logger: first.logger,
      waitForReconnect: bridge.waitForReconnect,
    );
    final cancel = CancelTokenSource();
    final decision = gate.request(
      PermissionRequest(
        toolCallId: 'call_1',
        tool: 'exec',
        kind: ToolKind.execute,
        tier: ToolTier.exec,
        title: 'git status',
        rawInput: const {'command': 'git status'},
      ),
      cancel.token,
    );
    await pumpEventQueue();
    expect(second.client.requests, isEmpty);

    bridge.resume();
    await pumpEventQueue();
    expect(second.client.requests, hasLength(1));
    cancel.cancel();
    expect(await decision, PermissionDecision.cancelled);
  });

  test('ход закончился во время загрузки, сессию взял следующий клиент: '
      'вопрос нового хода не ждёт', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    session.promptGate!.complete();
    await pumpEventQueue();
    reattach();
    session.promptGate = Completer<void>();
    bridge.prompt(const [TextContent('again')]).ignore();
    await pumpEventQueue();

    expect(
      await outcome(bridge.waitForReconnect(CancelTokenSource().token)),
      isTrue,
    );
  });

  test('загрузка упала: запросы хода больше не уходят этому клиенту', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    final closed = await ClientChannel.open();
    await closed.client.close();
    await pumpEventQueue();
    bridge.loadFailed(
      const Duration(seconds: 30),
      disconnected: closed.requests,
    );

    expect(first.link.requests, same(closed.requests));
    expect(bridge.detached, isTrue);
  });

  test('загрузка упала, когда ход уже закончился: сессия остаётся у '
      'клиента', () async {
    bridge.detach(const Duration(seconds: 30));
    reattach();
    session.promptGate!.complete();
    await pumpEventQueue();
    bridge.loadFailed(
      const Duration(seconds: 30),
      disconnected: first.requests,
    );
    session.promptGate = Completer<void>();

    expect(first.link.requests, same(second.requests));
    expect(bridge.detached, isFalse);
  });
}
