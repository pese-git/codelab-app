import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:codelab_agent_core/testing.dart';

/// Журнал теста: записывает события, ждёт нужное и по просьбе ломает
/// запись одного события (имитация сбоя сборки после создания источника).
final class SignalLogger implements Logger {
  SignalLogger({this.failOn});

  final _inner = RecordingLogger();
  List<LogRecord> get records => _inner.records;
  List<LogRecord> eventsOf(String event) => _inner.eventsOf(event);

  @override
  bool isEnabled(LogLevel level) => _inner.isEnabled(level);

  final String? failOn;
  final _waiters = <(bool Function(String), Completer<void>)>[];

  /// Завершается при ближайшей записи события, подходящего под [match].
  Future<void> next(bool Function(String event) match) {
    final completer = Completer<void>();
    _waiters.add((match, completer));
    return completer.future;
  }

  @override
  void log(
    LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) {
    if (event == failOn) {
      throw StateError('injected failure');
    }
    _inner.log(level, event, fields: fields, error: error, stack: stack);
    for (final (match, completer) in [..._waiters]) {
      if (match(event) && !completer.isCompleted) {
        completer.complete();
      }
    }
  }
}
