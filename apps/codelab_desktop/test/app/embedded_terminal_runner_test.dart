@TestOn('vm')
library;

// Раннер терминалов встроенного агента в composition root desktop (задача 4.1
// change `show-embedded-exec-output`; agent-workbench-ui «Вывод команд
// встроенного агента»; acp-terminal-client «Раннер хоста встроенного агента
// завершает дерево» и «Принудительное завершение terminal-процесса»;
// design.md D4, D5, D6, D8).
//
// Красные до реализации 4.2: `EmbeddedTransportResolver` не реализует
// `TerminalRunnerSource` и не принимает `processLauncher`, нет адаптера
// `embeddedTerminalProcessIo` и `EmbeddedHostWiring` (компиляция падает на
// недостающих символах).
//
// Как устроены тесты: резолвер — на фейковом `EmbeddedProcessLauncher`
// (политика «какой профиль получает раннер»); адаптер и остановка дерева — на
// настоящих процессах хоста через `hostProcessLauncher` (Dart VM; `sh`,
// `sleep`, `kill` недоступны на Windows — там тесты пропускаются).

import 'dart:async';
import 'dart:io';

import 'package:codelab_client_acp/codelab_client_acp.dart'
    show TerminalProcessExited, TerminalProcessState;
import 'package:codelab_client_core/codelab_client_core.dart'
    show ConnectionProfile, TerminalRunnerSource;
import 'package:codelab_client_io/codelab_client_io.dart'
    show IoTerminalProcessRunner;
import 'package:codelab_desktop/app/embedded_host_wiring.dart';
import 'package:codelab_desktop/app/embedded_terminal_process.dart';
import 'package:codelab_desktop/app/embedded_transport_resolver.dart';
import 'package:codelab_embedded/codelab_embedded.dart'
    show
        EmbeddedAgentOpener,
        EmbeddedProcess,
        EmbeddedProcessLauncher,
        LogLevel,
        Logger;
import 'package:codelab_embedded/io.dart' show hostProcessLauncher;
import 'package:codelab_setup/codelab_setup.dart' show HostPaths;
import 'package:codelab_setup/io.dart' show localHostPaths;
import 'package:flutter_test/flutter_test.dart';

const _embedded = ConnectionProfile.embedded(
  id: 'embedded',
  label: 'Embedded agent',
  hostProfile: 'embedded-app-desktop',
);

const _stdio = ConnectionProfile.stdio(
  id: 'external',
  label: 'External',
  command: 'agent',
);

final _ws = ConnectionProfile.webSocket(
  id: 'ws',
  label: 'WS',
  uri: Uri.parse('ws://localhost:1'),
);

Never _noOpener({required String cwd, required String hostProfile}) =>
    throw StateError('the opener is not used in this test');

final class _SilentLogger implements Logger {
  @override
  bool isEnabled(LogLevel level) => false;

  @override
  void log(
    LogLevel level,
    String event, {
    Map<String, Object?> fields = const {},
    Object? error,
    StackTrace? stack,
  }) {}
}

final class _FakeProcess implements EmbeddedProcess {
  _FakeProcess(this._exit);

  final Future<int> _exit;
  int kills = 0;

  @override
  int get pid => 1;

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();

  @override
  Future<int> get exitCode => _exit;

  @override
  Future<void> kill() async => kills++;
}

final class _FakeLauncher implements EmbeddedProcessLauncher {
  _FakeLauncher(this.process);

  final _FakeProcess process;
  final starts = <({String command, List<String> args, String cwd})>[];

  @override
  Future<EmbeddedProcess> start({
    required String command,
    List<String> args = const [],
    Map<String, String> env = const {},
    required String cwd,
  }) async {
    starts.add((command: command, args: args, cwd: cwd));
    return process;
  }
}

void main() {
  final skip = Platform.isWindows ? 'sh недоступен на Windows' : null;

  group('EmbeddedTransportResolver как TerminalRunnerSource', () {
    test('implements TerminalRunnerSource: ClientWorkspace находит его через '
        '`is` (D6)', () {
      final resolver = EmbeddedTransportResolver(
        _noOpener,
        processLauncher: _FakeLauncher(_FakeProcess(Completer<int>().future)),
      );

      expect(resolver, isA<TerminalRunnerSource>());
    });

    test('an embedded profile gets IoTerminalProcessRunner over the host '
        'launcher; other profiles get null (app runner stays, D6)', () async {
      final launcher = _FakeLauncher(_FakeProcess(Future<int>.value(0)));
      final resolver = EmbeddedTransportResolver(
        _noOpener,
        processLauncher: launcher,
      );

      final runner = resolver.terminalRunnerFor(_embedded);
      expect(runner, isA<IoTerminalProcessRunner>());
      expect(resolver.terminalRunnerFor(_stdio), isNull);
      expect(resolver.terminalRunnerFor(_ws), isNull);

      // Раннер действительно запускает процесс через launcher, а не
      // `Process.start` приложения.
      final handle = await runner!.start(
        command: 'make',
        args: const ['all'],
        env: const {},
        cwd: '/work/app',
      );
      final start = launcher.starts.single;
      expect(start.command, 'make');
      expect(start.args, ['all']);
      expect(start.cwd, '/work/app');
      await handle.waitForExit();
    });

    test('without a launcher the embedded profile has no runner (null)', () {
      final resolver = EmbeddedTransportResolver(_noOpener);

      expect(resolver.terminalRunnerFor(_embedded), isNull);
    });
  });

  group('embeddedTerminalProcessIo (D4, 7.1)', () {
    test(
      'exit is process.exitCode as is, with no translation of the code',
      () async {
        for (final code in [0, 2, -15, 0xC000013A]) {
          final io = embeddedTerminalProcessIo(
            _FakeProcess(Future<int>.value(code)),
          );
          expect(await io.exit, code);
        }
      },
    );

    test('kill is delegated to the process', () async {
      final process = _FakeProcess(Completer<int>().future);
      final io = embeddedTerminalProcessIo(process);

      await io.kill();

      expect(process.kills, 1);
    });
  });

  group('the host runner stops the tree (acp-terminal-client)', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('seeo_desktop_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    Future<bool> alive(int pid) async =>
        (await Process.run('kill', ['-0', '$pid'])).exitCode == 0;

    test(
      'terminal/kill ends the child `sleep 600`: no exitCode, a signal',
      () async {
        final runner = EmbeddedTransportResolver(
          _noOpener,
          processLauncher: hostProcessLauncher(
            environment: Platform.environment,
            hostPaths: localHostPaths,
          ),
        ).terminalRunnerFor(_embedded)!;
        final handle = await runner.start(
          command: '/bin/sh',
          args: const ['-c', 'sleep 600 & echo \$!; wait'],
          env: const {},
          cwd: tmp.path,
        );
        // Pid потомка печатает сама команда: ждём строку по сигналам вывода.
        final firstLine = Completer<int>();
        void check() {
          final line = handle.output.split('\n').first.trim();
          if (!firstLine.isCompleted && handle.output.contains('\n')) {
            firstLine.complete(int.parse(line));
          }
        }

        final changes = handle.changes.listen((_) => check());
        addTearDown(changes.cancel);
        check();
        final childPid = await firstLine.future.timeout(
          const Duration(seconds: 10),
        );
        expect(await alive(childPid), isTrue);

        await handle.kill();
        final TerminalProcessState state = await handle.waitForExit();

        expect(state, isA<TerminalProcessExited>());
        final exited = state as TerminalProcessExited;
        expect(exited.exitCode, isNull);
        expect(exited.signal, isNotNull);
        // Дерево завершено: потомок не пережил корень.
        // Ожидание со сроком на настоящем вводе-выводе, без `Future.delayed`
        // (`docs/architecture/testing.md`).
        final watch = Stopwatch()..start();
        var gone = !await alive(childPid);
        while (!gone && watch.elapsed < const Duration(seconds: 5)) {
          await Directory.systemTemp.stat();
          gone = !await alive(childPid);
        }
        expect(gone, isTrue);
      },
      skip: skip,
    );
  });

  group(
    'EmbeddedHostWiring: общий источник environment и hostPaths (D4, D5)',
    () {
      test('the opener gets execThroughClient: true and the same environment, '
          'hostPaths and logger that the launcher is built on', () async {
        final environment = <String, String>{'PATH': '/usr/bin:/bin'};
        final logger = _SilentLogger();
        Map<String, String>? seenEnvironment;
        HostPaths? seenPaths;
        bool? seenThrough;
        Logger? seenLogger;

        final wiring = EmbeddedHostWiring(
          environment: environment,
          logger: logger,
          openerFactory:
              ({
                required Map<String, String> environment,
                required Logger logger,
                HostPaths? hostPaths,
                bool execThroughClient = false,
              }) {
                seenEnvironment = environment;
                seenPaths = hostPaths;
                seenThrough = execThroughClient;
                seenLogger = logger;
                return _noOpener;
              },
        );

        expect(seenThrough, isTrue);
        expect(identical(seenEnvironment, environment), isTrue);
        expect(identical(seenLogger, logger), isTrue);
        // Стиль путей берёт мост по умолчанию (D4): явного `hostPaths` нет.
        expect(seenPaths, isNull);
        expect(wiring.opener, isA<EmbeddedAgentOpener>());
      });

      test(
        'the launcher runs processes on the environment of the opener, not '
        'on Platform.environment (the value, not a second computation)',
        () async {
          final tmp = Directory.systemTemp.createTempSync('seeo_wiring_');
          addTearDown(() => tmp.deleteSync(recursive: true));
          final wiring = EmbeddedHostWiring(
            environment: const {'PATH': '/usr/bin:/bin:/codelab-marker'},
            logger: _SilentLogger(),
            openerFactory:
                ({
                  required Map<String, String> environment,
                  required Logger logger,
                  HostPaths? hostPaths,
                  bool execThroughClient = false,
                }) => _noOpener,
          );

          final process = await wiring.launcher.start(
            command: '/bin/sh',
            args: const ['-c', r'echo "$PATH"'],
            cwd: tmp.path,
          );
          final out = await process.stdout
              .transform(const SystemEncoding().decoder)
              .join();
          await process.exitCode;

          expect(out.trim(), '/usr/bin:/bin:/codelab-marker');
        },
        skip: skip,
      );
    },
  );
}
