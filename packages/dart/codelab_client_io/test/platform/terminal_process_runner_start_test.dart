// Внедряемый запуск процесса в `IoTerminalProcessRunner` (change
// `show-embedded-exec-output`, задача 2.3, design.md D7).
//
// Почему: раннер встроенного профиля запускает процесс не `Process.start`, а
// запуском моста (`hostProcessLauncher`, ENV-6/ENV-5), но буфер, обрезка
// `outputByteLimit`, `outputTail`, `changes` и `kill` должны остаться одной
// реализацией. Тест подставляет фейковый `TerminalProcessIo` без настоящих
// процессов, поэтому работает на любой ОС.
//
// Красный до задачи 2.4: нет параметра `start`, типов `TerminalProcessStart` и
// `TerminalProcessIo`. Допущения о форме (уточняются реализацией 2.4):
// `TerminalProcessIo` даёт `stdout`/`stderr` как `Stream<List<int>>`,
// `exit` как `Future<int>` (код выхода) и `kill()` как `Future<void>`.
//
// Страж (зелёный сразу): прежнее поведение без `start` — существующие тесты
// `terminal_process_runner_*_test.dart` этого каталога, они вызывают
// `const IoTerminalProcessRunner()` и должны остаться зелёными без правок.
// Синхронизация — потоками и `Completer`, без `Future.delayed`.

import 'dart:async';
import 'dart:convert';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

const _timeout = Duration(seconds: 10);

/// Управляемый тестом процесс: вывод и выход подаёт тест.
final class _FakeIo implements TerminalProcessIo {
  final stdoutController = StreamController<List<int>>();
  final stderrController = StreamController<List<int>>();
  final exitCompleter = Completer<int>();
  final killCalled = Completer<void>();
  var killCalls = 0;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  Future<int> get exit => exitCompleter.future;

  @override
  Future<void> kill() async {
    killCalls++;
    if (!killCalled.isCompleted) {
      killCalled.complete();
    }
  }

  /// Выход процесса: код и закрытие обоих потоков.
  Future<void> finish(int code) async {
    exitCompleter.complete(code);
    await stdoutController.close();
    await stderrController.close();
  }
}

/// Запуск, записывающий свои аргументы и отдающий [io].
final class _Launch {
  _Launch(this.io);

  final _FakeIo io;
  String? command;
  List<String>? args;
  Map<String, String>? env;
  String? cwd;

  Future<TerminalProcessIo> call({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
  }) async {
    this.command = command;
    this.args = args;
    this.env = env;
    this.cwd = cwd;
    return io;
  }
}

void main() {
  late _FakeIo io;
  late _Launch launch;

  setUp(() {
    io = _FakeIo();
    launch = _Launch(io);
  });

  Future<TerminalProcessHandle> start({int? limit}) =>
      IoTerminalProcessRunner(start: launch.call).start(
        command: '/bin/sh',
        args: const ['-c', 'echo hi'],
        env: const {'A': '1'},
        cwd: '/workspace',
        outputByteLimit: limit,
      );

  test('запуск получает command, args, env и cwd запроса', () async {
    await start();

    expect(launch.command, '/bin/sh');
    expect(launch.args, ['-c', 'echo hi']);
    expect(launch.env, {'A': '1'});
    expect(launch.cwd, '/workspace');
  });

  test('stdout и stderr копятся в output, changes сигналит, выход даёт '
      'exited и закрывает changes', () async {
    final handle = await start();
    var signals = 0;
    final done = handle.changes.map((_) => signals++).drain<void>();

    io.stdoutController.add(utf8.encode('out\n'));
    io.stderrController.add(utf8.encode('err\n'));
    await io.finish(0);
    await done.timeout(_timeout);

    expect(signals, greaterThanOrEqualTo(2));
    expect(handle.output, contains('out\n'));
    expect(handle.output, contains('err\n'));
    expect(handle.state, isA<TerminalProcessExited>());
    expect((handle.state as TerminalProcessExited).exitCode, 0);
  });

  test('outputByteLimit обрезает начало, truncated = true', () async {
    final handle = await start(limit: 4);

    io.stdoutController.add(utf8.encode('abcdefgh'));
    await io.finish(0);
    await handle.waitForExit().timeout(_timeout);

    expect(handle.output, 'efgh');
    expect(handle.truncated, isTrue);
  });

  test('outputTail возвращает хвост и признак cut', () async {
    final handle = await start();

    io.stdoutController.add(utf8.encode('abcdefgh'));
    await io.finish(0);
    await handle.waitForExit().timeout(_timeout);

    final tail = handle.outputTail(3);
    expect(tail.text, 'fgh');
    expect(tail.cut, isTrue);
  });

  test('kill вызывает kill запуска, а после выхода процесса завершается '
      'состоянием exited', () async {
    final handle = await start();

    final killing = handle.kill();
    await io.killCalled.future.timeout(_timeout);
    expect(io.killCalls, 1);
    await io.finish(143);
    await killing.timeout(_timeout);

    expect(handle.state, isA<TerminalProcessExited>());
  });
}
