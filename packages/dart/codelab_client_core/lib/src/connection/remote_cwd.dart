/// Абсолютный путь на машине агента (add-client-remote-workspace, D1).
///
/// Клиент не знает её ОС и не должен раскрывать переменные или проверять
/// наличие каталога локально. В ACP передаётся исходная строка [value].
final class RemoteCwd {
  const RemoteCwd._(this.value);

  final String value;

  static final _drive = RegExp(r'^[a-zA-Z]:[\\/]');
  static final _controls = RegExp(r'[\x00-\x1f\x7f-\x9f]');
  static final _windowsSeparator = RegExp(r'[\\/]');

  /// Отклоняет также корни, UNC, пути устройств и переходы между каталогами.
  static RemoteCwd? tryParse(String value) {
    final windows = _drive.hasMatch(value);
    if (!windows && (!value.startsWith('/') || value.startsWith('//'))) {
      return null;
    }
    if (_controls.hasMatch(value)) return null;
    final segments = windows
        ? value.substring(2).split(_windowsSeparator)
        : value.split('/');
    if (segments.every((segment) => segment.isEmpty) ||
        segments.contains('.') ||
        segments.contains('..')) {
      return null;
    }
    return RemoteCwd._(value);
  }

  /// Бросает [FormatException] без самого пути, чтобы не раскрывать ввод.
  factory RemoteCwd.parse(String value) =>
      tryParse(value) ??
      (throw const FormatException('Invalid remote folder.'));

  /// Только для сопоставления ответа агента. Внутренние разделители
  /// не схлопываются, регистр имён и пробелы остаются значимыми.
  bool matches(String other) =>
      tryParse(other) != null && _key(value) == _key(other);

  static String _key(String path) {
    if (_drive.hasMatch(path)) {
      path = path[0].toUpperCase() + path.substring(1).replaceAll(r'\', '/');
    }
    return path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  }

  @override
  bool operator ==(Object other) => other is RemoteCwd && value == other.value;

  @override
  int get hashCode => value.hashCode;
}
