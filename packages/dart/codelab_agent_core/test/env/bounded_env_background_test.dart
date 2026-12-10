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
}
