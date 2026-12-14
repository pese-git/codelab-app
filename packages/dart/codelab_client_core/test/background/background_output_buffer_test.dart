// Буфер вывода фоновой задачи и очистка текста (задача 1.13 change
// `stream-background-job-output`; design.md D17, D18): предел 1 МиБ с
// элементом «вывод пропущен», escape-последовательность, оборванная на
// границе двух уведомлений. Чистые тесты без соединения: порядок задан
// вызовами.

import 'dart:convert';

import 'package:codelab_client_core/src/background/background_output_buffer.dart';
import 'package:codelab_client_core/src/background/background_output_models.dart';
import 'package:codelab_client_core/src/background/terminal_text_sanitizer.dart';
import 'package:test/test.dart';

BackgroundApply _apply(
  BackgroundOutputBuffer buffer,
  int offset,
  String text,
) => buffer.applyOutput(offset, text, utf8.encode(text).length);

String _text(BackgroundOutputBuffer buffer) => buffer.segments
    .whereType<BackgroundTextSegment>()
    .map((segment) => segment.text)
    .join();

void main() {
  group('Предел буфера', () {
    test('больше 1 МиБ: начало отрезано, на его месте один элемент '
        '«вывод пропущен», хвост цел', () {
      final buffer = BackgroundOutputBuffer();
      const chunk = 64 * 1024;
      var offset = 0;
      for (var i = 0; i < 20; i++) {
        final text = String.fromCharCode(0x61 + i) * chunk;
        _apply(buffer, offset, text);
        offset += chunk;
      }

      final segments = buffer.segments;
      expect(segments.first, isA<BackgroundGapSegment>());
      expect(segments.whereType<BackgroundGapSegment>(), hasLength(1));
      final text = _text(buffer);
      expect(utf8.encode(text).length, BackgroundOutputBuffer.maxBytes);
      expect(text.endsWith('t' * chunk), isTrue);
      expect(buffer.received, 20 * chunk);
    });

    test('в пределах 1 МиБ пропуска нет', () {
      final buffer = BackgroundOutputBuffer();
      _apply(buffer, 0, 'x' * (64 * 1024));

      expect(buffer.segments.whereType<BackgroundGapSegment>(), isEmpty);
    });

    test('многобайтный символ на границе отреза не разрывается', () {
      final buffer = BackgroundOutputBuffer();
      var offset = 0;
      for (var i = 0; i < 17; i++) {
        const text = 'ё';
        final chunk = text * (32 * 1024);
        _apply(buffer, offset, chunk);
        offset += utf8.encode(chunk).length;
      }

      expect(_text(buffer), isNot(contains('�')));
      expect(
        utf8.encode(_text(buffer)).length,
        lessThanOrEqualTo(BackgroundOutputBuffer.maxBytes),
      );
    });
  });

  group('Идемпотентность по offset', () {
    test('повтор и перекрытие в байтах UTF-8', () {
      final buffer = BackgroundOutputBuffer();
      _apply(buffer, 0, 'ёж\n');

      expect(_apply(buffer, 0, 'ёж\n'), BackgroundApply.duplicate);
      expect(_apply(buffer, 2, 'ж\nok\n'), BackgroundApply.applied);
      expect(_text(buffer), 'ёж\nok\n');
      expect(buffer.received, utf8.encode('ёж\nok\n').length);
    });

    test('exit с outputBytes больше принятого ставит пропуск перед итогом', () {
      final buffer = BackgroundOutputBuffer();
      _apply(buffer, 0, 'abc');

      buffer.applyExit(
        const BackgroundExitView(state: 'exited'),
        outputBytes: 10,
      );

      expect(buffer.segments.last, isA<BackgroundGapSegment>());
      expect(buffer.exit?.state, 'exited');
    });
  });

  group('Очистка текста', () {
    test('OSC, оборванная на границе кусков, не протекает в вывод', () {
      final sanitizer = TerminalTextSanitizer();

      final first = sanitizer.clean('a\u001b]52;c;SGVs');
      final second = sanitizer.clean('bG8=\u0007b\n');

      expect(first, 'a');
      expect(second, 'b\n');
    });

    test('CSI, оборванная на границе кусков', () {
      final sanitizer = TerminalTextSanitizer();

      expect(sanitizer.clean('x\u001b[3'), 'x');
      expect(sanitizer.clean('1my\n'), 'y\n');
    });

    test('неоконченная строковая последовательность не съедает вывод '
        'навсегда', () {
      final sanitizer = TerminalTextSanitizer();

      sanitizer.clean('\u001b]0;${'x' * 5000}');

      expect(sanitizer.clean('visible\n'), 'visible\n');
    });
  });
}
