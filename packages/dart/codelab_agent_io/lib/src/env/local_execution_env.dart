import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:meta/meta.dart';

import 'local_host_paths.dart';
import 'host_variables.dart';
import 'output_buffer.dart';
import 'process_tree.dart';

const _tailLimit = 64 * 1024;
const _pipeGrace = Duration(seconds: 1);

/// Fixed variables: commands must not wait for interactive input.
const _fixedVariables = {
  'TERM': 'dumb',
  'PAGER': 'cat',
  'GIT_PAGER': 'cat',
  'GIT_TERMINAL_PROMPT': '0',
};

/// Файлы и процессы локальной машины (`agent-core-architecture` §4.3, §4.6).
///
/// Почему: инструменты ядра работают только с POSIX-путями (`/c/proj`), а
/// `dart:io` на Windows принимает пути ОС (`C:\proj`). Окружение — единственное
/// место, где путь ядра становится путём ОС: перевод выполняет [hostPaths]
/// (`toHost`, `toCoreResolved`), а непредставимый путь — значение
/// `Err(FileError(unsupported))` до обращения к диску (ENV-1, fail-closed;
/// design.md change `unify-host-paths`, D3, D6). Путь хоста (`C:\proj`) методы
/// не принимают: сервер ACP и хосты переводят его на своей границе, а сегмент
/// вроде `a\..\..\x` Win32 прочёл бы иначе, чем ядро (PERM-11).
///
/// Для чего: `exec` возвращается не позже чем через 5 с после таймаута или
/// отмены (ENV-5); окружение команды — allowlist §4.5 плюс явные переменные
/// (ENV-6).
///
/// Как использовать: хост создаёт окружение с тем же экземпляром
/// `localHostPaths`, что передал серверу ACP (D7 «Один стиль на хост»):
/// `LocalExecutionEnv(cwd: dir, hostPaths: hostPaths)`. [cwd] принимается в
/// двух формах: путь ОС (`C:\proj`) и путь ядра (`/c/proj`, так его даёт
/// сервер ACP). Каталог, который не переводится (UNC, `C:proj`, относительный),
/// — ошибка программиста: хост проверяет его заранее функцией
/// `workingDirectoryProblem` и сообщает пользователю, поэтому конструктор
/// бросает `ArgumentError` (причина в тексте, путь — нет), а не возвращает
/// значение.
///
/// [logger] (необязательный) — логгер хоста: ошибка снимка дерева процессов
/// при остановке `exec` и `kill()` фоновой задачи пишется предупреждением
/// `exec.tree_walk_failed` без полей и текста ошибки (D13.9, мера 6); без
/// логгера ошибка не пишется.
final class LocalExecutionEnv
    implements
        ExecutionEnv,
        DirectoryListing,
        BinaryFiles,
        PathResolver,
        BackgroundShell {
  LocalExecutionEnv({
    required String cwd,
    HostPaths? hostPaths,
    String? shell,
    Map<String, String>? hostEnvironment,
    @visibleForTesting String? ps,
    Logger? logger,
  }) : this._(
         cwd,
         hostPaths ?? localHostPaths,
         shell,
         hostEnvironment,
         ps,
         logger,
       );

  LocalExecutionEnv._(
    String cwd,
    this.hostPaths,
    String? shell,
    Map<String, String>? hostEnvironment,
    this._ps,
    this._logger,
  ) : _shell = shell ?? (hostPaths.isWindows ? 'cmd.exe' : '/bin/sh'),
      _hostEnvironment = hostEnvironment ?? io.Platform.environment,
      cwd = _coreCwd(cwd, hostPaths);

  @override
  final String cwd;

  /// Правила перевода путей этого окружения; только для чтения: хост и тесты
  /// сверяют, что сервер и окружение работают с одним стилем (D7).
  final HostPaths hostPaths;
  final String _shell;
  final Map<String, String> _hostEnvironment;

  /// Путь к `ps` вместо найденного по умолчанию: шов тестов «без ps»
  /// (D13.9, мера 3); `null` — как у публичного конструктора.
  final String? _ps;

  /// Логгер хоста для `exec.tree_walk_failed` (D13.9, меры 3 и 6); `null` —
  /// ошибка снимка дерева не пишется (тесты, одноразовые окружения).
  final Logger? _logger;

  static String _coreCwd(String cwd, HostPaths hostPaths) {
    // Форма ядра (`/c/proj`) на Windows приходит от сервера ACP; `//…` — UNC в
    // записи со `/`, его отвергает `toCore` ниже.
    if (hostPaths.isWindows && cwd.startsWith('/') && !cwd.startsWith('//')) {
      return cwd;
    }
    return switch (hostPaths.toCore(cwd)) {
      Ok(:final value) => value,
      Err(:final error) => throw ArgumentError(
        'cwd is not a supported host path: ${error.reason.name}',
      ),
    };
  }

  /// Абсолютный путь ядра: относительный путь склеивается с [cwd].
  String _abs(String path) {
    if (path.startsWith('/')) {
      return path;
    }
    return cwd == '/' ? '/$path' : '$cwd/$path';
  }

  /// Путь ОС для пути ядра [path] или `null`, если на этом хосте он
  /// непредставим (`HostPaths.toHost`, D3).
  String? _host(String path) => hostPaths.toHost(_abs(path));

  static Err<T, FileError> _unsupported<T>(String path) =>
      Err(FileError(FileErrorCode.unsupported, path));

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) async {
    final bytes = await readBytes(path);
    return switch (bytes) {
      Err(:final error) => Err(error),
      Ok(:final value) => switch (decodeUtf8Strict(value)) {
        null => Err(FileError(FileErrorCode.notText, path)),
        final text => Ok(sliceLines(text, line: line, limit: limit)),
      },
    };
  }

  @override
  Future<Result<Uint8List, FileError>> readBytes(String path) async {
    final host = _host(path);
    if (host == null) {
      return _unsupported(path);
    }
    final type = await io.FileSystemEntity.type(host);
    if (type == io.FileSystemEntityType.notFound) {
      return Err(FileError(FileErrorCode.notFound, path));
    }
    if (type == io.FileSystemEntityType.directory) {
      return Err(FileError(FileErrorCode.isDirectory, path));
    }
    try {
      return Ok(await io.File(host).readAsBytes());
    } on io.FileSystemException catch (e) {
      return Err(_error(e, path));
    }
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) async {
    final host = _host(path);
    if (host == null) {
      return _unsupported(path);
    }
    if (await io.FileSystemEntity.isDirectory(host)) {
      return Err(FileError(FileErrorCode.isDirectory, path));
    }
    try {
      await io.File(host).parent.create(recursive: true);
      await io.File(host).writeAsBytes(utf8.encode(content), flush: true);
      return const Ok(null);
    } on io.FileSystemException catch (e) {
      return Err(_error(e, path));
    }
  }

  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    final host = _host(path);
    if (host == null) {
      return _unsupported(path);
    }
    final type = await io.FileSystemEntity.type(host, followLinks: false);
    if (type == io.FileSystemEntityType.notFound) {
      return Err(FileError(FileErrorCode.notFound, path));
    }
    return Ok(await _stat(_abs(path), host, type));
  }

  /// Список каталога; записи, которые путь ядра не выражает, пропускаются.
  ///
  /// Почему пропуск, а не ошибка: Win32 в обычном API может отдать имя вроде
  /// `x.` или `nul.txt`; один такой файл не должен ломать листинг всего
  /// каталога, а адресовать запись моделью всё равно нечем (D6
  /// «`LocalExecutionEnv`», spec agent-execution-env «Запись каталога вне
  /// модели путей»). Ошибка самого каталога — по-прежнему значение `Err`.
  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) async {
    final host = _host(path);
    if (host == null) {
      return _unsupported(path);
    }
    final type = await io.FileSystemEntity.type(host);
    if (type == io.FileSystemEntityType.notFound) {
      return Err(FileError(FileErrorCode.notFound, path));
    }
    if (type != io.FileSystemEntityType.directory) {
      return Err(FileError(FileErrorCode.notDirectory, path));
    }
    try {
      final entries = <FileStat>[];
      await for (final entity in io.Directory(host).list(followLinks: false)) {
        // Запись, которую путь ядра не выражает (имя, невозможное для Win32 в
        // обычном API), модели не показывается: адресовать её всё равно нечем.
        final core = switch (hostPaths.toCore(entity.path)) {
          Ok(:final value) => value,
          Err() => null,
        };
        if (core == null) {
          continue;
        }
        final entityType = await io.FileSystemEntity.type(
          entity.path,
          followLinks: false,
        );
        entries.add(await _stat(core, entity.path, entityType));
      }
      entries.sort((a, b) => a.path.compareTo(b.path));
      return Ok(entries);
    } on io.FileSystemException catch (e) {
      return Err(_error(e, path));
    }
  }

  @override
  Future<Result<String, FileError>> realpath(String path) async {
    final host = _host(path);
    if (host == null) {
      return _unsupported(path);
    }
    try {
      final resolved = await io.File(host).resolveSymbolicLinks();
      // `resolveSymbolicLinks` на Windows может вернуть `\?\C:\…`;
      // `toCoreResolved` снимает префикс, а UNC и тома без буквы отклоняет:
      // отказ — значение, а не путь, который ядро не сможет проверить (D3,
      // D6 «Ошибка realpath»).
      return switch (hostPaths.toCoreResolved(resolved)) {
        Ok(:final value) => Ok(value),
        Err() => _unsupported(path),
      };
    } on io.FileSystemException catch (e) {
      return Err(_error(e, path));
    }
  }

  Future<FileStat> _stat(
    String path,
    String host,
    io.FileSystemEntityType type,
  ) async {
    final kind = switch (type) {
      io.FileSystemEntityType.file => FileType.file,
      io.FileSystemEntityType.directory => FileType.directory,
      io.FileSystemEntityType.link => FileType.link,
      _ => FileType.other,
    };
    if (kind == FileType.link) {
      return FileStat(path: path, type: kind);
    }
    final stat = await io.FileStat.stat(host);
    return FileStat(
      path: path,
      type: kind,
      size: kind == FileType.file ? stat.size : null,
      modified: stat.modified.toUtc(),
    );
  }

  static FileError _error(io.FileSystemException e, String path) =>
      switch (e.osError?.errorCode) {
        2 => FileError(FileErrorCode.notFound, path),
        13 || 1 => FileError(FileErrorCode.permissionDenied, path),
        20 => FileError(FileErrorCode.notDirectory, path),
        21 => FileError(FileErrorCode.isDirectory, path),
        _ => FileError(FileErrorCode.io, path, e.message),
      };

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) async {
    final watch = Stopwatch()..start();
    final started = await _start(command, options.cwd, options.env);
    if (started case Err(:final error)) {
      return Err(error);
    }
    final process = (started as Ok<io.Process, ExecError>).value;
    final buffer = OutputBuffer(options.outputByteLimit);
    void onChunk(String chunk) {
      buffer.add(chunk);
      options.onOutput?.call(chunk);
    }

    final decoder = Utf8Decoder(allowMalformed: true);
    final subscriptions = [
      process.stdout.transform(decoder).listen(onChunk),
      process.stderr.transform(decoder).listen(onChunk),
    ];
    final pipes = [for (final s in subscriptions) s.asFuture<void>()];
    final ended = Completer<_End>();
    process.exitCode.then((code) {
      if (!ended.isCompleted) {
        ended.complete(_Exited(code));
      }
    });
    final timer = options.timeout == null
        ? null
        : Timer(options.timeout!, () {
            if (!ended.isCompleted) {
              ended.complete(const _TimedOut());
            }
          });
    options.cancel.onCancel.then((_) {
      if (!ended.isCompleted) {
        ended.complete(const _Cancelled());
      }
    });
    final end = await ended.future;
    timer?.cancel();
    if (end is! _Exited) {
      // Остановка корня не зависит от `ps` (D13.9, мера 3): ошибка снимка
      // означает лишь необойдённых потомков, а результат остаётся обычным
      // таймаутом или отменой (D10), а не исключением из `exec`.
      try {
        await terminateTree(process, ps: _ps);
      } on Object {
        // Корень уже остановлен по handle; потомки не обойдены. Без полей и
        // текста ошибки: в нём мог бы оказаться путь `ps` (D9, D13.9).
        _logTreeWalkFailed(_logger);
      }
    }
    // A grandchild may inherit a pipe and keep it open: unsubscribe after
    // the grace period (§4.6, step 7).
    await Future.wait(pipes).timeout(_pipeGrace, onTimeout: () => const []);
    for (final s in subscriptions) {
      await s.cancel();
    }
    watch.stop();
    return switch (end) {
      _Exited(:final code) => Ok(
        ExecResult(
          exitCode: code >= 0 ? code : null,
          signal: code < 0 ? 'SIG${-code}' : null,
          output: buffer.text,
          truncated: buffer.truncated,
          duration: watch.elapsed,
        ),
      ),
      _TimedOut() => Err(
        ExecError(
          ExecErrorCode.timeout,
          outputTail: buffer.tail(_tailLimit),
          duration: watch.elapsed,
        ),
      ),
      _Cancelled() => Err(
        ExecError(
          ExecErrorCode.aborted,
          outputTail: buffer.tail(_tailLimit),
          duration: watch.elapsed,
        ),
      ),
    };
  }

  /// Общий с [exec] запуск процесса: перевод каталога в путь ОС, shell,
  /// окружение (allowlist §4.5 плюс [extra], ENV-6) и закрытый `stdin`.
  ///
  /// Почему общий: фоновый [spawn] обязан строить окружение и `cwd` так же, как
  /// `exec` (design.md change `add-background-jobs`, D3), и дублировать эти
  /// правила нельзя. Сбои — значения `Err(ExecError)` (ENV-1).
  Future<Result<io.Process, ExecError>> _start(
    String command,
    String cwd,
    Map<String, String> extra,
  ) async {
    final dir = _host(cwd);
    if (dir == null) {
      // Каталог непредставим на хосте (`/` без диска, сегмент Win32): процесс
      // не запускается, диска не касаемся (D3, fail-closed).
      return const Err(
        ExecError(
          ExecErrorCode.spawnFailed,
          message: 'working directory is not supported',
        ),
      );
    }
    if (!await io.Directory(dir).exists()) {
      return const Err(
        ExecError(
          ExecErrorCode.spawnFailed,
          message: 'working directory does not exist',
        ),
      );
    }
    final io.Process process;
    try {
      process = await io.Process.start(
        _shell,
        hostPaths.isWindows ? ['/d', '/s', '/c', command] : ['-c', command],
        workingDirectory: dir,
        environment: _environment(extra),
        includeParentEnvironment: false,
      );
    } on io.ProcessException catch (e) {
      final missing = !hostPaths.isWindows && !await io.File(_shell).exists();
      return Err(
        ExecError(
          missing ? ExecErrorCode.shellUnavailable : ExecErrorCode.spawnFailed,
          message: e.message,
        ),
      );
    }
    unawaited(process.stdin.close().catchError((Object _) {}));
    return Ok(process);
  }

  /// Фоновый запуск (`BackgroundShell`, design.md change
  /// `add-background-jobs`, D3): возвращается сразу после старта процесса.
  ///
  /// Вывод идёт потоком [_LocalBackgroundProcess.chunks], остановка — через
  /// `terminateTree` (§4.6, шаг 6).
  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async => switch (await _start(command, options.cwd, options.env)) {
    Ok(:final value) => Ok(_LocalBackgroundProcess(value, _ps, _logger)),
    Err(:final error) => Err(error),
  };

  Map<String, String> _environment(Map<String, String> extra) => {
    for (final name in hostEnvironmentAllowlist) name: ?_hostEnvironment[name],
    ..._fixedVariables,
    ...extra,
  };
}

sealed class _End {
  const _End();
}

final class _Exited extends _End {
  const _Exited(this.code);

  final int code;
}

final class _TimedOut extends _End {
  const _TimedOut();
}

final class _Cancelled extends _End {
  const _Cancelled();
}

/// Локальный фоновый процесс ([BackgroundProcess]).
///
/// Почему: фоновая задача не ждёт выхода в `exec`, поэтому подписки на пайпы,
/// выход и остановку держит объект. Внук, унаследовавший пайп, не должен
/// держать задачу: после выхода процесса подписки снимаются не позже
/// [_pipeGrace] (§4.6, шаг 7).
///
/// Как использовать: владелец слушает [chunks] (однократно), ждёт [exited],
/// зовёт [kill] и [release]; оба идемпотентны. Выход определяется по
/// `exitCode` процесса: отрицательный код — сигнал.
final class _LocalBackgroundProcess implements BackgroundProcess {
  _LocalBackgroundProcess(this._process, this._ps, this._logger) {
    final decoder = Utf8Decoder(allowMalformed: true);
    // Два пайпа в один поток: порядок чанков — порядок поступления.
    _subscriptions = [
      _process.stdout.transform(decoder).listen(_chunks.add, onError: (_) {}),
      _process.stderr
          .transform(Utf8Decoder(allowMalformed: true))
          .listen(_chunks.add, onError: (_) {}),
    ];
    _pipes = [for (final s in _subscriptions) s.asFuture<void>()];
    _exited = _process.exitCode.then((code) async {
      await _drain();
      return ExecExit(
        exitCode: code >= 0 ? code : null,
        signal: code < 0 ? 'SIG${-code}' : null,
      );
    });
  }

  final io.Process _process;
  final String? _ps;
  final Logger? _logger;
  final _chunks = StreamController<String>();
  late final List<StreamSubscription<String>> _subscriptions;
  late final List<Future<void>> _pipes;
  late final Future<ExecExit> _exited;
  Future<void>? _killing;
  Future<void>? _draining;

  @override
  BackgroundEnvKind get kind => BackgroundEnvKind.local;

  @override
  BackgroundOutputSource get outputSource => BackgroundOutputSource.stream;

  @override
  int? get pid => _process.pid;

  @override
  String? get terminalId => null;

  /// У локального процесса вывод идёт потоком [chunks]; менеджер `snapshot()`
  /// не зовёт (design.md change `add-background-jobs`, D15.2).
  @override
  Future<Result<TerminalSnapshot, ExecError>> snapshot() async =>
      const Err(ExecError(ExecErrorCode.unknown));

  @override
  Stream<String> get chunks => _chunks.stream;

  @override
  Future<ExecExit> get exited => _exited;

  /// Дожидается пайпов не дольше [_pipeGrace], затем отписывается и закрывает
  /// поток чанков (один раз).
  Future<void> _drain() => _draining ??= () async {
    await Future.wait(_pipes).timeout(_pipeGrace, onTimeout: () => const []);
    for (final s in _subscriptions) {
      await s.cancel();
    }
    // Не `await`: `close()` одноподписчикового контроллера без слушателя не
    // завершается, а владелец может освободить процесс, так и не подписавшись
    // (гонка «spawn ↔ закрытие», design.md change `add-background-jobs`, D4).
    if (!_chunks.isClosed) {
      unawaited(_chunks.close());
    }
  }();

  /// Корень останавливается по handle даже без `ps`; тогда `kill()`
  /// завершается ошибкой снимка — потомки не обойдены, и менеджер пишет
  /// `job.kill_failed` (D13.9, мера 3, D4). Ошибка снимка пишется ещё и здесь
  /// как `exec.tree_walk_failed` (без полей и текста), потом пробрасывается.
  @override
  Future<void> kill() => _killing ??= _terminate();

  Future<void> _terminate() async {
    try {
      await terminateTree(_process, ps: _ps);
    } on Object {
      _logTreeWalkFailed(_logger);
      rethrow;
    }
  }

  @override
  Future<void> release() => _drain();
}

/// Предупреждение об ошибке снимка дерева процессов (D13.9, меры 3 и 6):
/// корень остановлен по handle, не обойдены только потомки. Без полей, текста
/// ошибки и стека: в них мог бы оказаться путь `ps` или текст ОС.
void _logTreeWalkFailed(Logger? logger) =>
    logger?.log(LogLevel.warning, 'exec.tree_walk_failed');
