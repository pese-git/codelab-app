// Ограниченное чтение хвоста вывода `TerminalProcessHandle.outputTail` на
// настоящем процессе (change `show-terminal-output-in-tool-call`, задача 9.1;
// acp-terminal-client «Ограниченное чтение хвоста вывода terminal-процесса»,
// «Хвост буфера по границе символа»; design.md D3, пересмотр Q4).
//
// Красный тест: члена `outputTail` в порту ещё нет (появится в 9.2).
// Синхронизация — через `waitForExit`, без `Future.delayed`: вывод к моменту
// выхода уже дочитан.
@TestOn('!windows')
library;

import 'dart:convert';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

/// Запускает `sh -c script` и ждёт выхода (вывод дочитан).
Future<TerminalProcessHandle> _run(String script, {int? byteLimit}) async {
  final handle = await const IoTerminalProcessRunner().start(
    command: 'sh',
    args: ['-c', script],
    env: const {},
    cwd: '.',
    outputByteLimit: byteLimit,
  );
  await handle.waitForExit().timeout(const Duration(seconds: 10));
  return handle;
}

/// [count] байт ASCII `a`.
String _ascii(int count) => "head -c $count /dev/zero | tr '\\0' a";

/// 100 повторов `é€` (2 + 3 байта = 500 байт) без перевода строки.
const _mixed = r"i=0; while [ $i -lt 100 ]; do printf 'é€'; i=$((i+1)); done";

void main() {
  test(
    'buffer shorter than maxBytes: text equals output, cut is false',
    () async {
      final handle = await _run('printf hello');

      final tail = handle.outputTail(1024);

      expect(tail.text, handle.output);
      expect(tail.text, 'hello');
      expect(tail.cut, isFalse);
    },
  );

  test('buffer exactly maxBytes long is not cut', () async {
    final handle = await _run(_ascii(64));

    final tail = handle.outputTail(64);

    expect(tail.text, handle.output);
    expect(tail.cut, isFalse);
  });

  test('ASCII output longer than maxBytes: last maxBytes bytes, '
      'cut is true', () async {
    final handle = await _run(_ascii(1000));

    final tail = handle.outputTail(100);

    expect(utf8.encode(tail.text).length, lessThanOrEqualTo(100));
    expect(tail.text.length, 100);
    expect(handle.output.endsWith(tail.text), isTrue);
    expect(tail.cut, isTrue);
  });

  test('two- and three-byte characters: the cut inside a character moves '
      'forward to a character boundary for every limit', () async {
    final handle = await _run(_mixed);
    final output = handle.output;
    expect(utf8.encode(output).length, 500);

    // Перебор пределов даёт все смещения границы внутри символов обоих видов.
    for (var maxBytes = 40; maxBytes <= 70; maxBytes++) {
      final tail = handle.outputTail(maxBytes);
      final bytes = utf8.encode(tail.text).length;

      expect(tail.text, isNot(contains('�')), reason: 'maxBytes=$maxBytes');
      expect(bytes, lessThanOrEqualTo(maxBytes), reason: 'maxBytes=$maxBytes');
      // Выравнивание сдвигает начало не больше чем на 3 байта.
      expect(
        bytes,
        greaterThanOrEqualTo(maxBytes - 3),
        reason: 'maxBytes=$maxBytes',
      );
      expect(output.endsWith(tail.text), isTrue, reason: 'maxBytes=$maxBytes');
      expect(tail.cut, isTrue, reason: 'maxBytes=$maxBytes');
    }
  });

  test('with outputByteLimit the tail comes from the already trimmed buffer; '
      'truncated does not depend on outputTail, cut is false when the '
      'trimmed buffer fits', () async {
    final handle = await _run(_ascii(500), byteLimit: 100);
    expect(handle.truncated, isTrue);
    final trimmed = handle.output;
    expect(utf8.encode(trimmed).length, lessThanOrEqualTo(100));

    final whole = handle.outputTail(200);
    expect(whole.text, trimmed);
    expect(whole.cut, isFalse);

    final part = handle.outputTail(50);
    expect(part.text.length, 50);
    expect(trimmed.endsWith(part.text), isTrue);
    expect(part.cut, isTrue);

    // `truncated` адаптера — про обрезку по `outputByteLimit`, не про чтение.
    expect(handle.truncated, isTrue);
  });

  test('without outputByteLimit truncated stays false after a cut '
      'tail', () async {
    final handle = await _run(_ascii(1000));

    final tail = handle.outputTail(10);

    expect(tail.cut, isTrue);
    expect(handle.truncated, isFalse);
  });

  test('outputTail changes neither output (same string instance: the '
      'decoded cache is not reset) nor truncated', () async {
    final handle = await _run(_ascii(1000), byteLimit: 600);
    final before = handle.output;
    final truncatedBefore = handle.truncated;

    handle
      ..outputTail(10)
      ..outputTail(1000);

    expect(identical(handle.output, before), isTrue);
    expect(handle.output, before);
    expect(handle.truncated, truncatedBefore);
  });

  test('maxBytes below 1 throws ArgumentError', () async {
    final handle = await _run('printf hi');

    expect(() => handle.outputTail(0), throwsArgumentError);
    expect(() => handle.outputTail(-1), throwsArgumentError);
  });
}
