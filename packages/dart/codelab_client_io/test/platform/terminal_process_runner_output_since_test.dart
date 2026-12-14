// Чтение вывода с позиции `TerminalProcessHandle.outputSince` на настоящем
// процессе (задача 2.2a change `stream-background-job-output`; spec
// acp-terminal-client «Чтение вывода terminal-процесса с позиции»: «Чтение
// подряд», «Вытеснение буфером outputByteLimit», «Граница символа»; design.md
// D4).
//
// Красный тест: в `IoTerminalProcessRunner` метод пока заглушка и бросает
// `UnimplementedError`. Синхронизация — через `waitForExit`, без
// `Future.delayed`: вывод к моменту выхода уже дочитан.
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

void main() {
  test('чтение подряд: from — offset, text — остаток, total — объём', () async {
    final handle = await _run(r'printf "hello\nworld\n"');

    final read = handle.outputSince(6, 1024);

    expect(read.from, 6);
    expect(read.text, 'world\n');
    expect(read.total, 12);
  });

  test('чтение с 0 даёт весь вывод, чтение с конца — пустой текст', () async {
    final handle = await _run(r'printf "hello\nworld\n"');

    final all = handle.outputSince(0, 1024);
    final end = handle.outputSince(12, 1024);

    expect(all.from, 0);
    expect(all.text, 'hello\nworld\n');
    expect(end.text, isEmpty);
    expect(end.total, 12);
  });

  test('не больше maxBytes байт: следующее чтение продолжает с from + '
      'bytes(text)', () async {
    final handle = await _run(r'printf "0123456789"');

    final first = handle.outputSince(0, 4);
    final second = handle.outputSince(
      first.from + utf8.encode(first.text).length,
      4,
    );

    expect(first.text, '0123');
    expect(second.from, 4);
    expect(second.text, '4567');
    expect(second.total, 10);
  });

  test('вытеснение outputByteLimit: from не меньше 136, text — окончание '
      'output, total — 200', () async {
    final handle = await _run(_ascii(200), byteLimit: 64);

    final read = handle.outputSince(0, 1024);

    expect(read.from, greaterThanOrEqualTo(136));
    expect(read.text, isNotEmpty);
    expect(handle.output.endsWith(read.text), isTrue);
    expect(read.from + utf8.encode(read.text).length, 200);
    expect(read.total, 200);
  });

  test('offset внутри вытесненной части: from — начало буфера, а не '
      'offset', () async {
    final handle = await _run(_ascii(200), byteLimit: 64);

    final read = handle.outputSince(10, 1024);

    expect(read.from, greaterThan(10));
  });

  test('граница символа: outputSince(1) выравнивает from вперёд, '
      'outputSince(0, 3) отдаёт целый символ', () async {
    final handle = await _run(r"printf 'ёж'");

    final fromMiddle = handle.outputSince(1, 1024);
    final shortLimit = handle.outputSince(0, 3);

    expect(fromMiddle.from, 2);
    expect(fromMiddle.text, 'ж');
    expect(fromMiddle.total, 4);
    expect(shortLimit.from, 0);
    expect(shortLimit.text, 'ё');
  });

  test('незавершённая на конце буфера последовательность в text не '
      'входит, total её считает', () async {
    // 0xD1 — первый байт `ё` без продолжения: процесс выходит, не дописав.
    final handle = await _run(r"printf 'a\321'");

    final read = handle.outputSince(0, 1024);

    expect(read.text, 'a');
    expect(read.total, 2);
  });

  test('символ, разрезанный между чанками пайпа, читается целым после '
      'дописывания', () async {
    final handle = await _run(r"printf '\321'; sleep 0.2; printf '\221'");

    final read = handle.outputSince(0, 1024);

    expect(read.text, 'ё');
    expect(read.from, 0);
    expect(read.total, 2);
  });

  test('чтение не меняет output, outputTail и truncated', () async {
    final handle = await _run(_ascii(200), byteLimit: 64);
    final before = (handle.output, handle.outputTail(100), handle.truncated);

    handle.outputSince(0, 16);
    handle.outputSince(150, 16);

    expect((handle.output, handle.outputTail(100), handle.truncated), before);
  });

  test('offset < 0 или maxBytes < 1 — ArgumentError', () async {
    final handle = await _run('printf a');

    expect(() => handle.outputSince(-1, 10), throwsArgumentError);
    expect(() => handle.outputSince(0, 0), throwsArgumentError);
  });
}
