// Хранение вывода кусками в IoTerminalProcessRunner (ревью change
// `show-terminal-output-in-tool-call`, раздел 9, итерация 3): обрезка по
// `outputByteLimit` и `outputTail` работают поверх списка кусков, а не одного
// буфера. Тесты-стражи уже реализованного поведения.
//
// Задача 2.10e (spec `acp-terminal-client` «Нормализация вывода…»): половина
// символа, разрезанного чанками пайпа, в буфер не попадает до дописывания —
// промежуточные ожидания ниже без U+FFFD (прежние `ab�` описывали сырые байты).
//
// Порции задаёт тест: процесс печатает очередную порцию только после записи в
// именованный канал (`mkfifo`), а тест после записи ждёт сигналы `changes`
// до тех пор, пока вывод не станет равен ожидаемому для этой порции
// (предикат, а не «ровно один сигнал»: порция может прийти несколькими
// чтениями потока) — без `Future.delayed` и угадывания времени.
@TestOn('!windows')
library;

import 'dart:async';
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
          // `until read`: открытие канала читателем без писателя или конец
          // файла (писатель уже закрыл канал, данных нет) даёт `read` с
          // ненулевым кодом; без повтора процесс напечатал бы порцию по
          // «пустому» чтению и обогнал бы тест (TEST-005, нестабильность в CI).
          chunks
              .map((c) => "until read _ < '$fifo'; do :; done; printf '$c'")
              .join('; '),
        ],
        env: const {},
        cwd: '.',
        outputByteLimit: limit,
      );

  /// Выпускает следующую порцию и ждёт, пока вывод обработчика не станет
  /// равен [expected].
  ///
  /// Почему не «один сигнал»: порция может прийти несколькими чтениями потока
  /// (несколько сигналов), а сигнал может прийти раньше проверки. Поэтому
  /// условие проверяется после записи в канал и после каждого сигнала.
  Future<void> step(TerminalProcessHandle handle, String expected) async {
    final reached = Completer<void>();
    void check() {
      if (!reached.isCompleted && handle.output == expected) {
        reached.complete();
      }
    }

    // Подписка до записи в канал: сигнал не потеряется.
    final subscription = handle.changes.listen((_) => check());
    addTearDown(subscription.cancel);
    // Запись через `sh`: блокирующее открытие канала ждёт, пока процесс
    // дойдёт до `read`. `File.writeAsString` может открыть канал раньше и
    // потерять сигнал, если процесс ещё не стартовал.
    final result = await Process.run('sh', ['-c', "echo go > '$fifo'"]);
    expect(result.exitCode, 0);
    check();
    await reached.future.timeout(
      _timeout,
      onTimeout: () => fail(
        'output never became ${jsonEncode(expected)}, '
        'last: ${jsonEncode(handle.output)}',
      ),
    );
    await subscription.cancel();
  }

  test('a character split between two chunks is cut at the limit boundary '
      'without U+FFFD (2-byte)', () async {
    // «д» = D0 B4 разрезан между порциями; всего 6 байт, лимит 3.
    final handle = await start(['ab\\320', '\\264cd'], limit: 3);
    await step(handle, 'ab');
    await step(handle, 'cd');

    expect(handle.output, 'cd');
    expect(handle.output, isNot(contains('�')));
    expect(handle.truncated, isTrue);
  });

  test('a character split between two chunks is cut at the limit boundary '
      'without U+FFFD (3-byte)', () async {
    // «€» = E2 82 AC: E2 в первой порции, 82 AC — во второй; лимит 2.
    final handle = await start(['a\\342', '\\202\\254b'], limit: 2);
    await step(handle, 'a');
    await step(handle, 'b');

    expect(handle.output, 'b');
    expect(handle.output, isNot(contains('�')));
    expect(handle.truncated, isTrue);
  });

  test('a chunk of continuation bytes is joined by the decoder; eviction '
      'cuts the tail of the normalized character', () async {
    // x y E2 | 82 | AC z: порция 82 целиком из байтов продолжения.
    final handle = await start(['xy\\342', '\\202', '\\254z'], limit: 3);
    // Декодер пайпа держит `E2` и `82` до `AC` и склеивает их в «€»: до
    // этого вывод остаётся `xy`, шаг лишь выпускает следующую порцию (три порции — три записи в канал).
    await step(handle, 'xy');
    await step(handle, 'xy');
    await step(handle, 'z');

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
      all.write(chunk.replaceAll('\\n', '\n'));
      final text = all.toString();
      final expected = text.length > limit
          ? text.substring(text.length - limit)
          : text;
      await step(handle, expected);
      expect(handle.output, expected, reason: 'after $chunk');
      expect(handle.truncated, text.length > limit, reason: 'after $chunk');
    }
    expect(handle.output, '7\nx98\nx99\n');
  });

  group('outputTail across chunks', () {
    test('maxBytes spans two or more chunks, the cut is inside the first '
        'one taken', () async {
      final handle = await start(['abcd', 'efgh', 'ijkl']);
      await step(handle, 'abcd');
      await step(handle, 'abcdefgh');
      await step(handle, 'abcdefghijkl');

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
      await step(handle, 'ab');
      await step(handle, 'abécd');

      expect(handle.outputTail(5), (text: 'bécd', cut: true));
      expect(handle.outputTail(4), (text: 'écd', cut: true));
      expect(handle.outputTail(3), (text: 'cd', cut: true));
      final tail = handle.outputTail(5);
      expect(utf8.encode(tail.text).length, lessThanOrEqualTo(5));
    });
  });
}
