// Склейка публикаций, пределы и очистка снимков терминала (change
// `show-terminal-output-in-tool-call`, задача 2.5; acp-terminal-client
// «Склейка публикаций вывода терминала», «Пределы и очистка снимков
// терминала»; design.md D5, D6, D12).
//
// Красный тест: `AcpSession.terminals`, `terminalOutputInterval` и события
// `terminal.output.dropped` появятся в задаче 2.6. Окно склейки задаётся
// параметром: `Duration.zero` — окно закрывается на следующем шаге очереди,
// час — окно не закроется за время теста, так что «внутри окна» детерминировано.

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart';
import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:test/test.dart';

import 'terminal_output_harness.dart';

const _term1 = TerminalId('term-1');
const _hour = Duration(hours: 1);

void main() {
  late FakeTerminalProcessRunner runner;
  late TerminalHarness h;

  Future<void> start({Duration interval = Duration.zero}) async {
    runner = FakeTerminalProcessRunner();
    h = await TerminalHarness.start(runner: runner, interval: interval);
  }

  tearDown(() => h.dispose());

  group('coalescing', () {
    test('three chunks inside the window after the first publication give '
        'one publication at the end of the window with all chunks', () async {
      await start();
      await h.createTerminal(1);
      final handle = runner.handles.single;
      await pump();
      final before = h.published.length;

      handle.appendOutput('a'); // первое изменение после паузы — сразу
      // Сигналы `changes` доставляются микрозадачами: даём дойти сигналу `a`
      // (публикация, окно открыто), не давая сработать таймеру окна.
      await Future<void>.microtask(() {});
      await Future<void>.microtask(() {});
      handle
        ..appendOutput('b')
        ..appendOutput('c')
        ..appendOutput('d'); // внутри окна — одна публикация в конце
      await pump();

      final texts = [
        for (final s in h.published.skip(before)) s.terminals[_term1]!.text,
      ];
      expect(texts, hasLength(2));
      expect(texts.first, 'a');
      expect(texts.last, 'abcd');
    });

    test('exit inside the window is published without waiting for its '
        'end', () async {
      await start(interval: _hour);
      await h.createTerminal(1);
      final handle = runner.handles.single;
      handle.appendOutput('a');
      await pump();
      handle.appendOutput('b'); // ждёт конца окна (час)
      await pump();
      expect(h.session.terminals[_term1]!.text, 'a');

      handle.exit(exitCode: 0);
      await pump();

      final snapshot = h.session.terminals[_term1]!;
      expect(snapshot.state, const TerminalProcessState.exited(exitCode: 0));
      expect(snapshot.text, 'ab'); // публикация несёт последнее состояние
    });

    test('dispose during the window: no publications after dispose', () async {
      await start(interval: _hour);
      await h.createTerminal(1);
      final handle = runner.handles.single;
      handle.appendOutput('a');
      await pump();
      handle.appendOutput('b'); // отложенная публикация
      await pump();
      final before = h.published.length;

      await h.app.dispose();
      handle.appendOutput('c');
      await pump();

      expect(h.published.length, before);
    });
  });

  group('limits and cleanup', () {
    test('33 released terminals leave 32 snapshots, the first is dropped '
        'with terminal.output.dropped reason limit count 1', () async {
      await start();
      for (var i = 1; i <= 33; i++) {
        await h.createTerminal(i);
        await h.terminalRequest(1000 + i, terminalReleaseMethod, 'term-$i');
      }

      final terminals = h.session.terminals;
      expect(terminals, hasLength(32));
      expect(terminals.containsKey(_term1), isFalse);
      expect(terminals.containsKey(const TerminalId('term-2')), isTrue);
      expect(terminals.containsKey(const TerminalId('term-33')), isTrue);
      expect(terminals.values.every((t) => t.released), isTrue);
      final dropped = h.logs('terminal.output.dropped').toList();
      expect(dropped, hasLength(1));
      expect(dropped.single.level, 'debug');
      expect(dropped.single.context['reason'], 'limit');
      expect(dropped.single.context['count'], 1);
      expect(dropped.single.context['session_id'], 'session-1');
    });

    test('session/load removes released snapshots and unbinds live '
        'ones', () async {
      await start();
      await h.startTurn();
      await h.createTerminal(1);
      await h.createTerminal(2);
      await h.embed('call_1', 'term-2');
      await h.terminalRequest(10, terminalReleaseMethod, 'term-1');
      expect(
        h.session.terminals[const TerminalId('term-2')]!.shownIn,
        isNotEmpty,
      );
      await h.finishTurn();

      await h.loadSession(const []);

      expect(h.session.terminals.keys, [const TerminalId('term-2')]);
      expect(h.session.terminals.values.single.shownIn, isEmpty);
      final dropped = h.logs('terminal.output.dropped').toList();
      expect(dropped, hasLength(1));
      expect(dropped.single.context['reason'], 'session_load');
      expect(dropped.single.context['count'], 1);
      expect(dropped.single.context['session_id'], 'session-1');
    });

    test(
      'Reconnect removes all snapshots of the previous connection',
      () async {
        await start();
        await h.createTerminal(1);
        runner.handles.single.appendOutput('x\n');
        await pump();
        expect(h.session.terminals, hasLength(1));

        final replacement = FakeAcpTransport();
        addTearDown(replacement.close);
        await h.app.reconnect(
          ReconnectCommand(transportFactory: () => replacement),
        );
        await pump();

        expect(h.session.terminals, isEmpty);
        expect(runner.handles.single.state, isA<TerminalProcessExited>());
        final dropped = h.logs('terminal.output.dropped').toList();
        expect(dropped, hasLength(1));
        expect(dropped.single.context['reason'], 'connection_changed');
        expect(dropped.single.context['count'], 1);
      },
    );

    test('a connection drop without Reconnect keeps the snapshot with the '
        'exit status', () async {
      await start();
      await h.createTerminal(1);
      runner.handles.single.appendOutput('x\n');
      await pump();

      h.fake.fail(
        const AcpTransportException(
          code: AcpTransportErrorCode.disconnected,
          message: 'lost',
        ),
      );
      await pump();

      final snapshot = h.session.terminals[_term1]!;
      expect(snapshot.text, 'x\n');
      expect(
        snapshot.state,
        const TerminalProcessState.exited(signal: 'SIGTERM'),
      );
      expect(h.logs('terminal.output.dropped'), isEmpty);
    });

    test('session delete drops the session snapshots, cancels the '
        'subscription, and later process events publish nothing', () async {
      // D6: «удаление сессии (`_codelab/session/delete`) … снимки сессии
      // удаляются, подписки и таймеры отменяются». D12 причины для удаления
      // не задаёт, поэтому записи `terminal.output.dropped` не проверяются.
      // Таймер окна наблюдаемо не отличить от неотменённого (после удаления
      // реестр пуст, и его срабатывание ничего не публикует), поэтому
      // проверяются снимки, подписка и тишина публикаций.
      final handle = ManualTerminalHandle();
      h = await TerminalHarness.start(
        runner: QueueTerminalRunner([handle]),
        interval: _hour,
        agentCapabilities: const AgentCapabilities(
          meta: {
            'codelab': {
              'sessionActions': {'version': 1},
            },
          },
        ),
      );
      await h.createTerminal(1);
      handle.append('a\n');
      await pump();
      handle.append('b\n'); // внутри открытого окна: снимок «грязный»
      await pump();
      expect(h.session.terminals, hasLength(1));
      expect(handle.hasSubscribers, isTrue);

      h.fake.drainSentMessages();
      final deleting = h.app.requestDeleteSession(
        sessionId: harnessSession,
        cwd: '/workspace',
      );
      await pump();
      final request = h.fake.sentMessages.whereType<JsonRpcRequest>().single;
      expect(request.method, sessionDeleteMethod);
      h.fake.emitInbound(
        JsonRpcMessage.response(id: request.id, result: const {}),
      );
      await deleting;
      await pump();

      expect(h.session.terminals, isEmpty);
      expect(handle.hasSubscribers, isFalse);
      final publications = h.published.length;
      handle.append('c\n');
      handle.exit(exitCode: 0);
      await pump();
      expect(h.published, hasLength(publications));
      expect(h.session.terminals, isEmpty);
    });

    test('session delete does not publish the deleted session on '
        'sessionChanges', () async {
      // Ревью (MINOR): удалённую сессию не публикуем — подписчик не должен
      // получить кадр сессии, которой больше нет (D6 публикации не требует);
      // запись `_sessions` при этом обновляется без эмиссии.
      final handle = ManualTerminalHandle();
      h = await TerminalHarness.start(
        runner: QueueTerminalRunner([handle]),
        interval: _hour,
        agentCapabilities: const AgentCapabilities(
          meta: {
            'codelab': {
              'sessionActions': {'version': 1},
            },
          },
        ),
      );
      await h.createTerminal(1);
      handle.append('a\n');
      await pump();
      expect(h.session.terminals, hasLength(1));

      h.fake.drainSentMessages();
      final published = h.published.length;
      final deleting = h.app.requestDeleteSession(
        sessionId: harnessSession,
        cwd: '/workspace',
      );
      await pump();
      final request = h.fake.sentMessages.whereType<JsonRpcRequest>().single;
      h.fake.emitInbound(
        JsonRpcMessage.response(id: request.id, result: const {}),
      );
      await deleting;
      await pump();

      expect(h.published, hasLength(published));
      expect(h.session.terminals, isEmpty);
    });
  });
}
