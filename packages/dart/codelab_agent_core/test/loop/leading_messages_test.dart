import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/loop/agent.dart';
import 'package:test/test.dart';

import 'loop_harness.dart';

/// `Agent.prompt(leading:)` (design.md change `add-background-jobs`, D8):
/// служебные сообщения встают в транскрипт хода перед словами пользователя,
/// каждое со своим `origin`, и не входят в `TurnStarted.input`.
void main() {
  test('leading goes before the prompts with its own origin and is not in '
      'TurnStarted.input', () async {
    final h = await LoopHarness.create(llm: script([textStep('ok')]));
    final agent = Agent(config: h.config(), systemPrompt: '', tools: h.tools);
    final events = <AgentEvent>[];
    agent.subscribe(events.add);
    final notice = user('job finished');
    final words = user('next');

    await agent.prompt(
      [words],
      leading: [(notice, const JobNoticeOrigin('job_1'))],
    );

    expect(agent.messages.take(2), [notice, words]);
    final started = events.whereType<MessageStarted>().toList();
    expect(started[0].message, notice);
    expect(started[0].origin, isA<JobNoticeOrigin>());
    expect((started[0].origin! as JobNoticeOrigin).jobId, 'job_1');
    expect(started[1].message, words);
    expect(started[1].origin, isNull);
    final turn = events.whereType<TurnStarted>().single;
    expect(turn.input, [words]);
  });
}
