import '../llm/messages.dart';
import '../llm/usage.dart';

/// Итог шага цикла: ответ модели, результаты его вызовов и расход.
///
/// Почему отдельный файл: тип нужен и событию `StepEnded`, и хукам
/// `loop_config.dart`; из общего листа события не зависят от конфигурации
/// хода.
///
/// Как использовать: создаёт только цикл; `StepEnded.result` и
/// `PrepareNextStepHook` его читают.
final class StepResult {
  StepResult({
    required this.stepIndex,
    required this.response,
    required List<ToolResultMessage> results,
    required this.usage,
  }) : results = List.unmodifiable(results);

  final int stepIndex;
  final AssistantMessage response;

  /// В порядке вызовов [response].
  final List<ToolResultMessage> results;
  final Usage usage;
}
