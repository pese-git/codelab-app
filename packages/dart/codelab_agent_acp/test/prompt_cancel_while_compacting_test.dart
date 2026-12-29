import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import 'support/background_support.dart' show textStep;
import 'support/server_harness.dart';

/// `session/cancel`, пока `session/prompt` ждёт фоновое сжатие (ACP-5).
///
/// Почему отдельно от `session_load_delete_race_test.dart`: там сессию
/// закрывают и ход не начинается, а здесь она остаётся открытой, и клиент
/// должен получить `cancelled` сразу, не дожидаясь суммаризатора.
void main() {
  ServerHarness? h;

  tearDown(() async => h?.dispose());

  test('ответ cancelled приходит без ответа суммаризатора, следующий ход '
      'работает', () async {
    h = await ServerHarness.start(
      defaultModel: ModelRef(
        provider: 'scripted',
        id: 'small',
        api: ProviderApi.openaiChat,
        baseUrl: Uri.parse('http://localhost:8080/v1'),
        contextWindow: 16384,
        maxOutputTokens: 4096,
      ),
      steps: [
        textStep('a' * 8000),
        textStep('b' * 36000),
        {'waitForCancel': true},
        textStep('fourth answer'),
        // Повторное сжатие режет ход посередине: два запроса резюме.
        textStep('## Open user requests\n- none'),
        textStep('## Open user requests\n- none'),
      ],
    );
    await h!.initialize();
    final sessionId = await h!.newSession();
    await h!.prompt(sessionId, 'first');
    await h!.prompt(sessionId, 'second');
    await pumpEventQueue();
    expect(h!.model.requests, hasLength(3), reason: 'резюме запрошено');

    final third = h!.prompt(sessionId, 'third');
    await pumpEventQueue();
    await h!.client.notify('session/cancel', {'sessionId': sessionId});

    expect((await third).resultMap['stopReason'], 'cancelled');
    expect(h!.model.requests, hasLength(3));
    final fourth = await h!.prompt(sessionId, 'fourth');
    expect(fourth.resultMap['stopReason'], 'end_turn');
  }, timeout: const Timeout(Duration(seconds: 10)));
}
