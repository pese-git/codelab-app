import 'package:codelab_client_acp/codelab_client_acp.dart';

/// Журнал, запоминающий события `info`/`warning` (остальное не нужно).
/// Журнал-запись для тестов: хранит события `info`/`warning` с контекстом.
final class RecordingLogger implements Logger {
  RecordingLogger([Map<String, Object?>? context, List<LogEntry>? sink])
    : _context = context ?? const {},
      entries = sink ?? [];

  final Map<String, Object?> _context;
  final List<LogEntry> entries;

  @override
  Logger bind(Map<String, Object?> context) =>
      RecordingLogger({..._context, ...context}, entries);

  @override
  Logger withCorrelation({
    String? sessionId,
    String? requestId,
    int? connectionGeneration,
    String? toolCallId,
    String? messageId,
    String? operationId,
  }) => this;

  void _add(String level, String? event, Map<String, Object?>? context) =>
      entries.add(LogEntry(level, event, {..._context, ...?context}));

  @override
  void trace(String? event, {Map<String, Object?>? context}) {}
  @override
  void debug(String? event, {Map<String, Object?>? context}) {}
  @override
  void info(String? event, {Map<String, Object?>? context}) =>
      _add('info', event, context);
  @override
  void warning(String? event, {Map<String, Object?>? context}) =>
      _add('warning', event, context);
  @override
  void error(String? event, {Map<String, Object?>? context}) {}
  @override
  void critical(String? event, {Map<String, Object?>? context}) {}
}

final class LogEntry {
  LogEntry(this.level, this.event, this.context);
  final String level;
  final String? event;
  final Map<String, Object?> context;
}

/// Журнал, бросающий при записи: сбой журнала не должен мешать завершению.
final class ThrowingLogger extends RecordingLogger {
  @override
  Logger bind(Map<String, Object?> context) => this;

  @override
  void info(String? event, {Map<String, Object?>? context}) =>
      throw StateError('logger down');

  @override
  void warning(String? event, {Map<String, Object?>? context}) =>
      throw StateError('logger down');
}
