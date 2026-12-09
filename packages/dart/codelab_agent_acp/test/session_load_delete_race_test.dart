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
    expect(h!.store.inner.textOf(SessionId(ulid)), isNull);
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
    List<McpServerConfig> mcpServers = const [],
  }) async {
    final session = await inner.loadSession(
      id,
      ports,
      model: model,
      cwd: cwd,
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
