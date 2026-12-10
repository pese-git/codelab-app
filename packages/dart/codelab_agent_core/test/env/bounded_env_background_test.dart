import 'package:codelab_agent_core/codelab_agent_core.dart';
import 'package:test/test.dart';

import '../support/fake_background_shell.dart';
import 'resolving_env.dart';

/// agent-execution-env «Порт BackgroundShell»: сценарии «Обёртка проверяет
/// cwd» и «Внутренний env без возможности» (design.md change
/// `add-background-jobs`, D3; задача 1.5, красный тест до 1.6).
///
/// Почему отдельный файл: типов порта в ядре ещё нет, и их импорт сломал бы
/// компиляцию `bounded_env_test.dart`. После 1.6 кейсы можно перенести туда.
///
/// Закрепляет за портом: `BackgroundShell.spawn(String, BackgroundExecOptions)`
/// с результатом `Future<Result<BackgroundProcess, ExecError>>`;
/// `BackgroundExecOptions({required cwd, env = const {}, outputByteLimit,
/// onTerminal})`; `ExecExit({exitCode, signal})`.
void main() {
  late MemoryExecutionEnv memory;

  setUp(() => memory = MemoryExecutionEnv(cwd: '/proj'));

  test('scenario "Обёртка проверяет cwd": outside is rejected before the '
      'inner spawn, inside gets an absolute cwd', () async {
    final inner = FakeBackgroundShellEnv(memory);
    final env = await BoundedEnv.wrap(inner, '/proj');

    expect(env, isA<BackgroundShell>());
    final shell = env as BackgroundShell;

    final outside = await shell.spawn(
      'sleep 1',
      BackgroundExecOptions(cwd: '../outside'),
    );
    expect(
      outside,
      isA<Err<BackgroundProcess, ExecError>>().having(
        (r) => r.error.code,
        'code',
        ExecErrorCode.outsideWorkspace,
      ),
    );
    expect(inner.spawnCalls, isEmpty);

    final inside = await shell.spawn(
      'sleep 1',
      BackgroundExecOptions(cwd: 'sub'),
    );
    expect(inside, isA<Ok<BackgroundProcess, ExecError>>());
    expect(inner.spawnCalls, ['sleep 1 @ /proj/sub']);
  });

  test('scenario "Внутренний env без возможности": no BackgroundShell, other '
      'capabilities as before', () async {
    final env = await BoundedEnv.wrap(memory, '/proj');

    expect(env is BackgroundShell, isFalse);
    expect(env, isA<DirectoryListing>());
  });

  test('a PlainEnv wrap has no BackgroundShell either (ENV-4)', () async {
    final env = await BoundedEnv.wrap(PlainEnv(memory), '/proj');

    expect(env is BackgroundShell, isFalse);
  });

  test('background and listing capabilities combine', () async {
    final env = await BoundedEnv.wrap(FakeBackgroundShellEnv(memory), '/proj');

    expect(env, isA<BackgroundShell>());
    expect(env, isNot(isA<DirectoryListing>()));
  });

  // Тот же рубеж, что у `exec` (ENV-2, ENV-3): цель проверяется одним
  // методом `BoundedEnv`, поэтому `spawn` не может быть мягче `exec`.
  group('containment цели spawn совпадает с exec', () {
    Future<(ExecutionEnv, _ResolvingShellEnv)> wrapped({
      Map<String, String> links = const {},
      List<String> readOnlyRoots = const [],
      bool execInRo = false,
    }) async {
      await memory.writeText('/outside/f.txt', 'x');
      await memory.writeText('/skills/a/f.txt', 'x');
      await memory.writeText('/proj/sub/f.txt', 'x');
      final inner = _ResolvingShellEnv(ResolvingEnv(memory, links: links));
      final env = await BoundedEnv.wrap(
        inner,
        '/proj',
        readOnlyRoots: readOnlyRoots,
        readOnlyFs: readOnlyRoots.isEmpty ? null : memory,
        execInReadOnlyRoots: execInRo,
      );
      return (env, inner);
    }

    ExecErrorCode? codeOf(Result<Object?, ExecError> r) => switch (r) {
      Ok() => null,
      Err(:final error) => error.code,
    };

    test('an absolute path outside the root is outsideWorkspace', () async {
      final (env, inner) = await wrapped();

      final spawn = await (env as BackgroundShell).spawn(
        'sleep 1',
        BackgroundExecOptions(cwd: '/outside'),
      );
      final exec = await env.exec('sleep 1', ExecOptions(cwd: '/outside'));

      expect(codeOf(spawn), ExecErrorCode.outsideWorkspace);
      expect(codeOf(exec), ExecErrorCode.outsideWorkspace);
      expect(inner.spawnCalls, isEmpty);
    });

    test(
      'a symlink inside the root to a directory outside is rejected',
      () async {
        final (env, inner) = await wrapped(links: {'/proj/link': '/outside'});

        final spawn = await (env as BackgroundShell).spawn(
          'sleep 1',
          BackgroundExecOptions(cwd: 'link'),
        );
        final exec = await env.exec('sleep 1', ExecOptions(cwd: 'link'));

        expect(codeOf(spawn), ExecErrorCode.outsideWorkspace);
        expect(codeOf(exec), ExecErrorCode.outsideWorkspace);
        expect(inner.spawnCalls, isEmpty);
      },
    );

    test(
      'a read-only root is rejected while execInReadOnlyRoots is false',
      () async {
        final (env, inner) = await wrapped(readOnlyRoots: ['/skills/a']);

        final spawn = await (env as BackgroundShell).spawn(
          'sleep 1',
          BackgroundExecOptions(cwd: '/skills/a'),
        );
        final exec = await env.exec('sleep 1', ExecOptions(cwd: '/skills/a'));

        expect(codeOf(spawn), ExecErrorCode.outsideWorkspace);
        expect(codeOf(exec), ExecErrorCode.outsideWorkspace);
        expect(inner.spawnCalls, isEmpty);
      },
    );

    test(
      'a read-only root is allowed with execInReadOnlyRoots: true',
      () async {
        final (env, inner) = await wrapped(
          readOnlyRoots: ['/skills/a'],
          execInRo: true,
        );

        final spawn = await (env as BackgroundShell).spawn(
          'sleep 1',
          BackgroundExecOptions(cwd: '/skills/a'),
        );

        expect(spawn, isA<Ok<BackgroundProcess, ExecError>>());
        expect(inner.spawnCalls, ['sleep 1 @ /skills/a']);
      },
    );
  });
}

/// [ResolvingEnv] с портом [BackgroundShell]: запоминает дошедшие `spawn`.
final class _ResolvingShellEnv
    implements ExecutionEnv, PathResolver, BackgroundShell {
  _ResolvingShellEnv(this.inner);

  final ResolvingEnv inner;
  final spawnCalls = <String>[];

  @override
  String get cwd => inner.cwd;

  @override
  Future<Result<BackgroundProcess, ExecError>> spawn(
    String command,
    BackgroundExecOptions options,
  ) async {
    spawnCalls.add('$command @ ${options.cwd}');
    return Ok(FakeBackgroundProcess());
  }

  @override
  Future<Result<String, FileError>> realpath(String path) =>
      inner.realpath(path);

  @override
  Future<Result<String, FileError>> readText(
    String path, {
    int? line,
    int? limit,
  }) => inner.readText(path, line: line, limit: limit);

  @override
  Future<Result<void, FileError>> writeText(String path, String content) =>
      inner.writeText(path, content);

  @override
  Future<Result<FileStat, FileError>> stat(String path) => inner.stat(path);

  @override
  Future<Result<ExecResult, ExecError>> exec(
    String command,
    ExecOptions options,
  ) => inner.exec(command, options);
}
