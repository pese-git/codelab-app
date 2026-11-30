import 'dart:convert';
import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/llm/providers/openai_compatible.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../support/call_sequence.dart';
import 'loop_harness.dart';

void main() {
  test('a pairing 400 is retried once with a rebuilt payload (D8)', () async {
    late final CallSequence calls;
    final h = await LoopHarness.create(
      stream: (model, context, {cancel}) =>
          calls(model, context, cancel: cancel),
    );
    calls = CallSequence(h.clock, [
      (state) => state
        ..start()
        ..fail(
          LlmErrorClass.badRequest,
          'messages.2: tool_use ids were found without tool_result blocks',
        ),
      answer('ok'),
    ]);

    final added = await h.run([user('go')]);

    expect(calls.calls, 2);
    expect(h.trace.where((t) => t == 'ModelRequested'), hasLength(2));
    expect(h.trace.where((t) => t.startsWith('StepStarted')), [
      'StepStarted(0)',
    ]);
    expect(h.trace, isNot(contains(startsWith('AgentError'))));
    expect(
      added.whereType<AssistantMessage>().single.stopReason,
      StopReason.stop,
    );
    expect(h.trace.last, 'TurnEnded(completed)');
  });

  test('a second pairing 400 is an ordinary failure', () async {
    late final CallSequence calls;
    final h = await LoopHarness.create(
      stream: (model, context, {cancel}) =>
          calls(model, context, cancel: cancel),
    );
    void fail(state) => state
      ..start()
      ..fail(LlmErrorClass.badRequest, 'invalid tool_call_id');
    calls = CallSequence(h.clock, [fail, fail]);

    await h.run([user('go')]);

    expect(calls.calls, 2);
    expect(h.trace.last, 'TurnEnded(failed)');
    expect(h.trace, contains('AgentError(provider badRequest)'));
  });

  test('a badRequest about something else is not retried', () async {
    late final CallSequence calls;
    final h = await LoopHarness.create(
      stream: (model, context, {cancel}) =>
          calls(model, context, cancel: cancel),
    );
    calls = CallSequence(h.clock, [failBefore(LlmErrorClass.badRequest)]);

    await h.run([user('go')]);

    expect(calls.calls, 1);
    expect(h.trace.last, 'TurnEnded(failed)');
  });
  test(
    'a 400 of OpenRouter with a tool_use reason is repaired once (D9)',
    () async {
      var requests = 0;
      final client = MockClient.streaming((request, stream) async {
        await stream.drain<void>();
        requests++;
        if (requests == 1) {
          return http.StreamedResponse(
            Stream.value(
              utf8.encode(
                jsonEncode({
                  'error': {
                    'code': 400,
                    'message': 'Provider returned error',
                    'metadata': {
                      'provider_name': 'Anthropic',
                      'raw': jsonEncode({
                        'error': {
                          'message':
                              'messages.2: tool_use ids were found without '
                              'tool_result blocks',
                        },
                      }),
                    },
                  },
                }),
              ),
            ),
            400,
            headers: const {'content-type': 'application/json'},
          );
        }
        return http.StreamedResponse(
          Stream.value(
            utf8.encode(
              'data: {"choices":[{"index":0,"delta":{"content":"ok"},'
              '"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
            ),
          ),
          200,
          headers: const {'content-type': 'text/event-stream'},
        );
      });
      late final CoreLlmServices services;
      final h = await LoopHarness.create(
        stream: (model, context, {cancel}) => openAiCompatibleStreamFunction(
          ProviderConfig(
            name: 'openrouter',
            api: ProviderApi.openaiChat,
            baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
          ),
          services,
        )(model, context, cancel: cancel),
      );
      services = CoreLlmServices(
        httpClient: client,
        clock: h.clock,
        random: Random(1),
        logger: RecordingLogger(),
      );

      await h.run([user('go')]);

      expect(requests, 2);
      expect(h.trace, isNot(contains(startsWith('AgentError'))));
      expect(h.trace.last, 'TurnEnded(completed)');
    },
  );
}
