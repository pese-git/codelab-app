import '../llm/messages.dart';
import '../subagents/subagent_model.dart' show SubagentCallRef;

/// Показ вызова клиенту и в запросе разрешения: заголовок, места и diff.
///
/// Почему отдельный файл: эти значения входят и в контракт `AgentTool`, и в
/// события вызова; события не должны зависеть от самого контракта.
///
/// Как использовать: строит `AgentTool.present`; точка исполнения
/// раскладывает поля по `ToolCallStarted`.
final class ToolPresentation {
  const ToolPresentation({
    required this.title,
    this.locations = const [],
    this.diffs = const [],
    this.subagent,
  });

  /// Признак вызова `agent`: id и тип, зарезервированные до
  /// `ToolCallStarted` (design.md change `add-subagents-and-tasks`, D28).
  final SubagentCallRef? subagent;

  final String title;
  final List<Location> locations;
  final List<FileDiff> diffs;
}

/// Место в файле, к которому относится вызов.
final class Location {
  const Location(this.path, {this.line});

  /// Абсолютный путь.
  final String path;
  final int? line;

  @override
  bool operator ==(Object other) =>
      other is Location && other.path == path && other.line == line;

  @override
  int get hashCode => Object.hash(path, line);

  @override
  String toString() => 'Location($path${line == null ? '' : ':$line'})';
}

/// Изменение одного файла: прежний и новый текст целиком.
final class FileDiff {
  const FileDiff({
    required this.path,
    required this.oldText,
    required this.newText,
  });

  /// Абсолютный путь.
  final String path;

  /// `null` — новый файл.
  final String? oldText;
  final String newText;

  @override
  bool operator ==(Object other) =>
      other is FileDiff &&
      other.path == path &&
      other.oldText == oldText &&
      other.newText == newText;

  @override
  int get hashCode => Object.hash(path, oldText, newText);

  @override
  String toString() => 'FileDiff($path)';
}

/// Содержимое обновления вызова для клиента (= ACP `ToolCallContent`).
sealed class ToolCallContent {
  const ToolCallContent();
}

/// Обычный блок содержимого: текст или картинка.
final class ToolCallBlock extends ToolCallContent {
  const ToolCallBlock(this.block);

  final ContentBlock block;
}

/// Правка файла.
final class ToolCallDiff extends ToolCallContent {
  const ToolCallDiff(this.diff);

  final FileDiff diff;
}

/// Терминал клиента, в котором идёт команда.
final class ToolCallTerminal extends ToolCallContent {
  const ToolCallTerminal(this.terminalId);

  final String terminalId;
}
