import 'dart:async';

import 'package:codelab_acp_protocol/codelab_acp_protocol.dart'
    show JsonRpcResponse;
import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:test/test.dart';

import 'support/background_support.dart' show textStep;
import 'support/server_harness.dart';

/// Гонки `session/load` и `session/prompt` с `_codelab/session/delete`
/// (DEL-2; design.md change `add-session-management-actions`, D5).
///
/// Почему отдельный файл: все окна узкие, и их держит сам тест. Окно между
/// возвратом `runtime.loadSession` и регистрацией моста сценарием через
/// провод не получить, поэтому удаление вклинивает рантайм-прокси; ожидание
/// замены MCP-серверов и фонового сжатия держат `Completer`-ы.
void main() {
  ServerHarness? h;

  tearDown(() async => h?.dispose());

  const ulid = '01JB8Q2W6R9T3M5K7N1P4X8Z0C';
  const cwd = '/work/demo';

  test('удаление между loadSession и регистрацией моста: -32002, мост не '
      'остаётся в реестре, повторный load тоже -32002', () async {
    h = await ServerHarness.start(
      wrapRuntime: (inner) => _DeleteAfterLoadRuntime(inner, cwd),
    );
    await h!.initialize();
    await h!.store.create(
      SessionHeader(
        id: SessionId(ulid),
        cwd: cwd,
        created: DateTime.utc(2026, 10, 25, 10),
        agent: const AgentInfo(name: 'codelab-agent', version: '0.1.0'),
      ),
    );

    final first = await h!.client.request('session/load', {
      'sessionId': ulid,
      'cwd': cwd,
      'mcpServers': <Object?>[],
    });
    final second = await h!.client.request('session/load', {
      'sessionId': ulid,
      'cwd': cwd,
      'mcpServers': <Object?>[],
    });

    expect(first.errorCode, -32002);
    // Мост закрытой сессии не зарегистрирован: повтор идёт в рантайм и
    // получает «не найдено», а не переподключение к мёртвой сессии.
    expect(second.errorCode, -32002);
    expect(h!.logger.eventsOf('acp.session.execution'), isEmpty);
    expect(h!.store.inner.textOf(SessionId(ulid)), isNull);
  });

  test('удаление во время замены MCP-серверов при реаттаче: load отвечает '
      '-32002, журнал стёрт, prompt тоже -32002', () async {
    final spy = SpyMcpConnector();
    h = await ServerHarness.start(mcp: (_) => spy);
    // Расширение `_codelab/session/delete` требует согласования
    // `sessionActions` (D2); соединение удаления его заявляет.
    await h!.initialize(
      clientCapabilities: {
        'fs': {'readTextFile': true, 'writeTextFile': true},
        'terminal': true,
        '_meta': {
          'codelab': {
            'sessionActions': {'version': 1},
          },
        },
      },
    );
    // Сессия с MCP-сервером: без него замена набора не ждёт `replaceGate`.
    final created = await h!.client.request('session/new', {
      'cwd': cwd,
      'mcpServers': [
        {
          'name': 'a',
          'command': 'mcp-a',
          'args': <Object?>[],
          'env': <Object?>[],
        },
      ],
    });
    await h!.client.next();
    final sessionId = created.resultMap['sessionId']! as String;
    final other = await h!.connect();

    // Реаттач простаивающей сессии зависает на `setMcpServers`: мост уже
    // зарегистрирован, а `session/load` ещё не ответил.
    spy.replaceGate = Completer<void>();
    final slowLoad = other.request('session/load', {
      'sessionId': sessionId,
      'cwd': cwd,
      'mcpServers': [
        {
          'name': 'b',
          'command': 'mcp-b',
          'args': <Object?>[],
          'env': <Object?>[],
        },
      ],
    });
    await pumpEventQueue();

    // Закрытие сессии ждёт идущую замену набора, поэтому удаление
    // завершится только после отпускания затвора.
    final deleting = h!.client.request('_codelab/session/delete', {
      'sessionId': sessionId,
      'cwd': cwd,
    });
    await pumpEventQueue();
    spy.replaceGate!.complete();

    expect((await deleting).error, isNull);
    final loaded = await slowLoad;
    expect(loaded.errorCode, -32002);
    expect(h!.store.inner.textOf(SessionId(sessionId)), isNull);
    final prompt = await h!.prompt(sessionId, 'hi');
    expect(prompt.errorCode, -32002);
  });

  group('session/prompt ждёт фоновое сжатие', () {
    late ScriptedStreamFunction model;
    late Completer<void> summaryGate;
    late String sessionId;

    /// Два хода, после второго запрос резюме висит до [summaryGate]; третий
    /// `session/prompt` ждёт его и ещё не начал ход.
    Future<Future<JsonRpcResponse>> waitingPrompt() async {
      summaryGate = Completer<void>();
      h = await ServerHarness.start(
        defaultModel: ModelRef(
          provider: 'scripted',
          id: 'small',
          api: ProviderApi.openaiChat,
          baseUrl: Uri.parse('http://localhost:8080/v1'),
          contextWindow: 16384,
          maxOutputTokens: 4096,
        ),
        provider: (clock, logger) {
          model = ScriptedStreamFunction.fromJson({
            'steps': [
              textStep('a' * 8000),
              textStep('b' * 36000),
              textStep('## Open user requests\n- none'),
              textStep('third answer'),
            ],
          }, clock: clock);
          return (model_, context, {cancel}) {
            final inner = model.call(model_, context, cancel: cancel);
            if (!(context.cacheKey ?? '').endsWith(':summary')) {
              return inner;
            }
            final out = AssistantMessageEventStream();
            unawaited(
              summaryGate.future
                  .then((_) => inner.forEach(out.push))
                  .whenComplete(out.end),
            );
            return out;
          };
        },
      );
      await h!.initialize(
        clientCapabilities: {
          '_meta': {
            'codelab': {
              'sessionActions': {'version': 1},
            },
          },
        },
      );
      sessionId = await h!.newSession(cwd: cwd);
      await h!.prompt(sessionId, 'first');
      await h!.prompt(sessionId, 'second');
      await pumpEventQueue();
      expect(model.requests, hasLength(3), reason: 'резюме запрошено');
      final third = h!.prompt(sessionId, 'third');
      await pumpEventQueue();
      return third;
    }

    Future<JsonRpcResponse> delete() => h!.client.request(
      '_codelab/session/delete',
      {'sessionId': sessionId, 'cwd': cwd},
    );

    test('удаление: prompt получает -32002, модель больше не вызывается, '
        'сбоя в логе нет', () async {
      final third = await waitingPrompt();
      final deleting = delete();
      await pumpEventQueue();
      summaryGate.complete();

      expect((await deleting).errorCode, isNull);
      expect((await third).errorCode, -32002);
      await pumpEventQueue();
      expect(model.requests, hasLength(3));
      expect(h!.store.inner.textOf(SessionId(sessionId)), isNull);
      expect(h!.logger.eventsOf('acp.turn.failed'), isEmpty);
      expect(
        h!.logger.eventsOf('acp.prompt.rejected').single.fields['reason'],
        'sessionClosed',
      );
      expect((await h!.prompt(sessionId, 'fourth')).errorCode, -32002);
    });

    test(
      'session/cancel, затем удаление: stopReason cancelled (ACP-5)',
      () async {
        final third = await waitingPrompt();
        await h!.client.notify('session/cancel', {'sessionId': sessionId});
        await pumpEventQueue();
        final deleting = delete();
        await pumpEventQueue();
        summaryGate.complete();

        expect((await deleting).errorCode, isNull);
        expect((await third).resultMap['stopReason'], 'cancelled');
        expect(model.requests, hasLength(3));
      },
    );

    test('остановка сервера: stopReason cancelled (ACP-5)', () async {
      final third = await waitingPrompt();
      final stopping = h!.server.shutdown(grace: Duration.zero);
      await pumpEventQueue();
      summaryGate.complete();

      expect((await third).resultMap['stopReason'], 'cancelled');
      await stopping;
      expect(model.requests, hasLength(3));
    });
  });
}

/// Рантайм-прокси: сразу после `loadSession` удаляет сессию так, как это
/// сделал бы `_codelab/session/delete` из другого соединения.
final class _DeleteAfterLoadRuntime implements AgentRuntime {
  _DeleteAfterLoadRuntime(this.inner, this.cwd);

  final AgentRuntime inner;
  final String cwd;
  var _armed = true;

  @override
  Future<AgentSession> loadSession(
    SessionId id,
    SessionHostPorts ports, {
    ModelRef? model,
    String? cwd,
    Future<bool> Function(String journalCwd)? admitJournalCwd,
    List<McpServerConfig> mcpServers = const [],
  }) async {
    final session = await inner.loadSession(
      id,
      ports,
      model: model,
      cwd: cwd,
      admitJournalCwd: admitJournalCwd,
      mcpServers: mcpServers,
    );
    if (_armed) {
      _armed = false;
      await inner.deleteSession(this.cwd, id);
    }
    return session;
  }

  @override
  SubagentsInfo? get subagents => inner.subagents;

  @override
  Future<void> dispose() => inner.dispose();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
