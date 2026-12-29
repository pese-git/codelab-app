import 'dart:convert';
import 'dart:math';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/src/llm/providers/anthropic.dart';
import 'package:codelab_agent_core/src/llm/providers/openai_compatible.dart';
import 'package:codelab_agent_core/testing.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import '../support/call_sequence.dart';

const _marker = 'PARAM-MARKER-5c1e';

/// Один адаптер: конфиг, модель и конструктор `StreamFunction`.
final class _Adapter {
  const _Adapter(this.name, this.api, this.base, this.make);

  final String name;
  final ProviderApi api;
  final String base;
  final StreamFunction Function(ProviderConfig, CoreLlmServices) make;

  ProviderConfig config({
    String provider = 'openrouter',
    List<String> headerSecrets = const [],
  }) => ProviderConfig(
    name: provider,
    api: api,
    baseUrl: Uri.parse(base),
    apiKey: 'sk-live-0123456789abcdefghij',
    headers: {
      for (final (i, value) in headerSecrets.indexed) 'x-extra-$i': value,
    },
  );

  ModelRef model({String provider = 'openrouter'}) => ModelRef(
    provider: provider,
    id: 'model-x',
    api: api,
    baseUrl: Uri.parse(base),
    contextWindow: 100000,
    maxOutputTokens: 4096,
  );
}

final _adapters = [
  _Adapter(
    'openaiChat',
    ProviderApi.openaiChat,
    'https://openrouter.ai/api/v1',
    openAiCompatibleStreamFunction,
  ),
  _Adapter(
    'anthropicMessages',
    ProviderApi.anthropicMessages,
    'https://api.anthropic.com',
    anthropicStreamFunction,
  ),
];

final _openRouter400 = jsonEncode({
  'error': {
    'code': 400,
    'message': 'Provider returned error',
    'metadata': {
      'provider_name': 'Anthropic',
      'raw': jsonEncode({
        'error': {'message': 'bad tool input', 'param': _marker},
      }),
    },
  },
});

/// Прогон одного ответа провайдера через адаптер с фейковыми clock/random.
final class _Rig {
  _Rig(
    this.adapter, {
    this.status = 400,
    this.body = '',
    this.headers = const {'content-type': 'application/json'},
    this.logBodies = false,
    this.chunkSizes,
    this.secrets = const [],
  });

  final _Adapter adapter;
  final int status;
  final String body;
  final Map<String, String> headers;
  final bool logBodies;

  /// Размеры кусков тела в символах; без них — куски по 1000.
  final List<int>? chunkSizes;

  /// Значения заголовков провайдера (`ProviderConfig.headers`) для маскирования.
  final List<String> secrets;
  final logger = RecordingLogger();
  final clock = FakeClock();
  var requests = 0;

  List<List<int>> _chunks() {
    final sizes = chunkSizes;
    if (sizes == null) {
      return [
        for (var i = 0; i < body.length; i += 1000)
          utf8.encode(body.substring(i, min(i + 1000, body.length))),
      ];
    }
    var at = 0;
    return [for (final n in sizes) utf8.encode(body.substring(at, at += n))];
  }

  CoreLlmServices get services => CoreLlmServices(
    httpClient: MockClient.streaming((request, stream) async {
      requests++;
      await stream.drain<void>();
      return http.StreamedResponse(
        Stream.fromIterable(_chunks()),
        status,
        headers: headers,
      );
    }),
    clock: clock,
    random: Random(42),
    logger: logger,
    logProviderErrorBodies: logBodies,
  );

  StreamFunction get stream =>
      adapter.make(adapter.config(headerSecrets: secrets), services);

  Future<List<AssistantMessageEvent>> run({
    StreamFunction Function(StreamFunction)? wrap,
    LlmContext? context,
  }) {
    final inner = stream;
    final fn = wrap == null ? inner : wrap(inner);
    return collect(
      fn(
        adapter.model(),
        context ?? LlmContext(systemPrompt: 's', messages: const []),
      ),
      clock,
    );
  }
}

AssistantMessage _terminal(List<AssistantMessageEvent> events) =>
    terminalOf(events);

void main() {
  for (final adapter in _adapters) {
    group('llm.provider_error — ${adapter.name}', () {
      test('ответ 400 OpenRouter с метаданными провайдера', () async {
        final rig = _Rig(
          adapter,
          body: _openRouter400,
          headers: const {
            'content-type': 'application/json; charset=utf-8',
            'x-request-id': 'gen-abc123',
          },
        );

        await rig.run();

        final records = rig.logger.eventsOf('llm.provider_error');
        expect(records, hasLength(1));
        final record = records.single;
        expect(record.level, LogLevel.warning);
        expect(record.fields, containsPair('source', 'http'));
        expect(record.fields, containsPair('provider', 'openrouter'));
        expect(record.fields, containsPair('model', 'model-x'));
        expect(record.fields, containsPair('http_status', 400));
        expect(record.fields, containsPair('error_class', 'badRequest'));
        expect(record.fields, containsPair('content_type', 'application/json'));
        expect(record.fields, containsPair('provider_error_code', 400));
        expect(record.fields, containsPair('upstream_provider', 'Anthropic'));
        expect(
          record.fields,
          containsPair('provider_request_id', 'gen-abc123'),
        );
        expect(record.fields['body_chars'], _openRouter400.length);
        expect(record.fields, isNot(contains('body_truncated')));
        final dump = rig.logger.records.map((r) => '$r ${r.fields}').join();
        expect(dump, isNot(contains(_marker)));
        expect(dump, isNot(contains('bad tool input')));
        expect(dump, isNot(contains('Provider returned error')));
        expect(rig.logger.eventsOf('llm.provider_error.body'), isEmpty);
      });

      test('logFields контекста попадают в обе записи', () async {
        final rig = _Rig(adapter, body: _openRouter400, logBodies: true);

        await rig.run(
          context: LlmContext(
            systemPrompt: 's',
            messages: const [],
            logFields: const {'session_id': 's1', 'step': 2},
          ),
        );

        for (final event in ['llm.provider_error', 'llm.provider_error.body']) {
          final fields = rig.logger.eventsOf(event).single.fields;
          expect(fields, containsPair('session_id', 's1'));
          expect(fields, containsPair('step', 2));
        }
      });

      test('поля самой записи важнее logFields', () async {
        final rig = _Rig(adapter, body: _openRouter400);

        await rig.run(
          context: LlmContext(
            systemPrompt: 's',
            messages: const [],
            logFields: const {'http_status': 999, 'source': 'x'},
          ),
        );

        final fields = rig.logger.eventsOf('llm.provider_error').single.fields;
        expect(fields, containsPair('http_status', 400));
        expect(fields, containsPair('source', 'http'));
      });

      test('upstream, похожий на ключ, опускается и в записи', () async {
        final rig = _Rig(
          adapter,
          body: jsonEncode({
            'error': {
              'message': 'm',
              'code': 'sk-proj-abcdefghijklmnopqrstuvwxyz0123',
              'metadata': {
                'provider_name': 'sk-proj-abcdefghijklmnopqrstuvwxyz0123',
              },
            },
          }),
        );

        await rig.run();

        final fields = rig.logger.eventsOf('llm.provider_error').single.fields;
        expect(fields, isNot(contains('upstream_provider')));
        expect(fields, isNot(contains('provider_error_code')));
      });

      test(
        'идентификаторы, похожие на секрет, опускаются (opaque, AKIA, sk-proj)',
        () async {
          final rig = _Rig(
            adapter,
            body: jsonEncode({
              'error': {
                'message': 'm',
                'code': 'AKIAABCDEFGHIJKLMNOP',
                'type': 'opaque0123456789',
                'metadata': {
                  'provider_name': 'sk-proj-0123456789abcdefghijklmn',
                },
              },
            }),
            headers: const {
              'content-type': 'application/json',
              'x-request-id': 'req-opaque0123456789',
            },
            secrets: const ['opaque0123456789'],
          );

          await rig.run();

          final fields = rig.logger
              .eventsOf('llm.provider_error')
              .single
              .fields;
          for (final name in [
            'upstream_provider',
            'provider_error_code',
            'provider_error_type',
            'provider_request_id',
          ]) {
            expect(fields, isNot(contains(name)));
          }
          final text = '$fields';
          for (final leaked in [
            'opaque0123456789',
            'sk-proj-0123456789abcdefghijklmn',
            'AKIAABCDEFGHIJKLMNOP',
          ]) {
            expect(text, isNot(contains(leaked)));
          }
        },
      );

      test(
        'признак усечения чтения: ровно 4000 — нет, ещё кусок — да',
        () async {
          final exact = _Rig(
            adapter,
            body: 'x' * 4000,
            headers: const {'content-type': 'text/plain'},
            chunkSizes: const [4000],
          );
          await exact.run();
          final more = _Rig(
            adapter,
            body: 'x' * 4001,
            headers: const {'content-type': 'text/plain'},
            chunkSizes: const [4000, 1],
          );
          await more.run();

          expect(
            exact.logger.eventsOf('llm.provider_error').single.fields,
            isNot(contains('body_truncated')),
          );
          expect(
            more.logger.eventsOf('llm.provider_error').single.fields,
            containsPair('body_truncated', true),
          );
        },
      );

      test('значение неверного формата опускается', () async {
        final rig = _Rig(
          adapter,
          body: jsonEncode({
            'error': {
              'message': 'm',
              'metadata': {'provider_name': 'Anthropic\nfake=1'},
            },
          }),
          headers: {
            'content-type': 'application/json',
            'x-request-id': 'r' * 300,
          },
        );

        await rig.run();

        final fields = rig.logger.eventsOf('llm.provider_error').single.fields;
        expect(fields, isNot(contains('upstream_provider')));
        expect(fields, isNot(contains('provider_request_id')));
      });

      test('ответ 200 без потока событий', () async {
        final rig = _Rig(
          adapter,
          status: 200,
          body: jsonEncode({
            'error': {'type': 'invalid_request_error', 'message': 'm'},
          }),
        );

        await rig.run();

        final fields = rig.logger.eventsOf('llm.provider_error').single.fields;
        expect(fields, containsPair('source', 'http'));
        expect(fields, containsPair('http_status', 200));
        expect(
          fields,
          containsPair('provider_error_type', 'invalid_request_error'),
        );
        expect(fields, containsPair('error_class', 'badRequest'));
      });

      test(
        'каждая попытка повтора пишет запись, между ними llm.retry',
        () async {
          final rig = _Rig(adapter, status: 503, body: 'Service Unavailable');

          await rig.run(
            wrap: (inner) => withTransientRetry(
              inner,
              const RetryPolicy(maxAttempts: 2),
              clock: rig.clock,
              random: Random(1),
              logger: rig.logger,
            ),
          );

          expect(rig.requests, 2);
          final events = [
            for (final r in rig.logger.records)
              if (r.event == 'llm.provider_error' || r.event == 'llm.retry')
                r.event,
          ];
          expect(events, [
            'llm.provider_error',
            'llm.retry',
            'llm.provider_error',
          ]);
          for (final r in rig.logger.eventsOf('llm.provider_error')) {
            expect(r.fields, containsPair('http_status', 503));
          }
        },
      );

      test('сетевой сбой не охвачен', () async {
        final logger = RecordingLogger();
        final clock = FakeClock();
        final services = CoreLlmServices(
          httpClient: MockClient.streaming(
            (request, stream) async => throw http.ClientException('boom'),
          ),
          clock: clock,
          random: Random(1),
          logger: logger,
        );

        final events = await collect(
          adapter.make(adapter.config(), services)(
            adapter.model(),
            LlmContext(systemPrompt: 's', messages: const []),
          ),
          clock,
        );

        expect(logger.eventsOf('llm.provider_error'), isEmpty);
        expect(_terminal(events).errorMessage, startsWith('connection failed'));
      });

      test('без режима тела нет нигде', () async {
        final rig = _Rig(adapter, body: _openRouter400);

        final events = await rig.run();

        expect(rig.logger.eventsOf('llm.provider_error.body'), isEmpty);
        for (final r in rig.logger.records) {
          expect('${r.fields}${r.error}', isNot(contains(_marker)));
        }
        expect(_terminal(events).errorMessage, isNot(contains(_marker)));
      });

      test('в режиме тело записано уровнем info', () async {
        final rig = _Rig(adapter, body: _openRouter400, logBodies: true);

        await rig.run();

        final record = rig.logger.eventsOf('llm.provider_error.body').single;
        expect(record.level, LogLevel.info);
        expect(record.fields['body'], contains(_marker));
        expect(record.fields, containsPair('http_status', 400));
        expect(record.fields, containsPair('source', 'http'));
        expect(record.fields['body_truncated'], isFalse);
      });

      test('ключ, заголовок и токены маскируются, хост сохранён', () async {
        final token = 'ghp_${'a1B2c3D4e5' * 3}a1B2c3';
        final rig = _Rig(
          adapter,
          logBodies: true,
          body: jsonEncode({
            'authorization': 'Bearer abcdefghijklmnop123',
            'error': {
              'message': 'key sk-live-0123456789abcdefghij',
              'metadata': {
                'raw':
                    'tok $token see https://user:pa55w0rd@proxy.test/v1?api_key=zzzzzzzz',
              },
            },
          }),
        );

        await rig.run();

        final body =
            rig.logger
                    .eventsOf('llm.provider_error.body')
                    .single
                    .fields['body']!
                as String;
        expect(body, isNot(contains('sk-live-0123456789abcdefghij')));
        expect(body, isNot(contains('abcdefghijklmnop123')));
        expect(body, isNot(contains(token)));
        expect(body, isNot(contains('pa55w0rd')));
        expect(body, isNot(contains('zzzzzzzz')));
        expect(body, contains('[REDACTED]'));
        expect(body, contains('<redacted>'));
        expect(body, contains('[REDACTED:github]'));
        expect(body, contains('proxy.test'));
      });

      test('тело длиной 5000: обрезка и признак body_truncated', () async {
        final rig = _Rig(
          adapter,
          status: 502,
          logBodies: true,
          headers: const {'content-type': 'text/plain'},
          body: '${'.' * 3990}sk-live-0123456789abcdefghij${'.' * 982}',
        );

        await rig.run();

        final fields = rig.logger
            .eventsOf('llm.provider_error.body')
            .single
            .fields;
        expect((fields['body']! as String).length, lessThanOrEqualTo(2001));
        expect(fields['body_truncated'], isTrue);
        expect(fields['body'], isNot(contains('sk-l')));
        final meta = rig.logger.eventsOf('llm.provider_error').single.fields;
        expect(meta['body_truncated'], isTrue);
      });

      test('управляющие символы текстового тела', () async {
        final rig = _Rig(
          adapter,
          status: 502,
          logBodies: true,
          headers: const {'content-type': 'text/plain'},
          body: 'bad\u001b[31m gateway\r\nlevel=error',
        );

        await rig.run();

        final body =
            rig.logger
                    .eventsOf('llm.provider_error.body')
                    .single
                    .fields['body']!
                as String;
        expect(body, isNot(contains('\u001b')));
        expect(body, isNot(contains('\r')));
        expect(body, isNot(contains('\n')));
      });
    });
  }

  group('закрепления: errorClass, retryAfter и текст прежние', () {
    final cases = <(int, String, Map<String, String>, LlmErrorClass, String)>[
      (
        401,
        '{"error":{"message":"Incorrect API key provided"}}',
        {},
        LlmErrorClass.auth,
        'openrouter 401: Incorrect API key provided',
      ),
      (
        429,
        '{"error":{"message":"Rate limit reached"}}',
        {'retry-after': '7'},
        LlmErrorClass.rateLimited,
        'openrouter 429: Rate limit reached',
      ),
      (
        503,
        'Service Unavailable',
        {},
        LlmErrorClass.server,
        'openrouter 503: Service Unavailable',
      ),
      (
        400,
        '{"error":{"message":"Invalid value"}}',
        {},
        LlmErrorClass.badRequest,
        'openrouter 400: Invalid value',
      ),
    ];
    for (final adapter in _adapters) {
      for (final (status, body, extra, cls, text) in cases) {
        test('${adapter.name} $status', () async {
          final rig = _Rig(
            adapter,
            status: status,
            body: body,
            headers: {'content-type': 'application/json', ...extra},
          );

          final events = await rig.run();

          final error = _terminal(events);
          expect(error.errorClass, cls);
          expect(error.errorMessage, text);
          final retryAfter = (events.last as ErrorEvent).retryAfter;
          expect(
            retryAfter,
            extra.containsKey('retry-after')
                ? const Duration(seconds: 7)
                : isNull,
          );
        });
      }
    }
  });
}
