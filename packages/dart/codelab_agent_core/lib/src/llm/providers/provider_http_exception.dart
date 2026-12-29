import '../errors.dart';

/// Предел тела ошибки, которое попадает в `errorMessage` (§2.9).
const maxErrorBodyLength = 2000;

/// Сбой HTTP-слоя с уже известным классом: отклонённое перенаправление.
///
/// Почему отдельный файл: исключение, предел тела и [redactSecrets] нужны и
/// HTTP-слою (`http_support.dart`), и рамке потока (`stream_state.dart`), и
/// журналу ошибок (`provider_error_log.dart`). HTTP-слой зависит от двух
/// последних, поэтому общее лежит под ними, иначе импорты замыкаются в цикл.
///
/// Как использовать: бросает `sendStreaming`; `runProvider` превращает его в
/// `ErrorEvent` с классом [errorClass]. [message] показывается без
/// маскирования, поэтому бросающий код не кладёт в него секреты или сначала
/// пропускает текст через [redactSecrets].
final class ProviderHttpException implements Exception {
  const ProviderHttpException(this.errorClass, this.message, {this.retryAfter});

  final LlmErrorClass errorClass;
  final String message;
  final Duration? retryAfter;

  @override
  String toString() => message;
}

/// Заменяет в [text] каждое непустое значение из [secrets] на `[REDACTED]`.
String redactSecrets(String text, Iterable<String> secrets) {
  var result = text;
  for (final secret in secrets) {
    if (secret.isNotEmpty) {
      result = result.replaceAll(secret, '[REDACTED]');
    }
  }
  return result;
}
