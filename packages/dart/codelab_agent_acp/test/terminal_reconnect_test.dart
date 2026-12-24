import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart' as acp;
import 'package:codelab_agent_acp/src/connection/client_requests.dart';
import 'package:codelab_agent_acp/src/session_bridge.dart';
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/client_channel.dart';
import 'support/fake_bridge_session.dart';
import 'support/server_harness.dart';

/// Терминал прежнего соединения не показывается клиенту, подхватившему сессию
/// (change `handle-late-terminal-create`, D12; `13-acp-adapter.md` §13.9).
///
/// Почему: `terminalId` выдаёт клиент, и у нового клиента такого терминала нет
/// или под этим id идёт другая команда (`term_1` у обоих).
void main() {
  const capabilities = {
    'fs': {'readTextFile': true, 'writeTextFile': true},
    'terminal': true,
  };

  Future<void> settle() async {
    for (var i = 0; i < 5; i++) {
      await pumpEventQueue();
    }
  }

  group('мост', () {
    const root = SessionId('sess_fake');
    late ClientChannel first;
    late ClientChannel second;
    late FakeBridgeSession session;
    late SessionBridge bridge;

    /// Кадры вызовов, полученные вторым соединением.
    late List<Map<String, Object?>> received;

    const consent = acp.ClientCapabilities(
      terminal: true,
      meta: {
        'codelab': {
          'subagentToolCalls': {'version': 1},
        },
      },
    );

    void takeOver(
      ClientRequests requests, {
      List<Map<String, Object?>>? into,
    }) => bridge.reattach(
      owner: Object(),
      requests: requests,
      capabilities: consent,
      sink: (n) {
        final update = n.update.toJson();
        if (update.containsKey('toolCallId')) {
          (into ?? received).add(update);
        }
      },
      usageSink: (_) {},
    );

    setUp(() async {
      first = await ClientChannel.open();
      second = await ClientChannel.open();
      received = [];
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
      await settle();
    });

    tearDown(() async {
      session.promptGate!.complete();
      await settle();
      await session.dispose();
    });

    ToolCallStarted started(String id, {String tool = 'exec'}) =>
        ToolCallStarted(
          root,
          toolCallId: id,
          tool: tool,
          kind: ToolKind.execute,
          title: tool,
          input: const {},
        );

    ToolCallProgress progress(
      String id, [
      List<ToolCallContent> content = const [ToolCallTerminal('term_1')],
    ]) => ToolCallProgress(root, toolCallId: id, content: content);

    void reconnect() {
      bridge.detach(const Duration(seconds: 30));
      takeOver(second.requests);
    }

    test(
      'повтор id до доставки старого прогресса разделяет показ и ожидания',
      () async {
        final old = bridge.terminalCreated('term_1', first.requests);
        final shown = bridge.terminalShown(old);
        reconnect();
        final current = bridge.terminalCreated('term_1', second.requests);
        var released = false;
        final next = bridge.terminalShown(current).then((_) {
          released = true;
        });
        session.emit(progress('call_1', [ToolCallTerminal(old)]));
        await shown;
        expect(received.single, isNot(contains('content')));
        expect(released, isFalse);
        session.emit(progress('call_2', [ToolCallTerminal(current)]));
        await next;
        expect(received.last['content'], [
          {'type': 'terminal', 'terminalId': 'term_1'},
        ]);
      },
    );

    test('терминал текущего соединения показывается', () async {
      reconnect();
      final key = bridge.terminalCreated('term_1', second.requests);
      session.emit(progress('call_1', [ToolCallTerminal(key)]));

      expect(received.single['content'], [
        {'type': 'terminal', 'terminalId': 'term_1'},
      ]);
    });

    test('создатель терминала неизвестен: терминал не показывается', () async {
      final sent = <Map<String, Object?>>[];
      final strict = SessionBridge(
        owner: Object(),
        sink: (n) => sent.add(n.update.toJson()),
        usageSink: (_) {},
        link: second.link,
        clock: second.clock,
        logger: second.logger,
        clientEnv: second.env(),
      )..attach(session);
      final key = strict.terminalCreated('term_2', second.requests);
      session
        ..emit(progress('call_1'))
        ..emit(progress('call_2', [ToolCallTerminal(key)]));

      expect(sent.first, isNot(contains('content')));
      expect(sent.last['content'], hasLength(1));
    });

    test('терминал прежнего: уходит только статус, ожидающий exec '
        'отпускается', () async {
      final key = bridge.terminalCreated('term_1', first.requests);
      final shown = bridge.terminalShown(key);
      reconnect();
      session.emit(progress('call_1', [ToolCallTerminal(key)]));

      expect(received.single['status'], 'in_progress');
      expect(received.single, isNot(contains('content')));
      await shown;
    });

    test('остальное содержимое кадра остаётся', () async {
      final key = bridge.terminalCreated('term_1', first.requests);
      reconnect();
      session.emit(
        progress('call_1', [
          ToolCallTerminal(key),
          const ToolCallBlock(TextContent('note')),
        ]),
      );

      expect(received.single['content'], hasLength(1));
      expect('${received.single}', isNot(contains('term_1')));
    });

    test('финальный кадр фоновой команды не повторяет терминал прежнего '
        'соединения, даже если новое выдало тот же id', () async {
      final key = bridge.terminalCreated('term_1', first.requests);
      session
        ..emit(started('call_1'))
        ..emit(progress('call_1', [ToolCallTerminal(key)]))
        ..emit(
          JobStarted(
            root,
            job: JobSnapshot(
              id: 'job_1',
              toolCallId: 'call_1',
              command: 'sleep 60',
              cwd: '/work',
              pid: null,
              trust: ContentTrust.untrusted,
              state: JobState.running,
              startedAt: DateTime.utc(2026),
              outputBytes: 0,
            ),
            maxDuration: const Duration(minutes: 1),
          ),
        );
      reconnect();
      bridge.terminalCreated('term_1', second.requests);
      session.emit(
        ToolCallFinished(
          root,
          toolCallId: 'call_1',
          outcome: ToolOutcome.completed,
          content: const [TextContent('started')],
        ),
      );

      expect(received.single['status'], 'completed');
      expect('${received.single}', isNot(contains('term_1')));
    });

    test('вызов потомка: терминал прежнего соединения не показывается', () {
      SubagentActivity child(AgentEvent event) => SubagentActivity(
        root,
        subagentId: 'sub_1',
        parentToolCallId: 'call_1',
        path: const [],
        depth: 1,
        event: event,
      );
      final key = bridge.terminalCreated('term_1', first.requests);
      session
        ..emit(started('call_1', tool: 'agent'))
        ..emit(child(started('call_2')));
      reconnect();
      session.emit(child(progress('call_2', [ToolCallTerminal(key)])));

      expect(received.single['toolCallId'], 'call_1/call_2');
      expect(received.single['status'], 'in_progress');
      expect(received.single, isNot(contains('content')));
    });

    for (final failedLoad in [false, true]) {
      test(
        'held background result respects new capabilities (failed load: $failedLoad)',
        () async {
          final gate = Completer<void>();
          session.replayTreeGates.add(gate);
          bridge.detach(const Duration(seconds: 30));
          bridge.reattach(
            owner: Object(),
            requests: second.requests,
            capabilities: const acp.ClientCapabilities(
              terminal: true,
              meta: {
                'codelab': {
                  'subagentToolCalls': {'version': 1},
                  'background': {'version': 1},
                },
              },
            ),
            sink: (_) {},
            usageSink: (_) {},
          );
          final old = bridge.replayInto((_) {});
          session
            ..emit(started('call_1'))
            ..emit(
              JobStarted(
                root,
                job: JobSnapshot(
                  id: 'job_1',
                  toolCallId: 'call_1',
                  command: 'echo safe',
                  cwd: '/work',
                  pid: null,
                  trust: ContentTrust.untrusted,
                  state: JobState.running,
                  startedAt: DateTime.utc(2026),
                  outputBytes: 0,
                ),
                maxDuration: const Duration(minutes: 1),
              ),
            )
            ..emit(
              ToolCallFinished(
                root,
                toolCallId: 'call_1',
                outcome: ToolOutcome.completed,
                content: const [TextContent('started')],
              ),
            );
          bridge.detach(const Duration(seconds: 30));
          final third = await ClientChannel.open();
          takeOver(third.requests);
          if (failedLoad) {
            session.replayTreeError = StateError('journal unavailable');
            await expectLater(bridge.replayInto((_) {}), throwsStateError);
            session.replayTreeError = null;
          } else {
            await bridge.replayInto((u) {
              final frame = u.toJson();
              if (frame.containsKey('toolCallId')) received.add(frame);
            });
          }
          gate.complete();
          await old;
          for (final frame in received) {
            expect(frame.toString(), isNot(contains('background:')));
          }
          expect(received.last['status'], 'completed');
          if (!failedLoad) expect(received, hasLength(1));
        },
      );
    }

    test('progress before and after the snapshot keeps its text', () async {
      final gates = [Completer<void>(), Completer<void>()];
      session.replayTreeGates.addAll(gates);
      reconnect();
      final stale = bridge.replayInto((_) {});
      session
        ..emit(started('call_1'))
        ..emit(
          progress('call_1', const [ToolCallBlock(TextContent('before'))]),
        );
      bridge.detach(const Duration(seconds: 30));
      final next = await ClientChannel.open();
      takeOver(next.requests);
      final replay = bridge.replayInto((u) {
        if (u.toJson().containsKey('toolCallId')) received.add(u.toJson());
      });
      session.emit(
        progress('call_1', const [ToolCallBlock(TextContent('after'))]),
      );
      gates.last.complete();
      await replay;
      gates.first.complete();
      await stale;
      expect(received.map((u) => u['sessionUpdate']), [
        'tool_call',
        'tool_call_update',
        'tool_call_update',
      ]);
      expect(received[1].toString(), contains('before'));
      expect(received[2].toString(), contains('after'));
    });

    // В снимке уже есть объявление и статус вызова. Считаем вместе
    // кадры реплея и живой очереди нового соединения.
    test('кадры, придержанные реплеем закрытого соединения, доходят до '
        'следующего без терминала', () async {
      final gates = [Completer<void>(), Completer<void>()];
      session.replayTreeGates.addAll(gates);
      reconnect();
      final replay = bridge.replayInto((_) {});
      await settle();
      final key = bridge.terminalCreated('term_1', second.requests);
      session
        ..emit(started('call_1'))
        ..emit(progress('call_1', [ToolCallTerminal(key)]));

      bridge.detach(const Duration(seconds: 30));
      final third = await ClientChannel.open();
      final last = <Map<String, Object?>>[];
      takeOver(third.requests, into: last);
      final next = bridge.replayInto((update) {
        final frame = update.toJson();
        if (frame.containsKey('toolCallId')) last.add(frame);
      });
      for (final gate in gates) {
        gate.complete();
      }
      await Future.wait([replay, next]);
      await settle();

      expect(last.map((u) => u['sessionUpdate']), ['tool_call']);
      expect(last.last['status'], 'in_progress');
      expect(last.last, isNot(contains('content')));
    });
  });

  // Окно — микрозадачи между ответом `terminal/create` и кадром вызова,
  // поэтому сдвиги разрыва и загрузки перебираются. Если число микрозадач на
  // пути изменится, перебор может в окно не попасть: само правило держат тесты
  // моста выше, этот проверяет сборку сервера.
  for (final background in [false, true]) {
    test('сервер: session/load сразу после terminal/create, '
        '${background ? 'фоновая' : 'обычная'} команда', () async {
      final leaked = <(int, int)>[];
      var reconnected = 0;
      for (var close = 0; close < 8; close++) {
        for (var shift = 0; shift < 10; shift++) {
          final h = await ServerHarness.start(
            steps: [
              {
                'reply': [
                  {
                    'toolCall': {
                      'id': 'call_1',
                      'name': 'exec',
                      'arguments': {
                        'command': 'sleep 60',
                        if (background) 'run_in_background': true,
                      },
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
          await h.initialize(clientCapabilities: capabilities);
          h.client.handlers['session/request_permission'] = (_) => {
            'outcome': {'outcome': 'selected', 'optionId': 'allow_once'},
          };
          final sessionId = await h.newSession();
          h.prompt(sessionId, 'Sleep').ignore();
          late final acp.JsonRpcRequest create;
          while (true) {
            final frame = await h.client.next();
            if (frame case acp.JsonRpcRequest(method: 'terminal/create')) {
              create = frame;
              break;
            }
          }
          final other = await h.connect(clientCapabilities: capabilities);

          unawaited(h.client.respond(create, {'terminalId': 'term_1'}));
          for (var i = 0; i < close; i++) {
            await Future<void>.value();
          }
          unawaited(h.client.transport.close());
          for (var i = 0; i < shift; i++) {
            await Future<void>.value();
          }
          await other.request('session/load', {
            'sessionId': sessionId,
            'cwd': '/work/demo',
            'mcpServers': <Object?>[],
          });
          await settle();
          if (h.logger.eventsOf('acp.session.reconnected').isNotEmpty) {
            reconnected++;
          }
          if (other.received.any((f) => '$f'.contains('term_1'))) {
            leaked.add((close, shift));
          }
          await h.dispose();
        }
      }
      expect(reconnected, greaterThan(0));
      expect(leaked, isEmpty);
    });
  }
}
