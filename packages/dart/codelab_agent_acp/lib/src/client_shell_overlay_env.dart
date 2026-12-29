import 'dart:typed_data';

import 'package:codelab_agent_core/codelab_agent_core.dart';

import 'acp_client_env.dart' show AcpClientBackgroundEnv;

/// Env сессии: файлы локально, команды через терминал клиента.
///
/// Почему: встроенный агент (`localEnv`) читает и пишет файлы сам, но вывод
/// `exec` должен показать клиент встроенным терминалом ACP, а для этого
/// команды обязаны идти `terminal/*` (design.md change
/// `show-embedded-exec-output`, D1, D2).
///
/// Для чего: `exec` и `spawn` отдаются env клиента ([shell]), всё остальное —
/// локальному env ([local]). Опциональные возможности (`DirectoryListing`,
/// `BinaryFiles`, `PathResolver`) ядро определяет по `is` (ENV-4), поэтому
/// фабрика выбирает вариант класса по тому, что реализует [local], как
/// `ListingOverlayEnv`. `BackgroundShell` есть всегда: его даёт [shell].
/// `ExecSandboxShell` не переносится: у команд через клиента песочницы нет,
/// а при обязательной песочнице обёртка не строится вовсе (D12).
///
/// Как использовать: сервер создаёт её при `session/new` и `session/load` по
/// `shellThroughClient` и `clientCapabilities.terminal` и отдаёт ядру, которое
/// оборачивает результат в `BoundedEnv` (containment — до обращения к [shell]).
/// [shell] — `AcpClientBackgroundEnv`: единственный env, который даёт и
/// `exec`, и `spawn` через клиента; тип параметра, а не `assert`, не даёт
/// передать env без `BackgroundShell`.
///
/// `base class` и `base mixin` — как у `BoundedEnv`: возможности ядро
/// определяет по `is`, и вариант вне библиотеки нарушил бы набор.
base class ClientShellOverlayEnv implements ExecutionEnv, BackgroundShell {
  factory ClientShellOverlayEnv({
    required ExecutionEnv local,
    required AcpClientBackgroundEnv shell,
  }) {
    return switch ((
      local is DirectoryListing,
      local is BinaryFiles,
      local is PathResolver,
    )) {
      (false, false, false) => ClientShellOverlayEnv._(local, shell),
      (true, false, false) => _OverlayL(local, shell),
      (false, true, false) => _OverlayB(local, shell),
      (false, false, true) => _OverlayR(local, shell),
      (true, true, false) => _OverlayLB(local, shell),
      (true, false, true) => _OverlayLR(local, shell),
      (false, true, true) => _OverlayBR(local, shell),
      (true, true, true) => _OverlayLBR(local, shell),
    };
  }

  ClientShellOverlayEnv._(this._local, this._shell);

  final ExecutionEnv _local;
  final AcpClientBackgroundEnv _shell;

  @override
  String get cwd => _local.cwd;

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => _local.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      _local.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => _local.stat(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => _shell.exec(command, options);

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) => _shell.spawn(command, options);
}

base mixin _Listing on ClientShellOverlayEnv implements DirectoryListing {
  @override
  Future<Result<List<FileStat>, FileError>> listDir(String path) =>
      (_local as DirectoryListing).listDir(path);
}

base mixin _Binary on ClientShellOverlayEnv implements BinaryFiles {
  @override
  Future<Result<Uint8List, FileError>> readBytes(String path) =>
      (_local as BinaryFiles).readBytes(path);
}

base mixin _Resolver on ClientShellOverlayEnv implements PathResolver {
  @override
  Future<Result<String, FileError>> realpath(String path) =>
      (_local as PathResolver).realpath(path);
}

final class _OverlayL extends ClientShellOverlayEnv with _Listing {
  _OverlayL(super.local, super.shell) : super._();
}

final class _OverlayB extends ClientShellOverlayEnv with _Binary {
  _OverlayB(super.local, super.shell) : super._();
}

final class _OverlayR extends ClientShellOverlayEnv with _Resolver {
  _OverlayR(super.local, super.shell) : super._();
}

final class _OverlayLB extends ClientShellOverlayEnv with _Listing, _Binary {
  _OverlayLB(super.local, super.shell) : super._();
}

final class _OverlayLR extends ClientShellOverlayEnv with _Listing, _Resolver {
  _OverlayLR(super.local, super.shell) : super._();
}

final class _OverlayBR extends ClientShellOverlayEnv with _Binary, _Resolver {
  _OverlayBR(super.local, super.shell) : super._();
}

final class _OverlayLBR extends ClientShellOverlayEnv
    with _Listing, _Binary, _Resolver {
  _OverlayLBR(super.local, super.shell) : super._();
}
