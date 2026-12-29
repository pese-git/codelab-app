import '../llm/messages.dart';
import '../tools/agent_tool.dart';
import 'agent_events.dart';

/// После валидации, до исполнения; первый [Block] останавливает цепочку.
/// Первым звеном всегда стоит проверка разрешений (PERM-1).
typedef BeforeToolCallHook =
    Future<Block?> Function(
      ToolCall call,
      Map<String, Object?> args,
      ToolContext ctx,
    );

/// После исполнения, до `ToolCallFinished`; переопределяет результат по
/// полям.
typedef AfterToolCallHook =
    Future<ResultOverride?> Function(
      ToolCall call,
      ToolExecutionResult result,
      bool isError,
    );

/// Отказ в исполнении вызова: возвращает [BeforeToolCallHook].
///
/// Почему отдельно от `loop_config.dart`: хуки вызывает точка исполнения
/// инструментов, а конфигурация хода сама хранит эту точку; общий файл
/// замыкал бы цикл `loop_config → executor → loop_config`.
final class Block {
  const Block(this.reason, {this.outcome = ToolOutcome.rejected});

  /// Текст результата-ошибки для модели.
  final String reason;
  final ToolOutcome outcome;
}

/// Переопределение результата вызова из [AfterToolCallHook]; `null` в поле
/// оставляет исходное значение.
final class ResultOverride {
  const ResultOverride({this.content, this.isError});

  final List<ContentBlock>? content;
  final bool? isError;
}
