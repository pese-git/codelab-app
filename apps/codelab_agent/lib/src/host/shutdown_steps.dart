import 'dart:async';

import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'host_shutdown_exception.dart';

/// Выполняет шаги остановки так, чтобы сбой одного не отменял следующие.
///
/// Почему: ошибка раннего шага (сервера, сокета) оставляла без владельца
/// сессии рантайма и процессы их MCP-серверов.
///
/// Для чего: одно правило у `AgentHost.shutdown`, `serveStdio` и `serveWs`:
/// каждый сбой пишется в `serve.shutdown.failed` (шаг и класс ошибки, без её
/// текста, §16), о первом вызывающий узнаёт в конце.
///
/// Как использовать: [run] на каждый шаг по порядку, затем [throwIfFailed].
/// [HostShutdownException] вложенной остановки второй раз в лог не пишется.
final class ShutdownSteps {
  ShutdownSteps(this._logger);

  final Logger _logger;
  (HostShutdownException, StackTrace)? _failure;

  Future<void> run(String step, FutureOr<void> Function() action) async {
    try {
      await action();
    } on HostShutdownException catch (error, stack) {
      _failure ??= (error, stack);
    } on Object catch (error, stack) {
      final errorClass = error.runtimeType.toString();
      _logger.log(
        LogLevel.error,
        'serve.shutdown.failed',
        fields: {'step': step, 'error_class': errorClass},
      );
      _failure ??= (
        HostShutdownException(step: step, errorClass: errorClass),
        stack,
      );
    }
  }

  /// Бросает [HostShutdownException] первого упавшего шага со стеком его
  /// ошибки; без сбоев ничего не делает.
  void throwIfFailed() {
    if (_failure case (final error, final stack)) {
      Error.throwWithStackTrace(error, stack);
    }
  }
}
