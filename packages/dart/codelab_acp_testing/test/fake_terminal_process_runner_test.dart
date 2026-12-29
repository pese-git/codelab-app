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
      expect(read.to, 12);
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
      expect(read.to, 200);
      expect(read.total, 200);
    });

    test('граница символа: from выравнивается вперёд, текст — целые '
        'символы', () {
      final handle = FakeTerminalProcessHandle()..appendOutput('ёж');

      final fromMiddle = handle.outputSince(1, 1024);
      final shortLimit = handle.outputSince(0, 3);

      expect(fromMiddle.from, 2);
      expect(fromMiddle.to, 4);
      expect(fromMiddle.text, 'ж');
      expect(shortLimit.from, 0);
      expect(shortLimit.to, 2);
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

  /// Нормализация сырых байт (change `stream-background-job-output`, задача
  /// 2.10e; spec `acp-terminal-client` «Нормализация вывода terminal-процесса
  /// в UTF-8»): `appendBytes` держит ту же нормализацию, что
  /// `IoTerminalProcessRunner`, и позиции `to`/`total` в байтах результата.
  group('FakeTerminalProcessHandle.appendBytes', () {
    test('неверный байт в середине: a�b\nc\n, to и total — 8, чтение с 6 '
        'даёт c\n', () {
      final handle = FakeTerminalProcessHandle()
        ..appendBytes([0x61, 0xFF, 0x62, 0x0A])
        ..appendBytes([0x63, 0x0A]);

      final all = handle.outputSince(0, 1024);
      final tail = handle.outputSince(6, 1024);

      expect(handle.output, 'a\u{FFFD}b\nc\n');
      expect(all.from, 0);
      expect(all.to, 8);
      expect(all.total, 8);
      expect(tail.from, 6);
      expect(tail.to, 8);
      expect(tail.text, 'c\n');
    });

    test('символ, разрезанный чанками: после первого total — 0, после '
        'второго ё\n, to и total — 3', () {
      final handle = FakeTerminalProcessHandle()..appendBytes([0xD1]);

      final first = handle.outputSince(0, 1024);
      expect(first.text, isEmpty);
      expect(first.total, 0);
      expect(handle.output, isEmpty);

      handle.appendBytes([0x91, 0x0A]);

      final second = handle.outputSince(0, 1024);
      expect(second.text, 'ё\n');
      expect(second.to, 3);
      expect(second.total, 3);
      expect(handle.output, isNot(contains('\u{FFFD}')));
    });

    test('чередование пайпов внутри символа: у каждого пайпа свой декодер, '
        'output — xё, total — 3', () {
      final handle = FakeTerminalProcessHandle()
        ..appendBytes([0xD1])
        ..appendBytes([0x78], pipe: FakeOutputPipe.stderr)
        ..appendBytes([0x91]);

      expect(handle.output, 'xё');
      expect(handle.outputSince(0, 1024).total, 3);
    });

    test('незавершённая последовательность при exit: сбрасывается как '
        'U+FFFD до закрытия changes, total — 4', () async {
      final handle = FakeTerminalProcessHandle()..appendBytes([0x61, 0xD1]);
      String? outputAtLastSignal;
      final done = Completer<void>();
      handle.changes.listen(
        (_) => outputAtLastSignal = handle.output,
        onDone: done.complete,
      );

      handle.exit(exitCode: 0);
      await done.future.timeout(const Duration(seconds: 1));

      expect(handle.output, 'a\u{FFFD}');
      expect(handle.outputSince(0, 1024).total, 4);
      expect(handle.outputSince(0, 1024).to, 4);
      expect(outputAtLastSignal, 'a\u{FFFD}');
    });

    test('неверные байты и вытеснение: total — 300, буфер — 21 U+FFFD '
        '(63 байта), from — 237, to — 300', () {
      final handle = FakeTerminalProcessHandle(outputByteLimit: 64)
        ..appendBytes(List.filled(100, 0xFF));

      final read = handle.outputSince(0, 1024);

      expect(read.total, 300);
      expect(handle.output, '\u{FFFD}' * 21);
      expect(utf8.encode(handle.output).length, 63);
      expect(read.from, 237);
      expect(read.to, 300);
    });

    test('свойство: to == from + bytes(text) и to <= total для любого '
        'offset на выводе с неверными байтами', () {
      final raw = [
        0x61, 0xFF, 0x62, 0xE2, 0x82, 0x7A, 0x80, 0xED, 0xA0, 0x80, //
        0xF0, 0x9F, 0x98, 0x80, 0xD1, 0x91, 0x0A,
      ];
      final handle = FakeTerminalProcessHandle()..appendBytes(raw);
      final total = utf8.encode(utf8.decode(raw, allowMalformed: true)).length;

      for (var offset = 0; offset <= total + 2; offset++) {
        for (final maxBytes in [1, 2, 3, 5, 1024]) {
          final read = handle.outputSince(offset, maxBytes);
          expect(
            read.to,
            read.from + utf8.encode(read.text).length,
            reason: 'offset $offset, maxBytes $maxBytes',
          );
          expect(read.to, lessThanOrEqualTo(read.total));
          expect(read.total, total);
        }
      }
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
