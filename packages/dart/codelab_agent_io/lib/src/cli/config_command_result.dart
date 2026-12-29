import 'exit_codes.dart';

/// Результат подкоманды: код выхода и строки двух потоков (D13).
///
/// Почему данные, а не печать: приложение само пишет в свои stdout/stderr,
/// а тест сравнивает вывод `codelab` и `codelab-agent` построчно.
///
/// Почему отдельный файл: результат возвращают подкоманды `config`, `mcp` и
/// `provider` и общий `ConfigEditRunner`, который они вызывают; внутри
/// `config_commands.dart` он замыкал бы цикл импортов.
final class ConfigCommandResult {
  const ConfigCommandResult({
    required this.exitCode,
    this.stdout = const [],
    this.stderr = const [],
  });

  /// [configValidExit], [configInvalidExit] или [configUsageExit].
  final int exitCode;

  /// Строки для stdout приложения (без перевода строки).
  final List<String> stdout;

  /// Строки для stderr приложения: тексты ошибок использования и сбоев.
  final List<String> stderr;
}
