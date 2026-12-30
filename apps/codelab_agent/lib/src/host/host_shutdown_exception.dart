/// Остановка хоста прошла все шаги, но один из них завершился ошибкой.
///
/// Почему отдельный тип: ошибка остановки доходит до `serve.failed`, где
/// пишется целиком, а текст исходной ошибки может нести путь или адрес (§16).
///
/// Для чего: сообщает вызывающему первый упавший шаг и класс его ошибки; все
/// сбои по шагам уже записаны в `serve.shutdown.failed`.
///
/// Как использовать: бросает только `AgentHost.shutdown`, уже освободив
/// ресурсы, со стеком исходной ошибки. Повторять `shutdown` не нужно.
final class HostShutdownException implements Exception {
  const HostShutdownException({required this.step, required this.errorClass});

  /// Шаг остановки: `server`, `runtime`, `config_source` или `http`.
  final String step;

  /// Имя класса исходной ошибки, без её текста.
  final String errorClass;

  @override
  String toString() => 'HostShutdownException: $step failed ($errorClass)';
}
