import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// Гонка `session/load` и `_codelab/session/delete` (DEL-2; design.md change
/// `add-session-management-actions`, D5).
///
/// Почему отдельный файл: окно гонки — между возвратом `runtime.loadSession`
/// и регистрацией моста в реестре сервера; его не получить сценарием через
/// провод, поэтому тест вклинивает удаление ровно в этот момент рантайм-прокси.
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
