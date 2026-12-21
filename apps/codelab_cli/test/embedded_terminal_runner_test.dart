// Раннер терминалов встроенного профиля CLI (change `show-embedded-exec-output`,
// задачи 3.1, 3.4; design.md D4, D6, D8; spec codelab-cli «Команды встроенного
// агента в CLI», acp-terminal-client «Раннер терминалов на соединение»).
//
// Что проверяется: резолвер встроенного профиля реализует
// `TerminalRunnerSource`, отдаёт раннер поверх запуска моста
// (`EmbeddedProcessLauncher`), а адаптер `EmbeddedProcess` → `TerminalProcessIo`
// не толкует код выхода сам: `exit => process.exitCode` (D4, «Форма выхода»;
// единое правило — `terminalStateFromExitCode` клиента, инвариант 7.1).
//
// Синхронизация — `Completer` и потоки, без `Future.delayed`.

import 'dart:async';
import 'dart:io';

import 'package:codelab_cli/codelab_cli.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_core/codelab_client_core.dart';
import 'package:codelab_embedded/codelab_embedded.dart';
import 'package:test/test.dart';

const _embedded = ConnectionProfile.embedded(
  id: 'embedded',
  label: 'Embedded agent',
  hostProfile: 'embedded-cli',
);

/// Процесс моста, которым управляет тест.
final class _FakeProcess implements EmbeddedProcess {
  final stdoutController = StreamController<List<int>>();
  final stderrController = StreamController<List<int>>();
  final exitCompleter = Completer<int>();
  var killCalls = 0;

  @override
  int get pid => 4242;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  Future<int> get exitCode => exitCompleter.future;

  @override
  Future<void> kill() async => killCalls++;

  Future<void> finish(int code) async {
    exitCompleter.complete(code);
    await stdoutController.close();
    await stderrController.close();
  }
}

final class _FakeLauncher implements EmbeddedProcessLauncher {
  _FakeLauncher(this.process);

  final _FakeProcess process;
  final calls =
      <
        ({
          String command,
          List<String> args,
          Map<String, String> env,
          String cwd,
        })
      >[];

  @override
  Future<EmbeddedProcess> start({
    required String command,
    List<String> args = const [],
    Map<String, String> env = const {},
    required String cwd,
  }) async {
    calls.add((command: command, args: args, env: env, cwd: cwd));
    return process;
  }
}

Future<TerminalProcessHandle> _start(TerminalProcessRunner runner) =>
    runner.start(
      command: '/bin/sh',
      args: const ['-c', 'echo hi'],
      env: const {'A': 'b'},
      cwd: '/work',
    );

void main() {
  late _FakeProcess process;
  late _FakeLauncher launcher;
  late EmbeddedTransportResolver resolver;

  setUp(() {
    process = _FakeProcess();
    launcher = _FakeLauncher(process);
    resolver = EmbeddedTransportResolver(
      ({required cwd, required hostProfile}) =>
          Future<EmbeddedAgent>.error(StateError('not opened in this test')),
      processLauncher: launcher,
    );
  });

  test('the resolver is a TerminalRunnerSource', () {
    expect(resolver, isA<TerminalRunnerSource>());
  });

  test('the embedded profile gets a runner, other profiles get null', () {
    final source = resolver as TerminalRunnerSource;

    expect(source.terminalRunnerFor(_embedded), isNotNull);
    expect(
      source.terminalRunnerFor(
        const ConnectionProfile.stdio(id: 'a', label: 'a', command: 'x'),
      ),
      isNull,
    );
  });

  test('without a launcher the embedded profile has no runner of its own '
      '(the workspace then declares no terminal)', () {
    final bare = EmbeddedTransportResolver(
      ({required cwd, required hostProfile}) =>
          Future<EmbeddedAgent>.error(StateError('unused')),
    );

    expect((bare as TerminalRunnerSource).terminalRunnerFor(_embedded), isNull);
  });

  test('the runner starts the command through the bridge launcher with the '
      'wire form of terminal/create', () async {
    final runner = (resolver as TerminalRunnerSource).terminalRunnerFor(
      _embedded,
    )!;

    await _start(runner);

    expect(launcher.calls, hasLength(1));
    expect(launcher.calls.single.command, '/bin/sh');
    expect(launcher.calls.single.args, ['-c', 'echo hi']);
    expect(launcher.calls.single.env, {'A': 'b'});
    expect(launcher.calls.single.cwd, '/work');
  });

  test('exit is process.exitCode without own interpretation: 143 stays an '
      'exit code, 0 is success', () async {
    final runner = (resolver as TerminalRunnerSource).terminalRunnerFor(
      _embedded,
    )!;
    final handle = await _start(runner);

    await process.finish(143);

    expect(
      await handle.waitForExit(),
      const TerminalProcessState.exited(exitCode: 143),
    );
  });

  test('a negative code is turned into a signal by the single client rule '
      '(terminalStateFromExitCode), not by the adapter', () async {
    final runner = (resolver as TerminalRunnerSource).terminalRunnerFor(
      _embedded,
    )!;
    final handle = await _start(runner);

    await process.finish(-15);

    expect(
      await handle.waitForExit(),
      const TerminalProcessState.exited(signal: 'SIGTERM'),
    );
  }, skip: Platform.isWindows ? 'на Windows код выхода не сигнал' : false);

  test(
    'kill of the handle stops the tree through the bridge process',
    () async {
      final runner = (resolver as TerminalRunnerSource).terminalRunnerFor(
        _embedded,
      )!;
      final handle = await _start(runner);

      final killing = handle.kill();
      await process.finish(-9);
      await killing;

      expect(process.killCalls, 1);
    },
  );

  test('a launch failure becomes TerminalStartFailure', () async {
    final failing = EmbeddedTransportResolver(
      ({required cwd, required hostProfile}) =>
          Future<EmbeddedAgent>.error(StateError('unused')),
      processLauncher: _ThrowingLauncher(),
    );
    final runner = (failing as TerminalRunnerSource).terminalRunnerFor(
      _embedded,
    )!;

    await expectLater(_start(runner), throwsA(isA<TerminalStartFailure>()));
  });
}

final class _ThrowingLauncher implements EmbeddedProcessLauncher {
  @override
  Future<EmbeddedProcess> start({
    required String command,
    List<String> args = const [],
    Map<String, String> env = const {},
    required String cwd,
  }) => Future.error(const ProcessException('x', [], 'no such command'));
}
