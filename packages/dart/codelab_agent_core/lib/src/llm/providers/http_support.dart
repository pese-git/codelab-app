import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../cancel/cancel_token.dart';
import '../errors.dart';
import '../overflow.dart';
import '../provider_config.dart';
import '../stream_state.dart';
import 'provider_error_log.dart';

/// HTTP layer shared by the provider adapters: error classes (§2.9),
/// error texts, `Retry-After` (§2.10.4), manual same-origin redirects and
/// cancellation that closes the request (§2.8, general rules; design.md, D5).

/// Longest error body kept in `errorMessage` (§2.9).
const maxErrorBodyLength = 2000;

const _maxRedirects = 5;

/// A failure the adapter already classified: an HTTP error status or a
/// refused redirect. `runProvider` turns it into `ErrorEvent`.
final class ProviderHttpException implements Exception {
  const ProviderHttpException(this.errorClass, this.message, {this.retryAfter});

  final LlmErrorClass errorClass;
  final String message;
  final Duration? retryAfter;

  @override
  String toString() => message;
}

/// Class of an HTTP error response by its status and body.
LlmErrorClass classifyHttpError(int status, String body) {
  final info = _ErrorInfo.parse(body);
  if (status == 429) {
    return LlmErrorClass.rateLimited;
  }
  if (const {400, 413, 422}.contains(status) && info.isOverflow(body)) {
    return LlmErrorClass.overflow;
  }
  if (_anthropicClass(info.type) case final cls?) {
    return cls;
  }
  return switch (status) {
    408 => LlmErrorClass.timeout,
    401 || 403 => LlmErrorClass.auth,
    501 || 505 => LlmErrorClass.badRequest,
    >= 500 => LlmErrorClass.server,
    >= 400 => LlmErrorClass.badRequest,
    _ => LlmErrorClass.unknown,
  };
}

/// Class of an `error` object inside a stream (OpenAI-compatible chunk or
/// Anthropic `error` event).
LlmErrorClass classifyStreamError(Map<String, Object?> error) {
  final info = _ErrorInfo.fromObject(error);
  if (info.isOverflow('')) {
    return LlmErrorClass.overflow;
  }
  final code = '${info.code ?? ''} ${info.type ?? ''}'.toLowerCase();
  if (code.contains('rate_limit') ||
      (info.message?.toLowerCase().contains('rate limit') ?? false)) {
    return LlmErrorClass.rateLimited;
  }
  return _anthropicClass(info.type) ??
      (code.contains('invalid_request')
          ? LlmErrorClass.badRequest
          : LlmErrorClass.server);
}

/// Class of an exception thrown while talking to the provider.
LlmErrorClass classifyException(Object error) {
  if (error is ProviderHttpException) {
    return error.errorClass;
  }
  if (error is TimeoutException) {
    return LlmErrorClass.timeout;
  }
  if (error is FormatException) {
    return LlmErrorClass.server;
  }
  if (error is http.ClientException) {
    return LlmErrorClass.network;
  }
  // `dart:io` types are not visible here (PKG-1): match them by name.
  final name = error.runtimeType.toString();
  if (const [
    'SocketException',
    'HandshakeException',
    'TlsException',
    'HttpException',
  ].any(name.contains)) {
    return LlmErrorClass.network;
  }
  return LlmErrorClass.unknown;
}

/// `<provider> <status>: <message>[ (upstream: <upstream>)][: <reason>]`
/// (`agent-core-architecture` §2.9; design.md change
/// `log-provider-error-body`, D9).
///
/// Почему: шлюз (OpenRouter) на отказ вышестоящего провайдера отвечает
/// общим `Provider returned error`, а настоящая причина лежит в
/// `error.metadata.raw`. Пользователь должен видеть её в ленте, как в
/// Claude Code, не получая сырого тела (D1, D5).
///
/// Для чего: единственная точка, строящая `errorMessage` HTTP-ошибки.
/// `<message>` — `error.message` (иначе тело или `HTTP <status>`), не длиннее
/// [maxErrorBodyLength]; `<upstream>` — `metadata.provider_name` проверенного
/// формата; `<reason>` — только поле сообщения из `raw` (`extractReason`),
/// замаскированное и обрезанное до 500 символов. Статус остаётся в начале:
/// на него опираются `isContextOverflow` и `isPairingError`.
///
/// Секреты: точные значения [secrets] вычищаются из всей строки
/// (`[REDACTED]`); шаблоны §12.4 и `maskUrl` применяются только к
/// `<reason>`, верхний `<message>` ими не затрагивается (Q6: прежние тексты
/// ошибок не меняются).
String describeHttpError(
  String provider,
  int status,
  String body, {
  Iterable<String> secrets = const [],
}) {
  final info = _ErrorInfo.parse(body);
  var message = (info.message ?? body).trim();
  if (message.isEmpty) {
    message = 'HTTP $status';
  }
  if (message.length > maxErrorBodyLength) {
    message = '${message.substring(0, maxErrorBodyLength)}…';
  }
  final tail = _upstreamAndReason(info.object, message, secrets);
  var text = '$provider $status: $message${tail.text}';
  if ('$message${tail.reason}'.contains('prompt_cache_key')) {
    text = '$text (set providers.$provider.prompt_cache_key: false)';
  }
  return redactSecrets(text, secrets);
}

/// ` (upstream: <upstream>)` и `: <reason>` по объекту ошибки [error]
/// (`error` тела HTTP-ответа или события потока). Причина опускается, если
/// пуста, совпадает с [message] или входит в него.
({String text, String? reason}) _upstreamAndReason(
  Map<String, Object?>? error,
  String message,
  Iterable<String> secrets,
) {
  final upstream = upstreamOf(error, secrets);
  final upstreamPart = upstream == null ? '' : ' (upstream: $upstream)';
  String? reason;
  if (error?['metadata'] case final Map<String, Object?> metadata) {
    final extracted = extractReason(metadata['raw']);
    if (extracted != null) {
      final masked = maskReasonText(
        extracted.text,
        secrets,
        limit: extracted.limit,
        ellipsis: extracted.limit == reasonLimit,
      );
      if (masked.isNotEmpty && masked != message && !message.contains(masked)) {
        reason = masked;
      }
    }
  }
  return (
    text: '$upstreamPart${reason == null ? '' : ': $reason'}',
    reason: reason,
  );
}

/// Replaces every non-empty value of [secrets] in [text].
String redactSecrets(String text, Iterable<String> secrets) {
  var result = text;
  for (final secret in secrets) {
    if (secret.isNotEmpty) {
      result = result.replaceAll(secret, '[REDACTED]');
    }
  }
  return result;
}

/// `retry-after-ms` (milliseconds) wins over `retry-after` (seconds or an
/// HTTP-date relative to [now]); negative is zero, unparseable is `null`.
/// Header names are lower case, as `package:http` gives them.
Duration? parseRetryAfter(Map<String, String> headers, DateTime now) {
  Duration clamp(Duration d) => d.isNegative ? Duration.zero : d;
  final ms = headers['retry-after-ms'];
  if (ms != null) {
    final value = num.tryParse(ms.trim());
    if (value != null) {
      return clamp(Duration(milliseconds: value.round()));
    }
  }
  final value = headers['retry-after']?.trim();
  if (value == null || value.isEmpty) {
    return null;
  }
  final seconds = int.tryParse(value);
  if (seconds != null) {
    return clamp(Duration(seconds: seconds));
  }
  final date = _parseHttpDate(value);
  return date == null ? null : clamp(date.difference(now));
}

const _months = {
  'jan': 1,
  'feb': 2,
  'mar': 3,
  'apr': 4,
  'may': 5,
  'jun': 6,
  'jul': 7,
  'aug': 8,
  'sep': 9,
  'oct': 10,
  'nov': 11,
  'dec': 12,
};

/// IMF-fixdate of RFC 7231: `Fri, 23 Oct 2026 08:00:30 GMT`.
DateTime? _parseHttpDate(String value) {
  final match = RegExp(
    r'^[A-Za-z]{3}, (\d{2}) ([A-Za-z]{3}) (\d{4}) (\d{2}):(\d{2}):(\d{2}) GMT$',
  ).firstMatch(value);
  final month = match == null ? null : _months[match[2]!.toLowerCase()];
  if (match == null || month == null) {
    return null;
  }
  return DateTime.utc(
    int.parse(match[3]!),
    month,
    int.parse(match[1]!),
    int.parse(match[4]!),
    int.parse(match[5]!),
    int.parse(match[6]!),
  );
}

/// Sends a streaming request through the host client. Redirects are
/// followed by hand: only same origin (scheme, host and port), at most five;
/// otherwise [ProviderHttpException] of class `badRequest`. The request is
/// abortable by [cancel]; an aborted send throws [CancelledException].
Future<http.StreamedResponse> sendStreaming(
  http.Client client, {
  required String method,
  required Uri url,
  required Map<String, String> headers,
  required String body,
  required CancelToken? cancel,
  required String providerName,
}) async {
  var target = url;
  for (var redirects = 0; ; redirects++) {
    cancel?.throwIfCancelled();
    final request =
        http.AbortableRequest(method, target, abortTrigger: cancel?.onCancel)
          ..followRedirects = false
          ..headers.addAll(headers)
          ..body = body;
    final http.StreamedResponse response;
    try {
      response = await _sendCancellable(client, request, cancel);
    } on http.RequestAbortedException {
      throw CancelledException(cancel?.reason);
    }
    final location = response.headers['location'];
    if (!const {301, 302, 303, 307, 308}.contains(response.statusCode) ||
        location == null) {
      return response;
    }
    unawaited(response.stream.drain<void>().catchError((_) {}));
    final next = target.resolve(location);
    if (next.scheme != url.scheme ||
        next.host != url.host ||
        next.port != url.port) {
      throw ProviderHttpException(
        LlmErrorClass.badRequest,
        '$providerName ${response.statusCode}: redirect to another origin '
        'is not allowed (${next.origin})',
      );
    }
    if (redirects == _maxRedirects) {
      throw ProviderHttpException(
        LlmErrorClass.badRequest,
        '$providerName: more than $_maxRedirects redirects',
      );
    }
    target = next;
  }
}

/// [http.Client.send] raced against [cancel]: the cancel wins within one
/// event loop turn even with a client that ignores `abortTrigger` (LLM-7);
/// a late response is drained so its connection is released.
Future<http.StreamedResponse> _sendCancellable(
  http.Client client,
  http.BaseRequest request,
  CancelToken? cancel,
) {
  final sent = client.send(request);
  if (cancel == null) {
    return sent;
  }
  sent.then((response) {
    if (cancel.isCancelled) {
      unawaited(response.stream.drain<void>().catchError((_) {}));
    }
  }, onError: (Object _) {});
  return raceCancel(sent, cancel);
}

/// Тело потокового ответа провайдера как текст UTF-8, которое обрывается
/// [CancelledException], как только срабатывает [cancel].
///
/// Почему: отмена хода должна доходить до HTTP-запроса — подписка на тело
/// отменяется, и клиент хоста закрывает соединение (LLM-7, LLM-10). Ошибка
/// тела при уже отменённом токене тоже подменяется отменой: настоящий клиент
/// хоста (`IOClient`) по `abortTrigger` завершает поток тела ошибкой
/// [http.RequestAbortedException], и она может дойти до разбора раньше
/// нашего пути отмены. Без подмены её классифицировали бы как сетевой сбой
/// (`connection failed`), и ход закончился бы `failed`, а не `cancelled`
/// (требование «Отмена доходит до HTTP-запроса»). `abortTrigger` — это
/// `cancel.onCancel`, поэтому к моменту такой ошибки токен уже отменён:
/// проверки токена достаточно, тип ошибки не важен. Сбой тела без отмены
/// проходит как есть и остаётся `network`.
///
/// Для чего: общий для провайдеров путь чтения тела, единственное место,
/// где отмена превращается в терминальную ошибку потока.
///
/// Как использовать: провайдер вызывает после успешного `sendStreaming` и
/// разбирает текст (SSE); [CancelledException] из потока `runProvider`
/// превращает в `ErrorEvent` со `stopReason: aborted`. При `cancel == null`
/// возвращается тело без обёртки.
Stream<String> responseText(
  http.StreamedResponse response,
  CancelToken? cancel,
) {
  final bytes = response.stream;
  final text = bytes.cast<List<int>>().transform(
    const Utf8Decoder(allowMalformed: true),
  );
  if (cancel == null) {
    return text;
  }
  final controller = StreamController<String>();
  late final StreamSubscription<String> subscription;
  controller.onListen = () {
    if (cancel.isCancelled) {
      controller
        ..addError(CancelledException(cancel.reason))
        ..close();
      return;
    }
    subscription = text.listen(
      controller.add,
      onError: (Object error, StackTrace stackTrace) {
        if (cancel.isCancelled) {
          controller.addError(CancelledException(cancel.reason), stackTrace);
        } else {
          controller.addError(error, stackTrace);
        }
      },
      onDone: controller.close,
    );
    cancel.onCancel.then((_) async {
      if (controller.isClosed) {
        return;
      }
      await subscription.cancel();
      controller
        ..addError(CancelledException(cancel.reason))
        ..close();
    });
  };
  controller.onCancel = () => subscription.cancel();
  return controller.stream;
}

/// Reads an error body, keeping at most [maxErrorBodyLength] × 2 characters.
Future<String> readErrorBody(http.StreamedResponse response) async =>
    (await readErrorBodyBounded(response)).text;

/// [readErrorBody] с признаком обрезки: `truncated`, когда после предела
/// пришёл ещё хотя бы один кусок и он отброшен (тело ровно в предел целое) (поле `body_truncated` записи
/// `llm.provider_error`, design.md change `log-provider-error-body`, D2).
Future<({String text, bool truncated})> readErrorBodyBounded(
  http.StreamedResponse response,
) async {
  const limit = maxErrorBodyLength * 2;
  final buffer = StringBuffer();
  var truncated = false;
  await for (final chunk in response.stream.transform(
    const Utf8Decoder(allowMalformed: true),
  )) {
    if (buffer.length < limit) {
      buffer.write(chunk);
    } else if (chunk.isNotEmpty) {
      // Усечено, только если после предела пришёл ещё кусок: тело ровно в
      // предел целое.
      truncated = true;
    }
  }
  return (text: buffer.toString(), truncated: truncated);
}

/// Fails [state] when [response] is not a `200` event stream: an HTTP
/// error status (§2.9) or another content type (a JSON `error` object takes
/// its class, anything else is `badRequest`). Returns whether the stream
/// can be read.
///
/// [log] — запись `llm.provider_error` (D2) и, в режиме диагностики,
/// `llm.provider_error.body` (D3); пишется до `state.fail`, на уже
/// прочитанном теле. `null` — без записи.
Future<bool> acceptEventStream(
  http.StreamedResponse response,
  ProviderStreamState state,
  ProviderConfig config, {
  ProviderErrorLog? log,
}) async {
  if (response.statusCode != 200) {
    final read = await readErrorBodyBounded(response);
    final body = read.text;
    final errorClass = classifyHttpError(response.statusCode, body);
    log?.write(
      source: 'http',
      status: response.statusCode,
      errorClass: errorClass,
      body: body,
      error: errorObjectOf(body),
      readTruncated: read.truncated,
    );
    state.fail(
      errorClass,
      describeHttpError(
        config.name,
        response.statusCode,
        body,
        secrets: config.secrets,
      ),
      retryAfter: parseRetryAfter(response.headers, state.clock.now()),
    );
    return false;
  }
  final contentType = response.headers['content-type'] ?? '';
  if (contentType.toLowerCase().contains('text/event-stream')) {
    return true;
  }
  final read = await readErrorBodyBounded(response);
  final body = read.text;
  final error = errorObjectOf(body);
  final errorClass = error != null
      ? classifyStreamError(error)
      : LlmErrorClass.badRequest;
  log?.write(
    source: 'http',
    status: response.statusCode,
    errorClass: errorClass,
    body: body,
    error: error,
    readTruncated: read.truncated,
  );
  if (error != null) {
    state.fail(errorClass, streamErrorText(config, error));
  } else {
    state.fail(
      errorClass,
      'endpoint did not return an event stream '
      '(content-type: $contentType); check baseUrl',
    );
  }
  return false;
}

/// Завершает [state] ошибкой, пришедшей внутри потока (SSE-событие `error`
/// Anthropic или чанк с `error` OpenAI-совместимого API; design.md, D7).
///
/// Почему общая точка: класс ([classifyStreamError]) и текст
/// ([streamErrorText]) уже общие для обоих адаптеров, поэтому и запись
/// `llm.provider_error` (`source: stream`, `http_status: 200`) встаёт сюда,
/// а не в каждую ветку адаптера. Класс и решение о повторе не меняются
/// (LLM-8): меняются только текст и лог.
///
/// [event] — JSON события или чанка целиком: он и есть «тело» записи.
void failStreamError(
  ProviderStreamState state,
  ProviderConfig config,
  Map<String, Object?> error,
  Object? event, {
  ProviderErrorLog? log,
}) {
  final errorClass = classifyStreamError(error);
  log?.write(
    source: 'stream',
    status: 200,
    errorClass: errorClass,
    body: jsonEncode(event ?? {'error': error}),
    contentType: 'text/event-stream',
    error: error,
  );
  state.fail(errorClass, streamErrorText(config, error));
}

/// The `error` object of a JSON body, if any.
Map<String, Object?>? errorObjectOf(String body) {
  try {
    final json = jsonDecode(body);
    if (json is Map<String, Object?> && json['error'] is Map<String, Object?>) {
      return json['error']! as Map<String, Object?>;
    }
  } on FormatException {
    // Not JSON.
  }
  return null;
}

/// `<provider>: <message>[ (upstream: <upstream>)][: <reason>]` of an
/// error object inside a stream or of a `200` JSON body, redacted.
///
/// Форма без статуса: HTTP-ответ был `200`, и `isContextOverflow`
/// (`^\S+ (400|413|422): `) на такую ошибку по-прежнему не срабатывает
/// (design.md change `log-provider-error-body`, D7, D9). `<message>` —
/// `error.message`, иначе `error.type`, иначе `provider error`;
/// `<upstream>` и `<reason>` строятся по тем же правилам, что у
/// [describeHttpError].
String streamErrorText(ProviderConfig config, Map<String, Object?> error) {
  final message = '${error['message'] ?? error['type'] ?? 'provider error'}';
  final tail = _upstreamAndReason(error, message, config.secrets);
  return redactSecrets('${config.name}: $message${tail.text}', config.secrets);
}

/// `{baseUrl}/{path}` whether or not [base] ends with `/`.
Uri endpointOf(Uri base, String path) {
  final text = base.toString();
  return Uri.parse(text.endsWith('/') ? '$text$path' : '$text/$path');
}

LlmErrorClass? _anthropicClass(String? type) => switch (type) {
  'rate_limit_error' => LlmErrorClass.rateLimited,
  'overloaded_error' || 'api_error' => LlmErrorClass.server,
  'authentication_error' || 'permission_error' => LlmErrorClass.auth,
  'invalid_request_error' || 'not_found_error' => LlmErrorClass.badRequest,
  _ => null,
};

/// `error` of OpenAI-compatible bodies (`{"error": {"message", "type",
/// "code"}}`) and of Anthropic bodies (`{"type": "error", "error": {"type",
/// "message"}}`).
final class _ErrorInfo {
  const _ErrorInfo({this.message, this.type, this.code, this.object});

  factory _ErrorInfo.parse(String body) {
    try {
      final json = jsonDecode(body);
      if (json is Map<String, Object?>) {
        final error = json['error'];
        if (error is Map<String, Object?>) {
          return _ErrorInfo.fromObject(error);
        }
        if (error is String) {
          return _ErrorInfo(message: error);
        }
        if (json['message'] is String) {
          return _ErrorInfo(message: json['message']! as String);
        }
      }
    } on FormatException {
      // A plain-text body.
    }
    return const _ErrorInfo();
  }

  factory _ErrorInfo.fromObject(Map<String, Object?> error) => _ErrorInfo(
    message: error['message'] is String ? error['message']! as String : null,
    type: error['type'] is String ? error['type']! as String : null,
    code: error['code'] is String ? error['code']! as String : null,
    object: error,
  );

  final String? message;
  final String? type;
  final String? code;

  /// Объект `error` целиком: из него читаются `metadata.provider_name` и
  /// `metadata.raw` (D9); `null` у тела без объекта `error`.
  final Map<String, Object?>? object;

  bool isOverflow(String body) =>
      code == 'context_length_exceeded' || hasOverflowPhrase(message ?? body);
}
