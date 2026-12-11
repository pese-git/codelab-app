import 'dart:async';

import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:test/test.dart';

/// Сигнал `changes` у `FakeTerminalProcessHandle` (design.md D3, D5):
/// фейк обязан вести себя как настоящий адаптер порта, иначе ядро клиента
/// в тестах не получит живых обновлений вывода терминала.
void main() {
  group('FakeTerminalProcessHandle.changes', () {
    late FakeTerminalProcessHandle handle;
    late List<void> signals;
    late bool done;

    setUp(() {
      handle = FakeTerminalProcessHandle();
      signals = [];
      done = false;
      handle.changes.listen(
        (_) => signals.add(null),
        onDone: () => done = true,
      );
    });

    Future<void> pump() => Future<void>.delayed(Duration.zero);

    test('appendOutput даёт сигнал, поток остаётся открытым', () async {
      handle.appendOutput('hello');
      await pump();

      expect(signals, hasLength(1));
      expect(done, isFalse);
      expect(handle.output, 'hello');
    });

    test('каждый appendOutput даёт отдельный сигнал', () async {
      handle
        ..appendOutput('a')
        ..appendOutput('b');
      await pump();

      expect(signals, hasLength(2));
    });

    test('exit даёт сигнал и закрывает поток', () async {
      handle.exit(exitCode: 0);
      await pump();

      expect(signals, hasLength(1));
      expect(done, isTrue);
    });

    test('сигнал после exit уже видит состояние exited', () async {
      TerminalProcessState? seen;
      final fresh = FakeTerminalProcessHandle();
      fresh.changes.listen((_) => seen = fresh.state);

      fresh.exit(exitCode: 0);
      await pump();

      expect(seen, isA<TerminalProcessExited>());
    });

    test('повторный exit не даёт второго сигнала', () async {
      handle
        ..exit(exitCode: 0)
        ..exit(exitCode: 1);
      await pump();

      expect(signals, hasLength(1));
    });

    test('kill завершает процесс сигналом и закрывает поток', () async {
      await handle.kill();
      await pump();

      expect(signals, hasLength(1));
      expect(done, isTrue);
    });

    test('подписка после exit сразу получает done', () async {
      handle.exit(exitCode: 0);
      await pump();

      final lateDone = Completer<void>();
      handle.changes.listen((_) {}, onDone: lateDone.complete);

      await lateDone.future.timeout(const Duration(seconds: 1));
    });
  });
}
