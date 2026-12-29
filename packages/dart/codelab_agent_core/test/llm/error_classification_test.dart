import 'dart:async';
import 'dart:convert';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/llm/providers/http_support.dart';
import 'package:codelab_agent_core/src/llm/providers/provider_http_exception.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

String _openAiError(String message, {String? code, String? type}) =>
    jsonEncode({
      'error': {'message': message, 'code': ?code, 'type': ?type},
    });

String _anthropicError(String type, String message) => jsonEncode({
  'type': 'error',
  'error': {'type': type, 'message': message},
});

void main() {
  group('classifyHttpError — table of §2.9', () {
    final cases = <(int, String, LlmErrorClass)>[
      (408, '', LlmErrorClass.timeout),
      (429, _openAiError('Rate limit reached'), LlmErrorClass.rateLimited),
      (500, '', LlmErrorClass.server),
      (502, '', LlmErrorClass.server),
      (503, '', LlmErrorClass.server),
      (504, '', LlmErrorClass.server),
      (529, '', LlmErrorClass.server),
      (599, '', LlmErrorClass.server),
      (501, '', LlmErrorClass.badRequest),
      (505, '', LlmErrorClass.badRequest),
      (400, _openAiError('Invalid value'), LlmErrorClass.badRequest),
      (404, _openAiError('model not found'), LlmErrorClass.badRequest),
      (405, '', LlmErrorClass.badRequest),
      (413, '', LlmErrorClass.badRequest),
      (415, '', LlmErrorClass.badRequest),
      (422, '', LlmErrorClass.badRequest),
      (401, _openAiError('Incorrect API key'), LlmErrorClass.auth),
      (403, '', LlmErrorClass.auth),
      (
        400,
        _openAiError('too long', code: 'context_length_exceeded'),
        LlmErrorClass.overflow,
      ),
      (
        400,
        _openAiError("This model's maximum context length is 8192 tokens"),
        LlmErrorClass.overflow,
      ),
      (413, 'prompt is too long', LlmErrorClass.overflow),
      (
        400,
        _openAiError('context length exceeded: tokens per minute limit'),
        LlmErrorClass.badRequest,
      ),
      (
        429,
        _anthropicError('rate_limit_error', 'slow down'),
        LlmErrorClass.rateLimited,
      ),
      (
        529,
        _anthropicError('overloaded_error', 'Overloaded'),
        LlmErrorClass.server,
      ),
      (500, _anthropicError('api_error', 'boom'), LlmErrorClass.server),
      (
        400,
        _anthropicError('invalid_request_error', 'bad field'),
        LlmErrorClass.badRequest,
      ),
      (
        400,
        _anthropicError('invalid_request_error', 'prompt is too long: 210000'),
        LlmErrorClass.overflow,
      ),
      (
        404,
        _anthropicError('not_found_error', 'no model'),
        LlmErrorClass.badRequest,
      ),
      (
        401,
        _anthropicError('authentication_error', 'invalid x-api-key'),
        LlmErrorClass.auth,
      ),
      (403, _anthropicError('permission_error', 'denied'), LlmErrorClass.auth),
    ];
    for (final (status, body, expected) in cases) {
      test('$status $body → ${expected.name}', () {
        expect(classifyHttpError(status, body), expected);
      });
    }
  });

  group('classifyStreamError — error objects inside a stream', () {
    test('OpenAI-compatible error object', () {
      expect(
        classifyStreamError({
          'message': 'Rate limit',
          'code': 'rate_limit_exceeded',
        }),
        LlmErrorClass.rateLimited,
      );
      expect(
        classifyStreamError({
          'message': 'too long',
          'code': 'context_length_exceeded',
        }),
        LlmErrorClass.overflow,
      );
      expect(
        classifyStreamError({'message': 'oops', 'type': 'server_error'}),
        LlmErrorClass.server,
      );
    });

    test('Anthropic error types', () {
      expect(
        classifyStreamError({'type': 'overloaded_error'}),
        LlmErrorClass.server,
      );
      expect(
        classifyStreamError({'type': 'rate_limit_error'}),
        LlmErrorClass.rateLimited,
      );
      expect(
        classifyStreamError({'type': 'authentication_error'}),
        LlmErrorClass.auth,
      );
    });
  });

  group('classifyException', () {
    test('client and socket failures are network', () {
      expect(
        classifyException(http.ClientException('Connection reset by peer')),
        LlmErrorClass.network,
      );
    });

    test('unparseable chunk JSON is server', () {
      expect(
        classifyException(const FormatException('Unexpected character')),
        LlmErrorClass.server,
      );
    });

    test('a timeout is timeout', () {
      expect(classifyException(TimeoutException('x')), LlmErrorClass.timeout);
    });
  });

  group('describeHttpError', () {
    test('format <provider> <status>: <message>', () {
      expect(
        describeHttpError(
          'openai',
          401,
          _openAiError('Incorrect API key provided'),
        ),
        'openai 401: Incorrect API key provided',
      );
      expect(
        describeHttpError('local', 503, 'Service Unavailable'),
        'local 503: Service Unavailable',
      );
    });

    test('the key and header values never reach the message', () {
      final message = describeHttpError(
        'openai',
        401,
        _openAiError('Incorrect API key provided: sk-secret-123.'),
        secrets: ['sk-secret-123', 'org-header-value'],
      );

      expect(message, isNot(contains('sk-secret-123')));
      expect(message, contains('[REDACTED]'));
    });

    test('the body is cut to 2000 characters', () {
      final message = describeHttpError('local', 500, 'x' * 5000);

      expect(message.length, lessThanOrEqualTo('local 500: '.length + 2001));
    });

    test('a hint about prompt_cache_key is added', () {
      expect(
        describeHttpError(
          'local',
          400,
          _openAiError('Unrecognized request argument: prompt_cache_key'),
        ),
        contains('set providers.local.prompt_cache_key: false'),
      );
    });
  });

  group('describeHttpError — причина вышестоящего провайдера (D9)', () {
    const key = 'sk-live-0123456789abcdefghij';
    // Токен GitHub собран из частей: фикстура не должна выглядеть настоящей.
    final token = 'ghp_${'a1B2c3D4e5' * 3}a1B2c3';

    String openRouter({
      String message = 'Provider returned error',
      Object? raw,
      Object? providerName = 'Anthropic',
    }) => jsonEncode({
      'error': {
        'code': 400,
        'message': message,
        'metadata': {'provider_name': ?providerName, 'raw': ?raw},
      },
    });

    test('JSON-строка raw Anthropic: upstream и причина', () {
      final raw = jsonEncode({
        'type': 'error',
        'error': {
          'type': 'invalid_request_error',
          'message':
              'messages.1.content.0: tool_use input should be a valid dictionary',
        },
      });

      expect(
        describeHttpError('openrouter', 400, openRouter(raw: raw)),
        'openrouter 400: Provider returned error (upstream: Anthropic): '
        'messages.1.content.0: tool_use input should be a valid dictionary',
      );
    });

    test('raw — объект, а не строка', () {
      expect(
        describeHttpError(
          'openrouter',
          400,
          openRouter(
            raw: {
              'error': {'message': 'bad field'},
            },
          ),
        ),
        'openrouter 400: Provider returned error (upstream: Anthropic): '
        'bad field',
      );
    });

    test('пути message и строкового error', () {
      expect(
        describeHttpError(
          'openrouter',
          400,
          openRouter(raw: jsonEncode({'message': 'top-level'})),
        ),
        endsWith(': top-level'),
      );
      expect(
        describeHttpError(
          'openrouter',
          400,
          openRouter(raw: jsonEncode({'error': 'plain error'})),
        ),
        endsWith(': plain error'),
      );
    });

    test('только поле сообщения, без остального raw', () {
      final raw = jsonEncode({
        'error': {
          'message': 'bad tool input',
          'param': 'PARAM-MARKER-5c1e',
          'details': [
            {'x': 'y'},
          ],
        },
      });

      final text = describeHttpError('openrouter', 400, openRouter(raw: raw));

      expect(text, endsWith(': bad tool input'));
      expect(text, isNot(contains('PARAM-MARKER-5c1e')));
    });

    test('текстовый raw: короткая первая строка', () {
      final raw = '${'a' * 600}\nsecond-line\nthird-line';

      final text = describeHttpError('openrouter', 502, openRouter(raw: raw));

      final reason = text.substring(text.indexOf('): ') + 3);
      expect(reason.length, lessThanOrEqualTo(200));
      expect(text, isNot(contains('second-line')));
      expect(text, isNot(contains('third-line')));
    });

    test('причина совпадает с message или входит в него — опускается', () {
      expect(
        describeHttpError(
          'openrouter',
          400,
          openRouter(
            message: 'bad tool input',
            raw: jsonEncode({
              'error': {'message': 'bad tool input'},
            }),
            providerName: null,
          ),
        ),
        'openrouter 400: bad tool input',
      );
      expect(
        describeHttpError(
          'openrouter',
          400,
          openRouter(
            message: 'Error: bad tool input here',
            raw: jsonEncode({'message': 'bad tool input'}),
            providerName: null,
          ),
        ),
        'openrouter 400: Error: bad tool input here',
      );
    });

    test('причина маскируется, сводится в строку и обрезается до 500', () {
      final reason =
          'k $key t $token u https://user:pa55w0rd@proxy.test/x '
          'esc\u001b[1m line\nbreak ${'z' * 2000}';

      final text = describeHttpError(
        'openrouter',
        400,
        openRouter(raw: jsonEncode({'message': reason})),
        secrets: const [key],
      );

      for (final leaked in [key, token, 'pa55w0rd', '\u001b', '\n']) {
        expect(text, isNot(contains(leaked)));
      }
      expect(text, contains('proxy.test'));
      final tail = text.substring(text.indexOf('(upstream: Anthropic): ') + 23);
      expect(tail.length, 501);
      expect(tail, endsWith('…'));
    });

    test('текстовый raw: секрет на границе 200 маскируется до обрезки', () {
      const byok = 'sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789';
      final raw = '${'a' * 185} $key $byok ${'b' * 400}\nsecond';

      final text = describeHttpError(
        'openrouter',
        502,
        openRouter(raw: raw),
        secrets: const [key],
      );

      for (final secret in [key, byok]) {
        for (var i = 0; i + 4 <= secret.length; i++) {
          expect(text, isNot(contains(secret.substring(i, i + 4))));
        }
      }
    });

    test(
      'токен ghp_ на позиции 190 текстового raw: причина ≤200, без токена',
      () {
        final token = 'ghp_${'a1B2c3D4e5' * 3}a1B2c3';
        final raw = '${'a' * 189} $token tail\nsecond';

        final text = describeHttpError('openrouter', 502, openRouter(raw: raw));

        final reason = text.substring(text.indexOf('): ') + 3);
        expect(reason.length, lessThanOrEqualTo(200));
        expect(reason, isNot(contains('ghp_')));
        for (var i = 0; i + 4 <= token.length; i++) {
          expect(reason, isNot(contains(token.substring(i, i + 4))));
        }
      },
    );

    test('raw — массив с details: маркера нет', () {
      final text = describeHttpError(
        'openrouter',
        429,
        openRouter(
          raw:
              '[{"error":{"message":"quota exceeded","details":[{"reason":"DETAIL-MARKER-7a2b"}]}}]',
        ),
      );

      expect(text, endsWith(': quota exceeded'));
      expect(text, isNot(contains('DETAIL-MARKER-7a2b')));
      expect(
        describeHttpError('openrouter', 429, openRouter(raw: '["a","b"]')),
        'openrouter 429: Provider returned error (upstream: Anthropic)',
      );
    });

    test('JSON-причина: секрет на границе 500 маскируется до обрезки', () {
      const byok = 'sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWxYz0123456789';
      final message = '${'a' * 480} $byok';

      final text = describeHttpError(
        'openrouter',
        400,
        openRouter(raw: jsonEncode({'message': message})),
      );

      for (var i = 0; i + 4 <= byok.length; i++) {
        expect(text, isNot(contains(byok.substring(i, i + 4))));
      }
    });

    test('raw, похожий на JSON, но не разобранный: причины нет', () {
      const marker = 'PARAM-MARKER-5c1e';
      for (final raw in [
        '{"error":{"message":"bad","param":"$marker"',
        '{"error":{"message":"bad\u0001","param":"$marker"}}',
        '[{"error":"broken $marker"',
      ]) {
        final text = describeHttpError('openrouter', 400, openRouter(raw: raw));

        expect(
          text,
          'openrouter 400: Provider returned error (upstream: Anthropic)',
        );
      }
    });

    test('raw — массив Google: причина из первого объекта', () {
      const marker = 'PARAM-MARKER-5c1e';
      final raw = jsonEncode([
        {
          'error': {'message': 'quota exceeded', 'param': marker},
        },
      ]);

      final text = describeHttpError('openrouter', 429, openRouter(raw: raw));

      expect(text, endsWith(': quota exceeded'));
      expect(text, isNot(contains(marker)));
      expect(
        describeHttpError('openrouter', 429, openRouter(raw: '[1,2]')),
        isNot(contains('1')),
      );
    });

    test('provider_name, похожее на ключ, опускается', () {
      final text = describeHttpError(
        'openrouter',
        400,
        openRouter(
          raw: jsonEncode({'message': 'm'}),
          providerName: 'sk-proj-abcdefghijklmnopqrstuvwxyz0123',
        ),
      );
      final exact = describeHttpError(
        'openrouter',
        400,
        openRouter(
          raw: jsonEncode({'message': 'm'}),
          providerName: 'ProvName-secret-1',
        ),
        secrets: const ['ProvName-secret-1'],
      );

      expect(text, isNot(contains('(upstream:')));
      expect(exact, isNot(contains('(upstream:')));
    });

    test('Bearer<NUL>токен в причине маскируется', () {
      final text = describeHttpError(
        'openrouter',
        400,
        openRouter(
          raw: jsonEncode({'message': 'Bearer\u0000abcdefghijklmnop123'}),
        ),
      );

      expect(text, isNot(contains('abcdefghijklmnop123')));
    });

    test('readErrorBodyBounded: тело ровно в предел не усечено', () async {
      Future<({String text, bool truncated})> read(List<int> sizes) =>
          readErrorBodyBounded(
            http.StreamedResponse(
              Stream.fromIterable([
                for (final n in sizes) utf8.encode('x' * n),
              ]),
              400,
            ),
          );

      expect((await read([2000, 2000])).truncated, isFalse);
      expect((await read([2000, 2000, 1])).truncated, isTrue);
      expect((await read([100])).truncated, isFalse);
    });

    test('неверное имя вышестоящего провайдера опускается', () {
      final text = describeHttpError(
        'openrouter',
        400,
        openRouter(
          raw: jsonEncode({'message': 'm'}),
          providerName: 'Anthropic\nfake=1',
        ),
      );

      expect(text, isNot(contains('(upstream:')));
      expect(text, endsWith(': m'));
    });

    test('без metadata текст прежний', () {
      expect(
        describeHttpError(
          'openai',
          401,
          '{"error":{"message":"Incorrect API key provided"}}',
        ),
        'openai 401: Incorrect API key provided',
      );
    });

    test('подсказка prompt_cache_key — и для причины', () {
      expect(
        describeHttpError(
          'openrouter',
          400,
          openRouter(
            raw: jsonEncode({
              'message': 'Unrecognized request argument: prompt_cache_key',
            }),
          ),
        ),
        contains('set providers.openrouter.prompt_cache_key: false'),
      );
    });

    test('переполнение у вышестоящего провайдера: класс по верхнему error', () {
      final body = openRouter(
        raw: jsonEncode({
          'error': {
            'message': 'prompt is too long: 250000 tokens > 200000 maximum',
          },
        }),
      );
      final text = describeHttpError('openrouter', 400, body);

      expect(classifyHttpError(400, body), LlmErrorClass.badRequest);
      expect(
        isContextOverflow(
          AssistantMessage(
            content: const [],
            model: ModelRef(
              provider: 'openrouter',
              id: 'm',
              api: ProviderApi.openaiChat,
              baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
              contextWindow: 200000,
              maxOutputTokens: 4096,
            ),
            usage: Usage.zero,
            stopReason: StopReason.error,
            errorMessage: text,
            errorClass: LlmErrorClass.badRequest,
            timestamp: DateTime.utc(2026),
          ),
          contextWindow: 200000,
        ),
        isTrue,
      );
    });
  });

  group('streamErrorText (D9)', () {
    final config = ProviderConfig(
      name: 'openrouter',
      api: ProviderApi.openaiChat,
      baseUrl: Uri.parse('https://openrouter.ai/api/v1'),
      apiKey: 'sk-live-0123456789abcdefghij',
    );

    test('форма без статуса с upstream и причиной', () {
      expect(
        streamErrorText(config, {
          'code': 502,
          'message': 'Provider returned error',
          'metadata': {
            'provider_name': 'Google AI Studio',
            'raw': jsonEncode({
              'error': {
                'message': 'Internal error encountered.',
                'status': 'INTERNAL',
              },
            }),
          },
        }),
        'openrouter: Provider returned error (upstream: Google AI Studio): '
        'Internal error encountered.',
      );
    });

    test('без metadata текст прежний', () {
      expect(
        streamErrorText(config, {
          'type': 'overloaded_error',
          'message': 'Overloaded',
        }),
        'openrouter: Overloaded',
      );
      expect(streamErrorText(config, const {}), 'openrouter: provider error');
    });
  });

  group('parseRetryAfter (§2.10.4)', () {
    final now = DateTime.utc(2026, 10, 23, 8);

    test('retry-after-ms wins', () {
      expect(
        parseRetryAfter({'retry-after-ms': '1500', 'retry-after': '9'}, now),
        const Duration(milliseconds: 1500),
      );
    });

    test('seconds and HTTP-date', () {
      expect(
        parseRetryAfter({'retry-after': '7'}, now),
        const Duration(seconds: 7),
      );
      expect(
        parseRetryAfter({'retry-after': 'Fri, 23 Oct 2026 08:00:30 GMT'}, now),
        const Duration(seconds: 30),
      );
    });

    test('negative is zero, garbage and absence are null', () {
      expect(parseRetryAfter({'retry-after': '-3'}, now), Duration.zero);
      expect(
        parseRetryAfter({'retry-after': 'Fri, 23 Oct 2026 07:00:00 GMT'}, now),
        Duration.zero,
      );
      expect(parseRetryAfter({'retry-after': 'soon'}, now), isNull);
      expect(parseRetryAfter(const {}, now), isNull);
    });
  });

  group('sendStreaming', () {
    test('a same-origin redirect is followed', () async {
      final seen = <Uri>[];
      final client = MockClient.streaming((request, _) async {
        seen.add(request.url);
        if (request.url.path == '/v1/old') {
          return http.StreamedResponse(
            const Stream.empty(),
            307,
            headers: {'location': '/v1/new'},
          );
        }
        return http.StreamedResponse(Stream.value(utf8.encode('ok')), 200);
      });

      final response = await sendStreaming(
        client,
        method: 'POST',
        url: Uri.parse('https://api.example.com/v1/old'),
        headers: const {},
        body: '{}',
        cancel: null,
        providerName: 'example',
      );

      expect(response.statusCode, 200);
      expect(seen.map((u) => u.path), ['/v1/old', '/v1/new']);
    });

    test('a redirect to another origin is a badRequest', () async {
      final seen = <Uri>[];
      final client = MockClient.streaming((request, _) async {
        seen.add(request.url);
        return http.StreamedResponse(
          const Stream.empty(),
          302,
          headers: {'location': 'https://evil.example.org/v1'},
        );
      });

      await expectLater(
        sendStreaming(
          client,
          method: 'POST',
          url: Uri.parse('https://api.example.com/v1'),
          headers: const {'authorization': 'Bearer k'},
          body: '{}',
          cancel: null,
          providerName: 'example',
        ),
        throwsA(
          isA<ProviderHttpException>()
              .having((e) => e.errorClass, 'class', LlmErrorClass.badRequest)
              .having(
                (e) => e.message,
                'message',
                contains('redirect to another origin is not allowed'),
              ),
        ),
      );
      expect(seen, hasLength(1));
    });

    test('more than five redirects is a badRequest', () async {
      var n = 0;
      final client = MockClient.streaming((request, _) async {
        n++;
        return http.StreamedResponse(
          const Stream.empty(),
          307,
          headers: {'location': '/v1/r$n'},
        );
      });

      await expectLater(
        sendStreaming(
          client,
          method: 'POST',
          url: Uri.parse('https://api.example.com/v1'),
          headers: const {},
          body: '{}',
          cancel: null,
          providerName: 'example',
        ),
        throwsA(isA<ProviderHttpException>()),
      );
      expect(n, 6);
    });

    test('the request carries the cancel token as abortTrigger', () async {
      final source = CancelTokenSource();
      http.BaseRequest? sent;
      final client = MockClient.streaming((request, _) async {
        sent = request;
        return http.StreamedResponse(const Stream.empty(), 200);
      });

      await sendStreaming(
        client,
        method: 'POST',
        url: Uri.parse('https://api.example.com/v1'),
        headers: const {},
        body: '{}',
        cancel: source.token,
        providerName: 'example',
      );

      expect(sent, isA<http.Abortable>());
      var aborted = false;
      unawaited(
        (sent! as http.Abortable).abortTrigger!.then((_) => aborted = true),
      );
      source.cancel();
      await Future<void>.delayed(Duration.zero);
      expect(aborted, isTrue);
    });
  });
}
