import 'dart:async';
import 'dart:io';

/// Процесс-двойник для модульных тестов `ProcessTree`: записывает сигналы
/// handle и сам выбирает момент выхода (`exit`) — настоящего процесса нет.
///
/// Почему: ветки отказов `ps`, чужого pid и Windows на настоящей таблице не
/// воспроизвести, а handle корня в них нужен (design.md change
/// `add-client-process-tree-termination`, D11).
///
/// Как использовать: `exitOn` — сигналы, после которых процесс «выходит»
/// сам (как корень без обработчика); остальные записываются и игнорируются.
final class FakeProcess implements Process {
  FakeProcess(this.pid, {this.exitOn = const {}});

  @override
  final int pid;

  /// Сигналы, на которые двойник выходит с кодом 143.
  final Set<ProcessSignal> exitOn;

  /// Сигналы, полученные через handle, по порядку.
  final List<ProcessSignal> signals = [];

  final Completer<int> _exit = Completer<int>();

  @override
  Future<int> get exitCode => _exit.future;

  /// Корень выходит (код выхода получен).
  void exit([int code = 0]) {
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    if (_exit.isCompleted) return false;
    signals.add(signal);
    if (exitOn.contains(signal) || signal == ProcessSignal.sigkill) {
      exit(143);
    }
    return true;
  }

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  Stream<List<int>> get stdout => const Stream.empty();

  @override
  Stream<List<int>> get stderr => const Stream.empty();
}
