import 'dart:async';
import 'dart:convert';

import 'package:codelab_client_acp/codelab_client_acp.dart';

/// A recorded call to [FakeTerminalProcessRunner.start].
final class FakeTerminalProcessStart {
  const FakeTerminalProcessStart({
    required this.command,
    required this.args,
    required this.env,
    required this.cwd,
    required this.outputByteLimit,
  });

  final String command;
  final List<String> args;
  final Map<String, String> env;
  final String cwd;
  final int? outputByteLimit;
}

/// Deterministic [TerminalProcessRunner] test double — no real OS process,
/// full manual control over output/exit via the returned
/// [FakeTerminalProcessHandle]s, for unit tests exercising `terminal/*`
/// handling in `AcpClientApplication` without spawning anything.
final class FakeTerminalProcessRunner implements TerminalProcessRunner {
  final started = <FakeTerminalProcessStart>[];
  final handles = <FakeTerminalProcessHandle>[];
  Object? nextStartFailure;

  @override
  Future<TerminalProcessHandle> start({
    required String command,
    required List<String> args,
    required Map<String, String> env,
    required String cwd,
    int? outputByteLimit,
  }) async {
    final failure = nextStartFailure;
    if (failure != null) {
      nextStartFailure = null;
      throw failure;
    }

    started.add(
      FakeTerminalProcessStart(
        command: command,
        args: args,
        env: env,
        cwd: cwd,
        outputByteLimit: outputByteLimit,
      ),
    );
    final handle = FakeTerminalProcessHandle(outputByteLimit: outputByteLimit);
    handles.add(handle);
    return handle;
  }
}

/// Управляемый вручную handle процесса для тестов `terminal/*`.
///
/// Почему: ядру клиента нужен тот же сигнал [changes], что даёт настоящий
/// адаптер порта (`design.md` D3, D5), иначе живое обновление вывода
/// терминала в тестах не проверить.
///
/// Как использовать: тест вызывает [appendOutput] и [exit]; каждый вызов
/// шлёт сигнал, а [exit] после сигнала закрывает поток.
final class FakeTerminalProcessHandle implements TerminalProcessHandle {
  FakeTerminalProcessHandle({this.outputByteLimit});

  final int? outputByteLimit;
  final _exitCompleter = Completer<TerminalProcessState>();
  final _buffer = StringBuffer();
  final _changes = StreamController<void>.broadcast();

  var _truncated = false;
  var killCallCount = 0;
  TerminalProcessState _state = const TerminalProcessState.running();

  @override
  String get output => _buffer.toString();

  @override
  bool get truncated => _truncated;

  /// Хвост буфера не больше [maxBytes] байт UTF-8 (`design.md` D3).
  ///
  /// Почему: ядро клиента читает снимок вывода ограниченным хвостом, а не
  /// всем буфером; фейк обязан держать тот же контракт, что настоящий адаптер.
  ///
  /// Для чего: начало сдвигается вперёд до границы символа (байты
  /// продолжения `10xxxxxx` пропускаются), поэтому результат может быть
  /// короче [maxBytes]; `cut` — «начало буфера в результат не вошло» и от
  /// [truncated] не зависит. Чтение не меняет буфер. Тестовому двойнику
  /// допустимо кодировать буфер целиком (O(N)).
  ///
  /// Как использовать: `maxBytes < 1` — [ArgumentError].
  @override
  ({String text, bool cut}) outputTail(int maxBytes) {
    if (maxBytes < 1) {
      throw ArgumentError.value(maxBytes, 'maxBytes', 'must be >= 1');
    }
    final bytes = utf8.encode(_buffer.toString());
    if (bytes.length <= maxBytes) {
      return (text: utf8.decode(bytes, allowMalformed: true), cut: false);
    }
    var start = bytes.length - maxBytes;
    while (start < bytes.length && (bytes[start] & 0xC0) == 0x80) {
      start++;
    }
    return (
      text: utf8.decode(bytes.sublist(start), allowMalformed: true),
      cut: true,
    );
  }

  /// Чтение вывода с байтовой позиции [offset] (`stream-background-job-output`
  /// D4, spec `acp-terminal-client` «Чтение вывода terminal-процесса с
  /// позиции»).
  ///
  /// Заглушка красного теста (задача 2.2a): настоящая реализация — задача
  /// 2.2a в той же задаче порта, пока метод не объявлен в
  /// `TerminalProcessHandle`, поэтому без `@override`.
  @override
  ({int from, String text, int total}) outputSince(int offset, int maxBytes) {
    throw UnimplementedError('outputSince: задача 2.2a');
  }

  /// Сигнал «вывод дописан или процесс вышел» без данных (`design.md` D3).
  ///
  /// Broadcast; после [exit] закрыт, поздний подписчик сразу получает `done`.
  @override
  Stream<void> get changes => _changes.stream;

  @override
  TerminalProcessState get state => _state;

  @override
  Future<TerminalProcessState> waitForExit() => _exitCompleter.future;

  @override
  Future<void> kill() async {
    killCallCount++;
    if (_state is TerminalProcessExited) {
      return;
    }
    exit(signal: 'SIGTERM');
  }

  /// Appends [text] to the accumulated output, truncating from the start
  /// once [outputByteLimit] is exceeded — same "start of buffer" contract
  /// as the real `IoTerminalProcessRunner` adapter (UTF-8 boundary safety
  /// is not simulated here; tests append plain ASCII).
  void appendOutput(String text) {
    _buffer.write(text);
    _signalChange();
    final limit = outputByteLimit;
    if (limit == null) {
      return;
    }
    final current = _buffer.toString();
    if (current.length > limit) {
      final trimmed = current.substring(current.length - limit);
      _buffer
        ..clear()
        ..write(trimmed);
      _truncated = true;
    }
  }

  void _signalChange() {
    if (!_changes.isClosed) {
      _changes.add(null);
    }
  }

  /// Marks the process as exited, resolving [waitForExit] and any pending
  /// `terminal/wait_for_exit` call. A no-op if already exited.
  void exit({int? exitCode, String? signal}) {
    if (_state is TerminalProcessExited) {
      return;
    }
    _state = TerminalProcessState.exited(exitCode: exitCode, signal: signal);
    if (!_exitCompleter.isCompleted) {
      _exitCompleter.complete(_state);
    }
    _signalChange();
    unawaited(_changes.close());
  }
}
