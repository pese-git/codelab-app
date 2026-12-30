import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../host/core_harness.dart';
import '../permissions/fake_gate.dart';
import '../session/recording_store.dart';
import '../support/models.dart';

MarkdownFile _agentFile(String name, {String? mode}) => MarkdownFile(
  path: '/home/.codelab/agents/$name.md',
  scope: ExtensionScope.user,
  body: 'Do the job.',
  bodyLine: 6,
  frontmatter: ConfigTree(
    kind: ConfigLayerKind.user,
    source: '/home/.codelab/agents/$name.md',
    values: {'name': name, 'description': 'The $name agent', 'mode': ?mode},
  ),
);

final class _Port implements ProjectFilesSource {
  _Port(this.agents);

  final List<MarkdownFile> agents;

  @override
  Future<ProjectFiles> load(ProjectFilesQuery query) async =>
      ProjectFiles(agents: agents);
}

/// Режим сессии в журнале при сбоях записи и при загрузке (agent-sessions
/// «Запись смены режима», agent-definitions «Восстановление агента при
/// загрузке»; design.md change `persist-mode-after-journal-failure`).
void main() {
  late MemorySessionStore store;
  late RecordingStore recording;
  late MemoryExecutionEnv env;

  setUp(() {
    store = MemorySessionStore();
    recording = RecordingStore(store);
  });

  CoreHarness build({
    String? agentMode = 'plan',
    List<Map<String, Object?>> steps = const [],
  }) => CoreHarness.build(
    baseEnv: env = MemoryExecutionEnv(cwd: '/proj'),
    narrow: noExec,
    gate: FakeGate(),
    sessions: recording,
    steps: steps,
    models: FixedModelCatalog([testModel]),
    projectFiles: _Port([_agentFile('planner', mode: agentMode)]),
  );

  Future<AgentSession> open(CoreHarness h) =>
      h.core.runtime.createSession(SessionSpec(cwd: '/proj'));

  Future<AgentSession> reload(SessionId id, {CoreHarness? h}) =>
      (h ?? build()).core.runtime.loadSession(id, const SessionHostPorts());

  List<Map<String, Object?>> records(SessionId id) => [
    for (final line in const LineSplitter().convert(store.textOf(id)!))
      jsonDecode(line) as Map<String, Object?>,
  ];

  List<Object?> modes(SessionId id) => [
    for (final r in records(id))
      if (r['type'] == 'mode_change') r['modeId'],
  ];

  int agentChoices(SessionId id) =>
      records(id).where((r) => r['optionId'] == 'agent').length;

  bool isMode(SessionRecord record) => record is ModeChangeRecord;

  group('after a turn broken by the journal (D1)', () {
    for (final (name, change) in [
      ('setMode', (AgentSession s) => s.setMode(ModeId.plan)),
      ('setAgent', (AgentSession s) => s.setAgent('planner')),
    ]) {
      test('$name survives loadSession', () async {
        final session = await open(build(steps: [textStep('x')]));
        recording.failNextAppends = 1;
        final turn = await session.prompt([const TextContent('go')]);
        expect(turn.reason, TurnEndReason.failed);

        await change(session);
        await session.close();

        expect(modes(session.id).last, 'plan');
        expect((await reload(session.id)).mode, ModeId.plan);
      });
    }
  });

  group('a failed write of the mode (D2, D3)', () {
    test('setMode: the mode applies, the event is published, the caller gets '
        'the error; a repeat writes the mode', () async {
      final h = build();
      final session = await open(h);
      final events = <AgentEvent>[];
      session.events.listen(events.add);
      recording.failWhen = isMode;

      await expectLater(session.setMode(ModeId.plan), throwsStateError);
      await pumpEventQueue();

      expect(session.mode, ModeId.plan);
      expect(events.whereType<ModeChanged>().single.mode, ModeId.plan);
      expect(h.logger.eventsOf('session.append.failed'), hasLength(1));

      recording.failWhen = null;
      await session.setMode(ModeId.plan);
      expect(modes(session.id).last, 'plan');
    });

    test('the running turn is not aborted', () async {
      final h = build(
        steps: [
          callStep('c1', 'read', {'path': 'none.txt'}),
          textStep('done'),
        ],
      );
      final session = await open(h);
      recording.failWhen = isMode;
      Future<void>? change;
      session.events.listen((event) {
        if (event is ToolCallStarted) {
          change = expectLater(session.setMode(ModeId.ask), throwsStateError);
        }
      });

      final turn = await session.prompt([const TextContent('go')]);

      expect(change, isNotNull);
      await change;
      expect(turn.reason, TurnEndReason.completed);
      expect(session.mode, ModeId.ask);
    });

    test('setAgent: a repeat writes only the missing mode', () async {
      final session = await open(build());
      recording.failWhen = isMode;

      await expectLater(session.setAgent('planner'), throwsStateError);
      expect(session.agent, 'planner');
      expect(session.mode, ModeId.plan);
      await expectLater(session.setAgent('planner'), throwsStateError);

      recording.failWhen = null;
      await session.setAgent('planner');
      expect(modes(session.id).last, 'plan');
      expect(agentChoices(session.id), 1);

      final before = records(session.id).length;
      await session.setAgent('planner');
      expect(records(session.id), hasLength(before), reason: 'already saved');
    });
  });

  group('the next change of the agent saves the lost mode (D3)', () {
    test(
      'an agent without a mode: the mode is written before the choice',
      () async {
        final session = await open(build(agentMode: null));
        recording.failWhen = isMode;
        await expectLater(session.setMode(ModeId.plan), throwsStateError);
        recording.failWhen = null;

        await session.setAgent('planner');
        await session.close();

        final types = [for (final r in records(session.id)) r['type']];
        expect(
          types.lastIndexOf('mode_change'),
          lessThan(types.lastIndexOf('config_change')),
        );
        final loaded = await reload(session.id, h: build(agentMode: null));
        expect(loaded.agent, 'planner');
        expect(loaded.mode, ModeId.plan);
        await loaded.setAgent('default');
        expect(loaded.mode, ModeId.plan, reason: 'the base is right too');
      },
    );

    test(
      'while the mode cannot be written the agent does not change',
      () async {
        final session = await open(build(agentMode: null));
        recording.failWhen = isMode;
        await expectLater(session.setMode(ModeId.plan), throwsStateError);

        await expectLater(session.setAgent('planner'), throwsStateError);

        expect(session.agent, 'default');
        expect(session.mode, ModeId.plan);
        expect(agentChoices(session.id), 0);
      },
    );
  });

  test('/mode with a failed write: the mode applies and is shown, the turn '
      'fails (D2)', () async {
    final session = await open(build());
    final events = <AgentEvent>[];
    session.events.listen(events.add);
    recording.failWhen = isMode;

    final result = await session.prompt([const TextContent('/mode plan')]);
    await pumpEventQueue();

    expect(result.reason, TurnEndReason.failed);
    expect(session.mode, ModeId.plan);
    expect(events.whereType<ModeChanged>().single.mode, ModeId.plan);
    expect(events.whereType<AgentError>(), hasLength(1));
    expect(events.whereType<MessageEnded>(), isEmpty);
  });

  group('loading a journal that lost the mode of the agent (D4)', () {
    /// Журнал, где выбор агента записан, а его режим — нет.
    Future<SessionId> lost({String agentMode = 'plan'}) async {
      final session = await open(build(agentMode: agentMode));
      recording.failWhen = isMode;
      await expectLater(session.setAgent('planner'), throwsStateError);
      recording.failWhen = null;
      await session.close();
      return session.id;
    }

    test(
      'the stricter mode of the definition applies and is written',
      () async {
        final id = await lost();
        final h = build(
          steps: [
            callStep('c1', 'write', {'path': 'a.txt', 'content': 'x'}),
            textStep('done'),
          ],
        );

        final loaded = await reload(id, h: h);

        expect(loaded.mode, ModeId.plan);
        expect(modes(id).last, 'plan');
        expect(h.logger.eventsOf('agent.mode.restored').single.fields, {
          'session_id': id.value,
          'agent': 'planner',
          'journal': 'standard',
          'mode': 'plan',
        });
        await loaded.prompt([const TextContent('go')]);
        expect(
          await env.readText('/proj/a.txt'),
          isA<Err<String, FileError>>(),
        );
        await loaded.setAgent('default');
        expect(loaded.mode, ModeId.standard, reason: 'the base is kept');
      },
    );

    test('a failed write during the load: the session opens in the strict '
        'mode, the next load repeats the rule', () async {
      final id = await lost();
      recording.failWhen = isMode;
      final first = await reload(id);
      expect(first.mode, ModeId.plan);
      await first.close();
      expect(modes(id), isEmpty);
      recording.failWhen = null;

      expect((await reload(id)).mode, ModeId.plan);
      expect(modes(id).last, 'plan');
    });

    test('a mode refused at the choice as softer than the config does not '
        'apply', () async {
      final session = await open(build(agentMode: 'accept-edits'));
      await session.setMode(ModeId.bypass);
      await session.setAgent('planner');
      expect(session.mode, ModeId.bypass);
      await session.close();
      final h = build(agentMode: 'accept-edits');

      final loaded = await reload(session.id, h: h);

      expect(loaded.mode, ModeId.bypass);
      expect(h.logger.eventsOf('agent.mode.restored'), isEmpty);
    });

    test('the mode set by the user after the agent stays', () async {
      final session = await open(build());
      await session.setAgent('planner');
      await session.setMode(ModeId.standard);
      await session.close();
      final h = build();

      final loaded = await reload(session.id, h: h);

      expect(loaded.mode, ModeId.standard);
      expect(h.logger.eventsOf('agent.mode.restored'), isEmpty);
    });

    test('a softer mode of the definition does not apply', () async {
      final session = await open(build(agentMode: 'ask'));
      await session.setMode(ModeId.ask);
      await session.setAgent('planner');
      await session.close();
      final h = build(agentMode: 'standard');

      final loaded = await reload(session.id, h: h);

      expect(loaded.mode, ModeId.ask);
      expect(h.logger.eventsOf('agent.mode.restored'), isEmpty);
    });
  });
}
