import 'dart:convert';
import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/llm/providers/openai_compatible.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

/// Сквозная проверка agent-llm «Полное тело не попадает в журнал и ACP»
/// (design.md change `log-provider-error-body`, D1, D9): ход `AgentRuntime`
/// на ответе `400` шлюза. Видимая причина (`bad tool input`) доходит до
/// `AgentError` и журнала сессии, а остальное тело — только в запись лога
/// `llm.provider_error.body` режима диагностики.
void main() {
  const marker = 'PARAM-MARKER-5c1e';

  test('маркер тела есть только в llm.provider_error.body', () async {
    final clock = FakeClock();
    final logger = RecordingLogger();
    final requestBodies = <String>[];
    final client = MockClient.streaming((request, stream) async {
      requestBodies.add(await utf8.decodeStream(stream));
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
                    'error': {'message': 'bad tool input', 'param': marker},
                  }),
                },
              },
            }),
          ),
        ),
        400,
        headers: const {'content-type': 'application/json'},
      );
    });
    final model = ModelRef(
      provider: 'openrouter',
      id: 'm',
      api: ProviderApi.openaiChat,
      baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
      contextWindow: 32768,
      maxOutputTokens: 4096,
    );
    final stream = openAiCompatibleStreamFunction(
      ProviderConfig(
        name: 'openrouter',
        api: ProviderApi.openaiChat,
        baseUrl: model.baseUrl,
      ),
      CoreLlmServices(
        httpClient: client,
        clock: clock,
        random: Random(1),
        logger: logger,
        logProviderErrorBodies: true,
      ),
    );
    final store = MemorySessionStore();
    final env = MemoryExecutionEnv(cwd: '/proj', clock: clock);
    final core = buildAgentCore(
      profile: HostProfile.of('agent-serve').narrowed({
        HostCapability.sessionPersistence: const CapabilityOff('test'),
        HostCapability.shellExec: const CapabilityOff('test'),
      }),
      services: AgentCoreServices(
        baseEnv: env,
        logger: logger,
        clock: clock,
        ids: SequentialIdGenerator(),
        sessions: store,
      ),
      config: CoreConfig(defaultModel: model),
      streamFunction: stream,
    );
    final session = await core.runtime.createSession(SessionSpec(cwd: '/proj'));
    final errors = <String>[];
    final sub = session.events.listen((e) {
      if (e case AgentError(:final message)) {
        errors.add(message);
      }
    });

    await session.prompt([const TextContent('go')]);
    await session.prompt([const TextContent('again')]);
    await sub.cancel();
    await core.runtime.dispose();

    expect(errors, isNotEmpty);
    for (final text in errors) {
      expect(text, contains('bad tool input'));
      expect(text, isNot(contains(marker)));
    }
    final journal = store.textOf(session.id)!;
    expect(journal, contains('bad tool input'));
    expect(journal, isNot(contains(marker)));
    expect(requestBodies, hasLength(2));
    for (final body in requestBodies) {
      expect(body, isNot(contains(marker)));
    }
    final withMarker = [
      for (final r in logger.records)
        if ('${r.fields}${r.error}'.contains(marker)) r.event,
    ];
    expect(withMarker, everyElement('llm.provider_error.body'));
    expect(withMarker, isNotEmpty);
  });
}
