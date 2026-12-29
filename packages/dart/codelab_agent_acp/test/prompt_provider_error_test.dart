import 'dart:convert';
import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'support/server_harness.dart';

/// agent-llm «Классификация ошибок провайдера» (design.md change
/// `log-provider-error-body`, D9, задача 2.4): причина вышестоящего
/// провайдера доходит до `data.codelab.message` ответа `session/prompt`, а
/// форма кадра не меняется (`agent-core-architecture` §13.8, ACP-2).
void main() {
  late ServerHarness h;

  tearDown(() => h.dispose());

  test(
    '-32603: message с причиной, остальные поля data.codelab прежние',
    () async {
      h = await ServerHarness.start(
        provider: (clock, logger) => createStreamFunction(
          ProviderConfig(
            name: 'openrouter',
            api: ProviderApi.openaiChat,
            baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
          ),
          CoreLlmServices(
            httpClient: MockClient.streaming((request, stream) async {
              await stream.drain<void>();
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
                              'message': 'bad tool input',
                              'param': 'PARAM-MARKER-5c1e',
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
            }),
            clock: clock,
            random: Random(1),
            logger: logger,
          ),
        ),
      );
      await h.initialize();
      final sessionId = await h.newSession();

      final response = await h.prompt(sessionId, 'x');

      expect(response.result, isNull);
      expect(response.errorCode, -32603);
      final codelab =
          (response.error!.data! as Map<String, Object?>)['codelab']!
              as Map<String, Object?>;
      expect(codelab.keys.toSet(), {'errorClass', 'message', 'retryable'});
      expect(codelab['errorClass'], 'badRequest');
      expect(codelab['retryable'], false);
      expect(
        codelab['message'],
        contains('(upstream: Anthropic): bad tool input'),
      );
      expect(codelab['message'], isNot(contains('PARAM-MARKER-5c1e')));
    },
  );
}
