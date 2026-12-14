import 'dart:async';
import 'dart:convert';

import 'package:codelab_acp_testing/codelab_acp_testing.dart';
import 'package:codelab_client_acp/codelab_client_acp.dart';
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

  /// Чтение с позиции (change `stream-background-job-output`, D4, задача
  /// 2.2a; spec `acp-terminal-client` «Чтение вывода terminal-процесса с
  /// позиции»): фейк держит тот же контракт, что `IoTerminalProcessRunner`.
  group('FakeTerminalProcessHandle.outputSince', () {
    test('чтение подряд: from — offset, total — полный объём', () {
      final handle = FakeTerminalProcessHandle()
        ..appendOutput('hello\nworld\n');

      final read = handle.outputSince(6, 1024);

      expect(read.from, 6);
      expect(read.text, 'world\n');
      expect(read.total, 12);
    });

    test('вытеснение outputByteLimit: from не раньше начала буфера, total '
        'считает всё', () {
      final handle = FakeTerminalProcessHandle(outputByteLimit: 64);
      for (var i = 0; i < 20; i++) {
        handle.appendOutput('0123456789');
      }

      final read = handle.outputSince(0, 1024);

      expect(read.from, greaterThanOrEqualTo(136));
      expect(handle.output.endsWith(read.text), isTrue);
      expect(read.text, isNotEmpty);
      expect(read.from + utf8.encode(read.text).length, 200);
      expect(read.total, 200);
    });

    test('граница символа: from выравнивается вперёд, текст — целые '
        'символы', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('ёж');

      final fromMiddle = handle.outputSince(1, 1024);
      final shortLimit = handle.outputSince(0, 3);

      expect(fromMiddle.from, 2);
      expect(fromMiddle.text, 'ж');
      expect(shortLimit.from, 0);
      expect(shortLimit.text, 'ё');
      expect(fromMiddle.total, 4);
    });

    test('не больше maxBytes байт', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('0123456789');

      final read = handle.outputSince(2, 4);

      expect(read.from, 2);
      expect(read.text, '2345');
      expect(read.total, 10);
    });

    test('чтение не меняет output, outputTail и truncated', () {
      final handle = FakeTerminalProcessHandle(outputByteLimit: 8)
        ..appendOutput('0123456789');
      final before = (handle.output, handle.outputTail(100), handle.truncated);

      handle.outputSince(0, 4);

      expect((handle.output, handle.outputTail(100), handle.truncated), before);
    });

    test('offset < 0 или maxBytes < 1 — ArgumentError', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('a');

      expect(() => handle.outputSince(-1, 10), throwsArgumentError);
      expect(() => handle.outputSince(0, 0), throwsArgumentError);
    });
  });

  /// Ограниченное чтение хвоста (design.md D3, spec acp-terminal-client
  /// «Ограниченное чтение хвоста вывода terminal-процесса»): фейк обязан
  /// держать тот же контракт, что настоящий адаптер.
  group('FakeTerminalProcessHandle.outputTail', () {
    test('буфер короче предела даёт весь output и cut: false', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('hello');

      final tail = handle.outputTail(100);

      expect(tail.text, 'hello');
      expect(tail.cut, isFalse);
    });

    test('буфер ровно в предел не считается обрезанным', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('hello');

      final tail = handle.outputTail(5);

      expect(tail.text, 'hello');
      expect(tail.cut, isFalse);
    });

    test('пустой буфер даёт пустой текст и cut: false', () {
      final tail = FakeTerminalProcessHandle().outputTail(10);

      expect(tail.text, isEmpty);
      expect(tail.cut, isFalse);
    });

    test('длинный буфер даёт не больше maxBytes байт и cut: true', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('0123456789');

      final tail = handle.outputTail(4);

      expect(tail.text, '6789');
      expect(utf8.encode(tail.text).length, lessThanOrEqualTo(4));
      expect(tail.cut, isTrue);
    });

    test('граница внутри многобайтового символа сдвигается без U+FFFD', () {
      // «я» — 2 байта UTF-8; 5 символов = 10 байт. Предел 5 байт попадает
      // на байт продолжения: начало сдвигается к границе символа.
      final handle = FakeTerminalProcessHandle()..appendOutput('яяяяя');

      final tail = handle.outputTail(5);

      expect(tail.text, 'яя');
      expect(tail.text, isNot(contains('\uFFFD')));
      expect(utf8.encode(tail.text).length, lessThanOrEqualTo(5));
      expect(tail.cut, isTrue);
    });

    test('4-байтовый символ на границе не даёт U+FFFD', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('a😀😀');

      final tail = handle.outputTail(6);

      expect(tail.text, '😀');
      expect(tail.text, isNot(contains('\uFFFD')));
      expect(tail.cut, isTrue);
    });

    test('чтение не меняет output и truncated', () {
      final handle = FakeTerminalProcessHandle(outputByteLimit: 8)
        ..appendOutput('0123456789');
      final outputBefore = handle.output;
      final truncatedBefore = handle.truncated;

      handle.outputTail(3);
      handle.outputTail(3);

      expect(handle.output, outputBefore);
      expect(handle.truncated, truncatedBefore);
      expect(truncatedBefore, isTrue);
    });

    test('после обрезки по outputByteLimit хвост берётся из буфера', () {
      final handle = FakeTerminalProcessHandle(outputByteLimit: 8)
        ..appendOutput('0123456789');

      final whole = handle.outputTail(100);
      final part = handle.outputTail(3);

      expect(whole.text, '23456789');
      expect(whole.cut, isFalse, reason: 'cut не зависит от truncated');
      expect(handle.truncated, isTrue);
      expect(part.text, '789');
      expect(part.cut, isTrue);
    });

    for (final maxBytes in [0, -1]) {
      test('maxBytes = $maxBytes бросает ArgumentError', () {
        final handle = FakeTerminalProcessHandle()..appendOutput('abc');

        expect(() => handle.outputTail(maxBytes), throwsArgumentError);
      });
    }
  });
}
