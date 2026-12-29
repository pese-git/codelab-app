import 'package:codelab_agent_core/codelab_agent_core.dart';

/// A [MemoryExecutionEnv] with symbolic links: [links] maps a link path to
/// its absolute target. Implements [PathResolver] and records every call
/// except `stat` and `realpath` in [operations].
final class ResolvingEnv
    implements ExecutionEnv, DirectoryListing, PathResolver {
  ResolvingEnv(this.inner, {this.links = const {}});

  final MemoryExecutionEnv inner;
  final Map<String, String> links;
  final operations = <String>[];

  String _resolve(String path) {
    var current = path;
    for (var i = 0; i < 8; i++) {
      String? next;
      for (final MapEntry(key: link, value: target) in links.entries) {
        if (current == link || current.startsWith('$link/')) {
          next = target + current.substring(link.length);
          break;
        }
      }
      if (next == null) {
        return current;
      }
      current = next;
    }
    return current;
  }

  @override
  String get cwd => inner.cwd;

  @override
  Future<Result<String, FileError>> realpath(String path) async {
    final real = _resolve(path);
    return switch (await inner.stat(real)) {
      Ok() => Ok(real),
      Err(:final error) => Err(error),
    };
  }

  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    if (links.containsKey(path)) {
      return Ok(FileStat(path: path, type: FileType.link));
    }
    return inner.stat(_resolve(path));
  }

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) {
    operations.add('readText $path');
    return inner.readText(_resolve(path), line: line, limit: limit);
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) {
    operations.add('writeText $path');
    return inner.writeText(_resolve(path), content);
  }

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) {
    operations.add('listDir $path');
    return inner.listDir(_resolve(path));
  }

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) {
    operations.add('exec ${options.cwd}');
    return inner.exec(command, options);
  }
}

/// A recording env without optional capabilities.
final class PlainEnv implements ExecutionEnv {
  PlainEnv(this.inner);

  final MemoryExecutionEnv inner;
  final operations = <String>[];

  @override
  String get cwd => inner.cwd;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) {
    operations.add('readText $path');
    return inner.readText(path, line: line, limit: limit);
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) {
    operations.add('writeText $path');
    return inner.writeText(path, content);
  }

  @override
  Future<Result<FileStat, FileError>> stat(String path) {
    operations.add('stat $path');
    return inner.stat(path);
  }

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) {
    operations.add('exec ${options.cwd}');
    return inner.exec(command, options);
  }
}

FileErrorCode? fileErrorOf(Result<Object?, FileError> result) =>
    switch (result) {
      Ok() => null,
      Err(:final error) => error.code,
    };

/// [MemoryExecutionEnv] с `PathResolver`, у которого `realpath` отказывает
/// (`Err(FileError(unsupported))`) для путей под [failRealpathUnder], хотя
/// `stat` этих путей проходит.
///
/// Почему: на Windows `LocalExecutionEnv.realpath` отказывает, когда
/// `resolveSymbolicLinks` вернул путь, непредставимый в ядре (UNC,
/// `\?\Volume{…}`; `HostPaths.toCoreResolved`, design.md change
/// `unify-host-paths`, D3). `BoundedEnv` обязан считать это отказом, а не
/// проверять лексический путь (D6 «Ошибка realpath»).
///
/// Как использовать: [failRealpathUnder] — пути, сами и всё под ними;
/// остальные пути разрешаются как в обычной памяти. Все вызовы чтения и
/// записи попадают в [operations] — по нему тест проверяет, что внутренний env
/// операции не получил (ENV-3).
final class FailingRealpathEnv
    implements ExecutionEnv, DirectoryListing, PathResolver {
  FailingRealpathEnv(
    this.inner, {
    this.failRealpathUnder = const {},
    this.danglingLinks = const {},
  });

  final MemoryExecutionEnv inner;
  final Set<String> failRealpathUnder;

  /// Висячие ссылки: `stat` видит запись типа `link`, а `realpath` отвечает
  /// `notFound` (как `LocalExecutionEnv` на POSIX для ссылки в никуда). Путь —
  /// сама ссылка и всё под ней.
  final Set<String> danglingLinks;
  final operations = <String>[];

  bool _isDangling(String path) =>
      danglingLinks.any((link) => path == link || path.startsWith('$link/'));

  @override
  String get cwd => inner.cwd;

  @override
  Future<Result<String, FileError>> realpath(String path) async {
    if (_isDangling(path)) return Err(FileError(FileErrorCode.notFound, path));
    for (final bad in failRealpathUnder) {
      if (path == bad || path.startsWith('$bad/')) {
        return Err(FileError(FileErrorCode.unsupported, path));
      }
    }
    return switch (await inner.stat(path)) {
      Ok() => Ok(path),
      Err(:final error) => Err(error),
    };
  }

  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    // Сама ссылка видна как `link`; под ней `stat` отвечает как обычно: путь
    // уже отклонён по `realpath` ссылки-префикса.
    if (danglingLinks.contains(path)) {
      return Ok(FileStat(path: path, type: FileType.link));
    }
    return inner.stat(path);
  }

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) {
    operations.add('readText $path');
    return inner.readText(path, line: line, limit: limit);
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) {
    operations.add('writeText $path');
    return inner.writeText(path, content);
  }

  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) {
    operations.add('listDir $path');
    return inner.listDir(path);
  }

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) {
    operations.add('exec ${options.cwd}');
    return inner.exec(command, options);
  }
}
