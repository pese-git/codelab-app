import 'package:test/test.dart';

import 'loop_harness.dart';

/// `LlmContext.logFields` цикла (design.md change `log-provider-error-body`,
/// D6): запись адаптера об ошибке провайдера должна знать сессию и шаг.
void main() {
  test('запрос шага несёт session_id и номер шага', () async {
    final h = await LoopHarness.create(
      llm: script([
        callStep([('c1', 'missing', const <String, Object?>{})]),
        textStep('done'),
      ]),
    );

    await h.run([user('go')]);

    final requests = h.scripted!.requests;
    expect(requests, hasLength(2));
    expect(requests[0].logFields, {'session_id': session.value, 'step': 0});
    expect(requests[1].logFields, {'session_id': session.value, 'step': 1});
  });
}
