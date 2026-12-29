// Чтение вывода с позиции `TerminalProcessHandle.outputSince` на настоящем
// процессе (задача 2.2a change `stream-background-job-output`; spec
// acp-terminal-client «Чтение вывода terminal-процесса с позиции»: «Чтение
// подряд», «Вытеснение буфером outputByteLimit», «Граница символа»; design.md
// D4).
//
// Задача 2.10e (исправления ревью итерации 2): поле `to` и нормализация
// вывода в UTF-8 при записи в буфер (требование «Нормализация вывода
// terminal-процесса в UTF-8»; D4 «Позиции — байты нормализованного вывода»).
// Синхронизация — через `waitForExit`, без `Future.delayed`:
// вывод к моменту выхода уже дочитан; промежуточные состояния проверяются на
// каждом сигнале `changes` (инвариант «половина символа в буфер не попадает»).
@TestOn('!windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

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
    expect(read.to, 12);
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
    expect(read.to, 200);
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
    expect(fromMiddle.to, 4);
    expect(fromMiddle.text, 'ж');
    expect(fromMiddle.total, 4);
    expect(shortLimit.from, 0);
    expect(shortLimit.to, 2);
    expect(shortLimit.text, 'ё');
  });

  test('символ, разрезанный между чанками пайпа, читается целым после '
      'дописывания', () async {
    final handle = await _run(r"printf '\321'; sleep 0.2; printf '\221'");

    final read = handle.outputSince(0, 1024);

    expect(read.text, 'ё');
    expect(read.from, 0);
    expect(read.to, 2);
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

  group('нормализация вывода в UTF-8 (2.10e)', () {
    test('неверный байт в середине: output — a�b\nc\n, to и total — 8, '
        'чтение с 6 даёт c\n', () async {
      // 61 FF 62 0A, затем 63 0A: байт FF неверен в UTF-8.
      final handle = await _run(r"printf 'a\377b\n'; printf 'c\n'");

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

    test('символ, разрезанный чанками пайпа: половина в буфер не попадает '
        'ни на одном сигнале changes, итог — ё\n, to и total — 3', () async {
      final handle = await const IoTerminalProcessRunner().start(
        command: 'sh',
        args: ['-c', r"printf '\321'; sleep 0.2; printf '\221\n'"],
        env: const {},
        cwd: '.',
      );
      final observed = <({int total, String output, String since})>[];
      handle.changes.listen(
        (_) => observed.add((
          total: handle.outputSince(0, 1024).total,
          output: handle.output,
          since: handle.outputSince(0, 1024).text,
        )),
      );
      await handle.waitForExit().timeout(const Duration(seconds: 10));

      for (final state in observed) {
        expect(state.output, isNot(contains('\u{FFFD}')));
        expect(state.since, isNot(contains('\u{FFFD}')));
        expect(state.total, anyOf(0, 3), reason: 'половина символа в total');
      }
      final read = handle.outputSince(0, 1024);
      expect(read.text, 'ё\n');
      expect(read.to, 3);
      expect(read.total, 3);
      expect(handle.output, 'ё\n');
    });

    test('чередование stdout и stderr внутри символа: каждый пайп со своим '
        'декодером, U+FFFD нет', () async {
      // stdout: D1 ... 91; stderr между ними: `x`.
      final handle = await _run(
        r"printf '\321'; sleep 0.2; printf x >&2; sleep 0.2; printf '\221'",
      );

      expect(handle.output, 'xё');
      expect(handle.output, isNot(contains('\u{FFFD}')));
      expect(handle.outputSince(0, 1024).total, 3);
    });

    test('незавершённая последовательность при выходе: к exited и до '
        'закрытия changes output — a�, total — 4', () async {
      final handle = await const IoTerminalProcessRunner().start(
        command: 'sh',
        args: ['-c', r"printf 'a\321'"],
        env: const {},
        cwd: '.',
      );
      final lastSeen = Completer<({String output, int total})>();
      ({String output, int total})? atLastSignal;
      handle.changes.listen(
        (_) => atLastSignal = (
          output: handle.output,
          total: handle.outputSince(0, 1024).total,
        ),
        onDone: () => lastSeen.complete(atLastSignal),
      );

      final state = await handle.waitForExit().timeout(
        const Duration(seconds: 10),
      );
      final last = await lastSeen.future.timeout(const Duration(seconds: 10));

      expect(state, isA<TerminalProcessExited>());
      // К моменту exited сброс уже сделан: U+FFFD на месте D1 (3 байта).
      expect(handle.output, 'a\u{FFFD}');
      expect(handle.outputSince(0, 1024).total, 4);
      expect(handle.outputSince(0, 1024).to, 4);
      // Последний сигнал changes уже видит сброшенный хвост.
      expect(last.output, 'a\u{FFFD}');
      expect(last.total, 4);
    });

    test('таймаут дренажа: фоновый потомок держит пайп, оборванная '
        'последовательность сбрасывается к exited — a�, total — 4', () async {
      // Потомок `sleep` наследует stdout и держит пайп открытым после выхода
      // `sh`, поэтому `_handleExit` выходит по `_outputDrainTimeout` (2 с) —
      // срок константный, seam для его замены нет, тест занимает ~2 с.
      // Свой pid потомок пишет в файл: по нему он снимается в `finally`.
      final dir = Directory.systemTemp.createTempSync('drain_timeout_');
      final pidFile = File('${dir.path}/sleep.pid');
      try {
        final handle = await const IoTerminalProcessRunner().start(
          command: 'sh',
          args: [
            '-c',
            "printf 'a\\321'; sleep 30 & echo \$! > '${pidFile.path}'",
          ],
          env: const {},
          cwd: '.',
        );
        final lastSeen = Completer<({String output, int total})>();
        ({String output, int total})? atLastSignal;
        handle.changes.listen(
          (_) => atLastSignal = (
            output: handle.output,
            total: handle.outputSince(0, 1024).total,
          ),
          onDone: () => lastSeen.complete(atLastSignal),
        );

        final state = await handle.waitForExit().timeout(
          const Duration(seconds: 10),
        );
        final last = await lastSeen.future.timeout(const Duration(seconds: 10));

        expect(state, isA<TerminalProcessExited>());
        expect(handle.output, 'a\u{FFFD}');
        expect(handle.outputSince(0, 1024).total, 4);
        expect(last.output, 'a\u{FFFD}');
        expect(last.total, 4);
      } finally {
        // Снимаем только своего потомка по записанному pid.
        if (pidFile.existsSync()) {
          final pid = int.tryParse(pidFile.readAsStringSync().trim());
          if (pid != null) Process.killPid(pid);
        }
        dir.deleteSync(recursive: true);
      }
    });

    test('неверные байты и вытеснение: total — 300, буфер — 21 целый '
        'U+FFFD (63 байта), from — 237, to — 300', () async {
      final handle = await _run(
        // В локали UTF-8 tr на macOS может закодировать 0xFF как U+00FF.
        // Для проверки замены неверных байтов нужен ровно один 0xFF на ноль.
        "head -c 100 /dev/zero | LC_ALL=C tr '\\0' '\\377'",
        byteLimit: 64,
      );

      final read = handle.outputSince(0, 1024);

      expect(read.total, 300);
      expect(handle.output, '\u{FFFD}' * 21);
      expect(utf8.encode(handle.output).length, 63);
      expect(read.from, 237);
      expect(read.to, 300);
      expect(read.text, '\u{FFFD}' * 21);
    });

    test('свойство: to == from + bytes(text) и to <= total для любого '
        'offset на выводе с неверными байтами', () async {
      // Верные и неверные последовательности вперемешку: оборванная
      // трёхбайтная, лишний байт продолжения, суррогат, 4-байтная, `ё`.
      final handle = await _run(
        r"printf 'a\377b\342\202z\200\355\240\200\360\237\230\200\321\221\n'",
      );
      final expected = utf8.decode([
        0x61, 0xFF, 0x62, 0xE2, 0x82, 0x7A, 0x80, //
        0xED, 0xA0, 0x80, 0xF0, 0x9F, 0x98, 0x80, 0xD1, 0x91, 0x0A,
      ], allowMalformed: true);
      final total = utf8.encode(expected).length;

      expect(handle.output, expected);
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
}
