import 'dart:typed_data';

import '../util/posix_path.dart';
import '../util/result.dart';
import 'background_shell.dart';
import 'execution_env.dart';

/// Граница рабочей папки (`agent-core-architecture` §4.4).
///
/// Почему: инструменты получают пути от модели, и путь вроде `../../etc` или
/// ссылка наружу не должны выводить агента за корень сессии; обход границы в
/// обход этой обёртки запрещён (ENV-2).
///
/// Для чего: декоратор отклоняет любой путь вне корня сессии до того, как
/// внутренний env увидит операцию (ENV-3).
///
/// Как использовать: хост оборачивает env один раз при открытии сессии.
/// Путь нормализуется от корня; если внутренний env умеет раскрывать ссылки,
/// раскрывается самый длинный существующий префикс, поэтому ссылка наружу
/// ловится, а новый файл за ссылкой внутрь корня принимается. Сравнение
/// идёт по сегментам: `/proj_evil` не лежит в `/proj`. Внутренний env
/// получает нормализованный, а не раскрытый путь, чтобы сообщения показывали
/// путь так, как его видит пользователь.
abstract final class BoundedEnv {
  /// Оборачивает [inner] границей [root]. Результат реализует опциональную
  /// возможность, только если её реализует [inner] (ENV-4).
  ///
  /// Корни только для чтения (design.md change `add-agent-skills`, D5, D17;
  /// SKL-9): [readOnlyRoots] — канонические каталоги загруженных навыков вне
  /// [root]; чтение из них идёт в [readOnlyFs] (файловая система процесса
  /// агента — клиент ACP может не видеть этот каталог), запись — всегда
  /// `outsideWorkspace` до обращения к любому env (ENV-3). [execInReadOnlyRoots]
  /// разрешает `ExecOptions.cwd` в таком корне, только если внутренний env
  /// исполняет команды на той же машине, что [readOnlyFs]. Без [readOnlyFs]
  /// корни игнорируются: поведение прежнее. Корни раскрываются `realpath`
  /// через [readOnlyFs] один раз при создании.
  static Future<ExecutionEnv> wrap(
    ExecutionEnv inner,
    String root, {
    List<String> readOnlyRoots = const [],
    ExecutionEnv? readOnlyFs,
    bool execInReadOnlyRoots = false,
  }) async {
    final normalized = normalizePath('/', root)!;
    final resolver = inner is PathResolver ? inner as PathResolver : null;
    var realRoot = normalized;
    if (resolver != null) {
      if (await resolver.realpath(normalized) case Ok(:final value)) {
        realRoot = normalizePath('/', value)!;
      }
    }
    final roots = <_RoRoot>[];
    if (readOnlyFs != null) {
      for (final raw in readOnlyRoots) {
        final lexical = normalizePath('/', raw);
        if (lexical == null) {
          continue;
        }
        var real = lexical;
        if (readOnlyFs is PathResolver) {
          if (await (readOnlyFs as PathResolver).realpath(lexical) case Ok(
            :final value,
          )) {
            real = normalizePath('/', value)!;
          }
        }
        roots.add(_RoRoot(lexical, real));
      }
    }
    final guard = _Guard(
      inner,
      normalized,
      realRoot,
      resolver,
      roots,
      roots.isEmpty ? null : readOnlyFs,
      execInReadOnlyRoots,
    );
    // ENV-4: каждая опциональная возможность видна у обёртки, только если она
    // есть у внутреннего env; `BackgroundShell` — четвёртый признак выбора
    // варианта (design.md change `add-background-jobs`, D3).
    return switch ((
      inner is DirectoryListing,
      inner is BinaryFiles,
      resolver != null,
      inner is BackgroundShell,
    )) {
      (false, false, false, false) => _Bounded(guard),
      (true, false, false, false) => _BoundedL(guard),
      (false, true, false, false) => _BoundedB(guard),
      (false, false, true, false) => _BoundedR(guard),
      (true, true, false, false) => _BoundedLB(guard),
      (true, false, true, false) => _BoundedLR(guard),
      (false, true, true, false) => _BoundedBR(guard),
      (true, true, true, false) => _BoundedLBR(guard),
      (false, false, false, true) => _BoundedS(guard),
      (true, false, false, true) => _BoundedLS(guard),
      (false, true, false, true) => _BoundedBS(guard),
      (false, false, true, true) => _BoundedRS(guard),
      (true, true, false, true) => _BoundedLBS(guard),
      (true, false, true, true) => _BoundedLRS(guard),
      (false, true, true, true) => _BoundedBRS(guard),
      (true, true, true, true) => _BoundedLBRS(guard),
    };
  }
}

/// Корень только для чтения: нормализованная и реальная формы.
final class _RoRoot {
  const _RoRoot(this.lexical, this.real);

  final String lexical, real;
}

/// Путь, прошедший проверку: [abs] и env, которому уходит операция.
/// [readOnly] — путь в корне только для чтения (операция идёт в `readOnlyFs`).
final class _Target {
  const _Target(this.abs, {this.readOnly = false});

  final String abs;
  final bool readOnly;
}

final class _Guard {
  _Guard(
    this.inner,
    this.root,
    this.realRoot,
    this.resolver,
    this.roRoots,
    this.fs,
    this.execInRo,
  );

  final ExecutionEnv inner;
  final String root, realRoot;
  final PathResolver? resolver;
  final List<_RoRoot> roRoots;

  /// `readOnlyFs`; `null`, если корней нет.
  final ExecutionEnv? fs;
  final bool execInRo;

  /// The normalized path when it is inside the root, otherwise `null`.
  Future<String?> check(String path) async {
    final abs = normalizePath(root, path);
    if (abs == null) {
      return null;
    }
    final real = await _resolve(abs, inner, resolver);
    return real != null && isInside(realRoot, real) ? abs : null;
  }

  /// Классификация пути (D17): рабочая папка, затем корень только для
  /// чтения, затем прежняя проверка (ссылка извне в рабочую папку принимается).
  /// Внутренний env пути корня только для чтения не видит — ни `stat`, ни
  /// `realpath`.
  Future<_Target?> target(String path) async {
    final abs = normalizePath(root, path);
    if (abs == null) {
      return null;
    }
    if (!isInside(root, abs) && !isInside(realRoot, abs)) {
      for (final ro in roRoots) {
        if (isInside(ro.lexical, abs) || isInside(ro.real, abs)) {
          final fs = this.fs!;
          final real = await _resolve(
            abs,
            fs,
            fs is PathResolver ? fs as PathResolver : null,
          );
          // Реальный путь обязан остаться в том же корне: ссылка наружу — нет;
          // ошибка `realpath` (`null`) — тоже отказ.
          return real != null &&
                  (isInside(ro.real, real) || isInside(ro.lexical, real))
              ? _Target(abs, readOnly: true)
              : null;
        }
      }
    }
    return await check(path) == null ? null : _Target(abs);
  }

  /// Путь лексически лежит в корне только для чтения (и вне рабочей папки):
  /// запись туда отклоняется сразу, без `stat` и `realpath` любого env
  /// (ENV-3, D17).
  bool isReadOnlyPath(String path) {
    final abs = normalizePath(root, path);
    if (abs == null || isInside(root, abs) || isInside(realRoot, abs)) {
      return false;
    }
    return roRoots.any(
      (r) => isInside(r.lexical, abs) || isInside(r.real, abs),
    );
  }

  /// Env, которому уходит операция над [target].
  ExecutionEnv envOf(_Target target) => target.readOnly ? fs! : inner;

  /// Реальный путь [abs]: самый длинный существующий префикс раскрывается
  /// `realpath`, несуществующий остаток приклеивается как есть.
  ///
  /// Почему `null`: если `stat` префикса прошёл, а `realpath` вернул `Err`
  /// (любой код, в том числе `unsupported` от `HostPaths.toCoreResolved` для
  /// UNC или тома без буквы), лексическая проверка стала бы fail-open: junction
  /// внутри корня, ведущий наружу, прошёл бы как путь внутри корня. Поэтому
  /// цель отклоняется как `outsideWorkspace` до операции над ней (ENV-3;
  /// design.md change `unify-host-paths`, D6 «Ошибка realpath»). Если
  /// `realpath` корня не удался, а корень существует, подъём любой цели
  /// доходит до того же префикса — цель отклоняется, отдельного правила в
  /// `wrap` не нужно. Не меняется: подъём к предку при `Err` от `stat` и
  /// лексический результат при недоступном `/` — несуществующий путь
  /// разрешать нечем.
  Future<String?> _resolve(
    String abs,
    ExecutionEnv env,
    PathResolver? resolver,
  ) async {
    if (resolver == null) {
      return abs;
    }
    var prefix = abs;
    final rest = <String>[];
    while (true) {
      if (await env.stat(prefix) case Ok()) {
        if (await resolver.realpath(prefix) case Ok(:final value)) {
          final resolved = normalizePath('/', value)!;
          return rest.isEmpty
              ? resolved
              : normalizePath(resolved, rest.reversed.join('/'))!;
        }
        return null;
      }
      if (prefix == '/') {
        return abs;
      }
      rest.add(prefix.substring(prefix.lastIndexOf('/') + 1));
      prefix = parentOf(prefix);
    }
  }
}

Err<T, FileError> _outside<T>(String path) =>
    Err(FileError(FileErrorCode.outsideWorkspace, path));

Err<T, FileError> _unsupported<T>(String path) =>
    Err(FileError(FileErrorCode.unsupported, path));

base class _Bounded implements ExecutionEnv {
  _Bounded(this._guard);

  final _Guard _guard;

  @override
  String get cwd => _guard.root;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) async {
    final t = await _guard.target(path);
    return t == null
        ? _outside(path)
        : _guard.envOf(t).readText(t.abs, line: line, limit: limit);
  }

  @override
  Future<Result<void, FileError>> writeText(String path, String content) async {
    // Корень только для чтения: запись не доходит ни до одного env (ENV-3),
    // в том числе до `stat`/`realpath` проверки пути.
    if (_guard.isReadOnlyPath(path)) {
      return _outside(path);
    }
    final t = await _guard.target(path);
    return t == null || t.readOnly
        ? _outside(path)
        : _guard.inner.writeText(t.abs, content);
  }

  @override
  Future<Result<FileStat, FileError>> stat(String path) async {
    final t = await _guard.target(path);
    return t == null ? _outside(path) : _guard.envOf(t).stat(t.abs);
  }

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) async {
    final target = await _execTarget(options.cwd);
    return switch (target) {
      Err(:final error) => Err(error),
      Ok(:final value) => _guard.inner.exec(
        command,
        options.copyWith(cwd: value),
      ),
    };
  }

  /// Проверка `cwd` исполнения — единая для `exec` и фонового `spawn`
  /// (ENV-2, ENV-3): путь вне корня, ссылка наружу и корень только для чтения
  /// при `execInReadOnlyRoots: false` дают `outsideWorkspace` до запуска.
  /// Второй копии правила нет: `spawn` не может оказаться мягче `exec`.
  Future<Result<String, ExecError>> _execTarget(String cwd) async {
    final t = await _guard.target(cwd);
    if (t == null || (t.readOnly && !_guard.execInRo)) {
      return Err(
        ExecError(
          ExecErrorCode.outsideWorkspace,
          message: 'working directory is outside the workspace: $cwd',
        ),
      );
    }
    return Ok(t.abs);
  }
}

base mixin _Listing on _Bounded implements DirectoryListing {
  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) async {
    final t = await _guard.target(path);
    if (t == null) {
      return _outside(path);
    }
    // ENV-4: возможность корня только для чтения — по `readOnlyFs`.
    return switch (_guard.envOf(t)) {
      final DirectoryListing env => env.listDir(t.abs),
      _ => Future.value(_unsupported(path)),
    };
  }
}

base mixin _Binary on _Bounded implements BinaryFiles {
  @override
  Future<Result<Uint8List, FileError>> readBytes(String path) async {
    final t = await _guard.target(path);
    if (t == null) {
      return _outside(path);
    }
    return switch (_guard.envOf(t)) {
      final BinaryFiles env => env.readBytes(t.abs),
      _ => Future.value(_unsupported(path)),
    };
  }
}

base mixin _Resolver on _Bounded implements PathResolver {
  @override
  Future<Result<String, FileError>> realpath(String path) async {
    final t = await _guard.target(path);
    if (t == null) {
      return _outside(path);
    }
    if (t.readOnly) {
      return switch (_guard.fs) {
        final PathResolver fs => fs.realpath(t.abs),
        _ => _unsupported(path),
      };
    }
    final result = await _guard.resolver!.realpath(t.abs);
    return switch (result) {
      Ok(:final value) when !isInside(_guard.realRoot, value) => _outside(path),
      _ => result,
    };
  }
}

final class _BoundedL extends _Bounded with _Listing {
  _BoundedL(super.guard);
}

final class _BoundedB extends _Bounded with _Binary {
  _BoundedB(super.guard);
}

final class _BoundedR extends _Bounded with _Resolver {
  _BoundedR(super.guard);
}

final class _BoundedLB extends _Bounded with _Listing, _Binary {
  _BoundedLB(super.guard);
}

final class _BoundedLR extends _Bounded with _Listing, _Resolver {
  _BoundedLR(super.guard);
}

final class _BoundedBR extends _Bounded with _Binary, _Resolver {
  _BoundedBR(super.guard);
}

final class _BoundedLBR extends _Bounded with _Listing, _Binary, _Resolver {
  _BoundedLBR(super.guard);
}

/// Фоновый запуск под границей рабочей папки (ENV-2, ENV-3).
///
/// Почему: `cwd` фоновой команды приходит от модели так же, как у `exec`, и
/// проверяется тем же правилом: вне корня — `outsideWorkspace` до запуска.
/// Подмешивается только когда внутренний env реализует [BackgroundShell]
/// (ENV-4; design.md change `add-background-jobs`, D3).
base mixin _Background on _Bounded implements BackgroundShell {
  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    final target = await _execTarget(options.cwd);
    return switch (target) {
      Err(:final error) => Err(error),
      Ok(:final value) => (_guard.inner as BackgroundShell).spawn(
        command,
        options.copyWith(cwd: value),
      ),
    };
  }
}

final class _BoundedS extends _Bounded with _Background {
  _BoundedS(super.guard);
}

final class _BoundedLS extends _Bounded with _Listing, _Background {
  _BoundedLS(super.guard);
}

final class _BoundedBS extends _Bounded with _Binary, _Background {
  _BoundedBS(super.guard);
}

final class _BoundedRS extends _Bounded with _Resolver, _Background {
  _BoundedRS(super.guard);
}

final class _BoundedLBS extends _Bounded with _Listing, _Binary, _Background {
  _BoundedLBS(super.guard);
}

final class _BoundedLRS extends _Bounded with _Listing, _Resolver, _Background {
  _BoundedLRS(super.guard);
}

final class _BoundedBRS extends _Bounded with _Binary, _Resolver, _Background {
  _BoundedBRS(super.guard);
}

final class _BoundedLBRS extends _Bounded
    with _Listing, _Binary, _Resolver, _Background {
  _BoundedLBRS(super.guard);
}
