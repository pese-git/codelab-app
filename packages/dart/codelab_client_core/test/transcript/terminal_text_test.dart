// Красный тест (tasks 3.5 change `show-terminal-output-in-tool-call`):
// очистка текста терминала. Spec acp-client-kit «Очистка текста терминала»
// (все сценарии), design.md D8.
//
// Красный до 3.6: нет `lib/src/transcript/terminal_text.dart` и функции
// `terminalDisplayText` (ошибка компиляции). Функция чистая: тесты не зависят
// от времени и окружения.

import 'package:codelab_client_core/src/transcript/terminal_text.dart';
import 'package:test/test.dart';

void main() {
  group('scenarios of the spec', () {
    test('color and window title are removed', () {
      expect(
        terminalDisplayText('\x1b[31mFAIL\x1b[0m test\x1b]0;title\x07'),
        'FAIL test',
      );
    });

    test('a progress indicator keeps the text after the last carriage '
        'return', () {
      expect(terminalDisplayText('10%\r50%\r100%\ndone\n'), '100%\ndone\n');
    });

    test('a bidi override is removed', () {
      expect(terminalDisplayText('a\u202Eb'), 'ab');
    });
  });

  group('escape sequences', () {
    test('CSI with parameters and intermediates ends at the final byte', () {
      expect(terminalDisplayText('a\x1b[1;32mb\x1b[2Kc\x1b[?25ld'), 'abcd');
    });

    test('OSC ends with BEL or with ESC backslash', () {
      expect(
        terminalDisplayText('a\x1b]0;t\x07b\x1b]8;;http://x\x1b\\c'),
        'abc',
      );
    });

    test('a two-character ESC sequence is removed', () {
      expect(terminalDisplayText('a\x1b=b\x1bMc'), 'abc');
    });

    test('an unfinished CSI at the end is dropped', () {
      expect(terminalDisplayText('ok\x1b[31'), 'ok');
    });

    test('an unfinished OSC at the end is dropped', () {
      expect(terminalDisplayText('ok\x1b]0;tit'), 'ok');
    });

    test('a lone ESC at the end is dropped', () {
      expect(terminalDisplayText('ok\x1b'), 'ok');
    });

    test('the text of an OSC does not leak into the output', () {
      expect(terminalDisplayText('\x1b]0;secret title\x07visible'), 'visible');
    });
  });

  group('line endings and rewriting', () {
    test('CRLF becomes LF and does not overwrite the line', () {
      expect(terminalDisplayText('a\r\nb\r\n'), 'a\nb\n');
    });

    test('a carriage return rewrites only the current line', () {
      expect(terminalDisplayText('one\ntwo\rthree\nfour'), 'one\nthree\nfour');
    });

    test('a carriage return at the end of a line keeps the text', () {
      expect(terminalDisplayText('abc\r'), 'abc');
    });

    test('a shorter rewrite overwrites char by char and keeps the rest', () {
      expect(terminalDisplayText('abcdef\rxy'), 'xycdef');
    });
  });

  group('backspace', () {
    test('moves the cursor back; the next character overwrites', () {
      expect(terminalDisplayText('ab\bc'), 'ac');
      expect(terminalDisplayText('abc\b\bX'), 'aXc');
    });

    test('does nothing at the start of a line and does not cross a '
        'newline', () {
      expect(terminalDisplayText('\bab\n\bc'), 'ab\nc');
    });
  });

  group('control characters', () {
    test('tab and newline stay', () {
      expect(terminalDisplayText('a\tb\nc'), 'a\tb\nc');
    });

    test('C0 except tab and newline are removed', () {
      expect(terminalDisplayText('a\x00b\x01c\x07d\x0Be\x0Cf\x1Fg'), 'abcdefg');
    });

    test('DEL is removed', () {
      expect(terminalDisplayText('a\x7Fb'), 'ab');
    });

    test('C1 are removed', () {
      expect(terminalDisplayText('a\u0080b\u009Bc\u009Fd'), 'abcd');
    });

    test('bidi controls U+202A-U+202E and U+2066-U+2069 are removed', () {
      final bidi = [
        for (var c = 0x202A; c <= 0x202E; c++) String.fromCharCode(c),
        for (var c = 0x2066; c <= 0x2069; c++) String.fromCharCode(c),
      ].join();

      expect(terminalDisplayText('a${bidi}b'), 'ab');
    });

    test('ordinary non-ASCII text, including emoji, is kept', () {
      expect(terminalDisplayText('Привет, 世界 🎉\n'), 'Привет, 世界 🎉\n');
    });
  });

  test('an empty string stays empty', () {
    expect(terminalDisplayText(''), '');
  });
}
