import 'package:codelab_client_acp/codelab_client_acp.dart' as client;
import 'package:codelab_embedded/codelab_embedded.dart';

import 'render/sanitize.dart';

/// Логгер встроенного агента для CLI: строки в stderr с `--verbose`, иначе
/// никуда.
///
/// Почему отдельный класс: порт `Logger` ядра агента (`package:codelab_embedded`
/// реэкспортирует его) не совпадает с портом `Logger` клиентского ядра, а
/// stdout headless — данные для скриптов (H-01): лог агента не должен в него
/// попадать (spec codelab-cli «Встроенный агент в CLI», «Логи встроенного
/// агента»).
///
/// Как использовать: composition root передаёт его в
/// `localEmbeddedAgentOpener(logger: …)`. Поля записей агента уже без
/// значений секретов (D6); поверх них ключи и значения проходят
/// `SecretRedactor` клиента и очистку управляющих символов терминала, как у
/// `CliLogger`.
final class CliEmbeddedLogger implements Logger {
  /// Пишет записи с уровня `info` в [sink].
  CliEmbeddedLogger(StringSink sink) : _sink = sink, _allowed = null;

  /// Не пишет ничего.
  const CliEmbeddedLogger.silent() : _sink = null, _allowed = null;

  /// Пишет только события из [events]: режимы диагностики без `--verbose`
  /// (`--debug-secrets` — [secretLookupEvents], `--debug-llm-errors` —
  /// [providerErrorEvents], вместе — их объединение). Остальной лог агента
  /// остаётся выключенным (design.md change `log-provider-error-body`, D11:
  /// обобщение прежнего `secretLookupsOnly` без нового класса).
  const CliEmbeddedLogger.onlyEvents(StringSink sink, Set<String> events)
    : _sink = sink,
      _allowed = events;

  /// События `--debug-secrets`: имя, назначение, источник, `found` — без
  /// значений.
  static const secretLookupEvents = {'secrets.lookup'};

  /// События `--debug-llm-errors`: метаданные ошибки провайдера, тело ответа
  /// после маскирования ядром и одна запись при включении режима.
  static const providerErrorEvents = {
    'llm.provider_error',
    'llm.provider_error.body',
    'llm.provider_error.body_enabled',
  };

  final StringSink? _sink;

  /// `null` — без фильтра (`--verbose`); иначе только перечисленные события.
  final Set<String>? _allowed;

  static const _redactor = client.SecretRedactor();

  @override
  bool isEnabled(LogLevel level) =>
      _sink != null && level.index >= LogLevel.info.index;

  @override
  void log(
    LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) {
    final sink = _sink;
    if (sink == null || !isEnabled(level)) {
      return;
    }
    if (_allowed case final allowed? when !allowed.contains(event)) {
      return;
    }
    final redacted = _redactor.redactMap(fields);
    final line = StringBuffer('[${level.name}] $event');
    for (final MapEntry(:key, :value) in redacted.entries) {
      line.write(' $key=$value');
    }
    if (error != null) {
      // Только тип: текст ошибки мог бы цитировать ответ провайдера или
      // секрет (D6).
      line.write(' error_class=${error.runtimeType}');
    }
    sink.writeln(sanitizeTerminalText(line.toString()));
  }
}
