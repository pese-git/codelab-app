import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcRequest;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';
import 'support/server_harness.dart';

/// `exec` через терминал клиента, когда сессию подхватывает другое соединение
/// (ACP-9, ENV-7; `13-acp-adapter.md` §13.9, §13.10).
///
/// Почему: `terminalId` выдаёт клиент, и он действует только на соединении,
/// создавшем терминал. `reattach` подменяет `ClientLink.requests`, и запрос по
/// старому `terminalId` новому клиенту мог бы прочитать или остановить чужой
/// терминал с тем же id (`term_1` у обоих). Для фоновых команд то же правило —
/// `add-background-jobs`, D15.1.
void main() {
  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
    }
  }

  group('подмена соединения на уровне окружения', () {
    late ClientChannel first;
    late ClientChannel second;

    setUp(() async {
      first = await ClientChannel.open();
      second = await ClientChannel.open();
      second.client.serveTerminals(output: 'foreign');
    });

    test('во время показа терминала: все шаги идут по соединению, создавшему '
        'терминал', () async {
      first.client.serveTerminals(output: 'own');
      final shown = Completer<void>();
      final env = first.env()..terminalShown = (_) => shown.future;
      final result = env.exec(
        'true',
        ExecOptions(cwd: '/work', onTerminal: (_) {}),
      );
      await settle();

      first.link.requests = second.requests;
      shown.complete();

      expect(
        await result,
        isA<Ok<ExecResult, ExecError>>().having(
          (r) => r.value.output,
          'output',
          'own',
        ),
      );
      expect(second.client.methods, isEmpty);
      expect(first.client.methods, [
        'terminal/create',
        'terminal/wait_for_exit',
        'terminal/output',
        'terminal/release',
      ]);
    });

    test('отмена после подмены: kill, output и release не уходят новому '
        'клиенту', () async {
      first.client.serveTerminals(holdExit: true);
      final cancel = CancelTokenSource();
      final result = first.env().exec(
        'sleep 60',
        ExecOptions(cwd: '/work', cancel: cancel.token),
      );
      await first.client.arrival('terminal/wait_for_exit');

      first.link.requests = second.requests;
      cancel.cancel();

      expect(
        await result,
        isA<Err<ExecResult, ExecError>>().having(
          (r) => r.error.code,
          'code',
          ExecErrorCode.aborted,
        ),
      );
      expect(second.client.methods, isEmpty);
      expect(first.client.methods.skip(2), [
        'terminal/kill',
        'terminal/output',
        'terminal/release',
      ]);
    });

    test('соединение закрыто во время ожидания выхода: ошибка разрыва, '
        'новому клиенту ничего не уходит', () async {
      first.client.serveTerminals(holdExit: true);
      final result = first.env().exec('sleep 60', ExecOptions(cwd: '/work'));
      await first.client.arrival('terminal/wait_for_exit');

      unawaited(first.client.close());
      first.link.requests = second.requests;

      expect(
        await result,
        isA<Err<ExecResult, ExecError>>()
            .having((r) => r.error.code, 'code', ExecErrorCode.unknown)
            .having(
              (r) => r.error.message,
              'message',
              contains('client connection lost'),
            ),
      );
      expect(second.client.methods, isEmpty);
    });

    test('соединение закрыто до ожидания выхода: exec завершается ошибкой '
        'сразу, новому клиенту ничего не уходит', () async {
      first.client.serveTerminals();
      final shown = Completer<void>();
      final env = first.env()..terminalShown = (_) => shown.future;
      final result = env.exec(
        'true',
        ExecOptions(cwd: '/work', onTerminal: (_) {}),
      );
      await settle();

      await first.client.close();
      await settle();
      first.link.requests = second.requests;
      shown.complete();

      expect(
        await result,
        isA<Err<ExecResult, ExecError>>().having(
          (r) => r.error.message,
          'message',
          contains('client connection lost'),
        ),
      );
      expect(second.client.methods, isEmpty);
    });
  });

  test('сервер: session/load в момент разрыва не отдаёт новому клиенту '
      'запросы по терминалу прежнего', () async {
    // Окно — считанные микрозадачи между разрывом и концом `exec`, поэтому
    // сдвиг `session/load` относительно закрытия перебирается. Если число
    // микрозадач на пути изменится, перебор может в окно не попасть: само
    // правило держат тесты окружения выше, этот проверяет сборку сервера.
    final leaked = <int, List<String>>{};
    var reconnected = 0;
    for (var shift = 0; shift < 30; shift++) {
      final h = await ServerHarness.start(
        steps: [
          {
            'reply': [
              {
                'toolCall': {
                  'id': 'call_1',
                  'name': 'exec',
                  'arguments': {'command': 'sleep 60'},
                },
              },
            ],
          },
          {
            'reply': [
              {'text': 'Done.'},
            ],
          },
        ],
      );
      addTearDown(h.dispose);
      await h.initialize(
        clientCapabilities: {
          'fs': {'readTextFile': true, 'writeTextFile': true},
          'terminal': true,
        },
      );
      h.client.handlers['session/request_permission'] = (_) => {
        'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
      };
      h.client.handlers['terminal/create'] = (_) => {'terminalId': 'term_1'};
      final sessionId = await h.newSession();
      h.prompt(sessionId, 'Sleep').ignore();
      while (true) {
        final frame = await h.client.next();
        if (frame case JsonRpcRequest(method: 'terminal/wait_for_exit')) {
          break;
        }
      }
      final other = await h.connect(
        clientCapabilities: {
          'fs': {'readTextFile': true, 'writeTextFile': true},
          'terminal': true,
        },
      );

      unawaited(h.client.transport.close());
      for (var i = 0; i < shift; i++) {
        await Future<void>.value();
      }
      final loaded = other.request('session/load', {
        'sessionId': sessionId,
        'cwd': '/work/demo',
        'mcpServers': <Object?>[],
      });
      await loaded;
      await settle();
      if (h.logger.eventsOf('acp.session.reconnected').isNotEmpty) {
        reconnected++;
        // `exec` завершился ошибкой разрыва, а не ждёт нового клиента.
        expect(
          h.store.inner.textOf(SessionId(sessionId)),
          contains('client connection lost'),
        );
      }
      final terminal = [
        for (final frame in other.received)
          if (frame case JsonRpcRequest(
            :final method,
          ) when method.startsWith('terminal/'))
            method,
      ];
      if (terminal.isNotEmpty) {
        leaked[shift] = terminal;
      }
    }
    // Иначе тест прошёл бы, ни разу не попав в переподключение.
    expect(reconnected, greaterThan(0));
    expect(leaked, isEmpty);
  });
}
