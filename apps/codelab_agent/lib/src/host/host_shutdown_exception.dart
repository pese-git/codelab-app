/// Остановка агента прошла все шаги, но один из них завершился ошибкой.
///
/// Почему отдельный тип: ошибка остановки доходит до `serve.failed`, где
/// пишется целиком, а текст исходной ошибки может нести путь или адрес (§16).
///
/// Для чего: сообщает вызывающему первый упавший шаг и класс его ошибки; все
/// сбои по шагам уже записаны в `serve.shutdown.failed`.
///
/// Как использовать: бросает `ShutdownSteps.throwIfFailed`, когда все шаги
/// уже выполнены, со стеком исходной ошибки. Повторять остановку не нужно.
final class HostShutdownException implements Exception {
  const HostShutdownException({required this.step, required this.errorClass});

  /// Шаг остановки: имя, с которым его выполнил `ShutdownSteps.run`.
  final String step;

  /// Имя класса исходной ошибки, без её текста.
  final String errorClass;

  @override
  String toString() => 'HostShutdownException: $step failed ($errorClass)';
}
