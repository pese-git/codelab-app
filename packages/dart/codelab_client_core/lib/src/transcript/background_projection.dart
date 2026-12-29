import 'transcript_item.dart';

/// Состояние вывода одной фоновой задачи модели B для проектора.
///
/// Почему: проектор строит `ToolCallView` из `AcpSession`, а вывод задачи
/// несут отдельные уведомления агента; владелец (`BackgroundOutputs`) отдаёт
/// проектору уже готовые значения (design.md change
/// `stream-background-job-output`, D17).
///
/// Для чего: пара «представление вывода + можно ли остановить» по `jobId`.
/// Сравнивается по значению, чтобы инкрементальный проектор не
/// перепроецировал ход, если вывод не изменился.
final class LocalBackgroundView {
  const LocalBackgroundView({required this.output, required this.canStop});

  final BackgroundJobOutputView output;

  /// Задача не завершена (без учёта согласования `background`, его добавляет
  /// [BackgroundProjection.negotiated]).
  final bool canStop;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LocalBackgroundView &&
          other.output == output &&
          other.canStop == canStop;

  @override
  int get hashCode => Object.hash(output, canStop);
}

/// Вход проектора по фоновым задачам: согласование и вывод по `jobId`.
///
/// Почему: UI получает вывод только через `ToolCallView` (D17, D21), поэтому
/// join «метка вызова + состояние вывода» делает проектор — один на app и CLI.
///
/// Для чего: неизменяемый снимок; владелец создаёт новый экземпляр, только
/// когда что-то изменилось, поэтому проектор сравнивает экземпляры по
/// идентичности (как снимки терминалов STO, D2).
///
/// Как использовать: `TranscriptProjector.apply(session, background: …)`;
/// [none] — без расширения (тесты проектора, агент без `background`).
final class BackgroundProjection {
  const BackgroundProjection({
    this.negotiated = false,
    this.jobs = const <String, LocalBackgroundView>{},
  });

  static const none = BackgroundProjection();

  /// Расширение `background` согласовано на текущем соединении (D14): без
  /// него поток агента не показывается и остановка недоступна.
  final bool negotiated;

  /// Представления задач `kind: "local"` по `jobId` метки вызова.
  final Map<String, LocalBackgroundView> jobs;
}
