import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../permissions/fake_gate.dart';

/// Встроенная команда `/rename <title>` — внутрисессионный ярлык к той же
/// операции, что `AgentRuntime.renameSession` (agent-slash-commands «Команда
/// /rename»; design.md change `add-session-management-actions`, D1).
void main() {
  late MemorySessionStore store;
  late CoreHarness h;
  late AgentSession session;
  late List<AgentEvent> events;

  setUp(() async {
    store = MemorySessionStore();
    h = CoreHarness.build(
      baseEnv: MemoryExecutionEnv(cwd: '/proj'),
      narrow: noExec,
      gate: FakeGate(),
      sessions: store,
      steps: [textStep('Done.')],
    );
    session = await h.core.runtime.createSession(SessionSpec(cwd: '/proj'));
    events = [];
    session.events.listen(events.add);
  });

  List<Map<String, Object?>> records() => [
    for (final line in const LineSplitter().convert(store.textOf(session.id)!))
      jsonDecode(line) as Map<String, Object?>,
  ];

  String answer() =>
      events.whereType<MessageDelta>().map((e) => e.delta).join();

  test(
    'сценарий «Переименование командой»: без модели, запись session_info '
    'source user, событие, ответ; сама команда в журнал не пишется',
    () async {
      final result = await session.prompt(const [
        TextContent('/rename Release prep'),
      ]);
      await pumpEventQueue();

      expect(result.reason, TurnEndReason.completed);
      expect(h.requestedModels, isEmpty, reason: 'модель не вызывалась');
      expect(answer(), 'Renamed to "Release prep".');
      final changed = events.whereType<SessionTitleChanged>().single;
      expect(changed.title, 'Release prep');
      expect(changed.source, TitleSource.user);
      final types = [for (final r in records()) r['type']];
      expect(types, [
        'session',
        'model_change',
        'session_info',
      ], reason: 'ни промпта, ни ответа');
      expect(records().last['source'], 'user');
      expect(records().last['title'], 'Release prep');
    },
  );

  test('заголовок нормализуется и в ответе, и в записи', () async {
    await session.prompt(const [TextContent('/rename   a   b\t c  ')]);

    expect(answer(), 'Renamed to "a b c".');
    expect(records().last['title'], 'a b c');
  });

  test(
    'сценарий «Пустой заголовок команды»: Usage, журнал не меняется',
    () async {
      final before = store.textOf(session.id);

      await session.prompt(const [TextContent('/rename')]);
      await session.prompt(const [TextContent('/rename    ')]);

      expect(answer(), 'Usage: /rename <title>Usage: /rename <title>');
      expect(store.textOf(session.id), before);
      expect(events.whereType<SessionTitleChanged>(), isEmpty);
    },
  );

  test('сценарий «Пользовательский заголовок переживает авто-заголовок»: '
      'после /rename первый ход модели автозаголовок не пишет', () async {
    await session.prompt(const [TextContent('/rename Release prep')]);

    await session.prompt(const [TextContent('Почини тест парсера')]);
    await pumpEventQueue();

    final infos = [
      for (final r in records())
        if (r['type'] == 'session_info') r['source'],
    ];
    expect(infos, ['user']);
    expect(
      (await h.core.runtime.listSessions()).items.single.title,
      'Release prep',
    );
  });

  test(
    'лог: command.builtin с именем и подкомандой, без текста заголовка',
    () async {
      await session.prompt(const [TextContent('/rename Secret-title-123')]);

      expect(h.logger.eventsOf('command.builtin').single.fields, {
        'session_id': session.id.value,
        'name': 'rename',
        'subcommand': 'set',
      });
      expect(
        [for (final r in h.logger.records) r.toString()].join('\n'),
        isNot(contains('Secret-title-123')),
      );
    },
  );
}
