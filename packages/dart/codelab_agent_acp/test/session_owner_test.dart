import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest, JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/background_support.dart'
    show backgroundCaps, textStep, toolStep;
import 'support/server_harness.dart';

/// «Сессия управляется соединением-владельцем» (add-agent-remote-exec, D4).
/// Оба клиента работают с одним сервером через разные InProcessAcpLink.
void main() {
  late ServerHarness h;
  late String id;
  late TestClient other;

  Future<void> open({
    List<Map<String, Object?>>? steps,
    bool second = true,
  }) async {
    h = await ServerHarness.start(steps: steps ?? [textStep('Done')]);
    addTearDown(h.dispose);
    await h.initialize();
    id = await h.newSession();
    if (second) other = await h.connect(clientCapabilities: backgroundCaps);
  }

  Future<JsonRpcResponse> load() => other.request('session/load', {
    'sessionId': id,
    'cwd': '/work/demo',
    'mcpServers': <Object?>[],
  });

  Future<JsonRpcResponse> mode(TestClient client) =>
      client.request('session/set_mode', {'sessionId': id, 'modeId': 'plan'});

  void expectLog(String method) {
    final entry = h.logger.eventsOf('acp.session.not_owned').single;
    expect(entry.level, LogLevel.warning);
    expect(entry.fields, {'session_id': id, 'method': method});
  }

  void expectDenied(JsonRpcResponse response, String method) {
    expect(response.errorCode, -32002);
    expect(response.error!.message, 'Session not found: $id');
    expect(response.error!.data, {
      'codelab': {'reason': 'sessionNotOwned'},
    });
    expectLog(method);
  }

  test('чужой prompt не запускает модель и не даёт кадров владельцу', () async {
    await open();
    final mark = h.client.received.length;
    final response = await other.request('session/prompt', {
      'sessionId': id,
      'prompt': [
        {'type': 'text', 'text': 'Hi'},
      ],
    });
    expectDenied(response, 'session/prompt');
    expect(h.toolsSeen, isEmpty);
    expect(h.client.received, hasLength(mark));
  });

  for (final request in [false, true]) {
    test('чужой cancel (запрос: $request) не прерывает ход', () async {
      await open(
        steps: [
          toolStep('call_1', 'write', {'path': 'f', 'content': 'ok'}),
          textStep('Done'),
        ],
      );
      h.client.serveFiles(MemoryExecutionEnv(cwd: '/work/demo'));
      final turn = h.prompt(id, 'Write');
      // Пока ход ждёт решения владельца, отмену присылает другое соединение.
      JsonRpcRequest permission;
      while (true) {
        final frame = await h.client.next();
        if (frame is JsonRpcRequest &&
            frame.method == 'session/request_permission') {
          permission = frame;
          break;
        }
      }
      if (request) {
        final reply = await other.request('session/cancel', {'sessionId': id});
        expect(reply.error, isNull);
        expect(reply.result, isNull);
      } else {
        await other.notify('session/cancel', {'sessionId': id});
        await pumpEventQueue();
      }
      await h.client.respond(permission, {
        'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
      });
      expect((await turn).resultMap['stopReason'], 'end_turn');
      expectLog('session/cancel');
    });
  }

  test('загрузка передаёт владение и воспроизводит ход', () async {
    await open();
    await h.prompt(id, 'Hi');
    expect((await load()).error, isNull);
    expect(
      TestClient.updates(other.received).map((u) => u['sessionUpdate']),
      contains('user_message_chunk'),
    );
    expect((await mode(other)).resultMap, isEmpty);
    expectDenied(await mode(h.client), 'session/set_mode');
    final changed = h.logger.eventsOf('acp.session.owner_changed').single;
    expect(changed.level, LogLevel.warning);
    expect(changed.fields, {'session_id': id});
  });

  test(
    'смена режима принята до передачи владения, обновление идёт новому клиенту',
    () async {
      await open();
      h.store.holdWhen = (_) => true;
      final pending = mode(h.client);
      try {
        await h.store.heldReached.timeout(const Duration(seconds: 2));
        expect((await load()).error, isNull);
      } finally {
        h.store.releaseHeld();
      }
      expect((await pending).resultMap, isEmpty);
      await pumpEventQueue();
      final update = {
        'sessionUpdate': 'current_mode_update',
        'currentModeId': 'plan',
      };
      expect(TestClient.updates(other.received), contains(equals(update)));
      expect(
        TestClient.updates(h.client.received),
        isNot(contains(equals(update))),
      );
      expectDenied(await mode(h.client), 'session/set_mode');
    },
  );

  test('чужой запрос журнала отклонён', () async {
    await open();
    const method = '_codelab/session/usage/ledger';
    expectDenied(await other.request(method, {'sessionId': id}), method);
  });

  test('чужая смена опции отклонена', () async {
    await open();
    const method = 'session/set_config_option';
    expectDenied(
      await other.request(method, {
        'sessionId': id,
        'configId': 'mode',
        'value': 'plan',
      }),
      method,
    );
  });

  test('отсоединение не передаёт владение без load', () async {
    await open();
    await h.client.transport.close();
    await pumpEventQueue();
    expectDenied(await mode(other), 'session/set_mode');
    expect((await load()).error, isNull);
    expect(
      h.logger
          .eventsOf('acp.session.owner_changed')
          .single
          .fields['session_id'],
      id,
    );
  });

  test(
    'background/kill по-прежнему не раскрывает наличие чужой сессии',
    () async {
      await open();
      final reply = await other.request('_codelab/background/kill', {
        'sessionId': id,
        'jobId': 'job_1',
      });
      expect(reply.errorCode, -32002);
      expect(reply.error!.data, isNull);
      expect(h.logger.eventsOf('acp.session.not_owned'), isEmpty);
    },
  );

  test('владелец меняет режим и отменяет свой ход', () async {
    await open(
      steps: [
        {'waitForCancel': true},
      ],
      second: false,
    );
    expect((await mode(h.client)).resultMap, isEmpty);
    final turn = h.prompt(id, 'Hi');
    await pumpEventQueue();
    await h.client.notify('session/cancel', {'sessionId': id});
    expect((await turn).resultMap['stopReason'], 'cancelled');
    expect(h.logger.eventsOf('acp.session.not_owned'), isEmpty);
  });
}
