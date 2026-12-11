// Хранение вывода кусками в IoTerminalProcessRunner (ревью change
// `show-terminal-output-in-tool-call`, раздел 9, итерация 3): обрезка по
// `outputByteLimit` и `outputTail` работают поверх списка кусков, а не одного
// буфера. Тесты-стражи уже реализованного поведения.
//
// Порции задаёт тест: процесс печатает очередную порцию только после записи в
// именованный канал (`mkfifo`), а тест ждёт ровно один сигнал `changes` на
// порцию — порядок детерминирован, без `Future.delayed`.
@TestOn('!windows')
library;

import 'dart:convert';
import 'dart:io';

import 'package:codelab_client_acp/codelab_client_acp.dart';
import 'package:codelab_client_io/codelab_client_io.dart';
import 'package:test/test.dart';

const _timeout = Duration(seconds: 10);

void main() {
  late Directory dir;
  late String fifo;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('terminal_chunks_');
    fifo = '${dir.path}/go';
    final result = await Process.run('mkfifo', [fifo]);
    expect(result.exitCode, 0);
  });

  tearDown(() => dir.delete(recursive: true));

  /// Процесс печатает каждую порцию [chunks] (формат `printf`) после
  /// очередной записи в канал.
  Future<TerminalProcessHandle> start(List<String> chunks, {int? limit}) =>
      const IoTerminalProcessRunner().start(
        command: 'sh',
        args: [
          '-c',
          chunks.map((c) => "read _ < '$fifo'; printf '$c'").join('; '),
        ],
        env: const {},
        cwd: '.',
        outputByteLimit: limit,
      );

  /// Выпускает следующую порцию и ждёт её сигнала.
  Future<void> step(TerminalProcessHandle handle) async {
    // Подписка до записи в канал: сигнал не потеряется.
    final signal = handle.changes.first.timeout(_timeout);
    // Запись через `sh`: блокирующее открытие канала ждёт, пока процесс
    // дойдёт до `read`. `File.writeAsString` может открыть канал раньше и
    // потерять сигнал, если процесс ещё не стартовал.
    final result = await Process.run('sh', ['-c', "echo go > '$fifo'"]);
    expect(result.exitCode, 0);
    await signal;
  }

  test('a character split between two chunks is cut at the limit boundary '
      'without U+FFFD (2-byte)', () async {
    // «д» = D0 B4 разрезан между порциями; всего 6 байт, лимит 3.
    final handle = await start(['ab\\320', '\\264cd'], limit: 3);
    await step(handle);
    await step(handle);

    expect(handle.output, 'cd');
    expect(handle.output, isNot(contains('�')));
    expect(handle.truncated, isTrue);
  });

  test('a character split between two chunks is cut at the limit boundary '
      'without U+FFFD (3-byte)', () async {
    // «€» = E2 82 AC: E2 в первой порции, 82 AC — во второй; лимит 2.
    final handle = await start(['a\\342', '\\202\\254b'], limit: 2);
    await step(handle);
    await step(handle);

    expect(handle.output, 'b');
    expect(handle.output, isNot(contains('�')));
    expect(handle.truncated, isTrue);
  });

  test('a chunk made only of continuation bytes is dropped at the trim '
      'boundary', () async {
    // x y E2 | 82 | AC z: порция 82 целиком из байтов продолжения.
    final handle = await start(['xy\\342', '\\202', '\\254z'], limit: 3);
    await step(handle);
    await step(handle);
    await step(handle);

    expect(handle.output, 'z');
    expect(handle.output, isNot(contains('�')));
    expect(handle.truncated, isTrue);
  });

  test('more than 64 chunks with a small limit: output and truncated '
      'match the reference trimming after compaction (TEST-005)', () async {
    const limit = 10;
    final chunks = [
      for (var i = 0; i < 100; i++) 'x${'$i'.padLeft(2, '0')}\\n',
    ];
    final handle = await start(chunks, limit: limit);
    final all = StringBuffer();

    for (final chunk in chunks) {
      await step(handle);
      all.write(chunk.replaceAll('\\n', '\n'));
      final text = all.toString();
      final expected = text.length > limit
          ? text.substring(text.length - limit)
          : text;
      expect(handle.output, expected, reason: 'after $chunk');
      expect(handle.truncated, text.length > limit, reason: 'after $chunk');
    }
    expect(handle.output, '7\nx98\nx99\n');
  });

  group('outputTail across chunks', () {
    test('maxBytes spans two or more chunks, the cut is inside the first '
        'one taken', () async {
      final handle = await start(['abcd', 'efgh', 'ijkl']);
      await step(handle);
      await step(handle);
      await step(handle);

      expect(handle.outputTail(6), (text: 'ghijkl', cut: true));
      expect(handle.outputTail(5), (text: 'hijkl', cut: true));
      expect(handle.outputTail(10), (text: 'cdefghijkl', cut: true));
      // Граница ровно на границе порций.
      expect(handle.outputTail(8), (text: 'efghijkl', cut: true));
      expect(handle.outputTail(12), (text: 'abcdefghijkl', cut: false));
      expect(handle.outputTail(100), (text: 'abcdefghijkl', cut: false));
      expect(handle.output, 'abcdefghijkl');
    });

    test('a character split between chunks: the cut inside it moves to the '
        'next boundary', () async {
      // a b C3 | A9 c d («é» = C3 A9 разрезан между порциями).
      final handle = await start(['ab\\303', '\\251cd']);
      await step(handle);
      await step(handle);

      expect(handle.outputTail(5), (text: 'bécd', cut: true));
      expect(handle.outputTail(4), (text: 'écd', cut: true));
      expect(handle.outputTail(3), (text: 'cd', cut: true));
      final tail = handle.outputTail(5);
      expect(utf8.encode(tail.text).length, lessThanOrEqualTo(5));
    });
  });
}
